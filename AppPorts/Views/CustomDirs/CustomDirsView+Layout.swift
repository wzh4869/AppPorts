import SwiftUI
import AppKit

extension CustomDirsView {
    var body: some View {
        ZStack(alignment: .topLeading) {
            if isActive {
                Group {
                    if selectedPane == .local {
                        localPane
                    } else {
                        externalPane
                    }
                }
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, AppMetrics.pageLeadingInset)
                .padding(.trailing, AppMetrics.pageTrailingInset)
                .padding(.bottom, AppMetrics.pageBottomInset)
            }
        }
        .frame(maxWidth: isActive ? .infinity : 0, maxHeight: isActive ? .infinity : 0, alignment: .topLeading)
        .transaction { $0.animation = nil }
        .disabled(operationState.blocksInteraction || !areMigrationRecordsReady)
        .onAppear {
            isVisible = isActive
            publishCounts()
            refresh()
        }
        .onChange(of: isActive) { active in
            isVisible = active
            if active { refresh() } else { invalidateRefresh() }
        }
        .onChange(of: refreshTrigger) { _ in
            guard isActive, !isScanning, !operationState.blocksInteraction else { return }
            refresh(forceSizeRefresh: true)
        }
        .onChange(of: addTrigger) { _ in
            guard isActive, !operationState.blocksInteraction else { return }
            showAddSheet = true
        }
        .onChange(of: isScanning) { scanning in
            onScanningChanged?(scanning)
            publishCounts()
        }
        .onChange(of: pairs) { _ in
            publishCounts()
        }
        .onChange(of: searchText) { _ in
            publishCounts()
        }
        .onChange(of: diskEjection.yieldRevision) { _ in
            guard configs.contains(where: {
                diskEjection.suppressesVolumeAccess(at: $0.externalBaseURL)
                    || diskEjection.suppressesVolumeAccess(at: $0.externalDestinationURL)
            }) else { return }
            invalidateRefresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)) { notification in
            guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            let volumePath = DiskEjectionController.standardizedPath(volumeURL.path)
            guard configs.contains(where: {
                DiskEjectionController.path($0.externalBaseURL.path, isWithin: volumePath)
                    || DiskEjectionController.path($0.externalDestinationURL.path, isWithin: volumePath)
            }) else { return }
            invalidateRefresh()
        }
        .onChange(of: operationState.recordsRevision) { _ in
            areMigrationRecordsReady = false
            refresh()
        }
        .onChange(of: configStore.configs) { _ in
            areMigrationRecordsReady = false
            publishCounts()
            refresh()
        }
        .onDisappear {
            isVisible = false
            invalidateRefresh()
            onScanningChanged?(false)
        }
        .sheet(isPresented: $showAddSheet) {
            AddCustomDirSheet(existingConfigs: configs) { config, carrier in
                addAndMigrateConfig(config, carrier: carrier)
            }
        }
        .sheet(item: $unlockRequest) { request in
            APFSVolumePasswordSheet(isCreating: false) { credentials in
                let isCurrent = { request.retryToken.map { MigrationTaskCenter.shared.canRetry($0) } ?? true }
                guard isCurrent() else { unlockRequest = nil; return }
                let inspection = try ContainerMountStore.shared.recordsForInspection()
                if let error = inspection.validationError { throw error }
                let records = inspection.mounts + inspection.transfers.compactMap(\.recoveryMountRecord)
                guard records.contains(where: { $0.volumeUUID.caseInsensitiveCompare(request.volumeUUID) == .orderedSame }) else {
                    throw DataOperationSafety.Failure.conflict(request.mountPointPath)
                }
                let disk = DiskUtility()
                let info = try await disk.volumeInfo(for: request.volumeUUID)
                guard isCurrent() else { unlockRequest = nil; return }
                if info.isLocked {
                    try await disk.unlockVolume(request.volumeUUID, passphrase: credentials.passphrase)
                } else {
                    try await disk.verifyPassphrase(request.volumeUUID, passphrase: credentials.passphrase)
                }
                guard isCurrent() else { unlockRequest = nil; return }
                try APFSVolumeEncryption.save(credentials, for: request.volumeUUID)
                unlockRequest = nil
                DispatchQueue.main.async { request.retry() }
            }
        }
        .alert("操作失败".localized, isPresented: $showError) {
            Button("好的".localized, role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .warningSheet($carrierChoiceRequest)
        .warningSheet($ownershipAdvisoryRequest)
    }

    func publishCounts() {
        if configs.isEmpty {
            onCountsChanged?(nil, nil)
        } else if isScanning && pairs.isEmpty {
            onCountsChanged?(nil, nil)
        } else {
            onCountsChanged?(localEntries.count, externalEntries.count)
        }
    }

    func customDirSizeSummary(for entries: [CustomDirEntry]) -> String? {
        guard !entries.isEmpty else { return nil }
        var seen = Set<String>()
        var total: Int64 = 0
        var measuredCount = 0
        var calculating = false
        for entry in entries where seen.insert(entry.id).inserted {
            if entry.size != nil {
                measuredCount += 1
                total += max(0, entry.sizeBytes)
            } else if isScanning && entry.status != CustomDirStatus.missing {
                calculating = true
            }
        }
        if calculating && measuredCount == 0 {
            return "计算中...".localized
        }
        guard measuredCount > 0 else { return nil }
        var text = LocalizedByteCountFormatter.string(fromByteCount: total)
        if calculating {
            text += "（统计中）".localized
        }
        return text
    }

    var localPane: some View {
        let entries = localEntries
        let isFiltered = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return AppAlignedTableContainer {
            VStack(spacing: 0) {
            AppPaneHeader(
                title: "本地文件夹".localized,
                countText: "%lld 个目录".localizedFormat(Int64(entries.count)),
                sizeSummary: customDirSizeSummary(for: entries)
            )

            directoryColumnHeader(sorting: $localSort)

            Group {
                if isScanning && entries.isEmpty {
                    AppEmptyStateView(icon: "magnifyingglass", title: "正在扫描...".localized)
                } else if entries.isEmpty {
                    if isFiltered {
                        AppEmptyStateView(icon: "doc.text.magnifyingglass", title: "未找到匹配目录".localized)
                    } else if !pairs.isEmpty {
                        AppEmptyStateView(
                            icon: "server.rack",
                            title: "当前无本地目录".localized,
                            detail: "已通过标准无缝模式迁出的目录位于「外部」视图".localized
                        )
                    } else {
                        AppEmptyStateView(icon: "folder.badge.plus", title: "未添加目录迁移".localized)
                    }
                } else {
                    let hasActiveTasks = migrationTasks.hasUnfinishedJobs
                    List(selection: $selectedLocalIDs) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { indexed in
                            let entry = indexed.element
                            let activeJob = hasActiveTasks ? activeJob(for: entry.config) : nil
                            CustomDirRowView(
                                entry: entry,
                                isSelected: selectedLocalIDs.contains(entry.id),
                                onDeleteLink: deleteLocalLink,
                                onRemove: removeConfig,
                                onMount: { mountEntry($0) },
                                onUnmount: unmountEntry,
                                onRestore: { restoreVolumeEntry($0) },
                                activeStatus: activeJob?.badgeStatus,
                                onViewTask: activeJob.map { job in { migrationTasks.openJobDetail(job) } }
                            )
                            .tag(entry.id)
                            .listRowInsets(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
                            .modifier(AppListRowAppearance(isSelected: selectedLocalIDs.contains(entry.id), index: indexed.offset))
                            .modifier(ContentView.RowSeparatorVisibility())
                        }
                    }
                    .listStyle(.plain)
                    .background(AppListSelectionAppearance(onClearSelection: {
                        withAnimation(AppMotion.rowSelection) {
                            selectedLocalIDs.removeAll()
                        }
                    }))
                    .modifier(ContentView.TransparentListBackground())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                AppPaneActionBar(animationToken: selectedLocalIDs.count) {
                    if !selectedLocalIDs.isEmpty {
                        AppPaneSelectionChip(
                            text: "%lld 个目录".localizedFormat(Int64(selectedLocalIDs.count)),
                            onClear: { selectedLocalIDs.removeAll() }
                        )
                    }
                } trailing: {
                    Button(action: migrateSelected) {
                        HStack(spacing: 6) {
                            Text(migrateButtonTitle)
                            Image(systemName: "arrow.right")
                                .font(AppIconMetrics.action)
                        }
                        .frame(minWidth: 108)
                    }
                    .buttonStyle(AppListPrimaryButtonStyle())
                    .disabled(migratablePairs.isEmpty)
                }
            }
            }
        }
    }

    var externalPane: some View {
        let entries = externalEntries
        let isFiltered = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return AppAlignedTableContainer {
            VStack(spacing: 0) {
            AppPaneHeader(
                title: "外部目录".localized,
                countText: "%lld 个目录".localizedFormat(Int64(entries.count)),
                sizeSummary: customDirSizeSummary(for: entries)
            )

            directoryColumnHeader(sorting: $externalSort)

            Group {
                if isScanning && entries.isEmpty {
                    AppEmptyStateView(icon: "magnifyingglass", title: "正在扫描...".localized)
                } else if entries.isEmpty {
                    if isFiltered {
                        AppEmptyStateView(icon: "doc.text.magnifyingglass", title: "未找到匹配目录".localized)
                    } else if !pairs.isEmpty {
                        AppEmptyStateView(icon: "server.rack", title: "当前无外部目录".localized)
                    } else {
                        AppEmptyStateView(icon: "server.rack", title: "未添加目录迁移".localized)
                    }
                } else {
                    let hasActiveTasks = migrationTasks.hasUnfinishedJobs
                    List(selection: $selectedExternalIDs) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { indexed in
                            let entry = indexed.element
                            let activeJob = hasActiveTasks ? activeJob(for: entry.config) : nil
                            CustomDirRowView(
                                entry: entry,
                                isSelected: selectedExternalIDs.contains(entry.id),
                                onDeleteLink: deleteLocalLink,
                                onRemove: removeConfig,
                                onMount: { mountEntry($0) },
                                onUnmount: unmountEntry,
                                onRestore: { restoreVolumeEntry($0) },
                                activeStatus: activeJob?.badgeStatus,
                                onViewTask: activeJob.map { job in { migrationTasks.openJobDetail(job) } }
                            )
                            .tag(entry.id)
                            .listRowInsets(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
                            .modifier(AppListRowAppearance(isSelected: selectedExternalIDs.contains(entry.id), index: indexed.offset))
                            .modifier(ContentView.RowSeparatorVisibility())
                        }
                    }
                    .listStyle(.plain)
                    .background(AppListSelectionAppearance(onClearSelection: {
                        withAnimation(AppMotion.rowSelection) {
                            selectedExternalIDs.removeAll()
                        }
                    }))
                    .modifier(ContentView.TransparentListBackground())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                AppPaneActionBar(animationToken: selectedExternalIDs.count) {
                    if !selectedExternalIDs.isEmpty {
                        AppPaneSelectionChip(
                            text: "%lld 个目录".localizedFormat(Int64(selectedExternalIDs.count)),
                            onClear: { selectedExternalIDs.removeAll() }
                        )
                    }
                } trailing: {
                    Button(action: restoreSelected) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(AppIconMetrics.action)
                            Text(restoreButtonTitle)
                        }
                        .frame(minWidth: 96)
                    }
                    .buttonStyle(AppListPrimaryButtonStyle())
                    .disabled(allRestorablePairs.isEmpty)

                    Button(action: relinkSelected) {
                        HStack(spacing: 5) {
                            Image(systemName: "link")
                                .font(AppIconMetrics.action)
                            Text(relinkButtonTitle)
                        }
                        .frame(minWidth: 96)
                    }
                    .buttonStyle(AppListPrimaryButtonStyle())
                    .disabled(relinkablePairs.isEmpty)
                }
            }
            }
        }
    }

    func directoryColumnHeader(sorting: Binding<ContentView.AppListSort>) -> some View {
        AppTableColumnHeaderBar(leadingInset: 12, trailingInset: 12, horizontalMargin: 4, topPadding: 2) {
            AppListColumns {
                AppSortableColumnButton(
                    title: "名称".localized,
                    isSelected: sorting.wrappedValue.option == .name,
                    ascending: sorting.wrappedValue.ascending,
                    alignment: .leading
                ) {
                    sorting.wrappedValue.select(.name)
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
}
