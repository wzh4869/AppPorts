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
            if mainTab != .overview && mainTab != .tasks && mainTab != .settings {
                unifiedPageToolbar
                    .disabled(operationState.blocksInteraction)
            }

            if operationState.blocksInteraction, let operationTab,
               !(mainTab == .overview && migrationTasks.hasUnfinishedJobs),
               mainTab != operationTab || (mainTab == .dataDirs && selectedDataDirsTab != operationDataTab) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(Color.accentColor)
                    Text("任务正在处理中".localized)
                        .font(.system(size: 12, weight: .medium))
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
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.20), lineWidth: 1)
                )
                .padding(.horizontal, 8)
                .padding(.top, 8)
            }

            // MARK: - 主内容区（Tab 切换）
            // Keep visited pages alive so switching tabs cannot discard an active
            // operation's progress, result alerts, or batch state. Hidden pages
            // suspend their list scans through isActive.
            ZStack(alignment: .topLeading) {
                if mainTab == .overview {
                    OverviewDashboardView(
                        externalDriveURL: externalDriveURL,
                        externalApps: externalApps,
                        localApps: localApps,
                        onSelectExternalDrive: { _ = openPanelForExternalDrive() },
                        onOpenAppsTab: { mainTab = .apps },
                        onOpenDataDirsTab: {
                            selectedDataDirsTab = .appDirs
                            mainTab = .dataDirs
                        },
                        onOpenSettingsTab: { mainTab = .settings },
                        onOpenTasksTab: { mainTab = .tasks },
                        onOpenSearchExclusion: { showSearchExclusion = true },
                        onRemountLibraryImage: {
                            AppLibraryImageController.shared.remount { mountedURL in
                                externalDriveURL = mountedURL
                            }
                        },
                        onRefreshAll: {
                            scanBothApps()
                            remountContainerVolumes(trigger: "overview-recheck")
                        },
                        onRepairSignature: { signatureRepairApp = $0 },
                        onSwitchExternalDrive: { url in
                            applyExternalDriveSelection(url)
                        },
                        onRemoveRegisteredDrive: { drive in
                            removeRegisteredExternalDrive(drive)
                        },
                        onDropApplications: { urls in
                            handleDroppedApplications(urls)
                        }
                    )
                }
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
                        localApps: (localApps.isEmpty ? localScanState.preview : localApps).filter(\.showsAppData),
                        selectedTab: $selectedDataDirsTab,
                        selectedApp: $selectedDataDirsApp,
                        appDataSizeSummaries: $appDataSizeSummaries,
                        isScanning: $isDataDirsScanning,
                        isScanningApps: localScanState.isScanning,
                        classicModeActive: classicModeActive,
                        refreshTrigger: dataDirsRefreshTrigger,
                        toolDirsSearchText: $toolDirsSearchText,
                        toolDirsMigrationFilter: $toolDirsMigrationFilter,
                        appSearchText: $appDataSearchText,
                        onBatchSizingChanged: { isAppDataBatchSizing = $0 },
                        onSelectExternalDrive: openPanelForExternalDrive,
                        onSwitchExternalDrive: { url in
                            applyExternalDriveSelection(url)
                        },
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
                        externalDriveURL: externalDriveURL,
                        refreshTrigger: customDirsRefreshTrigger,
                        addTrigger: customDirsAddTrigger,
                        searchText: $customDirsSearchText,
                        onScanningChanged: { isCustomDirsScanning = $0 },
                        onSwitchExternalDrive: { url in
                            applyExternalDriveSelection(url)
                        }
                    )
                        .disabled(operationState.blocksInteraction)
                        .modifier(AppPageVisibility(isActive: mainTab == .customDirs))
                }
                EquatableAppsPage(key: appsPageRenderKey) {
                    HStack(spacing: 10) {
                        AppLibraryPane(content: localAppsPane)
                        AppLibraryPane(content: externalAppsPane)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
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
            appDataSizes: mainTab == .apps ? appDataSizeSummaries : [:],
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
        HStack(spacing: 12) {
            switch mainTab {
            case .apps:
                toolbarSearchField(target: .apps, placeholder: "搜索应用 (本地 / 外部)...".localized, text: $searchText)
                Spacer(minLength: 8)
                appListTrailingControls
            case .dataDirs:
                if selectedDataDirsTab == .toolDirs {
                    toolbarSearchField(target: .toolDirs, placeholder: "搜索目录或路径…".localized, text: $toolDirsSearchText)
                    Spacer(minLength: 8)
                    toolDirsTrailingControls
                    toolbarRefreshButton(isRefreshing: isDataDirsScanning) {
                        dataDirsRefreshTrigger += 1
                    }
                } else {
                    toolbarSearchField(target: .appDirs, placeholder: "搜索应用...".localized, text: $appDataSearchText)
                    if let app = selectedDataDirsApp {
                        Text(verbatim: app.displayName)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 8)
                    appDataSortMenu
                    toolbarRefreshButton(isRefreshing: isDataDirsScanning) {
                        dataDirsRefreshTrigger += 1
                    }
                }
            case .customDirs:
                toolbarSearchField(target: .customDirs, placeholder: "搜索目录或路径…".localized, text: $customDirsSearchText)
                Spacer(minLength: 8)
                Button {
                    customDirsAddTrigger += 1
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("添加目录迁移".localized)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Color.accentColor, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(AppPressButtonStyle())
                .opacity(operationState.blocksInteraction ? 0.55 : 1)
                .fixedSize()
                toolbarRefreshButton(isRefreshing: isCustomDirsScanning) {
                    customDirsRefreshTrigger += 1
                }
            case .overview, .settings, .tasks:
                EmptyView()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background(AppSurfaceColors.canvas)
    }

    func toolbarSearchField(target: ToolbarSearchTarget, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Button { focusedToolbarSearch = target } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary.opacity(0.85))
            }
            .buttonStyle(AppPressButtonStyle())
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(placeholder)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($focusedToolbarSearch, equals: target)
                .onExitCommand { text.wrappedValue = "" }
            if text.wrappedValue.isEmpty {
                Text(verbatim: "⌘F")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .accessibilityHidden(true)
            } else {
                Button { text.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索".localized)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, text.wrappedValue.isEmpty ? 5 : 8)
        .frame(width: 300, height: 28)
        .background(AppSurfaceColors.content)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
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
                    .font(.system(size: 13, weight: .medium))
            }
        }
    }

    var toolDirsTrailingControls: some View {
        HStack(spacing: 2) {
            ForEach(DataDirsView.ToolDirectoryMigrationFilter.allCases, id: \.self) { filter in
                Button { toolDirsMigrationFilter = filter } label: {
                    Text(filter.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(toolDirsMigrationFilter == filter ? Color.white : .secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(toolDirsMigrationFilter == filter ? Color.accentColor : .clear)
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(AppPressButtonStyle())
                .accessibilityAddTraits(toolDirsMigrationFilter == filter ? .isSelected : [])
            }
        }
        .padding(2)
        .background(AppSurfaceColors.content)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
        .fixedSize()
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
                        .font(.system(size: 11, weight: .medium))
                }
                Text(currentSortMode.localizedTitle)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundColor(.secondary)
        .tint(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(AppSurfaceColors.content)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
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
                TabButton(title: "任务中心".localized, systemImage: "list.bullet",
                          isSelected: mainTab == .tasks,
                          badgeCount: migrationTasks.unfinishedCount,
                          needsAttention: migrationTasks.hasAttention) {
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
                onUseDirectory: applyExternalDriveSelection,
                onRemoveDrive: removeRegisteredExternalDrive
            )
            Spacer(minLength: 8)
            SidebarStorageSection(
                directory: externalDriveURL,
                showsTarget: true
            )
            Divider()
            HStack(spacing: 6) {
                PermissionSettingsButton(level: permissionReadiness.level, attentionText: permissionReadiness.attentionText,
                                         isSelected: mainTab == .settings) {
                    mainTab = .settings
                }
                .disabled(operationState.blocksInteraction)
                Spacer(minLength: 0)
                SidebarAppearanceButton(
                    systemImage: appAppearance == "system"
                        ? "circle.lefthalf.filled"
                        : (appAppearance == "dark" ? "moon" : "sun.max"),
                    appearanceTitle: appearanceTitle
                ) {
                    switch appAppearance {
                    case "system": appAppearance = "light"
                    case "light": appAppearance = "dark"
                    default: appAppearance = "system"
                    }
                }
            }
            .font(.system(size: 14))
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
            TabButton(title: "总览".localized, systemImage: "square.grid.2x2", isSelected: mainTab == .overview) {
                mainTab = .overview
            }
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

private struct SidebarAppearanceButton: View {
    let systemImage: String
    let appearanceTitle: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 32, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("外观".localized + " · " + appearanceTitle)
        .accessibilityLabel("外观".localized)
        .accessibilityValue(appearanceTitle)
    }
}
