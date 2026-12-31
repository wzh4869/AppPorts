import Darwin
import XCTest
@testable import AppPorts

final class AppMigrationServiceTests: XCTestCase {
    private let fileManager = FileManager.default
    private var originalLogEnabledValue: Any?
    private var serviceSupportRoot: URL!
    private var transferStore: AppTransferStore { AppTransferStore(directoryURL: serviceSupportRoot.appendingPathComponent("Transfers")) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        serviceSupportRoot = fileManager.temporaryDirectory.appendingPathComponent("AppPortsTests-ServiceSupport-\(UUID())")
        try fileManager.createDirectory(at: serviceSupportRoot, withIntermediateDirectories: true)
        originalLogEnabledValue = UserDefaults.standard.object(forKey: "LogEnabled")
        UserDefaults.standard.set(false, forKey: "LogEnabled")
    }

    override func tearDownWithError() throws {
        if let originalLogEnabledValue {
            UserDefaults.standard.set(originalLogEnabledValue, forKey: "LogEnabled")
        } else {
            UserDefaults.standard.removeObject(forKey: "LogEnabled")
        }

        try? fileManager.removeItem(at: serviceSupportRoot)
        try super.tearDownWithError()
    }

    func testRegularAppRoundTripMoveDeleteRelinkAndRestore() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Foo.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Foo.app")
        try createAppBundle(at: localAppURL)

        var dockUpdates: [(source: URL, destination: URL)] = []
        let service = makeService(dockShortcutUpdater: { source, destination in
            try self.assertRealAppBundle(destination)
            dockUpdates.append((source, destination))
            return 1
        })
        let localItem = AppItem(name: "Foo.app", path: localAppURL, status: "本地")

        try await service.moveAndLink(
            appToMove: localItem,
            destinationURL: externalAppURL,
            isRunning: false,
            progressHandler: nil
        )

        try assertStubPortal(localAppURL, pointsTo: externalAppURL)

        try service.deleteLink(app: AppItem(name: "Foo.app", path: localAppURL, status: "已链接"))
        XCTAssertFalse(fileManager.fileExists(atPath: localAppURL.path))

        try service.linkApp(
            appToLink: AppItem(name: "Foo.app", path: externalAppURL, status: "未链接"),
            destinationURL: localAppURL
        )

        try assertStubPortal(localAppURL, pointsTo: externalAppURL)

        try await service.moveBack(
            app: AppItem(name: "Foo.app", path: externalAppURL, status: "已链接"),
            localDestinationURL: localAppURL,
            progressHandler: nil
        )

        try assertRealAppBundle(localAppURL)
        XCTAssertFalse(fileManager.fileExists(atPath: externalAppURL.path))
        XCTAssertEqual(dockUpdates.map { entryPath($0.source) }, [localAppURL, localAppURL, externalAppURL].map(entryPath))
        XCTAssertEqual(dockUpdates.map { entryPath($0.destination) }, [externalAppURL, externalAppURL, localAppURL].map(entryPath))
    }

    func testMoveAndLinkKeepsSourceAndOffersCancelWhenPortalCreationFails() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Rollback.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Rollback.app")
        try createAppBundle(at: localAppURL)

        var dockUpdateCount = 0
        let service = makeService(portalCreationOverride: { _, _ in
            throw NSError(domain: "AppPortsTests", code: 99, userInfo: [NSLocalizedDescriptionKey: "forced failure"])
        }, dockShortcutUpdater: { source, destination in
            XCTFail("An uncommitted migration must not modify Dock pins")
            dockUpdateCount += 1
            return 1
        })

        do {
            try await service.moveAndLink(
                appToMove: AppItem(name: "Rollback.app", path: localAppURL, status: "本地"),
                destinationURL: externalAppURL,
                isRunning: false,
                progressHandler: nil
            )
            XCTFail("Expected portal creation failure")
        } catch {
            try assertRealAppBundle(externalAppURL)
            try assertRealAppBundle(localAppURL)
            let pending = try XCTUnwrap(service.pendingTransfers().first)
            XCTAssertTrue(pending.canCancel)
            _ = try await service.cancelTransfer(operationID: pending.id)
            XCTAssertFalse(fileManager.fileExists(atPath: externalAppURL.path))
            try assertRealAppBundle(localAppURL)
        }
        XCTAssertEqual(dockUpdateCount, 0)
    }

    func testFolderMoveAndRestoreUsesFolderMirror() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localSuiteURL = workspace.localAppsURL.appendingPathComponent("Office")
        let externalSuiteURL = workspace.externalRootURL.appendingPathComponent("Office")
        try fileManager.createDirectory(at: localSuiteURL, withIntermediateDirectories: true)
        try createAppBundle(at: localSuiteURL.appendingPathComponent("Word.app"))
        try createAppBundle(at: localSuiteURL.appendingPathComponent("Excel.app"))
        // 非 app 条目：单文件 + 子目录
        try "manual".write(to: localSuiteURL.appendingPathComponent("Manual.pdf"), atomically: true, encoding: .utf8)
        try fileManager.createDirectory(at: localSuiteURL.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try "license".write(to: localSuiteURL.appendingPathComponent("Documents/License.txt"), atomically: true, encoding: .utf8)

        var dockUpdates: [(source: URL, destination: URL)] = []
        let service = makeService(dockShortcutUpdater: { source, destination in
            try self.assertRealAppBundle(destination.appendingPathComponent("Word.app"))
            try self.assertRealAppBundle(destination.appendingPathComponent("Excel.app"))
            dockUpdates.append((source, destination))
            return 2
        })
        let suiteItem = AppItem(
            name: "Office",
            path: localSuiteURL,
            status: "本地",
            isFolder: true,
            appCount: 2
        )

        try await service.moveAndLink(
            appToMove: suiteItem,
            destinationURL: externalSuiteURL,
            isRunning: false,
            progressHandler: nil
        )

        // 本地是真实文件夹（非 symlink），内部 app 为 Stub，非 app 为符号链接，含标记文件
        try assertFolderMirror(localSuiteURL, stubAppNames: ["Word.app", "Excel.app"], externalURL: externalSuiteURL)
        try assertSymlink(localSuiteURL.appendingPathComponent("Manual.pdf"), pointsTo: externalSuiteURL.appendingPathComponent("Manual.pdf"))
        try assertSymlink(localSuiteURL.appendingPathComponent("Documents"), pointsTo: externalSuiteURL.appendingPathComponent("Documents"))
        // 内部 app 未被展开到 /Applications 顶层
        XCTAssertFalse(fileManager.fileExists(atPath: workspace.localAppsURL.appendingPathComponent("Word.app").path))
        XCTAssertFalse(fileManager.fileExists(atPath: workspace.localAppsURL.appendingPathComponent("Excel.app").path))
        // 外部为真实套件副本，且不含本地标记文件
        try assertRealAppBundle(externalSuiteURL.appendingPathComponent("Word.app"))
        XCTAssertFalse(fileManager.fileExists(atPath: externalSuiteURL.appendingPathComponent(AppMigrationService.folderPortalMarkerName).path))

        try await service.moveBack(
            app: AppItem(
                name: "Office",
                path: externalSuiteURL,
                status: "已链接",
                isFolder: true,
                appCount: 2
            ),
            localDestinationURL: localSuiteURL,
            progressHandler: nil
        )

        // 还原后本地为真实套件，标记消失，外部已删除
        try assertRealAppBundle(localSuiteURL.appendingPathComponent("Word.app"))
        try assertRealAppBundle(localSuiteURL.appendingPathComponent("Excel.app"))
        XCTAssertEqual(dockUpdates.map { entryPath($0.source) }, [localSuiteURL, externalSuiteURL].map(entryPath))
        XCTAssertEqual(dockUpdates.map { entryPath($0.destination) }, [externalSuiteURL, localSuiteURL].map(entryPath))
        XCTAssertFalse(fileManager.fileExists(atPath: localSuiteURL.appendingPathComponent(AppMigrationService.folderPortalMarkerName).path))
        XCTAssertEqual(try String(contentsOf: localSuiteURL.appendingPathComponent("Manual.pdf"), encoding: .utf8), "manual")
        XCTAssertFalse(fileManager.fileExists(atPath: externalSuiteURL.path))
    }

    func testFolderMirrorDeleteLinkRemovesMirrorKeepsExternal() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localSuiteURL = workspace.localAppsURL.appendingPathComponent("Office")
        let externalSuiteURL = workspace.externalRootURL.appendingPathComponent("Office")
        try fileManager.createDirectory(at: localSuiteURL, withIntermediateDirectories: true)
        try createAppBundle(at: localSuiteURL.appendingPathComponent("Word.app"))
        try createAppBundle(at: localSuiteURL.appendingPathComponent("Excel.app"))

        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try await service.moveAndLink(
            appToMove: AppItem(name: "Office", path: localSuiteURL, status: "本地", isFolder: true, appCount: 2),
            destinationURL: externalSuiteURL,
            isRunning: false,
            progressHandler: nil
        )
        try assertFolderMirror(localSuiteURL, stubAppNames: ["Word.app", "Excel.app"], externalURL: externalSuiteURL)

        // 解链：删除本地镜像，外部真实套件保持完好
        try service.deleteLink(app: AppItem(name: "Office", path: localSuiteURL, status: "已链接", isFolder: true, appCount: 2))
        XCTAssertFalse(fileManager.fileExists(atPath: localSuiteURL.path))
        try assertRealAppBundle(externalSuiteURL.appendingPathComponent("Word.app"))
        try assertRealAppBundle(externalSuiteURL.appendingPathComponent("Excel.app"))
    }

    func testRefreshFolderMirrorPreservesUserDeletionAndUnavailableTargets() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localSuiteURL = workspace.localAppsURL.appendingPathComponent("Office")
        let externalSuiteURL = workspace.externalRootURL.appendingPathComponent("Office")
        try fileManager.createDirectory(at: localSuiteURL, withIntermediateDirectories: true)
        try createAppBundle(at: localSuiteURL.appendingPathComponent("Word.app"))
        try createAppBundle(at: localSuiteURL.appendingPathComponent("Excel.app"))

        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try await service.moveAndLink(
            appToMove: AppItem(name: "Office", path: localSuiteURL, status: "本地", isFolder: true, appCount: 2),
            destinationURL: externalSuiteURL,
            isRunning: false,
            progressHandler: nil
        )
        try assertFolderMirror(localSuiteURL, stubAppNames: ["Word.app", "Excel.app"], externalURL: externalSuiteURL)

        try fileManager.removeItem(at: localSuiteURL.appendingPathComponent("Word.app"))
        // External updates must not undo user deletion or remove temporarily unavailable targets.
        try createAppBundle(at: externalSuiteURL.appendingPathComponent("PowerPoint.app"))
        try "read me".write(to: externalSuiteURL.appendingPathComponent("ReadMe.txt"), atomically: true, encoding: .utf8)
        try fileManager.removeItem(at: externalSuiteURL.appendingPathComponent("Excel.app"))

        service.refreshFolderMirror(at: localSuiteURL, from: externalSuiteURL)

        XCTAssertFalse(fileManager.fileExists(atPath: localSuiteURL.appendingPathComponent("Word.app").path))
        XCTAssertFalse(fileManager.fileExists(atPath: localSuiteURL.appendingPathComponent("PowerPoint.app").path))
        XCTAssertFalse(fileManager.fileExists(atPath: localSuiteURL.appendingPathComponent("ReadMe.txt").path))
        XCTAssertTrue(fileManager.fileExists(atPath: localSuiteURL.appendingPathComponent("Excel.app").path))
        XCTAssertTrue(fileManager.fileExists(atPath: localSuiteURL.appendingPathComponent(AppMigrationService.folderPortalMarkerName).path))
        // Only the user's explicit add command may restore missing/new entries.
        try service.linkApp(appToLink: AppItem(name: "Office", path: externalSuiteURL, status: AppStatus.unlinked, isFolder: true, appCount: 2), destinationURL: localSuiteURL)
        try assertStubPortal(localSuiteURL.appendingPathComponent("Word.app"), pointsTo: externalSuiteURL.appendingPathComponent("Word.app"))
        try assertStubPortal(localSuiteURL.appendingPathComponent("PowerPoint.app"), pointsTo: externalSuiteURL.appendingPathComponent("PowerPoint.app"))
        XCTAssertTrue(fileManager.fileExists(atPath: localSuiteURL.appendingPathComponent("Excel.app").path))

    }

    func testExplicitSuiteAddFailurePreservesExistingEntriesAndPersonalFiles() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let local = w.localAppsURL.appendingPathComponent("Suite")
        let external = w.externalRootURL.appendingPathComponent("Suite")
        for name in ["A.app", "B.app", "C.app"] { try createAppBundle(at: external.appendingPathComponent(name)) }
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        let app = AppItem(name: "Suite", path: external, status: AppStatus.unlinked, isFolder: true, appCount: 3)
        try service.linkApp(appToLink: app, destinationURL: local)
        for name in ["B.app", "C.app"] { try fileManager.removeItem(at: local.appendingPathComponent(name)) }
        let original = try Data(contentsOf: local.appendingPathComponent("A.app/Contents/Info.plist"))
        let note = local.appendingPathComponent("my-notes.txt")
        try Data("keep".utf8).write(to: note)
        try fileManager.removeItem(at: external.appendingPathComponent("C.app/Contents/Info.plist"))
        XCTAssertThrowsError(try service.linkApp(appToLink: app, destinationURL: local))
        XCTAssertFalse(fileManager.fileExists(atPath: local.appendingPathComponent("B.app").path))
        XCTAssertFalse(fileManager.fileExists(atPath: local.appendingPathComponent("C.app").path))
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("A.app/Contents/Info.plist")), original)
        XCTAssertEqual(try String(contentsOf: note), "keep")
    }

    func testExplicitSuiteAddRollsBackInstalledEntriesWhenCommitFails() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let local = w.localAppsURL.appendingPathComponent("Suite")
        let external = w.externalRootURL.appendingPathComponent("Suite")
        for name in ["A.app", "B.app", "C.app"] { try createAppBundle(at: external.appendingPathComponent(name)) }
        let app = AppItem(name: "Suite", path: external, status: AppStatus.unlinked, isFolder: true, appCount: 3)
        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(appToLink: app, destinationURL: local)
        for name in ["B.app", "C.app"] { try fileManager.removeItem(at: local.appendingPathComponent(name)) }
        let fm = SuiteCommitFailingFileManager(folder: local, installedChild: local.appendingPathComponent("B.app"))
        XCTAssertThrowsError(try makeService(fileManager: fm, dockShortcutUpdater: { _, _ in 0 }).linkApp(appToLink: app, destinationURL: local))
        XCTAssertTrue(fm.didFail, "Exercise a failure after the first entry was installed")
        XCTAssertFalse(fileManager.fileExists(atPath: local.appendingPathComponent("B.app").path))
        XCTAssertFalse(fileManager.fileExists(atPath: local.appendingPathComponent("C.app").path))
        try assertStubPortal(local.appendingPathComponent("A.app"), pointsTo: external.appendingPathComponent("A.app"))
    }

    private final class SuiteCommitFailingFileManager: FileManager {
        let folder: URL
        let installedChild: URL
        var didFail = false
        init(folder: URL, installedChild: URL) { self.folder = folder; self.installedChild = installedChild }
        override func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
            if path == folder.path, FileManager.default.fileExists(atPath: installedChild.path) {
                didFail = true
                throw CocoaError(.fileReadNoPermission)
            }
            return try super.attributesOfItem(atPath: path)
        }
    }

    func testExplicitSuiteAddRejectsUnrelatedExistingChildBeforeAddingMissingOnes() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let local = w.localAppsURL.appendingPathComponent("Suite")
        let external = w.externalRootURL.appendingPathComponent("Suite")
        for name in ["A.app", "B.app"] { try createAppBundle(at: external.appendingPathComponent(name)) }
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        let app = AppItem(name: "Suite", path: external, status: AppStatus.unlinked, isFolder: true, appCount: 2)
        try service.linkApp(appToLink: app, destinationURL: local)
        for name in ["A.app", "B.app"] { try fileManager.removeItem(at: local.appendingPathComponent(name)) }
        try createAppBundle(at: local.appendingPathComponent("A.app"), payload: "user installed")
        XCTAssertThrowsError(try service.linkApp(appToLink: app, destinationURL: local))
        XCTAssertFalse(fileManager.fileExists(atPath: local.appendingPathComponent("B.app").path))
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("A.app/Contents/Resources/payload.txt")), "user installed")
        let other = w.rootURL.appendingPathComponent("Other/Suite")
        try createAppBundle(at: other.appendingPathComponent("B.app"))
        XCTAssertThrowsError(try service.linkApp(appToLink: AppItem(name: "Suite", path: other, status: AppStatus.unlinked, isFolder: true, appCount: 1), destinationURL: local))
    }

    func testRefreshFolderMirrorIgnoresLegacySymlinkFolder() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        // 旧版整体符号链接文件夹（无标记文件）
        let externalSuiteURL = workspace.externalRootURL.appendingPathComponent("Office")
        try fileManager.createDirectory(at: externalSuiteURL, withIntermediateDirectories: true)
        try createAppBundle(at: externalSuiteURL.appendingPathComponent("Word.app"))
        let localSuiteURL = workspace.localAppsURL.appendingPathComponent("Office")
        try fileManager.createSymbolicLink(at: localSuiteURL, withDestinationURL: externalSuiteURL)

        // 应安全跳过：不抛错，不改动符号链接
        makeService(dockShortcutUpdater: { _, _ in 0 }).refreshFolderMirror(at: localSuiteURL, from: externalSuiteURL)
        try assertWholeAppSymlink(localSuiteURL, pointsTo: externalSuiteURL)
    }

    func testIOSRelinkUsesStubPortal() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Phone.app")
        let localAppURL = workspace.localAppsURL.appendingPathComponent("Phone.app")
        try createAppBundle(at: externalAppURL, wrappedBundle: true)

        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Phone.app", path: externalAppURL, status: "未链接"),
            destinationURL: localAppURL
        )

        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        let info = localAppURL.appendingPathComponent("Contents/Info.plist")
        XCTAssertTrue(fileManager.fileExists(atPath: info.path), "A successful iOS portal must have metadata")
        let executableDirectory = localAppURL.appendingPathComponent("Contents/MacOS")
        let script = try String(contentsOf: executableDirectory.appendingPathComponent("launcher"))
        XCTAssertTrue(script.contains("\"$(dirname \"$0\")/storage-dialog\" --storage-missing"))
        XCTAssertFalse(script.contains("display dialog \"External storage"))
        let dialog = executableDirectory.appendingPathComponent("storage-dialog")
        XCTAssertTrue(fileManager.isExecutableFile(atPath: dialog.path))
        let bundledDialog = try XCTUnwrap(Bundle.main.url(forResource: "StubLauncherBinary", withExtension: nil))
        XCTAssertEqual(try Data(contentsOf: dialog), try Data(contentsOf: bundledDialog))
    }

    func testDeleteLinkRejectsRealLocalAppBundle() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Safe.app")
        try createAppBundle(at: localAppURL)

        XCTAssertThrowsError(
            try makeService(dockShortcutUpdater: { _, _ in 0 }).deleteLink(
                app: AppItem(name: "Safe.app", path: localAppURL, status: "已链接")
            )
        )
        try assertRealAppBundle(localAppURL)
    }

    func testExternalSuiteStatusPrefersFolderLevelSymlink() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let externalSuiteURL = workspace.externalRootURL.appendingPathComponent("Office")
        try fileManager.createDirectory(at: externalSuiteURL, withIntermediateDirectories: true)
        try createAppBundle(at: externalSuiteURL.appendingPathComponent("Word.app"))
        try createAppBundle(at: externalSuiteURL.appendingPathComponent("Excel.app"))

        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(
                name: "Office",
                path: externalSuiteURL,
                status: "未链接",
                isFolder: true,
                appCount: 2
            ),
            destinationURL: workspace.localAppsURL.appendingPathComponent("Office")
        )

        let scanner = AppScanner()
        let scannedItems = await scanner.scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
        let officeItem = try XCTUnwrap(scannedItems.first(where: { $0.name == "Office" }))
        XCTAssertEqual(officeItem.status, "已链接")
    }

    func testMoveAndLinkRejectsExistingExternalRealAppForOrdinaryLocalStatus() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Conflict.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Conflict.app")
        try createAppBundle(at: localAppURL, payload: "local-real")
        try createAppBundle(at: externalAppURL, payload: "external-real")

        do {
            try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveAndLink(
                appToMove: AppItem(name: "Conflict.app", path: localAppURL, status: AppStatus.local),
                destinationURL: externalAppURL,
                isRunning: false,
                progressHandler: nil
            )
            XCTFail("Expected existing external real app to be rejected")
        } catch {
            try assertRealAppBundle(localAppURL)
            try assertRealAppBundle(externalAppURL)
            XCTAssertEqual(try String(contentsOf: localAppURL.appendingPathComponent("Contents/Resources/payload.txt")), "local-real")
            XCTAssertEqual(try String(contentsOf: externalAppURL.appendingPathComponent("Contents/Resources/payload.txt")), "external-real")
        }
    }

    func testMoveAndLinkAllowsReplacingExternalRealAppWhenPendingMoveOut() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Replace.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Replace.app")
        try createAppBundle(at: localAppURL, payload: "new-local")
        try createAppBundle(at: externalAppURL, payload: "old-external")
        try updateReviewPlist(localAppURL, values: ["CFBundleShortVersionString": "2.0"])

        try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveAndLink(
            appToMove: AppItem(name: "Replace.app", path: localAppURL, status: AppStatus.pendingMoveOut),
            destinationURL: externalAppURL,
            isRunning: false,
            progressHandler: nil
        )

        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        try assertRealAppBundle(externalAppURL)
        XCTAssertEqual(try String(contentsOf: externalAppURL.appendingPathComponent("Contents/Resources/payload.txt")), "new-local")
    }

    func testMoveAndLinkAdoptsLegacyLockWhenReplacingPendingMoveOut() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupPortalLockWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("LegacyLocked.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("LegacyLocked.app")
        try createAppBundle(at: localAppURL, payload: "v2-local")
        try createAppBundle(at: externalAppURL, payload: "v1-external")
        try updateReviewPlist(localAppURL, values: ["CFBundleShortVersionString": "2.0"])
        try updateReviewPlist(externalAppURL, values: ["CFBundleShortVersionString": "1.0"])

        // Simulate a v1.9.0 locked external app (`UF_IMMUTABLE` with no AppUpdateProtectionStore record).
        let lockedFile = externalAppURL.appendingPathComponent("Contents/Resources/payload.txt")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: lockedFile.path)
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: externalAppURL.path)

        try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveAndLink(
            appToMove: AppItem(name: "LegacyLocked.app", path: localAppURL, status: AppStatus.pendingMoveOut),
            destinationURL: externalAppURL,
            isRunning: false,
            progressHandler: nil
        )

        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        try assertRealAppBundle(externalAppURL)
        XCTAssertEqual(try String(contentsOf: externalAppURL.appendingPathComponent("Contents/Resources/payload.txt")), "v2-local")
    }

    func testResolveMoveBackTargetResolvesLocalPortalEvenWhenExternalListIsEmpty() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let externalAppURL = workspace.externalRootURL.appendingPathComponent("MultiDrive.app")
        let localPortalURL = workspace.localAppsURL.appendingPathComponent("MultiDrive.app")
        try createAppBundle(at: externalAppURL, payload: "external-body")
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try service.linkApp(
            appToLink: AppItem(name: "MultiDrive.app", path: externalAppURL, status: AppStatus.unlinked),
            destinationURL: localPortalURL
        )

        let localPortalItem = AppItem(name: "MultiDrive.app", path: localPortalURL, status: AppStatus.linked)
        let resolved = try service.resolveMoveBackTarget(for: localPortalItem, in: [])
        XCTAssertEqual(resolved.path.resolvingSymlinksInPath().path, externalAppURL.resolvingSymlinksInPath().path)
        XCTAssertEqual(resolved.name, "MultiDrive.app")
    }

    func testMoveAndLinkAllowsCleaningExistingAppPortsStubPortalAtExternalTarget() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("StubResidue.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("StubResidue.app")
        let staleRealAppURL = workspace.rootURL.appendingPathComponent("OldExternal/StubResidue.app")
        try createAppBundle(at: localAppURL, payload: "fresh-local")
        try createAppBundle(at: staleRealAppURL, payload: "stale-real")
        try createStubPortal(at: externalAppURL, pointingTo: staleRealAppURL)

        try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveAndLink(
            appToMove: AppItem(name: "StubResidue.app", path: localAppURL, status: AppStatus.local),
            destinationURL: externalAppURL,
            isRunning: false,
            progressHandler: nil
        )

        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        try assertRealAppBundle(externalAppURL)
        XCTAssertEqual(try String(contentsOf: externalAppURL.appendingPathComponent("Contents/Resources/payload.txt")), "fresh-local")
    }

    func testMoveAndLinkAllowsCleaningExistingAppPortsDeepPortalAtExternalTarget() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("DeepResidue.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("DeepResidue.app")
        let staleRealAppURL = workspace.rootURL.appendingPathComponent("OldExternal/DeepResidue.app")
        try createAppBundle(at: localAppURL, payload: "fresh-local")
        try createAppBundle(at: staleRealAppURL, payload: "stale-real")
        try fileManager.createDirectory(at: externalAppURL, withIntermediateDirectories: false)
        try fileManager.createSymbolicLink(
            at: externalAppURL.appendingPathComponent("Contents"),
            withDestinationURL: staleRealAppURL.appendingPathComponent("Contents")
        )

        try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveAndLink(
            appToMove: AppItem(name: "DeepResidue.app", path: localAppURL, status: AppStatus.local),
            destinationURL: externalAppURL,
            isRunning: false,
            progressHandler: nil
        )

        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        try assertRealAppBundle(externalAppURL)
        XCTAssertEqual(try String(contentsOf: externalAppURL.appendingPathComponent("Contents/Resources/payload.txt")), "fresh-local")
    }

    func testMoveAndLinkAllowsCleaningExistingAppPortsHybridPortalAtExternalTarget() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("HybridResidue.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("HybridResidue.app")
        let staleRealAppURL = workspace.rootURL.appendingPathComponent("OldExternal/HybridResidue.app")
        try createAppBundle(at: localAppURL, payload: "fresh-local")
        try createAppBundle(at: staleRealAppURL, payload: "stale-real")
        try fileManager.createDirectory(
            at: externalAppURL.appendingPathComponent("Contents"),
            withIntermediateDirectories: true
        )
        try fileManager.createSymbolicLink(
            at: externalAppURL.appendingPathComponent("Contents/MacOS"),
            withDestinationURL: staleRealAppURL.appendingPathComponent("Contents/MacOS")
        )

        try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveAndLink(
            appToMove: AppItem(name: "HybridResidue.app", path: localAppURL, status: AppStatus.local),
            destinationURL: externalAppURL,
            isRunning: false,
            progressHandler: nil
        )

        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        try assertRealAppBundle(externalAppURL)
        XCTAssertEqual(try String(contentsOf: externalAppURL.appendingPathComponent("Contents/Resources/payload.txt")), "fresh-local")
    }

    func testFailedCopyRemovesPartialDestinationAndCanBeRetried() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Retry.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Retry.app")
        try createAppBundle(at: localAppURL, payload: "keep-original")
        let unreadableURL = localAppURL.appendingPathComponent("Contents/Resources/blocked.dat")
        try Data("retry-payload".utf8).write(to: unreadableURL)
        try fileManager.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadableURL.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadableURL.path) }

        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        let item = AppItem(name: "Retry.app", path: localAppURL, status: AppStatus.local)
        do {
            try await service.moveAndLink(
                appToMove: item,
                destinationURL: externalAppURL,
                isRunning: false,
                progressHandler: nil
            )
            XCTFail("An unreadable source file must fail the migration")
        } catch {
            try assertRealAppBundle(localAppURL)
            XCTAssertFalse(fileManager.fileExists(atPath: externalAppURL.path), "Partial copies must not block a retry")
            XCTAssertEqual(
                try String(contentsOf: localAppURL.appendingPathComponent("Contents/Resources/payload.txt")),
                "keep-original"
            )
        }

        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadableURL.path)
        try await service.moveAndLink(
            appToMove: item,
            destinationURL: externalAppURL,
            isRunning: false,
            progressHandler: nil
        )
        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        XCTAssertEqual(
            try Data(contentsOf: externalAppURL.appendingPathComponent("Contents/Resources/blocked.dat")),
            Data("retry-payload".utf8)
        )
    }

    func testMigrationOnlyRemovesQuarantineAndPreservesOtherExtendedAttributes() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Metadata.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Metadata.app")
        try createAppBundle(at: localAppURL)
        let resourcePath = "Contents/Resources/payload.txt"
        let resourceURL = localAppURL.appendingPathComponent(resourcePath)
        let marker = "preserved-metadata"
        let attributeName = "com.appports.tests.migration"
        let quarantine = "0081;00000000;AppPortsTests;"
        for url in [localAppURL, resourceURL] {
            XCTAssertEqual(marker.withCString { setxattr(url.path, attributeName, $0, marker.utf8.count, 0, 0) }, 0)
            XCTAssertEqual(quarantine.withCString { setxattr(url.path, "com.apple.quarantine", $0, quarantine.utf8.count, 0, 0) }, 0)
        }

        try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveAndLink(
            appToMove: AppItem(name: "Metadata.app", path: localAppURL, status: AppStatus.local),
            destinationURL: externalAppURL,
            isRunning: false,
            progressHandler: nil
        )

        for url in [externalAppURL, externalAppURL.appendingPathComponent(resourcePath)] {
            var buffer = [UInt8](repeating: 0, count: marker.utf8.count)
            let count = getxattr(url.path, attributeName, &buffer, buffer.count, 0, 0)
            XCTAssertEqual(count, marker.utf8.count, "Unrelated extended attributes must survive migration")
            XCTAssertEqual(String(bytes: buffer, encoding: .utf8), marker)
            XCTAssertEqual(getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0), -1)
            XCTAssertEqual(errno, ENOATTR)
        }
    }

    func testSourceDeletionFailureAlwaysKeepsTheCompleteExternalCopy() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let localAppURL = workspace.localAppsURL.appendingPathComponent("ReadOnly.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("ReadOnly.app")
        try createAppBundle(at: localAppURL, payload: "complete-copy")
        let blockedRelativePath = "Contents/Resources/blocked"
        let blockedURL = localAppURL.appendingPathComponent(blockedRelativePath)
        try fileManager.createDirectory(at: blockedURL, withIntermediateDirectories: true)
        try Data("locked-content".utf8).write(to: blockedURL.appendingPathComponent("locked.dat"))
        for index in 0..<30 {
            try Data("payload-\(index)".utf8).write(
                to: localAppURL.appendingPathComponent("Contents/Resources/normal-\(index).dat")
            )
        }
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: blockedURL.path)
        defer {
            for root in [localAppURL, externalAppURL] {
                try? fileManager.setAttributes(
                    [.posixPermissions: 0o755],
                    ofItemAtPath: root.appendingPathComponent(blockedRelativePath).path
                )
            }
        }

        let result = try await makeService(dockShortcutUpdater: { _, _ in 0 }, transferHooks: .init(checkpoint: { point, _ in
            if point == .beforeCleanup { throw CocoaError(.fileWriteNoPermission) }
        })).moveAndLink(
            appToMove: AppItem(name: "ReadOnly.app", path: localAppURL, status: AppStatus.local),
            destinationURL: externalAppURL, isRunning: false, progressHandler: nil)
        XCTAssertTrue(result.isSwitchComplete)
        XCTAssertTrue(result.pendingTasks.contains { $0.kind == .oldCopy })
        do {
            try assertRealAppBundle(externalAppURL)
            for index in 0..<30 {
                XCTAssertEqual(
                    try Data(contentsOf: externalAppURL.appendingPathComponent("Contents/Resources/normal-\(index).dat")),
                    Data("payload-\(index)".utf8)
                )
            }
            XCTAssertEqual(
                try Data(contentsOf: externalAppURL.appendingPathComponent("\(blockedRelativePath)/locked.dat")),
                Data("locked-content".utf8)
            )
        }
    }

    func testCancelledRestoreCleansReadOnlyCopyAndRestoresTheOriginalPortal() async throws {
        let workspace = try makeWorkspace()
        defer { try? SignatureSnapshot.remove(workspace.rootURL); cleanupWorkspace(workspace.rootURL) }
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Cancelled.app")
        let localAppURL = workspace.localAppsURL.appendingPathComponent("Cancelled.app")
        try createAppBundle(at: externalAppURL, payload: "keep-external-source")
        let largePayload = Data(repeating: 0xA5, count: 6 * 1024 * 1024)
        let largePayloadPath = "Contents/Resources/large.dat"
        try largePayload.write(to: externalAppURL.appendingPathComponent(largePayloadPath))
        try fileManager.createSymbolicLink(at: localAppURL, withDestinationURL: externalAppURL)

        let restoreTask = Task {
            try await makeService(dockShortcutUpdater: { _, _ in
                XCTFail("A cancelled restore must keep the external Dock target")
                return 0
            }).moveBack(
                app: AppItem(name: "Cancelled.app", path: externalAppURL, status: AppStatus.linked),
                localDestinationURL: localAppURL
            ) { progress in
                guard progress.copiedBytes > 0 else { return }
                // Reproduce a cancellation after directory permissions have become read-only,
                // without depending on filesystem enumeration order or wall-clock timing.
                do {
                    let pending = try XCTUnwrap(self.transferStore.records().first)
                    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: pending.candidateURL.path)
                    withUnsafeCurrentTask { $0?.cancel() }
                } catch {
                    XCTFail("Failed to prepare the read-only cancellation: \(error)")
                }
            }
        }

        do {
            try await restoreTask.value
            XCTFail("The cancelled copy must fail the restore")
        } catch is CancellationError {
            // The original cancellation must propagate after cleanup and portal restoration.
        }

        let interrupted = try XCTUnwrap(transferStore.records().first)
        _ = try await makeService(dockShortcutUpdater: { _, _ in 0 }).cancelTransfer(operationID: interrupted.id)
        try assertWholeAppSymlink(localAppURL, pointsTo: externalAppURL)
        try assertRealAppBundle(externalAppURL)
        XCTAssertEqual(try Data(contentsOf: externalAppURL.appendingPathComponent(largePayloadPath)), largePayload)
        XCTAssertEqual(
            try String(contentsOf: externalAppURL.appendingPathComponent("Contents/Resources/payload.txt")),
            "keep-external-source"
        )
    }

    func testCancelledRestorePreservesConcurrentReplacementAndOriginalExternalSource() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("One.app")
        let local = w.localAppsURL.appendingPathComponent("One.app")
        try createAppBundle(at: external)
        try Data(repeating: 7, count: 6 * 1024 * 1024).write(to: external.appendingPathComponent("Contents/Resources/large.dat"))
        try fileManager.createSymbolicLink(at: local, withDestinationURL: external)
        let task = Task {
            try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveBack(
                app: AppItem(name: "One.app", path: external, status: AppStatus.linked), localDestinationURL: local) { progress in
                    guard progress.copiedBytes > 0 else { return }
                    do {
                        try self.fileManager.removeItem(at: local)
                        try self.createAppBundle(at: local, payload: "user replacement")
                        withUnsafeCurrentTask { $0?.cancel() }
                    } catch { XCTFail("Could not prepare replacement: \(error)") }
                }
        }
        do { _ = try await task.value; XCTFail("Expected cancelled restore") }
        catch is CancellationError {}
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("Contents/Resources/payload.txt")), "user replacement")
        try assertRealAppBundle(external)
        let pending = try XCTUnwrap(transferStore.records().first)
        _ = try await makeService(dockShortcutUpdater: { _, _ in 0 }).cancelTransfer(operationID: pending.id)
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("Contents/Resources/payload.txt")), "user replacement")
    }

    func testRestorePreservesExpandedPortalReplacedByRealAppDuringCopy() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Suite")
        let destination = w.localAppsURL.appendingPathComponent("Suite")
        let expanded = w.localAppsURL.appendingPathComponent("One.app")
        try createAppBundle(at: external.appendingPathComponent("One.app"))
        try Data(repeating: 7, count: 6 * 1024 * 1024).write(to: external.appendingPathComponent("large.dat"))
        try fileManager.createSymbolicLink(at: expanded, withDestinationURL: external.appendingPathComponent("One.app"))
        let replacement = AppMigrationReplacementGate()
        let result = try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveBack(
            app: AppItem(name: "Suite", path: external, status: AppStatus.linked, isFolder: true, appCount: 1),
            localDestinationURL: destination) { progress in
                guard progress.copiedBytes > 0, await replacement.claim() else { return }
                do {
                    try self.fileManager.removeItem(at: expanded)
                    try self.createAppBundle(at: expanded, payload: "user replacement")
                } catch { XCTFail("Could not create concurrent replacement: \(error)") }
            }
        let didReplace = await replacement.wasClaimed
        XCTAssertTrue(didReplace)
        XCTAssertEqual(try String(contentsOf: expanded.appendingPathComponent("Contents/Resources/payload.txt")), "user replacement")
        XCTAssertFalse(result.retiredLocalPortalURLs.contains(expanded))
    }

    func testFolderCreationFallbackDoesNotDeleteRacingRealApp() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Suite")
        let local = w.localAppsURL.appendingPathComponent("Suite")
        try createAppBundle(at: external.appendingPathComponent("One.app"))
        let fm = PortalCreationRacingFileManager {
            try self.createAppBundle(at: local.appendingPathComponent("One.app"), payload: "user replacement")
        }
        XCTAssertThrowsError(try makeService(fileManager: fm, dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Suite", path: external, status: AppStatus.unlinked, isFolder: true, appCount: 1), destinationURL: local))
        XCTAssertTrue(fm.didReplace)
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("One.app/Contents/Resources/payload.txt")), "user replacement")
    }

    private final class PortalCreationRacingFileManager: FileManager {
        let replace: () throws -> Void
        var didReplace = false
        init(replace: @escaping () throws -> Void) { self.replace = replace }
        override func copyItem(at source: URL, to destination: URL) throws {
            try super.copyItem(at: source, to: destination)
            if !didReplace, destination.lastPathComponent == "launcher", destination.path.contains(".appports-create-") {
                didReplace = true
                try replace()
            }
        }
    }

    func testCancelledFolderRestorePreservesDeletedChildAndCustomFiles() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Suite")
        let local = w.localAppsURL.appendingPathComponent("Suite")
        try createAppBundle(at: external.appendingPathComponent("One.app"))
        try createAppBundle(at: external.appendingPathComponent("Two.app"))
        try Data(repeating: 7, count: 6 * 1024 * 1024).write(to: external.appendingPathComponent("large.dat"))
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try service.linkApp(appToLink: AppItem(name: "Suite", path: external, status: AppStatus.unlinked, isFolder: true, appCount: 2), destinationURL: local)
        try fileManager.removeItem(at: local.appendingPathComponent("Two.app"))
        let note = local.appendingPathComponent("personal.txt")
        let addition = AppMigrationReplacementGate()
        let task = Task {
            try await service.moveBack(app: AppItem(name: "Suite", path: external, status: AppStatus.linked, isFolder: true, appCount: 2), localDestinationURL: local) { progress in
                guard progress.copiedBytes > 0, await addition.claim() else { return }
                do { try Data("keep note".utf8).write(to: note) }
                catch { XCTFail("Could not add the concurrent personal file: \(error)") }
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { try await task.value; XCTFail("Restore should be cancelled") }
        catch is CancellationError {}
        let didAddNote = await addition.wasClaimed
        XCTAssertTrue(didAddNote)
        let pending = try XCTUnwrap(transferStore.records().first)
        _ = try await service.cancelTransfer(operationID: pending.operationID)
        XCTAssertFalse(fileManager.fileExists(atPath: local.appendingPathComponent("Two.app").path))
        XCTAssertEqual(try String(contentsOf: note), "keep note")
        try assertStubPortal(local.appendingPathComponent("One.app"), pointsTo: external.appendingPathComponent("One.app"))
    }

    func testDockSyncFailureDoesNotUndoCompletedMigrationOrRestore() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let localAppURL = workspace.localAppsURL.appendingPathComponent("DockWriteFailure.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("DockWriteFailure.app")
        try createAppBundle(at: localAppURL, payload: "keep-complete-app")
        var attempts = 0
        let service = makeService(dockShortcutUpdater: { _, _ in
            attempts += 1
            throw CocoaError(.fileWriteNoPermission)
        })

        try await service.moveAndLink(
            appToMove: AppItem(name: "DockWriteFailure.app", path: localAppURL, status: AppStatus.local),
            destinationURL: externalAppURL, isRunning: false, progressHandler: nil
        )
        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        try assertRealAppBundle(externalAppURL)

        try await service.moveBack(
            app: AppItem(name: "DockWriteFailure.app", path: externalAppURL, status: AppStatus.linked),
            localDestinationURL: localAppURL, progressHandler: nil
        )
        try assertRealAppBundle(localAppURL)
        XCTAssertEqual(try String(contentsOf: localAppURL.appendingPathComponent("Contents/Resources/payload.txt")), "keep-complete-app")
        XCTAssertFalse(fileManager.fileExists(atPath: externalAppURL.path))
        XCTAssertEqual(attempts, 2)
    }

    func testRepairDockUsesExistingPortalWithoutRequiringVersionChange() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let localAppURL = workspace.localAppsURL.appendingPathComponent("Existing.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Existing.app")
        try createAppBundle(at: externalAppURL)
        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Existing.app", path: externalAppURL, status: AppStatus.unlinked),
            destinationURL: localAppURL
        )
        var updates = 0
        let service = makeService(dockShortcutUpdater: { source, destination in
            XCTAssertEqual(source, localAppURL)
            XCTAssertEqual(destination.resolvingSymlinksInPath(), externalAppURL.resolvingSymlinksInPath())
            updates += 1
            return 1
        })

        XCTAssertEqual(try service.repairDockShortcuts(for: AppItem(
            name: "Existing.app", path: localAppURL, status: AppStatus.linked
        )), 1)
        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        XCTAssertEqual(updates, 1)

        try fileManager.removeItem(at: externalAppURL)
        XCTAssertThrowsError(try service.repairDockShortcuts(for: AppItem(
            name: "Existing.app", path: localAppURL, status: AppStatus.linked
        )))
        XCTAssertEqual(updates, 1, "An offline portal must not redirect Dock to a missing app")
    }

    func testRepairDockRejectsStaleLinkedStatusOnARealLocalApp() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let realAppURL = workspace.localAppsURL.appendingPathComponent("Real.app").resolvingSymlinksInPath()
        try createAppBundle(at: realAppURL)
        let service = makeService(dockShortcutUpdater: { _, _ in
            XCTFail("A real local app is not an AppPorts portal")
            return 0
        })
        XCTAssertThrowsError(try service.repairDockShortcuts(for: AppItem(
            name: "Real.app", path: realAppURL, status: AppStatus.linked
        )))
    }

    func testRepairDockResolvesLegacyHybridComponents() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let localAppURL = workspace.localAppsURL.appendingPathComponent("Legacy.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Legacy.app")
        try createAppBundle(at: externalAppURL)
        try fileManager.createDirectory(at: localAppURL.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try fileManager.copyItem(
            at: externalAppURL.appendingPathComponent("Contents/Info.plist"),
            to: localAppURL.appendingPathComponent("Contents/Info.plist")
        )
        try fileManager.createSymbolicLink(
            at: localAppURL.appendingPathComponent("Contents/MacOS"),
            withDestinationURL: externalAppURL.appendingPathComponent("Contents/MacOS")
        )
        let service = makeService(dockShortcutUpdater: { source, destination in
            XCTAssertEqual(source, localAppURL)
            XCTAssertEqual(destination.resolvingSymlinksInPath(), externalAppURL.resolvingSymlinksInPath())
            return 1
        })
        XCTAssertEqual(try service.repairDockShortcuts(for: AppItem(
            name: "Legacy.app", path: localAppURL, status: AppStatus.linked
        )), 1)
    }

    func testRepairDockFolderKeepsTheCustomLocalSourcePath() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let customAppsURL = workspace.rootURL.appendingPathComponent("My Apps 中文")
        try fileManager.createDirectory(at: customAppsURL, withIntermediateDirectories: true)
        let localSuiteURL = customAppsURL.appendingPathComponent("Office")
        let externalSuiteURL = workspace.externalRootURL.appendingPathComponent("Office")
        try createAppBundle(at: externalSuiteURL.appendingPathComponent("Word.app"))
        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Office", path: externalSuiteURL, status: AppStatus.unlinked, isFolder: true, appCount: 1),
            destinationURL: localSuiteURL
        )
        let service = makeService(dockShortcutUpdater: { source, destination in
            XCTAssertEqual(source, localSuiteURL)
            XCTAssertEqual(destination.path, externalSuiteURL.path)
            return 1
        })
        XCTAssertEqual(try service.repairDockShortcuts(for: AppItem(
            name: "Office", path: localSuiteURL, status: AppStatus.linked, isFolder: true, appCount: 1
        )), 1)
    }

    func testRestoreRepairsLegacyFlattenedDockPaths() async throws {
        for containerKind in [AppContainerKind.appSuiteFolder, .singleAppContainer] {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            let customAppsURL = workspace.rootURL.appendingPathComponent("Custom Applications")
            try fileManager.createDirectory(at: customAppsURL, withIntermediateDirectories: true)
            let localSuiteURL = customAppsURL.appendingPathComponent("Office")
            let externalSuiteURL = workspace.externalRootURL.appendingPathComponent("Office")
            let externalAppURL = externalSuiteURL.appendingPathComponent("Word.app")
            let flattenedPortalURL = customAppsURL.appendingPathComponent("Word.app")
            try createAppBundle(at: externalAppURL)
            try createStubPortal(at: flattenedPortalURL, pointingTo: externalAppURL)
            var updates: [(source: URL, destination: URL)] = []
            let service = makeService(dockShortcutUpdater: { source, destination in
                XCTAssertTrue(self.fileManager.fileExists(atPath: destination.path))
                updates.append((source, destination))
                return 1
            })

            let app = AppItem(
                name: "Office", path: externalSuiteURL, bundleURL: externalAppURL, status: AppStatus.linked,
                isFolder: containerKind == .appSuiteFolder, containerKind: containerKind, appCount: 1
            )
            let destination = service.localDestinationForRestore(
                of: app, defaultDirectory: workspace.localAppsURL, additionalDirectories: [customAppsURL]
            )
            XCTAssertEqual(destination, localSuiteURL, "Restore the complete container in its original custom directory")
            let result = try await service.moveBack(
                app: app, localDestinationURL: destination, progressHandler: nil
            )
            XCTAssertEqual(result.retiredLocalPortalURLs.map { $0.standardizedFileURL.path }, [flattenedPortalURL.standardizedFileURL.path])
            XCTAssertFalse(result.externalSourceRemains)
            var localRows = [AppItem(name: "Word.app", path: flattenedPortalURL, status: AppStatus.linked)]
            var externalRows = [app, AppItem(name: "Word.app", path: externalAppURL, status: AppStatus.linked)]
            AppListTransfer.movedBack(app, localDestination: destination,
                                      externalSourceRemains: result.externalSourceRemains,
                                      retiredLocalURLs: result.retiredLocalPortalURLs)
                .apply(localApps: &localRows, externalApps: &externalRows)
            XCTAssertEqual(localRows.map(\.path), [destination])
            XCTAssertEqual(localRows.first?.status, AppStatus.local)
            XCTAssertTrue(externalRows.isEmpty)
            XCTAssertEqual(updates.map { $0.source.path }, [externalSuiteURL.path, flattenedPortalURL.path])
            XCTAssertEqual(updates.map { $0.destination.path }, [localSuiteURL.path, localSuiteURL.appendingPathComponent("Word.app").path])
            try assertRealAppBundle(localSuiteURL.appendingPathComponent("Word.app"))
            XCTAssertFalse(fileManager.fileExists(atPath: flattenedPortalURL.path))
        }
    }

    func testRestoreRefusesFolderPortalForAnotherExternalSuite() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let localSuiteURL = workspace.localAppsURL.appendingPathComponent("Office")
        let requestedSuiteURL = workspace.externalRootURL.appendingPathComponent("Office")
        let existingSuiteURL = workspace.externalRootURL.appendingPathComponent("Another Office")
        try createAppBundle(at: requestedSuiteURL.appendingPathComponent("Word.app"), payload: "requested")
        try createAppBundle(at: existingSuiteURL.appendingPathComponent("Word.app"), payload: "existing")
        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Office", path: existingSuiteURL, status: AppStatus.unlinked, isFolder: true, appCount: 1),
            destinationURL: localSuiteURL
        )
        let markerURL = localSuiteURL.appendingPathComponent(AppMigrationService.folderPortalMarkerName)
        let originalMarker = try Data(contentsOf: markerURL)
        let service = makeService(dockShortcutUpdater: { _, _ in
            XCTFail("A conflicting suite must not update any Dock shortcut")
            return 0
        })
        do {
            try await service.moveBack(
                app: AppItem(name: "Office", path: requestedSuiteURL, status: AppStatus.linked, isFolder: true, appCount: 1),
                localDestinationURL: localSuiteURL, progressHandler: nil
            )
            XCTFail("A folder marker for another external suite is a conflict")
        } catch {
            XCTAssertEqual(try Data(contentsOf: markerURL), originalMarker)
            try assertStubPortal(localSuiteURL.appendingPathComponent("Word.app"), pointsTo: existingSuiteURL.appendingPathComponent("Word.app"))
            try assertRealAppBundle(requestedSuiteURL.appendingPathComponent("Word.app"))
            try assertRealAppBundle(existingSuiteURL.appendingPathComponent("Word.app"))
        }
    }

    func testRestoreUpdatesDockEvenWhenExternalCleanupFails() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let localAppURL = workspace.localAppsURL.appendingPathComponent("Cleanup.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Cleanup.app")
        try createAppBundle(at: externalAppURL)
        try createStubPortal(at: localAppURL, pointingTo: externalAppURL)
        var updates = 0
        let service = makeService(
            dockShortcutUpdater: { source, destination in
                XCTAssertEqual(self.entryPath(source), self.entryPath(externalAppURL))
                XCTAssertEqual(self.entryPath(destination), self.entryPath(localAppURL))
                try self.assertRealAppBundle(destination)
                updates += 1
                return 1
            }, transferHooks: .init(checkpoint: { point, _ in
                if point == .beforeCleanup { throw CocoaError(.fileWriteNoPermission) }
            })
        )

        let result = try await service.moveBack(
            app: AppItem(name: "Cleanup.app", path: externalAppURL, status: AppStatus.linked),
            localDestinationURL: localAppURL, progressHandler: nil
        )
        try assertRealAppBundle(localAppURL)
        try assertRealAppBundle(externalAppURL)
        XCTAssertEqual(updates, 1)
        XCTAssertTrue(result.externalSourceRemains)
        XCTAssertTrue(result.retiredLocalPortalURLs.isEmpty)
    }

    func testAppleScriptEscapingHandlesQuotesBackslashesSpacesAndUnicode() {
        let path = "/tmp/AppPorts it's \"quoted\"/中文/Slash\\Name.app"
        let literal = AppMigrationService.appleScriptStringLiteral(path)

        XCTAssertTrue(literal.hasPrefix("\""))
        XCTAssertTrue(literal.hasSuffix("\""))
        XCTAssertTrue(literal.contains("\\\"quoted\\\""))
        XCTAssertTrue(literal.contains("Slash\\\\Name.app"))
        XCTAssertTrue(literal.contains("it's"))
    }

    // MARK: - 还原前把「本地入口记录」换成外部本体

    /// 「修复步骤」等入口给到的是本地那一条记录（path 指向 stub / 符号链接），
    /// 直接拿去还原会变成「入口还原到入口自己」，入口检查认不出，于是报
    /// 「本地已存在同名真实文件，无法覆盖」。这里验证能解析出外部本体记录。
    func testExternalCounterpartResolvesStubPortalToExternalRecord() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Mole.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Mole.app")
        try createAppBundle(at: externalAppURL)

        let service = makeService()
        try service.linkApp(
            appToLink: AppItem(name: "Mole.app", path: externalAppURL, status: AppStatus.unlinked),
            destinationURL: localAppURL
        )
        try assertStubPortal(localAppURL, pointsTo: externalAppURL)

        let localRecord = AppItem(name: "Mole.app", path: localAppURL, status: AppStatus.linked)
        let externalRecord = AppItem(name: "Mole.app", path: externalAppURL, status: AppStatus.linked)

        let resolved = try XCTUnwrap(service.externalCounterpart(of: localRecord, in: [externalRecord]))
        XCTAssertEqual(resolved.path.standardizedFileURL, externalAppURL.standardizedFileURL)
    }

    func testExternalCounterpartIgnoresRecordsThatAreNotLocalPortals() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localRealURL = workspace.localAppsURL.appendingPathComponent("Real.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Mole.app")
        try createAppBundle(at: externalAppURL)

        let service = makeService()
        let externalRecord = AppItem(name: "Mole.app", path: externalAppURL, status: AppStatus.linked)

        // 已经是外部本体：不该被改写
        XCTAssertNil(service.externalCounterpart(of: externalRecord, in: [externalRecord]))

        // 本地实体（非入口）：不该被解析到外部
        try createAppBundle(at: localRealURL)
        let localRealRecord = AppItem(name: "Real.app", path: localRealURL, status: AppStatus.local)
        XCTAssertNil(service.externalCounterpart(of: localRealRecord, in: [externalRecord]))

        // 确实是入口，但外部列表里没有对应本体（例如还没扫到）：不猜
        let localLinkURL = workspace.localAppsURL.appendingPathComponent("Link.app")
        try fileManager.createSymbolicLink(at: localLinkURL, withDestinationURL: externalAppURL)
        let linkedRecord = AppItem(name: "Link.app", path: localLinkURL, status: AppStatus.linked)
        XCTAssertNil(service.externalCounterpart(of: linkedRecord, in: []))

        // 文件夹镜像走 folder operation，不在这里处理
        let folderRecord = AppItem(name: "Office", path: localLinkURL, status: AppStatus.linked, isFolder: true)
        XCTAssertNil(service.externalCounterpart(of: folderRecord, in: [externalRecord]))
    }

    /// 回归：拿到本地入口记录时，还原目标会被算成入口自己，moveBack 于是报
    /// 「本地已存在同名真实文件，无法覆盖」。换成外部本体记录后必须能正常还原。
    func testMoveBackAfterResolvingLocalPortalRecordSucceeds() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Mole.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Mole.app")
        try createAppBundle(at: externalAppURL)

        let service = makeService()
        try service.linkApp(
            appToLink: AppItem(name: "Mole.app", path: externalAppURL, status: AppStatus.unlinked),
            destinationURL: localAppURL
        )
        try assertStubPortal(localAppURL, pointsTo: externalAppURL)
        let localRecord = AppItem(name: "Mole.app", path: localAppURL, status: AppStatus.linked)
        let externalRecord = AppItem(name: "Mole.app", path: externalAppURL, status: AppStatus.linked)

        // 记录根因：传本地入口记录时，还原目标 == 入口自己
        XCTAssertEqual(
            service.localDestinationForRestore(of: localRecord, defaultDirectory: workspace.localAppsURL).standardizedFileURL,
            localAppURL.standardizedFileURL
        )

        // 修复后的路径：先解析成外部本体，再还原
        let resolved = try XCTUnwrap(service.externalCounterpart(of: localRecord, in: [externalRecord]))
        let destination = service.localDestinationForRestore(of: resolved, defaultDirectory: workspace.localAppsURL)
        XCTAssertEqual(destination.standardizedFileURL, localAppURL.standardizedFileURL)

        try await service.moveBack(app: resolved, localDestinationURL: destination, progressHandler: nil)
        try assertRealAppBundle(localAppURL)
        XCTAssertFalse(fileManager.fileExists(atPath: externalAppURL.path))
    }

    func testLinkCopiesLockedPkgInfoContentsWithoutChangingOriginalMetadata() throws {
        let w = try makeWorkspace()
        defer { cleanupPortalLockWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Locked.app")
        let local = w.localAppsURL.appendingPathComponent("Locked.app")
        try createAppBundle(at: external)
        let source = external.appendingPathComponent("Contents/PkgInfo")
        let bytes = Data("APPLLOCK".utf8)
        try bytes.write(to: source)
        let attributeName = "com.appports.tests.portal-lock"
        let marker = Data("original metadata".utf8)
        try setPortalTestAttribute(marker, name: attributeName, at: source)
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: source.path)
        let originalFlags = try portalTestFlags(at: source)

        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Locked.app", path: external, status: AppStatus.unlinked), destinationURL: local)

        let copied = local.appendingPathComponent("Contents/PkgInfo")
        XCTAssertEqual(try Data(contentsOf: copied), bytes)
        XCTAssertEqual(try portalTestFlags(at: copied) & UInt32(UF_IMMUTABLE), 0)
        XCTAssertEqual(try fileManager.attributesOfItem(atPath: copied.path)[.type] as? FileAttributeType, .typeRegular)
        try assertStubPortal(local, pointsTo: external)
        try assertPortalSignature(local)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try portalTestFlags(at: source), originalFlags)
        XCTAssertEqual(try portalTestAttribute(name: attributeName, at: source), marker)
        try assertNoPortalStaging(in: w.localAppsURL)
    }

    func testRefreshRepairsLockedPkgInfoAndIconAndRemovesOldStaging() throws {
        let w = try makeWorkspace()
        defer { cleanupPortalLockWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Locked.app")
        let local = w.localAppsURL.appendingPathComponent("Locked.app")
        try createAppBundle(at: external)
        try updateReviewPlist(external, values: ["CFBundleIconFile": "AppIcon"])
        let sourceIcon = external.appendingPathComponent("Contents/Resources/AppIcon.icns")
        try Data("old icon".utf8).write(to: sourceIcon)
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try service.linkApp(appToLink: AppItem(name: "Locked.app", path: external, status: AppStatus.unlinked), destinationURL: local)
        for path in ["Contents/PkgInfo", "Contents/Resources/AppIcon.icns"] {
            try fileManager.setAttributes([.immutable: true], ofItemAtPath: local.appendingPathComponent(path).path)
        }
        let newIcon = Data("updated icon".utf8)
        try newIcon.write(to: sourceIcon)
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: sourceIcon.path)
        let originalIconFlags = try portalTestFlags(at: sourceIcon)

        XCTAssertTrue(service.refreshStubPortal(at: local, from: external, force: true))

        for path in ["Contents/PkgInfo", "Contents/Resources/AppIcon.icns"] {
            XCTAssertEqual(try portalTestFlags(at: local.appendingPathComponent(path)) & UInt32(UF_IMMUTABLE), 0)
        }
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("Contents/Resources/AppIcon.icns")), newIcon)
        XCTAssertEqual(try Data(contentsOf: sourceIcon), newIcon)
        XCTAssertEqual(try portalTestFlags(at: sourceIcon), originalIconFlags)
        try assertStubPortal(local, pointsTo: external)
        try assertPortalSignature(local)
        try assertNoPortalStaging(in: w.localAppsURL)
    }

    func testRefreshUpdatesNamedIconPackageWithoutChangingExternalResources() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Icon.app")
        let local = w.localAppsURL.appendingPathComponent("Icon.app")
        try createAppBundle(at: external)
        try updateReviewPlist(external, values: ["CFBundleIconName": "AppIcon"])
        let sourcePackage = external.appendingPathComponent("Contents/Resources/AppIcon.icon")
        try fileManager.createDirectory(at: sourcePackage, withIntermediateDirectories: true)
        try Data("{\"version\":1}".utf8).write(to: sourcePackage.appendingPathComponent("icon.json"))
        try Data("old layer".utf8).write(to: sourcePackage.appendingPathComponent("OldLayer.txt"))
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try service.linkApp(appToLink: AppItem(name: "Icon.app", path: external, status: AppStatus.unlinked), destinationURL: local)
        let updatedManifest = Data("{\"version\":2}".utf8)
        let updatedLayer = Data("new layer".utf8)
        try updatedManifest.write(to: sourcePackage.appendingPathComponent("icon.json"))
        try fileManager.removeItem(at: sourcePackage.appendingPathComponent("OldLayer.txt"))
        try fileManager.createDirectory(at: sourcePackage.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try updatedLayer.write(to: sourcePackage.appendingPathComponent("Assets/NewLayer.txt"))
        let originalFingerprint = try SignatureSnapshot.fingerprint(of: external)

        XCTAssertTrue(service.refreshStubPortal(at: local, from: external, force: true))

        let localPackage = local.appendingPathComponent("Contents/Resources/AppIcon.icon")
        XCTAssertEqual(try Data(contentsOf: localPackage.appendingPathComponent("icon.json")), updatedManifest)
        XCTAssertEqual(try Data(contentsOf: localPackage.appendingPathComponent("Assets/NewLayer.txt")), updatedLayer)
        XCTAssertFalse(fileManager.fileExists(atPath: localPackage.appendingPathComponent("OldLayer.txt").path))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: local.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any])
        XCTAssertEqual(info["CFBundleIconName"] as? String, "AppIcon")
        XCTAssertTrue((info["AppPortsPresentationResources"] as? [String] ?? []).contains("AppIcon.icon"))
        XCTAssertEqual(try SignatureSnapshot.fingerprint(of: external), originalFingerprint)
        try assertPortalSignature(local)
        try assertNoPortalStaging(in: w.localAppsURL)
    }

    func testRefreshRemovesObsoleteNamedIconPackageWithoutChangingExternalResources() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Icon.app")
        let local = w.localAppsURL.appendingPathComponent("Icon.app")
        try createAppBundle(at: external)
        try updateReviewPlist(external, values: ["CFBundleIconName": "AppIcon"])
        let sourcePackage = external.appendingPathComponent("Contents/Resources/AppIcon.icon")
        try fileManager.createDirectory(at: sourcePackage, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: sourcePackage.appendingPathComponent("icon.json"))
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try service.linkApp(appToLink: AppItem(name: "Icon.app", path: external, status: AppStatus.unlinked), destinationURL: local)
        let sourceInfo = external.appendingPathComponent("Contents/Info.plist")
        var sourcePlist = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: sourceInfo), format: nil) as? [String: Any])
        sourcePlist.removeValue(forKey: "CFBundleIconName")
        try PropertyListSerialization.data(fromPropertyList: sourcePlist, format: .xml, options: 0).write(to: sourceInfo)
        try fileManager.removeItem(at: sourcePackage)
        let originalFingerprint = try SignatureSnapshot.fingerprint(of: external)

        XCTAssertTrue(service.refreshStubPortal(at: local, from: external, force: true))

        XCTAssertFalse(fileManager.fileExists(atPath: local.appendingPathComponent("Contents/Resources/AppIcon.icon").path))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: local.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any])
        XCTAssertNil(info["CFBundleIconName"])
        XCTAssertFalse((info["AppPortsPresentationResources"] as? [String] ?? []).contains("AppIcon.icon"))
        XCTAssertEqual(try SignatureSnapshot.fingerprint(of: external), originalFingerprint)
        try assertPortalSignature(local)
        try assertNoPortalStaging(in: w.localAppsURL)
    }

    func testLinkMaterializesInternalPkgInfoSymlinkWithoutUnlockingTarget() throws {
        let w = try makeWorkspace()
        defer { cleanupPortalLockWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Internal.app")
        let local = w.localAppsURL.appendingPathComponent("Internal.app")
        try createAppBundle(at: external)
        let source = external.appendingPathComponent("Contents/PkgInfo")
        let target = external.appendingPathComponent("Contents/Resources/PackageIdentity")
        try fileManager.moveItem(at: source, to: target)
        try fileManager.createSymbolicLink(atPath: source.path, withDestinationPath: "Resources/PackageIdentity")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: target.path)
        let original = try Data(contentsOf: target)
        let originalFlags = try portalTestFlags(at: target)

        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Internal.app", path: external, status: AppStatus.unlinked), destinationURL: local)

        let copied = local.appendingPathComponent("Contents/PkgInfo")
        XCTAssertEqual(try fileManager.attributesOfItem(atPath: copied.path)[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual(try Data(contentsOf: copied), original)
        XCTAssertEqual(try portalTestFlags(at: copied) & UInt32(UF_IMMUTABLE), 0)
        XCTAssertEqual(try fileManager.destinationOfSymbolicLink(atPath: source.path), "Resources/PackageIdentity")
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertEqual(try portalTestFlags(at: target), originalFlags)
        try assertPortalSignature(local)
        try assertNoPortalStaging(in: w.localAppsURL)
    }

    func testLinkRejectsExternalAndDanglingPkgInfoSymlinksWithoutChangingTargets() throws {
        for dangling in [false, true] {
            let w = try makeWorkspace()
            defer { cleanupPortalLockWorkspace(w.rootURL) }
            let external = w.externalRootURL.appendingPathComponent("Unsafe.app")
            let local = w.localAppsURL.appendingPathComponent("Unsafe.app")
            try createAppBundle(at: external)
            let source = external.appendingPathComponent("Contents/PkgInfo")
            let target = w.rootURL.appendingPathComponent("OutsidePkgInfo")
            let original = Data("APPLKEEP".utf8)
            if !dangling {
                try original.write(to: target)
                try fileManager.setAttributes([.immutable: true], ofItemAtPath: target.path)
            }
            let originalFlags = dangling ? nil : try portalTestFlags(at: target)
            try fileManager.removeItem(at: source)
            try fileManager.createSymbolicLink(at: source, withDestinationURL: target)

            XCTAssertThrowsError(try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
                appToLink: AppItem(name: "Unsafe.app", path: external, status: AppStatus.unlinked), destinationURL: local),
                                 "PkgInfo links outside the application must be rejected, including dangling links")

            XCTAssertFalse(fileManager.fileExists(atPath: local.path))
            XCTAssertEqual(try fileManager.destinationOfSymbolicLink(atPath: source.path), target.path)
            if let originalFlags {
                XCTAssertEqual(try Data(contentsOf: target), original)
                XCTAssertEqual(try portalTestFlags(at: target), originalFlags)
            } else {
                XCTAssertFalse(fileManager.fileExists(atPath: target.path))
            }
            try assertNoPortalStaging(in: w.localAppsURL)
        }
    }

    func testFailedRefreshCleansPartialCopyWithoutFollowingExternalSymlink() throws {
        let w = try makeWorkspace()
        defer { cleanupPortalLockWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Preserved.app")
        let local = w.localAppsURL.appendingPathComponent("Preserved.app")
        try createAppBundle(at: external)
        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Preserved.app", path: external, status: AppStatus.unlinked), destinationURL: local)
        let localPkgInfo = local.appendingPathComponent("Contents/PkgInfo")
        let externalResource = external.appendingPathComponent("Contents/Resources/payload.txt")
        let markerName = "com.appports.tests.portal-cleanup"
        let marker = Data("keep external metadata".utf8)
        try setPortalTestAttribute(marker, name: markerName, at: externalResource)
        for file in [localPkgInfo, externalResource] {
            try fileManager.setAttributes([.immutable: true], ofItemAtPath: file.path)
        }
        let originalPkgInfo = try Data(contentsOf: localPkgInfo)
        let originalLocalFlags = try portalTestFlags(at: localPkgInfo)
        let originalExternalFlags = try portalTestFlags(at: externalResource)
        let link = local.appendingPathComponent("Contents/Resources/ExternalResource")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: externalResource)
        let unsupported = local.appendingPathComponent("Contents/Resources/ZZZUnsupportedFIFO")
        guard mkfifo(unsupported.path, 0o600) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })

        XCTAssertFalse(service.refreshStubPortal(at: local, from: external, force: true))

        XCTAssertEqual(try Data(contentsOf: localPkgInfo), originalPkgInfo)
        XCTAssertEqual(try portalTestFlags(at: localPkgInfo), originalLocalFlags)
        XCTAssertEqual(try portalTestFlags(at: externalResource), originalExternalFlags)
        XCTAssertEqual(try portalTestAttribute(name: markerName, at: externalResource), marker)
        XCTAssertEqual(try fileManager.destinationOfSymbolicLink(atPath: link.path), externalResource.path)
        var fifoInfo = stat()
        XCTAssertEqual(lstat(unsupported.path, &fifoInfo), 0)
        XCTAssertEqual(fifoInfo.st_mode & S_IFMT, S_IFIFO)
        try assertStubPortal(local, pointsTo: external)
        try assertNoPortalStaging(in: w.localAppsURL)
    }

    func testRefreshPreservesLockedHardLinkTargetOutsidePortal() throws {
        let w = try makeWorkspace()
        defer { cleanupPortalLockWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Shared.app")
        let local = w.localAppsURL.appendingPathComponent("Shared.app")
        try createAppBundle(at: external)
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try service.linkApp(appToLink: AppItem(name: "Shared.app", path: external, status: AppStatus.unlinked), destinationURL: local)
        let shared = external.appendingPathComponent("Contents/Resources/SharedPkgInfo")
        let localPkgInfo = local.appendingPathComponent("Contents/PkgInfo")
        let bytes = Data("APPLKEEP".utf8)
        try bytes.write(to: shared)
        let attributeName = "com.appports.tests.shared-portal-file"
        let marker = Data("keep shared metadata".utf8)
        try setPortalTestAttribute(marker, name: attributeName, at: shared)
        try fileManager.removeItem(at: localPkgInfo)
        guard Darwin.link(shared.path, localPkgInfo.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: shared.path)
        let originalFlags = try portalTestFlags(at: shared)

        let refreshed = service.refreshStubPortal(at: local, from: external, force: true)

        XCTAssertEqual(try Data(contentsOf: shared), bytes)
        XCTAssertEqual(try portalTestFlags(at: shared), originalFlags)
        XCTAssertEqual(try portalTestAttribute(name: attributeName, at: shared), marker)
        XCTAssertEqual(try Data(contentsOf: localPkgInfo), bytes)
        try assertStubPortal(local, pointsTo: external)
        if refreshed {
            // Installing an independent copy is safe; retaining the locked old shell is also safe.
            XCTAssertEqual(try portalTestFlags(at: localPkgInfo) & UInt32(UF_IMMUTABLE), 0)
            try assertPortalSignature(local)
        } else {
            // Refusing the refresh must preserve the shared inode and its lock.
            XCTAssertEqual(try portalTestFlags(at: localPkgInfo), originalFlags)
            XCTAssertEqual(try fileManager.attributesOfItem(atPath: localPkgInfo.path)[.systemFileNumber] as? NSNumber,
                           try fileManager.attributesOfItem(atPath: shared.path)[.systemFileNumber] as? NSNumber)
        }
    }

    func testRefreshRepairsSameVersionLegacyPortalAndDoesNotRecreateDeletedPortal() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Example.app")
        let local = w.localAppsURL.appendingPathComponent("Example.app")
        try createAppBundle(at: external)
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try service.linkApp(appToLink: AppItem(name: "Example.app", path: external, status: AppStatus.unlinked), destinationURL: local)
        let plistURL = local.appendingPathComponent("Contents/Info.plist")
        var legacy = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
        legacy.removeValue(forKey: PortalPresentation.versionKey)
        try PropertyListSerialization.data(fromPropertyList: legacy, format: .xml, options: 0).write(to: plistURL)
        service.refreshStubPortal(at: local, from: external)
        let repaired = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
        XCTAssertEqual(repaired[PortalPresentation.versionKey] as? Int, PortalPresentation.formatVersion)
        try assertStubPortal(local, pointsTo: external)
        try fileManager.removeItem(at: local)
        service.refreshStubPortal(at: local, from: external)
        XCTAssertFalse(fileManager.fileExists(atPath: local.path))
    }

    func testRefreshUpdatesPreviousPortalTranslationsWithoutAnAppUpdate() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let external = workspace.externalRootURL.appendingPathComponent("Example.app")
        let local = workspace.localAppsURL.appendingPathComponent("Example.app")
        try createAppBundle(at: external)
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try service.linkApp(appToLink: AppItem(name: "Example.app", path: external, status: AppStatus.unlinked), destinationURL: local)
        let plistURL = local.appendingPathComponent("Contents/Info.plist")
        var previous = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
        previous[PortalPresentation.versionKey] = 6
        try PropertyListSerialization.data(fromPropertyList: previous, format: .xml, options: 0).write(to: plistURL)
        XCTAssertTrue(service.refreshStubPortal(at: local, from: external))
        let refreshed = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
        XCTAssertEqual(refreshed[PortalPresentation.versionKey] as? Int, PortalPresentation.formatVersion)
        XCTAssertEqual(refreshed["CFBundleVersion"] as? String, previous["CFBundleVersion"] as? String)
        XCTAssertFalse(service.refreshStubPortal(at: local, from: external))
        try assertPortalSignature(local)
    }

    func testRefreshRemovesUnneededHelperWithoutAnApplicationVersionChange() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let external = workspace.externalRootURL.appendingPathComponent("Example.app")
        let local = workspace.localAppsURL.appendingPathComponent("Example.app")
        try createAppBundle(at: external)
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        try service.linkApp(appToLink: AppItem(name: "Example.app", path: external, status: AppStatus.unlinked), destinationURL: local)
        let plistURL = local.appendingPathComponent("Contents/Info.plist")
        var previous = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
        previous[PortalImageLaunchPreparation.helperKey] = "/missing/AppPorts.app/Contents/MacOS/AppPorts"
        try PropertyListSerialization.data(fromPropertyList: previous, format: .xml, options: 0).write(to: plistURL)
        XCTAssertTrue(service.refreshStubPortal(at: local, from: external))
        let refreshed = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
        XCTAssertNil(refreshed[PortalImageLaunchPreparation.helperKey])
        XCTAssertEqual(refreshed["CFBundleVersion"] as? String, previous["CFBundleVersion"] as? String)
        XCTAssertFalse(service.refreshStubPortal(at: local, from: external))
        try assertStubPortal(local, pointsTo: external)
        try assertPortalSignature(local)
    }

    func testOldScanCannotRefreshAfterDeleteAndRelinkOfSamePath() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Example.app")
        let local = w.localAppsURL.appendingPathComponent("Example.app")
        try createAppBundle(at: external)
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        let app = AppItem(name: "Example.app", path: external, status: AppStatus.unlinked)
        try service.linkApp(appToLink: app, destinationURL: local)
        let oldScan = AppMigrationService.maintenanceGeneration
        try service.deleteLink(app: AppItem(name: "Example.app", path: local, status: AppStatus.linked))
        try service.linkApp(appToLink: app, destinationURL: local)
        XCTAssertFalse(service.refreshStubPortal(at: local, from: external, force: true, expectedGeneration: oldScan))
        let currentScan = AppMigrationService.maintenanceGeneration
        XCTAssertTrue(service.refreshStubPortal(at: local, from: external, force: true, expectedGeneration: currentScan))
        XCTAssertEqual(AppMigrationService.maintenanceGeneration, currentScan, "Maintenance itself must not invalidate the remaining scan")
    }

    func testMutationLeaseRejectsSynchronousOverlapAndReleasesAfterCancellation() async throws {
        let coordinator = PortalMutationCoordinator()
        XCTAssertTrue(coordinator.tryBegin())
        XCTAssertThrowsError(try coordinator.beginSynchronously())
        let waiter = Task { try await coordinator.begin() }
        waiter.cancel()
        do { try await waiter.value; XCTFail("Cancelled waiter must not acquire lease") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertFalse(coordinator.tryBegin())
        coordinator.end()
        try coordinator.beginSynchronously()
        coordinator.end()
        try await coordinator.begin()
        coordinator.end()
    }

    func testFailedRelinkRestoresOriginalEntry() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Example.app")
        let local = w.localAppsURL.appendingPathComponent("Example.app")
        try createAppBundle(at: external)
        try fileManager.createSymbolicLink(at: local, withDestinationURL: external)
        try fileManager.removeItem(at: external.appendingPathComponent("Contents/Info.plist"))
        XCTAssertThrowsError(try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Example.app", path: external, status: AppStatus.unlinked), destinationURL: local))
        try assertWholeAppSymlink(local, pointsTo: external)
    }

    func testLinkRejectsEntryPointingToAnotherApplication() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Example.app")
        let other = w.rootURL.appendingPathComponent("Other/Example.app")
        let local = w.localAppsURL.appendingPathComponent("Example.app")
        try createAppBundle(at: external)
        try createAppBundle(at: other)
        try fileManager.createSymbolicLink(at: local, withDestinationURL: other)
        XCTAssertThrowsError(try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Example.app", path: external, status: AppStatus.unlinked), destinationURL: local))
        try assertWholeAppSymlink(local, pointsTo: other)
    }

    func testPendingMoveOutRejectsDifferentDestinationIdentity() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let local = w.localAppsURL.appendingPathComponent("Foo.app")
        let target = w.externalRootURL.appendingPathComponent("Foo.app")
        try createAppBundle(at: local, payload: "new-local")
        try createAppBundle(at: target, payload: "unrelated-original")
        try updateReviewPlist(target, values: ["CFBundleIdentifier": "com.other.app"])
        do {
            try await makeService(dockShortcutUpdater: { _, _ in 0 }).moveAndLink(
                appToMove: AppItem(name: "Foo.app", path: local, status: AppStatus.pendingMoveOut),
                destinationURL: target, isRunning: false, progressHandler: nil)
            XCTFail("A display status must not authorize replacing a different application")
        } catch {}
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("Contents/Resources/payload.txt")), "unrelated-original")
    }

    func testRefreshNeverWritesThroughLegacyPortalOrUsesDifferentTarget() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let real = w.externalRootURL.appendingPathComponent("Foo.app")
        let other = w.rootURL.appendingPathComponent("Other/Foo.app")
        let local = w.localAppsURL.appendingPathComponent("Foo.app")
        try createAppBundle(at: real)
        try createAppBundle(at: other)
        try updateReviewPlist(other, values: ["CFBundleShortVersionString": "2.0"])
        let original = try Data(contentsOf: real.appendingPathComponent("Contents/Info.plist"))
        try fileManager.createSymbolicLink(at: local, withDestinationURL: real)
        makeService(dockShortcutUpdater: { _, _ in 0 }).refreshStubPortal(at: local, from: other)
        XCTAssertEqual(try Data(contentsOf: real.appendingPathComponent("Contents/Info.plist")), original)
    }

    func testFolderRefreshPreservesLocalRealFilesAndReplacementApps() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let local = w.localAppsURL.appendingPathComponent("Suite")
        let external = w.externalRootURL.appendingPathComponent("Suite")
        try createAppBundle(at: local.appendingPathComponent("Foo.app"), payload: "local-official-update")
        try createAppBundle(at: external.appendingPathComponent("Foo.app"))
        let marker: [String: Any] = ["externalPath": external.path, "createdBy": "AppPorts", "kind": "folderMirror", "version": 1]
        try PropertyListSerialization.data(fromPropertyList: marker, format: .xml, options: 0)
            .write(to: local.appendingPathComponent(AppMigrationService.folderPortalMarkerName))
        let note = local.appendingPathComponent("my-notes.txt")
        try Data("keep me".utf8).write(to: note)
        makeService(dockShortcutUpdater: { _, _ in 0 }).refreshFolderMirror(at: local, from: external)
        XCTAssertTrue(fileManager.fileExists(atPath: note.path))
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("Foo.app/Contents/Resources/payload.txt")), "local-official-update")
    }

    func testRestoreRejectsRunningAppBeforeChangingEitherCopy() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Live.app")
        let local = w.localAppsURL.appendingPathComponent("Live.app")
        try createAppBundle(at: external, payload: "live-app")
        let service = makeService(dockShortcutUpdater: { _, _ in 0 },
            runningApplications: { [.init(bundleURL: external, bundleIdentifier: nil)] })
        do {
            _ = try await service.moveBack(app: AppItem(name: "Live.app", path: external, status: "外部"),
                                          localDestinationURL: local, progressHandler: nil)
            XCTFail("Running source must be rejected")
        } catch AppMoverError.appIsRunning {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(try String(contentsOf: external.appendingPathComponent("Contents/Resources/payload.txt")), "live-app")
        XCTAssertFalse(fileManager.fileExists(atPath: local.path))
    }

    func testRestoreRetainsSourceWhenAppStartsDuringCopy() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Live.app")
        let local = w.localAppsURL.appendingPathComponent("Live.app")
        try createAppBundle(at: external, payload: "live-app")
        var calls = 0
        let service = makeService(dockShortcutUpdater: { _, _ in 0 }, runningApplications: {
            calls += 1
            return calls > 1 ? [.init(bundleURL: external, bundleIdentifier: nil)] : []
        })
        do {
            _ = try await service.moveBack(app: AppItem(name: "Live.app", path: external, status: "外部"),
                                          localDestinationURL: local, progressHandler: nil)
            XCTFail("Late start must preserve the source")
        } catch AppMoverError.appIsRunning {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(try String(contentsOf: external.appendingPathComponent("Contents/Resources/payload.txt")), "live-app")
        XCTAssertFalse(fileManager.fileExists(atPath: local.path), "The local entry must not appear before the final running-state check")
    }

    func testEntryActionsRejectIncompatibleWriterBeforeChangingFilesOrDock() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Admission.app")
        let local = w.localAppsURL.appendingPathComponent("Admission.app")
        try createAppBundle(at: external)
        try createStubPortal(at: local, pointingTo: external)
        let before = try TreeCopySession.snapshot(at: w.rootURL)
        let denial = NSError(domain: "AppPortsTests.WriterAdmission", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Incompatible writer fixture"])
        var dockUpdates = 0
        let service = makeService(dockShortcutUpdater: { _, _ in dockUpdates += 1; return 1 },
                                  writerAdmissionCheck: { throw denial })
        let externalApp = AppItem(name: "Admission.app", path: external, status: AppStatus.unlinked)
        let localApp = AppItem(name: "Admission.app", path: local, status: AppStatus.linked)
        for mutation: () throws -> Void in [
            { try service.linkApp(appToLink: externalApp, destinationURL: local) },
            { try service.deleteLink(app: localApp) },
            { _ = try service.repairDockShortcuts(for: localApp) }
        ] {
            XCTAssertThrowsError(try mutation()) { error in
                XCTAssertTrue(error.localizedDescription.contains("Incompatible writer fixture"))
            }
        }
        XCTAssertFalse(service.refreshStubPortal(at: local, from: external, force: true))
        XCTAssertEqual(try TreeCopySession.snapshot(at: w.rootURL), before)
        XCTAssertEqual(dockUpdates, 0)
    }

    func testEntryActionsRespectSharedOperationLockWithoutReleasingAnotherOwner() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Locked.app")
        let local = w.localAppsURL.appendingPathComponent("Locked.app")
        try createAppBundle(at: external)
        try createStubPortal(at: local, pointingTo: external)
        let before = try TreeCopySession.snapshot(at: w.rootURL)
        let owner = OperationLock(fileURL: transferStore.operationLockURL)
        let observer = OperationLock(fileURL: transferStore.operationLockURL)
        XCTAssertTrue(owner.tryAcquire())
        defer { owner.release(); observer.release() }
        let service = makeService(dockShortcutUpdater: { _, _ in 0 })
        let app = AppItem(name: "Locked.app", path: local, status: AppStatus.linked)
        XCTAssertThrowsError(try service.linkApp(appToLink: AppItem(name: "Locked.app", path: external, status: AppStatus.unlinked), destinationURL: local))
        XCTAssertThrowsError(try service.deleteLink(app: app))
        XCTAssertThrowsError(try service.repairDockShortcuts(for: app))
        XCTAssertFalse(service.refreshStubPortal(at: local, from: external, force: true))
        XCTAssertFalse(observer.tryAcquire(), "A rejected service operation must not unlock another owner")
        XCTAssertEqual(try TreeCopySession.snapshot(at: w.rootURL), before)
        owner.release()
        try service.deleteLink(app: app)
        XCTAssertFalse(fileManager.fileExists(atPath: local.path))
        try assertRealAppBundle(external)
        XCTAssertTrue(observer.tryAcquire(), "The successful service operation must release its own lease")
    }

    func testUpdateProtectionActionsRejectIncompatibleWriterWithoutChangingOwnedOrUnownedFlags() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let unprotected = w.externalRootURL.appendingPathComponent("Unprotected.app")
        let protected = w.externalRootURL.appendingPathComponent("Protected.app")
        try createAppBundle(at: unprotected)
        try createAppBundle(at: protected)
        let protection = AppUpdateProtectionStore(transferStore: transferStore)
        try protection.protect(protected)
        defer { try? protection.suspend(protected) }
        let before = try SignatureSnapshot.fingerprint(of: w.rootURL)
        let service = makeService(dockShortcutUpdater: { _, _ in 0 }, writerAdmissionCheck: {
            throw NSError(domain: "AppPortsTests.WriterAdmission", code: 1)
        })
        service.lockExternalApp(at: unprotected)
        XCTAssertFalse(service.unlockExternalApp(at: protected))
        XCTAssertEqual(try SignatureSnapshot.fingerprint(of: w.rootURL), before)
        XCTAssertEqual(try portalTestFlags(at: unprotected) & UInt32(UF_IMMUTABLE), 0)
        XCTAssertNotEqual(try portalTestFlags(at: protected) & UInt32(UF_IMMUTABLE), 0)
    }

    func testFolderMaintenanceRejectsIncompatibleWriterWithoutRefreshingAnyEntry() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("Suite")
        let local = w.localAppsURL.appendingPathComponent("Suite")
        try createAppBundle(at: external.appendingPathComponent("One.app"))
        try makeService(dockShortcutUpdater: { _, _ in 0 }).linkApp(
            appToLink: AppItem(name: "Suite", path: external, status: AppStatus.unlinked, isFolder: true, appCount: 1),
            destinationURL: local)
        try updateReviewPlist(external.appendingPathComponent("One.app"), values: ["CFBundleShortVersionString": "2.0"])
        let before = try TreeCopySession.snapshot(at: local)
        let service = makeService(dockShortcutUpdater: { _, _ in 0 }, writerAdmissionCheck: {
            throw NSError(domain: "AppPortsTests.WriterAdmission", code: 1)
        })
        service.refreshFolderMirror(at: local, from: external)
        XCTAssertEqual(try TreeCopySession.snapshot(at: local), before)
    }

    func testWriterAppearingDuringPortalPreparationPreventsPublication() throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let external = w.externalRootURL.appendingPathComponent("LateWriter.app")
        let local = w.localAppsURL.appendingPathComponent("LateWriter.app")
        try createAppBundle(at: external)
        let original = try TreeCopySession.snapshot(at: external)
        var denied = false
        let fm = PortalCreationRacingFileManager { denied = true }
        let service = makeService(fileManager: fm, dockShortcutUpdater: { _, _ in 0 }, writerAdmissionCheck: {
            if denied { throw NSError(domain: "AppPortsTests.WriterAdmission", code: 1) }
        })
        XCTAssertThrowsError(try service.linkApp(
            appToLink: AppItem(name: "LateWriter.app", path: external, status: AppStatus.unlinked), destinationURL: local))
        XCTAssertTrue(fm.didReplace, "The writer must appear after real portal preparation starts")
        XCTAssertFalse(fileManager.fileExists(atPath: local.path))
        XCTAssertEqual(try TreeCopySession.snapshot(at: external), original)
    }

    private func portalTestFlags(at url: URL) throws -> UInt32 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return info.st_flags
    }

    private func setPortalTestAttribute(_ data: Data, name: String, at url: URL) throws {
        let result = data.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    private func portalTestAttribute(name: String, at url: URL) throws -> Data {
        let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var data = Data(count: size)
        let count = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
        guard count == size else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return data
    }

    private func assertPortalSignature(_ app: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--strict", app.path]
        let output = Pipe()
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, message, file: file, line: line)
    }

    private func assertNoPortalStaging(in directory: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let remaining = try fileManager.contentsOfDirectory(atPath: directory.path).filter {
            $0.hasPrefix(".appports-create-") || $0.hasPrefix(".appports-refresh-") || $0.hasPrefix(".appports-cleanup-")
        }
        XCTAssertTrue(remaining.isEmpty, "Portal staging was left behind: \(remaining)", file: file, line: line)
    }

    private func cleanupPortalLockWorkspace(_ root: URL) {
        // Every fixture owns its UUID directory; -P keeps cleanup away from link targets.
        guard root.lastPathComponent.hasPrefix("AppPortsTests-"),
              root.deletingLastPathComponent().resolvingSymlinksInPath() == fileManager.temporaryDirectory.resolvingSymlinksInPath() else {
            XCTFail("Refusing to unlock a directory outside this test's temporary workspace")
            return
        }
        do {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
            process.arguments = ["-R", "-P", "nouchg", root.path]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            try fileManager.removeItem(at: root)
        } catch {
            XCTFail("Unable to remove portal lock fixture: \(error)")
        }
    }

    private func updateReviewPlist(_ app: URL, values: [String: String]) throws {
        let url = app.appendingPathComponent("Contents/Info.plist")
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        for (key, value) in values { plist[key] = value }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
    }

    /// Ignore directory URL presentation while preserving the final entry's
    /// identity as a path; resolving the final symlink would hide wrong targets.
    private func entryPath(_ url: URL) -> String {
        url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
    }

    private func makeService(
        fileManager: FileManager = .default,
        portalCreationOverride: AppMigrationService.PortalCreationOverride? = nil,
        dockShortcutUpdater: AppMigrationService.DockShortcutUpdater? = nil,
        dockShortcutRetryUpdater: AppMigrationService.DockShortcutUpdater? = nil,
        transferHooks: AppTransferHooks = .init(),
        writerAdmissionCheck: (() throws -> Void)? = nil,
        runningApplications: @escaping () -> [AppRunningState.RunningApplication] = { [] }
    ) -> AppMigrationService {
        AppMigrationService(fileManager: fileManager, portalCreationOverride: portalCreationOverride,
            dockShortcutUpdater: dockShortcutUpdater, dockShortcutRetryUpdater: dockShortcutRetryUpdater,
            transferStore: transferStore, signatureFactStore: SignatureFactStore(backupDirectoryURL: serviceSupportRoot.appendingPathComponent("Signatures")),
            transferHooks: transferHooks, writerAdmissionCheck: writerAdmissionCheck,
            updaterCacheDirectory: serviceSupportRoot.appendingPathComponent("Caches"), runningApplications: runningApplications)
    }

    private func makeWorkspace() throws -> (rootURL: URL, localAppsURL: URL, externalRootURL: URL) {
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent("AppPortsTests-\(UUID().uuidString)")
        let localAppsURL = rootURL.appendingPathComponent("Applications")
        let externalRootURL = rootURL.appendingPathComponent("External")

        try fileManager.createDirectory(at: localAppsURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: externalRootURL, withIntermediateDirectories: true)

        return (rootURL, localAppsURL, externalRootURL)
    }

    private func cleanupWorkspace(_ rootURL: URL) {
        try? fileManager.removeItem(at: rootURL)
    }

    private func createAppBundle(
        at appURL: URL,
        wrappedBundle: Bool = false,
        payload: String = "resource"
    ) throws {
        let contentsURL = appURL.appendingPathComponent("Contents")
        let macOSURL = appURL.appendingPathComponent("Contents/MacOS")
        let resourcesURL = appURL.appendingPathComponent("Contents/Resources")
        try fileManager.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        let executableName = appURL.deletingPathExtension().lastPathComponent
        let executableURL = macOSURL.appendingPathComponent(executableName)
        try "echo test".write(to: executableURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
        try payload.write(to: resourcesURL.appendingPathComponent("payload.txt"), atomically: true, encoding: .utf8)

        let plist: [String: Any] = [
            "CFBundleExecutable": executableName,
            "CFBundleIdentifier": "com.appports.tests.\(executableName.lowercased())",
            "CFBundleName": executableName,
            "CFBundleDisplayName": executableName,
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "CFBundlePackageType": "APPL"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))
        try "APPL????".write(to: contentsURL.appendingPathComponent("PkgInfo"), atomically: true, encoding: .utf8)

        if wrappedBundle {
            try fileManager.createDirectory(at: appURL.appendingPathComponent("WrappedBundle"), withIntermediateDirectories: true)
        }
    }

    private func createStubPortal(at localURL: URL, pointingTo externalURL: URL) throws {
        let macOSURL = localURL.appendingPathComponent("Contents/MacOS")
        try fileManager.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        let script = """
        #!/bin/bash
        REAL_APP='\(externalURL.path)'
        open "$REAL_APP"
        """
        try script.write(to: macOSURL.appendingPathComponent("launcher"), atomically: true, encoding: .utf8)
    }

    private func assertStubPortal(_ localURL: URL, pointsTo externalURL: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let localValues = try localURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        XCTAssertEqual(localValues.isDirectory, true, "stub portal should be a directory", file: file, line: line)
        XCTAssertNotEqual(localValues.isSymbolicLink, true, "stub portal should not be a symlink", file: file, line: line)

        let launcherURL = localURL.appendingPathComponent("Contents/MacOS/launcher")
        XCTAssertTrue(fileManager.fileExists(atPath: launcherURL.path), "launcher script should exist", file: file, line: line)

        // 解析符号链接后比较，规避测试临时目录位于 /var -> /private/var 软链导致的路径差异
        let expectedResolved = externalURL.resolvingSymlinksInPath().path
        let pathFileURL = localURL.appendingPathComponent("Contents/Resources/real_app_path.txt")
        if fileManager.fileExists(atPath: pathFileURL.path) {
            let path = try String(contentsOf: pathFileURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            XCTAssertEqual(resolved, expectedResolved, "launcher path file should reference external app", file: file, line: line)
        } else {
            let script = try String(contentsOf: launcherURL, encoding: .utf8)
            XCTAssertTrue(
                script.contains(externalURL.path) || script.contains(expectedResolved),
                "launcher should reference external app",
                file: file,
                line: line
            )
        }
    }

    private func assertWholeAppSymlink(_ localURL: URL, pointsTo externalURL: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let destination = try fileManager.destinationOfSymbolicLink(atPath: localURL.path)
        let resolvedDestination = URL(fileURLWithPath: destination, relativeTo: localURL.deletingLastPathComponent()).standardizedFileURL
        XCTAssertEqual(resolvedDestination, externalURL.standardizedFileURL, file: file, line: line)
    }

    private func assertSymlink(_ localURL: URL, pointsTo target: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let destination = try fileManager.destinationOfSymbolicLink(atPath: localURL.path)
        let resolvedDestination = URL(fileURLWithPath: destination, relativeTo: localURL.deletingLastPathComponent()).standardizedFileURL
        XCTAssertEqual(resolvedDestination, target.standardizedFileURL, file: file, line: line)
    }

    private func assertFolderMirror(
        _ localURL: URL,
        stubAppNames: [String],
        externalURL: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let values = try localURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        XCTAssertEqual(values.isDirectory, true, "mirror should be a real directory", file: file, line: line)
        XCTAssertNotEqual(values.isSymbolicLink, true, "mirror should not be a symlink", file: file, line: line)

        let markerURL = localURL.appendingPathComponent(AppMigrationService.folderPortalMarkerName)
        XCTAssertTrue(fileManager.fileExists(atPath: markerURL.path), "mirror marker should exist", file: file, line: line)
        XCTAssertEqual(
            AppMigrationService.folderMirrorExternalURL(at: localURL),
            externalURL.standardizedFileURL,
            "marker should record external folder path",
            file: file,
            line: line
        )

        for name in stubAppNames {
            try assertStubPortal(
                localURL.appendingPathComponent(name),
                pointsTo: externalURL.appendingPathComponent(name),
                file: file,
                line: line
            )
        }
    }

    private func assertRealAppBundle(_ appURL: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let appValues = try appURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        XCTAssertEqual(appValues.isDirectory, true, file: file, line: line)
        XCTAssertNotEqual(appValues.isSymbolicLink, true, file: file, line: line)

        let contentsURL = appURL.appendingPathComponent("Contents")
        let contentsValues = try contentsURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        XCTAssertEqual(contentsValues.isDirectory, true, file: file, line: line)
        XCTAssertNotEqual(contentsValues.isSymbolicLink, true, file: file, line: line)
    }
}

private actor AppMigrationReplacementGate {
    private(set) var wasClaimed = false

    func claim() -> Bool {
        guard !wasClaimed else { return false }
        wasClaimed = true
        return true
    }
}
