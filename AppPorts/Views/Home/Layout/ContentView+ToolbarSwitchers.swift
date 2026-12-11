import SwiftUI

extension ContentView {
    // MARK: - 顶栏左置切换与右置筛选控件

    var appsPaneSwitcher: some View {
        AppSegmentedPillPicker(
            options: [
                AppSegmentedPillOption(
                    value: AppsPaneMode.local,
                    title: AppsPaneMode.local.title,
                    icon: "laptopcomputer",
                    count: filteredLocalApps.isEmpty && localScanState.isScanning ? nil : filteredLocalApps.count,
                    help: AppsPaneMode.local.helpText,
                    shortcutKey: "1",
                    shortcutLabel: "⌘1"
                ),
                AppSegmentedPillOption(
                    value: AppsPaneMode.external,
                    title: AppsPaneMode.external.title,
                    icon: "server.rack",
                    count: externalDriveURL == nil ? nil : filteredExternalApps.count,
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
                    icon: "laptopcomputer",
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

    var customDirsPaneSwitcher: some View {
        AppSegmentedPillPicker(
            options: [
                AppSegmentedPillOption(
                    value: CustomDirsPaneMode.local,
                    title: CustomDirsPaneMode.local.title,
                    icon: "laptopcomputer",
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
        appConnectionFilterMenu
            .onChange(of: appConnectionFilter) { _ in
                pruneHiddenAppSelections()
            }
            .onChange(of: searchText) { _ in
                pruneHiddenAppSelections()
            }
            .onChange(of: localAppFilter) { _ in
                pruneHiddenAppSelections()
            }
    }

    var appConnectionFilterMenu: some View {
        let isFiltered = appConnectionFilter != .all
        return Menu {
            ForEach(AppConnectionFilter.allCases, id: \.self) { filter in
                Button {
                    appConnectionFilter = filter
                } label: {
                    HStack {
                        Text(filter.title)
                        Spacer()
                        if appConnectionFilter == filter {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(AppIconMetrics.action)
                Text(isFiltered ? appConnectionFilter.title : "筛选".localized)
                    .font(AppTypography.secondaryMedium)
                    .lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundColor(isFiltered ? .accentColor : .secondary)
        .tint(isFiltered ? .accentColor : .secondary)
        .padding(.horizontal, 11)
        .frame(height: AppMetrics.toolbarControlHeight)
        .background(isFiltered ? Color.accentColor.opacity(0.10) : AppSurfaceColors.content)
        .clipShape(Capsule())
        .overlay(
            Capsule().strokeBorder(
                isFiltered ? Color.accentColor.opacity(0.26) : AppPalette.hairline,
                lineWidth: 1
            )
        )
        .help("迁移状态".localized + " · " + appConnectionFilter.title)
        .accessibilityLabel("迁移状态".localized)
        .accessibilityValue(appConnectionFilter.title)
    }

    func pruneHiddenAppSelections() {
        selectedLocalApps.formIntersection(Set(filteredLocalApps.map(\.id)))
        selectedExternalApps.formIntersection(Set(filteredExternalApps.map(\.id)))
    }
}
