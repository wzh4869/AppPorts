import SwiftUI
import AppKit

extension ContentView {

    // MARK: - 主内容（拆出以减轻 body 的类型推断负担）

    var mainContent: some View {
        SidebarSplitView {
            sidebar
        } content: {
            mainPageContent
                .frame(minWidth: 660, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: mainTab) { tab in
            if tab == .dataDirs { hasOpenedDataDirs = true }
            if tab == .customDirs { hasOpenedCustomDirs = true }
        }
    }

    var mainPageContent: some View {
        VStack(spacing: 0) {
            if mainTab != .tasks && mainTab != .settings {
                unifiedPageToolbar
                    .disabled(operationState.blocksInteraction)
            }

            if operationState.blocksInteraction, let operationTab,
               mainTab != operationTab || (mainTab == .dataDirs && selectedDataDirsTab != operationDataTab) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(AppIconMetrics.toolbar)
                        .foregroundStyle(Color.accentColor)
                    Text("任务正在处理中".localized)
                        .font(AppTypography.secondaryMedium)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("查看进度".localized) {
                        if let operationDataTab { selectedDataDirsTab = operationDataTab }
                        mainTab = operationTab
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.20), lineWidth: 1)
                )
                .padding(.horizontal, AppMetrics.pageHorizontalInset)
                .padding(.top, 6)
            }

            // MARK: - 主内容区（Tab 切换，保持已访问页常驻）
            ZStack(alignment: .topLeading) {
                if mainTab == .settings {
                    AppStoreSettingsView(
                        canOpenSearchExclusion: externalDriveURL != nil,
                        onOpenSearchExclusion: { showSearchExclusion = true }
                    )
                }
                if mainTab == .tasks {
                    MigrationTaskList(isEmbedded: true)
                }
                if mainTab == .dataDirs || hasOpenedDataDirs {
                    DataDirsView(
                        isActive: mainTab == .dataDirs,
                        externalDriveURL: externalDriveURL,
                        localApps: localApps.filter(\.showsAppData),
                        selectedTab: $selectedDataDirsTab,
                        selectedApp: $selectedDataDirsApp,
                        isScanning: $isDataDirsScanning,
                        isScanningApps: localScanState.isScanning,
                        classicModeActive: classicModeActive,
                        refreshTrigger: dataDirsRefreshTrigger,
                        toolDirsSearchText: $toolDirsSearchText,
                        toolDirsScopeFilter: toolDirsScopeFilter,
                        appSearchText: $appDataSearchText,
                        onBatchSizingChanged: { isAppDataBatchSizing = $0 },
                        onSelectExternalDrive: openPanelForExternalDrive,
                        onRepairSignature: { app in signatureRepairApp = app },
                        onResignApp: { app in performSingleResign(app: app) },
                        onRestoreSignature: { app in performRestoreSignature(app: app) },
                        resolveRealAppURL: resolveRealAppURL(for:)
                    )
                    .modifier(AppPageVisibility(isActive: mainTab == .dataDirs))
                }
                if mainTab == .customDirs || hasOpenedCustomDirs {
                    CustomDirsView(
                        isActive: mainTab == .customDirs,
                        refreshTrigger: customDirsRefreshTrigger,
                        addTrigger: customDirsAddTrigger,
                        searchText: $customDirsSearchText,
                        selectedPane: $selectedCustomDirsPane,
                        onScanningChanged: { isCustomDirsScanning = $0 },
                        onCountsChanged: { localCount, externalCount in
                            customDirsLocalCount = localCount
                            customDirsExternalCount = externalCount
                        }
                    )
                    .disabled(operationState.blocksInteraction)
                    .modifier(AppPageVisibility(isActive: mainTab == .customDirs))
                }
                EquatableAppsPage(key: appsPageRenderKey) {
                    ZStack(alignment: .topLeading) {
                        AppLibraryPane(content: localAppsPane)
                            .modifier(AppPageVisibility(isActive: selectedAppsPane == .local))
                        AppLibraryPane(content: externalAppsPane)
                            .modifier(AppPageVisibility(isActive: selectedAppsPane == .external))
                    }
                    .padding(.horizontal, AppMetrics.pageHorizontalInset)
                    .padding(.bottom, AppMetrics.pageBottomInset)
                    .padding(.top, 2)
                }
                .equatable()
                .disabled(operationState.blocksInteraction)
                .modifier(AppPageVisibility(isActive: mainTab == .apps))
            }
            .clipped()
        }
        .background(AppSurfaceColors.canvas)
    }

    var appsPageRenderKey: AppsPageRenderKey {
        let activeJobs: [ActiveJobSignature] = migrationTasks.hasUnfinishedJobs
            ? migrationTasks.jobs.filter { !$0.status.isFinished }.map {
                ActiveJobSignature(id: $0.id, status: $0.status, badgeStatus: $0.badgeStatus)
            }
            : []
        return AppsPageRenderKey(
            selectedAppsPane: selectedAppsPane,
            localApps: localApps,
            localPreview: localScanState.preview,
            localPendingIDs: localScanState.pendingIDs,
            localIsScanning: localScanState.isScanning,
            externalApps: externalApps,
            externalPreview: externalScanState.preview,
            externalPendingIDs: externalScanState.pendingIDs,
            externalIsScanning: externalScanState.isScanning,
            selectedLocalApps: selectedLocalApps,
            selectedExternalApps: selectedExternalApps,
            searchText: searchText,
            appConnectionFilter: appConnectionFilter,
            localAppFilter: localAppFilter,
            localAppSort: localAppSort,
            externalAppSort: externalAppSort,
            externalDriveURL: externalDriveURL,
            customLocalScanPaths: customLocalScanPaths,
            activeJobSignatures: activeJobs,
            isBusy: operationState.isBusy,
            blocksInteraction: operationState.blocksInteraction,
            guardianEnabled: guardianEnabled,
            guardianReady: guardianSync.guardianReady,
            appStoreInstallState: appStoreInstall.state,
            localeIdentifier: locale.identifier
        )
    }

    @ViewBuilder
    var unifiedPageToolbar: some View {
        HStack(spacing: 10) {
            switch mainTab {
            case .apps:
                appsPaneSwitcher
                Spacer(minLength: 10)
                toolbarSearchField(target: .apps, placeholder: "搜索应用 (本地 / 外部)...".localized, text: $searchText)
                appListTrailingControls
                toolbarRefreshButton(isRefreshing: localScanState.isScanning || externalScanState.isScanning) {
                    scanBothApps(forceSizeRefresh: true)
                }
            case .dataDirs:
                if selectedDataDirsTab == .toolDirs {
                    toolDirsScopeSwitcher
                    Spacer(minLength: 10)
                    toolbarSearchField(target: .toolDirs, placeholder: "搜索目录或路径…".localized, text: $toolDirsSearchText)
                    toolbarRefreshButton(isRefreshing: isDataDirsScanning) {
                        dataDirsRefreshTrigger += 1
                    }
                } else {
                    toolbarSearchField(target: .appDirs, placeholder: "搜索应用...".localized, text: $appDataSearchText)
                    Spacer(minLength: 10)
                    appDataSortMenu
                    toolbarRefreshButton(isRefreshing: isDataDirsScanning) {
                        dataDirsRefreshTrigger += 1
                    }
                }
            case .customDirs:
                customDirsPaneSwitcher
                Spacer(minLength: 10)
                toolbarSearchField(target: .customDirs, placeholder: "搜索目录或路径…".localized, text: $customDirsSearchText)
                Button {
                    customDirsAddTrigger += 1
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(AppIconMetrics.action)
                        Text("添加目录迁移".localized)
                            .font(AppTypography.secondaryMedium)
                    }
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 12)
                    .frame(height: AppMetrics.toolbarControlHeight)
                    .background(AppSurfaceColors.content)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(AppPalette.controlBorder, lineWidth: 1))
                }
                .buttonStyle(AppPressButtonStyle())
                .fixedSize()

                toolbarRefreshButton(isRefreshing: isCustomDirsScanning) {
                    customDirsRefreshTrigger += 1
                }
            case .settings, .tasks:
                EmptyView()
            }
        }
        .padding(.horizontal, AppMetrics.pageHorizontalInset)
        .frame(height: AppMetrics.toolbarHeight)
        .background(AppSurfaceColors.canvas)
    }

    func toolbarSearchField(target: ToolbarSearchTarget, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Button { focusedToolbarSearch = target } label: {
                Image(systemName: "magnifyingglass")
                    .font(AppTypography.secondary)
                    .foregroundColor(.secondary.opacity(0.85))
            }
            .buttonStyle(AppPressButtonStyle())
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(placeholder)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(AppTypography.secondary)
                .focused($focusedToolbarSearch, equals: target)
                .onExitCommand { text.wrappedValue = "" }
            if text.wrappedValue.isEmpty {
                Text(verbatim: "⌘F")
                    .font(AppTypography.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.055))
                    .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .strokeBorder(AppPalette.hairline, lineWidth: 0.5)
                    )
                    .accessibilityHidden(true)
            } else {
                Button { text.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(AppTypography.secondary)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索".localized)
            }
        }
        .padding(.horizontal, 11)
        .frame(minWidth: 176, idealWidth: 232, maxWidth: 256, minHeight: AppMetrics.toolbarControlHeight, maxHeight: AppMetrics.toolbarControlHeight)
        .background(AppSurfaceColors.content)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(AppPalette.controlBorder, lineWidth: 1))
    }

    func toolbarRefreshButton(isRefreshing: Bool, action: @escaping () -> Void) -> some View {
        ToolbarIconButton(
            help: "刷新".localized,
            accessibilityLabel: "刷新".localized,
            isDisabled: isRefreshing,
            action: action
        ) {
            if isRefreshing {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "arrow.clockwise")
                    .font(AppIconMetrics.toolbar)
            }
        }
    }

    var appDataSortMenu: some View {
        let currentSortMode = AppDataAppListSortMode(rawValue: appDataAppListSortModeRaw) ?? .size
        return Menu {
            ForEach(AppDataAppListSortMode.allCases, id: \.self) { mode in
                Button(action: { appDataAppListSortModeRaw = mode.rawValue }) {
                    HStack {
                        Text(mode.localizedTitle)
                        Spacer()
                        if currentSortMode == mode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                if isAppDataBatchSizing {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(AppIconMetrics.action)
                }
                Text(currentSortMode.localizedTitle)
                    .font(AppTypography.secondaryMedium)
                    .lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundColor(.secondary)
        .tint(.secondary)
        .padding(.horizontal, 11)
        .frame(height: AppMetrics.toolbarControlHeight)
        .background(AppSurfaceColors.content)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(AppPalette.hairline, lineWidth: 1))
        .help(String(format: "排序：%@".localized, currentSortMode.localizedTitle))
        .accessibilityLabel(String(format: "排序：%@".localized, currentSortMode.localizedTitle))
    }

    // MARK: - 侧边栏

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                primaryNavigation
                Divider()
                    .padding(.vertical, 4)
                TabButton(
                    title: "任务中心".localized,
                    systemImage: "list.bullet",
                    isSelected: mainTab == .tasks,
                    badgeCount: migrationTasks.unfinishedCount,
                    needsAttention: migrationTasks.hasAttention
                ) {
                    mainTab = .tasks
                }
                Divider()
                    .padding(.vertical, 4)
            }
            SidebarTargetSection(
                directory: externalDriveURL,
                showsTarget: true,
                onChoose: { _ = openPanelForExternalDrive() },
                onImageReady: { externalDriveURL = $0 },
                onUseDirectory: applyExternalDriveSelection
            )
            Spacer(minLength: 8)
            SidebarStorageSection(
                directory: externalDriveURL,
                showsTarget: true
            )
            Divider()
            HStack(spacing: 6) {
                PermissionSettingsButton(
                    level: permissionReadiness.level,
                    attentionText: permissionReadiness.attentionText,
                    isSelected: mainTab == .settings
                ) {
                    mainTab = .settings
                }
                .disabled(operationState.blocksInteraction)
                Spacer(minLength: 0)
                Button {
                    switch appAppearance {
                    case "system": appAppearance = "light"
                    case "light": appAppearance = "dark"
                    default: appAppearance = "system"
                    }
                } label: {
                    Image(systemName: appAppearance == "system"
                          ? "circle.lefthalf.filled"
                          : (appAppearance == "dark" ? "moon" : "sun.max"))
                        .font(AppIconMetrics.sidebar)
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("外观".localized + " · " + appearanceTitle)
                .accessibilityLabel("外观".localized)
                .accessibilityValue(appearanceTitle)
            }
            .font(AppIconMetrics.sidebar)
            .foregroundColor(.primary)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 12)
        .padding(.top, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var appearanceTitle: String {
        switch appAppearance {
        case "light": return "浅色".localized
        case "dark": return "深色".localized
        default: return "跟随系统".localized
        }
    }

    var primaryNavigation: some View {
        VStack(spacing: 4) {
            TabButton(title: "应用迁移".localized, systemImage: "cube", isSelected: mainTab == .apps) {
                mainTab = .apps
            }
            TabButton(title: "应用数据".localized, systemImage: "cylinder", isSelected: mainTab == .dataDirs && selectedDataDirsTab == .appDirs) {
                selectedDataDirsTab = .appDirs
                mainTab = .dataDirs
            }
            TabButton(title: "工具目录".localized, systemImage: "wrench.and.screwdriver", isSelected: mainTab == .dataDirs && selectedDataDirsTab == .toolDirs) {
                selectedDataDirsTab = .toolDirs
                mainTab = .dataDirs
            }
            TabButton(title: "目录迁移".localized, systemImage: "folder.badge.gearshape", isSelected: mainTab == .customDirs) {
                mainTab = .customDirs
            }
        }
    }
}
