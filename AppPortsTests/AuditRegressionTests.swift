import Darwin
import Foundation
import Testing
@testable import AppPorts

struct AuditRegressionTests {
    @Test("FolderMonitor closes descriptors on repeated start, stop, and deallocation")
    func folderMonitorClosesFileDescriptors() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderMonitorTest-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let tracker = DescriptorCloseTracker()
        do {
            let monitor = FolderMonitor(url: root) { fd, rc in
                tracker.record(fd: fd, returnCode: rc)
            }
            for _ in 0..<25 {
                monitor.startMonitoring(onChange: {})
            }
            // Leave the 25th monitor active when `monitor` leaves scope so `deinit`
            // cancels it and `cancelHandler` closes the descriptor after `self` is gone.
        }
        for _ in 0..<30 {
            if tracker.closedCount == 25 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(tracker.closedCount == 25)
        #expect(tracker.failedCount == 0)
    }

    @Test("DurableFileIO root entry exclusions apply only at the root directory", .enabled(if: getuid() != 0))
    func syncTreeExclusionsApplyOnlyAtRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DurableSyncExclusions-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let rootExcluded = root.appendingPathComponent(".Spotlight-V100")
        let nestedDir = root.appendingPathComponent("Nested")
        let nestedSameName = nestedDir.appendingPathComponent(".Spotlight-V100")
        try FileManager.default.createDirectory(at: rootExcluded, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedSameName, withIntermediateDirectories: true)
        defer {
            _ = chmod(rootExcluded.path, 0o700)
            _ = chmod(nestedSameName.path, 0o700)
            try? FileManager.default.removeItem(at: root)
        }

        // Unreadable root excluded directory is skipped cleanly.
        #expect(chmod(rootExcluded.path, 0o000) == 0)
        try DurableFileIO.syncTree(at: root, excludingRootEntries: [".Spotlight-V100"])

        // Unreadable nested directory with the same name must NOT be skipped.
        #expect(chmod(nestedSameName.path, 0o000) == 0)
        #expect(throws: (any Error).self) {
            try DurableFileIO.syncTree(at: root, excludingRootEntries: [".Spotlight-V100"])
        }
    }

    @Test("CustomDirValidator rejects external symlink escaping into home or local directory")
    func customDirValidatorRejectsSymlinkIntoHome() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CustomDirSymlink-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let fakeHome = root.appendingPathComponent("Home")
        let insideHome = fakeHome.appendingPathComponent("InsideHome")
        let externalMount = root.appendingPathComponent("Volumes/ExternalDrive")
        let sneakLink = externalMount.appendingPathComponent("SneakIntoHome")
        try FileManager.default.createDirectory(at: insideHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalMount, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createSymbolicLink(at: sneakLink, withDestinationURL: insideHome)

        #expect(throws: CustomDirValidationError.externalInsideHome) {
            try CustomDirValidator.validateExternalBaseDirectory(sneakLink, homeURL: fakeHome)
        }
    }

    @Test("SignatureSnapshot rejects dangling symlinks escaping the bundle root")
    func validateLinksForSigningRejectsDanglingExternalSymlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DanglingSignLink-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let app = root.appendingPathComponent("Sample.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Dangling external absolute symlink must be rejected before codesign runs.
        try FileManager.default.createSymbolicLink(
            atPath: resources.appendingPathComponent("escape-abs").path,
            withDestinationPath: root.appendingPathComponent("nonexistent-outside-secret").path
        )
        #expect(throws: (any Error).self) {
            try SignatureSnapshot.validateLinksForSigning(in: app)
        }

        try FileManager.default.removeItem(at: resources.appendingPathComponent("escape-abs"))

        // Dangling relative symlink escaping `../../outside` must also be rejected.
        try FileManager.default.createSymbolicLink(
            atPath: resources.appendingPathComponent("escape-rel").path,
            withDestinationPath: "../../../nonexistent-outside"
        )
        #expect(throws: (any Error).self) {
            try SignatureSnapshot.validateLinksForSigning(in: app)
        }
    }

    @Test("SignatureSnapshot accepts internal symlinks under symlinked /var temporary roots")
    func validateLinksForSigningAcceptsInternalSymlinkUnderVarRoot() throws {
        // Do not call resolvingSymlinksInPath(): temporaryDirectory stays under /var/...
        // so root.standardizedFileURL strip-vs-realpath differences exercise prefix matching.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("InternalSignLink-" + UUID().uuidString)
        let app = root.appendingPathComponent("Sample.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("ok".utf8).write(to: resources.appendingPathComponent("data.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: resources.appendingPathComponent("valid-internal").path,
            withDestinationPath: "data.txt"
        )
        try FileManager.default.createSymbolicLink(
            atPath: resources.appendingPathComponent("dangling-internal").path,
            withDestinationPath: "missing-inside.txt"
        )
        try SignatureSnapshot.validateLinksForSigning(in: app)

        try FileManager.default.createSymbolicLink(
            atPath: resources.appendingPathComponent("escape-rel").path,
            withDestinationPath: "../../../nonexistent-outside"
        )
        #expect(throws: (any Error).self) {
            try SignatureSnapshot.validateLinksForSigning(in: app)
        }
    }

    @Test("PortalImageLaunchPreparation.verifyLink accepts both regular plist files and directories")
    func verifyLinkAcceptsRegularPlistFile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VerifyLinkFile-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let localDir = root.appendingPathComponent("Preferences")
        let externalDir = root.appendingPathComponent("ImageMount/Preferences")
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let targetPlist = externalDir.appendingPathComponent("org.example.app.plist")
        try Data("plist-bytes".utf8).write(to: targetPlist)
        let localLink = localDir.appendingPathComponent("org.example.app.plist")
        try FileManager.default.createSymbolicLink(atPath: localLink.path, withDestinationPath: targetPlist.path)

        let identity = try DataPathIdentity.capture(targetPlist)
        let record = ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: localLink.path,
            destinationPath: targetPlist.path,
            destinationIdentity: identity,
            appName: "Example",
            bundleIdentifier: "org.example.app",
            dataDirType: DataDirType.preferences.rawValue
        )
        let access = AppLibraryImageFileAccess(inspect: { try AppLibraryImageFileAccess.evaluate($0) })
        try await PortalImageLaunchPreparation.verifyLink(record, files: access)
    }

    @Test("ShipItUpdateEventMonitor canonicalizes nonexistent watchedFiles under symlinked paths")
    func shipItEventMonitorDetectsWatchedFileCreatedLaterUnderSymlink() async throws {
        let realRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShipItSymlinkMonitor-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let realCaches = realRoot.appendingPathComponent("Caches")
        let realLedgerDir = realRoot.appendingPathComponent("Ledger")
        let aliasRoot = realRoot.appendingPathComponent("AliasToRoot")
        try FileManager.default.createDirectory(at: realCaches, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: realLedgerDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: aliasRoot, withDestinationURL: realRoot)
        defer { try? FileManager.default.removeItem(at: realRoot) }

        // Pass watched file via symlinked parent BEFORE the file itself exists!
        let nonexistentWatchedViaAlias = aliasRoot.appendingPathComponent("Ledger/app-transfers.json")
        let counter = EventCounter()
        let monitor = ShipItUpdateEventMonitor(
            caches: aliasRoot.appendingPathComponent("Caches"),
            latency: 0.05,
            watchedFiles: [nonexistentWatchedViaAlias],
            onChange: { Task { await counter.increment() } }
        )
        #expect(monitor.start(identifiers: ["org.example.app"]))
        defer { monitor.stop() }

        try await Task.sleep(nanoseconds: 150_000_000)
        try Data("{}".utf8).write(to: realLedgerDir.appendingPathComponent("app-transfers.json"))

        for _ in 0..<30 {
            if await counter.value > 0 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(await counter.value > 0, "FSEvents on realpath must match watchedFiles passed via symlinked path before creation")
    }

    @Test("AppScanner reads metadata and marks Wrapper/*.app bundles as iOS App Store apps")
    func appScannerRecognizesWrapperIOSApp() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppScannerWrapperIOS-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let appsDir = root.appendingPathComponent("Applications")
        let outerApp = appsDir.appendingPathComponent("MobileGame.app")
        let innerApp = outerApp.appendingPathComponent("Wrapper/Payload.app")
        try FileManager.default.createDirectory(at: innerApp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.mobilegame",
            "CFBundleName": "MobileGame",
            "CFBundleShortVersionString": "2.4.0",
            "UIDeviceFamily": [1, 2],
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plistData.write(to: innerApp.appendingPathComponent("Info.plist"))

        let scanner = AppScanner(backupDirectoryURL: root.appendingPathComponent("Backups"), adHocProbe: { _ in false })
        let items = await scanner.scanLocalApps(at: appsDir, runningAppURLs: [])
        let scanned = try #require(items.first)
        #expect(scanned.isIOSApp)
        #expect(scanned.isAppStoreApp)
    }

    @Test("SignatureSnapshot.remove clears UF_IMMUTABLE on symlinks before unlinking without touching target")
    func signatureSnapshotRemoveHandlesImmutableSymlinks() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImmutableSymlinkCleanup-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let dir = root.appendingPathComponent("App.app/Contents/Frameworks")
        let targetFile = root.appendingPathComponent("ExternalTarget.txt")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("keep-me".utf8).write(to: targetFile)
        let link = dir.appendingPathComponent("Current")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: targetFile)
        #expect(lchflags(link.path, UInt32(UF_IMMUTABLE)) == 0)
        defer {
            _ = lchflags(link.path, 0)
            try? FileManager.default.removeItem(at: root)
        }

        try SignatureSnapshot.remove(root.appendingPathComponent("App.app"))

        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("App.app").path))
        #expect(try String(contentsOf: targetFile, encoding: .utf8) == "keep-me")
    }

    @Test("DataOperationSafety.requireNoManagedDescendants detects dotted single-file link sidecar markers")
    func requireNoManagedDescendantsDetectsDottedSidecarMarker() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SidecarDescendant-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let home = root.appendingPathComponent("Home")
        let parentDir = home.appendingPathComponent("Library/Preferences")
        let externalDir = root.appendingPathComponent("External")
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let targetFile = externalDir.appendingPathComponent("com.example.app.plist")
        let dottedSidecar = externalDir.appendingPathComponent(".com.example.app.plist.appports-link-metadata.plist")
        try Data("prefs".utf8).write(to: targetFile)
        try Data("marker".utf8).write(to: dottedSidecar)
        try FileManager.default.createSymbolicLink(
            at: parentDir.appendingPathComponent("com.example.app.plist"),
            withDestinationURL: targetFile
        )

        let safety = DataOperationSafety(
            homeDirectory: home,
            store: ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        )
        #expect(throws: DataOperationSafety.Failure.self) {
            try safety.requireNoManagedDescendants(at: parentDir)
        }
    }

    @Test("SignatureSnapshot.remove and SignatureRemovalManifest.remove delete bundles with internal hardlinks")
    func signatureRemovalHandlesInternalHardlinks() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HardlinkCleanup-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. SignatureSnapshot.remove
        let appA = root.appendingPathComponent("HardlinkA.app")
        let binA = appA.appendingPathComponent("Contents/Resources/bin")
        try FileManager.default.createDirectory(at: binA, withIntermediateDirectories: true)
        let fileA1 = binA.appendingPathComponent("tool1")
        let fileA2 = binA.appendingPathComponent("tool2")
        try Data("shared-binary".utf8).write(to: fileA1)
        #expect(link(fileA1.path, fileA2.path) == 0)

        try SignatureSnapshot.remove(appA)
        #expect(!FileManager.default.fileExists(atPath: appA.path))

        // 2. SignatureRemovalManifest.capture + remove
        let appB = root.appendingPathComponent("HardlinkB.app")
        let binB = appB.appendingPathComponent("Contents/Resources/bin")
        try FileManager.default.createDirectory(at: binB, withIntermediateDirectories: true)
        let fileB1 = binB.appendingPathComponent("python3")
        let fileB2 = binB.appendingPathComponent("python3.12")
        try Data("shared-python".utf8).write(to: fileB1)
        #expect(link(fileB1.path, fileB2.path) == 0)

        let manifest = try SignatureRemovalManifest.capture(at: appB)
        try manifest.remove(at: appB, allowingPartial: false, unlockCopiedFlags: false)
        #expect(!FileManager.default.fileExists(atPath: appB.path))
    }

    @Test("AppMigrationTaskRecoveryView.filterInventory matches dataOperationIDs when job paths are empty")
    func appRecoveryFilterMatchesDataOperationIDsWithEmptyPaths() {
        let targetID = UUID()
        let otherID = UUID()
        let targetRecord = AppTransferRecord(
            operationID: targetID,
            appName: "Target.app",
            direction: .migrate,
            usesFolderOperation: false,
            sourcePath: "/Applications/Target.app",
            destinationPath: "/Volumes/SSD/AppPorts.noindex/Target.app",
            sourceIdentity: DataPathIdentity(device: 1, inode: 10),
            sourceParentIdentity: DataPathIdentity(device: 1, inode: 2),
            destinationParentIdentity: DataPathIdentity(device: 2, inode: 3),
            createdAt: Date(),
            stagePath: "/Volumes/SSD/.stage-target",
            portalStagePath: nil,
            portalKind: "stub",
            protectDestination: false
        )
        let unrelatedRecord = AppTransferRecord(
            operationID: otherID,
            appName: "Other.app",
            direction: .migrate,
            usesFolderOperation: false,
            sourcePath: "/Applications/Other.app",
            destinationPath: "/Volumes/SSD/AppPorts.noindex/Other.app",
            sourceIdentity: DataPathIdentity(device: 1, inode: 11),
            sourceParentIdentity: DataPathIdentity(device: 1, inode: 2),
            destinationParentIdentity: DataPathIdentity(device: 2, inode: 3),
            createdAt: Date(),
            stagePath: "/Volumes/SSD/.stage-other",
            portalStagePath: nil,
            portalKind: "stub",
            protectDestination: false
        )
        let targetIssue = AppTransferRecordIssue(
            url: URL(fileURLWithPath: "/tmp/\(targetID.uuidString).plist"),
            appName: "Target.app",
            message: "corrupt",
            knownPaths: []
        )
        let unrelatedIssue = AppTransferRecordIssue(
            url: URL(fileURLWithPath: "/tmp/\(otherID.uuidString).plist"),
            appName: "Other.app",
            message: "other",
            knownPaths: []
        )
        let inventory = AppTransferStore.Inventory(
            records: [targetRecord, unrelatedRecord],
            issues: [targetIssue, unrelatedIssue]
        )

        let filtered = AppMigrationTaskRecoveryView.filterInventory(
            inventory,
            paths: [],
            operationIDs: [targetID],
            scopeDrive: nil
        )
        #expect(filtered.records.map(\.operationID) == [targetID])
        #expect(filtered.issues.map(\.url) == [targetIssue.url])
    }

    @Test("Volume-backed directory tasks declare apfs-layout resource key to serialize concurrent pool access")
    func volumeDirectoryResourcesSerializeViaApfsLayoutKey() {
        let dirA = MigrationResources(
            paths: [URL(fileURLWithPath: "/Users/test/DirA"), URL(fileURLWithPath: "/Volumes/SSD/DirA")],
            keys: ["apfs-layout"]
        )
        let dirB = MigrationResources(
            paths: [URL(fileURLWithPath: "/Users/test/DirB"), URL(fileURLWithPath: "/Volumes/SSD/DirB")],
            keys: ["apfs-layout"]
        )
        let linkB = MigrationResources(
            paths: [URL(fileURLWithPath: "/Users/test/DirB"), URL(fileURLWithPath: "/Volumes/SSD/DirB")],
            keys: []
        )
        #expect(dirA.conflicts(with: dirB))
        #expect(!dirA.conflicts(with: linkB))
    }

    @Test("AppScanner.scanExternalApps preserves self-updater framework flags on linked standalone apps")
    func externalScanPreservesFrameworkFlagsOnLinkedApps() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExternalScanFrameworks-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let localApps = root.appendingPathComponent("Applications", isDirectory: true)
        let externalRoot = root.appendingPathComponent("External", isDirectory: true)
        let externalApp = externalRoot.appendingPathComponent("ElectronTool.app", isDirectory: true)
        let resourcesDir = externalApp.appendingPathComponent("Contents/Resources", isDirectory: true)
        let frameworksDir = externalApp.appendingPathComponent("Contents/Frameworks/Electron Framework.framework", isDirectory: true)
        let macOSDir = externalApp.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: localApps, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: frameworksDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.electrontool",
            "CFBundleName": "ElectronTool",
            "CFBundleExecutable": "ElectronTool",
            "CFBundleShortVersionString": "1.0.0"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: externalApp.appendingPathComponent("Contents/Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: macOSDir.appendingPathComponent("ElectronTool"))
        try Data("provider: generic\n".utf8).write(to: resourcesDir.appendingPathComponent("app-update.yml"))
        try FileManager.default.createSymbolicLink(
            at: localApps.appendingPathComponent("ElectronTool.app"),
            withDestinationURL: externalApp
        )

        let scanner = AppScanner(backupDirectoryURL: root.appendingPathComponent("Backups"), adHocProbe: { _ in false })
        let items = await scanner.scanExternalApps(at: externalRoot, localAppsDir: localApps, runningAppURLs: [])
        let scanned = try #require(items.first(where: { $0.name == "ElectronTool.app" }))
        #expect(scanned.status == AppStatus.linked)
        #expect(scanned.hasSelfUpdater)
        #expect(scanned.needsLock)
    }

    @Test("AppSearchExclusionService.prepareLibrary accepts NFC/NFD Unicode equivalent parent volume paths")
    func prepareLibraryAcceptsUnicodeEquivalentParentPath() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UnicodePrepare-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let nfdParent = root.appendingPathComponent("Cafe\u{0301}", isDirectory: true)
        try FileManager.default.createDirectory(at: nfdParent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Pass the NFC-composed variant of the exact same directory.
        let nfcLibrary = root.appendingPathComponent("Caf\u{00E9}").appendingPathComponent(AppSearchExclusionService.libraryName)
        try AppSearchExclusionService.prepareLibrary(nfcLibrary)
        #expect(FileManager.default.fileExists(atPath: nfcLibrary.path))
    }

    @Test("SignatureRecoveryDependencyCheck accepts internal container symlinks under a symlinked home directory")
    func signatureRecoveryDependencyCheckHandlesSymlinkedHome() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SymlinkedHomeSigCheck-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let realHome = root.appendingPathComponent("RealHome", isDirectory: true)
        let homeAlias = root.appendingPathComponent("HomeAlias")
        let bundleID = "com.example.symlinkhome"
        let containerData = realHome.appendingPathComponent("Library/Containers/\(bundleID)/Data/Documents", isDirectory: true)
        let internalTarget = containerData.appendingPathComponent("InternalTarget", isDirectory: true)
        let internalLink = containerData.appendingPathComponent("InternalLink")
        try FileManager.default.createDirectory(at: internalTarget, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: internalLink, withDestinationURL: internalTarget)
        try FileManager.default.createSymbolicLink(at: homeAlias, withDestinationURL: realHome)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let inspection = await SignatureRecoveryDependencyCheck.inspect(
            bundleIdentifier: bundleID,
            applicationGroups: [],
            homeDirectory: homeAlias,
            store: store
        )
        #expect(inspection.linkedItems.isEmpty)
        #expect(inspection.readIssues.isEmpty)
    }

    @Test("AppTransferForceRecovery succeeds after swapping the real app back even if post-commit search record update fails")
    func forceRecoverySucceedsEvenWhenPostCommitSearchRecordUpdateFails() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ForceRecoveryPostCommit-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        let localDir = root.appendingPathComponent("LocalApps", isDirectory: true)
        let externalDir = root.appendingPathComponent("ExternalApps", isDirectory: true)
        let storeDir = root.appendingPathComponent("Transfers", isDirectory: true)
        let brokenSearchPath = root.appendingPathComponent("BrokenSearchStoreDir", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        // Placing a directory at the JSON file path forces AppSearchRecordStore.markRestored to throw.
        try FileManager.default.createDirectory(at: brokenSearchPath, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let externalApp = externalDir.appendingPathComponent("Sample.app", isDirectory: true)
        let payload = externalApp.appendingPathComponent("Contents/Info.plist")
        try FileManager.default.createDirectory(at: payload.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("<plist/>".utf8).write(to: payload)

        let localEntry = localDir.appendingPathComponent("Sample.app")
        try FileManager.default.createSymbolicLink(at: localEntry, withDestinationURL: externalApp)

        let opID = UUID()
        let record = AppTransferRecord(
            operationID: opID,
            appName: "Sample.app",
            direction: .migrate,
            usesFolderOperation: false,
            sourcePath: localEntry.path,
            destinationPath: externalApp.path,
            sourceIdentity: try DataPathIdentity.capture(localEntry),
            sourceParentIdentity: try DataPathIdentity.capture(localDir),
            destinationParentIdentity: try DataPathIdentity.capture(externalDir),
            createdAt: Date(),
            stagePath: root.appendingPathComponent("Stage").path,
            portalStagePath: nil,
            portalKind: nil,
            protectDestination: false
        )
        let transferStore = AppTransferStore(directoryURL: storeDir)
        try transferStore.save(record)

        let failingSearchStore = AppSearchRecordStore(fileURL: brokenSearchPath)
        let recovery = AppTransferForceRecovery(store: transferStore, searchRecordStore: failingSearchStore)
        let summary = try await recovery.run(operationID: opID, restore: true, progress: DataTransferProgress())
        #expect(!summary.isEmpty)
        // Verify the real app directory now lives at `localEntry` (not a symlink).
        var info = stat()
        #expect(lstat(localEntry.path, &info) == 0)
        #expect((info.st_mode & S_IFMT) == S_IFDIR)
        #expect(FileManager.default.fileExists(atPath: localEntry.appendingPathComponent("Contents/Info.plist").path))
    }

    @Test("LanguageManager concurrent background reads during main-thread language updates remain safe")
    func languageManagerConcurrentLocalizationReadsRemainThreadSafe() async {
        let manager = LanguageManager(initialLanguage: "zh-Hans")

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                for index in 0..<200 {
                    manager.language = (index % 2 == 0) ? "en" : "zh-Hans"
                }
            }
            for _ in 0..<4 {
                group.addTask {
                    for _ in 0..<200 {
                        let code = manager.currentLanguage
                        let locale = manager.locale
                        let formatting = manager.formattingLocale
                        let direction = manager.layoutDirection
                        let text = "无法迁移".localized(fallbackLanguage: "en", language: code)
                        #expect(code == "en" || code == "zh-Hans")
                        #expect(!locale.identifier.isEmpty)
                        #expect(!formatting.identifier.isEmpty)
                        #expect(direction == .leftToRight)
                        #expect(!text.isEmpty)
                    }
                }
            }
        }
        #expect(manager.currentLanguage == manager.language)
    }

    @Test("Single-item file Apple Event descriptor reports numberOfItems == 0 and exposes fileURLValue")
    func singleItemOpenDocumentsDescriptorMatchesStubLauncherFix() throws {
        let fileURL = URL(fileURLWithPath: "/tmp/sample-document.txt")
        let singleDescriptor = NSAppleEventDescriptor(fileURL: fileURL)
        #expect(singleDescriptor.numberOfItems == 0)
        #expect(singleDescriptor.fileURLValue?.standardizedFileURL == fileURL.standardizedFileURL)

        let listDescriptor = NSAppleEventDescriptor.list()
        listDescriptor.insert(singleDescriptor, at: 1)
        #expect(listDescriptor.numberOfItems == 1)
        #expect(listDescriptor.atIndex(1)?.fileURLValue?.standardizedFileURL == fileURL.standardizedFileURL)
    }
}

private final class DescriptorCloseTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = 0
    private var failed = 0

    func record(fd: Int32, returnCode: Int32) {
        lock.withLock {
            if returnCode == 0 {
                closed += 1
            } else {
                failed += 1
            }
        }
    }

    var closedCount: Int { lock.withLock { closed } }
    var failedCount: Int { lock.withLock { failed } }
}

private actor EventCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}
