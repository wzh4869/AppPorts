import XCTest
@testable import AppPorts

final class AppScannerTests: XCTestCase {
    private let fileManager = FileManager.default

    func testHomeUpdateCacheReopensWithLiveLockAndGuardianAndManualRefreshRedetects() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let app = w.localAppsURL.appendingPathComponent("Reader.app")
        let sparkle = app.appendingPathComponent("Contents/Frameworks/Sparkle.framework")
        try createAppBundle(at: app, payloadSize: 16, version: "1.0")
        try fileManager.createDirectory(at: sparkle, withIntermediateDirectories: true)
        func scan(records: [String: AppUpdateInspection]) async throws -> AppItem {
            let scanner = AppScanner(backupDirectoryURL: w.rootURL.appendingPathComponent("Signatures"), cachedUpdates: records)
            let rows = await scanner.scanLocalApps(at: w.localAppsURL, runningAppURLs: [])
            return try XCTUnwrap(rows.first)
        }
        let cold = try await scan(records: [:])
        XCTAssertEqual(cold.updateRoute, .sparkle)
        let store = AppListCacheStore(directory: w.rootURL)
        let source = AppListCacheStore.Source([w.localAppsURL])
        store.save([cold], pane: .local, source: source, context: .init(guardian: .ready))
        XCTAssertEqual(store.load(.local, source: source, sizes: [:]).count, 1)
        let reopened = AppListCacheStore(directory: w.rootURL)
        let row = try XCTUnwrap(reopened.load(.local, source: source, sizes: [:]).first)
        let record = try XCTUnwrap(row.updateInspection)
        XCTAssertFalse(row.hasVerifiedUpdateInspection)
        XCTAssertEqual(chflags(app.path, UInt32(UF_IMMUTABLE)), 0)
        defer { _ = chflags(app.path, 0) }
        let locked = try XCTUnwrap(record.verifiedPreview(row))
        XCTAssertEqual(locked.bundleIsLocked, true)
        XCTAssertEqual(AppBadgeLayout(app: locked, context: .init(guardian: .ready)).update?.text, "未知")
        XCTAssertEqual(chflags(app.path, 0), 0)
        let unlocked = try XCTUnwrap(record.verifiedPreview(row))
        XCTAssertTrue(unlocked.hasVerifiedUpdateInspection)
        XCTAssertEqual(AppBadgeLayout(app: unlocked, context: .init(guardian: .ready)).update?.text, "可用")
        XCTAssertEqual(AppBadgeLayout(app: unlocked, context: .init(guardian: .unavailable)).update?.text, "检测中")
        XCTAssertEqual(AppBadgeLayout(app: unlocked, context: .init(guardian: .disabled)).update?.text, "未知")

        try fileManager.removeItem(at: sparkle)
        let warm = try await scan(records: [row.id: record])
        XCTAssertEqual(warm.updateRoute, .sparkle)
        XCTAssertTrue(warm.isSparkleApp)
        let refreshed = try await scan(records: [:])
        XCTAssertEqual(refreshed.updateRoute, .unknown)
        XCTAssertFalse(refreshed.isSparkleApp)
        try fileManager.createDirectory(at: sparkle, withIntermediateDirectories: true)
        let cachedUnknown = try await scan(records: [row.id: try XCTUnwrap(refreshed.updateInspection)])
        XCTAssertEqual(cachedUnknown.updateRoute, .unknown)
        XCTAssertFalse(cachedUnknown.isSparkleApp)
    }

    func testRestoredPortalUpdateInvalidatesOnVersionBuildReinstallAndRetarget() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let app = w.externalRootURL.appendingPathComponent("Reader.app")
        let portal = w.localAppsURL.appendingPathComponent("Reader.app")
        let id = "example.reader"
        try createAppBundle(at: app, payloadSize: 16, bundleID: id, version: "1.0")
        try createScannerStub(at: portal, pointingTo: app, bundleID: id)
        let sparkle = app.appendingPathComponent("Contents/Frameworks/Sparkle.framework")
        try fileManager.createDirectory(at: sparkle, withIntermediateDirectories: true)
        func metadata(_ version: String, _ build: String) throws {
            let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id,
                "CFBundleShortVersionString": version, "CFBundleVersion": build], format: .xml, options: 0)
            try data.write(to: app.appendingPathComponent("Contents/Info.plist"), options: .atomic)
        }
        try metadata("1.0", "10")
        let scanner = AppScanner(cachedUpdates: [:])
        let local = await scanner.scanLocalApps(at: w.localAppsURL, runningAppURLs: [])
        let external = await scanner.scanExternalApps(at: w.externalRootURL, localAppsDir: w.localAppsURL)
        let rows = try [XCTUnwrap(local.first), XCTUnwrap(external.first { $0.name == "Reader.app" })]
        let records = try rows.map { try XCTUnwrap($0.updateInspection) }
        XCTAssertEqual(records[0].key, records[1].key)
        func previewsMatch(_ expected: Bool, line: UInt = #line) {
            for (row, record) in zip(rows, records) {
                XCTAssertEqual(record.verifiedPreview(row) != nil, expected, line: line)
            }
        }
        previewsMatch(true)
        try metadata("1.1", "10")
        previewsMatch(false)
        try metadata("1.0", "11")
        previewsMatch(false)
        try fileManager.removeItem(at: sparkle)
        let newScanner = AppScanner(cachedUpdates: [rows[0].id: records[0]])
        let changed = await newScanner.scanLocalApps(at: w.localAppsURL, runningAppURLs: [])
        XCTAssertEqual(changed.first?.updateRoute, .unknown)
        try metadata("1.0", "10")
        previewsMatch(true)
        let original = w.rootURL.appendingPathComponent("Backup.app")
        try fileManager.moveItem(at: app, to: original)
        previewsMatch(false)
        try fileManager.copyItem(at: original, to: app)
        previewsMatch(false)
        try fileManager.removeItem(at: portal)
        try createScannerStub(at: portal, pointingTo: original, bundleID: id)
        XCTAssertNil(records[0].verifiedPreview(rows[0]))
    }

    func testOrdinaryUpdatePolicyMatchesLocalExternalAndStubScanning() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let scanner = AppScanner(backupDirectoryURL: workspace.rootURL.appendingPathComponent("Signatures"),
                                 adHocProbe: { _ in false })
        let service = AppMigrationService(
            transferStore: AppTransferStore(directoryURL: workspace.rootURL.appendingPathComponent("Journal")),
            signatureFactStore: SignatureFactStore(backupDirectoryURL: workspace.rootURL.appendingPathComponent("Signatures")))
        for (identifier, needsLock) in [("com.netease.163music", false), ("com.tencent.workbuddy.mac", false),
                                        ("example.unrelated", true)] {
            let source = workspace.externalRootURL.appendingPathComponent("WorkBuddy.app")
            let local = workspace.localAppsURL.appendingPathComponent("WorkBuddy.app")
            try createAppBundle(at: source, payloadSize: 16, bundleID: identifier)
            try fileManager.createDirectory(at: source.appendingPathComponent("Contents/Frameworks/Sparkle.framework"),
                                            withIntermediateDirectories: true)
            let externalItems = await scanner.scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
            let external = try XCTUnwrap(externalItems.first)
            XCTAssertTrue(external.hasSelfUpdater)
            XCTAssertEqual(external.needsLock, needsLock)
            XCTAssertEqual(service.needsUpdateProtection(external), needsLock)

            try fileManager.createSymbolicLink(at: local, withDestinationURL: source)
            let linkedItems = await scanner.scanLocalApps(at: workspace.localAppsURL, runningAppURLs: [])
            let linked = try XCTUnwrap(linkedItems.first)
            XCTAssertEqual(linked.status, AppStatus.local)
            XCTAssertTrue(linked.hasSelfUpdater)
            XCTAssertEqual(linked.needsLock, needsLock)
            try fileManager.removeItem(at: local)

            try createScannerStub(at: local, pointingTo: source, bundleID: identifier)
            let plistURL = local.appendingPathComponent("Contents/Info.plist")
            var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any])
            plist["SUFeedURL"] = "https://example.invalid/update.xml"
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)
            let stubItems = await scanner.scanLocalApps(at: workspace.localAppsURL, runningAppURLs: [])
            let stub = try XCTUnwrap(stubItems.first)
            XCTAssertEqual(stub.status, AppStatus.linked)
            XCTAssertTrue(stub.hasSelfUpdater)
            XCTAssertEqual(stub.needsLock, needsLock)
            try fileManager.removeItem(at: local)
            try fileManager.removeItem(at: source)
        }
    }

    func testUpdateRoutesUseRealBundleAndStoreDestination() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let disk = w.externalRootURL
        let app = disk.appendingPathComponent("Sample.app")
        let stub = w.localAppsURL.appendingPathComponent("Sample.app")
        try createAppBundle(at: app, payloadSize: 16, bundleID: "example.updates")
        try createScannerStub(at: stub, pointingTo: app, bundleID: "example.updates")
        let scanner = AppScanner(backupDirectoryURL: w.rootURL.appendingPathComponent("Signatures"), adHocProbe: { _ in false })
        let ready = UpdateRecommendationContext(guardian: .ready)
        let starting = UpdateRecommendationContext(guardian: .unavailable)
        for route in [AppUpdateRoute.shipIt, .sparkle] {
            XCTAssertEqual(route.availability(in: starting).badgeTitle, "检测中")
            XCTAssertFalse(route.availability(in: starting).isAvailable)
            XCTAssertEqual(route.availability(in: ready).badgeTitle, "可用")
            XCTAssertEqual(route.availability(in: .init(guardian: .disabled)).badgeTitle, "未知")
        }
        XCTAssertEqual(AppUpdateRoute.unknown.availability(in: starting).badgeTitle, "未知")
        XCTAssertEqual(AppUpdateRoute.independent.availability(in: starting).badgeTitle, "可用")
        let off = UpdateRecommendationContext(guardian: .disabled)
        func scan() async throws -> AppItem {
            let items = await scanner.scanLocalApps(at: w.localAppsURL, runningAppURLs: [])
            return try XCTUnwrap(items.first)
        }
        let fx = app.appendingPathComponent("Contents/Frameworks")
        try fileManager.createDirectory(at: fx.appendingPathComponent("Electron Framework.framework"), withIntermediateDirectories: true)
        try Data().write(to: app.appendingPathComponent("Contents/MacOS/Updater"))
        var row = try await scan()
        XCTAssertEqual(row.updateRoute, .unknown)
        try fileManager.createDirectory(at: fx.appendingPathComponent("Squirrel.framework"), withIntermediateDirectories: true)
        row = try await scan()
        XCTAssertEqual(row.updateRoute.availability(in: ready), .shipIt)
        XCTAssertEqual(row.updateRoute.availability(in: off), .guardianDisabled)
        let receipts = app.appendingPathComponent("Contents/_MASReceipt")
        try fileManager.createDirectory(at: receipts, withIntermediateDirectories: true)
        try Data([1]).write(to: receipts.appendingPathComponent("receipt"))
        row = try await scan()
        XCTAssertEqual(row.updateRoute.availability(in: off), .unknown)
        XCTAssertEqual(row.updateRoute.availability(in: .init(guardian: .disabled, storeDirectory: disk)), .store)
        XCTAssertEqual(row.updateRoute.availability(in: .init(guardian: .ready, storeDirectory: w.localAppsURL)), .unknown)
        XCTAssertEqual(AppUpdateRoute.independent.availability(in: off), .inApp)
        XCTAssertEqual(AppUpdateRoute.moveOut.availability(in: off), .moveOut)
    }

    func testIndependentUpdatesRequireVerifiedAppAndItsExecutable() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let scanner = AppScanner(backupDirectoryURL: workspace.rootURL.appendingPathComponent("Signatures"), adHocProbe: { _ in false })
        let installer = "Contents/Frameworks/AraeliumUpdate.framework/Resources/AGUpdateInstaller.app/Contents/MacOS/AGUpdateInstaller"
        let mozilla = "Contents/MacOS/updater.app/Contents/MacOS/org.mozilla.updater"
        let google = "Contents/Frameworks/Google Chrome Framework.framework/Versions/Current/Helpers/GoogleUpdater.app/Contents/MacOS/GoogleUpdater"
        let samples = [
            ("com.araelium.dmgcanvas", installer, true),
            ("com.araeliumgroup.querious", installer, true),
            ("com.araeliumgroup.screenflick", installer, true),
            ("org.mozilla.firefox", mozilla, true),
            ("org.mozilla.thunderbird", mozilla, true),
            ("com.google.Chrome", google, true),
            ("dev.zed.Zed", "Contents/MacOS/zed", true),
            ("com.jetbrains.toolbox", "Contents/MacOS/jetbrains-toolbox", true),
            ("com.tencent.qq", "Contents/MacOS/QQ", true),
            ("com.tencent.QQMusicMac", "Contents/MacOS/QQMusic", true),
            ("example.unverified", installer, false),
            ("com.ccswitch.desktop", "Contents/MacOS/cc-switch", false)
        ]
        for (identifier, executable, verified) in samples {
            let app = workspace.externalRootURL.appendingPathComponent(identifier + ".app")
            let portal = workspace.localAppsURL.appendingPathComponent(app.lastPathComponent)
            try createAppBundle(at: app, payloadSize: 16, bundleID: identifier)
            try createScannerStub(at: portal, pointingTo: app, bundleID: identifier)
            func route() async throws -> AppUpdateRoute {
                let apps = await scanner.scanLocalApps(at: workspace.localAppsURL, runningAppURLs: [])
                return try XCTUnwrap(apps.first { $0.path.lastPathComponent == portal.lastPathComponent }).updateRoute
            }
            let before = try await route()
            XCTAssertEqual(before, .unknown, identifier)
            let binary = app.appendingPathComponent(executable)
            try fileManager.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: binary)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            let after = try await route()
            XCTAssertEqual(after, verified ? .independent : .unknown, identifier)
            XCTAssertEqual(after.availability(in: .init(guardian: .disabled)).isAvailable, verified, identifier)
        }
    }

    func testNativeInstallEvidenceSurvivesGuardianChangesAndRequiresMatchingHelper() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }
        let scanner = AppScanner(backupDirectoryURL: w.rootURL.appendingPathComponent("Signatures"), adHocProbe: { _ in false })
        let sparkle1 = "Sparkle.framework/Versions/Current/Resources/Autoupdate.app/Contents/MacOS/Autoupdate"
        let sparkle2 = "Sparkle.framework/Versions/Current/Autoupdate"
        let shipIt = "Squirrel.framework/Resources/ShipIt"
        let samples: [(String, String, Bool)] = [
            ("com.netease.163music", sparkle1, true), ("org.m0k.transmission", sparkle1, true),
            ("com.coteditor.CotEditor", sparkle2, true), ("com.colliderli.iina", sparkle2, true),
            ("com.aone.keka", sparkle2, true), ("uk.co.bzwrd.macperfmonitor", sparkle2, true),
            ("com.portkiller.app", sparkle2, true), ("com.qoder.app", shipIt, true),
            ("ai.opencode.desktop", shipIt, true), ("com.deepseek.dsh", shipIt, false),
            ("com.github.GitHubClient", shipIt, false),
            ("example.unverified", sparkle2, false)
        ]
        for (id, helper, _) in samples {
            let app = w.externalRootURL.appendingPathComponent(id + ".app")
            try createAppBundle(at: app, payloadSize: 16, bundleID: id)
            let executable = app.appendingPathComponent("Contents/Frameworks").appendingPathComponent(helper)
            try fileManager.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: executable)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            try createScannerStub(at: w.localAppsURL.appendingPathComponent(app.lastPathComponent), pointingTo: app, bundleID: id)
        }
        let workBuddyApp = w.externalRootURL.appendingPathComponent("com.tencent.workbuddy.mac.app")
        try createAppBundle(at: workBuddyApp, payloadSize: 16, bundleID: "com.tencent.workbuddy.mac")
        let workBuddyShipIt = workBuddyApp.appendingPathComponent("Contents/Frameworks").appendingPathComponent(shipIt)
        try fileManager.createDirectory(at: workBuddyShipIt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: workBuddyShipIt)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workBuddyShipIt.path)
        try createScannerStub(at: w.localAppsURL.appendingPathComponent(workBuddyApp.lastPathComponent), pointingTo: workBuddyApp, bundleID: "com.tencent.workbuddy.mac")

        let rows = await scanner.scanLocalApps(at: w.localAppsURL, runningAppURLs: [])
        for (id, helper, native) in samples {
            let row = try XCTUnwrap(rows.first { $0.path.lastPathComponent == id + ".app" })
            XCTAssertEqual(row.updateRoute.availability(in: .init(guardian: .disabled)), native ? .inApp : .guardianDisabled, id)
            XCTAssertEqual(row.updateRoute.availability(in: .init(guardian: .unavailable)), native ? .inApp : .guardianUnavailable, id)
            XCTAssertEqual(row.updateRoute.availability(in: .init(guardian: .ready)), helper == shipIt ? .shipIt : .inApp, id)
        }
        let workBuddyRow = try XCTUnwrap(rows.first { $0.path.lastPathComponent == "com.tencent.workbuddy.mac.app" })
        XCTAssertEqual(workBuddyRow.updateRoute, .moveBackToUpdate)
        for guardian in [UpdateRecommendationContext.Guardian.disabled, .unavailable, .ready] {
            let availability = workBuddyRow.updateRoute.availability(in: .init(guardian: guardian))
            XCTAssertEqual(availability, .moveBackToUpdate)
            XCTAssertEqual(availability.badgeTitle, "需迁回")
            XCTAssertFalse(availability.isAvailable)
        }
        let helper = w.externalRootURL.appendingPathComponent("com.colliderli.iina.app/Contents/Frameworks/" + sparkle2)
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: helper.path)
        let rescanned = await scanner.scanLocalApps(at: w.localAppsURL, runningAppURLs: [])
        let changed = try XCTUnwrap(rescanned.first { $0.path.lastPathComponent == "com.colliderli.iina.app" })
        XCTAssertEqual(changed.updateRoute.availability(in: .init(guardian: .disabled)), .guardianDisabled)
    }

    func testDisplayedSizeForWholeAppSymlinkUsesLocalPortalFootprint() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Cherry Studio.app")
        let localAppURL = workspace.localAppsURL.appendingPathComponent("Cherry Studio.app")
        try createAppBundle(at: externalAppURL, payloadSize: 4096)
        try fileManager.createSymbolicLink(at: localAppURL, withDestinationURL: externalAppURL)

        let scanner = AppScanner()
        let linkedLocalItem = AppItem(name: "Cherry Studio.app", path: localAppURL, status: "已链接")

        let displayedSize = await scanner.calculateDisplayedSize(for: linkedLocalItem, isLocalEntry: true)
        let logicalSize = await scanner.calculateDirectorySize(at: localAppURL)

        XCTAssertGreaterThan(logicalSize, 0)
        XCTAssertLessThan(displayedSize, logicalSize)
    }

    func testDisplayedSizeForDeepWrapperUsesWrapperFootprint() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Notion.app")
        let localAppURL = workspace.localAppsURL.appendingPathComponent("Notion.app")
        try createAppBundle(at: externalAppURL, payloadSize: 4096)

        try fileManager.createDirectory(at: localAppURL, withIntermediateDirectories: false)
        try fileManager.createSymbolicLink(
            at: localAppURL.appendingPathComponent("Contents"),
            withDestinationURL: externalAppURL.appendingPathComponent("Contents")
        )

        let scanner = AppScanner()
        let linkedLocalItem = AppItem(name: "Notion.app", path: localAppURL, status: "已链接")

        let displayedSize = await scanner.calculateDisplayedSize(for: linkedLocalItem, isLocalEntry: true)
        let logicalSize = await scanner.calculateDirectorySize(at: localAppURL)

        XCTAssertGreaterThan(logicalSize, 0)
        XCTAssertLessThan(displayedSize, logicalSize)
    }

    func testAppSizeSkipsDotAndFinderHiddenTreesAndCountsOnlyPortalLinkBytes() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let root = workspace.localAppsURL
        for name in [".dot", "hidden", "visible"] {
            let directory = root.appendingPathComponent(name)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data(count: 19).write(to: directory.appendingPathComponent("file"))
        }
        XCTAssertEqual(chflags(root.appendingPathComponent("hidden").path, UInt32(UF_HIDDEN)), 0)
        try fileManager.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: "visible")
        try fileManager.createSymbolicLink(atPath: root.appendingPathComponent("dangling").path, withDestinationPath: "absent")
        let scanner = AppScanner()
        XCTAssertEqual(scanner.calculateDirectorySize(at: root), 19)
        XCTAssertEqual(scanner.calculateDirectorySize(at: root, mode: .localPortal), 19 + 7 + 6)
        XCTAssertEqual(scanner.calculateDirectorySize(at: root.appendingPathComponent("dangling"), mode: .localPortal), 0)
    }

    func testDisplayedSizeForExternalEntryKeepsLogicalContentSize() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let externalAppURL = workspace.externalRootURL.appendingPathComponent("Cherry Studio.app")
        try createAppBundle(at: externalAppURL, payloadSize: 4096)

        let scanner = AppScanner()
        let externalItem = AppItem(name: "Cherry Studio.app", path: externalAppURL, status: "已链接")

        let displayedSize = await scanner.calculateDisplayedSize(for: externalItem, isLocalEntry: false)
        let logicalSize = await scanner.calculateDirectorySize(at: externalAppURL)

        XCTAssertEqual(displayedSize, logicalSize)
    }

    func testFirstDiscoveredRowIsPublishedBeforeRemainingAppsAndBatchesMatchTheFinalList() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        for name in ["First", "Second", "Third"] {
            try createAppBundle(at: workspace.localAppsURL.appendingPathComponent(name + ".app"), payloadSize: 8)
        }
        let scanner = AppScanner()
        var batches: [[String: AppItem]] = []
        let apps = await scanner.scanLocalApps(at: workspace.localAppsURL, runningAppURLs: []) { batches.append($0) }
        XCTAssertEqual(batches.first?.count, 1)
        let rows = batches.reduce(into: [String: AppItem]()) { $0.merge($1) { _, latest in latest } }
        XCTAssertEqual(apps.count, 3)
        XCTAssertEqual(rows.values.sorted { $0.id < $1.id }, apps.sorted { $0.id < $1.id })
    }

    func testLocalScanPrefersSingleAppContainerOverStandaloneDuplicate() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let standaloneAppURL = workspace.localAppsURL.appendingPathComponent("Adobe Photoshop 2026.app")
        let containerURL = workspace.localAppsURL.appendingPathComponent("Adobe Photoshop 2026")
        let nestedAppURL = containerURL.appendingPathComponent("Adobe Photoshop 2026.app")

        try createAppBundle(at: standaloneAppURL, payloadSize: 1024, bundleID: "com.example.photoshop")
        try createAppBundle(at: nestedAppURL, payloadSize: 1024, bundleID: "com.example.photoshop")

        let items = await AppScanner().scanLocalApps(at: workspace.localAppsURL, runningAppURLs: Set<URL>())

        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.containerKind, .singleAppContainer)
        XCTAssertEqual(item.path.standardizedFileURL, containerURL.standardizedFileURL)
        XCTAssertEqual(item.displayURL.standardizedFileURL, nestedAppURL.standardizedFileURL)
        XCTAssertTrue(item.usesFolderOperation)
        XCTAssertEqual(item.displayName, "Adobe Photoshop 2026.app")
    }

    func testExternalScanPrefersSingleAppContainerOverStandaloneDuplicate() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let standaloneAppURL = workspace.externalRootURL.appendingPathComponent("Adobe Illustrator 2026.app")
        let containerURL = workspace.externalRootURL.appendingPathComponent("Adobe Illustrator 2026")
        let nestedAppURL = containerURL.appendingPathComponent("Adobe Illustrator 2026.app")

        try createAppBundle(at: standaloneAppURL, payloadSize: 1024, bundleID: "com.example.illustrator")
        try createAppBundle(at: nestedAppURL, payloadSize: 1024, bundleID: "com.example.illustrator")
        try fileManager.createSymbolicLink(
            at: workspace.localAppsURL.appendingPathComponent("Adobe Illustrator 2026"),
            withDestinationURL: containerURL
        )

        var discovered: [String: AppItem] = [:]
        let items = await AppScanner().scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL) {
            discovered.merge($0) { _, latest in latest }
        }
        XCTAssertEqual(Array(discovered.values), items)

        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.containerKind, .singleAppContainer)
        XCTAssertEqual(item.status, "已链接")
        XCTAssertEqual(item.path.standardizedFileURL, containerURL.standardizedFileURL)
        XCTAssertEqual(item.displayURL.standardizedFileURL, nestedAppURL.standardizedFileURL)
    }

    func testFilePathScanKeepsSameIdentityCopiesForExclusionInspection() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let root = workspace.rootURL.resolvingSymlinksInPath()
        let externalRoot = workspace.externalRootURL.resolvingSymlinksInPath()
        let localDirectory = workspace.localAppsURL.resolvingSymlinksInPath()
        let original = externalRoot.appendingPathComponent("Example.app")
        let excluded = AppSearchExclusionService.library(in: externalRoot).appendingPathComponent("Example.app")
        let originalPath = original.standardizedFileURL.path
        let excludedPath = excluded.standardizedFileURL.path
        let local = localDirectory.appendingPathComponent("Example.app")
        let identifier = "org.appports.scanner.duplicate"
        try createAppBundle(at: original, payloadSize: 16, bundleID: identifier, version: "1")
        try createAppBundle(at: excluded, payloadSize: 32, bundleID: identifier, version: "2")
        try createScannerStub(at: local, pointingTo: excluded, bundleID: identifier)
        let before = try scannerFixtureSnapshot(at: root)
        let recordsURL = root.appendingPathComponent("state/records.json")
        let store = AppSearchRecordStore(fileURL: recordsURL)
        let scanner = AppScanner(backupDirectoryURL: root.appendingPathComponent("signature-backups"), adHocProbe: { _ in false })

        let defaultItems = await scanner.scanExternalApps(at: externalRoot, localAppsDir: localDirectory)
        XCTAssertEqual(defaultItems.map { $0.path.standardizedFileURL.path }, [excludedPath])
        XCTAssertEqual(defaultItems.first?.status, AppStatus.linked)

        let copies = await scanner.scanExternalApps(at: externalRoot, localAppsDir: localDirectory, grouping: .filePath)
        XCTAssertEqual(copies.count, 2)
        XCTAssertEqual(Set(copies.map { $0.path.standardizedFileURL.path }), Set([originalPath, excludedPath]))
        let originalItem = try XCTUnwrap(copies.first { $0.path.standardizedFileURL.path == originalPath })
        let excludedItem = try XCTUnwrap(copies.first { $0.path.standardizedFileURL.path == excludedPath })
        let localEntries = AppPortalMaintenance.entries(at: local)
        XCTAssertEqual(localEntries.count, 1)
        var inspectedDockTargets: [String] = []
        let report = AppSearchExclusionService.inspect(
            apps: copies, externalRoot: externalRoot, localEntries: localEntries, store: store,
            dockNeedsRedirect: { source, target in
                // The root path is still occupied; only the excluded copy's own pins may be checked.
                XCTAssertEqual(source.standardizedFileURL.path, excludedPath)
                XCTAssertEqual(target.standardizedFileURL.path, excludedPath)
                inspectedDockTargets.append(target.standardizedFileURL.path)
                return false
            }
        )

        XCTAssertNil(report.operationError)
        XCTAssertEqual(report.entries.count, 2)
        XCTAssertEqual(report.entries.first { $0.id == originalItem.id }?.outcome, .failed)
        XCTAssertEqual(report.entries.first { $0.id == excludedItem.id }?.outcome, .completed)
        XCTAssertEqual(inspectedDockTargets, [excludedPath])
        XCTAssertTrue(try store.records().isEmpty)
        XCTAssertFalse(fileManager.fileExists(atPath: recordsURL.path))
        XCTAssertEqual(try scannerFixtureSnapshot(at: root), before)
    }

    func testFilePathScanRetainsDifferentNamesWithoutCreatingLibraryOrRecords() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let root = workspace.rootURL.resolvingSymlinksInPath()
        let externalRoot = workspace.externalRootURL.resolvingSymlinksInPath()
        let first = externalRoot.appendingPathComponent("Example.app")
        let second = externalRoot.appendingPathComponent("Example Preview.app")
        for app in [first, second] {
            try createAppBundle(at: app, payloadSize: 16, bundleID: "org.appports.scanner.duplicate")
        }
        let before = try scannerFixtureSnapshot(at: root)
        let recordsURL = root.appendingPathComponent("state/records.json")
        let scanner = AppScanner(backupDirectoryURL: root.appendingPathComponent("signature-backups"), adHocProbe: { _ in false })
        let copies = await scanner.scanExternalApps(
            at: externalRoot, localAppsDir: workspace.localAppsURL.resolvingSymlinksInPath(), grouping: .filePath
        )
        let report = AppSearchExclusionService.inspect(
            apps: copies, externalRoot: externalRoot, store: AppSearchRecordStore(fileURL: recordsURL),
            dockNeedsRedirect: { _, _ in
                XCTFail("Pending copies must not inspect or update Dock")
                return false
            }
        )

        XCTAssertEqual(copies.count, 2)
        XCTAssertEqual(Set(copies.map { $0.path.standardizedFileURL.path }), Set([first.path, second.path]))
        XCTAssertNil(report.operationError)
        XCTAssertEqual(report.entries.map(\.outcome), [.pending, .pending])
        XCTAssertFalse(fileManager.fileExists(atPath: AppSearchExclusionService.library(in: externalRoot).path))
        XCTAssertFalse(fileManager.fileExists(atPath: recordsURL.path))
        XCTAssertEqual(try scannerFixtureSnapshot(at: root), before)
    }

    @MainActor
    func testFilePathScansMergeRepeatedLocalDiscoveriesOncePerStoredPath() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let root = workspace.rootURL.resolvingSymlinksInPath()
        let externalRoot = workspace.externalRootURL.resolvingSymlinksInPath()
        let firstLocal = workspace.localAppsURL.resolvingSymlinksInPath()
        let secondLocal = root.appendingPathComponent("CustomApplications")
        let original = externalRoot.appendingPathComponent("Example.app")
        let excluded = AppSearchExclusionService.library(in: externalRoot).appendingPathComponent("Example.app")
        let identifier = "org.appports.scanner.duplicate"
        for app in [original, excluded] { try createAppBundle(at: app, payloadSize: 16, bundleID: identifier) }
        try createScannerStub(at: firstLocal.appendingPathComponent("Original Shortcut.app"), pointingTo: original, bundleID: identifier)
        try createScannerStub(at: secondLocal.appendingPathComponent("Excluded Shortcut.app"), pointingTo: excluded, bundleID: identifier)
        let before = try scannerFixtureSnapshot(at: root)
        let scanner = AppScanner(backupDirectoryURL: root.appendingPathComponent("signature-backups"), adHocProbe: { _ in false })
        let view = ContentView()
        var merged: [AppItem] = []

        for localDirectory in [firstLocal, secondLocal, firstLocal, secondLocal] {
            let copies = await scanner.scanExternalApps(at: externalRoot, localAppsDir: localDirectory, grouping: .filePath)
            XCTAssertEqual(copies.count, 2, "Direct discovery and a local stub must collapse only their shared path")
            merged = view.mergeExternalApps(merged, with: copies)
        }

        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(Set(merged.map { $0.path.standardizedFileURL.path }), Set([original.path, excluded.path]))
        XCTAssertTrue(merged.allSatisfy { $0.status == AppStatus.linked })
        XCTAssertEqual(try scannerFixtureSnapshot(at: root), before)
    }

    func testLocalScanDetectsLinkedSingleAppContainerSymlink() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let externalFolderURL = workspace.externalRootURL.appendingPathComponent("Adobe Lightroom")
        let localFolderURL = workspace.localAppsURL.appendingPathComponent("Adobe Lightroom")
        let nestedAppURL = externalFolderURL.appendingPathComponent("Adobe Lightroom.app")

        try createAppBundle(at: nestedAppURL, payloadSize: 1024, bundleID: "com.example.lightroom")
        try fileManager.createSymbolicLink(at: localFolderURL, withDestinationURL: externalFolderURL)

        let items = await AppScanner().scanLocalApps(at: workspace.localAppsURL, runningAppURLs: Set<URL>())

        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.containerKind, .singleAppContainer)
        XCTAssertEqual(item.status, "已链接")
        XCTAssertEqual(item.path.standardizedFileURL, localFolderURL.standardizedFileURL)
        XCTAssertEqual(item.displayURL.standardizedFileURL, nestedAppURL.standardizedFileURL)
    }

    func testExternalScanIncludesLinkedSingleAppContainerNestedUnderSelectedRoot() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let nestedSuitesURL = workspace.externalRootURL.appendingPathComponent("Suites")
        let externalFolderURL = nestedSuitesURL.appendingPathComponent("Adobe Premiere Pro")
        let localFolderURL = workspace.localAppsURL.appendingPathComponent("Adobe Premiere Pro")
        let nestedAppURL = externalFolderURL.appendingPathComponent("Adobe Premiere Pro.app")

        try fileManager.createDirectory(at: nestedSuitesURL, withIntermediateDirectories: true)
        try createAppBundle(at: nestedAppURL, payloadSize: 1024, bundleID: "com.example.premiere")
        try fileManager.createSymbolicLink(at: localFolderURL, withDestinationURL: externalFolderURL)

        let items = await AppScanner().scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)

        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.containerKind, .singleAppContainer)
        XCTAssertEqual(item.status, "已链接")
        XCTAssertEqual(item.path.standardizedFileURL, externalFolderURL.standardizedFileURL)
        XCTAssertEqual(item.displayURL.standardizedFileURL, nestedAppURL.standardizedFileURL)
    }

    func testExternalSuiteDoesNotCountSameNamedLocalAppLinkedElsewhereAsPartiallyLinked() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let officeSuiteURL = workspace.externalRootURL.appendingPathComponent("Microsoft Office")
        let officeWordURL = officeSuiteURL.appendingPathComponent("Word.app")
        let officeExcelURL = officeSuiteURL.appendingPathComponent("Excel.app")

        let unrelatedRootURL = workspace.rootURL.appendingPathComponent("UnrelatedExternal")
        let unrelatedWordURL = unrelatedRootURL.appendingPathComponent("Word.app")
        let localWordURL = workspace.localAppsURL.appendingPathComponent("Word.app")

        try fileManager.createDirectory(at: unrelatedRootURL, withIntermediateDirectories: true)
        try createAppBundle(at: officeWordURL, payloadSize: 1024, bundleID: "com.microsoft.word")
        try createAppBundle(at: officeExcelURL, payloadSize: 1024, bundleID: "com.microsoft.excel")
        try createAppBundle(at: unrelatedWordURL, payloadSize: 1024, bundleID: "com.microsoft.word")
        try fileManager.createSymbolicLink(at: localWordURL, withDestinationURL: unrelatedWordURL)

        let items = await AppScanner().scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)

        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.containerKind, .appSuiteFolder)
        XCTAssertEqual(item.path.standardizedFileURL, officeSuiteURL.standardizedFileURL)
        XCTAssertEqual(item.status, "未链接")
    }

    func testLocalScanMarksNewerLocalAppAsPendingMoveOut() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("Newer.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("ExternalName.app")

        try createAppBundle(at: localAppURL, payloadSize: 1024, bundleID: "com.example.newer", version: "2.0")
        try createAppBundle(at: externalAppURL, payloadSize: 1024, bundleID: "com.example.newer", version: "1.0")

        let items = await AppScanner().scanLocalApps(
            at: workspace.localAppsURL,
            runningAppURLs: Set<URL>(),
            externalAppsDir: workspace.externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.name == "Newer.app" }))
        XCTAssertEqual(item.status, AppStatus.pendingMoveOut)
        XCTAssertEqual(item.version, "2.0")
    }

    func testLocalScanDoesNotMarkPendingMoveOutWhenExternalVersionIsSameHigherMissingOrInvalid() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let cases: [(name: String, localVersion: String?, externalVersion: String?)] = [
            ("Same", "2.0", "2.0"),
            ("HigherExternal", "2.0", "3.0"),
            ("MissingExternal", "2.0", nil),
            ("InvalidExternal", "2.0", "2.beta"),
            ("MissingLocal", nil, "1.0"),
            ("InvalidLocal", "2.beta", "1.0")
        ]

        for testCase in cases {
            let localAppURL = workspace.localAppsURL.appendingPathComponent("\(testCase.name).app")
            let externalAppURL = workspace.externalRootURL.appendingPathComponent("\(testCase.name).app")
            let bundleID = "com.example.\(testCase.name.lowercased())"

            try createAppBundle(at: localAppURL, payloadSize: 1024, bundleID: bundleID, version: testCase.localVersion)
            try createAppBundle(at: externalAppURL, payloadSize: 1024, bundleID: bundleID, version: testCase.externalVersion)
        }

        let items = await AppScanner().scanLocalApps(
            at: workspace.localAppsURL,
            runningAppURLs: Set<URL>(),
            externalAppsDir: workspace.externalRootURL
        )

        for testCase in cases {
            let item = try XCTUnwrap(items.first(where: { $0.name == "\(testCase.name).app" }))
            XCTAssertEqual(item.status, AppStatus.local, "\(testCase.name) should stay local")
        }
    }

    func testLocalScanDoesNotMarkPendingMoveOutForSameNameDifferentBundleID() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localAppURL = workspace.localAppsURL.appendingPathComponent("SameName.app")
        let externalAppURL = workspace.externalRootURL.appendingPathComponent("SameName.app")

        try createAppBundle(at: localAppURL, payloadSize: 1024, bundleID: "com.example.local", version: "2.0")
        try createAppBundle(at: externalAppURL, payloadSize: 1024, bundleID: "com.example.external", version: "1.0")

        let items = await AppScanner().scanLocalApps(
            at: workspace.localAppsURL,
            runningAppURLs: Set<URL>(),
            externalAppsDir: workspace.externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.name == "SameName.app" }))
        XCTAssertEqual(item.status, AppStatus.local)
    }

    func testExternalFolderMirrorTracksDeletedChildrenWithoutTreatingLocalFolderAsMovable() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let external = workspace.externalRootURL.appendingPathComponent("Suite")
        let local = workspace.localAppsURL.appendingPathComponent("Suite")
        try createAppBundle(at: external.appendingPathComponent("One.app"), payloadSize: 16)
        try createAppBundle(at: external.appendingPathComponent("Two.app"), payloadSize: 16)
        try makeFolderMirror(at: local, pointingTo: external, children: ["One.app", "Two.app"])
        let scanner = AppScanner()
        var items = await scanner.scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
        XCTAssertEqual(try XCTUnwrap(items.first(where: { $0.name == "Suite" })).status, AppStatus.linked)

        try fileManager.removeItem(at: local.appendingPathComponent("Two.app"))
        items = await scanner.scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
        XCTAssertEqual(try XCTUnwrap(items.first(where: { $0.name == "Suite" })).status, AppStatus.partialLinked)
        let localItems = await scanner.scanLocalApps(at: workspace.localAppsURL, runningAppURLs: [])
        let localItem = try XCTUnwrap(localItems.first(where: { $0.name == "Suite" }))
        XCTAssertNotEqual(localItem.status, AppStatus.local)
        XCTAssertNotEqual(localItem.status, AppStatus.pendingMoveOut)

        try fileManager.removeItem(at: local.appendingPathComponent("One.app"))
        items = await scanner.scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
        XCTAssertEqual(try XCTUnwrap(items.first(where: { $0.name == "Suite" })).status, AppStatus.unlinked)
        XCTAssertTrue(fileManager.fileExists(atPath: local.path))
    }

    func testExternalFolderMirrorNewChildIsPartialAndIndependentSameNameChildDoesNotCount() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let external = workspace.externalRootURL.appendingPathComponent("Suite")
        let local = workspace.localAppsURL.appendingPathComponent("Suite")
        try createAppBundle(at: external.appendingPathComponent("One.app"), payloadSize: 16)
        try makeFolderMirror(at: local, pointingTo: external, children: ["One.app"])
        try createAppBundle(at: external.appendingPathComponent("Two.app"), payloadSize: 16)
        let scanner = AppScanner()
        var items = await scanner.scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
        XCTAssertEqual(try XCTUnwrap(items.first(where: { $0.name == "Suite" })).status, AppStatus.partialLinked)
        try createAppBundle(at: local.appendingPathComponent("Two.app"), payloadSize: 16, bundleID: "org.unrelated.two")
        items = await scanner.scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
        XCTAssertEqual(try XCTUnwrap(items.first(where: { $0.name == "Suite" })).status, AppStatus.partialLinked)
    }

    func testExternalWholeSuiteSymlinkRemainsLinked() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let external = workspace.externalRootURL.appendingPathComponent("Suite")
        let local = workspace.localAppsURL.appendingPathComponent("Suite")
        try createAppBundle(at: external.appendingPathComponent("One.app"), payloadSize: 16)
        try createAppBundle(at: external.appendingPathComponent("Two.app"), payloadSize: 16)
        try fileManager.createSymbolicLink(at: local, withDestinationURL: external)
        let items = await AppScanner().scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
        XCTAssertEqual(try XCTUnwrap(items.first(where: { $0.name == "Suite" })).status, AppStatus.linked)
    }

    func testServiceCreatedMirrorResolvesCanonicalTargetPaths() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let external = workspace.externalRootURL.appendingPathComponent("Suite")
        let local = workspace.localAppsURL.appendingPathComponent("Suite")
        try createAppBundle(at: external.appendingPathComponent("One.app"), payloadSize: 16)
        try createAppBundle(at: external.appendingPathComponent("Two.app"), payloadSize: 16)
        try AppMigrationService(dockShortcutUpdater: { _, _ in 0 },
            transferStore: AppTransferStore(directoryURL: workspace.rootURL.appendingPathComponent("Transfers")),
            signatureFactStore: SignatureFactStore(backupDirectoryURL: workspace.rootURL.appendingPathComponent("Signatures"))).linkApp(
            appToLink: AppItem(name: "Suite", path: external, status: AppStatus.unlinked, isFolder: true, appCount: 2),
            destinationURL: local)
        let scanner = AppScanner()
        let items = await scanner.scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
        XCTAssertEqual(try XCTUnwrap(items.first(where: { $0.name == "Suite" })).status, AppStatus.linked)
        try fileManager.removeItem(at: local.appendingPathComponent("One.app"))
        let afterDeletion = await scanner.scanExternalApps(at: workspace.externalRootURL, localAppsDir: workspace.localAppsURL)
        XCTAssertEqual(try XCTUnwrap(afterDeletion.first(where: { $0.name == "Suite" })).status, AppStatus.partialLinked)
    }

    func testScanLocalAndExternalMarkRunningMigratedAppsViaStubPortalTarget() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let externalApp = workspace.externalRootURL.appendingPathComponent("RunningExt.app")
        let localPortal = workspace.localAppsURL.appendingPathComponent("RunningExt.app")
        try createAppBundle(at: externalApp, payloadSize: 16, bundleID: "com.example.runningext", version: "1.0")
        try createScannerStub(at: localPortal, pointingTo: externalApp, bundleID: "com.example.runningext")

        let scanner = AppScanner()
        let runningSet: Set<URL> = [externalApp]
        let localItems = await scanner.scanLocalApps(
            at: workspace.localAppsURL,
            runningAppURLs: runningSet,
            externalAppsDir: workspace.externalRootURL
        )
        let externalItems = await scanner.scanExternalApps(
            at: workspace.externalRootURL,
            localAppsDir: workspace.localAppsURL,
            runningAppURLs: runningSet
        )

        XCTAssertTrue(try XCTUnwrap(localItems.first(where: { $0.name == "RunningExt.app" })).isRunning)
        XCTAssertTrue(try XCTUnwrap(externalItems.first(where: { $0.name == "RunningExt.app" })).isRunning)
    }

    private func makeFolderMirror(at local: URL, pointingTo external: URL, children: [String]) throws {
        try fileManager.createDirectory(at: local, withIntermediateDirectories: true)
        let marker: [String: Any] = ["externalPath": external.standardizedFileURL.path, "createdBy": "AppPorts", "kind": "folderMirror", "version": 1]
        try PropertyListSerialization.data(fromPropertyList: marker, format: .xml, options: 0)
            .write(to: local.appendingPathComponent(AppMigrationService.folderPortalMarkerName))
        for child in children {
            try fileManager.createSymbolicLink(at: local.appendingPathComponent(child), withDestinationURL: external.appendingPathComponent(child))
        }
    }

    private func createScannerStub(at local: URL, pointingTo target: URL, bundleID: String) throws {
        let contents = local.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        let macos = contents.appendingPathComponent("MacOS")
        try fileManager.createDirectory(at: resources, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: macos, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": bundleID + ".appports.stub", "CFBundleExecutable": "launcher",
            "AppPortsTargetBundleIdentifier": bundleID
        ], format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        try Data("test launcher".utf8).write(to: macos.appendingPathComponent("launcher"))
        try target.path.write(to: resources.appendingPathComponent("real_app_path.txt"), atomically: true, encoding: .utf8)
    }

    func testLegacyBashLauncherWithApostrophePathResolvesAndExternalScanPreservesMASFlag() async throws {
        let w = try makeWorkspace()
        defer { cleanupWorkspace(w.rootURL) }

        // 1. Legacy bash launcher with single quote escaped as `'\''` resolves cleanly everywhere.
        let externalApp = w.externalRootURL.appendingPathComponent("Bob's App.app")
        try createAppBundle(at: externalApp, payloadSize: 16, bundleID: "com.example.bobsapp")
        let localStub = w.localAppsURL.appendingPathComponent("Bob's App.app")
        let macos = localStub.appendingPathComponent("Contents/MacOS")
        try fileManager.createDirectory(at: macos, withIntermediateDirectories: true)
        let escaped = externalApp.path.replacingOccurrences(of: "'", with: "'\\''")
        let script = "#!/bin/bash\nREAL_APP='\(escaped)'\nopen \"$REAL_APP\"\n"
        try script.write(to: macos.appendingPathComponent("launcher"), atomically: true, encoding: .utf8)

        let scanner = AppScanner(backupDirectoryURL: w.rootURL.appendingPathComponent("Signatures"), adHocProbe: { _ in false })
        XCTAssertEqual(AppScanner.parseLegacyBashRealAppPath(from: script), externalApp.path)
        XCTAssertEqual(scanner.resolveExternalRealApp(from: localStub)?.standardizedFileURL, externalApp.standardizedFileURL)
        let isLinked = await scanner.isLocalApp(localStub, linkedTo: externalApp)
        let localAppStatus = await scanner.detectLocalAppStatus(at: localStub)
        XCTAssertTrue(isLinked)
        XCTAssertEqual(localAppStatus, AppStatus.linked)
    }

    private struct ScannerFixtureFile: Equatable {
        let identity: AppSearchExclusionService.FileIdentity
        let contents: Data?
    }

    private func scannerFixtureSnapshot(at root: URL) throws -> [String: ScannerFixtureFile] {
        let enumerator = try XCTUnwrap(fileManager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]))
        let urls = [root] + enumerator.allObjects.compactMap { $0 as? URL }
        var result: [String: ScannerFixtureFile] = [:]
        for url in urls {
            let identity = try AppSearchExclusionService.FileIdentity.read(url)
            let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            result[url.path] = ScannerFixtureFile(identity: identity, contents: isDirectory ? nil : try Data(contentsOf: url))
        }
        return result
    }

    private func makeWorkspace() throws -> (rootURL: URL, localAppsURL: URL, externalRootURL: URL) {
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent("AppScannerTests-\(UUID().uuidString)")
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
        payloadSize: Int,
        bundleID: String? = nil,
        version: String? = nil
    ) throws {
        let contentsURL = appURL.appendingPathComponent("Contents")
        let macOSURL = contentsURL.appendingPathComponent("MacOS")
        let resourcesURL = contentsURL.appendingPathComponent("Resources")

        try fileManager.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        let executableURL = macOSURL.appendingPathComponent(appURL.deletingPathExtension().lastPathComponent)
        try Data(repeating: 0x41, count: payloadSize).write(to: executableURL)

        let payloadURL = resourcesURL.appendingPathComponent("payload.bin")
        try Data(repeating: 0x42, count: payloadSize).write(to: payloadURL)

        var plist: [String: Any] = [
            "CFBundleIdentifier": bundleID ?? "com.example.\(appURL.deletingPathExtension().lastPathComponent.lowercased().replacingOccurrences(of: " ", with: "-"))"
        ]
        if let version {
            plist["CFBundleShortVersionString"] = version
        }
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))
    }
}
