import SwiftUI
import AppKit

extension ContentView {
    /// 目录 mtime 仅用于展示缓存判断，手动刷新始终重测包内内容。
    typealias CachedAppSize = AppSizeCacheStore.Entry

    nonisolated func bundleModificationDate(for app: AppItem) -> Date? {
        (try? app.path.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// 强制刷新时先保留可用的旧大小以免闪烁，同时将所有条目加入重测队列。
    nonisolated func fillCachedSizes(
        into apps: [AppItem],
        cache: [String: CachedAppSize],
        isLocal: Bool = true,
        forceRefresh: Bool = false
    ) -> (filled: [AppItem], misses: [(app: AppItem, mtime: Date?)]) {
        var filled = apps
        var misses: [(app: AppItem, mtime: Date?)] = []
        for i in filled.indices {
            let currentMtime = bundleModificationDate(for: filled[i])
            let valid = applyCachedSize(cache[filled[i].id], to: &filled[i], mtime: currentMtime, isLocal: isLocal)
            if forceRefresh || !valid {
                misses.append((filled[i], currentMtime))
            }
        }
        return (filled, misses)
    }

    nonisolated func applyCachedSize(_ entry: CachedAppSize?, to app: inout AppItem, mtime: Date?, isLocal: Bool) -> Bool {
        guard let entry, let mtime, entry.mtime == mtime,
              entry.isLocalPortal == (isLocal && app.status == AppStatus.linked) else { return false }
        app.size = entry.size
        app.sizeBytes = entry.bytes
        return true
    }

    /// Bound independent size reads; publish completed rows in throttled batches.
    nonisolated func computeAndStoreSizes(
        misses: [(app: AppItem, mtime: Date?)],
        isLocal: Bool,
        scanner: AppScanner,
        request: ScanRequest
    ) async {
        guard !Task.isCancelled,
              await MainActor.run(body: { self.isCurrentScan(request, isLocal: isLocal) }) else { return }

        func flush(_ batch: [(index: Int, bytes: Int64)]) async -> Bool {
            guard !batch.isEmpty else {
                return await MainActor.run { !Task.isCancelled && self.isCurrentScan(request, isLocal: isLocal) }
            }
            return await MainActor.run {
                guard !Task.isCancelled, self.isCurrentScan(request, isLocal: isLocal) else { return false }
                var indexByID: [String: Int] = [:]
                if isLocal {
                    indexByID.reserveCapacity(self.localApps.count)
                    for (rowIndex, app) in self.localApps.enumerated() {
                        indexByID[app.id] = rowIndex
                    }
                } else {
                    indexByID.reserveCapacity(self.externalApps.count)
                    for (rowIndex, app) in self.externalApps.enumerated() {
                        indexByID[app.id] = rowIndex
                    }
                }
                for (index, bytes) in batch {
                    let miss = misses[index]
                    let id = miss.app.id
                    let sizeString = LocalizedByteCountFormatter.string(fromByteCount: bytes)
                    self.sizeCache[id] = CachedAppSize(
                        size: sizeString,
                        bytes: bytes,
                        mtime: miss.mtime,
                        isLocalPortal: isLocal && miss.app.status == AppStatus.linked
                    )
                    if let rowIndex = indexByID[id] {
                        if isLocal {
                            self.localApps[rowIndex].size = sizeString
                            self.localApps[rowIndex].sizeBytes = bytes
                        } else {
                            self.externalApps[rowIndex].size = sizeString
                            self.externalApps[rowIndex].sizeBytes = bytes
                        }
                    }
                }
                return true
            }
        }

        var pendingUpdates: [(index: Int, bytes: Int64)] = []
        var lastFlushNanos = DispatchTime.now().uptimeNanoseconds
        let flushIntervalNanos: UInt64 = 200_000_000

        await withTaskGroup(of: (Int, Int64).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard !Task.isCancelled, nextIndex < misses.count else { return }
                let index = nextIndex
                let app = misses[index].app
                nextIndex += 1
                group.addTask(priority: .utility) {
                    let bytes = await DiskScanScheduler.run(at: app.path) { isCancelled in
                        scanner.calculateDisplayedSize(for: app, isLocalEntry: isLocal, shouldCancel: isCancelled)
                    }
                    return (index, bytes)
                }
            }

            for _ in 0..<min(4, misses.count) {
                enqueueNext()
            }
            for await (index, bytes) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                pendingUpdates.append((index, bytes))
                let now = DispatchTime.now().uptimeNanoseconds
                if now - lastFlushNanos >= flushIntervalNanos {
                    let batch = pendingUpdates
                    pendingUpdates.removeAll(keepingCapacity: true)
                    lastFlushNanos = now
                    guard await flush(batch) else {
                        group.cancelAll()
                        return
                    }
                }
                enqueueNext()
            }
        }

        guard await flush(pendingUpdates) else { return }
        // 空列表或全部命中缓存时也必须结束进度；过期请求不能结束新一轮扫描。
        await MainActor.run {
            guard !Task.isCancelled, self.isCurrentScan(request, isLocal: isLocal) else { return }
            if !misses.isEmpty || request.forceSizeRefresh {
                let updatedAt = Date()
                AppSizeCacheStore.shared.save(entries: self.sizeCache, updatedAt: updatedAt)
            }
            if isLocal {
                self.localScanState.finish(request)
            } else {
                if let key = request.externalDirectory.map({ DiskEjectionController.standardizedPath($0.path) }) {
                    self.externalAppsCacheByPath[key] = self.externalApps
                }
                self.externalScanState.finish(request)
            }
        }
    }

    /// 统一的体积应用入口：先用缓存填充列表后赋值（命中项瞬时显示、无“计算中”闪烁），
    /// 再在后台计算缺失/失效项并写回缓存。所有扫描路径都走这里。
    @MainActor
    func isCurrentScan(_ request: ScanRequest, isLocal: Bool) -> Bool {
        isVisible
            && (isLocal ? localScanState.request : externalScanState.request) == request
            && externalDriveURL == request.externalDirectory
            && customLocalScanPaths == request.customPaths
    }

    nonisolated func publishDiscoveredApps(_ apps: [AppItem], isLocal: Bool, request: ScanRequest) async -> PaneSizeWork? {
        guard await MainActor.run(body: { self.isCurrentScan(request, isLocal: isLocal) }) else { return nil }
        let cache = await MainActor.run { self.sizeCache }
        let (filled, misses) = fillCachedSizes(into: apps, cache: cache, isLocal: isLocal,
                                             forceRefresh: request.forceSizeRefresh)
        AppLogger.shared.logContext(isLocal ? "本地应用扫描完成" : "外部应用扫描完成", details: [
            ("count", String(apps.count)), ("size_remeasure_count", String(misses.count)),
            ("status_summary", summarizeStatuses(for: apps))
        ], level: "TRACE")
        let committed = await MainActor.run {
            guard self.isCurrentScan(request, isLocal: isLocal) else { return false }
            if let source = (isLocal ? self.localScanState : self.externalScanState).source {
                AppListCacheStore.shared.save(filled, pane: isLocal ? .local : .external, source: source,
                                              context: self.updateRecommendationContext)
            }
            if isLocal {
                self.localScanState.clearPreview()
                self.localApps = filled
                self.selectedLocalApps.formIntersection(Set(self.filteredLocalApps.map(\.id)))
                // 兜底路径：启动快检之后本会话新签名的应用，仍然会在扫描完成时提醒一次。
                self.presentSignatureRepairReminderIfNeeded(
                    apps: filled.filter(\.signatureReplaced).map(\.signatureRepairEntry)
                )
            } else {
                self.externalScanState.clearPreview()
                self.externalApps = filled
                if let externalURL = request.externalDirectory {
                    let key = DiskEjectionController.standardizedPath(externalURL.path)
                    self.externalAppsCacheByPath[key] = filled
                    if filled.contains(where: { $0.status == AppStatus.linked || $0.status == AppStatus.partialLinked }) {
                        ExternalDriveRegistry.shared.markHasMigratedContent(for: externalURL)
                    }
                }
                self.selectedExternalApps.formIntersection(Set(self.filteredExternalApps.map(\.id)))
            }
            if misses.isEmpty {
                if isLocal { self.localScanState.finish(request) } else { self.externalScanState.finish(request) }
            }
            self.scheduleRunningAppsRefresh()
            return true
        }
        guard committed, !misses.isEmpty || request.forceSizeRefresh else { return nil }
        return PaneSizeWork(isLocal: isLocal, request: request, misses: misses)
    }

}
