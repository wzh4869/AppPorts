import Darwin
import Foundation

extension DataDirScanner {
    /// 测量 `AppDataBatchPlan` 中的全部去重目标，并发限 2 路，每 250ms 批量向上层发布渐进结果。
    static func measureAppDataBatch(
        plan: AppDataBatchPlan,
        apps: [AppItem],
        priorityAppIDs: Set<String>,
        forceRefresh: Bool,
        cacheStore: ToolDirectorySizeCacheStore = .appDataDirectories,
        isMountPoint: @escaping @Sendable (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        onBatchUpdate: @Sendable ([String: AppDataRowSizeSummary]) async -> Void
    ) async {
        guard !Task.isCancelled else { return }
        let cacheEpoch = cacheStore.currentEpoch()
        let snapshot = cacheStore.load()
        var stateByKey: [String: (bytes: Int64, isIncomplete: Bool)] = [:]
        var pendingKeys: [String] = []
        var appIDsByKey: [String: [String]] = [:]
        for (appID, targets) in plan.targetsByAppID {
            for target in targets {
                appIDsByKey[target.measurementKey, default: []].append(appID)
            }
        }

        let priorityKeys = Set(priorityAppIDs.flatMap { plan.targetsByAppID[$0]?.map(\.measurementKey) ?? [] })

        for (key, item) in plan.uniqueTargets {
            guard !Task.isCancelled else { return }
            if DataDirStatus.mountStatuses.contains(item.status), item.status != DataDirStatus.mounted {
                stateByKey[key] = (0, true)
                continue
            }
            guard let measurementURL = item.sizeMeasurementURL else {
                stateByKey[key] = (0, false)
                continue
            }
            let includesPausedMount = directoryIncludesPausedMount(at: measurementURL, pausedMountDirectories: plan.pausedMountDirectories)
            let cacheIdentity = plan.sizeCachePolicy.cacheIdentity(for: item)
            if !forceRefresh, !includesPausedMount, let cacheIdentity {
                let sourceKey = item.path.standardizedFileURL.path
                if let cached = snapshot.entries[sourceKey],
                   cached.identity == cacheIdentity {
                    stateByKey[key] = (cached.bytes, false)
                    if !cached.needsAllocatedBytesBackfill {
                        continue
                    }
                } else {
                    let memKey = sizeCacheKey(for: measurementURL.standardizedFileURL.path, isMountPoint: isMountPoint(measurementURL))
                    if let memCached = MemoryDirectorySizeCache.shared.object(forKey: memKey) {
                        stateByKey[key] = (memCached.int64Value, false)
                        continue
                    }
                }
            }
            pendingKeys.append(key)
        }

        pendingKeys.sort { lhs, rhs in
            let lhsPriority = priorityKeys.contains(lhs)
            let rhsPriority = priorityKeys.contains(rhs)
            if lhsPriority != rhsPriority { return lhsPriority }
            return lhs < rhs
        }

        func buildSummary(for appID: String) -> AppDataRowSizeSummary {
            let targets = plan.targetsByAppID[appID] ?? []
            var localBytes: Int64 = 0
            var migratedBytes: Int64 = 0
            var hasMigrated = false
            var isIncomplete = plan.readIssueAppIDs.contains(appID)
            var isCalculating = false
            var cache = AppCacheMeasurement()
            for target in targets {
                if target.isMigrated { hasMigrated = true }
                let measured = stateByKey[target.measurementKey]
                cache.include(target.item, measuredBytes: measured?.isIncomplete == false ? measured?.bytes : nil)
                if let measured {
                    if target.isMigrated {
                        migratedBytes += max(0, measured.bytes)
                    } else {
                        localBytes += max(0, measured.bytes)
                    }
                    if measured.isIncomplete { isIncomplete = true }
                } else {
                    isCalculating = true
                }
            }
            return AppDataRowSizeSummary(
                localBytes: localBytes,
                migratedBytes: migratedBytes,
                hasMigratedItems: hasMigrated,
                isIncomplete: isIncomplete,
                isCalculating: isCalculating,
                cacheBytes: plan.readIssueAppIDs.contains(appID) ? nil : cache.measuredBytes
            )
        }

        let allAppIDs = apps.filter { !$0.isFolder }.map(\.id)
        var initialUpdates: [String: AppDataRowSizeSummary] = [:]
        initialUpdates.reserveCapacity(allAppIDs.count)
        for appID in allAppIDs {
            initialUpdates[appID] = buildSummary(for: appID)
        }
        await onBatchUpdate(initialUpdates)
        guard !Task.isCancelled, !pendingKeys.isEmpty else { return }

        var newCacheEntries: [ToolDirectorySizeCacheStore.Entry] = []
        var dirtyAppIDs: Set<String> = []
        var lastFlushNanos = DispatchTime.now().uptimeNanoseconds
        let flushIntervalNanos: UInt64 = 250_000_000

        await withTaskGroup(of: (String, DirectorySizeResult, ToolDirectorySizeCacheStore.Entry?).self) { group in
            var nextIndex = 0
            let maxConcurrency = 2

            func enqueueNext() {
                guard !Task.isCancelled, nextIndex < pendingKeys.count else { return }
                let key = pendingKeys[nextIndex]
                nextIndex += 1
                guard let item = plan.uniqueTargets[key],
                      let measurementURL = item.sizeMeasurementURL else { return }
                let paused = plan.pausedMountDirectories
                let sizeCachePolicy = plan.sizeCachePolicy
                let preIdentity = sizeCachePolicy.cacheIdentity(for: item)
                let cacheable = preIdentity != nil
                let includesPaused = directoryIncludesPausedMount(at: measurementURL, pausedMountDirectories: paused)
                group.addTask(priority: .utility) {
                    guard !Task.isCancelled else {
                        return (key, DirectorySizeResult(), nil)
                    }
                    let measured = await DiskScanScheduler.run(at: measurementURL) { isCancelled in
                        measureDataDirectorySize(
                            for: item,
                            useCache: !forceRefresh && cacheable,
                            pausedMountDirectories: paused,
                            allowWriteToCache: cacheable,
                            shouldCancel: isCancelled
                        )
                    }
                    let entry: ToolDirectorySizeCacheStore.Entry?
                    if !includesPaused,
                       let preIdentity,
                       measured.isComplete,
                       let postIdentity = sizeCachePolicy.cacheIdentity(for: item),
                       postIdentity == preIdentity {
                        let sourceKey = item.path.standardizedFileURL.path
                        entry = .init(
                            identity: postIdentity,
                            sourcePath: sourceKey,
                            targetPath: measurementURL.resolvingSymlinksInPath().standardizedFileURL.path,
                            bytes: measured.bytes,
                            allocatedBytes: measured.allocatedBytes,
                            measuredAt: Date()
                        )
                    } else {
                        entry = nil
                    }
                    return (key, measured, entry)
                }
            }

            for _ in 0..<min(maxConcurrency, pendingKeys.count) {
                enqueueNext()
            }

            for await (key, measured, entry) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                stateByKey[key] = (measured.bytes, !measured.isComplete)
                if let entry {
                    newCacheEntries.append(entry)
                }
                for appID in appIDsByKey[key] ?? [] {
                    dirtyAppIDs.insert(appID)
                }
                let now = DispatchTime.now().uptimeNanoseconds
                if !dirtyAppIDs.isEmpty && now - lastFlushNanos >= flushIntervalNanos {
                    var payload: [String: AppDataRowSizeSummary] = [:]
                    payload.reserveCapacity(dirtyAppIDs.count)
                    for appID in dirtyAppIDs {
                        payload[appID] = buildSummary(for: appID)
                    }
                    dirtyAppIDs.removeAll(keepingCapacity: true)
                    lastFlushNanos = now
                    await onBatchUpdate(payload)
                }
                enqueueNext()
            }
        }

        if !newCacheEntries.isEmpty {
            cacheStore.merge(newCacheEntries, startedAtEpoch: cacheEpoch)
        }
        guard !Task.isCancelled else { return }
        if !dirtyAppIDs.isEmpty {
            var payload: [String: AppDataRowSizeSummary] = [:]
            payload.reserveCapacity(dirtyAppIDs.count)
            for appID in dirtyAppIDs {
                payload[appID] = buildSummary(for: appID)
            }
            await onBatchUpdate(payload)
        }
    }

    func indexOneLevelContainers(
        in baseURL: URL,
        trackRootFailure: inout Bool
    ) -> (exact: [String: URL], lower: [String: URL]) {
        guard !Task.isCancelled, fileManager.fileExists(atPath: baseURL.path) else { return ([:], [:]) }
        let items: [URL]
        do {
            items = try fileManager.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            trackRootFailure = true
            return ([:], [:])
        }
        var exact: [String: URL] = [:]
        var lower: [String: URL] = [:]
        for itemURL in items {
            guard !Task.isCancelled else { break }
            var metadata = stat()
            guard lstat(itemURL.path, &metadata) == 0 else { continue }
            let kind = metadata.st_mode & mode_t(S_IFMT)
            guard kind == mode_t(S_IFDIR) || kind == mode_t(S_IFLNK) else { continue }
            let standardized = itemURL.standardizedFileURL
            let folderName = standardized.lastPathComponent
            exact[folderName] = standardized
            let lowerKey = folderName.lowercased()
            if lower[lowerKey] == nil { lower[lowerKey] = standardized }
        }
        return (exact, lower)
    }

    func indexOneLevelDirectories(in baseURL: URL, trackRootFailure: inout Bool) -> [IndexedDirectoryEntry] {
        guard !Task.isCancelled, fileManager.fileExists(atPath: baseURL.path) else { return [] }
        let items: [URL]
        do {
            items = try fileManager.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            trackRootFailure = true
            return []
        }
        var entries: [IndexedDirectoryEntry] = []
        var seen = Set<String>()
        for itemURL in items {
            guard !Task.isCancelled else { break }
            var metadata = stat()
            guard lstat(itemURL.path, &metadata) == 0 else { continue }
            let kind = metadata.st_mode & mode_t(S_IFMT)
            guard kind == mode_t(S_IFDIR) || kind == mode_t(S_IFLNK) else { continue }
            if kind == mode_t(S_IFLNK), isRuntimeMetadataSymlink(at: itemURL) { continue }
            let standardized = itemURL.standardizedFileURL
            if seen.insert(standardized.path).inserted {
                entries.append(IndexedDirectoryEntry(
                    url: standardized,
                    name: standardized.lastPathComponent,
                    depth: 1,
                    parentPath: nil,
                    parentName: nil,
                    isSymlink: kind == mode_t(S_IFLNK)
                ))
            }
        }
        return entries
    }

    func indexTwoLevels(in baseURL: URL, trackRootFailure: inout Bool) -> [IndexedDirectoryEntry] {
        guard !Task.isCancelled, fileManager.fileExists(atPath: baseURL.path) else { return [] }
        let firstLevel: [URL]
        do {
            firstLevel = try fileManager.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            trackRootFailure = true
            return []
        }

        var entries: [IndexedDirectoryEntry] = []
        var seen = Set<String>()

        func record(_ url: URL, depth: Int, parentPath: String?, parentName: String?) -> (shouldDescend: Bool, standardized: URL?) {
            var metadata = stat()
            guard lstat(url.path, &metadata) == 0 else { return (false, nil) }
            let kind = metadata.st_mode & mode_t(S_IFMT)
            guard kind == mode_t(S_IFDIR) || kind == mode_t(S_IFLNK) else { return (false, nil) }
            if kind == mode_t(S_IFLNK), isRuntimeMetadataSymlink(at: url) { return (false, nil) }
            let standardized = url.standardizedFileURL
            if seen.insert(standardized.path).inserted {
                entries.append(IndexedDirectoryEntry(
                    url: standardized,
                    name: standardized.lastPathComponent,
                    depth: depth,
                    parentPath: parentPath,
                    parentName: parentName,
                    isSymlink: kind == mode_t(S_IFLNK)
                ))
            }
            return (kind == mode_t(S_IFDIR), standardized)
        }

        for firstURL in firstLevel {
            guard !Task.isCancelled else { break }
            let first = record(firstURL, depth: 1, parentPath: nil, parentName: nil)
            guard first.shouldDescend, let firstStandardized = first.standardized else { continue }
            let parentName = firstStandardized.lastPathComponent
            guard shouldDescendIntoSecondLevel(firstLevelName: parentName) else { continue }
            guard let secondLevel = try? fileManager.contentsOfDirectory(
                at: firstURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            let parentPath = firstStandardized.path
            for secondURL in secondLevel {
                guard !Task.isCancelled else { break }
                _ = record(secondURL, depth: 2, parentPath: parentPath, parentName: parentName)
            }
        }
        return entries
    }

    func deduplicateMeasurementRoots(_ items: [DataDirItem]) -> [DataDirItem] {
        let candidates = items.filter { !$0.isUserDirectoryLink }
        var seen = Set<String>()
        let unique = candidates.filter { seen.insert($0.id).inserted }
        return unique.filter { item in
            !unique.contains { parent in
                guard parent.id != item.id,
                      item.id.hasPrefix(parent.id == "/" ? "/" : parent.id + "/") else { return false }
                return item.linkedDestination == nil && !DataDirDisplaySizeSummary.isMigratedItem(item)
                    && parent.linkedDestination == nil && !DataDirStatus.mountStatuses.contains(parent.status)
                    && parent.weChatSplitMembers.isEmpty
            }
        }
    }

}
