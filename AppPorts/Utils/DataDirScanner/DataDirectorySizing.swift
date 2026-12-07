import Darwin
import Foundation

// MARK: - 数据目录扫描器

/// 扫描应用关联数据目录和已知工具 dotFolder
///
/// 使用 Actor 模型在后台线程安全地执行扫描，不阻塞 UI。
///
/// ## 功能
/// 1. 根据 AppItem（BundleID + AppName）扫描 ~/Library/ 关联目录
/// 2. 扫描内置已知 dotFolder 列表（~/.npm、~/.m2 等）
/// 3. 检测每个目录当前状态（本地 / 已链接 / 现有软链 / 未找到）
///
/// ## 使用示例
/// ```swift
/// let scanner = DataDirScanner()
/// // 扫描工具目录
/// let dotItems = await scanner.scanKnownDotFolders()
/// // 扫描应用关联目录
/// let libItems = await scanner.scanLibraryDirs(for: someApp)
/// ```

// MARK: - 快速目录大小计算（非 actor 隔离，支持并发）

/// 内存目录大小缓存及并发失效 epoch 守卫，防止后台测量把已失效的旧目录体积回写到缓存。
final class MemoryDirectorySizeCache: @unchecked Sendable {
    static let shared = MemoryDirectorySizeCache()

    let lock = NSLock()
    let cache: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>()
        c.countLimit = 1000
        return c
    }()
    var epoch: UInt64 = 0
    var clearedEpoch: UInt64 = 0
    var invalidatedEpochByPath: [String: UInt64] = [:]

    func object(forKey key: NSString) -> NSNumber? {
        lock.withLock { cache.object(forKey: key) }
    }

    func removeObject(forKey key: NSString) {
        lock.withLock { cache.removeObject(forKey: key) }
    }

    func hasEntry(for path: String) -> Bool {
        object(forKey: sizeCacheKey(for: path, isMountPoint: false)) != nil
            || object(forKey: sizeCacheKey(for: path, isMountPoint: true)) != nil
    }

    func currentEpoch() -> UInt64 {
        lock.withLock { epoch }
    }

    func store(_ bytes: Int64, forKey key: NSString, path: String, canonicalPath: String, startedAtEpoch: UInt64) {
        lock.withLock {
            guard clearedEpoch <= startedAtEpoch else { return }
            let invalidated = invalidatedEpochByPath.contains { invPath, invEpoch in
                invEpoch > startedAtEpoch
                    && (AppDataSizeCachePolicy.pathsOverlap(path, invPath)
                        || AppDataSizeCachePolicy.pathsOverlap(canonicalPath, invPath))
            }
            guard !invalidated else { return }
            cache.setObject(NSNumber(value: bytes), forKey: key)
        }
    }

    func invalidate(for url: URL) {
        let standardizedPath = url.standardizedFileURL.path
        lock.withLock {
            epoch &+= 1
            invalidatedEpochByPath[standardizedPath] = epoch
            var cursor = standardizedPath
            while !cursor.isEmpty {
                cache.removeObject(forKey: sizeCacheKey(for: cursor, isMountPoint: true))
                cache.removeObject(forKey: sizeCacheKey(for: cursor, isMountPoint: false))
                guard cursor != "/" else { break }
                cursor = (cursor as NSString).deletingLastPathComponent
            }
        }
    }

    func removeAll() {
        lock.withLock {
            epoch &+= 1
            clearedEpoch = epoch
            invalidatedEpochByPath.removeAll()
            cache.removeAllObjects()
        }
    }
}

/// 缓存键带上当前挂载状态。挂载点被挂上或卸下时目录内容会整体替换，
/// 状态一变就等于缓存失效，不会把卸载前那份旧大小继续报给界面。
func sizeCacheKey(for path: String, isMountPoint: Bool) -> NSString {
    "\(path)|\(isMountPoint ? "mount" : "plain")" as NSString
}

/// 子目录内容变更也会改变所有父目录的总大小，两种挂载状态的缓存都要失效。
func invalidateSizeCache(for url: URL) {
    ToolDirectorySizeCacheStore.shared.invalidate(for: url)
    ToolDirectorySizeCacheStore.appDataDirectories.invalidate(for: url)
    MemoryDirectorySizeCache.shared.invalidate(for: url)
}

/// 清除全部大小缓存
func clearSizeCache() {
    MemoryDirectorySizeCache.shared.removeAll()
}

/// 非隔离的快速目录大小计算，支持 TaskGroup 并发调用。
///
/// 优先级：内存缓存 → FileManager.enumerator
/// 注意：不对目录使用 Spotlight（kMDItemFSSize 对目录不可靠，PearCleaner 也跳过了）
func fastDirectorySize(
    at url: URL,
    fileManager: FileManager = .default,
    isMountPoint: @escaping (URL) -> Bool = { DiskUtility.isMountPoint($0) }
) -> Int64 {
    measureDirectorySize(at: url, fileManager: fileManager, isMountPoint: isMountPoint).bytes
}

/// A split account row represents only its migrated media, not the local database.
func measureDataDirectorySize(for item: DataDirItem, useCache: Bool = false,
                              pausedMountDirectories: Set<URL> = [],
                              allowWriteToCache: Bool = true,
                              shouldCancel: () -> Bool = { false }) -> DirectorySizeResult {
    let sources = item.weChatSplitMembers.isEmpty ? [item] : item.weChatSplitMembers
    var result = DirectorySizeResult()
    for source in sources {
        guard let url = source.sizeMeasurementURL else { continue }
        let measured = measureDirectorySize(
            at: url,
            useCache: useCache,
            pausedMountDirectories: pausedMountDirectories,
            allowWriteToCache: allowWriteToCache,
            shouldCancel: shouldCancel
        )
        result.bytes += measured.bytes
        result.readIssues += measured.readIssues
    }
    return result
}

func directoryIncludesPausedMount(at url: URL, pausedMountDirectories: Set<URL>) -> Bool {
    let path = url.standardizedFileURL.path
    return pausedMountDirectories.contains {
        $0.path == path || $0.path.hasPrefix(path + "/")
    }
}

func measureDataDirectorySizeWithPersistentCache(
    for item: DataDirItem,
    useCache: Bool,
    pausedMountDirectories: Set<URL>,
    cacheStore: ToolDirectorySizeCacheStore = .appDataDirectories,
    snapshot: inout ToolDirectorySizeCacheStore.Snapshot
) -> (result: DirectorySizeResult, cacheUpdated: Bool) {
    if !item.weChatSplitMembers.isEmpty {
        var combined = DirectorySizeResult()
        var updated = false
        for member in item.weChatSplitMembers {
            let memberMeasured = measureDataDirectorySizeWithPersistentCache(
                for: member,
                useCache: useCache,
                pausedMountDirectories: pausedMountDirectories,
                cacheStore: cacheStore,
                snapshot: &snapshot
            )
            combined.bytes += memberMeasured.result.bytes
            combined.readIssues += memberMeasured.result.readIssues
            if memberMeasured.cacheUpdated { updated = true }
        }
        return (combined, updated)
    }

    guard let measurementURL = item.sizeMeasurementURL else {
        return (DirectorySizeResult(), false)
    }
    let includesPausedMount = directoryIncludesPausedMount(at: measurementURL, pausedMountDirectories: pausedMountDirectories)
    let key = item.path.standardizedFileURL.path
    let identity = includesPausedMount ? nil : ToolDirectorySizeCacheStore.identity(for: item)
    if useCache, !includesPausedMount, let identity,
       let cached = snapshot.entries[key], cached.identity == identity {
        return (DirectorySizeResult(bytes: cached.bytes), false)
    }

    let removed = snapshot.entries.removeValue(forKey: key) != nil
    let measured = measureDataDirectorySize(for: item, useCache: useCache, pausedMountDirectories: pausedMountDirectories)
    var cacheUpdated = removed
    if measured.isComplete, !includesPausedMount, let identity,
       identity == ToolDirectorySizeCacheStore.identity(for: item) {
        snapshot.entries[key] = .init(
            identity: identity,
            sourcePath: key,
            targetPath: measurementURL.resolvingSymlinksInPath().standardizedFileURL.path,
            bytes: measured.bytes,
            measuredAt: Date()
        )
        cacheUpdated = true
    }
    return (measured, cacheUpdated)
}

/// 界面需要同时知道大小和读取是否完整，不能把读取失败当成 0 字节。
func measureDirectorySize(
    at url: URL,
    fileManager: FileManager = .default,
    useCache: Bool = true,
    pausedMountDirectories: Set<URL> = [],
    isMountPoint: @escaping (URL) -> Bool = { DiskUtility.isMountPoint($0) },
    allowWriteToCache: Bool = true,
    startedAtEpoch: UInt64? = nil,
    shouldCancel: () -> Bool = { false },
    traverse: ((URL, Set<URL>) -> DirectorySizeResult)? = nil
) -> DirectorySizeResult {
    func readIssue(at failedURL: URL, error: Error) -> DataDirReadIssue {
        DataDirReadIssue(url: failedURL, error: error, pausedMountDirectories: pausedMountDirectories,
                         isMountPoint: isMountPoint)
    }
    guard !Task.isCancelled, !shouldCancel() else {
        return DirectorySizeResult(readIssues: [readIssue(at: url, error: CancellationError())])
    }
    let standardized = url.standardizedFileURL
    let canonicalPath = standardized.resolvingSymlinksInPath().standardizedFileURL.path
    let cacheKey = sizeCacheKey(for: standardized.path, isMountPoint: isMountPoint(url))
    let relevantPausedMounts = pausedMountDirectories.filter {
        let path = standardized.path
        return $0.path == path || $0.path.hasPrefix(path + "/")
    }
    let includesPausedMount = !relevantPausedMounts.isEmpty
    if useCache, !includesPausedMount, let cached = MemoryDirectorySizeCache.shared.object(forKey: cacheKey) {
        return DirectorySizeResult(bytes: cached.int64Value)
    }
    MemoryDirectorySizeCache.shared.removeObject(forKey: cacheKey)
    let startEpoch = startedAtEpoch ?? MemoryDirectorySizeCache.shared.currentEpoch()
    let pausedIssues = relevantPausedMounts.compactMap {
        DataDirReadIssue.pausedMountIssue(at: $0, pausedMountDirectories: pausedMountDirectories,
                                         isMountPoint: isMountPoint)
    }
    if pausedIssues.contains(where: { $0.url == standardized }) {
        return DirectorySizeResult(readIssues: pausedIssues)
    }

    let resourceKeys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey, .isDirectoryKey]
    let values: URLResourceValues
    do {
        values = try url.resourceValues(forKeys: Set(resourceKeys))
    } catch {
        return DirectorySizeResult(readIssues: [readIssue(at: url, error: error)])
    }

    // 单文件：直接返回大小
    if values.isRegularFile == true {
        let size = Int64(values.fileSize ?? 0)
        if allowWriteToCache && !includesPausedMount {
            MemoryDirectorySizeCache.shared.store(
                size,
                forKey: cacheKey,
                path: standardized.path,
                canonicalPath: canonicalPath,
                startedAtEpoch: startEpoch
            )
        }
        return DirectorySizeResult(bytes: size)
    }

    guard values.isDirectory == true else { return DirectorySizeResult() }

    // Native traversal retains the offline guard issues; readable placeholders
    // must never make an ancestor's partial size complete or cacheable.
    var skipped = Set(pausedIssues.map(\.url))
    if isMountPoint(url) {
        for artifact in ContainerVolumeMigrator.volumeSystemArtifacts {
            skipped.insert(standardized.appendingPathComponent(artifact).standardizedFileURL)
        }
    }
    var result = traverse?(url, skipped)
        ?? DirectorySizeTraversal.measure(at: url, skippingDirectories: skipped, shouldCancel: shouldCancel)
    result.readIssues += pausedIssues
    // 0 不写缓存：未挂载的挂载点就是一个空目录，算出来同样是 0；缓存下来会让卷挂好之后
    // 一直显示「0 字节」。空目录重新遍历的代价可以忽略，所以每次重算更安全。
    if allowWriteToCache && !includesPausedMount && result.isComplete && result.bytes > 0 {
        MemoryDirectorySizeCache.shared.store(
            result.bytes,
            forKey: cacheKey,
            path: standardized.path,
            canonicalPath: canonicalPath,
            startedAtEpoch: startEpoch
        )
    }
    return result
}
