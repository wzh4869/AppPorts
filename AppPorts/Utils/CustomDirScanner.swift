//
//  CustomDirScanner.swift
//  AppPorts
//
//  Created by Codex on 2026/6/26.
//

import Foundation

private final class CustomDirectoryFileManager: @unchecked Sendable {
    let value: FileManager

    init(_ value: FileManager) {
        self.value = value
    }
}

actor CustomDirScanner {
    typealias SizeTraversal = @Sendable (URL, @Sendable () -> Bool) -> DirectorySizeResult

    private let fileManager: FileManager
    private let mountStore: ContainerMountStore
    private let isMountPoint: @Sendable (URL) -> Bool
    private let volumeStateProvider: @Sendable (String) -> DiskUtility.VolumePresenceAndLockState
    private let sizeTraversal: SizeTraversal
    private let sizeCache: ToolDirectorySizeCacheStore

    init(fileManager: FileManager = .default,
         mountStore: ContainerMountStore = .shared,
         isMountPoint: @escaping @Sendable (URL) -> Bool = { DiskUtility.isMountPoint($0) },
         volumeState: @escaping @Sendable (String) -> DiskUtility.VolumePresenceAndLockState = {
             DiskUtility.volumePresenceAndLockState($0)
         },
         sizeTraversal: SizeTraversal? = nil,
         sizeCache: ToolDirectorySizeCacheStore = .customDirectories) {
        self.fileManager = fileManager
        self.mountStore = mountStore
        self.isMountPoint = isMountPoint
        self.volumeStateProvider = volumeState
        self.sizeCache = sizeCache
        let fileManagerBox = CustomDirectoryFileManager(fileManager)
        self.sizeTraversal = sizeTraversal ?? { url, shouldCancel in
            measureDirectorySize(at: url, fileManager: fileManagerBox.value, useCache: false,
                                 isMountPoint: isMountPoint, shouldCancel: shouldCancel)
        }
    }

    /// 单次扫描内的卷存活状态缓存，避免同一块盘被反复查询。
    private var volumeStateCache: [String: DiskUtility.VolumePresenceAndLockState] = [:]

    private func volumeState(for volumeUUID: String) -> DiskUtility.VolumePresenceAndLockState {
        let key = volumeUUID.uppercased()
        if let cached = volumeStateCache[key] { return cached }
        let state = volumeStateProvider(volumeUUID)
        volumeStateCache[key] = state
        return state
    }

    private(set) var sizeCacheUpdatedAt: Date?

    func scan(configs: [CustomDirConfig], mountRecords suppliedMountRecords: [ContainerMountRecord]? = nil,
              calculateSizes: Bool = false, forceSizeRefresh: Bool = false) async -> [CustomDirPair] {
        volumeStateCache.removeAll()
        let mountRecords = suppliedMountRecords ?? mountStore.records()
        var result: [CustomDirPair] = []
        for config in configs {
            guard !Task.isCancelled else { return [] }
            result.append(scan(config: config, mountRecords: mountRecords))
        }
        if calculateSizes {
            return await measureSizes(for: result, forceRefresh: forceSizeRefresh)
        }
        return result
    }

    func measureSizes(for pairs: [CustomDirPair], forceRefresh: Bool = false) async -> [CustomDirPair] {
        let cache = sizeCache
        let cacheEpoch = cache.currentEpoch()
        var snapshot = cache.load()
        let originalEntries = snapshot.entries
        var result = pairs
        var entriesByRoot: [String: [SizeMeasurementRequest]] = [:]
        var cachedSizesByRoot: [String: (bytes: Int64, allocatedBytes: Int64?)] = [:]
        var rootsWithConflictingCachedSizes: Set<String> = []

        for pairIndex in result.indices {
            for kind in [CustomDirEntryKind.local, .external] {
                guard !Task.isCancelled else { return pairs }
                var entry = kind == .local ? result[pairIndex].local : result[pairIndex].external
                guard fileManager.fileExists(atPath: entry.url.path),
                      let identity = cacheIdentity(for: entry),
                      let measurementURL = entry.dataDirItem.sizeMeasurementURL else {
                    snapshot.entries.removeValue(forKey: entry.id)
                    continue
                }

                let rootURL = measurementURL.resolvingSymlinksInPath().standardizedFileURL
                let rootPath = rootURL.path
                let request = SizeMeasurementRequest(pairIndex: pairIndex, kind: kind,
                                                     identity: identity, rootURL: rootURL)
                entriesByRoot[rootPath, default: []].append(request)
                if !forceRefresh, let cached = snapshot.entries[entry.id],
                   cached.identity == identity, !cached.needsAllocatedBytesBackfill {
                    entry.sizeBytes = cached.bytes
                    entry.allocatedSizeBytes = cached.allocatedBytes
                    entry.size = LocalizedByteCountFormatter.string(fromByteCount: cached.bytes)
                    if let prior = cachedSizesByRoot[rootPath],
                       prior.bytes != cached.bytes || prior.allocatedBytes != cached.allocatedBytes {
                        rootsWithConflictingCachedSizes.insert(rootPath)
                    } else {
                        cachedSizesByRoot[rootPath] = (cached.bytes, cached.allocatedBytes)
                    }
                } else {
                    snapshot.entries.removeValue(forKey: entry.id)
                    rootsWithConflictingCachedSizes.insert(rootPath)
                }
                set(entry, kind: kind, at: pairIndex, in: &result)
            }
        }

        let rootsToMeasure = forceRefresh
            ? entriesByRoot
            : entriesByRoot.filter { rootsWithConflictingCachedSizes.contains($0.key) }
        let reusableCachedSizes = forceRefresh
            ? [:]
            : cachedSizesByRoot.filter { !rootsWithConflictingCachedSizes.contains($0.key) }
        let measuredRoots = await measureUncachedRoots(
            rootsToMeasure,
            cachedSizesByRoot: reusableCachedSizes
        )
        guard !Task.isCancelled else { return pairs }
        for (rootPath, requests) in entriesByRoot {
            guard let measured = measuredRoots[rootPath] else { continue }
            for request in requests {
                var entry = request.kind == .local
                    ? result[request.pairIndex].local
                    : result[request.pairIndex].external
                entry.sizeBytes = measured.bytes
                entry.allocatedSizeBytes = measured.allocatedBytes
                entry.size = LocalizedByteCountFormatter.string(fromByteCount: measured.bytes)
                if !measured.readIssues.isEmpty { entry.size? += "（统计不完整）".localized }
                set(entry, kind: request.kind, at: request.pairIndex, in: &result)

                guard measured.isComplete,
                      request.identity == cacheIdentity(for: entry) else { continue }
                snapshot.entries[entry.id] = .init(
                    identity: request.identity,
                    sourcePath: entry.url.standardizedFileURL.path,
                    targetPath: request.rootURL.path,
                    bytes: measured.bytes,
                    allocatedBytes: measured.allocatedBytes,
                    measuredAt: Date()
                )
            }
        }

        guard !Task.isCancelled else { return pairs }
        let keys = Set(result.flatMap { [$0.local.id, $0.external.id] })
        snapshot.entries = snapshot.entries.filter { keys.contains($0.key) }
        if snapshot.entries != originalEntries, cache.currentEpoch() == cacheEpoch {
            cache.save(snapshot)
        }
        sizeCacheUpdatedAt = cache.load().updatedAt
        return result
    }

    private func measureUncachedRoots(
        _ requestsByRoot: [String: [SizeMeasurementRequest]],
        cachedSizesByRoot: [String: (bytes: Int64, allocatedBytes: Int64?)]
    ) async -> [String: DirectorySizeResult] {
        let sizeTraversal = self.sizeTraversal
        return await withTaskGroup(of: (String, DirectorySizeResult).self) { group in
            for (rootPath, requests) in requestsByRoot where cachedSizesByRoot[rootPath] == nil {
                guard let rootURL = requests.first?.rootURL else { continue }
                group.addTask {
                    let measured = await DiskScanScheduler.run(at: rootURL) { isCancelled in
                        sizeTraversal(rootURL, isCancelled)
                    }
                    return (rootPath, measured)
                }
            }

            var results = cachedSizesByRoot.mapValues {
                DirectorySizeResult(bytes: $0.bytes, allocatedBytes: $0.allocatedBytes)
            }
            for await (rootPath, measured) in group {
                results[rootPath] = measured
            }
            return results
        }
    }

    private struct SizeMeasurementRequest {
        let pairIndex: Int
        let kind: CustomDirEntryKind
        let identity: String
        let rootURL: URL
    }

    private func set(_ entry: CustomDirEntry, kind: CustomDirEntryKind,
                     at pairIndex: Int, in pairs: inout [CustomDirPair]) {
        if kind == .local { pairs[pairIndex].local = entry }
        else { pairs[pairIndex].external = entry }
    }

    private func cacheIdentity(for entry: CustomDirEntry) -> String? {
        guard let identity = ToolDirectorySizeCacheStore.identity(for: entry.dataDirItem) else { return nil }
        guard entry.kind == .local, entry.status == CustomDirStatus.linked else { return identity }
        // Earlier versions measured the symlink node instead of its target.
        return identity + "\ncustom-linked-target-size-v2"
    }

    private func scan(config: CustomDirConfig, mountRecords: [ContainerMountRecord]) -> CustomDirPair {
        let localURL = config.localURL
        let externalURL = config.externalDestinationURL
        let localState = inspectLocal(localURL: localURL, expectedExternalURL: externalURL,
                                      mountRecords: mountRecords)
        let externalExists = fileManager.fileExists(atPath: externalURL.path)
        let externalStatus: String

        if externalExists {
            externalStatus = localState.status == CustomDirStatus.linked
                ? CustomDirStatus.linked
                : CustomDirStatus.pendingRelink
        } else {
            externalStatus = CustomDirStatus.missing
        }

        let localEntry = CustomDirEntry(
            config: config,
            kind: .local,
            url: localURL,
            status: localState.status,
            linkedDestination: localState.linkedDestination
        )
        let externalEntry = CustomDirEntry(
            config: config,
            kind: .external,
            url: externalURL,
            status: externalStatus,
            linkedDestination: localState.status == CustomDirStatus.linked ? localURL : nil
        )

        return CustomDirPair(config: config, local: localEntry, external: externalEntry)
    }

    private func inspectLocal(localURL: URL, expectedExternalURL: URL,
                              mountRecords: [ContainerMountRecord]) -> (status: String, linkedDestination: URL?) {
        // 卷挂载与容器数据共用同一份账本：按挂载点路径匹配，不区分目录类型。
        // 命中后不再按符号链接判定，否则已挂载的目录会被当成普通本地目录。
        if let record = mountRecords.first(where: {
            DataPathTopology.relationship($0.mountPointPath, localURL.path) == .same
        }) {
            if isMountPoint(localURL) {
                return (CustomDirStatus.mounted, nil)
            }
            let volume = volumeState(for: record.volumeUUID)
            guard volume.isOnline else { return (CustomDirStatus.volumeMissing, nil) }
            if record.isEncrypted == true, volume.isLocked {
                return (DataDirStatus.waitingForUnlock, nil)
            }
            return (CustomDirStatus.pendingMount, nil)
        }

        if isSymbolicLink(at: localURL) {
            guard let destination = resolveSymlinkDestination(of: localURL) else {
                return (CustomDirStatus.orphanedLink, nil)
            }

            if fileManager.fileExists(atPath: destination.path) {
                let status = destination.standardizedFileURL == expectedExternalURL.standardizedFileURL
                    ? CustomDirStatus.linked
                    : CustomDirStatus.destinationConflict
                return (status, destination.standardizedFileURL)
            }

            return (CustomDirStatus.orphanedLink, destination.standardizedFileURL)
        }

        if fileManager.fileExists(atPath: localURL.path) {
            return (CustomDirStatus.local, nil)
        }

        return (CustomDirStatus.missing, nil)
    }

    private func isSymbolicLink(at url: URL) -> Bool {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let fileType = attrs[.type] as? FileAttributeType else {
            return false
        }
        return fileType == .typeSymbolicLink
    }

    private func resolveSymlinkDestination(of url: URL) -> URL? {
        guard let destinationPath = try? fileManager.destinationOfSymbolicLink(atPath: url.path) else {
            return nil
        }

        if destinationPath.hasPrefix("/") {
            return URL(fileURLWithPath: destinationPath).standardizedFileURL
        }

        return url
            .deletingLastPathComponent()
            .appendingPathComponent(destinationPath)
            .standardizedFileURL
    }
}
