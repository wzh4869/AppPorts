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

    func testCoordinatedDisposalTrashesSelectedRemnantsUnloadsAgentAndReportsPartialFailure() async throws {
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let lib = home.appendingPathComponent("Library", isDirectory: true)
        let cache = lib.appendingPathComponent("Caches/org.example.app", isDirectory: true)
        let failingPref = lib.appendingPathComponent("Preferences/org.example.app.plist")
        let agent = lib.appendingPathComponent("LaunchAgents/org.example.app.plist")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("c".utf8).write(to: cache.appendingPathComponent("f"))
        try fm.createDirectory(at: failingPref.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("p".utf8).write(to: failingPref)
        try fm.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
        let agentData = try PropertyListSerialization.data(fromPropertyList: ["Label": "org.example.app"], format: .xml, options: 0)
        try agentData.write(to: agent)

        let mounts = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let disposal = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        let scanner = AppRemnantScanner(environment: .init(
            homeDir: home, darwinCacheRoot: nil, darwinTempRoot: nil,
            systemLibraryRoot: root.appendingPathComponent("SysLib"),
            sharedUsersRoot: root.appendingPathComponent("Shared"),
            receiptsRoot: root.appendingPathComponent("Receipts"),
            localAppsRoots: [local], externalLibraryRoot: library, externalApps: [],
            mountStore: mounts, transferStore: transfers,
            workspaceLookup: { _ in nil }, runner: ProcessCommandRunner(), measureSizes: true
        ))
        let plan = await scanner.scan(for: app, externalDisposal: disposal)
        XCTAssertEqual(plan.defaultSelectedIDs.count, 3)

        var unloadedLabels: [String] = []
        let localTrashDir = root.appendingPathComponent("local-trash", isDirectory: true)
        try fm.createDirectory(at: localTrashDir, withIntermediateDirectories: true)

        let report = try await disposal.execute(
            selectedCandidateIDs: plan.defaultSelectedIDs,
            plan: plan,
            store: transfers,
            mountStore: mounts,
            searchStore: records,
            signatureStore: signatures,
            homeDir: home,
            workspaceLookup: { _ in nil },
            runningApplications: { [] },
            checkWriters: { _ in },
            unloadLaunchAgent: { label, _ in
                if let label { unloadedLabels.append(label) }
                return true
            },
            trashExternal: { try self.fm.moveItem(at: $0.url, to: self.trash) },
            trashLocal: { target in
                if target.url.lastPathComponent == "org.example.app.plist",
                   target.url.path.contains("/Preferences/") {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try self.fm.moveItem(at: target.url, to: localTrashDir.appendingPathComponent(target.url.lastPathComponent))
            }
        )

        XCTAssertTrue(report.trashedExternalApp)
        XCTAssertFalse(fm.fileExists(atPath: appURL.path))
        XCTAssertFalse(fm.fileExists(atPath: cache.path))
        XCTAssertFalse(fm.fileExists(atPath: agent.path))
        XCTAssertTrue(fm.fileExists(atPath: failingPref.path))
        XCTAssertEqual(unloadedLabels, ["org.example.app"])
        XCTAssertEqual(report.failedRemnants.map(\.path.lastPathComponent), ["org.example.app.plist"])
    }

    func testSurvivingLocalCopyAppearingAfterConfirmationSkipsLocalCleanup() async throws {
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let cache = home.appendingPathComponent("Library/Caches/org.example.app", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let mounts = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let disposal = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        let scanner = AppRemnantScanner(environment: .init(
            homeDir: home, darwinCacheRoot: nil, darwinTempRoot: nil,
            systemLibraryRoot: root.appendingPathComponent("SysLib"),
            sharedUsersRoot: root.appendingPathComponent("Shared"),
            receiptsRoot: root.appendingPathComponent("Receipts"),
            localAppsRoots: [local], externalLibraryRoot: library, externalApps: [],
            mountStore: mounts, transferStore: transfers,
            workspaceLookup: { _ in nil }, runner: ProcessCommandRunner(), measureSizes: false
        ))
        let plan = await scanner.scan(for: app, externalDisposal: disposal)
        XCTAssertEqual(plan.defaultSelectedIDs.count, 1)

        // User reinstalls the same app locally before clicking confirm.
        try createApp(at: local.appendingPathComponent("Example.app"))

        let report = try await disposal.execute(
            selectedCandidateIDs: plan.defaultSelectedIDs,
            plan: plan,
            store: transfers,
            mountStore: mounts,
            searchStore: records,
            signatureStore: signatures,
            homeDir: home,
            workspaceLookup: { _ in nil },
            runningApplications: { [] },
            checkWriters: { _ in },
            trashExternal: { try self.fm.moveItem(at: $0.url, to: self.trash) },
            trashLocal: { _ in XCTFail("Must not trash local cache when a surviving local copy appeared") }
        )

        XCTAssertTrue(report.trashedExternalApp)
        XCTAssertTrue(fm.fileExists(atPath: cache.path))
        XCTAssertFalse(report.failedRemnants.isEmpty)
    }

    func testCoordinatedDisposalEmitsOrderedProgressAndPerItemOutcomes() async throws {
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let lib = home.appendingPathComponent("Library", isDirectory: true)
        let cache = lib.appendingPathComponent("Caches/org.example.app", isDirectory: true)
        let pref = lib.appendingPathComponent("Preferences/org.example.app.plist")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("c".utf8).write(to: cache.appendingPathComponent("file"))
        try fm.createDirectory(at: pref.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("p".utf8).write(to: pref)

        let mounts = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let disposal = try ExternalAppDisposal.prepare(app, library: library, localApps: local)
        let scanner = AppRemnantScanner(environment: .init(
            homeDir: home, darwinCacheRoot: nil, darwinTempRoot: nil,
            systemLibraryRoot: root.appendingPathComponent("SysLib"),
            sharedUsersRoot: root.appendingPathComponent("Shared"),
            receiptsRoot: root.appendingPathComponent("Receipts"),
            localAppsRoots: [local], externalLibraryRoot: library, externalApps: [],
            mountStore: mounts, transferStore: transfers,
            workspaceLookup: { _ in nil }, runner: ProcessCommandRunner(), measureSizes: false
        ))
        let plan = await scanner.scan(for: app, externalDisposal: disposal)
        XCTAssertEqual(plan.defaultSelectedIDs.count, 2)

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var snapshots: [ExternalAppDisposalProgress] = []
            func append(_ value: ExternalAppDisposalProgress) {
                lock.lock(); defer { lock.unlock() }
                snapshots.append(value)
            }
        }
        let collector = Collector()
        let localTrashDir = root.appendingPathComponent("progress-trash", isDirectory: true)
        try fm.createDirectory(at: localTrashDir, withIntermediateDirectories: true)

        _ = try await disposal.execute(
            selectedCandidateIDs: plan.defaultSelectedIDs,
            plan: plan,
            store: transfers,
            mountStore: mounts,
            searchStore: records,
            signatureStore: signatures,
            homeDir: home,
            workspaceLookup: { _ in nil },
            runningApplications: { [] },
            checkWriters: { _ in },
            trashExternal: { try self.fm.moveItem(at: $0.url, to: self.trash) },
            trashLocal: { target in
                if target.url.lastPathComponent == "org.example.app.plist" {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try self.fm.moveItem(at: target.url, to: localTrashDir.appendingPathComponent(target.url.lastPathComponent))
            },
            onProgress: { collector.append($0) }
        )

        let snapshots = collector.snapshots
        XCTAssertEqual(snapshots.first?.stage, .verifying)
        XCTAssertTrue(snapshots.contains { $0.stage == .trashingExternalApp })
        let remnantStages = snapshots.compactMap { snap -> Int? in
            if case .trashingRemnant(_, _, let idx, let total) = snap.stage {
                XCTAssertEqual(total, 2)
                return idx
            }
            return nil
        }
        XCTAssertEqual(remnantStages, [1, 2])
        let last = try XCTUnwrap(snapshots.last)
        XCTAssertEqual(last.stage, .finalizing)
        XCTAssertEqual(last.completedUnits, 3)
        XCTAssertEqual(last.totalUnits, 3)
        XCTAssertEqual(last.itemOutcomes[ExternalAppDisposalProgress.externalAppKey], .succeeded)
        XCTAssertEqual(last.itemOutcomes[cache.standardizedFileURL.path], .succeeded)
        if case .failed = last.itemOutcomes[pref.standardizedFileURL.path] {
            // expected
        } else {
            XCTFail("Expected failed outcome for preferences plist")
        }
    }

    private func createStubPortal(at localURL: URL, pointingTo externalURL: URL, bundleID: String = "org.example.app") throws {
        let contents = localURL.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try PropertyListEncoder().encode([
            "CFBundleIdentifier": "\(bundleID).appports.stub",
            "AppPortsTargetBundleIdentifier": bundleID
        ]).write(to: contents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: macOS.appendingPathComponent("launcher"))
        try Data(externalURL.path.utf8).write(to: resources.appendingPathComponent("real_app_path.txt"))
    }

    private func createHybridPortal(at localURL: URL, pointingTo externalURL: URL, bundleID: String = "org.example.app") throws {
        let contents = localURL.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListEncoder().encode(["CFBundleIdentifier": bundleID])
            .write(to: contents.appendingPathComponent("Info.plist"))
        let marker: [String: Any] = ["externalPath": externalURL.path]
        let markerData = try PropertyListSerialization.data(fromPropertyList: marker, format: .xml, options: 0)
        try markerData.write(to: contents.appendingPathComponent(AppMigrationService.hybridPortalMarkerName))
    }

    private func createFolderMirror(at localFolder: URL, pointingTo externalFolder: URL, childAppName: String) throws {
        try fm.createDirectory(at: localFolder, withIntermediateDirectories: true)
        let marker: [String: Any] = ["externalPath": externalFolder.path]
        let markerData = try PropertyListSerialization.data(fromPropertyList: marker, format: .xml, options: 0)
        try markerData.write(to: localFolder.appendingPathComponent(AppMigrationService.folderPortalMarkerName))
        try createStubPortal(
            at: localFolder.appendingPathComponent(childAppName, isDirectory: true),
            pointingTo: externalFolder.appendingPathComponent(childAppName, isDirectory: true)
        )
    }

    func testLinkedAppDisposalCoversSymlinkStubHybridAndFolderMirror() async throws {
        // 1. Whole-app symlink
        let symLocal = local.appendingPathComponent("Example.app")
        try fm.createSymbolicLink(at: symLocal, withDestinationURL: appURL)
        try records.record(name: app.name, localURL: symLocal, externalURL: appURL, expectsLocalEntry: true)
        let symItem = AppItem(name: app.name, path: appURL, status: AppStatus.linked)
        let symDisposal = try ExternalAppDisposal.prepareLinked(
            symItem, library: library, localApps: local, searchStore: records
        )
        let mounts = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let symPlan = ExternalAppDisposalPlan(
            kind: symDisposal.disposalKind,
            externalDisposal: symDisposal,
            app: symItem,
            identity: nil,
            survivingCopy: .none,
            officialUninstallerVendor: nil,
            candidates: [],
            mountedVolumes: [],
            isMultiAppFolderSkipped: false
        )
        let trashedDir = root.appendingPathComponent("linked-trash", isDirectory: true)
        try fm.createDirectory(at: trashedDir, withIntermediateDirectories: true)
        let symReport = try await symDisposal.execute(
            selectedCandidateIDs: [],
            plan: symPlan,
            store: transfers,
            mountStore: mounts,
            searchStore: records,
            signatureStore: signatures,
            runningApplications: { [] },
            checkWritePermission: { _ in },
            homebrewRouting: nil,
            trashExternal: { try self.fm.moveItem(at: $0.url, to: trashedDir.appendingPathComponent("ext-\(UUID().uuidString)")) },
            trashLocal: { try self.fm.moveItem(at: $0.url, to: trashedDir.appendingPathComponent("loc-\(UUID().uuidString)")) }
        )
        XCTAssertTrue(symReport.trashedExternalApp)
        XCTAssertEqual(symReport.trashedLocalPortalPaths.map(\.path), [symLocal.standardizedFileURL.path])
        XCTAssertFalse(fm.fileExists(atPath: appURL.path))
        XCTAssertFalse(fm.fileExists(atPath: symLocal.path))

        // 2. Stub Portal
        let stubExt = library.appendingPathComponent("StubApp.app", isDirectory: true)
        let stubLocal = local.appendingPathComponent("StubApp.app", isDirectory: true)
        try createApp(at: stubExt)
        try createStubPortal(at: stubLocal, pointingTo: stubExt)
        let stubItem = AppItem(name: "StubApp.app", path: stubExt, status: AppStatus.linked)
        let stubDisposal = try ExternalAppDisposal.prepareLinked(
            stubItem, library: library, localApps: local, searchStore: records
        )
        XCTAssertEqual(stubDisposal.localPortalURLs.map(\.path), [stubLocal.standardizedFileURL.path])

        // 3. Transparent Hybrid Portal
        let hybridExt = library.appendingPathComponent("HybridApp.app", isDirectory: true)
        let hybridLocal = local.appendingPathComponent("HybridApp.app", isDirectory: true)
        try createApp(at: hybridExt)
        try createHybridPortal(at: hybridLocal, pointingTo: hybridExt)
        let hybridItem = AppItem(name: "HybridApp.app", path: hybridExt, status: AppStatus.linked)
        let hybridDisposal = try ExternalAppDisposal.prepareLinked(
            hybridItem, library: library, localApps: local, searchStore: records
        )
        XCTAssertEqual(hybridDisposal.localPortalURLs.map(\.path), [hybridLocal.standardizedFileURL.path])

        // 4. Single-app Folder Mirror + personal file guard
        let mirrorExt = library.appendingPathComponent("MirrorSuite", isDirectory: true)
        let mirrorLocal = local.appendingPathComponent("MirrorSuite", isDirectory: true)
        try createApp(at: mirrorExt.appendingPathComponent("Child.app", isDirectory: true))
        try createFolderMirror(at: mirrorLocal, pointingTo: mirrorExt, childAppName: "Child.app")
        let mirrorItem = AppItem(
            name: "MirrorSuite",
            path: mirrorExt,
            status: AppStatus.linked,
            containerKind: .singleAppContainer,
            appCount: 1
        )
        let mirrorDisposal = try ExternalAppDisposal.prepareLinked(
            mirrorItem, library: library, localApps: local, searchStore: records
        )
        XCTAssertEqual(mirrorDisposal.localPortalURLs.map(\.path), [mirrorLocal.standardizedFileURL.path])

        // Adding a personal file inside the local mirror blocks disposal.
        try Data("keep".utf8).write(to: mirrorLocal.appendingPathComponent("notes.txt"))
        XCTAssertThrowsError(
            try ExternalAppDisposal.prepareLinked(mirrorItem, library: library, localApps: local, searchStore: records)
        )
    }

    func testLinkedAppWritePermissionFailureAndUnexpectedPortalProtectExternalApp() async throws {
        let portal = local.appendingPathComponent("Example.app")
        try createStubPortal(at: portal, pointingTo: appURL)
        let item = AppItem(name: app.name, path: appURL, status: AppStatus.linked)
        let disposal = try ExternalAppDisposal.prepareLinked(item, library: library, localApps: local, searchStore: records)
        let mounts = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let plan = ExternalAppDisposalPlan(
            kind: disposal.disposalKind,
            externalDisposal: disposal,
            app: item,
            identity: nil,
            survivingCopy: .none,
            officialUninstallerVendor: nil,
            candidates: [],
            mountedVolumes: [],
            isMultiAppFolderSkipped: false
        )
        var externalTrashed = false
        do {
            _ = try await disposal.execute(
                selectedCandidateIDs: [],
                plan: plan,
                store: transfers,
                mountStore: mounts,
                searchStore: records,
                signatureStore: signatures,
                runningApplications: { [] },
                checkWritePermission: { _ in throw CocoaError(.fileWriteNoPermission) },
                homebrewRouting: nil,
                trashExternal: { _ in externalTrashed = true },
                trashLocal: { _ in }
            )
            XCTFail("Should fail before trashing external app when local write permission check throws")
        } catch {}
        XCTAssertFalse(externalTrashed)
        XCTAssertTrue(fm.fileExists(atPath: appURL.path))
        XCTAssertTrue(fm.fileExists(atPath: portal.path))

        // Unexpected second portal appearing after prepare blocks execution.
        let extraPortal = local.appendingPathComponent("Duplicate.app")
        try fm.createSymbolicLink(at: extraPortal, withDestinationURL: appURL)
        do {
            _ = try await disposal.execute(
                selectedCandidateIDs: [],
                plan: plan,
                store: transfers,
                mountStore: mounts,
                searchStore: records,
                signatureStore: signatures,
                runningApplications: { [] },
                checkWritePermission: { _ in },
                homebrewRouting: nil,
                trashExternal: { _ in externalTrashed = true },
                trashLocal: { _ in }
            )
            XCTFail("Should refuse when an unexpected portal appeared")
        } catch ExternalDisposalError.unsafeTarget {}
        XCTAssertFalse(externalTrashed)
    }

    func testLinkedAppEmitsOrderedProgressIncludingLocalPortal() async throws {
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let cache = home.appendingPathComponent("Library/Caches/org.example.app", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("c".utf8).write(to: cache.appendingPathComponent("blob"))

        let portal = local.appendingPathComponent("Example.app")
        try createStubPortal(at: portal, pointingTo: appURL)
        let item = AppItem(name: app.name, path: appURL, status: AppStatus.linked)
        let disposal = try ExternalAppDisposal.prepareLinked(item, library: library, localApps: local, searchStore: records)
        let mounts = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let env = AppRemnantScanner.Environment(
            homeDir: home,
            darwinCacheRoot: nil,
            darwinTempRoot: nil,
            systemLibraryRoot: root.appendingPathComponent("SysLib"),
            sharedUsersRoot: root.appendingPathComponent("Shared"),
            receiptsRoot: root.appendingPathComponent("Receipts"),
            localAppsRoots: [local],
            externalLibraryRoot: library,
            externalApps: [item],
            mountStore: mounts,
            transferStore: transfers,
            workspaceLookup: { _ in nil },
            runner: ProcessCommandRunner(),
            measureSizes: false
        )
        let plan = await AppRemnantScanner(environment: env).scan(for: item, externalDisposal: disposal)
        XCTAssertEqual(plan.survivingCopy, .none)
        XCTAssertEqual(plan.defaultSelectedIDs, [cache.standardizedFileURL.path])

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var stages: [ExternalAppDisposalProgress.Stage] = []
            func append(_ s: ExternalAppDisposalProgress.Stage) {
                lock.lock(); defer { lock.unlock() }
                stages.append(s)
            }
        }
        let collector = Collector()
        let outDir = root.appendingPathComponent("linked-progress-trash", isDirectory: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        _ = try await disposal.execute(
            selectedCandidateIDs: plan.defaultSelectedIDs,
            plan: plan,
            store: transfers,
            mountStore: mounts,
            searchStore: records,
            signatureStore: signatures,
            homeDir: home,
            workspaceLookup: { _ in nil },
            runningApplications: { [] },
            checkWriters: { _ in },
            checkWritePermission: { _ in },
            homebrewRouting: nil,
            trashExternal: { try self.fm.moveItem(at: $0.url, to: outDir.appendingPathComponent("ext")) },
            trashLocal: { try self.fm.moveItem(at: $0.url, to: outDir.appendingPathComponent("loc-\(UUID().uuidString)")) },
            onProgress: { collector.append($0.stage) }
        )

        let verifyIdx = try XCTUnwrap(collector.stages.firstIndex { $0 == .verifying })
        let extIdx = try XCTUnwrap(collector.stages.firstIndex { $0 == .trashingExternalApp })
        let portalIdx = try XCTUnwrap(collector.stages.firstIndex {
            if case .trashingLocalPortal(_, 1, 1) = $0 { return true }
            return false
        })
        let remIdx = try XCTUnwrap(collector.stages.firstIndex {
            if case .trashingRemnant(_, _, 1, 1) = $0 { return true }
            return false
        })
        let finIdx = try XCTUnwrap(collector.stages.firstIndex { $0 == .finalizing })
        XCTAssertTrue(verifyIdx < extIdx && extIdx < portalIdx && portalIdx < remIdx && remIdx < finIdx)
    }

    func testPureLocalAppDisposalSucceedsAndRefusesProtectedTargets() async throws {
        let localAppURL = local.appendingPathComponent("LocalOnlyTest.app", isDirectory: true)
        try createApp(at: localAppURL)
        let localItem = AppItem(name: "LocalOnlyTest.app", path: localAppURL, status: AppStatus.local)
        let disposal = try ExternalAppDisposal.prepareLocal(localItem, localApps: local)
        XCTAssertEqual(disposal.disposalKind, .localApp)

        let mounts = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let plan = ExternalAppDisposalPlan(
            kind: .localApp,
            externalDisposal: disposal,
            app: localItem,
            identity: nil,
            survivingCopy: .none,
            officialUninstallerVendor: nil,
            candidates: [],
            mountedVolumes: [],
            isMultiAppFolderSkipped: false
        )
        let outDir = root.appendingPathComponent("local-trash", isDirectory: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        let report = try await disposal.execute(
            selectedCandidateIDs: [],
            plan: plan,
            store: transfers,
            mountStore: mounts,
            searchStore: records,
            signatureStore: signatures,
            runningApplications: { [] },
            checkWritePermission: { _ in },
            homebrewRouting: nil,
            trashExternal: { _ in XCTFail("Should not call trashExternal for pure local app") },
            trashLocal: { try self.fm.moveItem(at: $0.url, to: outDir.appendingPathComponent("local")) }
        )
        XCTAssertTrue(report.trashedExternalApp)
        XCTAssertFalse(fm.fileExists(atPath: localAppURL.path))

        // Refuse system app, AppPorts itself, and managed portals
        let sysItem = AppItem(name: "LocalOnlyTest.app", path: localAppURL, status: AppStatus.local, isSystemApp: true)
        XCTAssertThrowsError(try ExternalAppDisposal.prepareLocal(sysItem, localApps: local))

        let selfApp = local.appendingPathComponent("AppPorts.app", isDirectory: true)
        try fm.createDirectory(at: selfApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(["CFBundleIdentifier": "com.shimoko.AppPorts"])
            .write(to: selfApp.appendingPathComponent("Contents/Info.plist"))
        let selfItem = AppItem(name: "AppPorts.app", path: selfApp, status: AppStatus.local)
        XCTAssertThrowsError(try ExternalAppDisposal.prepareLocal(selfItem, localApps: local))

        let portalURL = local.appendingPathComponent("Portal.app", isDirectory: true)
        try createStubPortal(at: portalURL, pointingTo: appURL)
        let portalItem = AppItem(name: "Portal.app", path: portalURL, status: AppStatus.local)
        XCTAssertThrowsError(try ExternalAppDisposal.prepareLocal(portalItem, localApps: local))
    }

    func testLinkedAppPlanMeasuresLocalPortalSizesWithoutFollowingSymlinks() async throws {
        // 1. Stub portal with a local payload file should measure only its local bytes.
        let stubExt = library.appendingPathComponent("SizedStub.app", isDirectory: true)
        let stubLocal = local.appendingPathComponent("SizedStub.app", isDirectory: true)
        try createApp(at: stubExt)
        try Data(repeating: 0xAA, count: 8192).write(to: stubExt.appendingPathComponent("Contents/payload.bin"))
        try createStubPortal(at: stubLocal, pointingTo: stubExt)
        let iconData = Data(repeating: 0xBB, count: 4096)
        try iconData.write(to: stubLocal.appendingPathComponent("Contents/Resources/icon.bin"))

        let stubItem = AppItem(name: "SizedStub.app", path: stubExt, status: AppStatus.linked)
        let stubDisposal = try ExternalAppDisposal.prepareLinked(
            stubItem, library: library, localApps: local, searchStore: records
        )
        let mounts = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let env = AppRemnantScanner.Environment(
            homeDir: root.appendingPathComponent("EmptyHome", isDirectory: true),
            darwinCacheRoot: nil,
            darwinTempRoot: nil,
            systemLibraryRoot: root.appendingPathComponent("SysLib"),
            sharedUsersRoot: root.appendingPathComponent("Shared"),
            receiptsRoot: root.appendingPathComponent("Receipts"),
            localAppsRoots: [local],
            externalLibraryRoot: library,
            externalApps: [stubItem],
            mountStore: mounts,
            transferStore: transfers,
            workspaceLookup: { _ in nil },
            runner: ProcessCommandRunner(),
            measureSizes: true
        )
        let stubPlan = await AppRemnantScanner(environment: env).scan(for: stubItem, externalDisposal: stubDisposal)
        let stubMeasured = try XCTUnwrap(stubPlan.localPortalSizes[stubLocal.standardizedFileURL.path])
        let expectedLocalBytes = try [
            stubLocal.appendingPathComponent("Contents/Info.plist"),
            stubLocal.appendingPathComponent("Contents/MacOS/launcher"),
            stubLocal.appendingPathComponent("Contents/Resources/real_app_path.txt"),
            stubLocal.appendingPathComponent("Contents/Resources/icon.bin")
        ].reduce(Int64(0)) { sum, url in
            let size = try fm.attributesOfItem(atPath: url.path)[.size] as? Int64 ?? 0
            return sum + size
        }
        XCTAssertEqual(stubMeasured, expectedLocalBytes)
        XCTAssertEqual(stubPlan.totalLocalPortalBytes, expectedLocalBytes)
        XCTAssertNotNil(stubPlan.formattedLocalPortalSize(for: stubLocal))

        // 2. Whole-app symlink portal must measure 0 bytes (never double-count external bundle).
        let symExt = library.appendingPathComponent("SizedSymlink.app", isDirectory: true)
        let symLocal = local.appendingPathComponent("SizedSymlink.app", isDirectory: true)
        try createApp(at: symExt)
        try Data(repeating: 0xCC, count: 16384).write(to: symExt.appendingPathComponent("Contents/big.bin"))
        try fm.createSymbolicLink(at: symLocal, withDestinationURL: symExt)
        let symItem = AppItem(name: "SizedSymlink.app", path: symExt, status: AppStatus.linked)
        let symDisposal = try ExternalAppDisposal.prepareLinked(
            symItem, library: library, localApps: local, searchStore: records
        )
        let symPlan = await AppRemnantScanner(environment: env).scan(for: symItem, externalDisposal: symDisposal)
        XCTAssertEqual(symPlan.localPortalSizes[symLocal.standardizedFileURL.path], 0)
        XCTAssertEqual(symPlan.totalLocalPortalBytes, 0)
    }

    func testResolveOwningLibrarySupportsSameVolumeLegacyLocationsAndRejectsUnrelatedPaths() throws {
        let volA = root.appendingPathComponent("VolA", isDirectory: true)
        let volB = root.appendingPathComponent("VolB", isDirectory: true)
        let activeDrive = volA.appendingPathComponent("appdisks", isDirectory: true)
        let directApp = AppSearchExclusionService.library(in: activeDrive).appendingPathComponent("Direct.app", isDirectory: true)
        let rootExcludedApp = AppSearchExclusionService.library(in: volA).appendingPathComponent("OpenNavo.app", isDirectory: true)
        let rootAppsDirApp = volA.appendingPathComponent("Applications/RootApp.app", isDirectory: true)
        let rootDirectApp = volA.appendingPathComponent("RootDirect.app", isDirectory: true)
        let legacySubLibrary = volA.appendingPathComponent("old_apps", isDirectory: true)
        let legacySubApp = AppSearchExclusionService.library(in: legacySubLibrary).appendingPathComponent("LegacySub.app", isDirectory: true)
        let randomDirApp = volA.appendingPathComponent("RandomFolder/Random.app", isDirectory: true)
        let foreignVolApp = AppSearchExclusionService.library(in: volB).appendingPathComponent("Foreign.app", isDirectory: true)
        let symlinkParent = volA.appendingPathComponent("SymlinkHost", isDirectory: true)
        let symlinkExcluded = AppSearchExclusionService.library(in: symlinkParent)
        let symlinkedApp = symlinkExcluded.appendingPathComponent("OpenNavo.app", isDirectory: true)

        for appDir in [directApp, rootExcludedApp, rootAppsDirApp, rootDirectApp, legacySubApp, randomDirApp, foreignVolApp] {
            try createApp(at: appDir)
        }
        try fm.createDirectory(at: symlinkParent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkExcluded, withDestinationURL: AppSearchExclusionService.library(in: volA))

        let resolver: (URL) -> URL? = { url in
            let path = url.standardizedFileURL.path
            if path == volA.path || path.hasPrefix(volA.path + "/") { return volA }
            if path == volB.path || path.hasPrefix(volB.path + "/") { return volB }
            return nil
        }

        // 1. Direct match on the registered subdirectory library.
        XCTAssertEqual(
            ExternalAppDisposal.resolveOwningLibrary(
                for: AppItem(name: "Direct.app", path: directApp, status: AppStatus.linked),
                activeDrive: activeDrive,
                registeredDrives: [activeDrive],
                volumeRootResolver: resolver
            )?.path,
            activeDrive.standardizedFileURL.path
        )

        // 2. Legacy app under <volumeRoot>/AppPorts.noindex when registered drive moved to a subdirectory.
        let rootExcludedItem = AppItem(name: "OpenNavo.app", path: rootExcludedApp, status: AppStatus.linked)
        let resolvedRootLibrary = ExternalAppDisposal.resolveOwningLibrary(
            for: rootExcludedItem,
            activeDrive: activeDrive,
            registeredDrives: [activeDrive],
            volumeRootResolver: resolver
        )
        XCTAssertEqual(resolvedRootLibrary?.path, volA.standardizedFileURL.path)

        let stubLocal = local.appendingPathComponent("OpenNavo.app", isDirectory: true)
        try createStubPortal(at: stubLocal, pointingTo: rootExcludedApp)
        let linkedDisposal = try ExternalAppDisposal.prepareLinked(
            rootExcludedItem,
            library: try XCTUnwrap(resolvedRootLibrary),
            localApps: local,
            searchStore: records
        )
        XCTAssertEqual(linkedDisposal.localPortalURLs.map(\.path), [stubLocal.standardizedFileURL.path])

        // 3. Volume root Applications and volume root direct bundles on the same volume.
        XCTAssertEqual(
            ExternalAppDisposal.resolveOwningLibrary(
                for: AppItem(name: "RootApp.app", path: rootAppsDirApp, status: AppStatus.linked),
                activeDrive: activeDrive,
                registeredDrives: [activeDrive],
                volumeRootResolver: resolver
            )?.path,
            volA.standardizedFileURL.path
        )
        XCTAssertEqual(
            ExternalAppDisposal.resolveOwningLibrary(
                for: AppItem(name: "RootDirect.app", path: rootDirectApp, status: AppStatus.linked),
                activeDrive: activeDrive,
                registeredDrives: [activeDrive],
                volumeRootResolver: resolver
            )?.path,
            volA.standardizedFileURL.path
        )

        // 4. Legacy sibling subdirectory `AppPorts.noindex` library on the same volume.
        let legacySubItem = AppItem(name: "LegacySub.app", path: legacySubApp, status: AppStatus.linked)
        let resolvedLegacySub = ExternalAppDisposal.resolveOwningLibrary(
            for: legacySubItem,
            activeDrive: activeDrive,
            registeredDrives: [activeDrive],
            volumeRootResolver: resolver
        )
        XCTAssertEqual(resolvedLegacySub?.path, legacySubLibrary.standardizedFileURL.path)

        // 5. Reject arbitrary subdirectories, unregistered volumes, symlinked AppPorts.noindex, and non-/Volumes fallback.
        XCTAssertNil(
            ExternalAppDisposal.resolveOwningLibrary(
                for: AppItem(name: "Random.app", path: randomDirApp, status: AppStatus.linked),
                activeDrive: activeDrive,
                registeredDrives: [activeDrive],
                volumeRootResolver: resolver
            )
        )
        XCTAssertNil(
            ExternalAppDisposal.resolveOwningLibrary(
                for: AppItem(name: "Foreign.app", path: foreignVolApp, status: AppStatus.linked),
                activeDrive: activeDrive,
                registeredDrives: [activeDrive],
                volumeRootResolver: resolver
            )
        )
        XCTAssertNil(
            ExternalAppDisposal.resolveOwningLibrary(
                for: AppItem(name: "OpenNavo.app", path: symlinkedApp, status: AppStatus.linked),
                activeDrive: activeDrive,
                registeredDrives: [activeDrive],
                volumeRootResolver: resolver
            )
        )
        // Default resolver refuses fallback outside /Volumes/<Name>.
        XCTAssertNil(
            ExternalAppDisposal.resolveOwningLibrary(
                for: rootExcludedItem,
                activeDrive: activeDrive,
                registeredDrives: [activeDrive]
            )
        )
    }
}
