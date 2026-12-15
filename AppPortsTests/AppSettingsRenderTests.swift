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
}
