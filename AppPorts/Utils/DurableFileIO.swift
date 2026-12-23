// Note: 慢盘 EINTR 重试、机械盘串行降级与失败状态收口 — 见 .agents/notes/implemented/bug-fix/2026-12-22-慢盘EINTR重试机械盘适配与失败状态收口.md

import Darwin
import Foundation

/// Bounded `EINTR` retry wrappers for POSIX file and durability syscalls.
///
/// Slow external drives (especially mechanical HDDs) and EndpointSecurity / VFS
/// hooks on macOS can interrupt blocking syscalls such as `openat`, `ftruncate`,
/// `fchmod`, and `fsync` with `EINTR`. Callers supply a cancellation checkpoint
/// when running inside cancellable copy/scan phases, and leave it empty inside
/// commit/recovery barriers that must finish uninterrupted.
enum POSIXRetry {
    static let defaultMaximumAttempts = 64

    /// Test seam for injecting transient `EINTR` on `openat` without mocking the filesystem.
    typealias OpenAtOperation = @Sendable (Int32, String, Int32, mode_t) -> Int32
    @TaskLocal static var openAtHook: OpenAtOperation?

    @inline(__always)
    static func callInt32(
        maximumAttempts: Int = defaultMaximumAttempts,
        checkpoint: () throws -> Void = {},
        _ body: () -> Int32
    ) throws -> Int32 {
        var attempt = 0
        while true {
            let result = body()
            if result >= 0 { return result }
            let code = errno
            if code != EINTR {
                errno = code
                return result
            }
            attempt += 1
            guard attempt < maximumAttempts else {
                errno = EINTR
                return result
            }
            try checkpoint()
        }
    }

    @inline(__always)
    static func callInt(
        maximumAttempts: Int = defaultMaximumAttempts,
        checkpoint: () throws -> Void = {},
        _ body: () -> Int
    ) throws -> Int {
        var attempt = 0
        while true {
            let result = body()
            if result >= 0 { return result }
            let code = errno
            if code != EINTR {
                errno = code
                return result
            }
            attempt += 1
            guard attempt < maximumAttempts else {
                errno = EINTR
                return result
            }
            try checkpoint()
        }
    }

    @inline(__always)
    static func callOffT(
        maximumAttempts: Int = defaultMaximumAttempts,
        checkpoint: () throws -> Void = {},
        _ body: () -> off_t
    ) throws -> off_t {
        var attempt = 0
        while true {
            let result = body()
            if result >= 0 { return result }
            let code = errno
            if code != EINTR {
                errno = code
                return result
            }
            attempt += 1
            guard attempt < maximumAttempts else {
                errno = EINTR
                return result
            }
            try checkpoint()
        }
    }

    @inline(__always)
    static func callPointer<T>(
        maximumAttempts: Int = defaultMaximumAttempts,
        checkpoint: () throws -> Void = {},
        _ body: () -> T?
    ) throws -> T? {
        var attempt = 0
        while true {
            if let result = body() { return result }
            let code = errno
            if code != EINTR {
                errno = code
                return nil
            }
            attempt += 1
            guard attempt < maximumAttempts else {
                errno = EINTR
                return nil
            }
            try checkpoint()
        }
    }

    @inline(__always)
    static func readdirEntry(
        _ stream: UnsafeMutablePointer<DIR>,
        maximumAttempts: Int = defaultMaximumAttempts,
        checkpoint: () throws -> Void = {}
    ) throws -> UnsafeMutablePointer<dirent>? {
        var attempt = 0
        while true {
            errno = 0
            if let entry = readdir(stream) { return entry }
            let code = errno
            if code != EINTR {
                errno = code
                return nil
            }
            attempt += 1
            guard attempt < maximumAttempts else {
                errno = EINTR
                return nil
            }
            try checkpoint()
        }
    }

    static func open(
        _ path: String,
        flags: Int32,
        mode: mode_t = 0,
        maximumAttempts: Int = defaultMaximumAttempts,
        checkpoint: () throws -> Void = {}
    ) throws -> Int32 {
        try callInt32(maximumAttempts: maximumAttempts, checkpoint: checkpoint) {
            Darwin.open(path, flags, mode)
        }
    }

    static func openAt(
        _ parent: Int32,
        _ name: String,
        flags: Int32,
        mode: mode_t = 0,
        maximumAttempts: Int = defaultMaximumAttempts,
        checkpoint: () throws -> Void = {}
    ) throws -> Int32 {
        let isExclusiveCreate = (flags & (O_CREAT | O_EXCL)) == (O_CREAT | O_EXCL)
        let operation = openAtHook ?? { parentFD, entryName, openFlags, openMode in
            openat(parentFD, entryName, openFlags, openMode)
        }
        var attempt = 0
        var sawEINTR = false
        while true {
            let fd = operation(parent, name, flags, mode)
            if fd >= 0 { return fd }
            let code = errno
            if code == EINTR {
                sawEINTR = true
                attempt += 1
                guard attempt < maximumAttempts else {
                    errno = EINTR
                    return -1
                }
                try checkpoint()
                continue
            }
            if sawEINTR, isExclusiveCreate, code == EEXIST,
               let recovered = try recoverInterruptedExclusiveCreate(
                   parent: parent, name: name, flags: flags,
                   maximumAttempts: maximumAttempts, checkpoint: checkpoint
               ) {
                return recovered
            }
            errno = code
            return -1
        }
    }

    /// If `openat(..., O_CREAT | O_EXCL)` was interrupted by `EINTR` after XNU
    /// already materialized the empty inode and a retry then hits `EEXIST`,
    /// adopt it only when proven to be an empty, single-link regular file on the
    /// exact parent filesystem. Never weakens `O_EXCL` when no prior `EINTR`
    /// occurred on this creation attempt.
    private static func recoverInterruptedExclusiveCreate(
        parent: Int32,
        name: String,
        flags: Int32,
        maximumAttempts: Int,
        checkpoint: () throws -> Void
    ) throws -> Int32? {
        var parentInfo = stat()
        guard try callInt32(maximumAttempts: maximumAttempts, checkpoint: checkpoint, { fstat(parent, &parentInfo) }) == 0 else {
            return nil
        }
        var before = stat()
        guard try callInt32(maximumAttempts: maximumAttempts, checkpoint: checkpoint, {
            fstatat(parent, name, &before, AT_SYMLINK_NOFOLLOW)
        }) == 0,
              before.st_dev == parentInfo.st_dev,
              (before.st_mode & S_IFMT) == S_IFREG,
              before.st_size == 0,
              before.st_nlink == 1 else {
            return nil
        }
        let openFlags = (flags & ~(O_CREAT | O_EXCL)) | O_NOFOLLOW | O_CLOEXEC
        let fd = try callInt32(maximumAttempts: maximumAttempts, checkpoint: checkpoint) {
            openat(parent, name, openFlags, 0)
        }
        guard fd >= 0 else { return nil }
        var after = stat()
        guard try callInt32(maximumAttempts: maximumAttempts, checkpoint: checkpoint, { fstat(fd, &after) }) == 0,
              after.st_dev == before.st_dev,
              after.st_ino == before.st_ino,
              (after.st_mode & S_IFMT) == S_IFREG,
              after.st_size == 0,
              after.st_nlink == 1 else {
            _ = close(fd)
            return nil
        }
        return fd
    }
}

/// A write barrier for operation records and the trees they commit. Every
/// syscall failure is reported to the caller; unsupported storage never falls
/// back to an atomic rename without a durability barrier.
enum DurableFileIO {
    /// Upper bound for one write(2); macOS rejects nbyte > INT_MAX with EINVAL.
    static let maximumWriteChunk = 1 << 20

    static func write(_ data: Data, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        let directory = try openDescriptor(parent.path, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        defer { _ = close(directory) }
        let temporaryName = ".appports-write-\(UUID().uuidString)"
        let descriptor = try POSIXRetry.openAt(directory, temporaryName,
                                               flags: O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode: 0o600)
        guard descriptor >= 0 else { throw failure(.createTemporaryRecord, url) }
        defer { _ = close(descriptor) }
        var published = false
        defer { if !published { _ = unlinkat(directory, temporaryName, 0) } }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                // macOS rejects a single write(2) larger than INT_MAX with
                // EINVAL. Operation journals can exceed 2 GiB for very large
                // trees, so feed the kernel bounded chunks instead.
                let chunk = min(bytes.count - offset, Self.maximumWriteChunk)
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), chunk)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw failure(.writeRecord, url, code: count == 0 ? EIO : errno) }
                offset += count
            }
        }
        try synchronize(descriptor, url: url, full: true)
        var existing = stat()
        if try POSIXRetry.callInt32({ fstatat(directory, url.lastPathComponent, &existing, AT_SYMLINK_NOFOLLOW) }) == 0 {
            guard existing.st_mode & S_IFMT == S_IFREG else { throw failure(.replaceNonRegularRecord, url, code: EINVAL) }
        } else if errno != ENOENT {
            throw failure(.inspectRecord, url)
        }
        try requireNamedObject(parent, descriptor: directory)
        guard try POSIXRetry.callInt32({ renameat(directory, temporaryName, directory, url.lastPathComponent) }) == 0 else {
            throw failure(.publishRecord, url)
        }
        published = true
        try synchronize(directory, url: parent, full: true)
        try requireNamedObject(parent, descriptor: directory)
        try requireNamedObject(url, descriptor: descriptor)
    }

    /// Flushes file contents and metadata, followed by every containing
    /// directory and one device-cache barrier. Traversal does not follow links
    /// and refuses nested mounts or unsupported filesystem nodes.
    ///
    /// `barrier` selects how much durability the caller needs. A tree that is
    /// only published after its own verification does not need a device flush
    /// per file: a power cut leaves a destination the caller re-copies, never
    /// one it switches to. Every node still checks cancellation and reports
    /// progress, so a long flush can be stopped and is visible to the user.
    static func syncTree(at root: URL, excludingRootEntries: Set<String> = [],
                         allowParentAlias: Bool = false, barrier: TreeSyncBarrier = .full) throws {
        DataTransferSession.progress?.begin(.synchronizing)
        DataTransferSession.progress?.startTraversal(at: root)
        let descriptor = try openDescriptor(root.path, flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        defer { _ = close(descriptor) }
        var status = stat()
        guard try POSIXRetry.callInt32({ fstat(descriptor, &status) }) == 0 else { throw failure(.inspectTree, root) }
        try syncNode(descriptor, url: root, device: status.st_dev,
                     exclusions: excludingRootEntries, barrier: barrier)
        // The root always gets the device-cache barrier: it is the single
        // object whose durability the caller switches on.
        try synchronize(descriptor, url: root, full: true)
        try requireNamedObject(root, descriptor: descriptor)
        try syncDirectory(at: root.deletingLastPathComponent(), resolvingAlias: allowParentAlias)
        try requireNamedObject(root, descriptor: descriptor)
    }

    /// A configured home root may be an ordinary system alias. Callers must
    /// opt in for that exact root; both the alias entry and its resolved target
    /// stay anchored across the barrier. Record writes always remain no-follow.
    static func syncDirectory(at directory: URL, resolvingAlias: Bool = false) throws {
        if resolvingAlias {
            var named = stat()
            guard try POSIXRetry.callInt32({ lstat(directory.path, &named) }) == 0 else { throw failure(.inspectDirectoryAlias, directory) }
            let resolved = directory.resolvingSymlinksInPath()
            let descriptor = try openDescriptor(resolved.path, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            defer { _ = close(descriptor) }
            try requireDirectoryAlias(directory, named: named, resolved: resolved, descriptor: descriptor)
            try synchronize(descriptor, url: directory, full: true)
            try requireDirectoryAlias(directory, named: named, resolved: resolved, descriptor: descriptor)
            return
        }
        let descriptor = try openDescriptor(directory.path, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        defer { _ = close(descriptor) }
        try synchronize(descriptor, url: directory, full: true)
        try requireNamedObject(directory, descriptor: descriptor)
    }

    private static func syncNode(_ descriptor: Int32, url: URL, device: dev_t, exclusions: Set<String> = [],
                                 barrier: TreeSyncBarrier = .full) throws {
        try Task.checkCancellation()
        DataTransferSession.progress?.activity(file: url.lastPathComponent)
        var value = stat()
        guard try POSIXRetry.callInt32({ fstat(descriptor, &value) }) == 0 else { throw failure(.inspectTreeNode, url) }
        guard value.st_dev == device else { throw failure(.syncNestedMount, url, code: EXDEV) }
        switch value.st_mode & S_IFMT {
        case S_IFREG, S_IFIFO:
            // A FIFO has persistent inode metadata, but no durable byte stream.
            // It was opened with O_NONBLOCK and is never read during the barrier.
            // `.contentDurable` still flushes every directory, so the file's
            // name and inode are committed by its parent's fsync.
            if barrier == .full { try synchronize(descriptor, url: url, full: false) }
        case S_IFDIR:
            let duplicate = dup(descriptor)
            guard duplicate >= 0 else { throw failure(.openDirectoryStream, url) }
            guard let stream = fdopendir(duplicate) else {
                let error = failure(.openDirectoryStream, url)
                _ = close(duplicate)
                throw error
            }
            defer { _ = closedir(stream) }
            while true {
                guard let entry = try POSIXRetry.readdirEntry(stream, checkpoint: { try Task.checkCancellation() }) else {
                    guard errno == 0 else { throw failure(.readDirectory, url) }
                    break
                }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." || exclusions.contains(name) { continue }
                let childURL = url.appendingPathComponent(name)
                var child = stat()
                guard try POSIXRetry.callInt32(checkpoint: { try Task.checkCancellation() }, {
                    fstatat(descriptor, name, &child, AT_SYMLINK_NOFOLLOW)
                }) == 0 else {
                    throw failure(.inspectDirectoryEntry, childURL)
                }
                // Link data is committed by the containing directory's fsync.
                if child.st_mode & S_IFMT == S_IFLNK { continue }
                let childDescriptor = try POSIXRetry.openAt(
                    descriptor, name, flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK,
                    checkpoint: { try Task.checkCancellation() }
                )
                guard childDescriptor >= 0 else { throw failure(.openTreeNode, childURL) }
                var opened = stat()
                guard try POSIXRetry.callInt32(checkpoint: { try Task.checkCancellation() }, {
                    fstat(childDescriptor, &opened)
                }) == 0 else {
                    _ = close(childDescriptor)
                    throw failure(.inspectOpenedNode, childURL)
                }
                guard opened.st_dev == child.st_dev, opened.st_ino == child.st_ino else {
                    _ = close(childDescriptor)
                    throw failure(.verifyTreeNode, childURL, code: ESTALE)
                }
                defer { _ = close(childDescriptor) }
                try syncNode(childDescriptor, url: childURL, device: device,
                             exclusions: [], barrier: barrier)
            }
            try synchronize(descriptor, url: url, full: false)
        default:
            throw failure(.syncUnsupportedNode, url, code: ENOTSUP)
        }
        DataTransferSession.progress?.activity(completedItem: true)
    }

    private static func synchronize(_ descriptor: Int32, url: URL, full: Bool) throws {
        while fsync(descriptor) != 0 {
            if errno == EINTR { continue }
            throw failure(.syncContent, url)
        }
        if full {
            while fcntl(descriptor, F_FULLFSYNC) != 0 {
                if errno == EINTR { continue }
                throw failure(.syncDeviceCache, url)
            }
        }
    }

    private static func openDescriptor(_ path: String, flags: Int32) throws -> Int32 {
        let descriptor = try POSIXRetry.open(path, flags: flags)
        guard descriptor >= 0 else { throw failure(.openForSync, URL(fileURLWithPath: path)) }
        return descriptor
    }

    private static func requireNamedObject(_ url: URL, descriptor: Int32) throws {
        var opened = stat(), current = stat()
        guard try POSIXRetry.callInt32({ fstat(descriptor, &opened) }) == 0,
              try POSIXRetry.callInt32({ lstat(url.path, &current) }) == 0 else {
            throw failure(.recheckSynchronizedObject, url)
        }
        guard opened.st_dev == current.st_dev, opened.st_ino == current.st_ino,
              opened.st_mode & S_IFMT == current.st_mode & S_IFMT else {
            throw failure(.verifySynchronizedObject, url, code: ESTALE)
        }
    }

    private static func requireDirectoryAlias(_ directory: URL, named: stat, resolved: URL, descriptor: Int32) throws {
        var currentName = stat(), currentTarget = stat(), opened = stat()
        guard try POSIXRetry.callInt32({ lstat(directory.path, &currentName) }) == 0,
              try POSIXRetry.callInt32({ stat(directory.path, &currentTarget) }) == 0,
              try POSIXRetry.callInt32({ fstat(descriptor, &opened) }) == 0 else { throw failure(.recheckDirectoryAlias, directory) }
        guard named.st_dev == currentName.st_dev, named.st_ino == currentName.st_ino,
              named.st_mode & S_IFMT == currentName.st_mode & S_IFMT,
              opened.st_mode & S_IFMT == S_IFDIR,
              opened.st_dev == currentTarget.st_dev, opened.st_ino == currentTarget.st_ino else {
            throw failure(.verifyDirectoryAlias, directory, code: ESTALE)
        }
        try requireNamedObject(resolved, descriptor: descriptor)
    }

    /// Keep errno intact while selecting a translated operation description.
    private enum Operation {
        case createTemporaryRecord
        case writeRecord
        case replaceNonRegularRecord
        case inspectRecord
        case publishRecord
        case inspectTree
        case inspectDirectoryAlias
        case inspectTreeNode
        case syncNestedMount
        case openDirectoryStream
        case readDirectory
        case inspectDirectoryEntry
        case openTreeNode
        case inspectOpenedNode
        case verifyTreeNode
        case syncUnsupportedNode
        case syncContent
        case syncDeviceCache
        case openForSync
        case recheckSynchronizedObject
        case verifySynchronizedObject
        case recheckDirectoryAlias
        case verifyDirectoryAlias

        var localizedDescription: String {
            switch self {
            case .createTemporaryRecord: return "创建临时操作记录".localized
            case .writeRecord: return "写入操作记录".localized
            case .replaceNonRegularRecord: return "替换非普通文件的操作记录".localized
            case .inspectRecord: return "检查操作记录".localized
            case .publishRecord: return "保存操作记录".localized
            case .inspectTree: return "检查同步目录树".localized
            case .inspectDirectoryAlias: return "检查目录别名".localized
            case .inspectTreeNode: return "检查同步目录项".localized
            case .syncNestedMount: return "同步嵌套挂载点".localized
            case .openDirectoryStream: return "打开目录读取流".localized
            case .readDirectory: return "读取同步目录".localized
            case .inspectDirectoryEntry: return "检查目录子项".localized
            case .openTreeNode: return "打开同步目录项".localized
            case .inspectOpenedNode: return "检查已打开的目录项".localized
            case .verifyTreeNode: return "确认同步目录项未改变".localized
            case .syncUnsupportedNode: return "同步不支持的文件类型".localized
            case .syncContent: return "同步文件内容（fsync）".localized
            case .syncDeviceCache: return "同步存储缓存（F_FULLFSYNC）".localized
            case .openForSync: return "打开同步对象".localized
            case .recheckSynchronizedObject: return "复查同步对象".localized
            case .verifySynchronizedObject: return "确认同步对象未移动或改变".localized
            case .recheckDirectoryAlias: return "复查目录别名".localized
            case .verifyDirectoryAlias: return "确认目录别名未移动或改变".localized
            }
        }
    }

    private static func failure(_ operation: Operation, _ url: URL, code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
            NSFilePathErrorKey: url.path,
            NSLocalizedDescriptionKey: String(format: "%@失败：%@\n系统错误：%@".localized, operation.localizedDescription, url.path, String(cString: strerror(code)))
        ])
    }
}
