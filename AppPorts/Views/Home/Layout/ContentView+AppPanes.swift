import SwiftUI
import AppKit

extension ContentView {
    // MARK: - 过滤逻辑

    var filteredLocalApps: [AppItem] {
        let rows = localApps.isEmpty ? localScanState.preview : localApps
        let apps = localAppFilter == .signatureReplaced ? rows.filter(\.signatureReplaced) : rows
        return sortApps(apps.filter(matchesAppListFilters), sorting: localAppSort)
    }

    var filteredExternalApps: [AppItem] {
        let rows = externalApps.isEmpty ? externalScanState.preview : externalApps
        return sortApps(rows.filter(matchesAppListFilters), sorting: externalAppSort)
    }

    func matchesAppListFilters(_ app: AppItem) -> Bool {
        switch appConnectionFilter {
        case .all: break
        case .linked: if app.status != AppStatus.linked { return false }
        case .unlinked: if app.status == AppStatus.linked { return false }
        }
        return searchText.isEmpty || app.displayName.localizedCaseInsensitiveContains(searchText)
            || app.name.localizedCaseInsensitiveContains(searchText)
    }

    func sortApps(_ apps: [AppItem], sorting: AppListSort) -> [AppItem] {
        apps.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch sorting.option {
            case .name:
                comparison = lhs.displayName.localizedStandardCompare(rhs.displayName)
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
        AppListColumns {
            sortColumnButton("名称".localized, option: .name, sorting: sorting, alignment: .leading)
        } size: {
            sortColumnButton("大小".localized, option: .size, sorting: sorting, alignment: .trailing)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(AppPalette.hairline)
                        .frame(width: 1, height: 14)
                        .offset(x: -10)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        } actions: {
            Color.clear.frame(height: 1)
        }
        .font(AppTypography.captionMedium)
        .foregroundColor(.secondary)
        .padding(.leading, 12)
        .padding(.trailing, max(0, columnTrailingInset - 12))
        .frame(height: AppMetrics.tableHeaderHeight)
        .background(AppPalette.subtleFill)
        .clipShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    func sortColumnButton(
        _ title: String,
        option: SortOption,
        sorting: Binding<AppListSort>,
        alignment: HorizontalAlignment
    ) -> some View {
        Button { sorting.wrappedValue.select(option) } label: {
            HStack(spacing: 4) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                if sorting.wrappedValue.option == option {
                    Image(systemName: sorting.wrappedValue.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .frame(maxWidth: .infinity, minHeight: AppMetrics.tableHeaderHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressButtonStyle())
        .accessibilityAddTraits(sorting.wrappedValue.option == option ? .isSelected : [])
    }

    // MARK: - 顶栏左置切换与右置筛选控件

    var appsPaneSwitcher: some View {
        AppSegmentedPillPicker(
            options: [
                AppSegmentedPillOption(
                    value: AppsPaneMode.local,
                    title: AppsPaneMode.local.title,
                    icon: "desktopcomputer",
                    count: filteredLocalApps.isEmpty && localScanState.isScanning ? nil : filteredLocalApps.count,
                    help: AppsPaneMode.local.helpText,
                    shortcutKey: "1",
                    shortcutLabel: "⌘1"
                ),
                AppSegmentedPillOption(
                    value: AppsPaneMode.external,
                    title: AppsPaneMode.external.title,
                    icon: "externaldrive",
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
                AppSegmentedPillOption(value: .all, title: ToolDirsScopeFilter.all.title, shortcutKey: "1", shortcutLabel: "⌘1"),
                AppSegmentedPillOption(value: .local, title: ToolDirsScopeFilter.local.title, icon: "desktopcomputer", shortcutKey: "2", shortcutLabel: "⌘2"),
                AppSegmentedPillOption(value: .migrated, title: ToolDirsScopeFilter.migrated.title, icon: "externaldrive", shortcutKey: "3", shortcutLabel: "⌘3")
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
                    icon: "folder",
                    count: customDirsLocalCount > 0 ? customDirsLocalCount : nil,
                    help: CustomDirsPaneMode.local.helpText,
                    shortcutKey: "1",
                    shortcutLabel: "⌘1"
                ),
                AppSegmentedPillOption(
                    value: CustomDirsPaneMode.external,
                    title: CustomDirsPaneMode.external.title,
                    icon: "externaldrive",
                    count: customDirsExternalCount > 0 ? customDirsExternalCount : nil,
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
        .help("链接状态".localized + " · " + appConnectionFilter.title)
        .accessibilityLabel("链接状态".localized)
        .accessibilityValue(appConnectionFilter.title)
    }

    func pruneHiddenAppSelections() {
        selectedLocalApps.formIntersection(Set(filteredLocalApps.map(\.id)))
        selectedExternalApps.formIntersection(Set(filteredExternalApps.map(\.id)))
    }

    // MARK: - 应用迁移单列双视图（本地 / 外部）

    func localAppsPane(columnTrailingInset: CGFloat, nameLineLimit: Int) -> some View {
        let entries = filteredLocalApps.enumerated().map { AppListEntry(app: $0.element, index: $0.offset) }
        return VStack(spacing: 0) {
            AppPaneHeader(
                title: "Mac 本地应用".localized,
                subtitle: localAppsSubtitle,
                icon: "desktopcomputer",
                countText: "%lld 个应用".localizedFormat(Int64(entries.count)),
                addHelp: "选择要额外扫描的应用目录".localized,
                onAdd: addCustomLocalScanPath,
                accessory: customLocalScanPaths.isEmpty ? nil : AnyView(localScanSourcesMenu)
            )

            if localAppFilter == .signatureReplaced {
                signatureReplacedFilterBanner
            }

            appListColumnHeader(sorting: $localAppSort, columnTrailingInset: columnTrailingInset)

            ZStack {
                AppSurfaceColors.content.ignoresSafeArea()

                if entries.isEmpty {
                    if localScanState.isScanning && localApps.isEmpty {
                        AppEmptyStateView(icon: "magnifyingglass", title: "正在扫描...".localized)
                    } else {
                        AppEmptyStateView(icon: "doc.text.magnifyingglass", title: "未找到匹配应用".localized)
                    }
                } else {
                    List(selection: $selectedLocalApps) {
                        ForEach(entries) { entry in
                            let app = entry.app
                            let activeJob = activeJob(for: app)
                            AppRowView(
                                app: app,
                                nameLineLimit: nameLineLimit,
                                showsStatus: !localScanState.pendingIDs.contains(entry.id),
                                showDeleteLinkButton: true,
                                onDeleteLink: performDeleteLink,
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
                            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                            .modifier(AppListRowAppearance(
                                isSelected: selectedLocalApps.contains(entry.id),
                                index: entry.index
                            ))
                            .modifier(RowSeparatorVisibility())
                        }
                    }
                    .listStyle(.plain)
                    .modifier(TransparentListBackground())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            AppPaneActionBar {
                if !selectedLocalApps.isEmpty {
                    Text("%lld 个应用".localizedFormat(Int64(selectedLocalApps.count)))
                        .monospacedDigit()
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(AppListPanelStyle())
    }

    func externalAppsPane(columnTrailingInset: CGFloat, nameLineLimit: Int) -> some View {
        let filteredApps = filteredExternalApps
        let entries = filteredApps.enumerated().map { AppListEntry(app: $0.element, index: $0.offset) }
        let sizeSummary: String? = AppListDisplaySizeSummary(apps: filteredApps).headerText
        return VStack(spacing: 0) {
            AppPaneHeader(
                title: "外部应用库".localized,
                subtitle: externalDriveURL?.path ?? "未选择".localized,
                icon: "externaldrive",
                countText: externalDriveURL == nil ? nil : "%lld 个应用".localizedFormat(Int64(entries.count)),
                sizeSummary: sizeSummary
            )

            if externalDriveURL != nil {
                appListColumnHeader(sorting: $externalAppSort, columnTrailingInset: columnTrailingInset)
            }

            ZStack {
                AppSurfaceColors.content.ignoresSafeArea()

                if externalDriveURL == nil {
                    AppEmptyStateView(
                        icon: "externaldrive.badge.plus",
                        title: "请选择外部存储路径".localized
                    ) {
                        HStack(spacing: 10) {
                            Button("选择文件夹".localized) {
                                _ = openPanelForExternalDrive()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)

                            AppLibraryImageControls(
                                onReady: { externalDriveURL = $0 },
                                onUseDirectory: applyExternalDriveSelection
                            )
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        }
                        .padding(.top, 4)
                    }
                } else if entries.isEmpty {
                    if externalScanState.isScanning && externalApps.isEmpty {
                        AppEmptyStateView(icon: "magnifyingglass", title: "正在扫描...".localized)
                    } else if !externalApps.isEmpty || !searchText.isEmpty {
                        AppEmptyStateView(icon: "doc.text.magnifyingglass", title: "未找到匹配应用".localized)
                    } else {
                        AppEmptyStateView(icon: "folder", title: "空文件夹".localized)
                    }
                } else {
                    List(selection: $selectedExternalApps) {
                        ForEach(entries) { entry in
                            let app = entry.app
                            let activeJob = activeJob(for: app)
                            AppRowView(
                                app: app,
                                nameLineLimit: nameLineLimit,
                                showsStatus: !externalScanState.pendingIDs.contains(entry.id),
                                showDeleteLinkButton: false,
                                onDeleteLink: performDeleteLink,
                                onResign: { performSingleResign(app: $0) },
                                onRestoreSignature: performRestoreSignature,
                                onRepairSignature: { signatureRepairApp = $0 },
                                activeTaskStatus: activeJob?.badgeStatus,
                                onViewTask: activeJob.map { job in { migrationTasks.openJobDetail(job) } }
                            )
                            .disabled(externalApps.isEmpty)
                            .tag(entry.id)
                            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                            .modifier(AppListRowAppearance(
                                isSelected: selectedExternalApps.contains(entry.id),
                                index: entry.index
                            ))
                            .modifier(RowSeparatorVisibility())
                        }
                    }
                    .listStyle(.plain)
                    .modifier(TransparentListBackground())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if externalDriveURL != nil {
                AppPaneActionBar {
                    if !selectedExternalApps.isEmpty {
                        Text("%lld 个应用".localizedFormat(Int64(selectedExternalApps.count)))
                            .monospacedDigit()
                    }
                } trailing: {
                    Button(action: performBatchMoveBack) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.turn.up.left")
                                .font(AppIconMetrics.action)
                            Text(getMoveBackButtonTitle())
                        }
                        .frame(minWidth: 96)
                    }
                    .buttonStyle(AppListPrimaryButtonStyle(isSecondary: true))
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(AppListPanelStyle())
    }

    var signatureReplacedFilterBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield")
                .font(AppIconMetrics.toolbar)
                .foregroundColor(AppPalette.danger)
            Text("只显示签名已被替换的应用".localized)
                .font(AppTypography.secondary)
            Spacer()
            Button("显示全部".localized) { localAppFilter = .all }
                .buttonStyle(.link)
                .font(AppTypography.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(AppPalette.danger.opacity(0.06))
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
    }
}
