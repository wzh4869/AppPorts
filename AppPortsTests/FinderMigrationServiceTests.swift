import AppKit
import XCTest
@testable import AppPorts

final class FinderMigrationServiceTests: XCTestCase {
    func testExtractFileURLsSupportsFileURLsAndDeduplicates() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let appURL = URL(fileURLWithPath: "/Applications/Demo.app")
        let folderURL = URL(fileURLWithPath: "/Users/example/Projects")
        pasteboard.clearContents()
        pasteboard.writeObjects([appURL as NSURL, folderURL as NSURL, appURL as NSURL])

        let extracted = FinderMigrationServiceProvider.extractFileURLs(from: pasteboard)
        XCTAssertEqual(extracted.map(\.path), [appURL.path, folderURL.path])
    }

    func testExtractFileURLsSupportsLegacyFilenamesPasteboardType() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        pasteboard.declareTypes([FinderMigrationServiceProvider.legacyFilenamesPasteboardType], owner: nil)
        pasteboard.setPropertyList(
            ["/Users/example/Projects", "/Users/example/ExtraFolder", "/Users/example/Projects"],
            forType: FinderMigrationServiceProvider.legacyFilenamesPasteboardType
        )

        let extracted = FinderMigrationServiceProvider.extractFileURLs(from: pasteboard)
        XCTAssertEqual(extracted.map(\.path), ["/Users/example/Projects", "/Users/example/ExtraFolder"])
    }

    func testExtractFileURLsReturnsEmptyForEmptyPasteboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()

        XCTAssertTrue(FinderMigrationServiceProvider.extractFileURLs(from: pasteboard).isEmpty)
    }

    @MainActor
    func testPendingFinderMigrationStoreDeduplicatesAndConsumesInOrder() {
        let store = PendingFinderMigrationStore.shared
        _ = store.consume()

        let first = URL(fileURLWithPath: "/Applications/One.app")
        let second = URL(fileURLWithPath: "/Users/example/Data")
        store.enqueue([first, second, first])
        store.enqueue([second, URL(fileURLWithPath: "/Applications/Two.app")])

        let consumed = store.consume()
        XCTAssertEqual(consumed.map(\.path), [first.path, second.path, "/Applications/Two.app"])
        XCTAssertTrue(store.consume().isEmpty)
    }

    func testAppPortsURLSchemeRoundTripAndValidation() throws {
        let appURL = URL(fileURLWithPath: "/Applications/My App.app")
        let cjkFolder = URL(fileURLWithPath: "/Users/example/我的项目")
        let generated = try XCTUnwrap(FinderMigrationServiceProvider.makeMigrationURL(for: [appURL, cjkFolder, appURL]))
        XCTAssertEqual(generated.scheme, "appports")
        XCTAssertEqual(generated.host, "migrate")

        let decoded = FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: generated)
        XCTAssertEqual(decoded.map(\.path), [appURL.path, cjkFolder.path])

        XCTAssertTrue(FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: URL(string: "https://example.com/migrate?path=/Applications/Demo.app")!).isEmpty)
        XCTAssertTrue(FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: URL(string: "appports://other?path=/Applications/Demo.app")!).isEmpty)
        XCTAssertTrue(FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: URL(string: "appports://migrate?path=relative/path")!).isEmpty)
    }

    @MainActor
    func testPluginkitEnabledParserHandlesPlusMinusAndEmptyOutput() {
        let id = FinderSyncExtensionController.extensionBundleIdentifier
        XCTAssertTrue(FinderSyncExtensionController.parsePluginkitEnabled(stdout: "+    \(id)(2.7.2)\tUUID\t/Applications/AppPorts.app/Contents/PlugIns/AppPortsFinderSync.appex"))
        XCTAssertFalse(FinderSyncExtensionController.parsePluginkitEnabled(stdout: "-    \(id)(2.7.2)\tUUID\t/Applications/AppPorts.app/Contents/PlugIns/AppPortsFinderSync.appex"))
        XCTAssertFalse(FinderSyncExtensionController.parsePluginkitEnabled(stdout: "     \(id)(2.7.2)"))
        XCTAssertFalse(FinderSyncExtensionController.parsePluginkitEnabled(stdout: ""))
    }

    @MainActor
    func testFinderSyncExtensionControllerToggleFlows() async {
        let id = FinderSyncExtensionController.extensionBundleIdentifier
        let fakeExtURL = URL(fileURLWithPath: "/Applications/AppPorts.app/Contents/PlugIns/AppPortsFinderSync.appex")

        // Case 1: Enable succeeds and reports active.
        actor Recorder {
            var commands: [[String]] = []
            func append(_ args: [String]) { commands.append(args) }
            func all() -> [[String]] { commands }
        }
        let rec = Recorder()
        let controller = FinderSyncExtensionController(
            runner: { args in
                await rec.append(args)
                if args.first == "-m" {
                    let isIgnored = await rec.all().contains { $0 == ["-e", "ignore", "-i", id] }
                    let line = isIgnored ? "-    \(id)(2.7.2)" : "+    \(id)(2.7.2)"
                    return (0, line)
                }
                return (0, "")
            },
            extensionBundleURLProvider: { fakeExtURL }
        )

        controller.setEnabled(true)
        while controller.isUpdating || !controller.isEnabled {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(controller.isEnabled)
        XCTAssertFalse(controller.needsManualApproval)

        controller.setEnabled(false)
        while controller.isUpdating || controller.isEnabled {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(controller.isEnabled)
        XCTAssertFalse(controller.needsManualApproval)

        // Case 2: System refuses auto-enable -> surfaces manual approval guidance.
        let manualController = FinderSyncExtensionController(
            runner: { args in
                if args.first == "-m" { return (0, "-    \(id)(2.7.2)") }
                return (0, "")
            },
            extensionBundleURLProvider: { fakeExtURL }
        )
        manualController.setEnabled(true)
        while manualController.isUpdating || !manualController.needsManualApproval {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(manualController.isEnabled)
        XCTAssertTrue(manualController.needsManualApproval)
    }

    func testFinderMigrationCoordinatorDriveReadinessAndFailover() {
        let driveA = RegisteredExternalDrive(
            id: "UUID-A",
            path: "/Volumes/DriveA",
            displayName: "DriveA",
            volumeUUID: "UUID-A",
            formatHint: "APFS",
            isNetworkShare: false,
            lastUsedAt: Date(),
            hasMigratedContent: true
        )
        let driveB = RegisteredExternalDrive(
            id: "UUID-B",
            path: "/Volumes/DriveB",
            displayName: "DriveB",
            volumeUUID: "UUID-B",
            formatHint: "APFS",
            isNetworkShare: false,
            lastUsedAt: Date(),
            hasMigratedContent: false
        )

        // Active drive online -> ready immediately without waiting for OverviewDashboardModel
        XCTAssertEqual(
            FinderMigrationCoordinator.resolveReadyExternalDrive(
                activeDriveURL: driveA.url,
                registeredDrives: [driveA, driveB],
                isSuppressed: { _ in false },
                fileExists: { $0 == driveA.path }
            ),
            .ready(driveA.url)
        )

        // Active drive offline, second registered drive online -> auto-switches
        XCTAssertEqual(
            FinderMigrationCoordinator.resolveReadyExternalDrive(
                activeDriveURL: driveA.url,
                registeredDrives: [driveA, driveB],
                isSuppressed: { _ in false },
                fileExists: { $0 == driveB.path }
            ),
            .readySwitched(driveB.url)
        )

        // Active drive ejecting/suppressed, second drive online -> auto-switches
        XCTAssertEqual(
            FinderMigrationCoordinator.resolveReadyExternalDrive(
                activeDriveURL: driveA.url,
                registeredDrives: [driveA, driveB],
                isSuppressed: { $0.path == driveA.path },
                fileExists: { _ in true }
            ),
            .readySwitched(driveB.url)
        )

        // No drives configured at all -> noDriveConfigured
        XCTAssertEqual(
            FinderMigrationCoordinator.resolveReadyExternalDrive(
                activeDriveURL: nil,
                registeredDrives: [],
                isSuppressed: { _ in false },
                fileExists: { _ in false }
            ),
            .noDriveConfigured
        )

        // Registered drives exist but all offline/ejecting -> driveOfflineOrEjecting
        XCTAssertEqual(
            FinderMigrationCoordinator.resolveReadyExternalDrive(
                activeDriveURL: driveA.url,
                registeredDrives: [driveA, driveB],
                isSuppressed: { _ in false },
                fileExists: { _ in false }
            ),
            .driveOfflineOrEjecting
        )
    }

    @MainActor
    func testPendingFolderPromptHandoff() {
        let store = PendingFinderMigrationStore.shared
        _ = store.consumeFolderPrompt()
        let beforeRev = store.folderPromptRevision
        let folder = URL(fileURLWithPath: "/Users/example/Projects")
        store.enqueueFolderPrompt(folders: [folder], rejectedNotice: "skipped 1")
        XCTAssertEqual(store.folderPromptRevision, beforeRev + 1)

        let prompt = store.consumeFolderPrompt()
        XCTAssertEqual(prompt?.folders, [folder])
        XCTAssertEqual(prompt?.rejectedNotice, "skipped 1")
        XCTAssertNil(store.consumeFolderPrompt())
    }

    func testEndToEndFinderMigrationOnSpecialCharacterExampleBundle() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FinderMigrationE2E-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }

        let localAppsDir = root.appendingPathComponent("LocalApps", isDirectory: true)
        let externalDriveDir = root.appendingPathComponent("ExternalDrive", isDirectory: true)
        let storeDir = root.appendingPathComponent("app-transfers", isDirectory: true)
        let backupDir = root.appendingPathComponent("sig-backups", isDirectory: true)
        try fm.createDirectory(at: localAppsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: externalDriveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)

        // Build a real ad-hoc signed example .app bundle with special chars, spaces, &, +, #, %20, CJK
        let appName = "Example #1 & + %20 (测试).app"
        let sourceAppURL = localAppsDir.appendingPathComponent(appName)
        let macOSDir = sourceAppURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let resourcesDir = sourceAppURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.finder-e2e-special",
            "CFBundleName": "Example Special",
            "CFBundleExecutable": "ExampleExec",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: sourceAppURL.appendingPathComponent("Contents/Info.plist"))
        let execURL = macOSDir.appendingPathComponent("ExampleExec")
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
        try Data("payload-content".utf8).write(to: resourcesDir.appendingPathComponent("data.bin"))

        let signResult = try await ProcessCommandRunner().run(
            executable: "/usr/bin/codesign",
            arguments: ["--force", "--deep", "--sign", "-", sourceAppURL.path],
            timeout: 15
        )
        XCTAssertEqual(signResult.status, 0, signResult.combinedText)

        // Step 1: URL round-trip through FinderSync scheme
        let schemeURL = try XCTUnwrap(FinderMigrationServiceProvider.makeMigrationURL(for: [sourceAppURL]))
        let decodedURLs = FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: schemeURL)
        XCTAssertEqual(decodedURLs.map(\.path), [sourceAppURL.standardizedFileURL.path])

        // Step 2: Classify (also confirm symlinks & plain files are rejected)
        let symlinkURL = localAppsDir.appendingPathComponent("LinkedFake.app")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: sourceAppURL)
        let plainFileURL = localAppsDir.appendingPathComponent("notes.txt")
        try Data("hi".utf8).write(to: plainFileURL)

        let classified = OverviewDropClassifier.classify(
            urls: decodedURLs + [symlinkURL, plainFileURL],
            externalDriveURL: externalDriveDir,
            existingCustomDirConfigs: []
        )
        XCTAssertEqual(classified.applications.map(\.path), [sourceAppURL.standardizedFileURL.path])
        XCTAssertTrue(classified.folders.isEmpty)
        XCTAssertEqual(classified.rejected.count, 2)

        // Step 3: Fast single-app inspection reflects LIVE running state (not stale cache)
        let scanner = AppScanner(backupDirectoryURL: backupDir, adHocProbe: { _ in false })
        let runningItem = await scanner.inspectSingleLocalApp(
            at: sourceAppURL,
            runningAppURLs: [sourceAppURL],
            externalAppsDir: externalDriveDir,
            runningApplications: [AppRunningState.RunningApplication(bundleURL: sourceAppURL, bundleIdentifier: "com.example.finder-e2e-special")]
        )
        XCTAssertEqual(runningItem?.isRunning, true)
        XCTAssertEqual(
            ContentView.moveOutBlockedMessage(for: [try XCTUnwrap(runningItem)], hasActiveJob: { _ in false }),
            String(format: "「%@」正在运行中，请先退出应用。".localized, runningItem!.displayName)
        )

        let readyItem = await scanner.inspectSingleLocalApp(
            at: sourceAppURL,
            runningAppURLs: [],
            externalAppsDir: externalDriveDir,
            runningApplications: []
        )
        let appItem = try XCTUnwrap(readyItem)
        XCTAssertFalse(appItem.isRunning)
        XCTAssertEqual(appItem.status, AppStatus.local)
        XCTAssertNil(ContentView.moveOutBlockedMessage(for: [appItem], hasActiveJob: { _ in false }))

        // Step 4: Execute real isolated AppMigrationService.moveAndLink (whole-symlink portal to avoid touching system launcher)
        let transferStore = AppTransferStore(directoryURL: storeDir)
        let factStore = SignatureFactStore(backupDirectoryURL: backupDir, applicationTransferStore: transferStore)
        let service = AppMigrationService(
            portalCreationOverride: { item, external in
                try FileManager.default.createSymbolicLink(at: item.path, withDestinationURL: external)
            },
            dockShortcutUpdater: { _, _ in 0 },
            transferStore: transferStore,
            signatureFactStore: factStore,
            writerAdmissionCheck: {},
            runningApplications: { [] }
        )
        let destAppURL = externalDriveDir.appendingPathComponent(appName)
        let moveResult = try await service.moveAndLink(
            appToMove: appItem,
            destinationURL: destAppURL,
            isRunning: false,
            lockExternal: false,
            progressHandler: nil
        )
        XCTAssertNil(moveResult.pendingMessage)
        XCTAssertTrue(fm.fileExists(atPath: destAppURL.appendingPathComponent("Contents/Resources/data.bin").path))
        XCTAssertEqual(try Data(contentsOf: destAppURL.appendingPathComponent("Contents/Resources/data.bin")), Data("payload-content".utf8))

        // Step 5: Right-clicking the now-migrated entry again is blocked cleanly as already linked
        let symlinkAttr = try fm.attributesOfItem(atPath: sourceAppURL.path)
        XCTAssertEqual(symlinkAttr[.type] as? FileAttributeType, .typeSymbolicLink)
        let rejectedAgain = OverviewDropClassifier.classify(
            urls: [sourceAppURL],
            externalDriveURL: externalDriveDir,
            existingCustomDirConfigs: []
        )
        XCTAssertTrue(rejectedAgain.applications.isEmpty)
        XCTAssertEqual(rejectedAgain.rejected.count, 1)

        // Step 6: Restore back cleanly via moveBack
        let movedItem = AppItem(
            name: appName,
            path: destAppURL,
            bundleURL: destAppURL,
            status: AppStatus.linked
        )
        let moveBackResult = try await service.moveBack(
            app: movedItem,
            localDestinationURL: sourceAppURL,
            progressHandler: nil
        )
        XCTAssertNil(moveBackResult.transferResult.pendingMessage)
        XCTAssertEqual(try Data(contentsOf: sourceAppURL.appendingPathComponent("Contents/Resources/data.bin")), Data("payload-content".utf8))
        let restoredStatus = await scanner.detectLocalAppStatus(at: sourceAppURL)
        XCTAssertEqual(restoredStatus, AppStatus.local)
    }

    func testOverviewDropClassifierAcceptsIOSWrapperAppBundle() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FinderIOSWrapper-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }

        let wrapperApp = root.appendingPathComponent("MyiOSApp.app/Wrapper/MyiOSApp.app", isDirectory: true)
        try fm.createDirectory(at: wrapperApp, withIntermediateDirectories: true)
        let outerApp = root.appendingPathComponent("MyiOSApp.app")
        let externalDrive = root.appendingPathComponent("ExternalDrive")
        try fm.createDirectory(at: externalDrive, withIntermediateDirectories: true)

        let result = OverviewDropClassifier.classify(
            urls: [outerApp],
            externalDriveURL: externalDrive,
            existingCustomDirConfigs: []
        )
        XCTAssertEqual(result.applications.map(\.path), [outerApp.standardizedFileURL.path])
        XCTAssertTrue(result.rejected.isEmpty)
    }

    func testFinderSyncCandidateFilterExcludesAllMigratedPortalsAndPreservesNormalItems() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FinderFilter-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let targetApp = root.appendingPathComponent("Target.app", isDirectory: true)
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try fm.createDirectory(at: targetApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)

        func makeApp(_ name: String, plist: [String: Any] = ["CFBundleIdentifier": "com.example.\(name)"]) throws -> URL {
            let url = root.appendingPathComponent("\(name).app", isDirectory: true)
            try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try fm.createDirectory(at: url.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
            return url
        }

        // Normal local app & folders (strictly inside user home, allowed subfolders)
        let normalApp = try makeApp("Normal")
        let normalFolder = fakeHome.appendingPathComponent("Projects/NormalFolder", isDirectory: true)
        try fm.createDirectory(at: normalFolder, withIntermediateDirectories: true)
        let desktopSubFolder = fakeHome.appendingPathComponent("Desktop/SubFolder", isDirectory: true)
        try fm.createDirectory(at: desktopSubFolder, withIntermediateDirectories: true)

        // Native stub portal (launcher + real_app_path.txt)
        let nativeStub = try makeApp("NativeStub")
        try Data("binary".utf8).write(to: nativeStub.appendingPathComponent("Contents/MacOS/launcher"))
        try Data("/Volumes/Disk/NativeStub.app".utf8).write(to: nativeStub.appendingPathComponent("Contents/Resources/real_app_path.txt"))

        // Legacy bash stub portal (REAL_APP=)
        let legacyStub = try makeApp("LegacyStub")
        try Data("#!/bin/bash\nREAL_APP='/Volumes/Disk/LegacyStub.app'\n".utf8)
            .write(to: legacyStub.appendingPathComponent("Contents/MacOS/launcher"))

        // Info.plist stub marker without real_app_path.txt
        let plistStubID = try makeApp("PlistStubID", plist: ["CFBundleIdentifier": "com.example.foo.appports.stub"])
        let plistStubVersion = try makeApp("PlistStubVersion", plist: ["CFBundleIdentifier": "com.example.ver", "AppPortsPortalFormatVersion": 9])

        // AppPorts itself & invalid .app bundle
        let appPortsSelf = try makeApp("AppPorts", plist: ["CFBundleIdentifier": "com.shimoko.AppPorts"])
        let brokenApp = root.appendingPathComponent("Broken.app", isDirectory: true)
        try fm.createDirectory(at: brokenApp, withIntermediateDirectories: true)

        // Whole-app symlink
        let symlinkApp = root.appendingPathComponent("Symlink.app")
        try fm.createSymbolicLink(at: symlinkApp, withDestinationURL: targetApp)

        // Deep Contents symlink wrapper
        let deepContentsApp = root.appendingPathComponent("DeepContents.app", isDirectory: true)
        try fm.createDirectory(at: deepContentsApp, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: deepContentsApp.appendingPathComponent("Contents"),
            withDestinationURL: targetApp.appendingPathComponent("Contents")
        )

        // Transparent hybrid portal
        let transparentHybrid = try makeApp("TransparentHybrid")
        try Data("plist".utf8).write(to: transparentHybrid.appendingPathComponent("Contents/.appports-hybrid-portal.plist"))

        // Legacy hybrid portal (Frameworks symlink)
        let legacyHybrid = try makeApp("LegacyHybrid")
        let dummyFrameworks = root.appendingPathComponent("DummyFrameworks", isDirectory: true)
        try fm.createDirectory(at: dummyFrameworks, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: legacyHybrid.appendingPathComponent("Contents/Frameworks"),
            withDestinationURL: dummyFrameworks
        )

        // Folder mirror & whole-folder symlink inside home
        let folderMirror = fakeHome.appendingPathComponent("FolderMirror", isDirectory: true)
        try fm.createDirectory(at: folderMirror, withIntermediateDirectories: true)
        try Data("plist".utf8).write(to: folderMirror.appendingPathComponent(".appports-folder-portal.plist"))

        let symlinkFolder = fakeHome.appendingPathComponent("SymlinkFolder")
        try fm.createSymbolicLink(at: symlinkFolder, withDestinationURL: normalFolder)

        // Disallowed folder paths: outside home, home itself, protected top-level home dirs, trash, cloud storage, symlinked ancestor, uchg-protected
        let outsideFolder = root.appendingPathComponent("OutsideFolder", isDirectory: true)
        try fm.createDirectory(at: outsideFolder, withIntermediateDirectories: true)

        let protectedNames = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Applications", ".Trash"]
        var protectedDirs: [URL] = []
        for name in protectedNames {
            let dir = fakeHome.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            protectedDirs.append(dir)
        }

        let trashSub = fakeHome.appendingPathComponent(".Trash/OldFolder", isDirectory: true)
        let iCloudSub = fakeHome.appendingPathComponent("Library/Mobile Documents/TestDir", isDirectory: true)
        let cloudStorageSub = fakeHome.appendingPathComponent("Library/CloudStorage/OneDrive", isDirectory: true)
        for dir in [trashSub, iCloudSub, cloudStorageSub] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let realParent = root.appendingPathComponent("RealParent", isDirectory: true)
        try fm.createDirectory(at: realParent.appendingPathComponent("ChildDir"), withIntermediateDirectories: true)
        let symlinkParent = fakeHome.appendingPathComponent("SymlinkedParent")
        try fm.createSymbolicLink(at: symlinkParent, withDestinationURL: realParent)
        let childUnderSymlink = symlinkParent.appendingPathComponent("ChildDir")

        let lockedFolder = fakeHome.appendingPathComponent("LockedFolder", isDirectory: true)
        try fm.createDirectory(at: lockedFolder, withIntermediateDirectories: true)
        chflags(lockedFolder.path, UInt32(UF_IMMUTABLE))
        defer { chflags(lockedFolder.path, 0) }

        let disallowed: [URL] = [
            nativeStub, legacyStub, plistStubID, plistStubVersion,
            appPortsSelf, brokenApp,
            symlinkApp, deepContentsApp, transparentHybrid, legacyHybrid,
            folderMirror, symlinkFolder,
            outsideFolder, fakeHome,
            trashSub, iCloudSub, cloudStorageSub,
            childUnderSymlink, lockedFolder
        ] + protectedDirs

        // Mixed selection keeps only normal local items
        let mixed = FinderSyncCandidateFilter.filterCandidates(
            [normalApp, normalFolder, desktopSubFolder] + disallowed,
            homeURL: fakeHome,
            fileManager: fm
        )
        XCTAssertEqual(
            mixed.map(\.path),
            [
                normalApp.standardizedFileURL.path,
                normalFolder.standardizedFileURL.path,
                desktopSubFolder.standardizedFileURL.path
            ]
        )

        // All-disallowed selection yields empty (so menu item is hidden)
        let filteredDisallowed = FinderSyncCandidateFilter.filterCandidates(
            disallowed,
            homeURL: fakeHome,
            fileManager: fm
        )
        XCTAssertTrue(filteredDisallowed.isEmpty, "Expected empty but got: \(filteredDisallowed.map(\.path))")

        // Regular file with `.app` extension is rejected when readable, while an unreadable `.app`
        // (simulating sandbox/TCC denial where `hasDirectoryPath == false`) falls back to allowed so
        // the top-level Finder Sync item is not dropped before main-app validation.
        let fakeRegularAppFile = root.appendingPathComponent("NotAnApp.app")
        try Data("plain".utf8).write(to: fakeRegularAppFile)
        XCTAssertFalse(
            FinderSyncCandidateFilter.isSupportedCandidate(fakeRegularAppFile, homeURL: fakeHome, fileManager: fm)
        )
        let unreadableApp = root.appendingPathComponent("UnreadableBySandbox.app")
        XCTAssertFalse(unreadableApp.hasDirectoryPath)
        XCTAssertTrue(
            FinderSyncCandidateFilter.isSupportedCandidate(unreadableApp, homeURL: fakeHome, fileManager: fm)
        )
    }
}
