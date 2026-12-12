import SwiftUI
import AppKit

extension DataDirsView {
    var body: some View {
        VStack(spacing: 0) {
            // ── 主内容区（仅挂载当前激活的子页面视图树，内存扫描数据与选中态保留在 DataDirsView）────────
            ZStack(alignment: .topLeading) {
                if isActive {
                    Group {
                        switch selectedTab {
                        case .toolDirs:
                            toolDirsContent
                        case .appDirs:
                            appDirsContent
                        }
                    }
                    .padding(.leading, AppMetrics.pageLeadingInset)
                    .padding(.trailing, AppMetrics.pageTrailingInset)
                    .padding(.bottom, AppMetrics.pageBottomInset)
                }
            }
            .frame(maxWidth: isActive ? .infinity : 0, maxHeight: isActive ? .infinity : 0, alignment: .topLeading)
            .transaction { $0.animation = nil }
        }
        .disabled(operationState.blocksInteraction)
        .onAppear {
            isVisible = isActive
            lastObservedTab = selectedTab
            refreshExternalDriveMountPreference()
            publishAppDataCounts()
            guard !hasLoadedDirectories else { return }
            hasLoadedDirectories = true
            reloadCurrentTab(useCachedAppData: true)
        }
        .onDisappear {
            isVisible = false
            suspendDirectoryScans()
            onBatchSizingChanged?(false)
        }
        .onChange(of: activeTabKey) { next in
            isVisible = next.isActive
            if next.isActive {
                if lastObservedTab != next.tab {
                    directoryRevealRequest = nil
                    summaryFilter = nil
                    lastObservedTab = next.tab
                }
                hasLoadedDirectories = true
                reloadCurrentTab(useCachedAppData: true)
            } else {
                suspendDirectoryScans()
            }
        }
        .onChange(of: selectedApp?.path) { _ in
            requestedRestoredPaths = nil
            selectedAppIsWeChat = false
            directorySearchText = ""
            directoryRevealRequest = nil
            summaryFilter = nil
            if let app = selectedApp, isVisible, selectedTab == .appDirs {
                scanLibraryDirs(for: app)
            } else {
                clearAppDataSelection()
            }
        }
        .onChange(of: localApps) { newApps in
            publishAppDataCounts()
            let tokens = newApps.map(LocalAppIdentityToken.init)
            guard tokens != lastObservedAppIdentities else { return }
            lastObservedAppIdentities = tokens
            // 重签名/迁移后刷新 selectedApp，避免持有旧的 isResigned 等字段
            // 更新应用展示信息和迁移标记，不因后台列表更新重新扫描数据目录。
            refreshOperationRecords()
            if let selected = selectedApp,
               let refreshed = newApps.first(where: { $0.path == selected.path }) {
                selectedApp = refreshed
            }
            let currentIDs = Set(newApps.map(\.id))
            if currentIDs != completedBatchSizedAppIDs,
               !(isBatchSizingApps && currentIDs == inFlightBatchSizedAppIDs),
               isVisible, selectedTab == .appDirs {
                scanAppListSizes(forceSizeRefresh: false)
            }
        }
        .onChange(of: isBatchSizingApps) { sizing in
            onBatchSizingChanged?(sizing)
        }
        .onChange(of: isScanningApps) { _ in
            publishAppDataCounts()
        }
        .onChange(of: appSearchText) { _ in
            publishAppDataCounts()
        }
        .onChange(of: migratedAppDataIDs) { _ in
            publishAppDataCounts()
        }
        .onChange(of: appDataSizeSummaries) { _ in
            publishAppDataCounts()
        }
        .onChange(of: appDataScopeFilter) { newScope in
            if let selected = selectedApp,
               !AppDataAppListSorter.matchesScope(
                selected,
                scope: newScope,
                migratedAppDataIDs: migratedAppDataIDs,
                summaries: appDataSizeSummaries
               ) {
                selectedApp = nil
            }
        }
        .onChange(of: operationState.recordsRevision) { _ in
            invalidateAppDataCaches()
            if isVisible { reloadCurrentTab() }
        }
        .onChange(of: externalDriveURL) { _ in
            refreshExternalDriveMountPreference()
            invalidateAppDataCaches()
            reloadCurrentTab()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { notification in
            refreshExternalDriveMountPreference()
            if let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                invalidateSizeCache(for: volumeURL)
            }
            invalidateAppDataCaches()
            if operationState.isBusy {
                deferredTabReloadAfterBusy = true
            } else if isVisible {
                reloadCurrentTab()
            }
        }
        .onChange(of: diskEjection.yieldRevision) { _ in
            guard diskEjection.suppressesVolumeAccess(at: externalDriveURL) else { return }
            deferredTabReloadAfterBusy = false
            suspendDirectoryScans()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)) { notification in
            guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
                  let root = externalDriveURL,
                  DiskEjectionController.path(root.path, isWithin: volumeURL.path) else { return }
            deferredTabReloadAfterBusy = false
            suspendDirectoryScans()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { notification in
            refreshExternalDriveMountPreference()
            if let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                invalidateSizeCache(for: volumeURL)
            }
            invalidateAppDataCaches()
            if isExternalVolumeSuppressedAndMounted {
                deferredTabReloadAfterBusy = false
                return
            }
            if operationState.isBusy {
                deferredTabReloadAfterBusy = true
            } else if isVisible {
                reloadCurrentTab()
            }
        }
        .onChange(of: refreshTrigger) { _ in
            invalidateAppDataCaches()
            clearSizeCache()
            ToolDirectorySizeCacheStore.appDataDirectories.removeAll()
            reloadCurrentTab(forceToolSizeRefresh: true)
        }
        .onChange(of: operationState.isBusy) { busy in
            if busy {
                if isBatchSizingApps {
                    appListSizeNeedsResume = true
                }
                cancelAppListSizeScan()
            } else if isExternalVolumeSuppressedAndMounted {
                deferredTabReloadAfterBusy = false
                appListSizeNeedsResume = false
            } else if deferredTabReloadAfterBusy {
                deferredTabReloadAfterBusy = false
                appListSizeNeedsResume = false
                if isVisible {
                    reloadCurrentTab()
                }
            } else if appListSizeNeedsResume, isVisible, selectedTab == .appDirs {
                appListSizeNeedsResume = false
                scanAppListSizes(forceSizeRefresh: false)
            }
        }
        .sheet(item: $weChatMigrationItem) { item in
            WeChatAccountMigrationSheet(item: item, containerIdentifier: weChatContainerIdentifier) { mode, sizing in
                weChatMigrationItem = nil
                weChatMigrationMode = mode
                let configured = configuredWeChatMigrationItem(item, mode: mode, sizing: sizing)
                DispatchQueue.main.async {
                    checkMountMigrationDestination(for: configured, destination: externalDriveURL)
                }
            }
        }
        .sheet(item: $encryptedMigrationRequest) { request in
            APFSVolumePasswordSheet(isCreating: request.volumeUUID == nil) { credentials in
                let isCurrent = { request.retryToken.map { MigrationTaskCenter.shared.canRetry($0) } ?? true }
                guard isCurrent() else { encryptedMigrationRequest = nil; return }
                if let uuid = request.volumeUUID {
                    let inspection = try ContainerMountStore.shared.recordsForInspection()
                    if let error = inspection.validationError { throw error }
                    let records = inspection.mounts + inspection.transfers.compactMap(\.recoveryMountRecord)
                    guard records.contains(where: { $0.volumeUUID.caseInsensitiveCompare(uuid) == .orderedSame }) else {
                        throw DataOperationSafety.Failure.conflict(request.item.path.path)
                    }
                    // Recovery records can also refer to already removed sibling volumes.
                    // Unlock only the UUID that blocked this operation; retry checks any remaining member.
                    let disk = DiskUtility()
                    let info = try await disk.volumeInfo(for: uuid)
                    guard isCurrent() else { encryptedMigrationRequest = nil; return }
                    if info.isLocked { try await disk.unlockVolume(uuid, passphrase: credentials.passphrase) }
                    else { try await disk.verifyPassphrase(uuid, passphrase: credentials.passphrase) }
                    guard isCurrent() else { encryptedMigrationRequest = nil; return }
                    try APFSVolumeEncryption.save(credentials, for: uuid)
                    // Split members normally share a password. Verify each online sibling before caching it.
                    let memberPaths = Set(request.item.weChatSplitMembers.map { $0.path.standardizedFileURL.path })
                    let siblings = Set(records.filter { memberPaths.contains($0.mountPointPath) }.map(\.volumeUUID))
                    for sibling in siblings where sibling.caseInsensitiveCompare(uuid) != .orderedSame {
                        guard let siblingInfo = try? await disk.volumeInfo(for: sibling), siblingInfo.isEncrypted else { continue }
                        guard isCurrent() else { encryptedMigrationRequest = nil; return }
                        do {
                            if siblingInfo.isLocked { try await disk.unlockVolume(sibling, passphrase: credentials.passphrase) }
                            else { try await disk.verifyPassphrase(sibling, passphrase: credentials.passphrase) }
                        } catch APFSVolumeEncryption.Failure.commandFailed {
                            // Older members may use a different password; ask only if the retry needs that volume.
                            continue
                        }
                        guard isCurrent() else { encryptedMigrationRequest = nil; return }
                        try APFSVolumeEncryption.save(credentials, for: sibling)
                    }
                    encryptedMigrationRequest = nil
                    DispatchQueue.main.async { request.retry?() }
                } else {
                    encryptedMigrationRequest = nil
                    DispatchQueue.main.async { performMountMigrate(request.item, encryption: credentials) }
                }
            }
        }
        // 确认弹窗
        .warningSheet($confirmRequest)
        .warningSheet($toolDirCarrierChoiceRequest)
        .warningSheet($managedLinkNormalizationRequest)
        .warningSheet($migrationRiskRequest)
        .warningSheet($mountMigrationRequest)
        .sheet(isPresented: $showReadinessCheck, onDismiss: {
            if appDataPermissionIncomplete, let app = selectedApp { scanLibraryDirs(for: app) }
            if isVisible, selectedTab == .appDirs, (appDataPermissionIncomplete || appDataSizeSummaries.isEmpty) {
                scanAppListSizes(forceSizeRefresh: false)
            }
        }) {
            ReadinessCheckSheet()
        }
        .sheet(item: $cleanupResolution) { resolution in
            let showAll = resolution == .all
            let transfers = switch resolution {
            case .all: dataTransfers
            case .restored(let paths): DataCleanupResolution.retainedTransfers(in: dataTransfers, at: paths)
            }
            DataCleanupResolutionSheet(transfers: transfers, currentDataPaths: currentDataPaths,
                pendingCleanups: showAll ? pendingCleanups : [], preservedMaterials: showAll ? preservedMaterials : [],
                title: (showAll ? "全部待处理项" : "已还原到本地").localized,
                onRetryAll: showAll ? { retryPendingOperations() } : nil, onRetry: { id in
                    DispatchQueue.main.async { retryPendingOperations(operationID: id) }
                }, onChanged: { refreshOperationRecords() }, onPermissions: {
                    DispatchQueue.main.async { showReadinessCheck = true }
                })
        }
        // 错误弹窗
        .alert("操作失败".localized, isPresented: $showError) {
            Button("好的".localized, role: .cancel) {}
        } message: {
            Text(errorMessage)
        }

    }

}
