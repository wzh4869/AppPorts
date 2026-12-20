import Darwin
import Foundation

/// 描述内置工具目录清单中的单个条目（路径相对于用户主目录）。
struct KnownDotFolder: Sendable {
    let relativePath: String
    let name: String
    let priority: DataDirPriority
    let description: String
    let isMigratable: Bool
    let nonMigratableReason: String?
    let symlinkMigrationBlockedReason: String?
    let checksEscapingRelativeSymlinks: Bool
    let associatedAppBundleIdentifiers: [String]
    let associatedAppNames: [String]

    static func migratable(
        _ relativePath: String,
        name: String,
        priority: DataDirPriority = .optional,
        description: String,
        symlinkMigrationBlockedReason: String? = nil,
        checksEscapingRelativeSymlinks: Bool = false,
        bundleIDs: [String] = [],
        appNames: [String] = []
    ) -> Self {
        Self(
            relativePath: relativePath,
            name: name,
            priority: priority,
            description: description,
            isMigratable: true,
            nonMigratableReason: nil,
            symlinkMigrationBlockedReason: symlinkMigrationBlockedReason,
            checksEscapingRelativeSymlinks: checksEscapingRelativeSymlinks,
            associatedAppBundleIdentifiers: bundleIDs,
            associatedAppNames: appNames
        )
    }

    static func restricted(
        _ relativePath: String,
        name: String,
        priority: DataDirPriority,
        description: String,
        reason: String
    ) -> Self {
        Self(
            relativePath: relativePath,
            name: name,
            priority: priority,
            description: description,
            isMigratable: false,
            nonMigratableReason: reason,
            symlinkMigrationBlockedReason: nil,
            checksEscapingRelativeSymlinks: false,
            associatedAppBundleIdentifiers: [],
            associatedAppNames: []
        )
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
