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

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TreeCopyResume-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
