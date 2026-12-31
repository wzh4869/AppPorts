import AppKit
import SwiftUI
import XCTest
@testable import AppPorts

final class AppSettingsRenderTests: XCTestCase {
    private var originalLanguage = "system"
    private var originalLanguagePreference: Any?

    override func setUp() {
        super.setUp()
        originalLanguage = LanguageManager.shared.language
        originalLanguagePreference = UserDefaults.standard.object(forKey: "selectedLanguage")
    }

    override func tearDown() {
        LanguageManager.shared.language = originalLanguage
        if let originalLanguagePreference {
            UserDefaults.standard.set(originalLanguagePreference, forKey: "selectedLanguage")
        } else {
            UserDefaults.standard.removeObject(forKey: "selectedLanguage")
        }
        super.tearDown()
    }

    @MainActor
    func testUpdateBadgesRespectScannedMigrationPolicy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsPolicyRows-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ids = ["com.shimoko.AppPorts", "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders",
                   "io.github.clash-verge-rev.clash-verge-rev", "com.anthropic.claudefordesktop", "example.ordinary"]
        for id in ids {
            let contents = root.appendingPathComponent(id + ".app/Contents")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("Frameworks/Sparkle.framework"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }
        let scanner = AppScanner(backupDirectoryURL: root.appendingPathComponent("Signatures"), adHocProbe: { _ in false })
        let apps = await scanner.scanLocalApps(at: root, runningAppURLs: [])
        XCTAssertEqual(apps.count, ids.count)
        XCTAssertEqual(Set(apps.filter(\.showsAppData).map(\.name)), Set(ids.dropFirst().map { $0 + ".app" }))
        for app in apps {
            for guardian in [UpdateRecommendationContext.Guardian.ready, .disabled, .unavailable] {
                let context = UpdateRecommendationContext(guardian: guardian)
                let view = NSHostingView(rootView: StatusBadge(app: app).environment(\.updateRecommendation, context))
                switch app.name {
                case "com.shimoko.AppPorts.app":
                    XCTAssertEqual(app.updateRoute.availability(in: context).badgeTitle, "自有")
                    XCTAssertGreaterThan(view.fittingSize.height, 0)
                case "example.ordinary.app":
                    XCTAssertEqual(app.updateRoute, .sparkle)
                    XCTAssertGreaterThan(view.fittingSize.height, 0)
                default:
                    XCTAssertEqual(app.bodyMigrationPolicy, .requiresConfirmation)
                    XCTAssertEqual(view.fittingSize.height, 0, app.name)
                    var running = app
                    running.isRunning = true
                    XCTAssertGreaterThan(NSHostingView(rootView: StatusBadge(app: running)).fittingSize.height, 0)
                }
            }
        }
    }

    @MainActor
    func testUpdateBadgeReservesItsRowHeightBeforeDiscovery() {
        let name = "Adobe Premiere Pro 2026.app"
        let url = URL(fileURLWithPath: "/Applications/" + name)
        let local = AppItem(name: name, path: url, status: AppStatus.local, updateRoute: .independent, bundleIsLocked: false)
        var linked = local
        linked.status = AppStatus.linked
        var running = linked
        running.isRunning = true
        var folder = local
        folder.isFolder = true
        let apps = [local, linked, running, folder]
        for language in ["zh-Hans", "en"] {
            LanguageManager.shared.language = language
            for app in apps {
                let cached = AppListCacheStore.Row(app, context: .init(guardian: .ready)).preview(size: nil, pane: .local)
                for width: CGFloat in [320, 380, 500] {
                    func height(_ item: AppItem, showsStatus: Bool) -> CGFloat {
                        let row = AppRowView(app: item, nameLineLimit: width < 420 ? 2 : 1,
                            showsStatus: showsStatus, showDeleteLinkButton: true,
                            onDeleteLink: { _ in }, onResign: nil, onRestoreSignature: nil)
                            .environment(\.updateRecommendation, .init(guardian: .ready))
                            .frame(width: width)
                        return NSHostingView(rootView: row).fittingSize.height
                    }
                    let pending = height(cached, showsStatus: false)
                    let confirmed = height(app, showsStatus: true)
                    XCTAssertEqual(pending, confirmed, accuracy: 0.01,
                                   "\(language), \(app.status), running \(app.isRunning), width \(width)")
                }
            }
        }
    }

    @MainActor
    func testFirstFrameUsesTheSameBadgeColorsAsInteractiveRows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let live = AppItem(name: "Reader.app", path: URL(fileURLWithPath: "/Applications/Reader.app"),
            status: AppStatus.linked, isRunning: true, signatureReplaced: true, updateRoute: .independent, bundleIsLocked: false)
        let ready = UpdateRecommendationContext(guardian: .ready)
        let cached = AppListCacheStore.Row(live, context: ready).preview(size: nil, pane: .local)
        XCTAssertEqual(AppBadgeLayout(previewing: cached, context: .init(guardian: .unavailable)),
                       AppBadgeLayout(app: live, context: ready))
        XCTAssertNil(cached.bundleIsLocked)
        XCTAssertFalse(cached.isRunning || cached.signatureReplaced)

        for scheme in [ColorScheme.light, .dark] {
            var strengths: [CGFloat] = []
            for (stage, item) in [("cached", cached), ("discovered", live), ("interactive", live)] {
                let file = root.appendingPathComponent("\(scheme)-\(stage).png")
                let badges = StatusBadge(app: item, showsCachedBadges: stage == "cached")
                    .disabled(stage != "interactive")
                    .environment(\.colorScheme, scheme)
                    .environment(\.updateRecommendation, ready)
                    .frame(width: 440, height: 36, alignment: .leading)
                    .background(scheme == .light ? Color.white : .black)
                try await render(badges, size: NSSize(width: 440, height: 36), destination: file)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: file)))
                // The blue update badge is first. Its foreground must keep its normal contrast in all three phases.
                var strongestBlue: CGFloat = 0
                for x in 0..<min(100, bitmap.pixelsWide) {
                    for y in 0..<bitmap.pixelsHigh {
                        if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                            strongestBlue = max(strongestBlue, color.blueComponent - color.redComponent)
                        }
                    }
                }
                strengths.append(strongestBlue)
            }
            XCTAssertGreaterThan(strengths[2], 0.25) // Exclude a blank or background-only reference.
            XCTAssertEqual(strengths[0], strengths[2], accuracy: 0.04)
            XCTAssertEqual(strengths[1], strengths[2], accuracy: 0.04)
        }
    }

    @MainActor
    func testLocalFolderWithoutStatusHasNoBadge() {
        var folder = AppItem(name: "Utilities", path: URL(fileURLWithPath: "/Applications/Utilities"), status: AppStatus.local)
        folder.isFolder = true
        let badges = NSHostingView(rootView: StatusBadge(app: folder))
        XCTAssertEqual(badges.fittingSize.height, 0)
    }

    @MainActor
    func testOrdinaryMigratedBadgesAndExistingLocks() async throws {
        guard let path = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], path.hasPrefix("/Volumes/") else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT on an external volume for lock badge review")
        }
        let output = URL(fileURLWithPath: path)
        let root = output.appendingPathComponent("BadgeFixtures-" + UUID().uuidString)
        let scanner = AppScanner(backupDirectoryURL: root.appendingPathComponent("Signatures"), adHocProbe: { _ in false })
        let language = LanguageManager.shared.language
        let appearance = NSApp.appearance
        var apps: [URL] = []
        defer {
            for app in apps { _ = chflags(app.path, 0) }
            try? FileManager.default.removeItem(at: root)
            LanguageManager.shared.language = language
            NSApp.appearance = appearance
        }
        for (name, identifier) in [("NeteaseMusic", "com.netease.163music"), ("WorkBuddy", "com.tencent.workbuddy.mac"),
                                   ("DeepSeek Harness", "example.shipit")] {
            let app = root.appendingPathComponent("External/\(name).app")
            try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Frameworks/Sparkle.framework"),
                                                    withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
            apps.append(app)
        }
        for code in ["zh-Hans", "en"] {
            LanguageManager.shared.language = code
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for locked in [false, true] {
                    for url in apps { XCTAssertEqual(chflags(url.path, locked ? UInt32(UF_IMMUTABLE) : 0), 0) }
                    let scanned = await scanner.scanLocalApps(at: root.appendingPathComponent("External"), runningAppURLs: [])
                    XCTAssertEqual(scanned.count, 3)
                    try await render(VStack(alignment: .leading, spacing: 0) {
                        ForEach(scanned) { original in
                            var app = original
                            app.status = AppStatus.linked
                            return Self.listRow(app, local: false)
                        }
                    }.environment(\.locale, Locale(identifier: code)).environment(\.colorScheme, dark ? .dark : .light),
                        size: NSSize(width: 480, height: 180),
                        destination: output.appendingPathComponent("migrated-badges-\(code)-\(dark ? "dark" : "light")-\(locked ? "locked" : "unlocked").png"))
                }
            }
        }
    }

    @MainActor
    func testUpdateMigrationChoiceAndFrameworkFreeBadges() async throws {
        guard let path = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], path.hasPrefix("/") else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT for migration visual review")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsUpdateChoiceRender-" + UUID().uuidString)
        let source = root.appendingPathComponent("DeepSeek Harness.app")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Contents/Frameworks/Squirrel.framework"),
                                                withIntermediateDirectories: true)
        let metadata: [String: Any] = ["CFBundleIdentifier": "example.render", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
            .write(to: source.appendingPathComponent("Contents/Info.plist"))
        let service = AppMigrationService(transferStore: AppTransferStore(directoryURL: root.appendingPathComponent("Journal")),
            signatureFactStore: SignatureFactStore(backupDirectoryURL: root.appendingPathComponent("Signatures")))
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let language = LanguageManager.shared.language
        let appearance = NSApp.appearance
        defer { try? FileManager.default.removeItem(at: root); LanguageManager.shared.language = language; NSApp.appearance = appearance }
        var app = AppItem(name: source.lastPathComponent, path: source, status: AppStatus.local)
        app.updateRoute = .shipIt
        app.bundleIsLocked = false
        app.size = "912 kB"
        var migrated = app
        migrated.status = AppStatus.linked
        migrated.needsLock = true
        migrated.isRunning = true
        for code in ["zh-Hans", "en", "fr"] {
            LanguageManager.shared.language = code
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let scheme: ColorScheme = dark ? .dark : .light
                let suffix = "\(code)-\(dark ? "dark" : "light")"
                let selection = try XCTUnwrap(ContentView.UpdateProtectionSelection(apps: [app], service: service) { _ in })
                let request = ContentView.updateProtectionRequest(for: selection, context: .init(guardian: .ready))
                try await render(WarningSheet(request).environment(\.locale, Locale(identifier: code))
                    .environment(\.colorScheme, scheme).environment(\.controlActiveState, .key),
                    size: NSSize(width: 520, height: 380), destination: output.appendingPathComponent("update-choice-\(suffix).png"),
                    activateWindow: true)
                try await render(HStack(alignment: .top, spacing: 0) {
                    ForEach([true, false], id: \.self) { local in
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach([UpdateRecommendationContext.Guardian.ready, .disabled], id: \.self) { guardian in
                                Self.listRow(local ? app : migrated, local: local)
                                    .environment(\.updateRecommendation, .init(guardian: guardian))
                            }
                        }
                        if local { Divider() }
                    }
                }.environment(\.locale, Locale(identifier: code)).environment(\.colorScheme, scheme),
                    size: NSSize(width: 800, height: 158), destination: output.appendingPathComponent("update-badges-\(suffix).png"))
                try await render(VStack(alignment: .leading, spacing: 0) {
                    ForEach([UpdateRecommendationContext.Guardian.unavailable, .ready, .disabled], id: \.self) { guardian in
                        Self.listRow(migrated, local: true)
                            .environment(\.updateRecommendation, .init(guardian: guardian))
                    }
                }.environment(\.locale, Locale(identifier: code)).environment(\.colorScheme, scheme),
                    size: NSSize(width: 480, height: 192), destination: output.appendingPathComponent("guardian-badges-\(suffix).png"))
            }
        }
    }

    @MainActor
    private static func listRow(_ app: AppItem, local: Bool) -> some View {
        AppRowView(app: app, showDeleteLinkButton: local, onDeleteLink: { _ in },
                   onResign: nil, onRestoreSignature: nil)
    }

    @MainActor
    func testAppStoreConfiguredAndUnconfiguredSectionAndGuidance() async throws {
        guard let path = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], path.hasPrefix("/") else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT for settings visual review")
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "AppStoreSectionRender-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let language = LanguageManager.shared.language
        let appearance = NSApp.appearance
        defer { defaults.removePersistentDomain(forName: suite); LanguageManager.shared.language = language; NSApp.appearance = appearance }
        let volume = UUID()
        for code in ["zh-Hans", "en"] {
            LanguageManager.shared.language = code
            NSApp.appearance = NSAppearance(named: .aqua)
            for configured in [true, false] {
                let settings = AppStoreExternalInstallSettings(defaults: defaults, probe: .init(
                    preference: { configured ? .enabled(volumeUUID: volume, name: "Validation") : .disabled },
                    volumeUUID: { _ in volume }), isSupported: true)
                settings.refresh(for: URL(fileURLWithPath: "/Volumes/Validation/appdisks"))
                for width: CGFloat in [420, 620] {
                    try await render(AppStoreExternalInstallSection(settings: settings)
                        .environment(\.locale, Locale(identifier: code)).environment(\.colorScheme, .light),
                        size: NSSize(width: width, height: 320),
                        destination: output.appendingPathComponent("appstore-\(code)-\(configured ? "configured" : "unconfigured")-\(Int(width)).png"))
                }
                if !configured {
                    let request = settings.makeGuidanceRequest(onOpenAppStore: {}, onCheck: {})
                    try await render(WarningSheet(request).environment(\.locale, Locale(identifier: code)).environment(\.colorScheme, .light),
                        size: NSSize(width: 520, height: 420),
                        destination: output.appendingPathComponent("appstore-\(code)-guidance.png"))
                }
            }
        }
    }

    @MainActor
    private func render<V: View>(_ view: V, size: NSSize, destination: URL, activateWindow: Bool = false) async throws {
        let host = NSHostingView(rootView: view.background(AppSettingsStyle.background))
        let frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: activateWindow ? [.titled] : [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSApp.appearance
        window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        if activateWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
        }
        defer { window.close() }
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 200_000_000)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 1_000)
        try png.write(to: destination)
    }

    @MainActor
    func testEmbeddedSettingsInChineseEnglishAndDeferredLanguage() async throws {
        guard let path = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], path.hasPrefix("/") else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT for settings visual review")
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "AppSettingsRender-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let language = LanguageManager.shared.language
        let appearance = NSApp.appearance
        defer { LanguageManager.shared.language = language; NSApp.appearance = appearance }
        let sync = AppLibraryAgentSync(synchronize: {})
        let volume = UUID()
        defaults.set("/Volumes/Validation/appdisks", forKey: LaunchReadinessChecker.externalDrivePathKey)
        for code in ["zh-Hans", "en", "fr"] {
            LanguageManager.shared.language = code
            for scheme in [ColorScheme.light, .dark] {
                NSApp.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                for width: CGFloat in [660, 940] {
                    for needsAttention in [false, true] {
                        let externalPath = needsAttention
                            ? "/Volumes/Validation External Storage With a Longer Name/appdisks"
                            : "/Volumes/Validation/appdisks"
                        defaults.set(externalPath, forKey: LaunchReadinessChecker.externalDrivePathKey)
                        let readiness = ReadinessCheckModel(checker: LaunchReadinessChecker(probe: .init(
                            fullDiskAccessState: { needsAttention ? .denied : .granted },
                            appManagementState: { needsAttention ? .unknown : .granted },
                            externalDrivePath: { externalPath },
                            externalDriveState: { _ in needsAttention ? .notAPFS(filesystem: "exFAT") : .apfs })), didCheck: { _ in })
                        let appStore = AppStoreExternalInstallSettings(defaults: defaults, probe: .init(
                            preference: { needsAttention ? .disabled : .enabled(volumeUUID: volume, name: "Validation") },
                            volumeUUID: { _ in volume }), isSupported: true)
                        for tab in AppStoreSettingsView.SettingsTab.allCases {
                            let tabSuffix = tab == .general ? "" : "-\(tab.rawValue)"
                            try await render(AppStoreSettingsView(agentSync: sync, readiness: readiness, appStoreInstall: appStore, initialTab: tab)
                                .defaultAppStorage(defaults)
                                .environment(\.locale, Locale(identifier: code)).environment(\.colorScheme, scheme),
                                size: NSSize(width: width, height: 720),
                                destination: output.appendingPathComponent("settings-\(code)-\(scheme == .light ? "light" : "dark")-\(Int(width))\(needsAttention ? "-attention" : "")\(tabSuffix).png"))
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testRenderSparseBundleOverviewAndSheets() async throws {
        guard let path = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], path.hasPrefix("/") else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT for sparsebundle visual review")
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let language = LanguageManager.shared.language
        let appearance = NSApp.appearance
        defer {
            LanguageManager.shared.language = language
            NSApp.appearance = appearance
        }
        LanguageManager.shared.language = "zh-Hans"
        NSApp.appearance = NSAppearance(named: .aqua)

        let gib: Int64 = 1_073_741_824
        let shareURL = URL(fileURLWithPath: "/Volumes/MacBackup")
        let pool1Path = "/Volumes/MacBackup/AppPorts Volumes/AppPortsPool-1.sparsebundle"
        let pool2Path = "/Volumes/MacBackup/AppPorts Volumes/AppPortsPool-2.sparsebundle"
        let encPath = "/Volumes/MacBackup/AppPorts Volumes/AppPorts-WeChat-A1B2C3D4.sparsebundle"

        let pool1ID = UUID()
        let pool2ID = UUID()
        let wechatUUID = UUID().uuidString.uppercased()
        let slackUUID = UUID().uuidString.uppercased()
        let notesUUID = UUID().uuidString.uppercased()

        let pool1Item = OverviewDashboardModel.SparseImageActionItem(
            id: "data:\(pool1Path)",
            displayName: "AppPortsPool-1.sparsebundle",
            imagePath: pool1Path,
            bandsBytes: 88 * gib + 400 * 1024 * 1024,
            virtualCapacityBytes: 100 * gib,
            usedBytesForCeiling: 88 * gib + 400 * 1024 * 1024,
            isNearCapacityCeiling: true,
            recommendedExpandedGiB: 256,
            memberCount: 2,
            isEncrypted: false,
            compactTarget: .managedDataImage(imagePath: pool1Path, poolID: pool1ID, volumeUUIDs: [slackUUID], isEncrypted: false),
            revealURL: URL(fileURLWithPath: pool1Path)
        )
        let pool2Item = OverviewDashboardModel.SparseImageActionItem(
            id: "data:\(pool2Path)",
            displayName: "AppPortsPool-2.sparsebundle",
            imagePath: pool2Path,
            bandsBytes: 19 * gib + 600 * 1024 * 1024,
            virtualCapacityBytes: 200 * gib,
            usedBytesForCeiling: 19 * gib + 600 * 1024 * 1024,
            isNearCapacityCeiling: false,
            recommendedExpandedGiB: 384,
            memberCount: 1,
            isEncrypted: false,
            compactTarget: .managedDataImage(imagePath: pool2Path, poolID: pool2ID, volumeUUIDs: [notesUUID], isEncrypted: false),
            revealURL: URL(fileURLWithPath: pool2Path)
        )
        let encItem = OverviewDashboardModel.SparseImageActionItem(
            id: "data:\(encPath)",
            displayName: "AppPorts-WeChat-A1B2C3D4.sparsebundle",
            imagePath: encPath,
            bandsBytes: 24 * gib + 100 * 1024 * 1024,
            virtualCapacityBytes: 100 * gib,
            usedBytesForCeiling: 24 * gib + 100 * 1024 * 1024,
            isNearCapacityCeiling: false,
            recommendedExpandedGiB: 256,
            memberCount: 1,
            isEncrypted: true,
            compactTarget: .managedDataImage(imagePath: encPath, poolID: nil, volumeUUIDs: [wechatUUID], isEncrypted: true),
            revealURL: URL(fileURLWithPath: encPath)
        )

        let encRecord = ContainerMountRecord(
            appName: "WeChat.app",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: "/Users/demo/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files",
            volumeUUID: wechatUUID,
            volumeName: "AppPorts-WeChat",
            externalRootPath: shareURL.path,
            isEncrypted: true,
            backingEngine: .sparseBundle,
            imagePath: encPath,
            imageHealth: .dirty
        )
        let corruptRecord = ContainerMountRecord(
            appName: "Slack.app",
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            dataDirType: "containers",
            mountPointPath: "/Users/demo/Library/Application Support/Slack",
            volumeUUID: slackUUID,
            volumeName: "AppPorts-Slack",
            externalRootPath: shareURL.path,
            backingEngine: .sparseBundle,
            imagePath: pool2Path,
            poolID: pool2ID,
            imageHealth: .dirty
        )

        let multiDrive = OverviewDashboardModel.DriveSnapshot(
            displayPath: "/Volumes/MacBackup",
            formatBadge: "SMB",
            isOnline: true,
            statusText: "正常在线".localized,
            fileSystem: .network("SMB"),
            space: StorageSpaceSnapshot(total: 2_000 * gib, available: 1_320 * gib),
            localSpace: StorageSpaceSnapshot(total: 256 * gib, available: 42 * gib),
            legacyImageRecord: nil,
            isNetworkShare: true
        )
        let multiDetails: [OverviewDashboardModel.DetailItem] = [
            OverviewDashboardModel.DetailItem(id: "1", title: "Antigravity IDE · antigravity-ide", subtitle: "~/.antigravity-ide", status: "在线"),
            OverviewDashboardModel.DetailItem(id: "2", title: "Android 开发数据 · .android", subtitle: "~/.android", status: "在线"),
            OverviewDashboardModel.DetailItem(id: "3", title: "Slack · Slack", subtitle: "~/Library/Application Support/Slack", status: "待检查"),
            OverviewDashboardModel.DetailItem(id: "4", title: "WeChat · xwechat_files", subtitle: "~/Library/Containers/com.tencent.xinWeChat/Data/.../xwechat_files", status: "离线")
        ]
        let multiCategory = OverviewDashboardModel.CategorySummary(
            kind: .sparseImages,
            title: "稀疏磁盘映像".localized,
            badge: "接近上限".localized,
            detail: "3 个稀疏映像 · 容量接近虚拟上限，建议扩容",
            count: 4,
            countText: "4 项",
            sizeText: "132.1 GB",
            compactTarget: pool1Item.compactTarget,
            sparseImages: [pool1Item, pool2Item, encItem],
            revealURL: pool1Item.revealURL,
            items: multiDetails
        )
        let multiAttention: [OverviewDashboardModel.AttentionItem] = [
            OverviewDashboardModel.AttentionItem(
                kind: .sparsePassphraseRequired,
                iconName: "lock.shield",
                title: "1 个加密稀疏映像需要输入密码解锁",
                detail: "WeChat · 本机钥匙串未保存口令，输入一次后将自动记住",
                actionTitle: "输入密码解锁",
                action: .unlockSparseImage(encRecord),
                isActionEnabled: true,
                isProminent: true
            ),
            OverviewDashboardModel.AttentionItem(
                kind: .sparseRepairNeeded,
                iconName: "wrench.and.screwdriver",
                title: "1 个稀疏磁盘映像完整性检查未通过",
                detail: "AppPortsPool-2.sparsebundle · 为防数据损坏已阻止挂载，建议先备份映像再执行修复",
                actionTitle: "修复数据镜像",
                action: .repairSparseImage(corruptRecord),
                isActionEnabled: true,
                isProminent: true
            ),
            OverviewDashboardModel.AttentionItem(
                kind: .sparseCapacityNearLimit,
                iconName: "externaldrive.badge.plus",
                title: "稀疏磁盘映像即将达到容量上限",
                detail: "AppPortsPool-1.sparsebundle · 已用约 88.4 GB / 上限 100 GB，建议扩大上限以免写入失败",
                actionTitle: "扩大上限",
                action: .expandSparseImage(pool1Item),
                isActionEnabled: true,
                isProminent: false
            )
        ]

        let multiModel = OverviewDashboardModel(isMountPoint: { _ in true }, agentReadyProvider: { true })
        multiModel.applySyntheticSnapshot(
            drive: multiDrive,
            categories: [multiCategory],
            totalAppsCount: 12,
            totalDataItemsCount: 4,
            attentionItems: multiAttention
        )

        // 1. Multi-sparsebundle Overview (expanded, SMB online with "安全断开", all 3 direct alerts + 3 per-bundle rows)
        let idleStoreRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SparseRenderIdle-\(UUID())")
        try FileManager.default.createDirectory(at: idleStoreRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: idleStoreRoot) }
        let cleanEjection = DiskEjectionController(
            service: DiskEjectionService(store: ContainerMountStore(fileURL: idleStoreRoot.appendingPathComponent("s.plist"))),
            operationState: AppOperationState(notificationCenter: NotificationCenter())
        )
        let overviewView = OverviewDashboardView(
            externalDriveURL: shareURL,
            externalApps: [],
            onSelectExternalDrive: {},
            onOpenAppsTab: {},
            onOpenSettingsTab: {},
            onRemountLibraryImage: {},
            onRefreshAll: {},
            model: multiModel,
            diskEjection: cleanEjection,
            initialExpandedCategories: [.sparseImages],
            skipAutoRefresh: true
        )
        try await render(
            overviewView.environment(\.colorScheme, .light),
            size: NSSize(width: 880, height: 1020),
            destination: output.appendingPathComponent("01-overview-smb-multi-sparse.png")
        )

        // 2. SMB Paused State + Single Sparsebundle Direct Buttons
        let pausedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SparseRenderPaused-\(UUID())")
        try FileManager.default.createDirectory(at: pausedRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pausedRoot) }
        let pausedMountStore = ContainerMountStore(fileURL: pausedRoot.appendingPathComponent("state.plist"))
        let pauseStore = DiskEjectionPauseStore(store: pausedMountStore)
        try pauseStore.pauseManagedImages(shareRoot: shareURL.path, records: [corruptRecord])
        let pausedEjection = DiskEjectionController(
            service: DiskEjectionService(store: pausedMountStore, networkShareRoot: { _ in shareURL.path }),
            operationState: AppOperationState(notificationCenter: NotificationCenter())
        )
        await pausedEjection.refresh()

        let singleCategory = OverviewDashboardModel.CategorySummary(
            kind: .sparseImages,
            title: "稀疏磁盘映像".localized,
            badge: nil,
            detail: "AppPortsPool-1.sparsebundle · 可回收约 12.6 GB",
            count: 2,
            countText: "2 项",
            sizeText: "88.4 GB",
            compactTarget: pool1Item.compactTarget,
            sparseImages: [pool1Item],
            revealURL: pool1Item.revealURL,
            items: []
        )
        let singleModel = OverviewDashboardModel(isMountPoint: { _ in false }, agentReadyProvider: { true })
        singleModel.applySyntheticSnapshot(
            drive: multiDrive,
            categories: [singleCategory],
            totalAppsCount: 6,
            totalDataItemsCount: 2,
            attentionItems: []
        )
        let pausedOverviewView = OverviewDashboardView(
            externalDriveURL: shareURL,
            externalApps: [],
            onSelectExternalDrive: {},
            onOpenAppsTab: {},
            onOpenSettingsTab: {},
            onRemountLibraryImage: {},
            onRefreshAll: {},
            model: singleModel,
            diskEjection: pausedEjection,
            initialExpandedCategories: [],
            skipAutoRefresh: true
        )
        try await render(
            pausedOverviewView.environment(\.colorScheme, .light),
            size: NSSize(width: 880, height: 520),
            destination: output.appendingPathComponent("02-overview-smb-paused-single.png")
        )

        // 3. Sheet gallery: Expand + Compact (with CLI process) + Repair + Passphrase Unlock
        let blockers: [OverviewDashboardModel.ActiveExternalApp] = [
            OverviewDashboardModel.ActiveExternalApp(
                pid: 1001, name: "微信", bundleIdentifier: "com.tencent.xinWeChat",
                bundlePath: "/Applications/WeChat.app", detail: "正在使用映像内的数据目录「xwechat_files」"
            ),
            OverviewDashboardModel.ActiveExternalApp(
                pid: 2048, name: "node", bundleIdentifier: nil,
                bundlePath: "/opt/homebrew/bin/node", detail: "后台进程（PID 2048）正在占用外置存储",
                isBackgroundProcess: true
            )
        ]

        let expandCard = SparseExpandConfirmationSheet(
            imageName: "AppPortsPool-1.sparsebundle",
            currentCapacityBytes: 100 * gib,
            recommendedCapacityGiB: 256,
            blockingApps: blockers,
            isSubmitting: false,
            onCancel: {},
            onConfirm: { _ in }
        )
        let compactCard = SparseCompactConfirmationSheet(
            imageName: "AppPortsPool-1.sparsebundle",
            blockingApps: blockers,
            isSubmitting: false,
            onCancel: {},
            onConfirm: {}
        )
        let repairCard = SparseRepairConfirmationSheet(
            record: corruptRecord,
            onCancel: {},
            onConfirm: {}
        )
        let unlockCard = SparseBundlePassphraseSheet(
            purpose: .unlock,
            onConfirm: { _ in },
            onCancel: {}
        )

        let styledCard: (AnyView) -> AnyView = { content in
            AnyView(
                content
                    .background(Color(NSColor.windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.10), radius: 12, x: 0, y: 4)
            )
        }

        let topRow = HStack(alignment: .top, spacing: 24) {
            styledCard(AnyView(expandCard))
            styledCard(AnyView(compactCard))
        }
        let bottomRow = HStack(alignment: .top, spacing: 24) {
            styledCard(AnyView(repairCard))
            styledCard(AnyView(unlockCard))
        }
        let sheetsGallery = VStack(spacing: 24) {
            topRow
            bottomRow
        }
        .padding(28)
        .background(AppSurfaceColors.canvas)

        try await render(
            sheetsGallery.environment(\.colorScheme, .light),
            size: NSSize(width: 980, height: 740),
            destination: output.appendingPathComponent("03-sparse-sheets-gallery.png")
        )
    }

    @MainActor
    func testRenderMultiDriveAndDropUI() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], !outputDir.isEmpty else {
            return
        }
        LanguageManager.shared.language = "zh-Hans"
        let output = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let suiteName = "com.shimoko.AppPorts.MultiDriveRender.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gib: Int64 = 1_073_741_824
        let hanoURL = URL(fileURLWithPath: "/Volumes/hano")
        let ssd2URL = URL(fileURLWithPath: "/Volumes/SSD2-Media")
        let officeURL = URL(fileURLWithPath: "/Volumes/Office-SSD")

        let registry = ExternalDriveRegistry(defaults: defaults)
        let hanoReg = registry.register(url: hanoURL, displayName: "hano", volumeUUID: "HANO-UUID-01", formatHint: "APFS", probeVolume: false)
        let ssd2Reg = registry.register(url: ssd2URL, displayName: "SSD2-Media", volumeUUID: "SSD2-UUID-02", formatHint: "exFAT", probeVolume: false)
        let officeReg = registry.register(url: officeURL, displayName: "Office-SSD", volumeUUID: "OFFC-UUID-03", formatHint: "APFS", probeVolume: false)

        let liveStatuses: [String: ExternalDriveLiveStatus] = [
            hanoReg.id: ExternalDriveLiveStatus(drive: hanoReg, isOnline: true, formatLabel: "APFS", availableBytes: 1_190 * gib, totalBytes: 2_000 * gib, isEncrypted: false),
            ssd2Reg.id: ExternalDriveLiveStatus(drive: ssd2Reg, isOnline: true, formatLabel: "exFAT", availableBytes: 2_150 * gib, totalBytes: 4_000 * gib, isEncrypted: false),
            officeReg.id: ExternalDriveLiveStatus(drive: officeReg, isOnline: false, formatLabel: "APFS", availableBytes: nil, totalBytes: nil, isEncrypted: false)
        ]

        let idleStoreRoot = FileManager.default.temporaryDirectory.appendingPathComponent("MultiDriveRenderIdle-\(UUID())")
        try FileManager.default.createDirectory(at: idleStoreRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: idleStoreRoot) }
        let cleanEjection = DiskEjectionController(
            service: DiskEjectionService(store: ContainerMountStore(fileURL: idleStoreRoot.appendingPathComponent("s.plist"))),
            operationState: AppOperationState(notificationCenter: NotificationCenter())
        )

        let addableCandidates: [ExternalVolumeCatalog.Candidate] = [
            ExternalVolumeCatalog.Candidate(
                deviceIdentifier: "disk7",
                model: "Crucial X9 Pro 2TB",
                totalBytes: 2_000 * gib,
                availableBytes: 1_640 * gib,
                url: URL(fileURLWithPath: "/Volumes/Crucial-X9"),
                isEncrypted: false
            ),
            ExternalVolumeCatalog.Candidate(
                deviceIdentifier: "disk8",
                model: "TimeMachine-Vault",
                totalBytes: 4_000 * gib,
                availableBytes: 2_900 * gib,
                url: URL(fileURLWithPath: "/Volumes/TimeMachine-Vault"),
                isEncrypted: true
            )
        ]

        // 1. Full window render (Light): Sidebar multi-drive switcher + Overview focused on hano (APFS)
        let hanoSpace = StorageSpaceSnapshot(total: 2_000 * gib, available: 1_190 * gib)
        let localSpace = StorageSpaceSnapshot(total: 512 * gib, available: 148 * gib)
        let hanoDrive = OverviewDashboardModel.DriveSnapshot(
            displayPath: hanoURL.path,
            formatBadge: "APFS",
            isOnline: true,
            statusText: "正常在线".localized,
            fileSystem: .apfs,
            space: hanoSpace,
            localSpace: localSpace,
            legacyImageRecord: nil,
            isNetworkShare: false
        )
        let hanoBreakdown = OverviewDashboardModel.makeStorageBreakdown(
            space: hanoSpace,
            appMigrationBytes: 96 * gib,
            apfsVolumeDataBytes: 142 * gib,
            sparseImageDataBytes: 0,
            symlinkDataBytes: 24 * gib,
            appCount: 14
        )
        let hanoCategories: [OverviewDashboardModel.CategorySummary] = [
            OverviewDashboardModel.CategorySummary(
                kind: .apps,
                title: "外置应用".localized,
                badge: nil,
                detail: "已从本机迁往外置存储，桌面启动无感".localized,
                count: 14,
                countText: "14 个",
                sizeText: "96.4 GB",
                compactTarget: nil,
                revealURL: hanoURL,
                items: []
            ),
            OverviewDashboardModel.CategorySummary(
                kind: .apfsVolumes,
                title: "直连数据卷".localized,
                badge: "物理 APFS".localized,
                detail: "微信、Xcode、Docker 等 · 性能无损",
                count: 6,
                countText: "6 项",
                sizeText: "142.0 GB",
                compactTarget: nil,
                revealURL: nil,
                items: []
            ),
            OverviewDashboardModel.CategorySummary(
                kind: .symlinks,
                title: "快捷链接".localized,
                badge: "符号链接".localized,
                detail: "剪辑工程、Ollama 等非沙盒目录映射",
                count: 2,
                countText: "2 项",
                sizeText: "24.0 GB",
                compactTarget: nil,
                revealURL: hanoURL,
                items: []
            )
        ]
        let hanoActiveApps: [OverviewDashboardModel.ActiveExternalApp] = [
            OverviewDashboardModel.ActiveExternalApp(
                pid: 2001, name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode",
                bundlePath: "/Volumes/hano/Applications/Xcode.app", detail: "正在从外置盘运行"
            ),
            OverviewDashboardModel.ActiveExternalApp(
                pid: 2002, name: "Docker", bundleIdentifier: "com.docker.docker",
                bundlePath: "/Applications/Docker.app", detail: "正在使用外置数据卷"
            )
        ]
        let hanoModel = OverviewDashboardModel(isMountPoint: { _ in true }, agentReadyProvider: { true })
        hanoModel.applySyntheticSnapshot(
            drive: hanoDrive,
            categories: hanoCategories,
            totalAppsCount: 14,
            totalDataItemsCount: 8,
            attentionItems: [],
            activeExternalApps: hanoActiveApps,
            storageBreakdown: hanoBreakdown,
            otherDrivesAssetCount: 5,
            otherDriveAttentionIDs: [ssd2Reg.id],
            driveStatusesByID: liveStatuses,
            addablePhysicalDrives: addableCandidates
        )

        let hanoOverview = OverviewDashboardView(
            externalDriveURL: hanoURL,
            externalApps: [],
            onSelectExternalDrive: {},
            onOpenAppsTab: {},
            onOpenSettingsTab: {},
            onRemountLibraryImage: {},
            onRefreshAll: {},
            model: hanoModel,
            diskEjection: cleanEjection,
            driveRegistry: registry,
            skipAutoRefresh: true
        )
        let hanoSidebar = VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                    Text("总览".localized).fontWeight(.semibold)
                    Spacer()
                }
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                ForEach([("square.grid.2x2", "应用迁移"), ("externaldrive.badge.plus", "应用数据"), ("folder.badge.gearshape", "自定义目录")], id: \.1) { icon, title in
                    HStack(spacing: 8) {
                        Image(systemName: icon)
                        Text(title.localized)
                        Spacer()
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                Divider().padding(.vertical, 4)
            }
            SidebarTargetSection(
                directory: hanoURL,
                showsTarget: true,
                onChoose: {},
                onImageReady: { _ in },
                registry: registry,
                diskEjection: cleanEjection,
                initialLiveStatuses: liveStatuses
            )
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack { Text("本机磁盘".localized).fontWeight(.medium); Spacer(); Text("71%").foregroundStyle(.secondary) }
                    Capsule().fill(Color.secondary.opacity(0.15)).frame(height: 5)
                        .overlay(GeometryReader { g in Capsule().fill(Color.accentColor).frame(width: g.size.width * 0.71) }, alignment: .leading)
                    Text("空余 148 GB").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack { Text(verbatim: "hano").fontWeight(.medium); Spacer(); Text("41%").foregroundStyle(.secondary) }
                    Capsule().fill(Color.secondary.opacity(0.15)).frame(height: 5)
                        .overlay(GeometryReader { g in Capsule().fill(Color.accentColor).frame(width: g.size.width * 0.41) }, alignment: .leading)
                    Text("空余 1.19 TB").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
            .padding(.horizontal, 6)
        }
        .padding(12)
        .frame(width: 215)
        .frame(maxHeight: .infinity)
        .background(AppSurfaceColors.opaqueSidebar)

        let fullWindowLight = HStack(spacing: 0) {
            hanoSidebar
            Divider()
            hanoOverview
        }
        .background(AppSurfaceColors.canvas)

        try await render(
            fullWindowLight.environment(\.colorScheme, .light),
            size: NSSize(width: 1060, height: 760),
            destination: output.appendingPathComponent("01-multidrive-overview-hano-light.png")
        )

        // 2. Full window render (Dark): Switched to SSD2-Media (exFAT) with sparsebundle attention
        let ssd2Space = StorageSpaceSnapshot(total: 4_000 * gib, available: 2_150 * gib)
        let ssd2Drive = OverviewDashboardModel.DriveSnapshot(
            displayPath: ssd2URL.path,
            formatBadge: "exFAT",
            isOnline: true,
            statusText: "正常在线".localized,
            fileSystem: .exFAT,
            space: ssd2Space,
            localSpace: localSpace,
            legacyImageRecord: nil,
            isNetworkShare: false
        )
        let ssd2Breakdown = OverviewDashboardModel.makeStorageBreakdown(
            space: ssd2Space,
            appMigrationBytes: 128 * gib,
            apfsVolumeDataBytes: 0,
            sparseImageDataBytes: 186 * gib,
            symlinkDataBytes: 0,
            appCount: 7
        )
        let ssd2ImagePath = "/Volumes/SSD2-Media/AppPorts Volumes/AppPortsPool-1.sparsebundle"
        let ssd2ImageItem = OverviewDashboardModel.SparseImageActionItem(
            id: "managed:\(ssd2ImagePath)",
            displayName: "AppPortsPool-1.sparsebundle",
            imagePath: ssd2ImagePath,
            bandsBytes: 186 * gib,
            virtualCapacityBytes: 200 * gib,
            usedBytesForCeiling: 186 * gib,
            isNearCapacityCeiling: true,
            recommendedExpandedGiB: 512,
            memberCount: 3,
            isEncrypted: false,
            compactTarget: .managedDataImage(imagePath: ssd2ImagePath, poolID: UUID(), volumeUUIDs: ["V1"], isEncrypted: false),
            revealURL: URL(fileURLWithPath: ssd2ImagePath)
        )
        let ssd2Model = OverviewDashboardModel(isMountPoint: { _ in true }, agentReadyProvider: { true })
        ssd2Model.applySyntheticSnapshot(
            drive: ssd2Drive,
            categories: [
                OverviewDashboardModel.CategorySummary(
                    kind: .apps,
                    title: "外置应用".localized,
                    badge: nil,
                    detail: "已从本机迁往外置存储，桌面启动无感".localized,
                    count: 7,
                    countText: "7 个",
                    sizeText: "128.0 GB",
                    compactTarget: nil,
                    revealURL: ssd2URL,
                    items: []
                ),
                OverviewDashboardModel.CategorySummary(
                    kind: .sparseImages,
                    title: "稀疏磁盘映像".localized,
                    badge: "接近上限".localized,
                    detail: "AppPortsPool-1.sparsebundle · 容量接近虚拟上限，建议扩容",
                    count: 3,
                    countText: "3 项",
                    sizeText: "186.0 GB",
                    compactTarget: ssd2ImageItem.compactTarget,
                    sparseImages: [ssd2ImageItem],
                    revealURL: ssd2ImageItem.revealURL,
                    items: []
                )
            ],
            totalAppsCount: 7,
            totalDataItemsCount: 3,
            attentionItems: [
                OverviewDashboardModel.AttentionItem(
                    kind: .sparseCapacityNearLimit,
                    iconName: "arrow.up.left.and.arrow.down.right",
                    title: "稀疏磁盘映像接近容量上限".localized,
                    detail: "AppPortsPool-1.sparsebundle 已占用 93%（186 GB / 200 GB），建议扩大上限避免写入失败",
                    actionTitle: "扩大上限".localized,
                    action: .expandSparseImage(ssd2ImageItem),
                    isActionEnabled: true,
                    isProminent: true
                )
            ],
            storageBreakdown: ssd2Breakdown,
            otherDrivesAssetCount: 10,
            otherDriveAttentionIDs: [],
            driveStatusesByID: liveStatuses,
            addablePhysicalDrives: addableCandidates
        )
        let ssd2Overview = OverviewDashboardView(
            externalDriveURL: ssd2URL,
            externalApps: [],
            onSelectExternalDrive: {},
            onOpenAppsTab: {},
            onOpenSettingsTab: {},
            onRemountLibraryImage: {},
            onRefreshAll: {},
            model: ssd2Model,
            diskEjection: cleanEjection,
            driveRegistry: registry,
            skipAutoRefresh: true
        )
        let ssd2Sidebar = VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                    Text("总览".localized).fontWeight(.semibold)
                    Spacer()
                }
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Divider().padding(.vertical, 4)
            }
            SidebarTargetSection(
                directory: ssd2URL,
                showsTarget: true,
                onChoose: {},
                onImageReady: { _ in },
                registry: registry,
                diskEjection: cleanEjection,
                initialLiveStatuses: liveStatuses
            )
            Spacer(minLength: 8)
        }
        .padding(12)
        .frame(width: 215)
        .frame(maxHeight: .infinity)
        .background(AppSurfaceColors.opaqueSidebar)

        try await render(
            HStack(spacing: 0) { ssd2Sidebar; Divider(); ssd2Overview }.environment(\.colorScheme, .dark),
            size: NSSize(width: 1060, height: 760),
            destination: output.appendingPathComponent("02-multidrive-overview-ssd2-dark.png")
        )

        // 3. Drag & Drop hover overlay on Overview
        let dropOverview = OverviewDashboardView(
            externalDriveURL: hanoURL,
            externalApps: [],
            onSelectExternalDrive: {},
            onOpenAppsTab: {},
            onOpenSettingsTab: {},
            onRemountLibraryImage: {},
            onRefreshAll: {},
            model: hanoModel,
            diskEjection: cleanEjection,
            driveRegistry: registry,
            initialDropTargeted: true,
            skipAutoRefresh: true
        )
        try await render(
            dropOverview.environment(\.colorScheme, .light),
            size: NSSize(width: 860, height: 560),
            destination: output.appendingPathComponent("03-overview-drop-overlay.png")
        )

        // 4. Sheets & Add-Drive Popover Gallery (real SwiftUI components)
        let preloadedOptions: [MigrationTargetDriveOption] = [
            MigrationTargetDriveOption(drive: hanoReg, isOnline: true, formatLabel: "APFS", availableBytes: 1_190 * gib, isEncrypted: false, isCurrentActive: true),
            MigrationTargetDriveOption(drive: ssd2Reg, isOnline: true, formatLabel: "exFAT", availableBytes: 2_150 * gib, isEncrypted: false, isCurrentActive: false),
            MigrationTargetDriveOption(drive: officeReg, isOnline: false, formatLabel: "APFS", availableBytes: nil, isEncrypted: false, isCurrentActive: false)
        ]

        let targetPickerSheet = MigrationTargetDrivePickerSheet(
            title: "选择迁移目标盘".localized,
            subtitle: String(format: "当前有多块外置盘在线，请选择「%@」要迁往的外置存储，确认后将进入安全迁移校验：".localized, "Final Cut Pro"),
            activeDriveURL: hanoURL,
            requireNonEncryptedForVolume: false,
            confirmTitle: "下一步 · 检查并迁移".localized,
            preloadedOptions: preloadedOptions,
            onCancel: {},
            onConfirm: { _ in }
        )

        let folderDropSheet = OverviewDropFolderConfirmationSheet(
            folders: [URL(fileURLWithPath: NSHomeDirectory() + "/Movies/剪辑素材库")],
            rejectedNotice: nil,
            activeDriveURL: hanoURL,
            preloadedOptions: preloadedOptions,
            onCancel: {},
            onConfirm: { _, _ in }
        )

        let styledCard: (AnyView) -> AnyView = { content in
            AnyView(
                content
                    .background(Color(NSColor.windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.10), radius: 12, x: 0, y: 4)
            )
        }

        let multiDriveGallery = HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 20) {
                styledCard(AnyView(targetPickerSheet))
                styledCard(AnyView(hanoOverview.addExternalDrivePopover))
            }
            styledCard(AnyView(folderDropSheet))
        }
        .padding(28)
        .background(AppSurfaceColors.canvas)

        try await render(
            multiDriveGallery.environment(\.colorScheme, .light),
            size: NSSize(width: 1020, height: 640),
            destination: output.appendingPathComponent("04-multidrive-sheets-and-popover.png")
        )
    }

    @MainActor
    func testRenderOverviewAttentionAndInteractiveDetails() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], !outputDir.isEmpty else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT for overview visual review")
        }
        LanguageManager.shared.language = "zh-Hans"
        let output = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let suiteName = "com.shimoko.AppPorts.OverviewPhase12Render.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gib: Int64 = 1_073_741_824
        let hanoURL = URL(fileURLWithPath: "/Volumes/hano")
        let ssd2URL = URL(fileURLWithPath: "/Volumes/SSD2-Media")

        let registry = ExternalDriveRegistry(defaults: defaults)
        let hanoReg = registry.register(url: hanoURL, displayName: "hano", volumeUUID: "HANO-UUID-01", formatHint: "APFS", probeVolume: false)
        let ssd2Reg = registry.register(url: ssd2URL, displayName: "SSD2-Media", volumeUUID: "SSD2-UUID-02", formatHint: "exFAT", probeVolume: false)

        let liveStatuses: [String: ExternalDriveLiveStatus] = [
            hanoReg.id: ExternalDriveLiveStatus(drive: hanoReg, isOnline: true, formatLabel: "APFS", availableBytes: 42 * gib, totalBytes: 1000 * gib, isEncrypted: false),
            ssd2Reg.id: ExternalDriveLiveStatus(drive: ssd2Reg, isOnline: true, formatLabel: "exFAT", availableBytes: 2150 * gib, totalBytes: 4000 * gib, isEncrypted: false)
        ]

        let idleStoreRoot = FileManager.default.temporaryDirectory.appendingPathComponent("OverviewPhase12RenderIdle-\(UUID())")
        try FileManager.default.createDirectory(at: idleStoreRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: idleStoreRoot) }
        let cleanEjection = DiskEjectionController(
            service: DiskEjectionService(store: ContainerMountStore(fileURL: idleStoreRoot.appendingPathComponent("s.plist"))),
            operationState: AppOperationState(notificationCenter: NotificationCenter())
        )

        let space = StorageSpaceSnapshot(total: 1000 * gib, available: 42 * gib)
        let localSpace = StorageSpaceSnapshot(total: 512 * gib, available: 148 * gib)
        let drive = OverviewDashboardModel.DriveSnapshot(
            displayPath: hanoURL.path,
            formatBadge: "APFS",
            isOnline: true,
            statusText: "正常在线".localized,
            fileSystem: .apfs,
            space: space,
            localSpace: localSpace,
            legacyImageRecord: nil,
            isNetworkShare: false
        )
        let breakdown = OverviewDashboardModel.makeStorageBreakdown(
            space: space,
            appMigrationBytes: 118 * gib,
            apfsVolumeDataBytes: 142 * gib,
            sparseImageDataBytes: 0,
            symlinkDataBytes: 24 * gib,
            appCount: 18
        )

        let activeApps: [OverviewDashboardModel.ActiveExternalApp] = [
            OverviewDashboardModel.ActiveExternalApp(pid: 1001, name: "Cursor", bundleIdentifier: nil, bundlePath: "/Volumes/hano/Cursor.app", detail: "正在从外置盘运行"),
            OverviewDashboardModel.ActiveExternalApp(pid: 1002, name: "微信", bundleIdentifier: nil, bundlePath: nil, detail: "使用数据卷 ~/Library/Containers/com.tencent.xinWeChat/Data")
        ]

        let sampleOpID = UUID()
        let sampleDataID = UUID()
        let attentionItems: [OverviewDashboardModel.AttentionItem] = [
            OverviewDashboardModel.AttentionItem(
                kind: .appTransferPending,
                iconName: "arrow.triangle.2.circlepath.circle",
                title: String(format: "有 %d 项应用迁移旧副本待清理".localized, 2),
                detail: String(format: "%@ · 应用已完成切换，旧副本或暂存目录待清理；点击可一键安全清理并释放空间".localized, "Xcode、Docker"),
                actionTitle: "一键清理".localized,
                action: .cleanupAllAppTransfers([sampleOpID]),
                isActionEnabled: true,
                isProminent: true,
                secondaryActionTitle: "查看详情".localized,
                secondaryAction: .openAppTransferRecoverySheet
            ),
            OverviewDashboardModel.AttentionItem(
                kind: .pendingLedger,
                iconName: "exclamationmark.triangle",
                title: String(format: "有 %d 项数据旧副本待清理".localized, 1),
                detail: "数据已安全切换，旧副本尚未清理完；一键清理会先核对一致性，不会强制删除有差异的文件".localized,
                actionTitle: "一键清理".localized,
                action: .cleanupPendingDataTransfers([sampleDataID]),
                isActionEnabled: true,
                isProminent: true,
                secondaryActionTitle: "查看详情".localized,
                secondaryAction: .openPendingRecoverySheet
            ),
            OverviewDashboardModel.AttentionItem(
                kind: .lowExternalSpace,
                iconName: "externaldrive.badge.exclamationmark",
                title: String(format: "外置盘剩余空间较低（仅剩 %@）".localized, "42 GB"),
                detail: "可用空间偏低，可能影响外置应用更新或稀疏映像扩容；建议清理遗留卷、回收映像空间或整理无用文件".localized,
                actionTitle: "在 Finder 中查看".localized,
                action: .revealInFinder(hanoURL),
                isActionEnabled: true,
                isProminent: false
            ),
            OverviewDashboardModel.AttentionItem(
                kind: .updateGuardianNotReady,
                iconName: "shield.slash",
                title: "后台更新守护未就绪".localized,
                detail: "已开启更新守护但当前未检测到后台进程，外置应用自动更新失败时可能无法及时接手".localized,
                actionTitle: "前往设置".localized,
                action: .openSettings,
                isActionEnabled: true,
                isProminent: false
            )
        ]

        let categories: [OverviewDashboardModel.CategorySummary] = [
            OverviewDashboardModel.CategorySummary(
                kind: .apps,
                title: "外置应用".localized,
                badge: nil,
                detail: "已从本机迁往外置存储，桌面启动无感".localized,
                count: 18,
                countText: String(format: "%d 个".localized, 18),
                sizeText: "118 GB",
                compactTarget: nil,
                revealURL: hanoURL,
                items: [
                    OverviewDashboardModel.DetailItem(
                        id: "app-1",
                        title: "Xcode.app",
                        subtitle: "/Volumes/hano/Applications/Xcode.app",
                        status: "已链接".localized,
                        sizeBytes: 42 * gib,
                        iconKind: .app,
                        launchURL: hanoURL.appendingPathComponent("Applications/Xcode.app"),
                        revealURL: hanoURL.appendingPathComponent("Applications/Xcode.app"),
                        copyPath: "/Volumes/hano/Applications/Xcode.app",
                        isOnline: true
                    ),
                    OverviewDashboardModel.DetailItem(
                        id: "app-2",
                        title: "Docker.app",
                        subtitle: "/Volumes/hano/Applications/Docker.app",
                        status: "已链接".localized,
                        sizeBytes: 14 * gib,
                        iconKind: .app,
                        launchURL: hanoURL.appendingPathComponent("Applications/Docker.app"),
                        revealURL: hanoURL.appendingPathComponent("Applications/Docker.app"),
                        copyPath: "/Volumes/hano/Applications/Docker.app",
                        isOnline: true
                    )
                ],
                overflowCount: 16
            ),
            OverviewDashboardModel.CategorySummary(
                kind: .apfsVolumes,
                title: "直连数据卷".localized,
                badge: "物理 APFS".localized,
                detail: "微信、Docker、Xcode 等 · 性能无损".localized,
                count: 3,
                countText: String(format: "%d 项".localized, 3),
                sizeText: "142 GB",
                compactTarget: nil,
                revealURL: nil,
                items: [
                    OverviewDashboardModel.DetailItem(
                        id: "vol-1",
                        title: "微信 · Data",
                        subtitle: "~/Library/Containers/com.tencent.xinWeChat/Data",
                        status: "在线".localized,
                        sizeBytes: 68 * gib,
                        volumeUUID: "VOL-1",
                        iconKind: .volume,
                        revealURL: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Containers/com.tencent.xinWeChat/Data"),
                        isOnline: true
                    ),
                    OverviewDashboardModel.DetailItem(
                        id: "vol-2",
                        title: "Docker · Data",
                        subtitle: "~/Library/Containers/com.docker.docker/Data",
                        status: "在线".localized,
                        sizeBytes: 41 * gib,
                        volumeUUID: "VOL-2",
                        iconKind: .volume,
                        revealURL: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Containers/com.docker.docker/Data"),
                        isOnline: true
                    )
                ]
            ),
            OverviewDashboardModel.CategorySummary(
                kind: .symlinks,
                title: "快捷链接".localized,
                badge: "符号链接".localized,
                detail: "huggingface、.gradle 等非沙盒目录映射".localized,
                count: 2,
                countText: String(format: "%d 项".localized, 2),
                sizeText: "24 GB",
                compactTarget: nil,
                revealURL: hanoURL,
                items: [
                    OverviewDashboardModel.DetailItem(
                        id: "sym-1",
                        title: "huggingface",
                        subtitle: "/Volumes/hano/AppPortsData/.cache/huggingface",
                        status: "符号链接".localized,
                        sizeBytes: 17 * gib,
                        iconKind: .symlink,
                        revealURL: hanoURL.appendingPathComponent("AppPortsData/.cache/huggingface"),
                        isOnline: true
                    )
                ]
            ),
            OverviewDashboardModel.CategorySummary(
                kind: .retainedBackups,
                title: "历史旧副本".localized,
                badge: "当前未使用".localized,
                detail: "当前正在使用的应用和数据不依赖这些旧副本，确认一切正常后可一键清理或在访达中放心删除以释放空间".localized,
                count: 1,
                countText: String(format: "%d 项".localized, 1),
                sizeText: nil,
                compactTarget: nil,
                revealURL: nil,
                items: [],
                overflowCount: 0,
                retainedCleanupOperationIDs: [UUID()]
            )
        ]

        let model = OverviewDashboardModel(defaults: defaults)
        model.applySyntheticSnapshot(
            drive: drive,
            categories: categories,
            totalAppsCount: 18,
            totalDataItemsCount: 5,
            attentionItems: attentionItems,
            activeExternalApps: activeApps,
            storageBreakdown: breakdown,
            otherDrivesAssetCount: 4,
            otherDriveAttentionIDs: [ssd2Reg.id],
            driveStatusesByID: liveStatuses,
            benchmarkResultsByTarget: [
                hanoURL.path: ExternalDriveSpeedBenchmark.Result(
                    writeBytesPerSecond: 1_850_000_000,
                    readBytesPerSecond: 2_320_000_000,
                    sampleBytes: 64 * 1024 * 1024,
                    measuredAt: Date()
                )
            ]
        )

        let view = OverviewDashboardView(
            externalDriveURL: hanoURL,
            externalApps: [],
            onSelectExternalDrive: {},
            onOpenAppsTab: {},
            onOpenSettingsTab: {},
            onRemountLibraryImage: {},
            onRefreshAll: {},
            model: model,
            diskEjection: cleanEjection,
            driveRegistry: registry,
            skipAutoRefresh: true,
            hidePermissionReminder: true,
            forcedExpandedCategories: [.apps, .apfsVolumes, .symlinks]
        )

        try await render(
            view.environment(\.colorScheme, .light),
            size: NSSize(width: 860, height: 1280),
            destination: output.appendingPathComponent("overview-final-light.png")
        )
        try await render(
            view.environment(\.colorScheme, .dark),
            size: NSSize(width: 860, height: 1280),
            destination: output.appendingPathComponent("overview-final-dark.png")
        )
    }

    @MainActor
    func testRenderOverviewEncryptedAPFSUnlockAttention() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], !outputDir.isEmpty else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT for encrypted APFS unlock visual review")
        }
        let output = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let originalLanguage = LanguageManager.shared.language
        LanguageManager.shared.language = "zh-Hans"
        defer { LanguageManager.shared.language = originalLanguage }

        let gib: Int64 = 1_073_741_824
        let ssdURL = URL(fileURLWithPath: "/Volumes/DATA")
        let rec1 = ContainerMountRecord(
            appName: "WeChat.app", bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: "/Users/demo/Library/Containers/com.tencent.xinWeChat",
            volumeUUID: "ENC-APFS-001", volumeName: "AppPorts-WeChat-Containers",
            externalRootPath: ssdURL.path, isEncrypted: true
        )
        let rec2 = ContainerMountRecord(
            appName: "WeChat.app", bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: DataDirType.groupContainers.rawValue,
            mountPointPath: "/Users/demo/Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat",
            volumeUUID: "ENC-APFS-002", volumeName: "AppPorts-WeChat-Group",
            externalRootPath: ssdURL.path, isEncrypted: true
        )
        let drive = OverviewDashboardModel.DriveSnapshot(
            displayPath: ssdURL.path,
            formatBadge: "APFS",
            isOnline: true,
            statusText: "外置盘在线",
            fileSystem: .apfs,
            space: StorageSpaceSnapshot(total: 1_000 * gib, available: 620 * gib),
            localSpace: StorageSpaceSnapshot(total: 512 * gib, available: 185 * gib),
            legacyImageRecord: nil,
            isNetworkShare: false
        )
        let attention = [
            OverviewDashboardModel.AttentionItem(
                kind: .apfsPassphraseRequired,
                iconName: "lock.shield",
                title: "%d 个加密数据卷需要输入密码解锁".localizedFormat(2),
                detail: String(
                    format: "%@ · 未能从本机钥匙串自动解锁，输入一次密码后将重新记住并自动挂载".localized,
                    "WeChat"
                ),
                actionTitle: "输入密码解锁".localized,
                action: .unlockAPFSVolumes([rec1, rec2]),
                isActionEnabled: true,
                isProminent: true
            )
        ]
        let volumeCategory = OverviewDashboardModel.CategorySummary(
            kind: .apfsVolumes,
            title: "APFS 数据卷".localized,
            badge: "加密",
            detail: "2 个数据卷 · 等待解锁",
            count: 2,
            countText: "2 项",
            sizeText: "20.35 GB",
            compactTarget: nil,
            revealURL: ssdURL,
            items: [
                .init(id: "v1", title: "WeChat · com.tencent.xinWeChat", subtitle: "~/Library/Containers/com.tencent.xinWeChat", status: "等待解锁"),
                .init(id: "v2", title: "WeChat · Group Containers", subtitle: "~/Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat", status: "等待解锁")
            ]
        )
        let idleRoot = FileManager.default.temporaryDirectory.appendingPathComponent("APFSUnlockRender-\(UUID())")
        try FileManager.default.createDirectory(at: idleRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: idleRoot) }
        let ejection = DiskEjectionController(
            service: DiskEjectionService(store: ContainerMountStore(fileURL: idleRoot.appendingPathComponent("s.plist"))),
            operationState: AppOperationState(notificationCenter: NotificationCenter())
        )
        let model = OverviewDashboardModel(isMountPoint: { _ in false }, agentReadyProvider: { true })
        model.applySyntheticSnapshot(
            drive: drive,
            categories: [volumeCategory],
            totalAppsCount: 8,
            totalDataItemsCount: 2,
            attentionItems: attention
        )
        let view = OverviewDashboardView(
            externalDriveURL: ssdURL,
            externalApps: [],
            onSelectExternalDrive: {},
            onOpenAppsTab: {},
            onOpenSettingsTab: {},
            onRemountLibraryImage: {},
            onRefreshAll: {},
            model: model,
            diskEjection: ejection,
            skipAutoRefresh: true,
            hidePermissionReminder: true
        )
        try await render(
            view.environment(\.colorScheme, .light),
            size: NSSize(width: 820, height: 640),
            destination: output.appendingPathComponent("overview-apfs-unlock-light.png")
        )
        try await render(
            view.environment(\.colorScheme, .dark),
            size: NSSize(width: 820, height: 640),
            destination: output.appendingPathComponent("overview-apfs-unlock-dark.png")
        )
    }
}
