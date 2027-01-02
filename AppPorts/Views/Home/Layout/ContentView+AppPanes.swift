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
        // Keep partial/broken links visible so unfinished migrations can still be handled.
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
            case .lastUsed:
                switch (lhs.lastUsedDate, rhs.lastUsedDate) {
                case let (left?, right?): comparison = left.compare(right)
                case (nil, nil): comparison = .orderedSame
                case (nil, _): return false
                case (_, nil): return true
                }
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
            HStack(spacing: 8) {
                sortColumnButton("名称".localized, option: .name, sorting: sorting)
                sortColumnButton("最近使用时间".localized, option: .lastUsed, sorting: sorting)
            }
            .lineLimit(1)
        } size: {
            sortColumnButton("大小".localized, option: .size, sorting: sorting)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 1, height: 16)
                        .offset(x: -10)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        } actions: {
            Color.clear.frame(height: 1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundColor(.secondary)
        .padding(.leading, 12)
        .padding(.trailing, max(0, columnTrailingInset - 12))
        .frame(height: 30)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    func sortColumnButton(_ title: String, option: SortOption, sorting: Binding<AppListSort>) -> some View {
        Button { sorting.wrappedValue.select(option) } label: {
            HStack(spacing: 4) {
                Text(title)
                if sorting.wrappedValue.option == option {
                    Image(systemName: sorting.wrappedValue.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressButtonStyle())
        .help(title)
        .accessibilityAddTraits(sorting.wrappedValue.option == option ? .isSelected : [])
    }

    // MARK: - 辅助组件
    

    var appListToolbar: some View {
        appListFilters
    }

    var appListTrailingControls: some View {
        HStack(spacing: 2) {
            ForEach(AppConnectionFilter.allCases, id: \.self) { filter in
                Button { appConnectionFilter = filter } label: {
                    Text(filter.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(appConnectionFilter == filter ? Color.white : .secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(appConnectionFilter == filter ? Color.accentColor : .clear)
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(AppPressButtonStyle())
                .accessibilityAddTraits(appConnectionFilter == filter ? .isSelected : [])
            }
        }
        .padding(2)
        .background(AppSurfaceColors.content)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
        .fixedSize()
    }

    var appListFilters: some View {
        HStack(spacing: 12) {
            toolbarSearchField(target: .apps, placeholder: "搜索应用 (本地 / 外部)...".localized, text: $searchText)
            appListTrailingControls
        }
    }

    func openAppData(_ app: AppItem) {
        appDataSearchText = app.displayName
        selectedDataDirsApp = app
        selectedDataDirsTab = .appDirs
        mainTab = .dataDirs
    }

    func pruneHiddenAppSelections() {
        selectedLocalApps.formIntersection(Set(filteredLocalApps.map(\.id)))
        selectedExternalApps.formIntersection(Set(filteredExternalApps.map(\.id)))
    }

    // MARK: - 应用页两个面板（拆出以减轻 body 的类型推断负担）

    func localAppsPane(columnTrailingInset: CGFloat, nameLineLimit: Int) -> some View {
        let entries = filteredLocalApps.enumerated().map { AppListEntry(app: $0.element, index: $0.offset) }
        return VStack(spacing: 0) {
            HeaderView(
                title: "Mac 本地应用".localized,
                subtitle: localAppsSubtitle,
                icon: "laptopcomputer",
                iconColumnWidth: 40,
                appCount: entries.count,
                actionButtonText: "＋",
                onAction: addCustomLocalScanPath,
                onRefresh: { scanLocalApps(forceSizeRefresh: true) },
                isRefreshing: localScanState.isScanning,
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
                        EmptyStateView(icon: "magnifyingglass", text: "正在扫描...".localized)
                    } else {
                        EmptyStateView(icon: "doc.text.magnifyingglass", text: "未找到匹配应用".localized)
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
                            dataTarget: app.showsAppData ? app : nil,
                            dataSize: appDataSizeSummaries[app.id],
                            onViewData: openAppData,
                            onDeleteLink: performDeleteLink,
                            onResign: { performSingleResign(app: $0) },
                            onRestoreSignature: performRestoreSignature,
                            onMoveOutWholeSymlink: performMoveOutWholeSymlink,
                            onRepairDock: performRepairDockShortcuts,
                            onRepairSignature: { signatureRepairApp = $0 },
                            onDeleteExternal: { requestAppDisposal($0, fromLocalPane: true) },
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
                        Color.clear.frame(height: 48)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .modifier(ContentView.RowSeparatorVisibility())
                            .accessibilityHidden(true)
                    }
                    .listStyle(.plain)
                    .modifier(TransparentListBackground())
                }
            }


        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            ActionFooter(
                title: getMoveButtonTitle(),
                icon: "arrow.right",
                isEnabled: canMoveOut,
                columnTrailingInset: columnTrailingInset,
                action: performMoveOut
            )
        }
        .modifier(AppListPanelStyle())

    }

    func externalAppsPane(columnTrailingInset: CGFloat, nameLineLimit: Int) -> some View {
        let filteredApps = filteredExternalApps
        let entries = filteredApps.enumerated().map { AppListEntry(app: $0.element, index: $0.offset) }
        let sizeSummary: String? = AppListDisplaySizeSummary(apps: filteredApps).headerText
        return VStack(spacing: 0) {
            HeaderView(
                title: "外部应用库".localized,
                subtitle: externalDriveURL?.path ?? "未选择".localized,
                icon: "externaldrive",
                iconColumnWidth: 40,
                appCount: entries.count,
                sizeSummary: sizeSummary,
                onRefresh: { scanExternalApps(forceSizeRefresh: true) },
                isRefreshing: externalScanState.isScanning
            )

        appListColumnHeader(sorting: $externalAppSort, columnTrailingInset: columnTrailingInset)

        ZStack {
            AppSurfaceColors.content.ignoresSafeArea()

            if externalDriveURL == nil {
                VStack(spacing: 14) {
                    Image(systemName: "externaldrive.badge.plus")
                        .font(.system(size: 40))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundColor(.accentColor)

                    // 【修复点 2】直接使用字面量，SwiftUI 会自动翻译
                    Text("请选择外部存储路径".localized)
                        .font(.title3)
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)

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
                }
            } else if entries.isEmpty {
                if externalScanState.isScanning && externalApps.isEmpty {
                    EmptyStateView(icon: "magnifyingglass", text: "正在扫描...".localized)
                } else if !externalApps.isEmpty || !searchText.isEmpty {
                    EmptyStateView(icon: "doc.text.magnifyingglass", text: "未找到匹配应用".localized)
                } else {
                    EmptyStateView(icon: "folder", text: "空文件夹".localized)
                }
            } else {
                List(selection: $selectedExternalApps) {
                    ForEach(entries) { entry in
                    let app = entry.app
                    let activeJob = activeJob(for: app)
                    let target = app.updateInspection.flatMap { inspection in
                        localApps.first { $0.showsAppData && $0.updateInspection?.key == inspection.key }
                    }
                    AppRowView(
                        app: app,
                        nameLineLimit: nameLineLimit,
                        showsStatus: !externalScanState.pendingIDs.contains(entry.id),
                        showDeleteLinkButton: false,
                        dataTarget: target,
                        dataSize: target.flatMap { appDataSizeSummaries[$0.id] },
                        onViewData: openAppData,
                        onDeleteLink: performDeleteLink,
                        onResign: { performSingleResign(app: $0) },
                        onRestoreSignature: performRestoreSignature,
                        onRepairSignature: { signatureRepairApp = $0 },
                        onDeleteExternal: { requestAppDisposal($0, fromLocalPane: false) },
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
                        Color.clear.frame(height: 48)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .modifier(ContentView.RowSeparatorVisibility())
                            .accessibilityHidden(true)
                    }
                .listStyle(.plain)
                .modifier(TransparentListBackground())
            }
        }


    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(alignment: .bottomTrailing) {
        HStack(spacing: 8) {
            Button(action: performBatchMoveBack) {
                Label(getMoveBackButtonTitle(), systemImage: "arrow.turn.up.left")
                    .frame(minWidth: 100, minHeight: 22)
            }
            .buttonStyle(AppListPrimaryButtonStyle(isSecondary: true))
            .disabled(!canMoveBack)

            Button(action: performLinkIn) {
                Label(getLinkButtonTitle(), systemImage: "link")
                    .frame(minWidth: 100, minHeight: 22)
            }
            .buttonStyle(AppListPrimaryButtonStyle())
            .disabled(!canLinkIn)
        }
        .modifier(AppListFooterStyle(columnTrailingInset: columnTrailingInset))
    }
    .modifier(AppListPanelStyle())
    }

    var signatureReplacedFilterBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill").foregroundColor(.red)
            Text("只显示签名已被替换的应用".localized)
                .font(.system(size: 12))
            Spacer()
            Button("显示全部".localized) { localAppFilter = .all }
                .buttonStyle(.link)
                .font(.system(size: 12))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.06))
    }

}
