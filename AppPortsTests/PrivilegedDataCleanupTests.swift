import Darwin
import Foundation
import Testing
@testable import AppPorts

struct PrivilegedDataCleanupTests {
    private struct Fixture {
        let root: URL
        let retained: URL
        let active: URL
        let request: PrivilegedDataCleanup.Request

        init() throws {
            root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent("AppPortsDataCleanupTests-" + UUID().uuidString)
            retained = root.appendingPathComponent("OldCopy")
            active = root.appendingPathComponent("CurrentData")
            for directory in [retained, active] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data("original".utf8).write(to: directory.appendingPathComponent("payload"))
            }
            let identity = try DataPathIdentity.capture(retained)
            let baseline = try PropertyListEncoder().encode(TreeCopySession.snapshot(at: retained))
            var transfer = DataTransferRecord(mode: .symlink, direction: .restore,
                appName: "Example", dataDirType: DataDirType.logs.rawValue,
                originalPath: active.path, activePath: active.path, destinationPath: active.path,
                backupPath: retained.path, sourceIdentity: identity,
                destinationIdentity: try DataPathIdentity.capture(active), backupIdentity: identity,
                phase: .cleanupRequested, baseline: baseline)
            transfer.cleanupParentIdentity = try DataPathIdentity.capture(root)
            request = .init(transfer: transfer, currentLocation: transfer)
        }

        func remove() {
            guard root.lastPathComponent.hasPrefix("AppPortsDataCleanupTests-") else { return }
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test("Administrator cleanup executes the strict remover and leaves current local data unchanged")
    func removesOnlyRecordedOldCopy() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let activeIdentity = try DataPathIdentity.capture(fixture.active)
        let active = try TreeCopySession.snapshot(at: fixture.active)
        let encoded = try PropertyListEncoder().encode(fixture.request)
        let request = try PropertyListDecoder().decode(PrivilegedDataCleanup.Request.self, from: encoded)
        try PrivilegedDataCleanup.perform(request)
        #expect(!FileManager.default.fileExists(atPath: fixture.retained.path))
        #expect(try DataPathIdentity.capture(fixture.active) == activeIdentity)
        try TreeCopySession.verifyUnchanged(at: fixture.active, against: active)
    }

    @Test("Administrator cleanup uses the latest restored location for an older migration record")
    func followsRestoredLocation() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let old = fixture.request.transfer
        let formerExternal = fixture.root.appendingPathComponent("FormerExternalLocation").path
        var original = DataTransferRecord(operationID: old.operationID, mode: .symlink, direction: .migrate,
            appName: old.appName, dataDirType: old.dataDirType, originalPath: old.originalPath,
            activePath: formerExternal, destinationPath: formerExternal, backupPath: old.backupPath,
            sourceIdentity: old.sourceIdentity, backupIdentity: old.backupIdentity,
            phase: .cleanupRequested, baseline: old.baseline)
        original.cleanupParentIdentity = old.cleanupParentIdentity
        try PrivilegedDataCleanup.perform(.init(transfer: original, currentLocation: fixture.request.currentLocation))
        #expect(!FileManager.default.fileExists(atPath: fixture.retained.path))
        #expect(try String(contentsOf: fixture.active.appendingPathComponent("payload")) == "original")
    }

    @Test("Authorization cannot bypass changed content or an absent deletion checkpoint",
          arguments: ["changed-content", "no-checkpoint", "active-is-retained", "active-replaced"])
    func refusesInvalidCleanup(_ scenario: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var transfer = fixture.request.transfer
        var current = fixture.request.currentLocation
        switch scenario {
        case "changed-content": try Data("modified".utf8).write(to: fixture.retained.appendingPathComponent("payload"))
        case "no-checkpoint": transfer.cleanupParentIdentity = nil
        case "active-is-retained": current.activePath = fixture.retained.path
        default:
            try FileManager.default.moveItem(at: fixture.active, to: fixture.root.appendingPathComponent("OriginalCurrentData"))
            try FileManager.default.createDirectory(at: fixture.active, withIntermediateDirectories: false)
        }
        #expect(throws: (any Error).self) {
            try PrivilegedDataCleanup.perform(.init(transfer: transfer, currentLocation: current))
        }
        #expect(FileManager.default.fileExists(atPath: fixture.retained.appendingPathComponent("payload").path))
    }

    @Test("Cleanup diagnostics keep the operation, stage, retained path and native cause")
    func preservesFailureFacts() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let failure = DataCleanupFailure(transfer: fixture.request.transfer, stage: "remove_retained_copy",
            underlying: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)))
        let native = failure as NSError
        let fields = try #require(native.userInfo[OperationBlockage.diagnosticFieldsKey] as? [String: String])
        #expect(fields["blocking_operation_id"] == fixture.request.transfer.operationID.uuidString)
        #expect(fields["cleanup_path"] == fixture.retained.path)
        #expect(fields["cleanup_stage"] == "remove_retained_copy")
        #expect((native.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EPERM))
        #expect(failure.localizedDescription.contains(fixture.retained.path))
        #expect(DataCleanupFailure.isPermissionFailure(POSIXError(.EACCES)))
        #expect(!DataCleanupFailure.isPermissionFailure(POSIXError(.EIO)))
        #expect(!DataCleanupResolution.requiresAdministrator(fixture.request.transfer))
    }

    @Test("Administrator cleanup accepts symlink transfers whose active target is a single regular file")
    func allowsSingleRegularFileActiveTargetForSymlinkTransfer() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("AppPortsDataCleanupFileTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let retained = root.appendingPathComponent("OldPrefs.plist")
        let active = root.appendingPathComponent("CurrentPrefs.plist")
        try Data("prefs".utf8).write(to: retained)
        try Data("prefs".utf8).write(to: active)

        let identity = try DataPathIdentity.capture(retained)
        let baseline = try PropertyListEncoder().encode(TreeCopySession.snapshot(at: retained))
        var transfer = DataTransferRecord(
            mode: .symlink,
            direction: .restore,
            appName: "Example",
            dataDirType: DataDirType.preferences.rawValue,
            originalPath: active.path,
            activePath: active.path,
            destinationPath: active.path,
            backupPath: retained.path,
            sourceIdentity: identity,
            destinationIdentity: try DataPathIdentity.capture(active),
            backupIdentity: identity,
            phase: .cleanupRequested,
            baseline: baseline
        )
        transfer.cleanupParentIdentity = try DataPathIdentity.capture(root)

        try PrivilegedDataCleanup.perform(.init(transfer: transfer, currentLocation: transfer))
        #expect(!FileManager.default.fileExists(atPath: retained.path))
        #expect(try String(contentsOf: active, encoding: .utf8) == "prefs")
    }

    @Test("Administrator cleanup resolves symlinked parent directories the same way DataDirMover records them")
    func acceptsSymlinkedParentDirectoryMatchingDataDirMover() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("AppPortsDataCleanupSymlinkParent-" + UUID().uuidString)
        let realParent = root.appendingPathComponent("RealHome/Library", isDirectory: true)
        let aliasParent = root.appendingPathComponent("HomeAlias")
        try FileManager.default.createDirectory(at: realParent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: aliasParent, withDestinationURL: realParent)
        defer { try? FileManager.default.removeItem(at: root) }

        let retainedThroughAlias = aliasParent.appendingPathComponent("OldCopy")
        let active = root.appendingPathComponent("CurrentData")
        try FileManager.default.createDirectory(at: realParent.appendingPathComponent("OldCopy"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: retainedThroughAlias.appendingPathComponent("payload"))
        try Data("new".utf8).write(to: active.appendingPathComponent("payload"))

        let identity = try DataPathIdentity.capture(retainedThroughAlias)
        let baseline = try PropertyListEncoder().encode(TreeCopySession.snapshot(at: retainedThroughAlias))
        var transfer = DataTransferRecord(
            mode: .symlink,
            direction: .restore,
            appName: "Example",
            dataDirType: DataDirType.logs.rawValue,
            originalPath: active.path,
            activePath: active.path,
            destinationPath: active.path,
            backupPath: retainedThroughAlias.path,
            sourceIdentity: identity,
            destinationIdentity: try DataPathIdentity.capture(active),
            backupIdentity: identity,
            phase: .cleanupRequested,
            baseline: baseline
        )
        // DataDirMover captures cleanupParentIdentity on `retained.deletingLastPathComponent().resolvingSymlinksInPath()`.
        transfer.cleanupParentIdentity = try DataPathIdentity.capture(retainedThroughAlias.deletingLastPathComponent().resolvingSymlinksInPath())

        try PrivilegedDataCleanup.perform(.init(transfer: transfer, currentLocation: transfer))
        #expect(!FileManager.default.fileExists(atPath: realParent.appendingPathComponent("OldCopy").path))
        #expect(try String(contentsOf: active.appendingPathComponent("payload"), encoding: .utf8) == "new")
    }

    @Test("Nested non-user ownership triggers administrator cleanup and pread errors are not masked as sourceChanged")
    func detectsNestedOwnershipAndPreservesRealReadErrno() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("AppPortsDataCleanupNested-" + UUID().uuidString)
        let nestedDir = root.appendingPathComponent("OldCopy/Subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = nestedDir.appendingPathComponent("nested.dat")
        try Data("hello".utf8).write(to: file)

        let oldCopy = root.appendingPathComponent("OldCopy")
        let myUID = geteuid()
        #expect(!DataCleanupResolution.containsEntryRequiringAdministrator(at: oldCopy, currentUID: myUID))
        // Simulating a different effective UID verifies recursive detection of entries owned by another UID (e.g. root).
        #expect(DataCleanupResolution.containsEntryRequiringAdministrator(at: oldCopy, currentUID: myUID &+ 1))

        // Verify FileDataCopyStream preserves non-EINTR pread errno instead of throwing TreeCopyError.sourceChanged.
        let dest = root.appendingPathComponent("dest.dat")
        let destFD = open(dest.path, O_CREAT | O_RDWR | O_TRUNC, 0o600)
        #expect(destFD >= 0)
        defer { if destFD >= 0 { close(destFD) } }
        // Passing an invalid source descriptor (-1) causes pread to fail with EBADF (< 0).
        var stream = FileDataCopyStream(from: -1, to: destFD, size: 16, path: file.path, isCompressed: true)
        do {
            _ = try stream.copyNextChunk()
            Issue.record("Expected pread failure to throw POSIX EBADF")
        } catch let error as TreeCopyError {
            Issue.record("pread error must not be masked as TreeCopyError: \(error)")
        } catch let error as NSError {
            #expect(error.domain == NSPOSIXErrorDomain)
            #expect(error.code == Int(EBADF))
        }
    }
}
