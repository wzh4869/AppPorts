import AppKit
import SwiftUI

extension DataDirsView {
    // MARK: - 工具目录子页

    var toolDirsContent: some View {
        VStack(spacing: 0) {
            if !dotFolderItems.isEmpty {
                statsBar(items: filteredDotFolderItems)
            }
            toolDirsColumnHeader
            toolDirsListSurface
        }
        .modifier(AppListPanelStyle())
    }

    private var toolDirsColumnHeader: some View {
        HStack(spacing: 12) {
            Text("名称".localized)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("大小".localized + " · " + "状态".localized)
                .frame(width: DataDirRowView.sizeStatusColumnMinWidth, alignment: .trailing)
            Text("操作".localized)
                .frame(width: DataDirRowView.actionColumnMinWidth, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, dotFolderItems.isEmpty ? 10 : 0)
        .padding(.bottom, 4)
    }

    private var toolDirsListSurface: some View {
        ZStack {
            AppSurfaceColors.content.ignoresSafeArea()
            toolDirsListStateBody
        }
    }

    @ViewBuilder
    private var toolDirsListStateBody: some View {
        if isScanning && dotFolderItems.isEmpty {
            loadingView
        } else if dotFolderItems.isEmpty {
            ContentView.EmptyStateView(icon: "folder.badge.questionmark", text: "未发现已知工具目录".localized)
        } else if filteredDotFolderItems.isEmpty {
            ContentView.EmptyStateView(icon: "line.3.horizontal.decrease.circle", text: "没有匹配当前筛选条件的数据目录".localized)
        } else {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(filteredDotFolderItems) { item in
                        toolDirectoryRow(for: item)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func toolDirectoryRow(for item: DataDirItem) -> some View {
        let runningJob = activeJob(for: item)
        return DataDirRowView(
            item: item,
            isSelected: selectedItemID == item.id,
            onMigrate: { askMigrate($0) },
            onRestore: { askRestore($0) },
            onManageExistingLink: { askManageExistingLink($0) },
            onNormalizeManagedLink: { askNormalizeManagedLink($0) },
            onRelinkExternalData: { askRelinkExternalData($0) },
            onMountMigrate: { askMountMigrate($0) },
            onMount: { performMount($0) },
            onUnmount: { performUnmount($0) },
            onMountRestore: { askMountRestore($0) },
            prefersMountMigration: externalDrivePrefersMountMigration,
            activeStatus: runningJob?.badgeStatus,
            onViewTask: runningJob.map { job in { migrationTasks.openJobDetail(job) } }
        )
        .onTapGesture { selectedItemID = item.id }
        .padding(.horizontal, 12)
    }

    // MARK: - 应用数据子页

    var appDirsContent: some View {
        HSplitView {
            appSelectionSidebar
            appDataDetailPane
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppSurfaceColors.content)
    }

    private var appSelectionSidebar: some View {
        VStack(spacing: 0) {
            appSidebarBody
        }
        .frame(minWidth: 200, maxWidth: 280)
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: selectedApp?.path) { _ in
            handleSelectedAppChange()
        }
        .onChange(of: localApps) { updatedApps in
            handleLocalAppsUpdate(updatedApps)
        }
    }

    @ViewBuilder
    private var appSidebarBody: some View {
        if localApps.isEmpty {
            if isScanningApps {
                ContentView.EmptyStateView(icon: "magnifyingglass", text: "正在扫描...".localized)
            } else {
                ContentView.EmptyStateView(icon: "app.dashed", text: "无本地应用".localized)
            }
        } else {
            let matchingApps = localApps.filter { app in
                appSearchText.isEmpty
                    || app.displayName.localizedCaseInsensitiveContains(appSearchText)
                    || app.name.localizedCaseInsensitiveContains(appSearchText)
            }
            let sortedApps = AppDataAppListSorter.ordered(
                matchingApps,
                mode: appListSortMode,
                migratedAppDataIDs: migratedAppDataIDs,
                summaries: appDataSizeSummaries
            )
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(sortedApps, id: \.id) { app in
                        let summary = appDataSizeSummaries[app.id]
                        let hasMigrated = migratedAppDataIDs.contains(app.id)
                        Button {
                            selectedApp = app
                        } label: {
                            AppListRow(
                                app: app,
                                isSelected: selectedApp?.id == app.id,
                                hasMigratedData: hasMigrated,
                                sizeSummary: summary,
                                isSizing: isBatchSizingApps
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(app.displayName)
                        .accessibilityValue(AppListRow.accessibilitySizeDescription(for: summary, hasMigratedData: hasMigrated))
                        .accessibilityAddTraits(selectedApp?.id == app.id ? .isSelected : [])
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 12)
                .padding(.horizontal, 12)
            }
        }
    }

    private var appDataDetailPane: some View {
        VStack(spacing: 0) {
            appDataDetailHeader
            Divider().opacity(0.6)

            if let app = selectedApp, app.needsSignatureAttention {
                signatureReplacedBanner(for: app)
            }

            ZStack {
                AppSurfaceColors.content.ignoresSafeArea()
                appDataDetailBody
            }
        }
        .frame(minWidth: 340, maxWidth: .infinity)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var appDataDetailHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Group {
                    if let app = selectedApp {
                        Text(String(format: "%@ 的数据目录".localized, app.displayName))
                    } else if isScanningApps {
                        Text("正在扫描...".localized)
                    } else {
                        Text("请从左侧选择应用".localized)
                    }
                }
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)

                if selectedAppIsWeChat {
                    Toggle("微信账号拆分迁移".localized, isOn: partialWeChatMigrationBinding)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12))
                        .fixedSize()
                }

                Spacer(minLength: 8)

                if let app = selectedApp {
                    if app.isResigned, !app.needsSignatureAttention, let onRestoreSignature {
                        Button(action: { onRestoreSignature(app) }) {
                            Label("恢复原始签名".localized, systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("恢复选中应用的原始代码签名".localized)
                    }
                    appDataSortMenu
                    appDataVisibilityButton
                    appDataFilterButton
                }
            }

            if selectedApp != nil {
                directorySearchField
                if hasActiveAppDataFilters { appDataFilterSummary }
                if !libraryItems.isEmpty || !libraryReadIssues.isEmpty || libraryIdentityIssue != nil {
                    appDataStatsRow
                }
                if let issue = libraryIdentityIssue {
                    appIdentityWarning(issue: issue)
                }
                if !libraryReadFailures.isEmpty {
                    directoryReadWarning(issues: libraryReadFailures)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var appDataDetailBody: some View {
        if selectedApp == nil {
            if isScanningApps {
                ContentView.EmptyStateView(icon: "magnifyingglass", text: "正在扫描...".localized)
            } else {
                ContentView.EmptyStateView(icon: "arrow.left.circle", text: "从左侧选择一个应用".localized)
            }
        } else if appDataPermissionIncomplete {
            VStack(spacing: 12) {
                Text("权限不完整".localized)
                    .foregroundStyle(.secondary)
                Button("检查访问权限".localized) { showReadinessCheck = true }
                    .buttonStyle(.bordered)
            }
        } else if isScanning && libraryItems.isEmpty {
            loadingView
        } else if libraryItems.isEmpty {
            if libraryIdentityIssue != nil {
                ContentView.EmptyStateView(icon: "exclamationmark.circle", text: "无法完整识别应用数据".localized)
            } else if !libraryReadFailures.isEmpty {
                ContentView.EmptyStateView(icon: "exclamationmark.circle", text: "部分目录无法读取，请检查后刷新。".localized)
            } else {
                ContentView.EmptyStateView(icon: "folder.badge.questionmark", text: "未找到关联数据目录".localized)
            }
        } else if sortedFilteredLibraryItems.isEmpty {
            ContentView.EmptyStateView(icon: "line.3.horizontal.decrease.circle", text: "没有匹配当前筛选条件的数据目录".localized)
        } else {
            AppDataDirectoryBrowser(
                groups: groupedLibraryItems,
                matchingItemIDs: Set(filteredLibraryItems.map(\.id)),
                isFiltering: hasActiveAppDataFilters || !directorySearchText.isEmpty,
                showLockedStructure: showLockedDirectoryStructure,
                revealRequest: directoryRevealRequest,
                statusOverride: { activeJob(for: $0)?.badgeStatus },
                actions: directoryOperationButtons
            )
        }
    }

    private func handleSelectedAppChange() {
        requestedRestoredPaths = nil
        selectedAppIsWeChat = false
        directorySearchText = ""
        directoryRevealRequest = nil
        summaryFilter = nil
        if let app = selectedApp {
            scanLibraryDirs(for: app)
        } else {
            clearAppDataSelection()
        }
    }

    private func handleLocalAppsUpdate(_ updatedApps: [AppItem]) {
        let tokens = updatedApps.map(LocalAppIdentityToken.init)
        guard tokens != lastObservedAppIdentities else { return }
        lastObservedAppIdentities = tokens
        // 重签名/迁移后刷新 selectedApp，避免持有旧的 isResigned 等字段
        // 更新应用展示信息和迁移标记，不因后台列表更新重新扫描数据目录。
        refreshOperationRecords()
        if let current = selectedApp,
           let refreshed = updatedApps.first(where: { $0.path == current.path }) {
            selectedApp = refreshed
        }
        let currentIDs = Set(updatedApps.map(\.id))
        if currentIDs != completedBatchSizedAppIDs,
           !(isBatchSizingApps && currentIDs == inFlightBatchSizedAppIDs),
           isVisible, selectedTab == .appDirs {
            scanAppListSizes(forceSizeRefresh: false)
        }
    }

    // MARK: - 签名状态横幅

    func signatureReplacedBanner(for app: AppItem) -> some View {
        let tint: Color = app.signatureCheckUnavailable ? .orange : .red
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .foregroundStyle(tint)
            Text(app.signatureCheckUnavailable
                 ? "暂时无法检查签名。请连接外置盘后重新检查；恢复备份已保留。".localized
                 : "此应用的签名曾被 AppPorts 替换，在 macOS 27 上可能无法正常启动。如果它现在能正常启动，可以暂不处理；无法打开请根据右侧修复步骤恢复。".localized)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if app.isResigned, let onRestoreSignature {
                Button("恢复原始签名".localized) { onRestoreSignature(app) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("恢复选中应用的原始代码签名".localized)
            }
            if let onRepairSignature {
                Button(app.signatureCheckUnavailable ? "检查签名".localized : "查看修复步骤".localized) { onRepairSignature(app) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(tint.opacity(0.06))
        .overlay(Rectangle().frame(height: 1).foregroundStyle(tint.opacity(0.2)), alignment: .bottom)
    }
}
