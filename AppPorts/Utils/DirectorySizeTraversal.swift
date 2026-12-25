import Darwin
import Foundation

/// Display-only logical sizes. Never use this traversal to authorize copying,
/// verification or deletion; it intentionally does not read file contents.
enum DirectorySizeTraversal {
    private struct WalkOptions {
        let skipsHidden: Bool
        let countsSymlinks: Bool
        let maxVisibleEntries: Int?
        let skippingPaths: Set<String>
        let subtreeMap: [String: URL]
    }

    private enum StackFrame {
        case enter(path: String, level: Int16)
        case exit(inode: UInt64?, subtreeURL: URL?, startBytes: Int64, startAllocatedBytes: Int64)
    }

    private static let bulkBufferSize = 65_536
    private static let vregType = fsobj_type_t(VREG.rawValue)
    private static let vdirType = fsobj_type_t(VDIR.rawValue)
    private static let vlnkType = fsobj_type_t(VLNK.rawValue)
    private static let vnonType = fsobj_type_t(VNON.rawValue)

    static func measure(
        at root: URL,
        skippingDirectories: Set<URL> = [],
        shouldCancel: () -> Bool = { false }
    ) -> DirectorySizeResult {
        measure(at: root, skippingDirectories: skippingDirectories, subtrees: [], shouldCancel: shouldCancel).root
    }

    static func measure(
        at root: URL,
        skippingDirectories: Set<URL> = [],
        subtrees: Set<URL> = [],
        shouldCancel: () -> Bool = { false },
        onSubtreeFinished: ((URL, DirectorySizeResult) -> Void)? = nil
    ) -> (root: DirectorySizeResult, subtrees: [URL: DirectorySizeResult]) {
        var subtreeMap: [String: URL] = [:]
        for subtree in subtrees {
            subtreeMap[subtree.standardizedFileURL.path] = subtree
        }
        let skippedPaths = Set(skippingDirectories.map { $0.standardizedFileURL.path })
        let options = WalkOptions(
            skipsHidden: false,
            countsSymlinks: false,
            maxVisibleEntries: nil,
            skippingPaths: skippedPaths,
            subtreeMap: subtreeMap
        )
        let walked = walk(
            at: root,
            options: options,
            shouldCancel: shouldCancel,
            onSubtreeFinished: onSubtreeFinished
        )
        return (walked.result, walked.subtrees)
    }

    /// 供应用体积扫描复用：使用 `getattrlistbulk` 跳过点文件与 `UF_HIDDEN` 树，可选计入包内软链自身长度。
    static func measureAppBundleBytes(
        at root: URL,
        countsSymlinks: Bool,
        maxEntries: Int = 500_000,
        shouldCancel: () -> Bool = { false }
    ) -> (bytes: Int64, truncated: Bool) {
        let options = WalkOptions(
            skipsHidden: true,
            countsSymlinks: countsSymlinks,
            maxVisibleEntries: maxEntries,
            skippingPaths: [],
            subtreeMap: [:]
        )
        let walked = walk(at: root, options: options, shouldCancel: shouldCancel, onSubtreeFinished: nil)
        return (walked.result.bytes, walked.truncated)
    }

    private static func walk(
        at root: URL,
        options: WalkOptions,
        shouldCancel: () -> Bool,
        onSubtreeFinished: ((URL, DirectorySizeResult) -> Void)?
    ) -> (result: DirectorySizeResult, subtrees: [URL: DirectorySizeResult], truncated: Bool) {
        let rootURL = root.standardizedFileURL
        var result = DirectorySizeResult()
        var subtreeResults: [URL: DirectorySizeResult] = [:]
        for subtree in options.subtreeMap.values {
            subtreeResults[subtree] = DirectorySizeResult()
        }

        typealias ActiveSubtree = (url: URL, startBytes: Int64, startAllocatedBytes: Int64)
        var activeSubtrees: [ActiveSubtree] = []
        var totalAllocatedBytes: Int64 = 0
        var allocatedBytesAvailable = true

        func isCancelled() -> Bool {
            Task.isCancelled || shouldCancel()
        }

        func finishSubtree(_ url: URL, startBytes: Int64, startAllocatedBytes: Int64) {
            subtreeResults[url, default: DirectorySizeResult()].bytes = result.bytes - startBytes
            subtreeResults[url, default: DirectorySizeResult()].allocatedBytes = allocatedBytesAvailable
                ? (totalAllocatedBytes - startAllocatedBytes) : nil
            if let onSubtreeFinished, let finished = subtreeResults[url] {
                onSubtreeFinished(url, finished)
            }
        }

        func flushActiveSubtrees() {
            for subtree in activeSubtrees {
                subtreeResults[subtree.url, default: DirectorySizeResult()].bytes = result.bytes - subtree.startBytes
                subtreeResults[subtree.url, default: DirectorySizeResult()].allocatedBytes = allocatedBytesAvailable
                    ? (totalAllocatedBytes - subtree.startAllocatedBytes) : nil
            }
        }

        func appendIssue(_ issue: DataDirReadIssue, exactSubtree: URL? = nil) {
            result.readIssues.append(issue)
            var targets = Set(activeSubtrees.map(\.url))
            if let exactSubtree { targets.insert(exactSubtree) }
            for target in targets {
                subtreeResults[target, default: DirectorySizeResult()].readIssues.append(issue)
            }
        }

        func appendPOSIXIssue(path: String, isDirectory: Bool, code: Int32) {
            let url = URL(fileURLWithPath: path, isDirectory: isDirectory).standardizedFileURL
            appendIssue(
                .init(url: url, error: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)),
                exactSubtree: options.subtreeMap[path]
            )
        }

        func propagateFailure(_ error: Error) -> (DirectorySizeResult, [URL: DirectorySizeResult], Bool) {
            appendIssue(DataDirReadIssue(url: rootURL, error: error))
            for target in subtreeResults.keys {
                subtreeResults[target, default: DirectorySizeResult()].readIssues.append(
                    DataDirReadIssue(url: target, error: error)
                )
            }
            return (result, subtreeResults, false)
        }

        guard !isCancelled() else {
            return propagateFailure(CancellationError())
        }

        var rootStat = stat()
        guard lstat(rootURL.path, &rootStat) == 0 else {
            return propagateFailure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT))
        }

        let rootKind = rootStat.st_mode & S_IFMT
        if rootKind == S_IFREG {
            result.bytes = rootStat.st_size
            result.allocatedBytes = Int64(rootStat.st_blocks) * 512
            return (result, subtreeResults, false)
        }
        if rootKind == S_IFLNK {
            if options.countsSymlinks {
                result.bytes = rootStat.st_size
                result.allocatedBytes = Int64(rootStat.st_blocks) * 512
            } else {
                result.allocatedBytes = 0
            }
            return (result, subtreeResults, false)
        }
        guard rootKind == S_IFDIR, !options.skippingPaths.contains(rootURL.path) else {
            result.allocatedBytes = 0
            return (result, subtreeResults, false)
        }

        let rootDevice = rootStat.st_dev
        var attrList = makeBulkAttrList()
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bulkBufferSize, alignment: 8)
        defer { buffer.deallocate() }
        guard let bufferBase = buffer.baseAddress else {
            return propagateFailure(POSIXError(.ENOMEM))
        }

        var activeInodes: Set<UInt64> = []
        var visibleEntries = 0
        var stack: [StackFrame] = [.enter(path: rootURL.path, level: 0)]

        while let frame = stack.popLast() {
            switch frame {
            case .exit(let inode, let subtreeURL, let startBytes, let startAllocatedBytes):
                if let inode { activeInodes.remove(inode) }
                if let subtreeURL {
                    _ = activeSubtrees.popLast()
                    finishSubtree(subtreeURL, startBytes: startBytes, startAllocatedBytes: startAllocatedBytes)
                }

            case .enter(let dirPath, let level):
                guard !isCancelled() else {
                    appendIssue(.init(url: rootURL, error: CancellationError()))
                    result.allocatedBytes = allocatedBytesAvailable ? totalAllocatedBytes : nil
                    flushActiveSubtrees()
                    return (result, subtreeResults, false)
                }

                let fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else {
                    let code = errno
                    if level == 0 {
                        return propagateFailure(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO))
                    }
                    if code != ENOENT {
                        appendPOSIXIssue(path: dirPath, isDirectory: true, code: code)
                    }
                    continue
                }

                var dirStat = stat()
                guard fstat(fd, &dirStat) == 0 else {
                    let code = errno
                    close(fd)
                    if level == 0 {
                        return propagateFailure(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO))
                    }
                    if code != ENOENT {
                        appendPOSIXIssue(path: dirPath, isDirectory: true, code: code)
                    }
                    continue
                }

                if level > 0 && dirStat.st_dev != rootDevice {
                    close(fd)
                    continue
                }

                let insertedInode = activeInodes.insert(dirStat.st_ino).inserted
                if level > 0 && !insertedInode {
                    close(fd)
                    appendPOSIXIssue(path: dirPath, isDirectory: true, code: ELOOP)
                    continue
                }

                let matchedSubtree = options.subtreeMap[dirPath]
                if let matchedSubtree {
                    activeSubtrees.append((matchedSubtree, result.bytes, totalAllocatedBytes))
                }
                if matchedSubtree != nil || insertedInode {
                    stack.append(.exit(
                        inode: insertedInode ? dirStat.st_ino : nil,
                        subtreeURL: matchedSubtree,
                        startBytes: result.bytes,
                        startAllocatedBytes: totalAllocatedBytes
                    ))
                }

                var childDirectories: [String] = []
                var truncated = false
                var cancelledDuringRead = false

                bulkLoop: while true {
                    if isCancelled() {
                        cancelledDuringRead = true
                        break
                    }
                    let count = getattrlistbulk(fd, &attrList, bufferBase, bulkBufferSize, 0)
                    if count == 0 { break }
                    if count < 0 {
                        let code = errno
                        if code == EINTR { continue }
                        let failedURL = URL(fileURLWithPath: dirPath, isDirectory: true).standardizedFileURL
                        appendIssue(.init(url: failedURL, error: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)))
                        break
                    }

                    var entryOffset = 0
                    for _ in 0..<Int(count) {
                        guard entryOffset + 4 <= bulkBufferSize else { break }
                        let entryBase = bufferBase + entryOffset
                        let entryLength = Int(entryBase.loadUnaligned(as: UInt32.self))
                        guard entryLength >= 4 + MemoryLayout<attribute_set_t>.size,
                              entryOffset + entryLength <= bulkBufferSize else {
                            break
                        }
                        let entryEnd = entryBase + entryLength
                        entryOffset += entryLength

                        var cursor = entryBase + 4
                        let returned = cursor.loadUnaligned(as: attribute_set_t.self)
                        cursor += MemoryLayout<attribute_set_t>.size

                        var entryError: UInt32 = 0
                        if (returned.commonattr & attrgroup_t(ATTR_CMN_ERROR)) != 0,
                           cursor + 4 <= entryEnd {
                            entryError = cursor.loadUnaligned(as: UInt32.self)
                            cursor += 4
                        }

                        var cName: UnsafePointer<CChar>?
                        var cNameLength = 0
                        if (returned.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0,
                           cursor + MemoryLayout<attrreference_t>.size <= entryEnd {
                            let nameRef = cursor.loadUnaligned(as: attrreference_t.self)
                            if nameRef.attr_dataoffset >= 0 {
                                let nameStart = cursor + Int(nameRef.attr_dataoffset)
                                if nameStart < entryEnd {
                                    let maxBytes = min(Int(nameRef.attr_length), entryEnd - nameStart)
                                    let ptr = UnsafeRawPointer(nameStart).assumingMemoryBound(to: CChar.self)
                                    cName = ptr
                                    cNameLength = strnlen(ptr, maxBytes)
                                }
                            }
                            cursor += MemoryLayout<attrreference_t>.size
                        }

                        guard let namePtr = cName, cNameLength > 0 else { continue }
                        if namePtr[0] == 0x2e && (cNameLength == 1 || (cNameLength == 2 && namePtr[1] == 0x2e)) {
                            continue
                        }

                        if entryError != 0 {
                            let childPath = joinPath(dirPath, decodeName(namePtr, length: cNameLength))
                            if entryError != UInt32(ENOENT), !options.skippingPaths.contains(childPath) {
                                appendPOSIXIssue(path: childPath, isDirectory: false, code: Int32(entryError))
                            }
                            continue
                        }

                        var objType: fsobj_type_t = vnonType
                        if (returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE)) != 0,
                           cursor + MemoryLayout<fsobj_type_t>.size <= entryEnd {
                            objType = cursor.loadUnaligned(as: fsobj_type_t.self)
                            cursor += MemoryLayout<fsobj_type_t>.size
                        }

                        var flags: UInt32 = 0
                        if (returned.commonattr & attrgroup_t(ATTR_CMN_FLAGS)) != 0,
                           cursor + 4 <= entryEnd {
                            flags = cursor.loadUnaligned(as: UInt32.self)
                            cursor += 4
                        }

                        var mountStatus: UInt32 = 0
                        if (returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS)) != 0,
                           cursor + 4 <= entryEnd {
                            mountStatus = cursor.loadUnaligned(as: UInt32.self)
                            cursor += 4
                        }

                        var allocSize: off_t?
                        if (returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE)) != 0,
                           cursor + MemoryLayout<off_t>.size <= entryEnd {
                            allocSize = cursor.loadUnaligned(as: off_t.self)
                            cursor += MemoryLayout<off_t>.size
                        }

                        var dataLength: off_t?
                        if (returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH)) != 0,
                           cursor + MemoryLayout<off_t>.size <= entryEnd {
                            dataLength = cursor.loadUnaligned(as: off_t.self)
                            cursor += MemoryLayout<off_t>.size
                        }

                        if options.skipsHidden && (namePtr[0] == 0x2e || (flags & UInt32(UF_HIDDEN)) != 0) {
                            continue
                        }

                        if let maxEntries = options.maxVisibleEntries {
                            visibleEntries += 1
                            if visibleEntries > maxEntries {
                                truncated = true
                                break bulkLoop
                            }
                        }

                        switch objType {
                        case vregType, vlnkType:
                            guard objType == vregType || options.countsSymlinks else { continue }
                            if let dataLength {
                                result.bytes += Int64(dataLength)
                                if let allocSize { totalAllocatedBytes += Int64(allocSize) }
                                else { allocatedBytesAvailable = false }
                            } else if let statSizes = lstatRelativeSizes(dirfd: fd, namePtr: namePtr) {
                                result.bytes += statSizes.logical
                                totalAllocatedBytes += statSizes.allocated
                            }
                        case vdirType:
                            if (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER)) != 0
                                || (flags & UInt32(SF_FIRMLINK)) != 0 {
                                continue
                            }
                            let childPath = joinPath(dirPath, decodeName(namePtr, length: cNameLength))
                            if !options.skippingPaths.contains(childPath) {
                                childDirectories.append(childPath)
                            }
                        case vnonType:
                            var entryStat = stat()
                            if fstatat(fd, namePtr, &entryStat, AT_SYMLINK_NOFOLLOW) == 0 {
                                let mode = entryStat.st_mode & S_IFMT
                                if mode == S_IFREG || (options.countsSymlinks && mode == S_IFLNK) {
                                    result.bytes += entryStat.st_size
                                    totalAllocatedBytes += Int64(entryStat.st_blocks) * 512
                                } else if mode == S_IFDIR, entryStat.st_dev == rootDevice {
                                    let childPath = joinPath(dirPath, decodeName(namePtr, length: cNameLength))
                                    if !options.skippingPaths.contains(childPath) {
                                        childDirectories.append(childPath)
                                    }
                                }
                            }
                        default:
                            continue
                        }
                    }
                }

                close(fd)

                if cancelledDuringRead {
                    appendIssue(.init(url: rootURL, error: CancellationError()))
                    result.allocatedBytes = allocatedBytesAvailable ? totalAllocatedBytes : nil
                    flushActiveSubtrees()
                    return (result, subtreeResults, false)
                }
                if truncated {
                    result.allocatedBytes = allocatedBytesAvailable ? totalAllocatedBytes : nil
                    flushActiveSubtrees()
                    return (result, subtreeResults, true)
                }

                for childPath in childDirectories.reversed() {
                    stack.append(.enter(path: childPath, level: level + 1))
                }
            }
        }

        result.allocatedBytes = allocatedBytesAvailable ? totalAllocatedBytes : nil
        return (result, subtreeResults, false)
    }

    private static func makeBulkAttrList() -> attrlist {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_ERROR)
            | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_FLAGS)
        list.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        list.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE) | attrgroup_t(ATTR_FILE_DATALENGTH)
        return list
    }

    private static func decodeName(_ pointer: UnsafePointer<CChar>, length: Int) -> String {
        FileManager.default.string(withFileSystemRepresentation: pointer, length: length)
    }

    private static func joinPath(_ parent: String, _ child: String) -> String {
        parent == "/" ? "/" + child : parent + "/" + child
    }

    private static func lstatRelativeSizes(dirfd: Int32, namePtr: UnsafePointer<CChar>) -> (logical: Int64, allocated: Int64)? {
        var entryStat = stat()
        guard fstatat(dirfd, namePtr, &entryStat, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return (entryStat.st_size, Int64(entryStat.st_blocks) * 512)
    }
}
