import SwiftUI
import AppKit

extension DataDirsView {
    func scanLibraryDirs(for app: AppItem, useCachedResult: Bool = true,
                                 forceSizeRefresh: Bool = false,
                                 completion: (([DataDirItem]) -> Void)? = nil) {
        guard isVisible else { return }
        directoryScanTask?.cancel()
        let scanToken = UUID()
        libraryScanToken = scanToken
        isScanning = true
        appDataPermissionIncomplete = false
        let context = AppDataScanCache.Context(app: app, externalRoot: externalDriveURL,
            splitMode: MigrationPreferences.isPartialWeChatMigrationEnabled(for: app.path),
            recordsRevision: operationState.recordsRevision)
        // Preserve the current list while the same context refreshes. Switching
        // app, volume, split mode or record revision must not show another context.
        if displayedAppDataContext != context {
            libraryItems = []
            libraryReadIssues = []
            libraryIdentityIssue = nil
            displayedAppDataContext = nil
        }
        directoryScanTask = Task.detached(priority: .userInitiated) {
            // Probe the current process before reading any protected app data, even on cache hits.
            let permission = LaunchReadinessChecker.fullDiskAccessState()
            guard !Task.isCancelled else { return }
            guard permission == .granted else {
                await MainActor.run {
                    guard self.libraryScanToken == scanToken else { return }
                    self.appDataScanCache.removeAll()
                    self.appDataSizeSummaries = [:]
                    self.cancelAppListSizeScan()
                    self.displayedAppDataContext = nil
                    self.libraryItems = []
                    self.libraryReadIssues = []
                    self.libraryIdentityIssue = nil
                    self.appDataPermissionIncomplete = true
                    self.isScanning = false
                    AppLogger.shared.log("应用数据扫描已停止：读取权限未就绪", level: "WARN")
                }
                return
            }
            let cached = await MainActor.run {
                useCachedResult && !forceSizeRefresh
                    ? self.appDataScanCache.snapshot(for: context, permission: permission) : nil
            }
            if let cached {
                await MainActor.run {
                    guard self.libraryScanToken == scanToken else { return }
                    self.applyAppDataSnapshot(cached)
                    self.syncAppListSummary(from: cached)
                    self.isScanning = false
                    AppLogger.shared.logContext("应用数据扫描使用缓存", details: [("app_name", app.displayName)])
                    completion?(cached.items)
                }
                return
            }
            AppLogger.shared.logContext("开始扫描应用数据目录", details: [("app_name", app.displayName)])
            let matchesWeChatName = app.displayName.localizedCaseInsensitiveContains("wechat")
            let isWeChat: Bool
            let containerIdentifier: String
            if case .success(let identity) = AppIdentityResolver.resolve(at: app.displayURL) {
                isWeChat = matchesWeChatName || identity.bundleIdentifier == PartialWeChatMigrationPolicy.bundleIdentifier
                containerIdentifier = isWeChat ? identity.bundleIdentifier : PartialWeChatMigrationPolicy.bundleIdentifier
            } else {
                isWeChat = matchesWeChatName
                containerIdentifier = PartialWeChatMigrationPolicy.bundleIdentifier
            }
            let scanner = DataDirScanner(partialWeChatMigrationEnabled: context.splitMode && isWeChat,
                                         weChatContainerIdentifier: containerIdentifier)
            let isSandboxed = await scanner.isSandboxed(app)
            guard !Task.isCancelled else { return }
            let result = await scanner.scanLibraryDirsWithDiagnostics(for: app, externalRootURL: context.externalRoot)
            guard !Task.isCancelled else { return }
            let items = WeChatAccountMigrationService.groupedItems(result.items, splitMode: context.splitMode && isWeChat,
                                                                   containerIdentifier: containerIdentifier)
            var snapshot = AppDataScanCache.Snapshot(context: context, items: items,
                readIssues: result.readIssues, identityIssue: result.identityIssue,
                isSandboxed: isSandboxed, isWeChat: isWeChat, containerIdentifier: containerIdentifier)
            let pausedMountDirectories = result.pausedMountDirectories
            let sizeCachePolicy = result.sizeCachePolicy
            let cacheEpoch = ToolDirectorySizeCacheStore.appDataDirectories.currentEpoch()
            let persistentSnapshot = ToolDirectorySizeCacheStore.appDataDirectories.load()
            var pendingIndices: [Int] = []
            for i in items.indices {
                if !forceSizeRefresh, items[i].weChatSplitMembers.isEmpty,
                   let measurementURL = items[i].sizeMeasurementURL,
                   !directoryIncludesPausedMount(at: measurementURL, pausedMountDirectories: pausedMountDirectories),
                   let cacheIdentity = sizeCachePolicy.cacheIdentity(for: items[i]),
                   let cachedEntry = persistentSnapshot.entries[items[i].path.standardizedFileURL.path],
                   cachedEntry.identity == cacheIdentity {
                    snapshot.items[i].applySize(DirectorySizeResult(bytes: cachedEntry.bytes, allocatedBytes: cachedEntry.allocatedBytes))
                    if cachedEntry.needsAllocatedBytesBackfill {
                        pendingIndices.append(i)
                    }
                } else {
                    pendingIndices.append(i)
                }
            }
            let discoveredSnapshot = snapshot
            await MainActor.run {
                guard self.libraryScanToken == scanToken else { return }
                self.applyAppDataSnapshot(discoveredSnapshot)
            }
            // Ordinary visits can reuse measured sizes; explicit refresh/migration cannot.
            let sizing = AppDataDetailSizing(items: items, policy: sizeCachePolicy, paused: pausedMountDirectories,
                                             forceRefresh: forceSizeRefresh)
            let work = sizing.groups(for: pendingIndices)
            let sizedItems = await withTaskGroup(of: [AppDataDetailSizing.Row].self) { group in
                var results: [AppDataDetailSizing.Row] = []
                var iterator = work.makeIterator()
                for _ in 0..<min(4, work.count) {
                    guard !Task.isCancelled, let indices = iterator.next() else { break }
                    let anchorURL = indices.first.flatMap { items[$0].sizeMeasurementURL ?? items[$0].path } ?? app.displayURL
                    group.addTask {
                        await DiskScanScheduler.run(at: anchorURL) { isCancelled in
                            sizing.measure(indices, shouldCancel: isCancelled)
                        }
                    }
                }
                for await batch in group {
                    results.append(contentsOf: batch)
                    if !Task.isCancelled, let indices = iterator.next() {
                        let anchorURL = indices.first.flatMap { items[$0].sizeMeasurementURL ?? items[$0].path } ?? app.displayURL
                        group.addTask {
                            await DiskScanScheduler.run(at: anchorURL) { isCancelled in
                                sizing.measure(indices, shouldCancel: isCancelled)
                            }
                        }
                    }
                }
                return results
            }
            guard !Task.isCancelled else { return }
            var newCacheEntries: [ToolDirectorySizeCacheStore.Entry] = []
            for (i, measured, memberResults, entry) in sizedItems {
                snapshot.items[i].applySize(measured)
                if !memberResults.isEmpty && snapshot.items[i].weChatSplitMembers.count == memberResults.count {
                    for memberIndex in memberResults.indices {
                        snapshot.items[i].weChatSplitMembers[memberIndex].applySize(memberResults[memberIndex])
                    }
                }
                snapshot.readIssues.append(contentsOf: measured.readIssues)
                if let entry {
                    newCacheEntries.append(entry)
                }
            }
            if !newCacheEntries.isEmpty {
                ToolDirectorySizeCacheStore.appDataDirectories.merge(newCacheEntries, startedAtEpoch: cacheEpoch)
            }
            let completedSnapshot = snapshot
            await MainActor.run {
                guard self.libraryScanToken == scanToken,
                      self.operationState.recordsRevision == context.recordsRevision else { return }
                self.applyAppDataSnapshot(completedSnapshot)
                self.syncAppListSummary(from: completedSnapshot)
                self.appDataScanCache.store(completedSnapshot)
                self.isScanning = false
                AppLogger.shared.logContext("应用数据目录扫描及大小统计完成",
                    details: [("app_name", app.displayName), ("count", String(completedSnapshot.items.count))])
                completion?(completedSnapshot.items)
            }
        }
    }

}
