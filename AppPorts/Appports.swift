//
//  AppPorts.swift
//  AppPorts
//
//  Created by shimoko.com on 2025/11/19.
//

import SwiftUI
import Combine

// MARK: - 应用入口

/// AppPorts 应用的主入口点
///
/// 负责应用的初始化和主窗口配置。主要功能：
/// - 🚀 应用启动时记录系统诊断信息
/// - 🌐 全局语言管理（20+ 语言支持）
/// - 📝 自定义菜单栏（关于、语言、日志）
/// - 👋 首次启动欢迎界面
///
/// ## 应用流程
/// 1. 启动 -> 记录系统信息
/// 2. 显示欢迎界面（首次启动）
/// 3. 用户确认权限 -> 进入主界面
///
/// - Note: 使用 `@main` 标记为 SwiftUI 应用的入口点
/// App 生命周期代理
@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    lazy var aboutWindowController = AboutWindowController.shared
    fileprivate static weak var mainWindow: NSWindow?
    private var offlineDriveObserver: NSObjectProtocol?

    func applicationWillFinishLaunching(_ notification: Notification) {
        BackingEngineWiring.registerRuntimeDefaults()
        MainWindowAppearance.applyStoredAppearanceIfNeeded()
        AppIconManager.shared.applyStoredIconIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    static func bringMainWindowToFront() {
        guard let window = mainWindow else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let window = Self.mainWindow else { return true }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        var collected: [URL] = []
        var seen = Set<String>()
        for url in urls {
            for fileURL in FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: url) {
                let path = DiskEjectionController.standardizedPath(fileURL.path)
                if seen.insert(path).inserted {
                    collected.append(fileURL)
                }
            }
        }
        guard !collected.isEmpty else { return }
        FinderMigrationServiceProvider.enqueueIncomingFileURLs(collected, source: "finder-sync")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppLogger.shared.logContext("应用收到退出请求", details: [
            ("update_allows_termination", String(AppUpdateController.shared.allowsTermination)),
            ("busy", String(AppOperationState.shared.isBusy))
        ])
        return Self.resolveTermination(
            sender: sender,
            allowsUpdateTermination: AppUpdateController.shared.allowsTermination,
            isOperationBusy: AppOperationState.shared.isBusy,
            agentSync: AppLibraryAgentSync.shared,
            onAgentSyncTimeout: {
                AppUpdateController.shared.cancelInstallationForTerminationRefusal()
                sender.reply(toApplicationShouldTerminate: false)
                AppLogger.shared.log("退出等待后台挂载配置超时，配置继续同步，本次取消退出", level: "WARN")
                let alert = NSAlert()
                alert.messageText = "还有任务尚未结束".localized
                alert.informativeText = "其他程序正在处理磁盘，请稍后重试。".localized
                alert.addButton(withTitle: "返回".localized)
                sender.activate(ignoringOtherApps: true)
                alert.runModal()
            },
            recheckTermination: { [weak self] in
                guard let self else {
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                switch self.applicationShouldTerminate(sender) {
                case .terminateNow: sender.reply(toApplicationShouldTerminate: true)
                case .terminateCancel: sender.reply(toApplicationShouldTerminate: false)
                case .terminateLater: break
                @unknown default: sender.reply(toApplicationShouldTerminate: false)
                }
            },
            fallback: {
                AppUpdateController.shared.cancelInstallationForTerminationRefusal()
                if AppOperationState.shared.isBusy {
                    let alert = NSAlert()
                    alert.messageText = "还有任务尚未结束".localized
                    alert.informativeText = "请先等待任务完成，或在任务列表中取消任务并等待安全收尾，再退出 AppPorts。暂停和等待中的任务也需要先结束。".localized
                    alert.addButton(withTitle: "查看任务".localized)
                    alert.addButton(withTitle: "返回".localized)
                    sender.activate(ignoringOtherApps: true)
                    Self.mainWindow?.makeKeyAndOrderFront(nil)
                    if alert.runModal() == .alertFirstButtonReturn {
                        MigrationTaskCenter.shared.detailID = nil
                        MigrationTaskCenter.shared.showsList = true
                    }
                    return .terminateCancel
                }
                if AppUpdateController.shared.finishBeforeTerminating({
                    sender.reply(toApplicationShouldTerminate: !AppOperationState.shared.isBusy)
                }) { return .terminateLater }
                return AppOperationState.shared.finishBeforeTerminating {
                    sender.reply(toApplicationShouldTerminate: true)
                } ? .terminateLater : .terminateNow
            }
        )
    }

    static func resolveTermination(
        sender: NSApplication,
        allowsUpdateTermination: Bool,
        isOperationBusy: Bool,
        agentSync: AppLibraryAgentSync,
        onAgentSyncTimeout: @escaping @MainActor () -> Void,
        recheckTermination: @escaping @MainActor () -> Void,
        fallback: @MainActor () -> NSApplication.TerminateReply
    ) -> NSApplication.TerminateReply {
        if allowsUpdateTermination { return .terminateNow }
        if !isOperationBusy {
            if agentSync.finishBeforeTerminating({ completed in
                guard completed else {
                    onAgentSyncTimeout()
                    return
                }
                recheckTermination()
            }) { return .terminateLater }
        }
        return fallback()
    }

    func applicationWillTerminate(_ notification: Notification) {
        MigrationTaskCenter.shared.releaseSleepAssertionForExit()
        MigrationTaskCenter.shared.saveHistoryForExit()
        AppLogger.shared.flush()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MigrationNotificationService.shared.configureDelegate()
        MigrationNotificationService.shared.refreshAuthorizationStatus()
        OfflineLaunchReconnectMonitor.shared.start()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            NSApp.servicesProvider = FinderMigrationServiceProvider.shared
            NSUpdateDynamicServices()
            if let coldStartRecord = OfflineLaunchStore.shared.consumeLatestOpenRequest() {
                PendingOfflineDriveFocusStore.shared.enqueue(coldStartRecord)
            }
            offlineDriveObserver = DistributedNotificationCenter.default().addObserver(
                forName: OfflineLaunchStore.openAppPortsNotificationName,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    NSApp.activate(ignoringOtherApps: true)
                    AppDelegate.bringMainWindowToFront()
                    if let record = OfflineLaunchStore.shared.consumeLatestOpenRequest() {
                        PendingOfflineDriveFocusStore.shared.enqueue(record)
                    }
                    NotificationCenter.default.post(name: .appPortsOpenOverviewForDrive, object: nil)
                }
            }
        }
        AppUpdateInstaller.acknowledgeLaunch()
        ShipItTaskObserver.shared.start()
        AppLibraryAgentSync.shared.selectionDidChange()
        // 应用可能被移动过：校准登录代理指向的程序，免得它指向一个已经不存在的路径。
        Task.detached(priority: .utility) {
            do { try await AutoResignInstaller.refreshInstalledScriptIfNeeded() }
            catch {
                AppLogger.shared.logError(
                    "更新开机重签设置失败",
                    error: error,
                    errorCode: "AUTO-RESIGN-POLICY-FAILED"
                )
            }
        }
    }
}

private struct AppMoverRootView: View {
    @ObservedObject private var languageManager = LanguageManager.shared
    @State private var welcomeMode = WelcomeLaunchPolicy.presentationMode()
    @AppStorage(MainWindowAppearance.defaultsKey) private var appAppearance = "system"

    var body: some View {
        let initialSize = MainWindowAppearance.initialContentSize(on: NSScreen.main)
        Group {
            if let welcomeMode {
                WelcomeView(mode: welcomeMode) {
                    self.welcomeMode = nil
                }
            } else {
                ContentView()
                    .id(languageManager.language)
            }
        }
        .environment(\.locale, languageManager.locale)
        .environment(\.layoutDirection, languageManager.layoutDirection)
        .frame(idealWidth: initialSize.width, idealHeight: initialSize.height)
        .background(MainWindowAppearance(appearance: appAppearance))
    }
}

private struct AppMoverCommands: Commands {
    let appDelegate: AppDelegate
    @ObservedObject var operationState: AppOperationState
    @ObservedObject var logMenuState: LogMenuState
    @AppStorage("LogEnabled") private var loggingEnabled = true
    @AppStorage("MaxLogSizeBytes") private var maximumLogSize = Int(AppLogger.defaultMaxLogSizeBytes)

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        // 原有的关于菜单
        CommandGroup(replacing: .appInfo) {
            Button("关于 AppPorts...".localized) {
                appDelegate.aboutWindowController.present()
            }
        }

        CommandMenu("语言".localized) {
            Group {
                Button(AppLanguageCatalog.systemOptionTitle) { languageManager.language = "system" }
                    .keyboardShortcut("0", modifiers: [.command, .option])

                Divider()

                ForEach(AppLanguageCatalog.primaryLanguages) { option in
                    if let shortcut = option.keyboardShortcut {
                        Button(option.menuTitle) { languageManager.language = option.code }
                            .keyboardShortcut(shortcut, modifiers: [.command, .option])
                    } else {
                        Button(option.menuTitle) { languageManager.language = option.code }
                    }
                }

                Divider()
                Text(AppLanguageCatalog.aiSectionTitle)
                    .font(.caption)
                    .foregroundColor(.secondary)

                ForEach(AppLanguageCatalog.aiTranslatedLanguages) { option in
                    Button(option.menuTitle) { languageManager.language = option.code }
                }
            }
            .disabled(operationState.isBusy)
        }

        // 日志管理菜单
        CommandMenu("日志".localized) {
            Button("在 Finder 中查看日志".localized) {
                AppLogger.shared.openLogInFinder()
            }
            .keyboardShortcut("L", modifiers: [.command, .shift])

            Button("导出诊断包（菜单）".localized) {
                AppLogger.shared.exportDiagnosticPackageInteractively()
            }

            Button("查找脱敏代号（菜单）".localized) {
                DiagnosticTokenLookupDialog.present(mapStore: AppLogger.shared.diagnosticRedactionMapStore)
            }

            Button("设置日志位置...".localized) {
                let panel = NSOpenPanel()
                panel.prompt = "选择日志保存位置".localized
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url {
                    let logFile = url.appendingPathComponent("AppPorts_Log.txt")
                    AppLogger.shared.setLogPath(logFile)
                    logMenuState.refresh()
                }
            }

            Button("恢复默认日志位置".localized) {
                AppLogger.shared.resetLogPathToDefault()
                logMenuState.refresh()
            }
            .disabled(!logMenuState.isCustomPath)

            Divider()

            // 日志开关
            Toggle("启用日志记录".localized, isOn: Binding(
                get: { loggingEnabled },
                set: { AppLogger.shared.isLoggingEnabled = $0 }
            ))

            // 日志大小设置
            Picker("最大日志大小".localized, selection: Binding(
                get: { maximumLogSize },
                set: { AppLogger.shared.maxLogSize = Int64($0) }
            )) {
                ForEach(AppLogger.selectableLogSizeMBOptions, id: \.self) { megabytes in
                    Text(verbatim: "\(megabytes) MB").tag(megabytes * 1024 * 1024)
                }
                Divider()
                Text("不限".localized).tag(Int(AppLogger.unlimitedMaxLogSizeBytes))
            }

            Divider()

            Text(String(format: "当前大小: %@".localized, logMenuState.size))
                .font(.caption)

            Button("清空日志".localized) {
                AppLogger.shared.confirmAndClearLog {
                    logMenuState.refresh()
                }
            }
        }

        // 赞助菜单
        CommandMenu("赞助".localized) {
            Button("赞助 AppPorts".localized) {
                NSWorkspace.shared.open(DocumentationLink.url(page: "sponsor"))
            }
        }

        // 帮助菜单 — 添加文档入口
        CommandGroup(after: .help) {
            Button("用户文档".localized) {
                NSWorkspace.shared.open(DocumentationLink.homeURL())
            }
        }
    }

    private var languageManager: LanguageManager { LanguageManager.shared }
}

@available(macOS 13.0, *)
struct AppMoverSingleWindowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var logMenuState = LogMenuState()

    init() {
        AppMoverApp.bootstrapProcess()
    }

    var body: some Scene {
        Window("AppPorts", id: "main") {
            AppMoverRootView()
        }
        .windowStyle(HiddenTitleBarWindowStyle())
        .handlesExternalEvents(matching: Set(["*"]))
        .commands {
            AppMoverCommands(
                appDelegate: appDelegate,
                operationState: AppOperationState.shared,
                logMenuState: logMenuState
            )
        }
    }
}

struct AppMoverApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var logMenuState = LogMenuState()

    static func bootstrapProcess() {
        do { try WriterAdmission.registerCurrentWriter() }
        catch {
            AppLogger.shared.logError("当前 AppPorts 未取得写入资格", error: error,
                errorCode: "WRITER-ADMISSION-FAILED")
        }
        // 以后台挂载代理身份启动时不创建任何窗口，重挂载完成后直接退出。
        if ContainerMountAgentInstaller.isRunningAsAgent {
            ContainerMountAgentInstaller.runAgentAndExit()
        }
        // 应用启动时记录系统诊断信息
        AppLogger.shared.logLaunchSession()
    }

    init() {
        Self.bootstrapProcess()
    }

    var body: some Scene {
        WindowGroup {
            AppMoverRootView()
        }
        .windowStyle(HiddenTitleBarWindowStyle())
        .handlesExternalEvents(matching: Set(["*"]))
        .commands {
            AppMoverCommands(
                appDelegate: appDelegate,
                operationState: AppOperationState.shared,
                logMenuState: logMenuState
            )
        }
    }
}

struct MainWindowAppearance: NSViewRepresentable {
    static let defaultsKey = "appAppearance"
    static let scrollBarsDefaultsKey = "AppleShowScrollBars"

    static func overlayScrollBarOverride(for currentValue: String?) -> String? {
        guard currentValue == nil || currentValue == "Automatic" else { return nil }
        return "WhenScrolling"
    }

    /// 外接鼠标且系统滚动条为默认自动模式时，仅在当前进程内存域启用悬浮细滚动条，
    /// 避免白色圆角卡片边缘出现常驻粗灰轨道；若用户在系统设置中明确选择“始终显示”，则尊重系统设置。
    static func applyOverlayScrollbarsIfAutomatic(
        defaults: UserDefaults = .standard,
        targetVolatileDomain: String = UserDefaults.argumentDomain,
        appliesInTests: Bool = false
    ) {
        guard appliesInTests || !isRunningTests else { return }
        guard let overrideValue = overlayScrollBarOverride(
            for: defaults.string(forKey: scrollBarsDefaultsKey)
        ) else { return }
        var domain = defaults.volatileDomain(forName: targetVolatileDomain)
        domain[scrollBarsDefaultsKey] = overrideValue
        defaults.setVolatileDomain(domain, forName: targetVolatileDomain)
    }

    var appearance = "system"
    var appliesAppearanceInTests = false

    static func initialContentSize(on screen: NSScreen?) -> NSSize {
        let availableSize = screen?.visibleFrame.size
        return NSSize(
            width: min(1200, availableSize?.width ?? 1200),
            height: min(780, availableSize?.height ?? 780)
        )
    }

    static func nsAppearance(for rawValue: String?) -> NSAppearance? {
        switch rawValue {
        case "light": return NSAppearance(named: .aqua)
        case "dark": return NSAppearance(named: .darkAqua)
        default: return nil
        }
    }

    private static var isRunningTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
            || NSClassFromString("XCTest.XCTestCase") != nil
    }

    @MainActor
    static func apply(_ rawValue: String?, to application: NSApplication? = nil, window: NSWindow? = nil) {
        let targetApplication = application ?? .shared
        let target = nsAppearance(for: rawValue)
        if targetApplication.appearance?.name != target?.name {
            targetApplication.appearance = target
        }
        if let window, window.appearance != nil {
            window.appearance = nil
        }
    }

    @MainActor
    static func applyStoredAppearanceIfNeeded(
        defaults: UserDefaults = .standard,
        to application: NSApplication? = nil
    ) {
        guard !isRunningTests else { return }
        apply(defaults.string(forKey: defaultsKey), to: application)
    }

    func makeNSView(context: Context) -> WindowView {
        WindowView(appearance: appearance, appliesAppearanceInTests: appliesAppearanceInTests)
    }

    func updateNSView(_ nsView: WindowView, context: Context) {
        nsView.appearanceMode = appearance
        nsView.appliesAppearanceInTests = appliesAppearanceInTests
        nsView.syncAppearanceIfNeeded()
    }

    final class WindowView: NSView {
        var appearanceMode: String
        var appliesAppearanceInTests: Bool

        init(appearance: String = "system", appliesAppearanceInTests: Bool = false) {
            self.appearanceMode = appearance
            self.appliesAppearanceInTests = appliesAppearanceInTests
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        func syncAppearanceIfNeeded() {
            guard appliesAppearanceInTests || !MainWindowAppearance.isRunningTests else { return }
            MainWindowAppearance.apply(appearanceMode, to: .shared, window: window)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.toolbar = nil
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            // Content controls, including text fields, must receive the complete
            // mouse drag so users can select text without moving the window.
            window.isMovableByWindowBackground = false
            if !MainWindowAppearance.isRunningTests,
               let existing = AppDelegate.mainWindow,
               existing !== window {
                window.orderOut(nil)
                DispatchQueue.main.async {
                    window.close()
                    AppDelegate.bringMainWindowToFront()
                }
                return
            }
            let isInitialWindow = AppDelegate.mainWindow !== window
            AppDelegate.mainWindow = window
            if isInitialWindow, !window.styleMask.contains(.fullScreen) {
                window.setContentSize(MainWindowAppearance.initialContentSize(on: window.screen ?? NSScreen.main))
            }
            syncAppearanceIfNeeded()
            // Preserve the hosting view and its in-memory state when clicking ×.
            if let closeButton = window.standardWindowButton(.closeButton) {
                closeButton.target = self
                closeButton.action = #selector(hideMainWindow)
            }
        }

        @objc private func hideMainWindow() {
            window?.orderOut(nil)
        }
    }
}

/// Commands 的标签不会安装普通视图生命周期，在应用层持有菜单观察者。
@MainActor
private final class LogMenuState: ObservableObject {
    @Published private(set) var size = AppLogger.shared.getLogSizeString()
    @Published private(set) var isCustomPath = AppLogger.shared.isUsingCustomLogPath
    private var menuObserver: AnyCancellable?

    init() {
        menuObserver = NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        size = AppLogger.shared.getLogSizeString()
        isCustomPath = AppLogger.shared.isUsingCustomLogPath
    }
}
