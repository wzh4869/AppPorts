import Darwin
import Foundation

/// Holds the original directory across the overlay so post-mount checks inspect
/// local contents, rather than accidentally enumerating the newly mounted volume.
protocol MountPointLeasing: AnyObject {
    func verifyBeforeMount() throws
    func verifyUnderlyingDirectory() throws
}

final class MountPointLease: MountPointLeasing {
    enum Failure: Error { case notDirectory, notEmpty, replaced }
    static let protectedMode: mode_t = 0o500

    static func isProtectedMode(_ mode: mode_t) -> Bool {
        mode == 0 || mode == protectedMode
    }
    let url: URL
    private let descriptor: Int32
    private let device: dev_t
    private let inode: ino_t

    init(at url: URL) throws {
        self.url = url.standardizedFileURL
        var before = stat()
        if lstat(url.path, &before) != 0 {
            guard errno == ENOENT else { throw Self.posix() }
            guard mkdir(url.path, 0o700) == 0 else { throw Self.posix() }
            guard lstat(url.path, &before) == 0 else { throw Self.posix() }
        }
        guard before.st_mode & S_IFMT == S_IFDIR else { throw Failure.notDirectory }
        let originalMode = before.st_mode & 0o7777
        let originalFlags = before.st_flags
        // A sealed offline sparsebundle mount point cannot be chmod'ed while it
        // is immutable. Unseal only the object this lease already identified.
        if originalFlags & UInt32(UF_IMMUTABLE) != 0 { try Self.clearImmutableFlag(at: url) }
        var anchor: Int32 = -1
        var opened: Int32 = -1
        do {
            anchor = open(url.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW)
            if anchor < 0, errno == EACCES, originalMode == 0 {
                // macOS also denies O_EVTONLY on a 000 directory. Reopen only a
                // previously locked, identity-checked directory via its parent FD.
                // This is preparation, never a writable retry after mount failure.
                let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard parent >= 0 else { throw Self.posix() }
                defer { close(parent) }
                let name = url.lastPathComponent
                var current = stat()
                guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.posix() }
                guard current.st_dev == before.st_dev, current.st_ino == before.st_ino,
                      current.st_mode == before.st_mode else { throw Failure.replaced }
                guard fchmodat(parent, name, 0o700, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.posix() }
                anchor = openat(parent, name, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW)
                if anchor < 0 {
                    let openingError = Self.posix()
                    if fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                       current.st_dev == before.st_dev, current.st_ino == before.st_ino {
                        guard fchmodat(parent, name, 0, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.posix() }
                    }
                    throw openingError
                }
            }
            guard anchor >= 0 else { throw Self.posix() }
            var anchored = stat()
            guard fstat(anchor, &anchored) == 0 else { throw Self.posix() }
            guard anchored.st_dev == before.st_dev, anchored.st_ino == before.st_ino else { throw Failure.replaced }
            guard fchmod(anchor, originalMode | 0o700) == 0 else { throw Self.posix() }
            opened = openat(anchor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard opened >= 0 else { throw Self.posix() }
            try Self.requireEmpty(opened)
            // Keep path lookup readable when the external volume disappears.
            // Without search permission, weakly_canonical throws even for missing files.
            guard fchmod(anchor, Self.protectedMode) == 0 else { throw Self.posix() }
        } catch {
            if opened >= 0 { close(opened) }
            if anchor >= 0 {
                let restoration = fchmod(anchor, originalMode)
                let flagsRestored = fchflags(anchor, originalFlags)
                close(anchor)
                guard restoration == 0, flagsRestored == 0 else { throw Self.posix() }
            } else {
                _ = lchflags(url.standardizedFileURL.path, originalFlags)
            }
            throw error
        }
        close(anchor)
        descriptor = opened
        device = before.st_dev
        inode = before.st_ino
    }

    deinit { close(descriptor) }

    func verifyBeforeMount() throws {
        var current = stat()
        guard lstat(url.path, &current) == 0 else { throw Self.posix() }
        guard current.st_dev == device, current.st_ino == inode,
              current.st_mode & S_IFMT == S_IFDIR else { throw Failure.replaced }
        try verifyUnderlyingDirectory()
    }

    func verifyUnderlyingDirectory() throws {
        var current = stat()
        guard fstat(descriptor, &current) == 0 else { throw Self.posix() }
        guard current.st_dev == device, current.st_ino == inode else { throw Failure.replaced }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { throw Self.posix() }
        let heldPath = URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL.path
        // Resolve only the parent: resolving the leaf would follow a replacement symlink.
        let expected = url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).path
        guard heldPath == expected else { throw Failure.replaced }
        try Self.requireEmpty(descriptor)
        guard current.st_mode & 0o7777 == Self.protectedMode else { throw Failure.replaced }
    }

    private static func requireEmpty(_ descriptor: Int32) throws {
        let copy = dup(descriptor)
        guard copy >= 0 else { throw posix() }
        guard let directory = fdopendir(copy) else { close(copy); throw posix() }
        defer { closedir(directory) }
        rewinddir(directory)
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            guard name == "." || name == ".." else { throw Failure.notEmpty }
            errno = 0
        }
        guard errno == 0 else { throw posix() }
    }

    /// Removes only `UF_IMMUTABLE` from the exact directory the caller named.
    /// A symlink at this path is never followed, and every other flag is kept.
    static func clearImmutableFlag(at url: URL) throws {
        let path = url.standardizedFileURL.path
        var before = stat()
        guard lstat(path, &before) == 0 else {
            // A relocation target that does not exist yet carries no flag.
            if errno == ENOENT { return }
            throw posix()
        }
        guard before.st_mode & S_IFMT == S_IFDIR else { throw Failure.notDirectory }
        guard before.st_flags & UInt32(UF_IMMUTABLE) != 0 else { return }
        var current = stat()
        guard lstat(path, &current) == 0, current.st_dev == before.st_dev, current.st_ino == before.st_ino,
              current.st_mode == before.st_mode else { throw Failure.replaced }
        guard lchflags(path, current.st_flags & ~UInt32(UF_IMMUTABLE)) == 0 else { throw posix() }
        var verified = stat()
        guard lstat(path, &verified) == 0, verified.st_dev == before.st_dev, verified.st_ino == before.st_ino,
              verified.st_flags & UInt32(UF_IMMUTABLE) == 0 else { throw Failure.replaced }
    }

    /// Seals an unmounted managed mount point so no local writer can populate it.
    /// Physical APFS subvolumes keep the historical 0500 guard; a sparsebundle
    /// image additionally gets `UF_IMMUTABLE` so an offline image cannot be
    /// swapped for local content.
    static func lockOfflineMountPoint(at url: URL, engine: BackingEngineKind) throws {
        let path = url.standardizedFileURL.path
        var before = stat()
        guard lstat(path, &before) == 0 else { throw posix() }
        guard before.st_mode & S_IFMT == S_IFDIR else { throw Failure.notDirectory }
        guard !DiskUtility.isMountPoint(url) else { throw Failure.replaced }
        let anchor = open(path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW)
        guard anchor >= 0 else { throw posix() }
        var anchored = stat()
        guard fstat(anchor, &anchored) == 0 else { close(anchor); throw posix() }
        guard anchored.st_dev == before.st_dev, anchored.st_ino == before.st_ino else {
            close(anchor)
            throw Failure.replaced
        }
        if anchored.st_flags & UInt32(UF_IMMUTABLE) != 0 {
            guard fchflags(anchor, anchored.st_flags & ~UInt32(UF_IMMUTABLE)) == 0 else {
                close(anchor)
                throw posix()
            }
        }
        let opened = openat(anchor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard opened >= 0 else { close(anchor); throw posix() }
        do {
            try requireEmpty(opened)
            guard fchmod(anchor, protectedMode) == 0 else { throw posix() }
            if engine == .sparseBundle {
                var sealed = stat()
                guard fstat(anchor, &sealed) == 0 else { throw posix() }
                guard fchflags(anchor, sealed.st_flags | UInt32(UF_IMMUTABLE)) == 0 else { throw posix() }
            }
        } catch {
            close(opened)
            close(anchor)
            throw error
        }
        close(opened)
        close(anchor)
    }

    private static func posix() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
