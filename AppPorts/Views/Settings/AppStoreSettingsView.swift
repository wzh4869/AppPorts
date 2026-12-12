import SwiftUI

/// Preferences share the main window's content area and persistent app state.
@MainActor
struct AppStoreSettingsView: View {
    enum SettingsTab: String, CaseIterable, Identifiable {
        case general
        case migration
        case logsAndAbout

        var id: String { rawValue }

        var localizedTitle: String {
            switch self {
            case .general: return "常规与准备".localized
            case .migration: return "迁移与存储".localized
            case .logsAndAbout: return "日志与关于".localized
            }
        }

        var shortcutKey: KeyEquivalent {
            switch self {
            case .general: return "1"
            case .migration: return "2"
            case .logsAndAbout: return "3"
            }
        }

        var shortcutLabel: String {
            switch self {
            case .general: return "⌘1"
            case .migration: return "⌘2"
            case .logsAndAbout: return "⌘3"
            }
        }
    }

    @AppStorage(MigrationTaskHistoryStore.clearCompletedOnExitKey) var clearCompletedTasksOnExit = true
    @AppStorage(MigrationNotificationService.enabledDefaultsKey) var migrationNotificationsEnabled = true
    @AppStorage("allowAppStoreMigration") var allowAppStoreMigration = false
    @AppStorage("allowIOSAppMigration") var allowIOSAppMigration = false
    @AppStorage("LogEnabled") var isLoggingEnabled = true
    @AppStorage("MaxLogSizeBytes") var maxLogSize = Int(AppLogger.defaultMaxLogSizeBytes)
    @AppStorage(AutoResignInstaller.policyErrorDefaultsKey) var autoResignPolicyError = ""
    @AppStorage(MigrationPreferences.defaultLaunchPageKey) var defaultLaunchPageRaw = MigrationPreferences.LaunchPagePreference.overview.rawValue
    @AppStorage(MigrationPreferences.classicDataMigrationKey) var classicDataMigrationEnabled = false
    @AppStorage(BackgroundAgentPreferences.diskMaintenanceKey) var diskMaintenanceEnabled = true
    @AppStorage(BackgroundAgentPreferences.updateGuardianKey) var updateGuardianEnabled = true
    @AppStorage(LaunchReadinessChecker.externalDrivePathKey) var externalDrivePath = ""
    @State var selectedTab: SettingsTab
    @State var hasOpenedMigration: Bool
    @State var hasOpenedLogsAndAbout: Bool
    @State var isRetryingAutoResignCleanup = false
    @State var showClassicModeAcknowledgement = false
    @State var classicModeAcknowledged = false
    @State var logSizeText = ""
    @State var logDirectoryPath = AppLogger.shared.logFileURL.deletingLastPathComponent().path
    @State var isUsingCustomLogPath = AppLogger.shared.isUsingCustomLogPath
    @State var logSizeRefreshTask: Task<Void, Never>?
    @StateObject var readiness: ReadinessCheckModel
    @ObservedObject var operationState = AppOperationState.shared
    @ObservedObject var permissionReadiness = PermissionReadiness.shared
    @ObservedObject var notifications = MigrationNotificationService.shared
    @ObservedObject var agentSync: AppLibraryAgentSync
    @ObservedObject var appStoreInstall: AppStoreExternalInstallSettings
    let canOpenSearchExclusion: Bool
    let onOpenSearchExclusion: (() -> Void)?

    init(
        agentSync: AppLibraryAgentSync? = nil,
        readiness: ReadinessCheckModel? = nil,
        appStoreInstall: AppStoreExternalInstallSettings? = nil,
        canOpenSearchExclusion: Bool = false,
        onOpenSearchExclusion: (() -> Void)? = nil,
        initialTab: SettingsTab = .general
    ) {
        self.agentSync = agentSync ?? .shared
        self.appStoreInstall = appStoreInstall ?? .shared
        self.canOpenSearchExclusion = canOpenSearchExclusion
        self.onOpenSearchExclusion = onOpenSearchExclusion
        _selectedTab = State(initialValue: initialTab)
        _hasOpenedMigration = State(initialValue: initialTab == .migration)
        _hasOpenedLogsAndAbout = State(initialValue: initialTab == .logsAndAbout)
        _readiness = StateObject(wrappedValue: readiness ?? ReadinessCheckModel())
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
                .padding(.leading, AppMetrics.pageLeadingInset)
                .padding(.trailing, AppMetrics.pageTrailingInset)
                .padding(.top, AppMetrics.toolbarTopPadding)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    Divider().opacity(0.45)
                }

            ZStack(alignment: .topLeading) {
                tabScrollPage {
                    readinessSection
                    launchPageSection
                    glassThemeSection
                    appIconSection
                    backgroundAgentsSection
                    taskCenterSection
                    searchExclusionSection
                }
                .modifier(AppPageVisibility(isActive: selectedTab == .general))

                if selectedTab == .migration || hasOpenedMigration {
                    tabScrollPage {
                        migrationSection
                        externalDirectoryNamingSection
                        classicModeSection
                    }
                    .modifier(AppPageVisibility(isActive: selectedTab == .migration))
                }

                if selectedTab == .logsAndAbout || hasOpenedLogsAndAbout {
                    tabScrollPage(showsFooterNote: false) {
                        UpdateSettingsSection(isEmbedded: true)
                        logsSection
                    }
                    .modifier(AppPageVisibility(isActive: selectedTab == .logsAndAbout))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(AppSettingsStyle.bodyFont)
        .controlSize(AppSettingsStyle.controlSize)
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppThemedCanvasBackground())
        .sheet(isPresented: $showClassicModeAcknowledgement) { classicModeAcknowledgementSheet }
        .modifier(AppUpdatePresentationDismissal {
            showClassicModeAcknowledgement = false
        })
        .onAppear {
            if AppMigrationService.isMASExternalInstallSupported {
                allowAppStoreMigration = true
                allowIOSAppMigration = true
            }
            refreshAppStoreInstall()
            refreshLogSettingsState()
            notifications.refreshAuthorizationStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAppStoreInstall()
            refreshLogSettingsState()
            notifications.refreshAuthorizationStatus()
        }
        .onChange(of: migrationNotificationsEnabled) { enabled in
            guard enabled else { return }
            Task { _ = await notifications.requestAuthorizationIfNeeded() }
        }
        .onChange(of: selectedTab) { tab in
            if tab == .migration { hasOpenedMigration = true }
            if tab == .logsAndAbout { hasOpenedLogsAndAbout = true }
        }
        .onChange(of: externalDrivePath) { _ in refreshAppStoreInstall() }
        .onChange(of: diskMaintenanceEnabled) { _ in agentSync.selectionDidChange() }
        .onChange(of: updateGuardianEnabled) { _ in agentSync.selectionDidChange() }
        .onDisappear {
            logSizeRefreshTask?.cancel()
            logSizeRefreshTask = nil
        }
    }

    private var tabBar: some View {
        HStack {
            AppLiquidGlassGroup(spacing: 8) {
                AppSegmentedPillPicker(
                    options: SettingsTab.allCases.map { tab in
                        AppSegmentedPillOption(
                            value: tab,
                            title: tab.localizedTitle,
                            attentionLevel: tab == .general ? permissionReadiness.level : nil,
                            shortcutKey: tab.shortcutKey,
                            shortcutLabel: tab.shortcutLabel
                        )
                    },
                    selection: $selectedTab
                )
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: AppSettingsStyle.maxContentWidth, alignment: .leading)
    }

    private func tabScrollPage<Content: View>(
        showsFooterNote: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSettingsStyle.groupSpacing) {
                content()
                if showsFooterNote {
                    footerNote
                }
            }
            .frame(maxWidth: AppSettingsStyle.maxContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.leading, 10)
            .padding(.trailing, 16)
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
    }

    private var footerNote: some View {
        Text("部分列表显示设置更改后，刷新对应列表即可生效".localized)
            .font(AppSettingsStyle.secondaryFont)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.top, 2)
    }

    private var readinessSection: some View {
        AppSettingsGroup(title: "准备情况".localized, headerAccessory: {
            PermissionCheckButton(level: permissionReadiness.level, attentionText: permissionReadiness.attentionText) {
                readiness.refresh()
                refreshAppStoreInstall()
            }
            .disabled(readiness.isChecking)
        }) {
            ReadinessCheckView(refreshPlacement: .hidden, isEmbedded: true, model: readiness)
        }
    }

    private var launchPageSection: some View {
        AppSettingsGroup(title: "启动设置".localized) {
            AppSettingsRow(
                title: "启动时默认页面".localized,
                detail: "每次打开 AppPorts 时自动进入的页面".localized
            ) {
                Picker(
                    "启动时默认页面".localized,
                    selection: Binding(
                        get: { MigrationPreferences.LaunchPagePreference(rawValue: defaultLaunchPageRaw) ?? .overview },
                        set: { defaultLaunchPageRaw = $0.rawValue }
                    )
                ) {
                    ForEach(MigrationPreferences.LaunchPagePreference.allCases) { page in
                        Text(page.localizedTitle).tag(page)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 180)
            }
        }
    }

    private var glassThemeSection: some View {
        AppGlassThemeSettingsSection()
    }

    private var appIconSection: some View {
        AppIconSettingsSection()
    }

    var externalDirectoryNamingSection: some View {
        ExternalDirectoryNamingSettingsView(externalDrivePath: externalDrivePath)
    }

    private var taskCenterSection: some View {
        AppSettingsGroup(title: "任务中心".localized) {
            AppSettingsToggle(
                title: "迁移结果系统通知".localized,
                detail: "迁移完成或遇到异常需要处理时，通过 macOS 系统通知提醒你。".localized,
                isOn: $migrationNotificationsEnabled
            )
            if migrationNotificationsEnabled, notifications.authorizationStatus == .denied {
                Divider()
                HStack(alignment: .center, spacing: AppSettingsStyle.gap) {
                    Text("系统通知权限未开启，请前往系统设置允许 AppPorts 发送通知。".localized)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("打开系统通知设置".localized) {
                        MigrationNotificationService.openSystemNotificationSettings()
                    }
                    .font(AppSettingsStyle.bodyFont)
                    .fixedSize()
                }
                .font(AppSettingsStyle.secondaryFont)
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
            Divider()
            AppSettingsToggle(
                title: "退出后清理已完成的任务列表".localized,
                detail: "",
                isOn: $clearCompletedTasksOnExit
            )
        }
    }

    private var searchExclusionSection: some View {
        AppSettingsGroup(title: "避免搜索出现重复应用".localized) {
            AppSettingsRow(
                title: "避免搜索出现重复应用".localized,
                detail: canOpenSearchExclusion
                    ? "防止聚焦搜索（Spotlight）同时显示电脑和外置盘里的同一个应用。".localized
                    : "防止聚焦搜索（Spotlight）同时显示电脑和外置盘里的同一个应用。".localized + "\n" + "请先选择外部存储路径".localized
            ) {
                Button("检查".localized) {
                    onOpenSearchExclusion?()
                }
                .disabled(operationState.isBusy || !canOpenSearchExclusion || onOpenSearchExclusion == nil)
            }
        }
    }

    private var backgroundAgentsSection: some View {
        AppSettingsGroup(title: "Background agents".localized) {
            AppSettingsToggle(
                title: "Disk maintenance agent".localized,
                detail: "At login or when an external drive reconnects, restore migrated data volumes and the app library, and keep AppPorts-managed APFS data volumes hidden.".localized,
                isOn: $diskMaintenanceEnabled
            )
            Divider()
            AppSettingsToggle(
                title: "Application update guardian".localized,
                badge: "BETA",
                detail: "退出后仍在后台监测已迁移应用的更新，遇故障尝试自动恢复，结果见任务中心。并非所有应用都支持。".localized,
                isOn: $updateGuardianEnabled
            )
            if agentSync.isSynchronizing {
                Divider()
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Applying background settings…".localized).foregroundStyle(.secondary)
                }
                .font(AppSettingsStyle.secondaryFont)
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
            if agentSync.errorMessage != nil || agentSync.guardianRetrying {
                Divider()
                HStack(alignment: .center, spacing: AppSettingsStyle.gap) {
                    VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
                        if let error = agentSync.errorMessage {
                            Text("Background agent settings could not be applied.".localized).foregroundStyle(AppPalette.danger)
                            Text(verbatim: error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("更新守护尚未就绪，正在重试…".localized).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试".localized) { agentSync.selectionDidChange() }
                        .font(AppSettingsStyle.bodyFont)
                        .fixedSize()
                }
                .font(AppSettingsStyle.secondaryFont)
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
        }
        .disabled(operationState.blocksInteraction || agentSync.isSynchronizing)
    }

    func refreshAppStoreInstall() {
        appStoreInstall.refresh(for: externalDrivePath.isEmpty ? nil : URL(fileURLWithPath: externalDrivePath))
    }
}
