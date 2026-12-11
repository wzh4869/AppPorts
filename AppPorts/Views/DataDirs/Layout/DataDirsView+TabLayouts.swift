import SwiftUI
import AppKit

extension DataDirsView {
    // MARK: - 工具目录 Tab

    var toolDirsContent: some View {
        let visibleItems = filteredDotFolderItems
        let hasActiveTasks = migrationTasks.hasUnfinishedJobs
        return AppAlignedTableContainer {
            VStack(spacing: 0) {
                // 统计栏
                if !dotFolderItems.isEmpty {
                    statsBar(items: visibleItems)
                }

                AppTableColumnHeaderBar(
                    leadingInset: 20,
                    trailingInset: 20,
                    horizontalMargin: 8,
                    topPadding: dotFolderItems.isEmpty ? 8 : 2
                ) {
                    ToolDirListColumns {
                        AppSortableColumnButton(
                            title: "名称".localized,
                            isSelected: toolDirsSort.option == .name,
                            ascending: toolDirsSort.ascending,
                            alignment: .leading
                        ) {
                            toolDirsSort.select(.name)
                        }
                    } size: {
                        AppSortableColumnButton(
                            title: "大小".localized,
                            isSelected: toolDirsSort.option == .size,
                            ascending: toolDirsSort.ascending,
                            alignment: .trailing,
                            showsLeadingDivider: true
                        ) {
                            toolDirsSort.select(.size)
                        }
                    } actions: {
                        Color.clear.frame(height: 1)
                    }
                }

                // 列表
                Group {
                    if isScanning && dotFolderItems.isEmpty {
                        loadingView
                    } else if dotFolderItems.isEmpty {
                        ContentView.EmptyStateView(icon: "folder.badge.questionmark", text: "未发现已知工具目录".localized)
                    } else if visibleItems.isEmpty {
                        let isSearchEmpty = !toolDirsSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if !isSearchEmpty && toolDirsScopeFilter == .migrated {
                            ContentView.EmptyStateView(icon: "server.rack", text: "暂无已迁出的工具目录".localized)
                        } else {
                            ContentView.EmptyStateView(icon: "line.3.horizontal.decrease.circle", text: "没有匹配当前筛选条件的数据目录".localized)
                        }
                    } else {
                        List(selection: $selectedToolDirIDs) {
                            ForEach(Array(visibleItems.enumerated()), id: \.element.id) { indexed in
                                let item = indexed.element
                                let activeJob = hasActiveTasks ? activeJob(for: item) : nil
                                DataDirRowView(
                                    item: item,
                                    isSelected: selectedToolDirIDs.contains(item.id),
                                    onMigrate: { askMigrate($0) },
                                    onRestore: { askRestore($0) },
                                    onManageExistingLink: { askManageExistingLink($0) },
                                    onNormalizeManagedLink: { askNormalizeManagedLink($0) },
                                    onRelinkExternalData: { askRelinkExternalData($0) },
                                    onMountMigrate: { askMountMigrate($0) },
                                    onMount: { performMount($0) },
                                    onUnmount: { performUnmount($0) },
                                    onMountRestore: { askMountRestore($0) },
                                    classicModeActive: classicModeActive,
                                    prefersMountMigration: externalDrivePrefersMountMigration,
                                    activeStatus: activeJob?.badgeStatus,
                                    onViewTask: activeJob.map { job in { migrationTasks.openJobDetail(job) } }
                                )
                                .tag(item.id)
                                .listRowInsets(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
                                .modifier(AppListRowAppearance(
                                    isSelected: selectedToolDirIDs.contains(item.id),
                                    index: indexed.offset
                                ))
                                .modifier(ContentView.RowSeparatorVisibility())
                            }
                        }
                        .listStyle(.plain)
                        .background(AppListSelectionAppearance(onClearSelection: {
                            withAnimation(AppMotion.rowSelection) {
                                selectedToolDirIDs.removeAll()
                            }
                        }))
                        .modifier(ContentView.TransparentListBackground())
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    toolDirsFloatingActionBar(visibleItems: visibleItems)
                }
            }
        }
        .onAppear {
            pruneHiddenToolDirSelections()
            publishToolDirCounts()
        }
        .onChange(of: dotFolderItems) { _ in
            pruneHiddenToolDirSelections()
            publishToolDirCounts()
        }
        .onChange(of: toolDirsScopeFilter) { _ in
            pruneHiddenToolDirSelections()
        }
        .onChange(of: toolDirsSearchText) { _ in
            pruneHiddenToolDirSelections()
            publishToolDirCounts()
        }
        .onChange(of: showZeroByteDirectories) { _ in
            pruneHiddenToolDirSelections()
            publishToolDirCounts()
        }
        .onChange(of: showNonMigratableToolDirectories) { _ in
            pruneHiddenToolDirSelections()
            publishToolDirCounts()
        }
        .onChange(of: isScanning) { _ in publishToolDirCounts() }
    }

    // MARK: - 应用数据 Tab

    var appDirsContent: some View {
        HSplitView {
            // 左侧：应用选择列表
            VStack(spacing: 0) {
                if localApps.isEmpty {
                    if isScanningApps {
                        ContentView.EmptyStateView(icon: "magnifyingglass", text: "正在扫描...".localized)
                    } else {
                        ContentView.EmptyStateView(icon: "app.dashed", text: "无本地应用".localized)
                    }
                } else {
                    let filteredApps = localApps.filter { app in
                        appSearchText.isEmpty || app.displayName.localizedCaseInsensitiveContains(appSearchText) || app.name.localizedCaseInsensitiveContains(appSearchText)
                    }
                    if filteredApps.isEmpty {
                        ContentView.EmptyStateView(icon: "doc.text.magnifyingglass", text: "未找到匹配应用".localized)
                    } else {
                        let orderedApps = AppDataAppListSorter.ordered(
                            filteredApps,
                            mode: appListSortMode,
                            migratedAppDataIDs: migratedAppDataIDs,
                            summaries: appDataSizeSummaries
                        )
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(orderedApps, id: \.id) { app in
                                    let rowSummary = appDataSizeSummaries[app.id]
                                    Button {
                                        withAnimation(AppMotion.rowSelection) {
                                            selectedApp = (selectedApp?.id == app.id) ? nil : app
                                        }
                                    } label: {
                                        AppListRow(
                                            app: app,
                                            isSelected: selectedApp?.id == app.id,
                                            hasMigratedData: migratedAppDataIDs.contains(app.id),
                                            sizeSummary: rowSummary,
                                            isSizing: isBatchSizingApps
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(app.displayName)
                                    .accessibilityValue(AppListRow.accessibilitySizeDescription(for: rowSummary, hasMigratedData: migratedAppDataIDs.contains(app.id)))
                                    .accessibilityAddTraits(selectedApp?.id == app.id ? .isSelected : [])
                                }
                            }
                            .padding(.top, 10)
                            .padding(.bottom, 12)
                            .padding(.horizontal, 12)
                        }
                    }
                }
            }
            .frame(minWidth: 200, maxWidth: 280)
            .frame(maxHeight: .infinity, alignment: .top)
            .onChange(of: selectedApp?.path) { _ in
                requestedRestoredPaths = nil
                selectedAppIsWeChat = false
                directorySearchText = ""
                directoryRevealRequest = nil
                summaryFilter = nil
                if let app = selectedApp { scanLibraryDirs(for: app) }
                else { clearAppDataSelection() }
            }
            .onChange(of: localApps) { newApps in
                let tokens = newApps.map(LocalAppIdentityToken.init)
                guard tokens != lastObservedAppIdentities else { return }
                lastObservedAppIdentities = tokens
                // 重签名/迁移后刷新 selectedApp，避免持有旧的 isResigned 等字段
                // 更新应用展示信息和迁移标记，不因后台列表更新重新扫描数据目录。
                refreshOperationRecords()
                if let selected = selectedApp,
                   let refreshed = newApps.first(where: { $0.path == selected.path }) {
                    selectedApp = refreshed
                }
                let currentIDs = Set(newApps.map(\.id))
                if currentIDs != completedBatchSizedAppIDs,
                   !(isBatchSizingApps && currentIDs == inFlightBatchSizedAppIDs),
                   isVisible, selectedTab == .appDirs {
                    scanAppListSizes(forceSizeRefresh: false)
                }
            }

            // 右侧：关联数据目录
            let hasSelection = selectedApp != nil
            let matchingIDs = hasSelection && !libraryItems.isEmpty ? Set(filteredLibraryItems.map(\.id)) : []
            let groups = hasSelection && !libraryItems.isEmpty ? makeGroupedLibraryItems(matchingIDs: matchingIDs) : []
            let visibleCount = groups.reduce(0) { $0 + DataDirTree.rows(in: $1.items).count }
            let hasActiveTasks = migrationTasks.hasUnfinishedJobs
            VStack(spacing: 0) {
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
                        .font(AppTypography.paneTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        if selectedAppIsWeChat {
                            Toggle("按微信账号单独迁移".localized, isOn: partialWeChatMigrationBinding)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(AppTypography.secondary)
                                .fixedSize()
                        }
                        Spacer(minLength: 8)
                        if let app = selectedApp {
                            AppLiquidGlassGroup(spacing: 6) {
                                HStack(spacing: 6) {
                                    if app.isResigned, !app.needsSignatureAttention, let onRestoreSignature {
                                        AppRowActionButton(
                                            title: "恢复原始签名".localized,
                                            icon: "arrow.counterclockwise",
                                            role: .secondary,
                                            helpText: "恢复选中应用的原始代码签名".localized
                                        ) {
                                            onRestoreSignature(app)
                                        }
                                    }
                                    appDataSortMenu
                                    appDataVisibilityButton
                                    appDataFilterButton
                                }
                            }
                        }
                    }

                    if selectedApp != nil {
                        directorySearchField(visibleCount: visibleCount)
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

                Divider()
                    .opacity(0.6)

                if let app = selectedApp, app.needsSignatureAttention {
                    signatureReplacedBanner(for: app)
                }

                Group {
                    if selectedApp == nil {
                        if isScanningApps {
                            ContentView.EmptyStateView(icon: "magnifyingglass", text: "正在扫描...".localized)
                        } else {
                            ContentView.EmptyStateView(icon: "arrow.left.circle", text: "从左侧选择一个应用".localized)
                        }
                    } else if appDataPermissionIncomplete {
                        VStack(spacing: 12) {
                            Text("权限不完整".localized)
                                .foregroundColor(.secondary)
                            Button("检查访问权限".localized) { showReadinessCheck = true }
                                .buttonStyle(AppToolbarCapsuleButtonStyle())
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
                    } else if matchingIDs.isEmpty {
                        ContentView.EmptyStateView(icon: "line.3.horizontal.decrease.circle", text: "没有匹配当前筛选条件的数据目录".localized)
                    } else {
                        AppDataDirectoryBrowser(
                            groups: groups,
                            matchingItemIDs: matchingIDs,
                            isFiltering: hasActiveAppDataFilters || !directorySearchText.isEmpty,
                            showLockedStructure: showLockedDirectoryStructure,
                            revealRequest: directoryRevealRequest,
                            statusOverride: hasActiveTasks ? { activeJob(for: $0)?.badgeStatus } : nil,
                            actions: directoryOperationButtons
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 340, maxWidth: .infinity)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 辅助子视图

    func signatureReplacedBanner(for app: AppItem) -> some View {
        let accentColor = app.signatureCheckUnavailable ? AppPalette.warning : AppPalette.danger
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield")
                .font(AppIconMetrics.toolbar)
                .foregroundColor(accentColor)
            Text(app.signatureCheckUnavailable
                 ? "暂时无法检查签名。请连接外置盘后重新检查；恢复备份已保留。".localized
                 : "此应用的签名曾被 AppPorts 替换，在 macOS 27 上可能无法正常启动。如果它现在能正常启动，可以暂不处理；无法打开请点击右侧「查看修复步骤」按引导恢复。".localized)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if app.isResigned, let onRestoreSignature {
                AppRowActionButton(
                    title: "恢复原始签名".localized,
                    role: .secondary,
                    helpText: "恢复选中应用的原始代码签名".localized
                ) {
                    onRestoreSignature(app)
                }
            }
            if let onRepairSignature {
                AppRowActionButton(
                    title: app.signatureCheckUnavailable ? "检查签名".localized : "查看修复步骤".localized,
                    role: .primary
                ) {
                    onRepairSignature(app)
                }
            }
        }
        .padding(10)
        .appLiquidGlassCard(cornerRadius: 10, tint: accentColor)
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

}
