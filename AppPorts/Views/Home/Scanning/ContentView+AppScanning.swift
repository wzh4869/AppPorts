import SwiftUI
import AppKit

extension ContentView {
    var canMoveOut: Bool {
        if localMoveSelection.contains(where: { $0.bodyMigrationPolicy == .localOnly }) { return true }
        guard externalDriveURL != nil else { return false }
        
        // 至少有一个可迁移的应用
        let validApps = selectedLocalApps.compactMap { id in
            localApps.first { $0.id == id }
        }.filter { !$0.isSystemApp && !$0.isRunning && $0.status != AppStatus.linked && activeJob(for: $0) == nil }
        
        return !validApps.isEmpty
    }
    
    var canLinkIn: Bool {
        // 至少有一个可链接的应用
        let validApps = selectedExternalApps.compactMap { id in
            externalApps.first { $0.id == id }
        }.filter { ($0.status == AppStatus.unlinked || $0.status == AppStatus.external || $0.status == AppStatus.partialLinked) && activeJob(for: $0) == nil }
        
        return !validApps.isEmpty
    }

    var canMoveBack: Bool {
        !selectedExternalApps.compactMap { id in
            externalApps.first { $0.id == id }
        }.filter { !$0.isRunning && activeJob(for: $0) == nil }.isEmpty
    }
    
    func getLinkButtonTitle() -> String {
        let validApps = selectedExternalApps.compactMap { id in
            externalApps.first { $0.id == id }
        }.filter { ($0.status == AppStatus.unlinked || $0.status == AppStatus.external || $0.status == AppStatus.partialLinked) && activeJob(for: $0) == nil }
        
        if selectedExternalApps.isEmpty || validApps.isEmpty {
            return "链接回本地".localized
        }
        
        if validApps.count == 1 {
            return "链接回本地".localized
        }
        
        return "链接 %lld 个应用".localizedFormat(Int64(validApps.count))
    }
    
    func getRunningApplications() -> [AppRunningState.RunningApplication] {
        NSWorkspace.shared.runningApplications.map {
            AppRunningState.RunningApplication(bundleURL: $0.bundleURL, bundleIdentifier: $0.bundleIdentifier)
        }
    }

    nonisolated func joinedAppNames(_ apps: [AppItem]) -> String {
        guard !apps.isEmpty else { return "(none)" }
        return apps.map(\.displayName).joined(separator: ", ")
    }

    nonisolated func summarizeStatuses(for apps: [AppItem]) -> String {
        guard !apps.isEmpty else { return "(none)" }
        let counts = Dictionary(grouping: apps, by: \.status).map { key, value in
            "\(key)=\(value.count)"
        }
        return counts.sorted().joined(separator: ", ")
    }

    nonisolated func migrationSkipReason(
        for app: AppItem,
        allowAppStoreMigration: Bool,
        allowIOSAppMigration: Bool
    ) -> String? {
        if app.isSystemApp {
            return "system_app"
        }
        if app.isRunning {
            return "running"
        }
        if app.status == AppStatus.linked {
            return "already_linked"
        }
        if app.isIOSApp && !allowIOSAppMigration {
            return "ios_migration_disabled"
        }
        if app.isAppStoreApp && !allowAppStoreMigration {
            return "app_store_migration_disabled"
        }
        return nil
    }
    
    @MainActor
    func scanLocalApps(forceSizeRefresh: Bool = false) {
        scanAppLists(local: true, external: false, forceSizeRefresh: forceSizeRefresh)
    }

    @MainActor
    func scanExternalApps(forceSizeRefresh: Bool = false) {
        scanAppLists(local: false, external: true, forceSizeRefresh: forceSizeRefresh)
    }

    @MainActor
    func cancelStaleInFlightScans() {
        if localScanState.isScanning,
           let request = localScanState.request,
           request.externalDirectory != externalDriveURL || request.customPaths != customLocalScanPaths {
            localAppScanTask?.cancel()
            localAppScanTask = nil
            localScanState.cancelInFlight()
        }
        if externalScanState.isScanning,
           let request = externalScanState.request,
           request.externalDirectory != externalDriveURL || request.customPaths != customLocalScanPaths {
            externalAppScanTask?.cancel()
            externalAppScanTask = nil
            externalScanState.cancelInFlight()
        }
    }

    @MainActor
    func scanBothApps(forceSizeRefresh: Bool = false) {
        guard !operationState.isBusy else {
            prepareAppListSources(local: true, external: true)
            cancelStaleInFlightScans()
            needsAppRescan = true
            return
        }
        needsAppRescan = false
        scanAppLists(local: true, external: true, forceSizeRefresh: forceSizeRefresh)
    }

    @MainActor
    func prepareAppListSources(local: Bool, external: Bool) {
        func restore(_ pane: AppListCacheStore.Pane, from source: AppListCacheStore.Source) -> [AppItem] {
            let rows = AppListCacheStore.shared.load(pane, source: source, sizes: sizeCache)
            if !rows.isEmpty {
                AppLogger.shared.logContext("恢复首页应用清单", details: [("pane", pane.rawValue), ("count", String(rows.count))], level: "TRACE")
            }
            return rows
        }
        if local {
            let source = AppListCacheStore.Source([localAppsURL] + customLocalScanPaths.map { URL(fileURLWithPath: $0) })
            if localScanState.source != source {
                localApps.removeAll()
                selectedLocalApps.removeAll()
                localScanState.changeSource(to: source) { restore(.local, from: source) }
            }
        }
        if external {
            let source = AppListCacheStore.Source(externalDriveURL.map { [$0] } ?? [])
            if externalScanState.source != source {
                if let prevPath = externalScanState.source?.directories.first?.path,
                   !externalApps.isEmpty {
                    externalAppsCacheByPath[DiskEjectionController.standardizedPath(prevPath)] = externalApps
                }
                selectedExternalApps.removeAll()
                externalScanState.changeSource(to: source) { restore(.external, from: source) }
                if let targetPath = externalDriveURL.map({ DiskEjectionController.standardizedPath($0.path) }),
                   let cached = externalAppsCacheByPath[targetPath] {
                    externalApps = cached
                } else {
                    externalApps.removeAll()
                }
            }
        }
    }

    struct PaneSizeWork {
        let isLocal: Bool
        let request: ScanRequest
        let misses: [(app: AppItem, mtime: Date?)]
    }

    @MainActor
    func scanAppLists(local: Bool, external: Bool, forceSizeRefresh: Bool) {
        guard isVisible else { return }
        if !forceSizeRefresh, isExternalVolumeSuppressedAndMounted(externalDriveURL) {
            cancelStaleInFlightScans()
            return
        }
        prepareAppListSources(local: local, external: external)
        let localRequest = local ? localScanState.begin(externalDirectory: externalDriveURL,
            customPaths: customLocalScanPaths, isManual: forceSizeRefresh) : nil
        let externalRequest = external ? externalScanState.begin(externalDirectory: externalDriveURL,
            customPaths: customLocalScanPaths, isManual: forceSizeRefresh) : nil
        guard localRequest != nil || externalRequest != nil else { return }
        let localPreviewCache = localApps.isEmpty ? sizeCache : nil
        let externalPreviewCache = externalApps.isEmpty ? sizeCache : nil
        let localRows = localApps.isEmpty ? localScanState.preview : localApps
        let externalRows = externalApps.isEmpty ? externalScanState.preview : externalApps
        let generation = AppMigrationService.maintenanceGeneration
        let runningApplications = getRunningApplications()
        let runningURLs = Set(runningApplications.compactMap(\.bundleURL))

        if let request = localRequest {
            localAppScanTask?.cancel()
            localAppScanTask = Task.detached(priority: .userInitiated) {
                if !Task.isCancelled {
                    let work: PaneSizeWork? = await withTaskGroup(of: PaneSizeWork?.self) { group in
                        if localPreviewCache != nil && !request.forceSizeRefresh {
                            group.addTask {
                                await self.verifyRestoredUpdates(localRows, request: request, isLocal: true)
                                return nil
                            }
                        }
                        group.addTask {
                            let apps = await self.discoverLocalApps(request: request, previous: localRows, runningURLs: runningURLs,
                                runningApplications: runningApplications, previewCache: localPreviewCache,
                                maintenanceGeneration: generation)
                            guard !Task.isCancelled else { return nil }
                            return await self.publishDiscoveredApps(apps, isLocal: true, request: request)
                        }
                        var discovered: PaneSizeWork?
                        for await result in group {
                            if let result { discovered = result }
                        }
                        return discovered
                    }
                    if !Task.isCancelled, let work {
                        await self.computeAndStoreSizes(misses: work.misses, isLocal: work.isLocal,
                            scanner: AppScanner(), request: work.request)
                    }
                }
                await MainActor.run {
                    if self.localScanState.request == request && self.localScanState.isScanning {
                        self.localScanState.cancelInFlight()
                    }
                }
            }
        }

        if let request = externalRequest {
            externalAppScanTask?.cancel()
            externalAppScanTask = Task.detached(priority: .userInitiated) {
                if !Task.isCancelled {
                    let work: PaneSizeWork? = await withTaskGroup(of: PaneSizeWork?.self) { group in
                        if externalPreviewCache != nil && !request.forceSizeRefresh {
                            group.addTask {
                                await self.verifyRestoredUpdates(externalRows, request: request, isLocal: false)
                                return nil
                            }
                        }
                        group.addTask {
                            let apps = await self.discoverExternalApps(request: request, previous: externalRows, runningURLs: runningURLs,
                                runningApplications: runningApplications, previewCache: externalPreviewCache)
                            guard !Task.isCancelled else { return nil }
                            return await self.publishDiscoveredApps(apps, isLocal: false, request: request)
                        }
                        var discovered: PaneSizeWork?
                        for await result in group {
                            if let result { discovered = result }
                        }
                        return discovered
                    }
                    if !Task.isCancelled, let work {
                        await self.computeAndStoreSizes(misses: work.misses, isLocal: work.isLocal,
                            scanner: AppScanner(), request: work.request)
                    }
                }
                await MainActor.run {
                    if self.externalScanState.request == request && self.externalScanState.isScanning {
                        self.externalScanState.cancelInFlight()
                    }
                }
            }
        }
    }

    nonisolated func verifyRestoredUpdates(_ rows: [AppItem], request: ScanRequest, isLocal: Bool) async {
        var verified: [String: AppItem] = [:]
        for row in rows {
            if let cached = row.updateInspection, let current = cached.verifiedPreview(row) {
                verified[row.id] = current
            }
        }
        guard !verified.isEmpty else { return }
        let updates = verified
        await MainActor.run {
            guard isCurrentScan(request, isLocal: isLocal) else { return }
            let pending = isLocal ? localScanState.pendingIDs : externalScanState.pendingIDs
            let count = updates.keys.filter(pending.contains).count
            guard count > 0 else { return }
            if isLocal { localScanState.publishCachedUpdates(updates, for: request) }
            else { externalScanState.publishCachedUpdates(updates, for: request) }
            AppLogger.shared.logContext("首页预览复用更新方式",
                details: [("pane", isLocal ? "local" : "external"), ("count", String(count))], level: "TRACE")
        }
    }

    nonisolated func homeScanner(previous: [AppItem], request: ScanRequest) -> AppScanner {
        var records: [String: AppUpdateInspection] = [:]
        if !request.forceSizeRefresh {
            for row in previous { records[row.id] = row.updateInspection }
        }
        return AppScanner(cachedUpdates: records)
    }

    nonisolated func discoverLocalApps(request: ScanRequest, previous: [AppItem], runningURLs: Set<URL>,
                                   runningApplications: [AppRunningState.RunningApplication],
                                   previewCache: [String: CachedAppSize]?, maintenanceGeneration: UInt64) async -> [AppItem] {
        let scanner = homeScanner(previous: previous, request: request)
        var apps: [AppItem] = []
        for root in [localAppsURL] + request.customPaths.map({ URL(fileURLWithPath: $0) }) {
            guard await MainActor.run(body: { isCurrentScan(request, isLocal: true) }) else { return [] }
            let batch = await scanner.scanLocalApps(at: root, runningAppURLs: runningURLs,
                externalAppsDir: request.externalDirectory, runningApplications: runningApplications,
                onProgress: previewPublisher(for: request, isLocal: true, completed: apps, cache: previewCache))
            apps = mergeLocalApps(apps, with: batch)
        }

        for app in apps {
            guard await MainActor.run(body: { isCurrentScan(request, isLocal: true) && !operationState.isBusy }) else { break }
            _ = AppPortalMaintenance.refreshEntries(at: app.path, expectedGeneration: maintenanceGeneration)
        }
        guard await MainActor.run(body: { isCurrentScan(request, isLocal: true) }) else { return [] }
        let retired = AppMigrationService().reconcileHomebrew(expectedGeneration: maintenanceGeneration)
        if !retired.isEmpty { apps.removeAll { retired.contains(HomebrewCaskRouting.localPath($0.path)) } }
        do { try AppSearchRecordStore.shared.reconcileLocalPresence() }
        catch { AppLogger.shared.logError("核对本地入口搜索状态失败", error: error) }
        return apps
    }

    nonisolated func discoverExternalApps(request: ScanRequest, previous: [AppItem], runningURLs: Set<URL>,
                                      runningApplications: [AppRunningState.RunningApplication],
                                      previewCache: [String: CachedAppSize]?) async -> [AppItem] {
        guard let root = request.externalDirectory else { return [] }
        let scanner = homeScanner(previous: previous, request: request)
        var apps: [AppItem] = []
        for localDir in [localAppsURL] + request.customPaths.map({ URL(fileURLWithPath: $0) }) {
            guard await MainActor.run(body: { isCurrentScan(request, isLocal: false) }) else { return [] }
            let batch = await scanner.scanExternalApps(at: root, localAppsDir: localDir,
                runningAppURLs: runningURLs, runningApplications: runningApplications,
                onProgress: previewPublisher(for: request, isLocal: false, completed: apps, cache: previewCache))
            apps = mergeExternalApps(apps, with: batch)
        }
        return apps
    }

    nonisolated func previewPublisher(for request: ScanRequest, isLocal: Bool, completed: [AppItem],
                                  cache: [String: CachedAppSize]?) -> (([String: AppItem]) -> Void)? {
        guard let cache else { return nil }
        let previous = fillCachedSizes(into: completed, cache: cache, isLocal: isLocal).filled
        var directory: [String: AppItem] = [:]
        return { changes in
            for (key, var app) in changes {
                if let entry = cache[app.id] {
                    let mtime = self.bundleModificationDate(for: app)
                    _ = self.applyCachedSize(entry, to: &app, mtime: mtime, isLocal: isLocal)
                }
                directory[key] = app
            }
            let current = Array(directory.values)
            let rows = previous.isEmpty ? current : (isLocal
                ? self.mergeLocalApps(previous, with: current) : self.mergeExternalApps(previous, with: current))
            DispatchQueue.main.async {
                guard self.isCurrentScan(request, isLocal: isLocal) else { return }
                if isLocal {
                    self.localScanState.publishPreview(rows, for: request)
                } else {
                    self.externalScanState.publishPreview(rows, for: request)
                }
            }
        }
    }

    nonisolated func mergeLocalApps(_ existing: [AppItem], with scanned: [AppItem]) -> [AppItem] {
        guard !existing.isEmpty else { return scanned }
        let paths = Set(existing.map(\.id))
        return existing + scanned.filter { !paths.contains($0.id) }
    }

    nonisolated func mergeExternalApps(_ existingApps: [AppItem], with scannedApps: [AppItem]) -> [AppItem] {
        var mergedApps = existingApps
        var indexByPath: [String: Int] = [:]
        for (index, app) in existingApps.enumerated() { indexByPath[app.id] = index }
        for app in scannedApps {
            let path = app.id
            if let index = indexByPath[path] {
                let isRunning = mergedApps[index].isRunning || app.isRunning
                if shouldPreferExternalApp(app, over: mergedApps[index]) {
                    mergedApps[index] = app
                }
                mergedApps[index].isRunning = isRunning
            } else {
                indexByPath[path] = mergedApps.count
                mergedApps.append(app)
            }
        }
        return mergedApps
    }

    nonisolated func shouldPreferExternalApp(_ candidate: AppItem, over existing: AppItem) -> Bool {
        externalAppStatusRank(candidate.status) > externalAppStatusRank(existing.status)
    }

    nonisolated func externalAppStatusRank(_ status: String) -> Int {
        switch status {
        case AppStatus.linked:
            return 3
        case AppStatus.partialLinked:
            return 2
        case AppStatus.unlinked, AppStatus.external:
            return 1
        default:
            return 0
        }
    }
    
}
