import SwiftUI
import AppKit

extension DataDirsView {
    // MARK: - 扫描逻辑

    func refreshOperationRecords() {
        guard isVisible else { return }
        recordRefreshTask?.cancel()
        let token = UUID()
        recordRefreshToken = token
        let apps = localApps
        let activeDriveURL = externalDriveURL
        let multiDriveScoped = ExternalDriveRegistry.shared.drives.count >= 2 && activeDriveURL != nil
        let targetVolumeRoot = activeDriveURL.flatMap {
            DiskEjectionController.mountedExternalVolumeRoot(for: $0)
                ?? ExternalDriveRegistry.externalVolumeRoot(from: $0.path)
        }
        let targetVolumeUUID = activeDriveURL.flatMap {
            ExternalDriveRegistry.shared.drive(matching: $0)?.volumeUUID
        }
        recordRefreshTask = Task.detached(priority: .utility) {
            do {
                // 迁移记录含大目录的校验清单，解析和等待记录锁不能占用主线程。
                let inspection = try ContainerMountStore.shared.recordsForInspection()
                let currentPaths = DataCleanupResolution.currentDataPaths(for: inspection.transfers)
                let relevantMounts: [ContainerMountRecord]
                let relevantLinks: [ManagedDataLinkRecord]
                if multiDriveScoped, let activeDriveURL {
                    relevantMounts = inspection.mounts.filter { rec in
                        ExternalDriveRegistry.belongsToDrive(
                            recordPath: rec.imagePath ?? rec.externalRootPath,
                            recordVolumeUUID: rec.backingVolumeUUID,
                            targetURL: activeDriveURL,
                            targetVolumeRoot: targetVolumeRoot,
                            targetVolumeUUID: targetVolumeUUID
                        )
                    }
                    relevantLinks = inspection.managedLinks.filter { link in
                        ExternalDriveRegistry.belongsToDrive(
                            recordPath: link.destinationPath,
                            targetURL: activeDriveURL,
                            targetVolumeRoot: targetVolumeRoot,
                            targetVolumeUUID: targetVolumeUUID
                        )
                    }
                } else {
                    relevantMounts = inspection.mounts
                    relevantLinks = inspection.managedLinks
                }
                // 使用持久化的数据迁移记录，不扫描各应用目录，也不把应用本体迁移当作数据迁移。
                let identifiers = Set(relevantMounts.compactMap(\.bundleIdentifier)
                    + relevantLinks.compactMap(\.bundleIdentifier))
                var migratedIDs: Set<String> = []
                if !identifiers.isEmpty {
                    for app in apps {
                        guard !Task.isCancelled else { return }
                        if let identifier = CodeSigner.bundleIdentifier(at: app.displayURL), identifiers.contains(identifier) {
                            migratedIDs.insert(app.id)
                        }
                    }
                }
                let migratedSnapshot = migratedIDs
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.recordRefreshToken == token else { return }
                    self.migratedAppDataIDs = migratedSnapshot
                    self.dataTransfers = inspection.transfers
                    self.currentDataPaths = currentPaths
                    self.preservedMaterials = inspection.preservedMaterials
                    self.pendingCleanups = inspection.cleanups
                    if let error = inspection.validationError {
                        self.requestedRestoredPaths = nil
                        self.errorMessage = error.localizedDescription
                        self.showError = true
                    } else {
                        self.updateRestoredCleanupResolution(with: inspection.transfers)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.recordRefreshToken == token else { return }
                    self.requestedRestoredPaths = nil
                    self.errorMessage = error.localizedDescription
                    self.showError = true
                }
            }
        }
    }

    func updateRestoredCleanupResolution(with transfers: [DataTransferRecord]) {
        if let paths = requestedRestoredPaths {
            requestedRestoredPaths = nil
            if !DataCleanupResolution.retainedTransfers(in: transfers, at: paths).isEmpty {
                cleanupResolution = .restored(paths)
                return
            }
        } else if case .restored(let paths)? = cleanupResolution,
                  DataCleanupResolution.retainedTransfers(in: transfers, at: paths).isEmpty {
            cleanupResolution = nil
        } else {
            return
        }
        appDataScanCache.removeAll()
        if let app = selectedApp { scanLibraryDirs(for: app, useCachedResult: false) }
    }

    func cancelAppListSizeScan() {
        appListSizeTask?.cancel()
        appListSizeScanToken = UUID()
        inFlightBatchSizedAppIDs.removeAll()
        isBatchSizingApps = false
    }

    var isExternalVolumeSuppressedAndMounted: Bool {
        guard let root = externalDriveURL, diskEjection.suppressesVolumeAccess(at: root) else { return false }
        return DiskEjectionController.mountedExternalVolumeRoot(for: root) != nil
    }

    func suspendDirectoryScans() {
        requestedRestoredPaths = nil
        recordRefreshTask?.cancel()
        recordRefreshToken = UUID()
        if isScanning { hasLoadedDirectories = false }
        directoryScanTask?.cancel()
        dotFolderScanToken = UUID()
        libraryScanToken = UUID()
        isScanning = false
        appListSizeNeedsResume = false
        cancelAppListSizeScan()
    }

    func clearAppDataSelection() {
        directoryScanTask?.cancel()
        libraryScanToken = UUID()
        libraryItems = []
        libraryReadIssues = []
        libraryIdentityIssue = nil
        displayedAppDataContext = nil
        selectedItemID = nil
        selectedAppIsWeChat = false
        appDataPermissionIncomplete = false
        isScanning = false
    }

    func refreshExternalDriveMountPreference() {
        externalDrivePrefersMountMigration = DataDirMountPreference.prefersMountMigration(for: externalDriveURL)
    }

    func reloadCurrentTab(forceToolSizeRefresh: Bool = false, useCachedAppData: Bool = false) {
        guard isVisible else { return }
        if selectedTab == .appDirs {
            refreshOperationRecords()
        } else {
            requestedRestoredPaths = nil
            recordRefreshTask?.cancel()
            recordRefreshToken = UUID()
        }
        AppLogger.shared.logContext(
            "刷新数据目录当前标签",
            details: [
                ("selected_tab", selectedTab == .toolDirs ? "toolDirs" : "appData"),
                ("selected_app", selectedApp?.displayName)
            ],
            level: "TRACE"
        )
        // 工具目录与目录迁移共用挂载预检前，刷新一次按钮默认方式。
        refreshExternalDriveMountPreference()
        if selectedTab == .toolDirs {
            cancelAppListSizeScan()
            libraryScanToken = UUID()
            scanDotFolders(forceSizeRefresh: forceToolSizeRefresh)
        } else {
            dotFolderScanToken = UUID()
            if let app = selectedApp {
                scanLibraryDirs(for: app, useCachedResult: useCachedAppData, forceSizeRefresh: forceToolSizeRefresh)
            } else {
                clearAppDataSelection()
            }
            scanAppListSizes(forceSizeRefresh: forceToolSizeRefresh)
        }
    }

    func markSubTabOpened(_ tab: DataTab) {
        switch tab {
        case .toolDirs: hasOpenedToolDirs = true
        case .appDirs: hasOpenedAppDirs = true
        }
    }

    func invalidateAppDataCaches() {
        appDataSizeSummaries.removeAll()
        appDataScanCache.removeAll()
        completedBatchSizedAppIDs.removeAll()
        inFlightBatchSizedAppIDs.removeAll()
    }

    func scanAppListSizes(forceSizeRefresh: Bool = false) {
        guard isVisible, selectedTab == .appDirs else { return }
        if operationState.isBusy {
            appListSizeNeedsResume = true
            cancelAppListSizeScan()
            return
        }
        appListSizeNeedsResume = false
        let apps = localApps
        let appIDs = Set(apps.map(\.id))
        if !forceSizeRefresh, !appIDs.isEmpty {
            if completedBatchSizedAppIDs == appIDs,
               appIDs.allSatisfy({ appDataSizeSummaries[$0] != nil }) {
                isBatchSizingApps = false
                return
            }
            if isBatchSizingApps, inFlightBatchSizedAppIDs == appIDs {
                return
            }
        }
        if forceSizeRefresh {
            completedBatchSizedAppIDs.removeAll()
        }
        appListSizeTask?.cancel()
        let token = UUID()
        appListSizeScanToken = token
        guard !apps.isEmpty else {
            completedBatchSizedAppIDs.removeAll()
            inFlightBatchSizedAppIDs.removeAll()
            appDataSizeSummaries = [:]
            isBatchSizingApps = false
            return
        }
        inFlightBatchSizedAppIDs = appIDs
        isBatchSizingApps = true
        let selectedExternalRoot = externalDriveURL
        let priorityIDs = Set([selectedApp?.id].compactMap { $0 }).union(migratedAppDataIDs)
        appListSizeTask = Task.detached(priority: .utility) {
            let permission = LaunchReadinessChecker.fullDiskAccessState()
            guard !Task.isCancelled else { return }
            guard permission == .granted else {
                await MainActor.run {
                    guard self.appListSizeScanToken == token else { return }
                    self.completedBatchSizedAppIDs.removeAll()
                    self.inFlightBatchSizedAppIDs.removeAll()
                    self.appDataSizeSummaries = [:]
                    self.isBatchSizingApps = false
                    AppLogger.shared.log("应用列表大小统计已停止：完全磁盘访问权限未就绪", level: "WARN")
                }
                return
            }
            let scanner = DataDirScanner()
            let plan = await scanner.buildAppDataBatchPlan(for: apps, externalRootURL: selectedExternalRoot)
            guard !Task.isCancelled else { return }
            await DataDirScanner.measureAppDataBatch(
                plan: plan,
                apps: apps,
                priorityAppIDs: priorityIDs,
                forceRefresh: forceSizeRefresh
            ) { updates in
                await MainActor.run {
                    guard self.appListSizeScanToken == token else { return }
                    for (appID, summary) in updates {
                        self.appDataSizeSummaries[appID] = summary
                    }
                }
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.appListSizeScanToken == token else { return }
                let validIDs = Set(apps.map(\.id))
                self.appDataSizeSummaries = self.appDataSizeSummaries.filter { validIDs.contains($0.key) }
                self.completedBatchSizedAppIDs = validIDs
                self.inFlightBatchSizedAppIDs.removeAll()
                self.isBatchSizingApps = false
            }
        }
    }

    func scanDotFolders(forceSizeRefresh: Bool = false) {
        guard isVisible else { return }
        directoryScanTask?.cancel()
        let scanToken = UUID()
        dotFolderScanToken = scanToken
        isScanning = true
        dotFolderReadIssues = []
        let selectedExternalRoot = externalDriveURL
        let scanID = AppLogger.shared.makeOperationID(prefix: "scan-dot-folders")
        AppLogger.shared.logContext(
            "开始扫描工具目录",
            details: [
                ("scan_id", scanID),
                ("external_root", selectedExternalRoot?.path)
            ]
        )
        directoryScanTask = Task.detached(priority: .userInitiated) {
            let scanner = DataDirScanner()
            let items = await scanner.scanKnownDotFolders(externalRootURL: selectedExternalRoot)
            let pausedMounts = await scanner.pausedMountDirectoriesSnapshot()
            guard !Task.isCancelled else { return }
            var snapshot = ToolDirectorySizeCacheStore.shared.load()
            let identities = items.map { ToolDirectorySizeCacheStore.identity(for: $0) }
            var initialItems = items
            var missingIndices: [Int] = []
            for i in items.indices {
                let key = items[i].path.standardizedFileURL.path
                // 卷没挂上时原路径只是只读占位：统计只会得到 0，还会让用户以为数据被清空了。
                if directoryIncludesPausedMount(at: items[i].path, pausedMountDirectories: pausedMounts) {
                    snapshot.entries.removeValue(forKey: key)
                    initialItems[i].size = "—"
                    continue
                }
                if !forceSizeRefresh, let identity = identities[i],
                   let cached = snapshot.entries[key], cached.identity == identity {
                    initialItems[i].applySize(DirectorySizeResult(bytes: cached.bytes, allocatedBytes: cached.allocatedBytes))
                    if cached.needsAllocatedBytesBackfill {
                        missingIndices.append(i)
                    }
                } else {
                    snapshot.entries.removeValue(forKey: key)
                    missingIndices.append(i)
                }
            }
            let pausedIssues = items.compactMap { item in
                DataDirReadIssue.pausedMountIssue(at: item.path, pausedMountDirectories: pausedMounts,
                                                  isMountPoint: { DiskUtility.isMountPoint($0) })
            }
            let displayedItems = initialItems
            let pendingIndices = missingIndices
            await MainActor.run {
                guard self.dotFolderScanToken == scanToken else { return }
                self.dotFolderItems = displayedItems
                self.dotFolderReadIssues.append(contentsOf: pausedIssues)
            }
            AppLogger.shared.logContext(
                "工具目录扫描完成",
                details: [
                    ("scan_id", scanID),
                    ("count", String(items.count)),
                    ("statuses", Dictionary(grouping: items, by: \.status).map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ", "))
                ]
            )

            guard !Task.isCancelled else { return }
            // 只测量缓存缺失或用户要求刷新的目录；目录状态仍每次重新检查。
            let sizedItems = await withTaskGroup(of: (Int, DirectorySizeResult).self) { group in
                var results: [(Int, DirectorySizeResult)] = []
                var iterator = pendingIndices.makeIterator()
                var active = 0
                let maxConcurrency = 4

                // 启动初始批次
                for _ in 0..<min(maxConcurrency, pendingIndices.count) {
                    guard let i = iterator.next() else { break }
                    let measuredItem = items[i]
                    let anchorURL = measuredItem.sizeMeasurementURL ?? measuredItem.path
                    group.addTask {
                        let result = await DiskScanScheduler.run(at: anchorURL) { isCancelled in
                            measureDataDirectorySize(for: measuredItem, shouldCancel: isCancelled)
                        }
                        return (i, result)
                    }
                    active += 1
                }

                // 每完成一个再启动一个
                for await result in group {
                    results.append(result)
                    active -= 1
                    if !Task.isCancelled, let i = iterator.next() {
                        let measuredItem = items[i]
                        let anchorURL = measuredItem.sizeMeasurementURL ?? measuredItem.path
                        group.addTask {
                            let result = await DiskScanScheduler.run(at: anchorURL) { isCancelled in
                                measureDataDirectorySize(for: measuredItem, shouldCancel: isCancelled)
                            }
                            return (i, result)
                        }
                        active += 1
                    }
                }
                return results
            }

            guard !Task.isCancelled else { return }
            for (i, result) in sizedItems {
                guard result.isComplete, let identity = identities[i],
                      identity == ToolDirectorySizeCacheStore.identity(for: items[i]),
                      let target = items[i].sizeMeasurementURL else { continue }
                let path = items[i].path.standardizedFileURL.path
                snapshot.entries[path] = .init(identity: identity, sourcePath: path,
                    targetPath: target.resolvingSymlinksInPath().standardizedFileURL.path,
                    bytes: result.bytes, allocatedBytes: result.allocatedBytes, measuredAt: Date())
            }
            let completedSnapshot = snapshot
            await MainActor.run {
                guard self.dotFolderScanToken == scanToken else { return }
                if !pendingIndices.isEmpty { ToolDirectorySizeCacheStore.shared.save(completedSnapshot) }
                for (i, result) in sizedItems {
                    guard i < self.dotFolderItems.count else { continue }
                    self.dotFolderItems[i].applySize(result)
                    self.dotFolderReadIssues.append(contentsOf: result.readIssues)
                }
                self.isScanning = false
            }
        }
    }

    func applyAppDataSnapshot(_ snapshot: AppDataScanCache.Snapshot) {
        displayedAppDataContext = snapshot.context
        libraryItems = snapshot.items
        libraryReadIssues = snapshot.readIssues
        libraryIdentityIssue = snapshot.identityIssue
        selectedAppIsWeChat = snapshot.isWeChat
        weChatContainerIdentifier = snapshot.containerIdentifier
        appDataPermissionIncomplete = false
    }

    func syncAppListSummary(from snapshot: AppDataScanCache.Snapshot) {
        let displaySummary = DataDirDisplaySizeSummary(
            items: snapshot.items,
            hasReadIssues: !snapshot.readIssues.isEmpty || snapshot.identityIssue != nil
        )
        appDataSizeSummaries[snapshot.context.app.id] = AppDataRowSizeSummary(displaySummary: displaySummary)
    }

}
