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
                    .foregroundColor(totalSize.isIncomplete ? .orange : .primary.opacity(0.82))
                statsDotSeparator()
                Text("%lld 个目录".localizedFormat(Int64(visibleItems.count)))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                if visibleItems.count != allItems.count {
                    statsDotSeparator()
                    Text("目录大小：".localized + visibleSize.sizeText)
                        .fontWeight(.medium)
                        .monospacedDigit()
                        .foregroundColor(visibleSize.isIncomplete ? .orange : .accentColor)
                }
                if linked > 0 {
                    statsDotSeparator()
                    summaryNavigationLabel("%lld 个已链接".localizedFormat(Int64(linked)),
                        color: .green,
                        filter: .linked, onSelect: onSelectSummary)
                }
                if mounted > 0 {
                    statsDotSeparator()
                    summaryNavigationLabel("%lld 个挂载迁移".localizedFormat(Int64(mounted)),
                        color: .purple,
                        filter: .mounted, onSelect: onSelectSummary)
                }
                if needsNormalization > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个待整理".localizedFormat(Int64(needsNormalization)), color: .mint)
                }
                if existingSymlinks > 0 {
                    statsDotSeparator()
                    summaryNavigationLabel("%lld 个现有软链".localizedFormat(Int64(existingSymlinks)),
                        color: .teal,
                        filter: .existingSymlink, onSelect: onSelectSummary)
                }
                if relinkable > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个待接回".localizedFormat(Int64(relinkable)), color: .indigo)
                }
                Spacer()
            }
            .font(.system(size: 12))
        } else {
            HStack(spacing: 8) {
                Text("%lld 个目录".localizedFormat(Int64(visibleItems.count)))
                    .monospacedDigit()
                    .foregroundColor(.secondary)

                if summary.isIncomplete {
                    statsDotSeparator()
                    toolDirStatusBadge("空间统计不完整".localized, color: .orange)
                } else if summary.isCalculating {
                    statsDotSeparator()
                    Text("计算中...".localized)
                        .foregroundColor(.secondary)
                } else if summary.reclaimableBytes > 0 {
                    statsDotSeparator()
                    Text(LocalizedByteCountFormatter.string(fromByteCount: summary.reclaimableBytes, allowedUnits: [.mb, .gb]) + " 可释放".localized)
                        .fontWeight(.medium)
                        .monospacedDigit()
                        .foregroundColor(.accentColor)
                        .help("原件仍保留，清理后才会释放空间。".localized)
                }

                if linked > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个已链接".localizedFormat(Int64(linked)), color: .green)
                }
                if mounted > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个挂载迁移".localizedFormat(Int64(mounted)), color: .purple)
                }
                if needsNormalization > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个待整理".localizedFormat(Int64(needsNormalization)), color: .mint)
                }
                if existingSymlinks > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个现有软链".localizedFormat(Int64(existingSymlinks)), color: .teal)
                }
                if relinkable > 0 {
                    statsDotSeparator()
                    toolDirStatusBadge("%lld 个待接回".localizedFormat(Int64(relinkable)), color: .indigo)
                }
                Spacer()
            }
            .font(.system(size: 12))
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

    var filteredDotFolderItems: [DataDirItem] {
        let query = toolDirsSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return dotFolderItems.filter {
            $0.matchesToolDirectoryVisibility(showZeroByteDirectories: showZeroByteDirectories,
                                               showNonMigratableDirectories: showNonMigratableToolDirectories)
                && (query.isEmpty
                    || $0.name.localizedCaseInsensitiveContains(query)
                    || $0.path.path.localizedCaseInsensitiveContains(query)
                    || $0.description.localizedCaseInsensitiveContains(query))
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
        switch selectedAppDataSortMode {
        case .defaultOrder:
            // 已迁移路径在前，然后按大小降序
            return libraryItems.sorted { lhs, rhs in
                let lhsKey = statusSortKey(lhs.displayedStatus)
                let rhsKey = statusSortKey(rhs.displayedStatus)
                if lhsKey != rhsKey { return lhsKey < rhsKey }
                if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
                return lhs.path.lastPathComponent.localizedStandardCompare(rhs.path.lastPathComponent) == .orderedAscending
            }
        case .size:
            return libraryItems.sorted { lhs, rhs in
                if lhs.sizeBytes != rhs.sizeBytes {
                    return lhs.sizeBytes > rhs.sizeBytes
                }
                return lhs.path.lastPathComponent.localizedStandardCompare(rhs.path.lastPathComponent) == .orderedAscending
            }
        case .alphabetical:
            return libraryItems.sorted { lhs, rhs in
                lhs.path.lastPathComponent.localizedStandardCompare(rhs.path.lastPathComponent) == .orderedAscending
            }
        }
    }

    var groupedLibraryItems: [DataDirGroup] {
        let matchingIDs = Set(filteredLibraryItems.map(\.id))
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
            case .linked: labels.append("已链接".localized)
            case .mounted: labels.append("挂载迁移".localized)
            case .existingSymlink: labels.append("现有软链".localized)
            }
        }
        labels.append(contentsOf: DataDirPriority.allCases.filter(selectedPriorityFilters.contains).map(\.localizedTitle))
        labels.append(contentsOf: appDataStatusOrder.filter(selectedStatusFilters.contains).map(DataDirStatus.localized))
        labels.append(contentsOf: appDataFilterTypes.filter(selectedTypeFilters.contains).map(\.localizedTitle))
        return labels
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
            set: { isSelected in
                if isSelected {
                    selectedPriorityFilters.insert(priority)
                } else {
                    selectedPriorityFilters.remove(priority)
                }
            }
        )
    }

    func statusFilterBinding(_ status: String) -> Binding<Bool> {
        Binding(
            get: { selectedStatusFilters.contains(status) },
            set: { isSelected in
                if isSelected {
                    selectedStatusFilters.insert(status)
                } else {
                    selectedStatusFilters.remove(status)
                }
            }
        )
    }

    func typeFilterBinding(_ type: DataDirType) -> Binding<Bool> {
        Binding(
            get: { selectedTypeFilters.contains(type) },
            set: { isSelected in
                if isSelected {
                    selectedTypeFilters.insert(type)
                } else {
                    selectedTypeFilters.remove(type)
                }
            }
        )
    }

    var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("扫描中...".localized)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

}
