import SwiftUI
import AppKit

extension DataDirsView {
    var directorySearchField: some View {
        directorySearchField(visibleCount: visibleLibraryItemCount)
    }

    func directorySearchField(visibleCount: Int) -> some View {
        AppInlineSearchField(
            placeholder: "搜索目录或路径…".localized,
            text: $directorySearchText,
            trailingSummary: String(format: "显示 %lld / %lld".localized, Int64(visibleCount), Int64(libraryItems.count))
        )
    }

    var appDataFilterButton: some View {
        AppPopoverButton(
            preferredEdge: .maxY,
            isHighlighted: hasActiveAppDataFilters,
            help: "筛选".localized,
            accessibilityLabel: "筛选".localized
        ) {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(AppIconMetrics.action)
                Text("筛选".localized)
                if hasActiveAppDataFilters {
                    Text("\(activeAppDataFilterCount)")
                        .font(AppTypography.captionSemibold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14))
                        .clipShape(Capsule())
                }
            }
        } popoverContent: {
            appDataFilterPopover
        }
    }

    var appDataSortMenu: some View {
        AppDataInlineGlassSortMenu(selectedMode: $selectedAppDataSortMode)
    }

    private var toolDirectorySortBinding: Binding<DataDirSortMode> {
        Binding(
            get: { toolDirectorySortMode },
            set: { newMode in
                toolDirectorySortMode = newMode
                switch newMode {
                case .alphabetical:
                    toolDirsSort = .nameAscending
                case .size, .defaultOrder:
                    toolDirsSort = .sizeDescending
                }
            }
        )
    }

    var appDataFilterSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(String(format: "排序：%@".localized, selectedAppDataSortMode.localizedTitle))
                    .font(AppTypography.caption)
                    .foregroundColor(.secondary)

                if hasActiveAppDataFilters {
                    Button("清除筛选".localized, action: clearAppDataFilters)
                        .buttonStyle(.link)
                        .font(AppTypography.caption)
                }

                Spacer()
            }

            if hasActiveAppDataFilters {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(activeAppDataFilterLabels.enumerated()), id: \.offset) { _, label in
                            Text(label)
                                .font(AppTypography.captionMedium)
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .appVectorGlassCapsule()
                        }
                    }
                }
            }
        }
    }

    var appDataFilterPopover: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("筛选应用数据".localized)
                    .font(AppTypography.cardTitle)
                Spacer()
                if hasActiveAppDataFilters {
                    Button("清除筛选".localized, action: clearAppDataFilters)
                        .buttonStyle(.link)
                        .font(AppTypography.caption)
                }
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("迁移建议".localized)
                            .font(AppTypography.captionSemibold)
                            .foregroundColor(.secondary)
                        ForEach(DataDirPriority.allCases, id: \.self) { priority in
                            Toggle(priority.localizedTitle, isOn: priorityFilterBinding(priority))
                                .toggleStyle(.checkbox)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("迁移状态".localized)
                            .font(AppTypography.captionSemibold)
                            .foregroundColor(.secondary)
                        ForEach(appDataStatusOrder, id: \.self) { status in
                            Toggle(filterStatusTitle(for: status), isOn: statusFilterBinding(status))
                                .toggleStyle(.checkbox)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("数据类型".localized)
                            .font(AppTypography.captionSemibold)
                            .foregroundColor(.secondary)
                        ForEach(appDataFilterTypes, id: \.self) { type in
                            Toggle(type.localizedTitle, isOn: typeFilterBinding(type))
                                .toggleStyle(.checkbox)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 420)
        }
        .padding(16)
        .frame(width: 300)
    }

    func statsBar(items: [DataDirItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VisibilityStatsAccessoryRow {
                statsSummary(items: items, allItems: dotFolderItems, readIssues: dotFolderReadIssues)
            } trailing: {
                HStack(spacing: 8) {
                    AppDataInlineGlassSortMenu(selectedMode: toolDirectorySortBinding, compact: true)
                    ToolDirectoryVisibilityChips(
                        showZeroByteDirectories: $showZeroByteDirectories,
                        showNonMigratableDirectories: $showNonMigratableToolDirectories
                    )
                }
            }
            .frame(minHeight: 24, alignment: .leading)
            if !dotFolderReadFailures.isEmpty {
                directoryReadWarning(issues: dotFolderReadFailures)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 3)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var appDataVisibilityButton: some View {
        AppDataVisibilityButton(
            showZeroByteDirectories: $showZeroByteDirectories,
            showLockedStructure: $showLockedDirectoryStructure,
            showNonMigratableDirectories: $showNonMigratableDirectories
        )
    }

    var hasActiveAppDataVisibilityOptions: Bool {
        showZeroByteDirectories || showLockedDirectoryStructure || showNonMigratableDirectories
    }

    @ViewBuilder
    var appDataStatsRow: some View {
        Group {
            if hasActiveAppDataVisibilityOptions {
                VisibilityStatsAccessoryRow {
                    statsSummary(
                        items: summaryBaseLibraryItems,
                        allItems: libraryItems,
                        readIssues: libraryReadIssues,
                        hasIdentityIssue: libraryIdentityIssue != nil,
                        displayedItems: filteredLibraryItems,
                        onSelectSummary: selectSummaryFilter
                    )
                } trailing: {
                    AppDataVisibilityActivePills(
                        showZeroByteDirectories: $showZeroByteDirectories,
                        showLockedStructure: $showLockedDirectoryStructure,
                        showNonMigratableDirectories: $showNonMigratableDirectories
                    )
                }
            } else {
                statsSummary(
                    items: summaryBaseLibraryItems,
                    allItems: libraryItems,
                    readIssues: libraryReadIssues,
                    hasIdentityIssue: libraryIdentityIssue != nil,
                    displayedItems: filteredLibraryItems,
                    onSelectSummary: selectSummaryFilter
                )
            }
        }
        .frame(minHeight: 22, alignment: .leading)
    }

    var libraryReadFailures: [DataDirReadIssue] {
        libraryReadIssues.filter(\.requiresAttention)
    }

    var dotFolderReadFailures: [DataDirReadIssue] {
        dotFolderReadIssues.filter(\.requiresAttention)
    }

    func directoryReadWarning(issues: [DataDirReadIssue]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("部分目录无法读取，请检查后刷新。".localized)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help(issues.map {
                    $0.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") + "\n" + $0.errorDescription
                }.joined(separator: "\n\n"))
            Spacer(minLength: 0)
            if issues.contains(where: \.isPermissionDenied) {
                Button("检查访问权限".localized) {
                    showReadinessCheck = true
                }
                .buttonStyle(.link)
                .help("AppPorts 读取邮件、信息等受保护的应用数据目录需要它。请在「系统设置 › 隐私与安全性 › 完全磁盘访问权限」里勾选 AppPorts。".localized)
            }
        }
        .font(AppTypography.secondary)
    }

    func appIdentityWarning(issue: AppIdentityIssue) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .foregroundColor(AppPalette.danger)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("应用信息读取失败，以下结果可能不完整。".localized)
                if issue.reason == .realAppUnavailable {
                    Text("请检查应用路径；若应用位于外置磁盘，请连接磁盘后刷新。".localized)
                }
            }
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(AppTypography.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .appLiquidGlassCard(cornerRadius: 9, tint: AppPalette.danger)
        .help(issue.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
        .accessibilityElement(children: .combine)
    }

    private struct AppDataInlineGlassSortMenu: View {
        @Binding var selectedMode: DataDirSortMode
        var compact: Bool = false
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let fg: Color = isEnabled ? (isHovered ? .primary : .secondary) : .secondary.opacity(0.48)
            Menu {
                ForEach(DataDirSortMode.allCases, id: \.self) { mode in
                    Button(action: { selectedMode = mode }) {
                        HStack {
                            Text(mode.localizedTitle)
                            Spacer()
                            if selectedMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(compact ? AppIconMetrics.badge : AppIconMetrics.action)
                    Text(selectedMode.localizedTitle)
                        .font(AppTypography.secondaryMedium)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundColor(fg)
            .tint(fg)
            .padding(.horizontal, compact ? 9 : 11)
            .frame(height: compact ? 26 : 30)
            .appLiquidGlassCapsule(
                interactive: true,
                isHovered: isHovered,
                isEnabled: isEnabled
            )
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
            .help(String(format: "排序：%@".localized, selectedMode.localizedTitle))
        }
    }

    // MARK: - 工具目录悬浮底部操作栏

    func pruneHiddenToolDirSelections() {
        selectedToolDirIDs.formIntersection(Set(filteredDotFolderItems.map(\.id)))
    }

    func isToolDirItemMigratable(_ item: DataDirItem) -> Bool {
        guard item.isMigratable,
              item.status != DataDirStatus.parentRestricted,
              item.status == DataDirStatus.local || item.status == DataDirStatus.restored,
              activeJob(for: item) == nil else { return false }
        return true
    }

    func isToolDirItemRestorable(_ item: DataDirItem) -> Bool {
        guard activeJob(for: item) == nil else { return false }
        if DataDirStatus.mountStatuses.contains(item.status) { return true }
        if !item.isMigratable && item.hasMountTransferRecord { return true }
        return item.canRestore
    }

    func isToolDirItemRelinkable(_ item: DataDirItem) -> Bool {
        activeJob(for: item) == nil && item.status == "待接回" && item.linkedDestination != nil
    }

    @ViewBuilder
    func toolDirsFloatingActionBar(visibleItems: [DataDirItem]) -> some View {
        let selectedItems = visibleItems.filter { selectedToolDirIDs.contains($0.id) }
        let migratable = selectedItems.filter(isToolDirItemMigratable)
        let restorable = selectedItems.filter(isToolDirItemRestorable)
        let relinkable = selectedItems.filter(isToolDirItemRelinkable)

        AppPaneActionBar(animationToken: selectedToolDirIDs.count) {
            if !selectedToolDirIDs.isEmpty {
                AppPaneSelectionChip(
                    text: "%lld 个目录".localizedFormat(Int64(selectedToolDirIDs.count)),
                    onClear: { selectedToolDirIDs.removeAll() }
                )
            }
        } trailing: {
            switch toolDirsScopeFilter {
            case .local:
                Button {
                    performSelectedToolDirsMigration(migratable)
                } label: {
                    HStack(spacing: 6) {
                        Text(toolDirsMigrateTitle(selected: selectedItems, migratable: migratable))
                        Image(systemName: "arrow.right").font(AppIconMetrics.action)
                    }
                    .frame(minWidth: 108)
                }
                .buttonStyle(AppListPrimaryButtonStyle())
                .disabled(migratable.isEmpty)
            case .migrated:
                Button {
                    performSelectedToolDirsRestore(restorable)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.backward").font(AppIconMetrics.action)
                        Text(restorable.count > 1
                             ? "还原 %lld 个文件夹".localizedFormat(Int64(restorable.count))
                             : "还原到本地".localized)
                    }
                    .frame(minWidth: 104)
                }
                .buttonStyle(AppListPrimaryButtonStyle())
                .disabled(restorable.isEmpty)

                if visibleItems.contains(where: { $0.status == "待接回" }) {
                    Button {
                        performSelectedToolDirsRelink(relinkable)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "link").font(AppIconMetrics.action)
                            Text(relinkable.count > 1
                                 ? "恢复 %lld 个目录连接".localizedFormat(Int64(relinkable.count))
                                 : "恢复连接".localized)
                        }
                        .frame(minWidth: 96)
                    }
                    .buttonStyle(AppListPrimaryButtonStyle())
                    .disabled(relinkable.isEmpty)
                }
            }
        }
    }

    private func toolDirsMigrateTitle(selected: [DataDirItem], migratable: [DataDirItem]) -> String {
        if selected.isEmpty { return "迁移到外部".localized }
        if migratable.isEmpty {
            if selected.contains(where: { activeJob(for: $0) != nil }) { return "查看进度".localized }
            return "不可迁移".localized
        }
        if migratable.count == 1 { return "迁移到外部".localized }
        return "迁移 %lld 个文件夹".localizedFormat(Int64(migratable.count))
    }
}
