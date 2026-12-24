import Darwin
import Foundation
import Testing
@testable import AppPorts

struct TreeCopyResumeTests {
    @Test("Resuming a partial copy keeps verified bytes and completes the remaining tree")
    func resumesVerifiedPartialCopy() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("sub", isDirectory: true),
                                                withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: source.appendingPathComponent("a.txt"))
        let big = Data((0..<(4 * 1024 * 1024 + 123)).map { UInt8(truncatingIfNeeded: $0) })
        try big.write(to: source.appendingPathComponent("sub/big.bin"))
        try Data("only-at-destination".utf8).write(to: source.appendingPathComponent("b.txt"))
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("link").path,
                                                   withDestinationPath: "a.txt")

        let baseline = try TreeCopySession.snapshot(at: source)

        // A previous attempt finished one small file, created directories and
        // wrote a prefix of the large file.
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("sub", isDirectory: true),
                                                withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: destination.appendingPathComponent("a.txt"))
        let prefix = big.prefix(1_500_000)
        try Data(prefix).write(to: destination.appendingPathComponent("sub/big.bin"))

        let partial = try TreeCopySession.partialCopySnapshot(at: destination, source: source,
                                                              against: baseline, verifySourceContents: false)
        let state = TreeCopySession.ResumeState(baseline: baseline, partial: partial)
        _ = try await TreeCopySession().copy(from: source, to: destination, resume: state)

        try TreeCopySession.verifyCopy(at: destination, against: baseline)
        #expect(try Data(contentsOf: destination.appendingPathComponent("a.txt")) == Data("alpha".utf8))
        #expect(try Data(contentsOf: destination.appendingPathComponent("sub/big.bin")) == big)
        #expect(try Data(contentsOf: destination.appendingPathComponent("b.txt")) == Data("only-at-destination".utf8))
        let linkTarget = try FileManager.default.destinationOfSymbolicLink(
            atPath: destination.appendingPathComponent("link").path)
        #expect(linkTarget == "a.txt")
    }

    @Test("A resume state with no destination entries behaves like a fresh copy without rescanning")
    func resumesFromEmptyDestination() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("payload".utf8).write(to: source.appendingPathComponent("file.txt"))
        let baseline = try TreeCopySession.snapshot(at: source)
        let state = TreeCopySession.ResumeState(baseline: baseline)
        _ = try await TreeCopySession().copy(from: source, to: destination, resume: state)
        try TreeCopySession.verifyCopy(at: destination, against: baseline)
        #expect(try Data(contentsOf: destination.appendingPathComponent("file.txt")) == Data("payload".utf8))
    }

    @Test("Resuming a partial copy succeeds on read-only (0444) existing files and restores their mode")
    func resumesReadOnlyExistingFiles() async throws {
        let root = try temporaryRoot()
        defer {
            _ = chmod(root.appendingPathComponent("source/ro-complete.bin").path, 0o600)
            _ = chmod(root.appendingPathComponent("source/ro-partial.bin").path, 0o600)
            _ = chmod(root.appendingPathComponent("destination/ro-complete.bin").path, 0o600)
            _ = chmod(root.appendingPathComponent("destination/ro-partial.bin").path, 0o600)
            try? FileManager.default.removeItem(at: root)
        }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let completePayload = Data("git-object-complete".utf8)
        let partialPayload = Data(repeating: 0x3C, count: 8192) + Data("tail".utf8)
        let srcComplete = source.appendingPathComponent("ro-complete.bin")
        let srcPartial = source.appendingPathComponent("ro-partial.bin")
        try completePayload.write(to: srcComplete)
        try partialPayload.write(to: srcPartial)
        #expect(chmod(srcComplete.path, 0o444) == 0)
        #expect(chmod(srcPartial.path, 0o444) == 0)

        let baseline = try TreeCopySession.snapshot(at: source)

        let dstComplete = destination.appendingPathComponent("ro-complete.bin")
        let dstPartial = destination.appendingPathComponent("ro-partial.bin")
        try completePayload.write(to: dstComplete)
        try Data(partialPayload.prefix(4096)).write(to: dstPartial)
        #expect(chmod(dstComplete.path, 0o444) == 0)
        #expect(chmod(dstPartial.path, 0o444) == 0)

        let partial = try TreeCopySession.partialCopySnapshot(
            at: destination, source: source, against: baseline, verifySourceContents: false
        )
        let state = TreeCopySession.ResumeState(baseline: baseline, partial: partial)
        _ = try await TreeCopySession().copy(from: source, to: destination, resume: state)

        try TreeCopySession.verifyCopy(at: destination, against: baseline)
        #expect(try Data(contentsOf: dstComplete) == completePayload)
        #expect(try Data(contentsOf: dstPartial) == partialPayload)
        var info = stat()
        #expect(lstat(dstComplete.path, &info) == 0)
        #expect((info.st_mode & 0o7777) == 0o444)
        #expect(lstat(dstPartial.path, &info) == 0)
        #expect((info.st_mode & 0o7777) == 0o444)
    }

    @Test("Resuming a sparse file punches prefix and remaining holes instead of leaving dense blocks")
    func resumesSparseFilePreservingHoles() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let holeSize = 1_048_576
        let tail = Data("sparse-tail-marker".utf8)
        let srcFile = source.appendingPathComponent("sparse.img")
        let srcFD = open(srcFile.path, O_CREAT | O_RDWR | O_TRUNC, 0o600)
        try #require(srcFD >= 0)
        defer { close(srcFD) }
        // [0, 1 MiB) hole -> [1 MiB, 1 MiB + 4096) data -> [1 MiB + 4096, 2 MiB) hole -> tail
        let middle = Data(repeating: 0xAB, count: 4096)
        _ = middle.withUnsafeBytes { pwrite(srcFD, $0.baseAddress, $0.count, off_t(holeSize)) }
        _ = tail.withUnsafeBytes { pwrite(srcFD, $0.baseAddress, $0.count, off_t(holeSize * 2)) }

        var srcInfo = stat()
        #expect(fstat(srcFD, &srcInfo) == 0)
        // Skip only if the underlying test filesystem does not support sparse holes at all.
        let firstData = lseek(srcFD, 0, SEEK_DATA)
        guard firstData > 0 else { return }

        let baseline = try TreeCopySession.snapshot(at: source)

        // Simulate a partial destination that already wrote dense zeroes in the
        // prefix [0, 1 MiB + 4096) before being interrupted.
        let dstFile = destination.appendingPathComponent("sparse.img")
        var densePrefix = Data(repeating: 0, count: holeSize)
        densePrefix.append(middle)
        try densePrefix.write(to: dstFile)

        let partial = try TreeCopySession.partialCopySnapshot(
            at: destination, source: source, against: baseline, verifySourceContents: false
        )
        _ = try await TreeCopySession().copy(
            from: source, to: destination,
            resume: TreeCopySession.ResumeState(baseline: baseline, partial: partial)
        )

        try TreeCopySession.verifyCopy(at: destination, against: baseline)
        let dstFD = open(dstFile.path, O_RDONLY)
        try #require(dstFD >= 0)
        defer { close(dstFD) }
        let dstFirstData = lseek(dstFD, 0, SEEK_DATA)
        #expect(dstFirstData > 0)
        var dstInfo = stat()
        #expect(fstat(dstFD, &dstInfo) == 0)
        #expect(dstInfo.st_blocks < Int64(holeSize / 512))
    }

    @Test("partialCopySnapshot rejects destination files hardlinked outside the candidate tree")
    func partialCopySnapshotRejectsExternalHardlinkInDestination() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let payload = Data("secret-prefix".utf8)
        try (payload + Data("-rest".utf8)).write(to: source.appendingPathComponent("file.txt"))
        let baseline = try TreeCopySession.snapshot(at: source)

        let outside = root.appendingPathComponent("outside-victim.txt")
        try payload.write(to: outside)
        #expect(link(outside.path, destination.appendingPathComponent("file.txt").path) == 0)

        #expect(throws: TreeCopyError.self) {
            _ = try TreeCopySession.partialCopySnapshot(
                at: destination, source: source, against: baseline, verifySourceContents: false
            )
        }
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TreeCopyResume-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
