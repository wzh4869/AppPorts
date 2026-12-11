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
                        onToolDirCountsChanged: { localCount, migratedCount in
                            toolDirsLocalCount = localCount
                            toolDirsMigratedCount = migratedCount
                        },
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
        AppLiquidGlassGroup(spacing: 10) {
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
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("添加目录迁移".localized)
                        }
                    }
                    .buttonStyle(AppToolbarCapsuleButtonStyle(isAccent: true))
                    .fixedSize()

                    toolbarRefreshButton(isRefreshing: isCustomDirsScanning) {
                        customDirsRefreshTrigger += 1
                    }
                case .settings, .tasks:
                    EmptyView()
                }
            }
        }
        .padding(.horizontal, AppMetrics.pageHorizontalInset)
        .frame(height: AppMetrics.toolbarHeight)
        .background(AppSurfaceColors.canvas)
    }

    // MARK: - 侧边栏

    var activeSidebarNavID: SidebarNavID? {
        switch mainTab {
        case .apps:
            return .apps
        case .dataDirs:
            return selectedDataDirsTab == .appDirs ? .appDirs : .toolDirs
        case .customDirs:
            return .customDirs
        case .tasks:
            return .tasks
        case .settings:
            return nil
        }
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            SidebarNavigationTrack(activeID: activeSidebarNavID) { hasMeasuredActiveFrame, spaceName in
                VStack(alignment: .leading, spacing: 4) {
                    primaryNavigation(
                        hasMeasuredActiveFrame: hasMeasuredActiveFrame,
                        coordinateSpaceName: spaceName
                    )
                    sidebarGlassHairline
                        .padding(.vertical, 4)
                    TabButton(
                        navID: .tasks,
                        coordinateSpaceName: spaceName,
                        showsFallbackSelectedBackground: !hasMeasuredActiveFrame,
                        title: "任务中心".localized,
                        systemImage: "checklist",
                        isSelected: mainTab == .tasks,
                        badgeCount: migrationTasks.unfinishedCount,
                        needsAttention: migrationTasks.hasAttention
                    ) {
                        mainTab = .tasks
                    }
                }
            }
            sidebarGlassHairline
                .padding(.vertical, 2)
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
            sidebarGlassHairline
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
                SidebarAppearanceButton(
                    appAppearance: $appAppearance,
                    appearanceTitle: appearanceTitle
                )
            }
            .font(AppIconMetrics.sidebar)
            .foregroundColor(.primary)
        }
        .padding(.horizontal, 9)
        .padding(.bottom, 10)
        .padding(.top, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sidebarGlassHairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.065))
            .frame(height: 0.75)
            .padding(.horizontal, 4)
    }

    var appearanceTitle: String {
        switch appAppearance {
        case "light": return "浅色".localized
        case "dark": return "深色".localized
        default: return "跟随系统".localized
        }
    }

    func primaryNavigation(hasMeasuredActiveFrame: Bool, coordinateSpaceName: String) -> some View {
        VStack(spacing: 4) {
            TabButton(
                navID: .apps,
                coordinateSpaceName: coordinateSpaceName,
                showsFallbackSelectedBackground: !hasMeasuredActiveFrame,
                title: "应用迁移".localized,
                systemImage: "square.grid.2x2",
                isSelected: mainTab == .apps
            ) {
                mainTab = .apps
            }
            TabButton(
                navID: .appDirs,
                coordinateSpaceName: coordinateSpaceName,
                showsFallbackSelectedBackground: !hasMeasuredActiveFrame,
                title: "应用数据".localized,
                systemImage: "cylinder.split.1x2",
                isSelected: mainTab == .dataDirs && selectedDataDirsTab == .appDirs
            ) {
                selectedDataDirsTab = .appDirs
                mainTab = .dataDirs
            }
            TabButton(
                navID: .toolDirs,
                coordinateSpaceName: coordinateSpaceName,
                showsFallbackSelectedBackground: !hasMeasuredActiveFrame,
                title: "工具目录".localized,
                systemImage: "terminal",
                isSelected: mainTab == .dataDirs && selectedDataDirsTab == .toolDirs
            ) {
                selectedDataDirsTab = .toolDirs
                mainTab = .dataDirs
            }
            TabButton(
                navID: .customDirs,
                coordinateSpaceName: coordinateSpaceName,
                showsFallbackSelectedBackground: !hasMeasuredActiveFrame,
                title: "目录迁移".localized,
                systemImage: "folder",
                isSelected: mainTab == .customDirs
            ) {
                mainTab = .customDirs
            }
        }
    }
}
