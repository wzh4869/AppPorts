import SwiftUI
import AppKit

extension DataDirsView {
    @ViewBuilder
    func statsSummary(
        items: [DataDirItem], allItems: [DataDirItem], readIssues: [DataDirReadIssue], hasIdentityIssue: Bool = false,
        displayedItems: [DataDirItem]? = nil,
        onSelectSummary: ((DataDirTree.SummaryFilter) -> Void)? = nil
    ) -> some View {
        let visibleItems = displayedItems ?? items
        let summary = DataDirSpaceSummary(
            items: visibleItems, allItems: allItems, hasReadIssues: !readIssues.isEmpty, hasIdentityIssue: hasIdentityIssue
        )
        let totalSize = DataDirDisplaySizeSummary(items: allItems,
            hasReadIssues: !readIssues.isEmpty || hasIdentityIssue)
        let linked = items.filter { $0.status == "已链接" }.count
        let mounted = items.filter { DataDirStatus.mountStatuses.contains($0.status) }.count
        let needsNormalization = items.filter { $0.status == "待规范" }.count
        let existingSymlinks = items.filter { $0.status == "现有软链" && !$0.isUserDirectoryLink }.count
        let relinkable = items.filter { $0.status == "待接回" }.count
        if displayedItems != nil {
            let visibleSize = DataDirDisplaySizeSummary(items: visibleItems)
            HStack(spacing: 8) {
                Text("应用数据：".localized + totalSize.sizeText)
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .foregroundColor(totalSize.isIncomplete ? AppPalette.warning : .primary.opacity(0.85))
                statsDotSeparator()
                Text("%lld 个目录".localizedFormat(Int64(visibleItems.count)))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                if visibleItems.count != allItems.count {
                    statsDotSeparator()
                    Text("目录大小：".localized + visibleSize.sizeText)
                        .fontWeight(.medium)
                        .monospacedDigit()
                        .foregroundColor(visibleSize.isIncomplete ? AppPalette.warning : glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle))
                }
                if linked > 0 {
                    statsDotSeparator()
                    summaryNavigationLabel("%lld 个已迁出".localizedFormat(Int64(linked)),
                        color: AppPalette.success,
                        filter: .linked, onSelect: onSelectSummary)
                }
                if mounted > 0 {
                    statsDotSeparator()
                    summaryNavigationLabel("%lld 个已无缝迁出".localizedFormat(Int64(mounted)),
                        color: AppPalette.success,
                        filter: .mounted, onSelect: onSelectSummary)
                }
                if needsNormalization > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个待整理".localizedFormat(Int64(needsNormalization)), color: AppPalette.warning)
                }
                if existingSymlinks > 0 {
                    statsDotSeparator()
                    summaryNavigationLabel("%lld 个已有快捷指向".localizedFormat(Int64(existingSymlinks)),
                        color: .secondary,
                        filter: .existingSymlink, onSelect: onSelectSummary)
                }
                if relinkable > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个待恢复连接".localizedFormat(Int64(relinkable)), color: AppPalette.warning)
                }
                Spacer()
            }
            .font(AppTypography.secondary)
        } else {
            let migratedCount = linked + mounted
            let visibleSize = DataDirDisplaySizeSummary(items: visibleItems, hasReadIssues: !readIssues.isEmpty)
            HStack(spacing: 8) {
                Text("%lld 个目录".localizedFormat(Int64(visibleItems.count)))
                    .monospacedDigit()
                    .foregroundColor(.secondary)

                if summary.isIncomplete {
                    statsDotSeparator()
                    toolDirStatusBadge("空间统计不完整".localized, color: AppPalette.warning)
                } else if summary.isCalculating {
                    statsDotSeparator()
                    Text("计算中...".localized)
                        .foregroundColor(.secondary)
                } else if !visibleItems.isEmpty {
                    if visibleSize.isCalculating && visibleSize.bytes == 0 {
                        statsDotSeparator()
                        Text("计算中...".localized)
                            .foregroundColor(.secondary)
                    } else {
                        statsDotSeparator()
                        Text(visibleSize.sizeText)
                            .fontWeight(.medium)
                            .monospacedDigit()
                            .foregroundColor(.primary.opacity(0.85))
                    }
                    if summary.reclaimableBytes > 0 {
                        statsDotSeparator()
                        Text(LocalizedByteCountFormatter.string(fromByteCount: summary.reclaimableBytes, allowedUnits: [.mb, .gb]) + " 可释放".localized)
                            .fontWeight(.medium)
                            .monospacedDigit()
                            .foregroundColor(glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle))
                            .help("原件仍保留，清理后才会释放空间。".localized)
                    }
                }

                if migratedCount > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个已迁出".localizedFormat(Int64(migratedCount)), color: AppPalette.success)
                }
                if needsNormalization > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个待整理".localizedFormat(Int64(needsNormalization)), color: AppPalette.warning)
                }
                if existingSymlinks > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个已有快捷指向".localizedFormat(Int64(existingSymlinks)), color: .secondary)
                }
                if relinkable > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个待恢复连接".localizedFormat(Int64(relinkable)), color: AppPalette.warning)
                }
                Spacer()
            }
            .font(AppTypography.secondary)
        }
    }

    func statsDotSeparator() -> some View {
        Text(verbatim: "·")
            .foregroundColor(.secondary.opacity(0.45))
    }

    func toolDirStatusBadge(_ title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    func summaryNavigationLabel(_ title: String, color: Color,
                                        filter: DataDirTree.SummaryFilter, onSelect: ((DataDirTree.SummaryFilter) -> Void)?) -> some View {
        let content = HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .monospacedDigit()
                .foregroundColor(summaryFilter == filter ? color : .secondary)
        }
        if let onSelect {
            Button { onSelect(filter) } label: {
                content
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(color.opacity(summaryFilter == filter ? 0.12 : 0)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }

    func activeJob(for item: DataDirItem) -> MigrationJob? {
        var urls = [item.path] + item.weChatSplitMembers.map(\.path)
        if let target = item.linkedDestination { urls.append(target) }
        return migrationTasks.activeJob(overlappingSubject: urls)
    }

    func directoryOperationButtons(for item: DataDirItem) -> DataDirOperationButtons {
        DataDirOperationButtons(
            item: item,
            onMigrate: askMigrate,
            onRestore: askRestore,
            onManageExistingLink: askManageExistingLink,
            onNormalizeManagedLink: askNormalizeManagedLink,
            onRelinkExternalData: askRelinkExternalData,
            onMountMigrate: askMountMigrate,
            onMount: { performMount($0) },
            onUnmount: performUnmount,
            onMountRestore: askMountRestore,
            onChooseMigrationMode: askChooseMigrationMode,
            classicModeActive: classicModeActive,
            prefersMountMigration: externalDrivePrefersMountMigration,
            inline: true,
            onViewTask: activeJob(for: item).map { job in { migrationTasks.openJobDetail(job) } }
        )
    }

    func selectSummaryFilter(_ filter: DataDirTree.SummaryFilter) {
        summaryFilter = summaryFilter == filter ? nil : filter
        directoryRevealRequest = summaryFilter.map { selected in
            .init(itemIDs: Set(summaryBaseLibraryItems.filter { selected.matches($0) }.map(\.id)))
        }
    }

    var summaryBaseLibraryItems: [DataDirItem] {
        libraryItems.filter(matchesAppDataFilters)
    }

    var filteredLibraryItems: [DataDirItem] {
        summaryBaseLibraryItems.filter { summaryFilter?.matches($0) ?? true }
    }

    func isToolDirMigrated(_ item: DataDirItem) -> Bool {
        item.status == DataDirStatus.linked
            || DataDirStatus.mountStatuses.contains(item.status)
            || item.status == DataDirStatus.needsNormalization
            || (item.status == DataDirStatus.existingSymlink && !item.isUserDirectoryLink)
            || item.status == DataDirStatus.pendingRelink
    }

    var baseVisibleDotFolderItems: [DataDirItem] {
        let query = toolDirsSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return dotFolderItems.filter { item in
            item.matchesToolDirectoryVisibility(
                showZeroByteDirectories: showZeroByteDirectories,
                showNonMigratableDirectories: showNonMigratableToolDirectories
            )
            && (query.isEmpty
                || item.name.localizedCaseInsensitiveContains(query)
                || item.path.path.localizedCaseInsensitiveContains(query)
                || item.description.localizedCaseInsensitiveContains(query))
        }
    }

    func publishToolDirCounts() {
        guard !(isScanning && dotFolderItems.isEmpty) else {
            onToolDirCountsChanged?(nil, nil)
            return
        }
        let visible = baseVisibleDotFolderItems
        let migrated = visible.filter(isToolDirMigrated).count
        let local = visible.count - migrated
        onToolDirCountsChanged?(local, migrated)
    }

    var cachedOrderedLeftPaneApps: [AppItem] {
        let migratedFromSummaries = Set(appDataSizeSummaries.compactMap { $0.value.hasMigratedItems ? $0.key : nil })
        let key = DataDirsRenderCache.LeftAppsKey(
            localApps: localApps, searchText: appSearchText, scope: appDataScopeFilter,
            mode: appListSortMode, migratedIDs: migratedAppDataIDs,
            sizeSummaries: appListSortMode == .size ? appDataSizeSummaries : nil,
            migratedFromSummaries: migratedFromSummaries, localeIdentifier: locale.identifier
        )
        return renderCache.resolveLeftApps(key: key) {
            AppDataAppListSorter.filteredAndOrdered(
                localApps, searchText: appSearchText, scope: appDataScopeFilter,
                mode: appListSortMode, migratedAppDataIDs: migratedAppDataIDs, summaries: appDataSizeSummaries
            )
        }
    }

    var filteredDotFolderItems: [DataDirItem] {
        let key = DataDirsRenderCache.DotFoldersKey(
            items: dotFolderItems, searchText: toolDirsSearchText, scope: toolDirsScopeFilter,
            sort: toolDirsSort, showZero: showZeroByteDirectories,
            showNonMigratable: showNonMigratableToolDirectories, localeIdentifier: locale.identifier
        )
        return renderCache.resolveDotFolders(key: key) {
            let scoped = baseVisibleDotFolderItems.filter { item in
                toolDirsScopeFilter == .local ? !isToolDirMigrated(item) : isToolDirMigrated(item)
            }
            return sortDotFolderItems(scoped, sorting: toolDirsSort)
        }
    }

    func sortDotFolderItems(_ items: [DataDirItem], sorting: ToolDirListSort) -> [DataDirItem] {
        items.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch sorting.option {
            case .name:
                comparison = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                let lhsMeasured = lhs.size != nil; let rhsMeasured = rhs.size != nil
                if lhsMeasured != rhsMeasured { return lhsMeasured }
                comparison = lhs.sizeBytes == rhs.sizeBytes ? .orderedSame
                    : (lhs.sizeBytes < rhs.sizeBytes ? .orderedAscending : .orderedDescending)
            }
            if comparison != .orderedSame {
                return sorting.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
            }
            if lhs.isMigrationDiscouraged != rhs.isMigrationDiscouraged { return !lhs.isMigrationDiscouraged }
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// 链接状态优先级：已链接、挂载迁移、待规范、现有软链优先展示
    var statusPriority: [String] { ["已链接", "已挂载", "待挂载", "等待解锁", "卷丢失", "待完成", "待规范", "现有软链", "用户目录入口", "待接回", DataDirStatus.restored, "本地", "未找到"] }

    func statusSortKey(_ status: String) -> Int {
        statusPriority.firstIndex(of: status) ?? statusPriority.count
    }

    var sortedFilteredLibraryItems: [DataDirItem] {
        sortedLibraryItems.filter { matchesAppDataFilters($0) && (summaryFilter?.matches($0) ?? true) }
    }

    var sortedLibraryItems: [DataDirItem] {
        let key = DataDirsRenderCache.LibraryKey(
            items: libraryItems, sortMode: selectedAppDataSortMode, localeIdentifier: locale.identifier
        )
        return renderCache.resolveLibrary(key: key) {
            switch selectedAppDataSortMode {
            case .defaultOrder:
                return libraryItems.sorted { lhs, rhs in
                    let lhsKey = statusSortKey(lhs.displayedStatus)
                    let rhsKey = statusSortKey(rhs.displayedStatus)
                    if lhsKey != rhsKey { return lhsKey < rhsKey }
                    if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
                    return lhs.path.lastPathComponent.localizedStandardCompare(rhs.path.lastPathComponent) == .orderedAscending
                }
            case .size:
                return libraryItems.sorted { lhs, rhs in
                    if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
                    return lhs.path.lastPathComponent.localizedStandardCompare(rhs.path.lastPathComponent) == .orderedAscending
                }
            case .alphabetical:
                return libraryItems.sorted { lhs, rhs in
                    lhs.path.lastPathComponent.localizedStandardCompare(rhs.path.lastPathComponent) == .orderedAscending
                }
            }
        }
    }

    var groupedLibraryItems: [DataDirGroup] {
        let matchingIDs = Set(filteredLibraryItems.map(\.id))
        return makeGroupedLibraryItems(matchingIDs: matchingIDs)
    }

    func makeGroupedLibraryItems(matchingIDs: Set<String>) -> [DataDirGroup] {
        let groups = Dictionary(grouping: sortedLibraryItems, by: \.type)
        return DataDirType.allCases.compactMap { type in
            guard let items = groups[type] else { return nil }
            let tree = summaryFilter.map { filter in
                DataDirTree.summaryTree(from: items.filter { matchingIDs.contains($0.id) }, filter: filter)
            } ?? DataDirTree.visibleTree(from: items,
                                              showZeroByteDirectories: showZeroByteDirectories,
                                              showLockedStructure: showLockedDirectoryStructure,
                                              matchingIDs: matchingIDs,
                                              showNonMigratableDirectories: showNonMigratableDirectories)
            return tree.isEmpty ? nil : DataDirGroup(type: type, items: tree)
        }
    }

    var visibleLibraryItemCount: Int {
        groupedLibraryItems.reduce(0) { count, group in
            count + DataDirTree.rows(in: group.items).count
        }
    }

    var hasActiveAppDataFilters: Bool {
        summaryFilter != nil || !selectedPriorityFilters.isEmpty || !selectedStatusFilters.isEmpty || !selectedTypeFilters.isEmpty
    }

    var activeAppDataFilterCount: Int {
        selectedPriorityFilters.count + selectedStatusFilters.count + selectedTypeFilters.count + (summaryFilter == nil ? 0 : 1)
    }

    var activeAppDataFilterLabels: [String] {
        var labels: [String] = []
        if let summaryFilter {
            switch summaryFilter {
            case .linked: labels.append("已迁出".localized)
            case .mounted: labels.append("标准无缝模式".localized)
            case .existingSymlink: labels.append("已有快捷指向".localized)
            }
        }
        labels.append(contentsOf: DataDirPriority.allCases.filter(selectedPriorityFilters.contains).map(\.localizedTitle))
        labels.append(contentsOf: appDataStatusOrder.filter(selectedStatusFilters.contains).map(filterStatusTitle(for:)))
        labels.append(contentsOf: appDataFilterTypes.filter(selectedTypeFilters.contains).map(\.localizedTitle))
        return labels
    }

    func filterStatusTitle(for status: String) -> String {
        switch status {
        case "已挂载": return "已迁出（无缝模式）".localized
        case "已链接": return "已迁出（快捷方式）".localized
        default: return DataDirStatus.localized(status)
        }
    }

    var appDataFilterTypes: [DataDirType] {
        DataDirType.allCases.filter { $0 != .dotFolder && $0 != .custom }
    }

    func matchesAppDataFilters(_ item: DataDirItem) -> Bool {
        if selectedAppIsWeChat, partialWeChatMigrationEnabled,
           !selectedWeChatPolicy.isAccount(item.path) { return false }
        let query = directorySearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchesSearch = query.isEmpty || item.path.path.localizedStandardContains(query)
            || item.name.localizedStandardContains(query) || item.description.localizedStandardContains(query)
        return matchesSearch && (selectedPriorityFilters.isEmpty || selectedPriorityFilters.contains(item.priority))
            && (selectedStatusFilters.isEmpty || selectedStatusFilters.contains(item.displayedStatus))
            && (selectedTypeFilters.isEmpty || selectedTypeFilters.contains(item.type))
            && item.matchesVisibility(showZeroByteDirectories: showZeroByteDirectories,
                                      showNonMigratableDirectories: showNonMigratableDirectories)
    }

    func clearAppDataFilters() {
        summaryFilter = nil
        directoryRevealRequest = nil
        selectedPriorityFilters.removeAll()
        selectedStatusFilters.removeAll()
        selectedTypeFilters.removeAll()
    }

    func priorityFilterBinding(_ priority: DataDirPriority) -> Binding<Bool> {
        Binding(
            get: { selectedPriorityFilters.contains(priority) },
            set: { if $0 { selectedPriorityFilters.insert(priority) } else { selectedPriorityFilters.remove(priority) } }
        )
    }

    func statusFilterBinding(_ status: String) -> Binding<Bool> {
        Binding(
            get: { selectedStatusFilters.contains(status) },
            set: { if $0 { selectedStatusFilters.insert(status) } else { selectedStatusFilters.remove(status) } }
        )
    }

    func typeFilterBinding(_ type: DataDirType) -> Binding<Bool> {
        Binding(
            get: { selectedTypeFilters.contains(type) },
            set: { if $0 { selectedTypeFilters.insert(type) } else { selectedTypeFilters.remove(type) } }
        )
    }

    var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("扫描中...".localized)
                .font(AppTypography.secondary)
                .foregroundColor(.secondary)
        }
    }

}
