import SwiftUI
import AppKit

extension CustomDirsView {
    var body: some View {
        ZStack(alignment: .topLeading) {
            localPane
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                .modifier(AppListPanelStyle())
                .modifier(AppPageVisibility(isActive: selectedPane == .local))

            externalPane
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                .modifier(AppListPanelStyle())
                .modifier(AppPageVisibility(isActive: selectedPane == .external))
        }
        .padding(.horizontal, AppMetrics.pageHorizontalInset)
        .padding(.bottom, AppMetrics.pageBottomInset)
        .padding(.top, 2)
        .disabled(operationState.blocksInteraction)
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
        .onChange(of: operationState.recordsRevision) { _ in refresh() }
        .onChange(of: configStore.configs) { _ in refresh() }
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
        onCountsChanged?(localEntries.count, externalEntries.count)
    }

    var localPane: some View {
        VStack(spacing: 0) {
            AppPaneHeader(
                title: "本地文件夹".localized,
                icon: "folder",
                countText: "%lld 个目录".localizedFormat(Int64(localEntries.count))
            )

            directoryColumnHeader

            ZStack {
                AppSurfaceColors.content.ignoresSafeArea()

                if isScanning && localEntries.isEmpty {
                    AppEmptyStateView(icon: "magnifyingglass", title: "正在扫描...".localized)
                } else if localEntries.isEmpty {
                    AppEmptyStateView(icon: "folder.badge.plus", title: "未添加目录迁移".localized)
                } else {
                    List(selection: $selectedLocalIDs) {
                        ForEach(Array(localEntries.enumerated()), id: \.element.id) { indexed in
                            let entry = indexed.element
                            let activeJob = activeJob(for: entry.config)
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
                            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                            .modifier(AppListRowAppearance(isSelected: selectedLocalIDs.contains(entry.id), index: indexed.offset))
                            .modifier(ContentView.RowSeparatorVisibility())
                        }
                    }
                    .listStyle(.plain)
                    .modifier(ContentView.TransparentListBackground())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            AppPaneActionBar {
                if !selectedLocalIDs.isEmpty {
                    Text("%lld 个目录".localizedFormat(Int64(selectedLocalIDs.count)))
                        .monospacedDigit()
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

    var externalPane: some View {
        VStack(spacing: 0) {
            AppPaneHeader(
                title: "外部文件夹/卷".localized,
                icon: "externaldrive",
                countText: "%lld 个目录".localizedFormat(Int64(externalEntries.count))
            )

            directoryColumnHeader

            ZStack {
                AppSurfaceColors.content.ignoresSafeArea()

                if externalEntries.isEmpty {
                    AppEmptyStateView(icon: "externaldrive.badge.plus", title: "未添加目录迁移".localized)
                } else {
                    List(selection: $selectedExternalIDs) {
                        ForEach(Array(externalEntries.enumerated()), id: \.element.id) { indexed in
                            let entry = indexed.element
                            let activeJob = activeJob(for: entry.config)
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
                            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                            .modifier(AppListRowAppearance(isSelected: selectedExternalIDs.contains(entry.id), index: indexed.offset))
                            .modifier(ContentView.RowSeparatorVisibility())
                        }
                    }
                    .listStyle(.plain)
                    .modifier(ContentView.TransparentListBackground())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            AppPaneActionBar {
                if !selectedExternalIDs.isEmpty {
                    Text("%lld 个目录".localizedFormat(Int64(selectedExternalIDs.count)))
                        .monospacedDigit()
                }
            } trailing: {
                Button(action: restoreSelected) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.turn.up.left")
                            .font(AppIconMetrics.action)
                        Text(restoreButtonTitle)
                    }
                    .frame(minWidth: 96)
                }
                .buttonStyle(AppListPrimaryButtonStyle(isSecondary: true))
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

    var directoryColumnHeader: some View {
        AppListColumns {
            Text("名称".localized)
        } size: {
            Text("大小".localized)
        } actions: {
            Color.clear.frame(height: 1)
        }
        .font(AppTypography.captionMedium)
        .foregroundColor(.secondary)
        .padding(.horizontal, 12)
        .frame(height: AppMetrics.tableHeaderHeight)
        .background(AppPalette.subtleFill)
        .clipShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}
