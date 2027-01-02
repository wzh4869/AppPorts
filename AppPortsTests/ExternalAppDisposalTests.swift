import XCTest
@testable import AppPorts

final class ExternalAppDisposalTests: XCTestCase {
    private var root: URL!
    private var local: URL { root.appendingPathComponent("Local", isDirectory: true) }
    private var library: URL { root.appendingPathComponent("External", isDirectory: true) }
    private var appURL: URL { AppSearchExclusionService.library(in: library).appendingPathComponent("Example.app", isDirectory: true) }
    private var app: AppItem { AppItem(name: "Example.app", path: appURL, status: AppStatus.unlinked) }
    private var transfers: AppTransferStore { AppTransferStore(directoryURL: root.appendingPathComponent("transfers")) }
    private var records: AppSearchRecordStore { AppSearchRecordStore(fileURL: root.appendingPathComponent("search.json")) }
    private var trash: URL { root.appendingPathComponent("discarded") }
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = try disposalFixtureRoot()
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        try createApp(at: appURL)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func createApp(at url: URL) throws {
        let contents = url.appendingPathComponent("Contents")
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListEncoder().encode(["CFBundleIdentifier": "org.example.app"])
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    private var signatures: SignatureOperationStore {
        SignatureOperationStore(backupDirectoryURL: root.appendingPathComponent("signatures"))
    }

    private func execute(_ plan: ExternalAppDisposal, running: Bool = false) async throws {
        try await execute(plan, runningApplications: {
            running ? [.init(bundleURL: self.appURL, bundleIdentifier: nil)] : []
        }, trash: { try self.fm.moveItem(at: $0.url, to: self.trash) })
    }

    private func execute(_ plan: ExternalAppDisposal,
                         runningApplications: () -> [AppRunningState.RunningApplication] = { [] },
                         trash: (ExternalTrashTarget) throws -> Void) async throws {
        let mounts = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try await plan.execute(store: transfers, mountStore: mounts, searchStore: records, signatureStore: signatures,
                               runningApplications: runningApplications, trash: trash)
    }

    func testUnlinkedAppInExcludedLibraryMovesToTrashAndRetiresOnlyMatchingRecord() async throws {
        try records.record(name: app.name, localURL: local.appendingPathComponent(app.name),
                           externalURL: appURL, expectsLocalEntry: false)
        let scanned = await AppScanner().scanExternalApps(at: library, localAppsDir: local)
        let row = try XCTUnwrap(scanned.first { $0.path.path == appURL.path })
        let other = library.appendingPathComponent("Other.app")
        try createApp(at: other)
        try records.record(name: other.lastPathComponent, localURL: local.appendingPathComponent(other.lastPathComponent),
                           externalURL: other, expectsLocalEntry: false)
        let plan = try ExternalAppDisposal.prepare(row, library: library, localApps: local,
                                                  additionalLocalApps: [root.appendingPathComponent("Missing")])
        try await execute(plan)
        XCTAssertFalse(fm.fileExists(atPath: appURL.path))
        XCTAssertTrue(fm.fileExists(atPath: trash.appendingPathComponent("Contents/Info.plist").path))
        XCTAssertEqual(try records.records().map(\.externalPath), [other.path])
    }

    func testRunningAndRenamedPortalAreRecheckedAfterConfirmation() async throws {
        let additional = root.appendingPathComponent("Additional")
        try fm.createDirectory(at: additional, withIntermediateDirectories: true)
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local, additionalLocalApps: [additional])
        do { try await execute(plan, running: true); XCTFail("Allowed a running application") }
        catch AppMoverError.appIsRunning {}
        try fm.createSymbolicLink(at: additional.appendingPathComponent("Renamed.app"), withDestinationURL: appURL)
        do { try await execute(plan); XCTFail("Allowed a relinked application") }
        catch ExternalDisposalError.unsafeTarget {}
        XCTAssertTrue(fm.fileExists(atPath: appURL.path))
    }

    func testUnlockedAppLaunchedDuringLegacyLockScanIsRefused() async throws {
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        var callCount = 0
        var trashed = false
        do {
            try await execute(plan, runningApplications: {
                callCount += 1
                return callCount == 2 ? [.init(bundleURL: self.appURL, bundleIdentifier: nil)] : []
            }, trash: { _ in
                trashed = true
                XCTFail("Trashed an application launched during legacy-lock traversal")
            })
            XCTFail("Allowed an application launched during legacy-lock traversal")
        } catch AppMoverError.appIsRunning {}
        XCTAssertEqual(callCount, 2)
        XCTAssertFalse(trashed)
        XCTAssertTrue(fm.fileExists(atPath: appURL.path))
    }

    func testFileReplacementAndOutOfLibraryTargetsAreRefused() async throws {
        XCTAssertThrowsError(try ExternalAppDisposal.prepare(app, library: local, localApps: local))
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        try fm.moveItem(at: appURL, to: library.appendingPathComponent("Original.app"))
        try createApp(at: appURL)
        do { try await execute(plan); XCTFail("Deleted a replacement") }
        catch ExternalDisposalError.unsafeTarget {}
        XCTAssertTrue(fm.fileExists(atPath: appURL.path))
    }

    func testSuiteWithAnExtraFileCannotBeTrashed() async throws {
        let suite = library.appendingPathComponent("Suite")
        try createApp(at: suite.appendingPathComponent("Child.app"))
        let item = AppItem(name: "Suite", path: suite, status: AppStatus.unlinked, containerKind: .singleAppContainer, appCount: 1)
        let plan = try ExternalAppDisposal.prepare(item, library: library, localApps: local)
        let document = suite.appendingPathComponent("Document.txt")
        try Data([1]).write(to: document)
        do { try await execute(plan); XCTFail("Deleted unrelated document") }
        catch ExternalDisposalError.unsafeTarget {}
        XCTAssertThrowsError(try ExternalAppDisposal.prepare(item, library: library, localApps: local))
        XCTAssertEqual(try Data(contentsOf: document), Data([1]))
    }

    func testPendingTransferBlocksDisposalUntilCleanupIsComplete() async throws {
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        var record = AppTransferRecord(operationID: UUID(), appName: app.name, direction: .migrate,
                                       usesFolderOperation: false, sourcePath: local.appendingPathComponent(app.name).path,
                                       destinationPath: appURL.path, sourceIdentity: try DataPathIdentity.capture(appURL),
                                       sourceParentIdentity: try DataPathIdentity.capture(local),
                                       destinationParentIdentity: try DataPathIdentity.capture(appURL.deletingLastPathComponent()),
                                       createdAt: Date(), stagePath: library.appendingPathComponent("stage").path,
                                       portalStagePath: nil, portalKind: nil, protectDestination: false)
        try transfers.save(record)
        do { try await execute(plan); XCTFail("Removed an unfinished transfer's destination") }
        catch ExternalDisposalError.unsafeTarget {}
        XCTAssertTrue(fm.fileExists(atPath: appURL.path))
        record.committedAt = Date()
        record.phase = .committed
        record.signatureFactsCommitted = true
        record.dockSynchronized = true
        record.stagingCleanupComplete = true
        try transfers.save(record)
        try await execute(plan)
        XCTAssertTrue(fm.fileExists(atPath: trash.path))
    }

    func testFailedTrashKeepsProtectionAndSearchRecord() async throws {
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        try records.record(name: app.name, localURL: local.appendingPathComponent(app.name),
                           externalURL: appURL, expectsLocalEntry: false)
        let protection = AppUpdateProtectionStore(transferStore: transfers)
        defer { _ = try? protection.suspend(appURL) }
        try protection.protect(appURL)
        do {
            try await execute(plan, trash: { _ in throw CocoaError(.fileWriteNoPermission) })
            XCTFail("Ignored a failed trash operation")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteNoPermission) }
        XCTAssertTrue(fm.fileExists(atPath: appURL.path))
        XCTAssertEqual(try records.records().count, 1)
        XCTAssertEqual(try fm.attributesOfItem(atPath: appURL.path)[.immutable] as? Bool, true)
    }

    /// AppPorts 1.9.0 ran `chflags -R uchg` without saving a protection record.
    func testUnrecordedLegacyLockIsRestoredOnFailureAndReleasedForTrash() async throws {
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        let locked = [plist, plist.deletingLastPathComponent(), appURL]
        defer { for url in locked.reversed() { _ = lchflags(url.path, 0) } }
        for url in locked { XCTAssertEqual(lchflags(url.path, UInt32(UF_IMMUTABLE)), 0) }
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        let protection = AppUpdateProtectionStore(transferStore: transfers)

        do { try await execute(plan, running: true); XCTFail("Allowed a running application") }
        catch AppMoverError.appIsRunning {}
        XCTAssertTrue(try protection.inventory().records.isEmpty)

        do {
            try await execute(plan, trash: { _ in throw CocoaError(.fileWriteNoPermission) })
            XCTFail("Ignored a failed trash operation")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteNoPermission) }
        for url in locked {
            XCTAssertEqual(try fm.attributesOfItem(atPath: url.path)[.immutable] as? Bool, true, url.lastPathComponent)
        }

        try await execute(plan)
        XCTAssertFalse(fm.fileExists(atPath: appURL.path))
        XCTAssertEqual(try fm.attributesOfItem(atPath: trash.path)[.immutable] as? Bool, false)
        XCTAssertTrue(try protection.inventory().records.isEmpty)
    }

    func testRecordForARenamedSuiteMemberDoesNotBlockDisposal() async throws {
        let suite = library.appendingPathComponent("Suite")
        try createApp(at: suite.appendingPathComponent("Tool 2026.app"))
        try records.record(name: "Tool 2025", localURL: local.appendingPathComponent("Suite/Tool 2025.app"),
                           externalURL: suite.appendingPathComponent("Tool 2025.app"), expectsLocalEntry: false)
        let item = AppItem(name: "Suite", path: suite, status: AppStatus.unlinked, containerKind: .singleAppContainer, appCount: 1)
        let plan = try ExternalAppDisposal.prepare(item, library: library, localApps: local)
        try await execute(plan)
        XCTAssertFalse(fm.fileExists(atPath: suite.path))
        XCTAssertTrue(try records.records().isEmpty)
    }

    func testRecordFromAnotherVolumeIsKeptAndItsLiveEntryStillBlocksDisposal() async throws {
        let entry = root.appendingPathComponent("Elsewhere/Example.app")
        let record = AppSearchRecord(name: app.name, localPath: entry.path, externalPath: appURL.path,
                                     volumeUUID: UUID().uuidString, expectsLocalEntry: true)
        try JSONEncoder().encode([record]).write(to: records.storageURL)
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)

        try fm.createDirectory(at: entry.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: entry, withDestinationURL: appURL)
        do { try await execute(plan); XCTFail("Deleted an application that still has a local entry") }
        catch ExternalDisposalError.unsafeTarget {}
        XCTAssertTrue(fm.fileExists(atPath: appURL.path))

        try fm.removeItem(at: entry)
        try await execute(plan)
        XCTAssertFalse(fm.fileExists(atPath: appURL.path))
        XCTAssertEqual(try records.records(), [record])
    }

    func testCancellationWhileUnlockedRestoresProtection() async throws {
        let protection = AppUpdateProtectionStore(transferStore: transfers)
        try protection.protect(appURL)
        defer { _ = try? protection.suspend(appURL) }
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        let disposal = Task {
            var checks = 0
            try await execute(plan, runningApplications: {
                checks += 1
                if checks == 2 {
                    XCTAssertEqual(try? self.fm.attributesOfItem(atPath: self.appURL.path)[.immutable] as? Bool, false)
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                return []
            }, trash: { _ in XCTFail("Trashed a cancelled application") })
        }
        do { try await disposal.value; XCTFail("Ignored cancellation") }
        catch is CancellationError {}
        XCTAssertEqual(try fm.attributesOfItem(atPath: appURL.path)[.immutable] as? Bool, true)
        XCTAssertEqual(try protection.inventory().records.count, 1)
    }

    func testCancellationDuringTrashStillRetiresRecords() async throws {
        let protection = AppUpdateProtectionStore(transferStore: transfers)
        try protection.protect(appURL)
        try records.record(name: app.name, localURL: local.appendingPathComponent(app.name),
                           externalURL: appURL, expectsLocalEntry: false)
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        try await Task {
            try await execute(plan, trash: {
                withUnsafeCurrentTask { $0?.cancel() }
                try self.fm.moveItem(at: $0.url, to: self.trash)
            })
        }.value
        XCTAssertTrue(fm.fileExists(atPath: trash.path))
        XCTAssertTrue(try protection.inventory().records.isEmpty)
        XCTAssertTrue(try records.records().isEmpty)
    }

    private func signatureOperation(at url: URL, phase: SignatureOperationRecord.Phase,
                                    parent: URL? = nil) throws -> SignatureOperationRecord {
        let id = UUID()
        return SignatureOperationRecord(
            id: id, kind: .sign, createdAt: Date(), applicationPath: url.path,
            applicationIdentity: try DataPathIdentity.capture(url),
            applicationParentIdentity: try DataPathIdentity.capture(parent ?? url.deletingLastPathComponent()),
            version: SignatureAppVersion(bundleIdentifier: "org.example.app", buildVersion: "1", shortVersion: "1"),
            originalFingerprint: "synthetic",
            directoryPath: url.deletingLastPathComponent().appendingPathComponent(".AppPorts-signature-" + id.uuidString).path,
            phase: phase)
    }

    func testUnfinishedSignatureOperationBlocksDisposalUntilItEnds() async throws {
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        // Cleanup after a committed signature still needs the application at its path.
        for phase in [SignatureOperationRecord.Phase.preparing, .prepared, .switching, .committed, .cleaning, .cancelling] {
            let record = try signatureOperation(at: appURL, phase: phase)
            try signatures.write(record)
            do { try await execute(plan); XCTFail("Stranded a signature operation in phase \(phase)") }
            catch let error as OperationBlockage { XCTAssertEqual(error.blockingOperationID, record.id) }
            XCTAssertTrue(fm.fileExists(atPath: appURL.path))
            try signatures.remove(record)
        }
        try signatures.write(signatureOperation(at: appURL, phase: .abandoned))
        try await execute(plan)
        XCTAssertFalse(fm.fileExists(atPath: appURL.path))
    }

    func testUnfinishedSignatureOperationInsideASuiteBlocksDisposal() async throws {
        let suite = library.appendingPathComponent("Suite")
        let member = suite.appendingPathComponent("Child.app")
        try createApp(at: member)
        let item = AppItem(name: "Suite", path: suite, status: AppStatus.unlinked, containerKind: .singleAppContainer, appCount: 1)
        let plan = try ExternalAppDisposal.prepare(item, library: library, localApps: local)
        try signatures.write(signatureOperation(at: member, phase: .prepared))
        do { try await execute(plan); XCTFail("Stranded a signature operation") }
        catch is OperationBlockage {}
        XCTAssertTrue(fm.fileExists(atPath: member.path))
    }

    /// An operation that can no longer finish must not make the app permanently undeletable.
    func testSignatureOperationForAnotherInstallationDoesNotBlockDisposal() async throws {
        try signatures.write(signatureOperation(at: appURL, phase: .committed, parent: local))
        try signatures.write(signatureOperation(at: appURL, phase: .prepared))
        try fm.moveItem(at: appURL, to: root.appendingPathComponent("Earlier.app"))
        try createApp(at: appURL)
        try await execute(ExternalAppDisposal.prepare(app, library: library, localApps: local))
        XCTAssertFalse(fm.fileExists(atPath: appURL.path))
    }

    func testUnreadableSignatureRecordForTheAppBlocksDisposal() async throws {
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        try fm.createDirectory(at: signatures.directoryURL, withIntermediateDirectories: true)
        try PropertyListEncoder().encode(["applicationPath": appURL.path])
            .write(to: signatures.directoryURL.appendingPathComponent(UUID().uuidString + ".plist"))
        do { try await execute(plan); XCTFail("Ignored an unreadable signature record") }
        catch let error as OperationBlockage { XCTAssertEqual(error.reason, .signatureRecordUnreadable) }
        XCTAssertTrue(fm.fileExists(atPath: appURL.path))
    }
}
