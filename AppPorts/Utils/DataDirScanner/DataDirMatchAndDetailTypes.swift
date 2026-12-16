//
//  DataDirScanner.swift
//  AppPorts
//
//  Created by shimoko.com on 2026/3/4.
//

import Foundation
import Darwin

// MARK: - 已知 dotFolder 描述结构

/// 内置已知工具目录的描述信息
struct KnownDotFolder {
    let name: String
    let relativePath: String       // 相对于 ~ 的路径，如 ".npm" 或 ".cache/torch"
    let priority: DataDirPriority
    let description: String
    let isMigratable: Bool
    let nonMigratableReason: String?
    let checksEscapingRelativeSymlinks: Bool
    let associatedAppBundleIdentifiers: [String]
    let associatedAppNames: [String]

    init(name: String, relativePath: String,
         priority: DataDirPriority = .recommended,
         description: String,
         isMigratable: Bool = true,
         nonMigratableReason: String? = nil,
         checksEscapingRelativeSymlinks: Bool = false,
         associatedAppBundleIdentifiers: [String] = [],
         associatedAppNames: [String] = []) {
        self.name = name
        self.relativePath = relativePath
        self.priority = priority
        self.description = description
        self.isMigratable = isMigratable
        self.nonMigratableReason = nonMigratableReason
        self.checksEscapingRelativeSymlinks = checksEscapingRelativeSymlinks
        self.associatedAppBundleIdentifiers = associatedAppBundleIdentifiers
        self.associatedAppNames = associatedAppNames
    }
}

struct AppMatchProfile {
    let exactLowerNames: Set<String>
    let levelOnePrefixNames: [String]
    let reverseDNSPrefixes: [String]
    let vendorNames: Set<String>
    let vendorScopedProductNames: [String]
    let entitledGroupContainers: Set<String>
}

struct AppDataSearchConfig {
    let localBaseURL: URL
    let type: DataDirType
    let priority: DataDirPriority
    let description: String
}

/// Measurement groups belong to one detail refresh. Persistent cache hits have already been applied.
struct AppDataDetailSizing: Sendable {
    typealias Row = (Int, DirectorySizeResult, [DirectorySizeResult], ToolDirectorySizeCacheStore.Entry?)

    let items: [DataDirItem]
    let policy: AppDataSizeCachePolicy
    let paused: Set<URL>
    let forceRefresh: Bool

    func groups(for pending: [Int]) -> [[Int]] {
        guard pending.count > 1, policy.allowCaching else { return pending.map { [$0] } }
        var separate: [[Int]] = []
        var ordinary: [(index: Int, path: String)] = []
        for index in pending {
            let item = items[index]
            guard item.status == DataDirStatus.local, item.linkedDestination == nil, !item.hasManagedLinkRecord,
                  item.weChatSplitMembers.isEmpty, !item.hasMountTransferRecord, item.recoveryOperationID == nil,
                  !directoryIncludesPausedMount(at: item.path, pausedMountDirectories: paused),
                  policy.uncacheablePaths.isEmpty || policy.isCacheable(item: item) else {
                separate.append([index])
                continue
            }
            let path = item.id
            // A possible memory hit stays independent. The actual lookup verifies its current mount state.
            if !forceRefresh, MemoryDirectorySizeCache.shared.hasEntry(for: path) {
                separate.append([index])
                continue
            }
            ordinary.append((index, path + "/"))
        }
        // The trailing slash keeps all descendants contiguous, including names such as Foo and Foo-Bar.
        var parent: String?
        for row in ordinary.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
            if let parent, row.path.utf8.starts(with: parent.utf8) {
                separate[separate.count - 1].append(row.index)
            } else {
                parent = row.path
                separate.append([row.index])
            }
        }
        return separate
    }

    func measure(_ indices: [Int], shouldCancel: () -> Bool = { false }) -> [Row] {
        guard let first = indices.first else { return [] }
        let members = items[first].weChatSplitMembers
        if !members.isEmpty {
            let results = members.map { member in
                let cacheable = policy.isCacheable(item: member)
                return measureDataDirectorySize(for: member, useCache: !forceRefresh && cacheable,
                    pausedMountDirectories: paused, allowWriteToCache: cacheable, shouldCancel: shouldCancel)
            }
            var total = DirectorySizeResult()
            for result in results {
                total.bytes += result.bytes
                total.readIssues += result.readIssues
            }
            return [(first, total, results, nil)]
        }

        let children = Set(indices.dropFirst().map { items[$0].path })
        let identities = indices.map { policy.cacheIdentity(for: items[$0]) }
        let epoch = MemoryDirectorySizeCache.shared.currentEpoch()
        var finished: [URL: DirectorySizeResult] = [:]
        var rows: [Row] = []
        for (index, identity) in zip(indices, identities) {
            guard !Task.isCancelled, !shouldCancel() else { break }
            let item = items[index]
            guard let url = item.sizeMeasurementURL else {
                rows.append((index, DirectorySizeResult(), [], nil))
                continue
            }
            let measured = withoutActuallyEscaping(shouldCancel) { isCancelled in
                measureDirectorySize(at: url, useCache: !forceRefresh && identity != nil,
                    pausedMountDirectories: paused, allowWriteToCache: identity != nil,
                    startedAtEpoch: epoch, shouldCancel: isCancelled) { root, skipped in
                    if index == first, !children.isEmpty {
                        return DirectorySizeTraversal.measure(at: root, skippingDirectories: skipped, subtrees: children, shouldCancel: isCancelled) {
                            finished[$0] = $1
                        }.root
                    }
                    if skipped.isEmpty, let value = finished[url], let identity, policy.cacheIdentity(for: item) == identity {
                        return value
                    }
                    // Unvisited children (mounts, intermediate links, unreadable or missing parents)
                    // must be measured as roots to preserve their own bytes and errors.
                    return DirectorySizeTraversal.measure(at: root, skippingDirectories: skipped, shouldCancel: isCancelled)
                }
            }
            var entry: ToolDirectorySizeCacheStore.Entry?
            if let identity, measured.isComplete, !directoryIncludesPausedMount(at: url, pausedMountDirectories: paused),
               policy.cacheIdentity(for: item) == identity {
                entry = .init(identity: identity, sourcePath: item.id, targetPath: url.resolvingSymlinksInPath().standardizedFileURL.path,
                              bytes: measured.bytes, measuredAt: Date())
            }
            rows.append((index, measured, [], entry))
        }
        return rows
    }
}
