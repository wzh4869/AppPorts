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
    }

    @AppStorage(MigrationTaskHistoryStore.clearCompletedOnExitKey) private var clearCompletedTasksOnExit = true
    @AppStorage(MigrationNotificationService.enabledDefaultsKey) private var migrationNotificationsEnabled = true
    @AppStorage(RemountNotificationService.enabledDefaultsKey) private var remountNotificationsEnabled = true
    @AppStorage(UpdateGuardianNotificationService.enabledDefaultsKey) private var updateGuardianNotificationsEnabled = true
    @AppStorage("allowAppStoreMigration") private var allowAppStoreMigration = false
    @AppStorage("allowIOSAppMigration") private var allowIOSAppMigration = false
    @AppStorage("LogEnabled") private var isLoggingEnabled = true
    @AppStorage("MaxLogSizeBytes") private var maxLogSize = Int(AppLogger.defaultMaxLogSizeBytes)
    @AppStorage(AutoResignInstaller.policyErrorDefaultsKey) private var autoResignPolicyError = ""
    @AppStorage(MigrationPreferences.defaultLaunchPageKey) private var defaultLaunchPageRaw = MigrationPreferences.LaunchPagePreference.overview.rawValue
    @AppStorage(MigrationPreferences.classicDataMigrationKey) private var classicDataMigrationEnabled = false
    @AppStorage(BackgroundAgentPreferences.diskMaintenanceKey) private var diskMaintenanceEnabled = true
    @AppStorage(BackgroundAgentPreferences.updateGuardianKey) private var updateGuardianEnabled = true
    @AppStorage(LaunchReadinessChecker.externalDrivePathKey) private var externalDrivePath = ""
    @State private var selectedTab: SettingsTab
    @State private var hasOpenedMigration: Bool
    @State private var hasOpenedLogsAndAbout: Bool
    @State private var hoveredTab: SettingsTab?
    @State private var isRetryingAutoResignCleanup = false
    @State private var showClassicModeAcknowledgement = false
    @State private var classicModeAcknowledged = false
    @State private var logSizeText = ""
    @State private var logDirectoryPath = AppLogger.shared.logFileURL.deletingLastPathComponent().path
    @State private var isUsingCustomLogPath = AppLogger.shared.isUsingCustomLogPath
    @State private var logSizeRefreshTask: Task<Void, Never>?
    @State private var guardianSnapshot: UpdateGuardianReporting.Snapshot?
    @State private var guardianSnapshotTask: Task<Void, Never>?
    @StateObject private var readiness: ReadinessCheckModel
    @ObservedObject private var operationState = AppOperationState.shared
    @ObservedObject private var permissionReadiness = PermissionReadiness.shared
    @ObservedObject private var notifications = MigrationNotificationService.shared
    @ObservedObject private var finderExtension = FinderSyncExtensionController.shared
    @ObservedObject private var agentSync: AppLibraryAgentSync
    @ObservedObject private var appStoreInstall: AppStoreExternalInstallSettings
    private let canOpenSearchExclusion: Bool
    private let onOpenSearchExclusion: (() -> Void)?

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
                .padding(.horizontal, AppSettingsStyle.contentInset)
                .padding(.top, 16)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    Divider().opacity(0.45)
                }

            ZStack(alignment: .topLeading) {
                tabScrollPage {
                    readinessSection
                    launchPageSection
                    appIconSection
                    backgroundAgentsSection
                    finderExtensionSection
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
                    tabScrollPage {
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
        .background(AppSettingsStyle.canvasBackground)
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
            refreshGuardianSnapshot()
            notifications.refreshAuthorizationStatus()
            Task { await finderExtension.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAppStoreInstall()
            refreshLogSettingsState()
            refreshGuardianSnapshot()
            notifications.refreshAuthorizationStatus()
            Task { await finderExtension.refresh() }
        }
        .onChange(of: migrationNotificationsEnabled) { enabled in
            guard enabled else { return }
            Task { _ = await notifications.requestAuthorizationIfNeeded() }
        }
        .onChange(of: remountNotificationsEnabled) { enabled in
            guard enabled else { return }
            Task { _ = await notifications.requestAuthorizationIfNeeded() }
        }
        .onChange(of: updateGuardianNotificationsEnabled) { enabled in
            guard enabled else { return }
            Task { _ = await notifications.requestAuthorizationIfNeeded() }
        }
        .onChange(of: selectedTab) { tab in
            if tab == .migration { hasOpenedMigration = true }
            if tab == .logsAndAbout { hasOpenedLogsAndAbout = true }
        }
        .onChange(of: externalDrivePath) { _ in refreshAppStoreInstall() }
        .onChange(of: diskMaintenanceEnabled) { _ in agentSync.selectionDidChange() }
        .onChange(of: updateGuardianEnabled) { _ in
            agentSync.selectionDidChange()
            refreshGuardianSnapshot()
        }
        .onChange(of: agentSync.guardianReady) { _ in refreshGuardianSnapshot() }
        .onChange(of: operationState.recordsRevision) { _ in refreshGuardianSnapshot() }
        .onDisappear {
            logSizeRefreshTask?.cancel()
            logSizeRefreshTask = nil
            guardianSnapshotTask?.cancel()
            guardianSnapshotTask = nil
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = selectedTab == tab
                let isHovered = hoveredTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 5) {
                        Text(tab.localizedTitle)
                        if tab == .general && !isSelected {
                            PermissionAttentionDot(level: permissionReadiness.level)
                        }
                    }
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : (isHovered ? Color.primary.opacity(0.8) : Color.secondary))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                isSelected
                                    ? Color.primary.opacity(0.09)
                                    : (isHovered ? Color.primary.opacity(0.045) : Color.clear)
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: AppSettingsStyle.maxContentWidth, alignment: .leading)
    }

    private func tabScrollPage<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSettingsStyle.groupSpacing) {
                content()
                footerNote
            }
            .frame(maxWidth: AppSettingsStyle.maxContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, AppSettingsStyle.contentInset)
            .padding(.top, 16)
            .padding(.bottom, AppSettingsStyle.contentInset)
        }
    }

    private var footerNote: some View {
        Text("更改设置后，请刷新应用列表以查看效果".localized)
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

    private var appIconSection: some View {
        AppIconSettingsSection()
    }

    private var externalDirectoryNamingSection: some View {
        ExternalDirectoryNamingSettingsView(externalDrivePath: externalDrivePath)
    }

    private var taskCenterSection: some View {
        AppSettingsGroup(title: "任务中心".localized) {
            AppSettingsToggle(
                title: "迁移结果系统通知".localized,
                detail: "迁移完成或遇到异常需要处理时，通过 macOS 系统通知提醒你。".localized,
                isOn: $migrationNotificationsEnabled
            )
            Divider()
            AppSettingsToggle(
                title: "数据卷接回系统通知".localized,
                detail: "插入外置盘开始接回 APFS 数据卷、稀疏映像或应用库映像，以及接回完成或遇到问题时，通过 macOS 系统通知提醒你（未打开主程序时也可由后台代理发送）。".localized,
                isOn: $remountNotificationsEnabled
            )
            Divider()
            AppSettingsToggle(
                title: "更新守护系统通知".localized,
                detail: "后台更新守护接手完成、自动回退、需要处理异常或检测到本机新版本待迁出时，通过 macOS 系统通知提醒你（未打开主程序时也可由后台代理发送）。".localized,
                isOn: $updateGuardianNotificationsEnabled
            )
            if (migrationNotificationsEnabled || remountNotificationsEnabled || updateGuardianNotificationsEnabled),
               notifications.authorizationStatus == .denied {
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
        AppSettingsGroup(title: "排除外盘应用索引".localized) {
            AppSettingsRow(
                title: "排除外盘应用索引".localized,
                detail: canOpenSearchExclusion
                    ? "避免 Spotlight 同时索引本地入口和外盘应用，导致搜索结果重复。".localized
                    : "避免 Spotlight 同时索引本地入口和外盘应用，导致搜索结果重复。".localized + "\n" + "请先选择外部存储路径".localized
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
                detail: "退出后仍在后台监测已迁移应用的更新：遇更新故障尝试自动恢复，应用独立更新或 Homebrew 升级后静默刷新本地入口，并在本机安装新版本时提醒你重新迁出。".localized,
                isOn: $updateGuardianEnabled
            )
            if updateGuardianEnabled && !agentSync.isSynchronizing && agentSync.errorMessage == nil && !agentSync.guardianRetrying {
                Divider()
                updateGuardianStatusRow
            }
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
                            Text("Background agent settings could not be applied.".localized).foregroundStyle(.red)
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

    private var finderExtensionSection: some View {
        AppSettingsGroup(title: "访达右键菜单".localized) {
            AppSettingsToggle(
                title: "在访达右键一级菜单显示「迁往外置盘」".localized,
                detail: "开启后，在访达右键本地应用或文件夹时直接显示带图标的快捷入口，一键进入 AppPorts 总览校验并确认迁移。".localized,
                isOn: Binding(
                    get: { finderExtension.isEnabled },
                    set: { finderExtension.setEnabled($0) }
                )
            )
            .disabled(finderExtension.isUpdating)
            if finderExtension.needsManualApproval {
                Divider()
                HStack(alignment: .center, spacing: AppSettingsStyle.gap) {
                    Text("系统未自动启用访达扩展，请在「系统设置 → 通用 → 登录项与扩展 → 访达扩展」中勾选 AppPorts。".localized)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("打开系统扩展设置".localized) {
                        FinderSyncExtensionController.openSystemExtensionsSettings()
                    }
                    .font(AppSettingsStyle.bodyFont)
                    .fixedSize()
                }
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            } else if let message = finderExtension.statusMessage, !message.isEmpty {
                Divider()
                Text(verbatim: message)
                    .font(AppSettingsStyle.secondaryFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                    .padding(.vertical, 10)
            }
        }
    }

    @ViewBuilder
    private var migrationSection: some View {
        if AppMigrationService.isMASExternalInstallSupported {
            AppStoreExternalInstallSection(settings: appStoreInstall)
        } else {
            AppSettingsGroup(title: "Migration behavior".localized) {
                AppSettingsToggle(
                    title: "允许迁移 Mac App Store 应用".localized,
                    detail: "启用后可以迁移来自 Mac App Store 的原生 Mac 应用".localized,
                    isOn: $allowAppStoreMigration
                )
                if allowAppStoreMigration {
                    Divider()
                    WarningBanner(
                        icon: "exclamationmark.triangle.fill",
                        color: .orange,
                        text: "迁移后的 App Store 应用将无法自动更新，需要手动还原后才能更新".localized
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                    .padding(.vertical, 10)
                }
                Divider()
                AppSettingsToggle(
                    title: "允许迁移非原生应用".localized,
                    detail: "启用后可以迁移来自 iPhone/iPad 的非原生 Mac 应用".localized,
                    isOn: $allowIOSAppMigration
                )
            }
        }
    }

    private func refreshAppStoreInstall() {
        appStoreInstall.refresh(
            for: externalDrivePath.isEmpty ? nil : URL(fileURLWithPath: externalDrivePath),
            registeredDriveUUIDs: ExternalDriveRegistry.shared.registeredVolumeUUIDs
        )
    }

    private var classicModeSection: some View {
        AppSettingsGroup(title: "经典数据迁移模式（不推荐）".localized) {
            HStack(alignment: .center, spacing: AppSettingsStyle.gap) {
                VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
                    Text("开启经典模式".localized)
                        .font(AppSettingsStyle.rowFont)
                    Text((!MigrationPreferences.isMacOS27OrLater
                        ? "容器数据改回符号链接迁移，并允许对沙盒应用重签名。只适合暂不升级 macOS 27 且外置盘不是 APFS 的用户。"
                        : "在 macOS 27 上，被重签名的沙盒应用可能无法打开。仍可开启，但推荐挂载迁移。").localized)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Link("查看完整说明".localized,
                         destination: DocumentationLink.url(page: "settings", anchor: "classic-data-migration-mode"))
                        .font(AppSettingsStyle.secondaryFont)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle("开启经典模式".localized, isOn: Binding(
                    get: { classicDataMigrationEnabled && MigrationPreferences.isClassicModeSupported },
                    set: { enabled in
                        if enabled { classicModeAcknowledged = false; showClassicModeAcknowledgement = true }
                        else { classicDataMigrationEnabled = false; AppLogger.shared.log("经典数据迁移模式已关闭") }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .fixedSize()
                .disabled(!MigrationPreferences.isClassicModeSupported)
            }
            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
            .padding(.vertical, AppSettingsStyle.rowVerticalPadding)
            .frame(minHeight: AppSettingsStyle.minimumRowHeight)

            if classicDataMigrationEnabled && MigrationPreferences.isClassicModeSupported {
                Divider()
                WarningBanner(
                    icon: "exclamationmark.triangle.fill",
                    color: .red,
                    text: "经典模式下迁移过容器数据并重签名的应用，升级 macOS 27 前应先还原容器数据，再恢复原始签名或重装。请先处理应用列表中带「签名已替换」标记的应用。".localized
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
        }
    }

    private var logsSection: some View {
        AppSettingsGroup(title: "日志设置".localized) {
            AppSettingsToggle(
                title: "启用日志记录".localized,
                detail: "管理应用运行日志和诊断信息".localized,
                isOn: Binding(
                    get: { isLoggingEnabled },
                    set: {
                        AppLogger.shared.isLoggingEnabled = $0
                        refreshLogSettingsState()
                    }
                )
            )
            if isLoggingEnabled {
                Divider()
                AppSettingsRow(
                    title: "最大日志大小".localized,
                    detail: String(format: "当前大小: %@".localized, logSizeText)
                ) {
                    Picker("最大日志大小".localized, selection: Binding(
                        get: { maxLogSize },
                        set: { AppLogger.shared.maxLogSize = Int64($0) }
                    )) {
                        ForEach(AppLogger.selectableLogSizeMBOptions, id: \.self) { size in
                            Text(verbatim: "\(size) MB").tag(size * 1024 * 1024)
                        }
                        Divider()
                        Text("不限".localized).tag(Int(AppLogger.unlimitedMaxLogSizeBytes))
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                Divider()
                AppSettingsRow(
                    title: "日志位置".localized,
                    detail: abbreviatedLogDirectoryPath
                ) {
                    HStack(spacing: 6) {
                        if isUsingCustomLogPath {
                            Button("恢复默认".localized) {
                                AppLogger.shared.resetLogPathToDefault()
                                refreshLogSettingsState()
                            }
                        }
                        Button("更换位置".localized, action: chooseLogLocation)
                    }
                }
                .help(logDirectoryPath)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    logActionButtons
                    Text("对外反馈问题请使用「导出诊断包」（默认自动脱敏），避免直接发送本地原始日志。".localized)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
            if !autoResignPolicyError.isEmpty {
                Divider()
                HStack(alignment: .center, spacing: AppSettingsStyle.gap) {
                    VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
                        Text("旧的登录重签任务尚未完全关闭，请重试。".localized).foregroundStyle(.orange)
                        Text(verbatim: autoResignPolicyError).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试".localized, action: retryAutoResignCleanup)
                        .disabled(operationState.isBusy || isRetryingAutoResignCleanup)
                        .fixedSize()
                }
                .font(AppSettingsStyle.secondaryFont)
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
        }
    }

    private var abbreviatedLogDirectoryPath: String {
        (logDirectoryPath as NSString).abbreviatingWithTildeInPath
    }

    @ViewBuilder
    private var logActionButtons: some View {
        let singleRow = HStack(spacing: 8) {
            Button("在 Finder 中查看".localized) { AppLogger.shared.openLogInFinder() }
                .fixedSize(horizontal: true, vertical: false)
            Button("导出诊断包".localized) { AppLogger.shared.exportDiagnosticPackageInteractively() }
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Button("清空日志".localized, role: .destructive) {
                AppLogger.shared.confirmAndClearLog {
                    refreshLogSettingsState()
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        if #available(macOS 13.0, *) {
            ViewThatFits(in: .horizontal) {
                singleRow
                VStack(alignment: .leading, spacing: AppSettingsStyle.rowGap) {
                    HStack(spacing: 8) {
                        Button("在 Finder 中查看".localized) { AppLogger.shared.openLogInFinder() }
                        Button("导出诊断包".localized) { AppLogger.shared.exportDiagnosticPackageInteractively() }
                    }
                    Button("清空日志".localized, role: .destructive) {
                        AppLogger.shared.confirmAndClearLog {
                            refreshLogSettingsState()
                        }
                    }
                }
            }
        } else {
            singleRow
        }
    }

    @MainActor
    private var updateGuardianStatusRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(agentSync.guardianReady ? Color.green : Color.secondary.opacity(0.6))
                .frame(width: 7, height: 7)
            Text(updateGuardianStatusSummary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(AppSettingsStyle.secondaryFont)
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 10)
    }

    private var updateGuardianStatusSummary: String {
        guard agentSync.guardianReady else {
            return "正在检查更新守护状态…".localized
        }
        guard let snapshot = guardianSnapshot, let monitored = snapshot.monitoredCount else {
            return "更新守护运行中".localized
        }
        var parts = ["更新守护运行中 · 正监测 %d 个已迁移应用".localizedFormat(monitored)]
        if snapshot.homebrewCount > 0 {
            parts.append("%d 个 Homebrew 应用".localizedFormat(snapshot.homebrewCount))
        }
        if snapshot.pendingRollbackCount > 0 {
            parts.append("%d 项待回退".localizedFormat(snapshot.pendingRollbackCount))
        }
        if snapshot.pendingMoveOutCount > 0 {
            parts.append("%d 个待迁出".localizedFormat(snapshot.pendingMoveOutCount))
        }
        return parts.joined(separator: " · ")
    }

    @MainActor
    private func refreshGuardianSnapshot() {
        guardianSnapshotTask?.cancel()
        guard updateGuardianEnabled else {
            guardianSnapshot = nil
            guardianSnapshotTask = nil
            return
        }
        guardianSnapshotTask = Task.detached(priority: .utility) {
            let collected = UpdateGuardianReporting.collect()
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guardianSnapshot = collected
            }
        }
    }

    @MainActor
    private func refreshLogSettingsState() {
        logDirectoryPath = AppLogger.shared.logFileURL.deletingLastPathComponent().path
        isUsingCustomLogPath = AppLogger.shared.isUsingCustomLogPath
        logSizeRefreshTask?.cancel()
        logSizeRefreshTask = Task.detached(priority: .utility) {
            let size = AppLogger.shared.getLogSizeString()
            guard !Task.isCancelled else { return }
            await MainActor.run {
                logSizeText = size
            }
        }
    }

    @MainActor
    private func chooseLogLocation() {
        let panel = NSOpenPanel()
        panel.prompt = "选择日志保存位置".localized
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = AppLogger.shared.logFileURL.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let logFile = url.appendingPathComponent("AppPorts_Log.txt")
        AppLogger.shared.setLogPath(logFile)
        refreshLogSettingsState()
    }

    @MainActor
    private func retryAutoResignCleanup() {
        isRetryingAutoResignCleanup = true
        Task {
            defer { isRetryingAutoResignCleanup = false }
            do {
                try await AutoResignInstaller.refreshInstalledScriptIfNeeded()
            } catch {
                AppLogger.shared.logError("重试关闭开机重签任务失败", error: error)
            }
        }
    }

    private var classicModeAcknowledgementSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.red)
                    .font(.title2)
                Text("开启经典数据迁移模式前请确认".localized)
                    .font(.title3.bold())
            }

            Text("经典模式会恢复 AppPorts 1.8.1 及以前的做法，包括它已知的风险：".localized)
                .font(.callout)

            VStack(alignment: .leading, spacing: 8) {
                Label("容器目录（微信聊天记录等）用符号链接迁移；沙盒应用必须重签名才能读到数据。".localized, systemImage: "link")
                Label("重签名会移除应用的沙盒、应用组和钥匙串授权。新版会先完整备份原应用，以便恢复；旧版仅记录签名身份的备份无法直接恢复。".localized, systemImage: "seal")
                Label("升级到 macOS 27 后，被重签名的沙盒应用可能双击秒退，需要先还原容器数据，再恢复原始签名或重装。".localized, systemImage: "xmark.octagon")
                Label("推荐做法是把外置盘格式化成 APFS 并使用挂载迁移，签名不需要任何改动。".localized, systemImage: "checkmark.shield")
            }
            .font(.callout)
            .foregroundColor(.secondary)

            Link("查看完整说明".localized, destination: DocumentationLink.url(page: "settings", anchor: "classic-data-migration-mode"))
                .font(.callout)

            Toggle("我已了解以上风险".localized, isOn: $classicModeAcknowledged)
                .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button("取消".localized) {
                    showClassicModeAcknowledgement = false
                }
                .keyboardShortcut(.cancelAction)
                Button("开启经典模式".localized) {
                    classicDataMigrationEnabled = true
                    showClassicModeAcknowledgement = false
                    AppLogger.shared.log("经典数据迁移模式已开启（用户已确认风险）", level: "WARN")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!classicModeAcknowledged)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

// MARK: - 警告横幅组件

/// 警告信息横幅组件
///
/// 用于显示重要提示和警告信息。
///
/// ## 视觉设计
/// - 左侧：彩色图标
/// - 右侧：提示文本
/// - 背景：和图标颜色相匹配的淡色背景
///
/// ## 使用场景
/// - 橙色警告：重要注意事项
/// - 蓝色提示：一般信息说明
///
/// - Note: 圆角设计，和设置项卡片风格一致
struct WarningBanner: View {
    /// SF Symbols 图标名称
    let icon: String
    
    /// 图标和背景颜色
    let color: Color
    
    /// 提示文本
    let text: String
    
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundColor(color)
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(10)
        .background(color.opacity(0.1))
        .cornerRadius(8)
    }
}

struct AppStoreSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        AppStoreSettingsView()
    }
}
