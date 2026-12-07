import SwiftUI
import AppKit

extension DataDirsView {
    var directorySearchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary.opacity(0.8))
            TextField(
                "搜索目录或路径…".localized,
                text: $directorySearchText,
                prompt: Text("搜索目录或路径…".localized).foregroundColor(.secondary.opacity(0.75))
            )
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .onExitCommand { directorySearchText = "" }
            if !directorySearchText.isEmpty {
                Button { directorySearchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索".localized)
            }
            Text(String(format: "显示 %lld / %lld".localized, Int64(visibleLibraryItemCount), Int64(libraryItems.count)))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundColor(.secondary.opacity(0.8))
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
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
                    .font(.system(size: 11.5, weight: .medium))
                Text("筛选".localized)
                if hasActiveAppDataFilters {
                    Text("\(activeAppDataFilterCount)")
                        .font(.system(size: 10, weight: .semibold))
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
        sortMenu(selection: selectedAppDataSortMode) { selectedAppDataSortMode = $0 }
    }

    private func sortMenu(selection: DataDirSortMode,
                          onSelect: @escaping (DataDirSortMode) -> Void) -> some View {
        Menu {
            ForEach(DataDirSortMode.allCases, id: \.self) { mode in
                Button(action: { onSelect(mode) }) {
                    HStack {
                        Text(mode.localizedTitle)
                        Spacer()
                        if selection == mode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 11, weight: .medium))
                Text(selection.localizedTitle)
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundColor(.secondary)
        .tint(.secondary)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    var appDataFilterSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(String(format: "排序：%@".localized, selectedAppDataSortMode.localizedTitle))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)

                if hasActiveAppDataFilters {
                    Button("清除筛选".localized, action: clearAppDataFilters)
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                }

                Spacer()
            }

            if hasActiveAppDataFilters {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(activeAppDataFilterLabels, id: \.self) { label in
                            Text(label)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.06))
                                .clipShape(Capsule())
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
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if hasActiveAppDataFilters {
                    Button("清除筛选".localized, action: clearAppDataFilters)
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                }
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("迁移建议".localized)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                        ForEach(DataDirPriority.allCases, id: \.self) { priority in
                            Toggle(priority.localizedTitle, isOn: priorityFilterBinding(priority))
                                .toggleStyle(.checkbox)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("链接状态".localized)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                        ForEach(appDataStatusOrder, id: \.self) { status in
                            Toggle(DataDirStatus.localized(status), isOn: statusFilterBinding(status))
                                .toggleStyle(.checkbox)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("数据类型".localized)
                            .font(.system(size: 11, weight: .semibold))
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
                    sortMenu(selection: toolDirectorySortMode) { toolDirectorySortMode = $0 }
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
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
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
        .font(.system(size: 12))
    }

    func appIdentityWarning(issue: AppIdentityIssue) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .foregroundColor(.orange)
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
        .font(.system(size: 12))
        .help(issue.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
        .accessibilityElement(children: .combine)
    }

}
