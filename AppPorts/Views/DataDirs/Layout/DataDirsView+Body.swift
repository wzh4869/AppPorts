import SwiftUI
import AppKit

extension DataDirsView {
    var body: some View {
        tabContentContainer
            .disabled(operationState.blocksInteraction)
            .onAppear(perform: handleInitialAppearance)
            .onDisappear {
                isVisible = false
                suspendDirectoryScans()
                onBatchSizingChanged?(false)
            }
        .onChange(of: activeTabKey) { next in
            isVisible = next.isActive
            if next.isActive {
                markSubTabOpened(next.tab)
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
        .onChange(of: isBatchSizingApps) { sizing in
            onBatchSizingChanged?(sizing)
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
                let chosenDestination = weChatMigrationDestination ?? externalDriveURL
                weChatMigrationDestination = nil
                weChatMigrationItem = nil
                weChatMigrationMode = mode
                let configured = configuredWeChatMigrationItem(item, mode: mode, sizing: sizing)
                DispatchQueue.main.async {
                    checkMountMigrationDestination(for: configured, destination: chosenDestination)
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
                    DispatchQueue.main.async {
                        performMountMigrate(request.item, destination: request.destination, encryption: credentials, strategy: .apfsSubvolume)
                    }
                }
            }
        }
        .warningSheet($confirmRequest)
        .warningSheet($managedLinkNormalizationRequest)
        .warningSheet($migrationRiskRequest)
        .warningSheet($mountMigrationRequest)
        .sheet(item: $targetDrivePickerRequest) { request in
            MigrationTargetDrivePickerSheet(
                title: "选择数据迁移目标盘".localized,
                subtitle: String(format: "当前有多块外置盘在线，请选择「%@」要迁往的外置存储：".localized, request.item.name),
                activeDriveURL: externalDriveURL,
                requireNonEncryptedForVolume: request.isMountMigration,
                confirmTitle: "继续".localized,
                onCancel: { targetDrivePickerRequest = nil },
                onConfirm: { chosen in
                    targetDrivePickerRequest = nil
                    onSwitchExternalDrive?(chosen.url)
                    DispatchQueue.main.async {
                        if request.isMountMigration {
                            continueAskMountMigrate(request.item, destination: chosen.url)
                        } else {
                            continueAskMigrate(request.item, destination: chosen.url)
                        }
                    }
                }
            )
        }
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
        .alert("操作失败".localized, isPresented: $showError, actions: {
            Button("好的".localized, role: .cancel) {}
        }, message: {
            Text(verbatim: errorMessage)
        })
    }

    private var tabContentContainer: some View {
        // 保留已访问子页面实例，避免切换 Tab 时反复重建 HSplitView 与目录树状态。
        ZStack(alignment: .topLeading) {
            if selectedTab == .toolDirs || hasOpenedToolDirs {
                toolDirsContent
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .padding(.top, 2)
                    .modifier(AppPageVisibility(isActive: isActive && selectedTab == .toolDirs))
            }
            if selectedTab == .appDirs || hasOpenedAppDirs {
                appDirsContent
                    .modifier(AppListPanelStyle())
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .padding(.top, 2)
                    .modifier(AppPageVisibility(isActive: isActive && selectedTab == .appDirs))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .transaction { $0.animation = nil }
    }

    private func handleInitialAppearance() {
        isVisible = isActive
        markSubTabOpened(selectedTab)
        lastObservedTab = selectedTab
        refreshExternalDriveMountPreference()
        guard !hasLoadedDirectories else { return }
        hasLoadedDirectories = true
        reloadCurrentTab(useCachedAppData: true)
    }
}
