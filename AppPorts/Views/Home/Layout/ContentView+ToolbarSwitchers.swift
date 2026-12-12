import SwiftUI

extension ContentView {
    // MARK: - 顶栏左置切换与右置筛选控件

    var appsPaneSwitcher: some View {
        AppSegmentedPillPicker(
            options: [
                AppSegmentedPillOption(
                    value: AppsPaneMode.local,
                    title: AppsPaneMode.local.title,
                    icon: "internaldrive",
                    count: matchingLocalAppCount == 0 && localScanState.isScanning ? nil : matchingLocalAppCount,
                    help: AppsPaneMode.local.helpText,
                    shortcutKey: "1",
                    shortcutLabel: "⌘1"
                ),
                AppSegmentedPillOption(
                    value: AppsPaneMode.external,
                    title: AppsPaneMode.external.title,
                    icon: "server.rack",
                    count: externalDriveURL == nil ? nil : matchingExternalAppCount,
                    help: AppsPaneMode.external.helpText,
                    shortcutKey: "2",
                    shortcutLabel: "⌘2"
                )
            ],
            selection: $selectedAppsPane
        )
    }

    var toolDirsScopeSwitcher: some View {
        AppSegmentedPillPicker(
            options: [
                AppSegmentedPillOption(
                    value: ToolDirsScopeFilter.local,
                    title: ToolDirsScopeFilter.local.title,
                    icon: "internaldrive",
                    count: toolDirsLocalCount,
                    help: "本地可迁移或受限的工具目录".localized,
                    shortcutKey: "1",
                    shortcutLabel: "⌘1"
                ),
                AppSegmentedPillOption(
                    value: ToolDirsScopeFilter.migrated,
                    title: ToolDirsScopeFilter.migrated.title,
                    icon: "server.rack",
                    count: toolDirsMigratedCount,
                    help: "已迁出到外部存储的工具目录".localized,
                    shortcutKey: "2",
                    shortcutLabel: "⌘2"
                )
            ],
            selection: $toolDirsScopeFilter
        )
    }

    var appDataScopeSwitcher: some View {
        AppSegmentedPillPicker(
            options: [
                AppSegmentedPillOption(
                    value: AppDataScopeFilter.unmigrated,
                    title: AppDataScopeFilter.unmigrated.title,
                    icon: "internaldrive",
                    count: appDataUnmigratedCount,
                    shortcutKey: "1",
                    shortcutLabel: "⌘1"
                ),
                AppSegmentedPillOption(
                    value: AppDataScopeFilter.migrated,
                    title: AppDataScopeFilter.migrated.title,
                    icon: "server.rack",
                    count: appDataMigratedCount,
                    shortcutKey: "2",
                    shortcutLabel: "⌘2"
                )
            ],
            selection: $appDataScopeFilter
        )
    }

    var customDirsPaneSwitcher: some View {
        AppSegmentedPillPicker(
            options: [
                AppSegmentedPillOption(
                    value: CustomDirsPaneMode.local,
                    title: CustomDirsPaneMode.local.title,
                    icon: "internaldrive",
                    count: customDirsLocalCount,
                    help: CustomDirsPaneMode.local.helpText,
                    shortcutKey: "1",
                    shortcutLabel: "⌘1"
                ),
                AppSegmentedPillOption(
                    value: CustomDirsPaneMode.external,
                    title: CustomDirsPaneMode.external.title,
                    icon: "server.rack",
                    count: customDirsExternalCount,
                    help: CustomDirsPaneMode.external.helpText,
                    shortcutKey: "2",
                    shortcutLabel: "⌘2"
                )
            ],
            selection: $selectedCustomDirsPane
        )
    }

    var appListTrailingControls: some View {
        appBadgeFilterButton
            .onChange(of: appFilterState) { _ in
                pruneHiddenAppSelections()
            }
            .onChange(of: searchText) { _ in
                pruneHiddenAppSelections()
            }
            .onChange(of: localAppFilter) { _ in
                pruneHiddenAppSelections()
            }
    }

    var appBadgeFilterButton: some View {
        let activeCount = appFilterState.activeCount(for: selectedAppsPane)
        let isFiltered = activeCount > 0
        let baseApps = selectedAppsPane == .local
            ? localBaseApps.filter(matchesSearchText)
            : externalBaseApps.filter(matchesSearchText)
        let pendingIDs = selectedAppsPane == .local
            ? localScanState.pendingIDs
            : externalScanState.pendingIDs
        return ToolbarGlassPopoverCapsule(
            isHighlighted: isFiltered,
            help: "筛选应用".localized,
            accessibilityLabel: "筛选".localized,
            accessibilityValue: isFiltered ? String(activeCount) : "全部".localized
        ) {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(AppIconMetrics.toolbar)
                Text("筛选".localized)
                    .font(AppTypography.bodyMedium)
                    .lineLimit(1)
                if activeCount > 0 {
                    Text("\(activeCount)")
                        .font(AppTypography.captionSemibold)
                        .monospacedDigit()
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.14))
                        .clipShape(Capsule())
                }
            }
        } popoverContent: {
            AppListFilterPopover(
                pane: selectedAppsPane,
                baseApps: baseApps,
                pendingIDs: pendingIDs,
                updateContext: updateRecommendationContext,
                filterState: $appFilterState,
                localAppFilter: $localAppFilter
            )
        }
    }

    func toolbarSearchField(target: ToolbarSearchTarget, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Button { focusedToolbarSearch = target } label: {
                Image(systemName: "magnifyingglass")
                    .font(AppIconMetrics.toolbar)
                    .foregroundColor(.secondary.opacity(0.85))
            }
            .buttonStyle(AppPressButtonStyle())
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(placeholder)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(AppTypography.body)
                .focused($focusedToolbarSearch, equals: target)
                .onExitCommand { text.wrappedValue = "" }
            if text.wrappedValue.isEmpty {
                Text(verbatim: "⌘F")
                    .font(AppTypography.metaMedium)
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
                        .font(AppIconMetrics.toolbar)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索".localized)
            }
        }
        .padding(.horizontal, 12)
        .frame(minWidth: 190, idealWidth: 252, maxWidth: 284, minHeight: AppMetrics.toolbarControlHeight, maxHeight: AppMetrics.toolbarControlHeight)
        .appLiquidGlassCapsule(interactive: false)
    }

    func toolbarRefreshButton(isRefreshing: Bool, action: @escaping () -> Void) -> some View {
        ToolbarIconButton(
            help: "刷新".localized,
            accessibilityLabel: "刷新".localized,
            isDisabled: isRefreshing,
            usesLiquidGlass: true,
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
        let sortLabel = String(format: "排序：%@".localized, currentSortMode.localizedTitle)
        return ToolbarGlassMenuCapsule(
            help: sortLabel,
            accessibilityLabel: sortLabel
        ) {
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
                        .font(AppIconMetrics.toolbar)
                }
                Text(currentSortMode.localizedTitle)
                    .font(AppTypography.bodyMedium)
                    .lineLimit(1)
            }
        }
    }

    func pruneHiddenAppSelections() {
        selectedLocalApps.formIntersection(Set(filteredLocalApps.map(\.id)))
        selectedExternalApps.formIntersection(Set(filteredExternalApps.map(\.id)))
    }
}

/// 顶栏菜单型胶囊按钮（供「筛选」「排序」共用液态玻璃表层与悬停高亮，消除重复样式代码）。
struct ToolbarGlassMenuCapsule<MenuItems: View, LabelContent: View>: View {
    var isHighlighted: Bool = false
    let help: String
    let accessibilityLabel: String
    var accessibilityValue: String? = nil
    @ViewBuilder let menuItems: () -> MenuItems
    @ViewBuilder let label: () -> LabelContent

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    private var foregroundColor: Color {
        guard isEnabled else { return .secondary.opacity(0.48) }
        if isHighlighted { return glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle) }
        return isHovered ? .primary : .secondary
    }

    var body: some View {
        let menu = Menu {
            menuItems()
        } label: {
            label()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundColor(foregroundColor)
        .tint(foregroundColor)
        .padding(.horizontal, 12)
        .frame(height: AppMetrics.toolbarControlHeight)
        .appLiquidGlassCapsule(
            tint: isHighlighted ? .accentColor : nil,
            interactive: true,
            isHovered: isHovered,
            isEnabled: isEnabled
        )
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(accessibilityLabel)

        if let accessibilityValue {
            menu.accessibilityValue(accessibilityValue)
        } else {
            menu
        }
    }
}
