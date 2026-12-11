import SwiftUI
import AppKit

@MainActor
final class HomeListRenderCache: ObservableObject {
    struct Key: Equatable {
        let apps: [AppItem]; let pendingIDs: Set<String>; let searchText: String
        let filterState: AppListFilterState; let localAppFilter: ContentView.LocalAppFilter
        let sort: ContentView.AppListSort; let updateContext: UpdateRecommendationContext; let localeIdentifier: String
    }

    struct Snapshot {
        let filteredApps: [AppItem]; let entries: [AppListEntry]; let sizeHeaderText: String?
    }

    private var localKey: Key?; private var localSnapshot: Snapshot?
    private var externalKey: Key?; private var externalSnapshot: Snapshot?

    func resolve(isLocal: Bool, key: Key, compute: () -> [AppItem]) -> Snapshot {
        if isLocal, let localKey, let localSnapshot, localKey == key { return localSnapshot }
        if !isLocal, let externalKey, let externalSnapshot, externalKey == key { return externalSnapshot }
        let filtered = compute()
        let snapshot = Snapshot(
            filteredApps: filtered,
            entries: filtered.enumerated().map { AppListEntry(app: $0.element, index: $0.offset) },
            sizeHeaderText: AppListDisplaySizeSummary(apps: filtered).headerText
        )
        if isLocal { localKey = key; localSnapshot = snapshot } else { externalKey = key; externalSnapshot = snapshot }
        return snapshot
    }
}

extension ContentView {
    // MARK: - 过滤逻辑

    var localBaseApps: [AppItem] {
        let rows = localApps.isEmpty ? localScanState.preview : localApps
        return localAppFilter == .signatureReplaced ? rows.filter(\.signatureReplaced) : rows
    }

    var externalBaseApps: [AppItem] {
        externalApps.isEmpty ? externalScanState.preview : externalApps
    }

    var matchingLocalAppCount: Int {
        localBaseApps.reduce(into: 0) { count, app in
            if matchesAppListFilters(app, pane: .local, pendingIDs: localScanState.pendingIDs) { count += 1 }
        }
    }

    var matchingExternalAppCount: Int {
        externalBaseApps.reduce(into: 0) { count, app in
            if matchesAppListFilters(app, pane: .external, pendingIDs: externalScanState.pendingIDs) { count += 1 }
        }
    }

    private func cachedPaneSnapshot(isLocal: Bool) -> HomeListRenderCache.Snapshot {
        let base = isLocal ? localBaseApps : externalBaseApps
        let pendingIDs = isLocal ? localScanState.pendingIDs : externalScanState.pendingIDs
        let pane: AppsPaneMode = isLocal ? .local : .external
        let sort = isLocal ? localAppSort : externalAppSort
        let key = HomeListRenderCache.Key(
            apps: base,
            pendingIDs: pendingIDs,
            searchText: searchText,
            filterState: appFilterState,
            localAppFilter: isLocal ? localAppFilter : .all,
            sort: sort,
            updateContext: updateRecommendationContext,
            localeIdentifier: locale.identifier
        )
        return homeListRenderCache.resolve(isLocal: isLocal, key: key) {
            let filtered = base.filter { matchesAppListFilters($0, pane: pane, pendingIDs: pendingIDs) }
            return sortApps(filtered, sorting: sort, pane: pane)
        }
    }

    var filteredLocalApps: [AppItem] {
        cachedPaneSnapshot(isLocal: true).filteredApps
    }

    var filteredExternalApps: [AppItem] {
        cachedPaneSnapshot(isLocal: false).filteredApps
    }

    func matchesSearchText(_ app: AppItem) -> Bool {
        searchText.isEmpty || app.displayName.localizedCaseInsensitiveContains(searchText)
            || app.name.localizedCaseInsensitiveContains(searchText)
    }

    func matchesAppListFilters(_ app: AppItem, pane: AppsPaneMode, pendingIDs: Set<String>) -> Bool {
        guard matchesSearchText(app) else { return false }
        return appFilterState.matches(
            app,
            pane: pane,
            isPendingPreview: pendingIDs.contains(app.id),
            updateContext: updateRecommendationContext
        )
    }

    func statusSortRank(for app: AppItem, pane: AppsPaneMode) -> Int {
        switch pane {
        case .local:
            switch app.status {
            case AppStatus.orphanedLink: return 0
            case AppStatus.pendingMoveOut: return 1
            case AppStatus.linked: return 2
            default: return 3
            }
        case .external:
            return app.status == AppStatus.linked ? 1 : 0
        }
    }

    func sortApps(_ apps: [AppItem], sorting: AppListSort, pane: AppsPaneMode = .local) -> [AppItem] {
        apps.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch sorting.option {
            case .name:
                comparison = lhs.displayName.localizedStandardCompare(rhs.displayName)
            case .status:
                let lhsRank = statusSortRank(for: lhs, pane: pane)
                let rhsRank = statusSortRank(for: rhs, pane: pane)
                comparison = lhsRank == rhsRank ? .orderedSame
                    : (lhsRank < rhsRank ? .orderedAscending : .orderedDescending)
            case .size:
                comparison = lhs.sizeBytes == rhs.sizeBytes ? .orderedSame
                    : (lhs.sizeBytes < rhs.sizeBytes ? .orderedAscending : .orderedDescending)
            }
            if comparison == .orderedSame {
                let nameOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
                return nameOrder == .orderedSame ? lhs.id < rhs.id : nameOrder == .orderedAscending
            }
            return sorting.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
    }

    func appListColumnHeader(sorting: Binding<AppListSort>, columnTrailingInset: CGFloat) -> some View {
        AppTableColumnHeaderBar(
            leadingInset: 12,
            trailingInset: max(0, columnTrailingInset - 12),
            horizontalMargin: 4,
            topPadding: 2
        ) {
            AppMigrationListColumns {
                AppSortableColumnButton(
                    title: "名称".localized,
                    isSelected: sorting.wrappedValue.option == .name,
                    ascending: sorting.wrappedValue.ascending,
                    alignment: .leading
                ) {
                    sorting.wrappedValue.select(.name)
                }
            } status: {
                AppSortableColumnButton(
                    title: "状态".localized,
                    isSelected: sorting.wrappedValue.option == .status,
                    ascending: sorting.wrappedValue.ascending,
                    alignment: .leading,
                    showsLeadingDivider: true
                ) {
                    sorting.wrappedValue.select(.status)
                }
            } size: {
                AppSortableColumnButton(
                    title: "大小".localized,
                    isSelected: sorting.wrappedValue.option == .size,
                    ascending: sorting.wrappedValue.ascending,
                    alignment: .trailing,
                    showsLeadingDivider: true
                ) {
                    sorting.wrappedValue.select(.size)
                }
            } actions: {
                Color.clear.frame(height: 1)
            }
        }
    }

    // MARK: - 应用迁移单列无界双视图（本地 / 外部）

    func localAppsPane(columnTrailingInset: CGFloat, nameLineLimit: Int) -> some View {
        let snapshot = cachedPaneSnapshot(isLocal: true)
        let entries = snapshot.entries
        let sizeSummary = snapshot.sizeHeaderText
        return AppAlignedTableContainer {
            VStack(spacing: 0) {
            AppPaneHeader(
                title: "Mac 本地应用".localized,
                subtitle: localAppsSubtitle,
                countText: "%lld 个应用".localizedFormat(Int64(entries.count)),
                sizeSummary: sizeSummary,
                addHelp: "选择要额外扫描的应用目录".localized,
                onAdd: addCustomLocalScanPath,
                accessory: customLocalScanPaths.isEmpty ? nil : AnyView(localScanSourcesMenu)
            )

            if localAppFilter == .signatureReplaced {
                signatureReplacedFilterBanner
            }

            appListColumnHeader(sorting: $localAppSort, columnTrailingInset: columnTrailingInset)

            Group {
                if entries.isEmpty {
                    if localScanState.isScanning && localApps.isEmpty {
                        AppEmptyStateView(icon: "magnifyingglass", title: "正在扫描...".localized)
                    } else if appFilterState.activeCount(for: .local) > 0 {
                        AppEmptyStateView(icon: "doc.text.magnifyingglass", title: "未找到匹配应用".localized) {
                            Button("清除筛选".localized) {
                                appFilterState.clearAll()
                            }
                            .buttonStyle(AppToolbarCapsuleButtonStyle())
                        }
                    } else {
                        AppEmptyStateView(icon: "doc.text.magnifyingglass", title: "未找到匹配应用".localized)
                    }
                } else {
                    let hasActiveTasks = migrationTasks.hasUnfinishedJobs
                    List(selection: $selectedLocalApps) {
                        ForEach(entries) { entry in
                            let app = entry.app
                            let activeJob = hasActiveTasks ? activeJob(for: app) : nil
                            AppRowView(
                                app: app,
                                pane: .local,
                                nameLineLimit: nameLineLimit,
                                showsStatus: !localScanState.pendingIDs.contains(entry.id),
                                showDeleteLinkButton: true,
                                onDeleteLink: confirmDeleteLink,
                                onResign: { performSingleResign(app: $0) },
                                onRestoreSignature: performRestoreSignature,
                                onMoveOutWholeSymlink: performMoveOutWholeSymlink,
                                onRepairDock: performRepairDockShortcuts,
                                onRepairSignature: { signatureRepairApp = $0 },
                                activeTaskStatus: activeJob?.badgeStatus,
                                onViewTask: activeJob.map { job in { migrationTasks.openJobDetail(job) } }
                            )
                            .disabled(localApps.isEmpty)
                            .tag(entry.id)
                            .listRowInsets(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
                            .modifier(AppListRowAppearance(
                                isSelected: selectedLocalApps.contains(entry.id),
                                index: entry.index
                            ))
                            .modifier(RowSeparatorVisibility())
                        }
                    }
                    .listStyle(.plain)
                    .background(AppListSelectionAppearance(onClearSelection: {
                        withAnimation(AppMotion.rowSelection) {
                            selectedLocalApps.removeAll()
                        }
                    }))
                    .modifier(TransparentListBackground())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                AppPaneActionBar(animationToken: selectedLocalApps.count) {
                    if !selectedLocalApps.isEmpty {
                        AppPaneSelectionChip(
                            text: "%lld 个应用".localizedFormat(Int64(selectedLocalApps.count)),
                            onClear: { selectedLocalApps.removeAll() }
                        )
                    }
                } trailing: {
                    Button(action: performMoveOut) {
                        HStack(spacing: 6) {
                            Text(getMoveButtonTitle())
                            Image(systemName: "arrow.right")
                                .font(AppIconMetrics.action)
                        }
                        .frame(minWidth: 108)
                    }
                    .buttonStyle(AppListPrimaryButtonStyle())
                    .disabled(!canMoveOut)
                }
            }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func externalAppsPane(columnTrailingInset: CGFloat, nameLineLimit: Int) -> some View {
        let snapshot = cachedPaneSnapshot(isLocal: false)
        let entries = snapshot.entries
        let sizeSummary: String? = externalDriveURL == nil ? nil : snapshot.sizeHeaderText
        return AppAlignedTableContainer {
            VStack(spacing: 0) {
            AppPaneHeader(
                title: "外部应用库".localized,
                subtitle: externalDriveURL?.path ?? "未选择".localized,
                countText: externalDriveURL == nil ? nil : "%lld 个应用".localizedFormat(Int64(entries.count)),
                sizeSummary: sizeSummary
            )

            if externalDriveURL != nil {
                appListColumnHeader(sorting: $externalAppSort, columnTrailingInset: columnTrailingInset)
            }

            Group {
                if externalDriveURL == nil {
                    AppEmptyStateView(
                        icon: "server.rack",
                        title: "请选择外部存储路径".localized
                    ) {
                        AppLiquidGlassGroup(spacing: 10) {
                            HStack(spacing: 10) {
                                Button("选择文件夹".localized) {
                                    _ = openPanelForExternalDrive()
                                }
                                .buttonStyle(AppToolbarCapsuleButtonStyle(isAccent: true))

                                AppLibraryImageControls(
                                    onReady: { externalDriveURL = $0 },
                                    onUseDirectory: applyExternalDriveSelection
                                )
                                .padding(.horizontal, 13)
                                .frame(height: AppMetrics.toolbarControlHeight)
                                .appLiquidGlassCapsule(interactive: true)
                            }
                        }
                        .padding(.top, 4)
                    }
                } else if entries.isEmpty {
                    if externalScanState.isScanning && externalApps.isEmpty {
                        AppEmptyStateView(icon: "magnifyingglass", title: "正在扫描...".localized)
                    } else if !externalApps.isEmpty || !searchText.isEmpty {
                        if appFilterState.activeCount(for: .external) > 0 {
                            AppEmptyStateView(icon: "doc.text.magnifyingglass", title: "未找到匹配应用".localized) {
                                Button("清除筛选".localized) {
                                    appFilterState.clearAll()
                                }
                                .buttonStyle(AppToolbarCapsuleButtonStyle())
                            }
                        } else {
                            AppEmptyStateView(icon: "doc.text.magnifyingglass", title: "未找到匹配应用".localized)
                        }
                    } else {
                        AppEmptyStateView(icon: "server.rack", title: "暂无已迁出的应用".localized)
                    }
                } else {
                    let hasActiveTasks = migrationTasks.hasUnfinishedJobs
                    List(selection: $selectedExternalApps) {
                        ForEach(entries) { entry in
                            let app = entry.app
                            let activeJob = hasActiveTasks ? activeJob(for: app) : nil
                            AppRowView(
                                app: app,
                                pane: .external,
                                nameLineLimit: nameLineLimit,
                                showsStatus: !externalScanState.pendingIDs.contains(entry.id),
                                showDeleteLinkButton: false,
                                onDeleteLink: confirmDeleteLink,
                                onResign: { performSingleResign(app: $0) },
                                onRestoreSignature: performRestoreSignature,
                                onRepairSignature: { signatureRepairApp = $0 },
                                activeTaskStatus: activeJob?.badgeStatus,
                                onViewTask: activeJob.map { job in { migrationTasks.openJobDetail(job) } }
                            )
                            .disabled(externalApps.isEmpty)
                            .tag(entry.id)
                            .listRowInsets(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
                            .modifier(AppListRowAppearance(
                                isSelected: selectedExternalApps.contains(entry.id),
                                index: entry.index
                            ))
                            .modifier(RowSeparatorVisibility())
                        }
                    }
                    .listStyle(.plain)
                    .background(AppListSelectionAppearance(onClearSelection: {
                        withAnimation(AppMotion.rowSelection) {
                            selectedExternalApps.removeAll()
                        }
                    }))
                    .modifier(TransparentListBackground())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if externalDriveURL != nil {
                    AppPaneActionBar(animationToken: selectedExternalApps.count) {
                        if !selectedExternalApps.isEmpty {
                            AppPaneSelectionChip(
                                text: "%lld 个应用".localizedFormat(Int64(selectedExternalApps.count)),
                                onClear: { selectedExternalApps.removeAll() }
                            )
                        }
                    } trailing: {
                        Button(action: performBatchMoveBack) {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(AppIconMetrics.action)
                                Text(getMoveBackButtonTitle())
                            }
                            .frame(minWidth: 96)
                        }
                        .buttonStyle(AppListPrimaryButtonStyle())
                        .disabled(!canMoveBack)

                        Button(action: performLinkIn) {
                            HStack(spacing: 5) {
                                Image(systemName: "link")
                                    .font(AppIconMetrics.action)
                                Text(getLinkButtonTitle())
                            }
                            .frame(minWidth: 96)
                        }
                        .buttonStyle(AppListPrimaryButtonStyle())
                        .disabled(!canLinkIn)
                    }
                }
            }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var signatureReplacedFilterBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield")
                .font(AppIconMetrics.toolbar)
                .foregroundColor(AppPalette.danger)
            Text("只显示签名已被替换的应用".localized)
                .font(AppTypography.secondary)
            Spacer()
            AppRowActionButton(title: "显示全部".localized, role: .secondary) {
                localAppFilter = .all
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .appLiquidGlassCard(cornerRadius: 10, tint: AppPalette.danger)
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }
}
