import CryptoKit
import Darwin
import Foundation

/// Content-addressed storage for large copy baselines. The main journal only
/// carries a small marker; the encoded TreeCopySnapshot payload lives in a
/// sidecar file next to the journal. Markers are only valid in schema 15+.
struct TransferBaselineSidecar {
    struct Reference: Equatable, Hashable, Sendable {
        let byteCount: Int
        let digest: Data

        var marker: Data {
            var data = TransferBaselineSidecar.markerMagic
            var size = UInt64(byteCount).bigEndian
            withUnsafeBytes(of: &size) { data.append(contentsOf: $0) }
            data.append(digest)
            return data
        }
    }

    enum SidecarError: Error {
        case invalidMarker
        case unsafeDirectory
        case invalidPayload
        case missingPayload
    }

    static let markerMagic = Data("APBREF01".utf8)
    static let markerByteCount = markerMagic.count + 8 + 32
    /// Baselines above this size are externalized; smaller ones stay inline so
    /// existing journals and tests keep their historical representation.
    static let inlineThreshold = 1 << 20
    /// Keep unreferenced baseline files long enough for a cross-process reader
    /// that already opened the previous journal to hydrate them before GC.
    static let defaultUnreferencedGracePeriod: TimeInterval = 24 * 60 * 60

    private struct PointerKey: Hashable {
        let address: UInt
        let byteCount: Int
    }

    private struct FileStamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let generation: UInt32
        let byteCount: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            generation = info.st_gen
            byteCount = info.st_size
            modifiedSeconds = Int(info.st_mtimespec.tv_sec)
            modifiedNanoseconds = Int(info.st_mtimespec.tv_nsec)
            changedSeconds = Int(info.st_ctimespec.tv_sec)
            changedNanoseconds = Int(info.st_ctimespec.tv_nsec)
        }
    }

    private static let cacheLock = NSLock()
    private static let maxVerifiedStamps = 64
    /// Maps a live mmap-backed Data pointer back to its content digest, so
    /// validating a giant baseline does not re-hash gigabytes on every read.
    private static var pointerDigests: [PointerKey: Data] = [:]
    /// A sidecar verified once is trusted until its inode/generation/timestamps/size change.
    private static var verifiedStamps: [String: FileStamp] = [:]

    private static func recordVerifiedStamp(_ stamp: FileStamp, for urlKey: String) {
        cacheLock.lock()
        if verifiedStamps.count >= maxVerifiedStamps, verifiedStamps[urlKey] == nil {
            verifiedStamps.removeAll(keepingCapacity: true)
        }
        verifiedStamps[urlKey] = stamp
        cacheLock.unlock()
    }

    static func cachedDigest(for data: Data) -> Data? {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return nil }
            let key = PointerKey(address: UInt(bitPattern: base), byteCount: bytes.count)
            cacheLock.lock()
            defer { cacheLock.unlock() }
            return pointerDigests[key]
        }
    }

    static func resetCachesForTesting() {
        cacheLock.lock()
        pointerDigests.removeAll()
        verifiedStamps.removeAll()
        cacheLock.unlock()
    }

    let directoryURL: URL
    let gcLockURL: URL
    let writeData: @Sendable (Data, URL) throws -> Void

    init(plistURL: URL, writeData: @escaping @Sendable (Data, URL) throws -> Void) {
        directoryURL = plistURL.deletingLastPathComponent()
            .appendingPathComponent(plistURL.lastPathComponent + ".baselines", isDirectory: true)
        gcLockURL = plistURL.appendingPathExtension("baselines.lock")
        self.writeData = writeData
    }

    static func reference(from marker: Data) -> Reference? {
        guard marker.count == markerByteCount, Data(marker.prefix(markerMagic.count)) == markerMagic else { return nil }
        let sizeStart = marker.startIndex + markerMagic.count
        let sizeEnd = sizeStart + 8
        let size = marker[sizeStart..<sizeEnd].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let digest = marker[sizeEnd..<marker.endIndex]
        guard UInt64(Int.max) >= size else { return nil }
        return Reference(byteCount: Int(size), digest: Data(digest))
    }

    static func isMarker(_ data: Data) -> Bool { reference(from: data) != nil }

    static func shouldExternalize(_ data: Data?) -> Bool {
        guard let data else { return false }
        return isMarker(data) || data.count >= inlineThreshold
    }

    func fileURL(for digest: Data) -> URL {
        directoryURL.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined() + ".baseline")
    }

    /// Coordinate cross-process reads with unreferenced sidecar GC without ever
    /// creating files on a read-only path. Readers hold a shared lock across
    /// journal open and sidecar hydration; GC takes a non-blocking exclusive lock
    /// and skips collection while any reader is active.
    func withSharedReadLock<T>(_ body: () throws -> T) throws -> T {
        let descriptor = open(gcLockURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if descriptor < 0 {
            guard errno == ENOENT else { throw SidecarError.unsafeDirectory }
            return try body()
        }
        defer { _ = close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else {
            throw SidecarError.unsafeDirectory
        }
        while flock(descriptor, LOCK_SH) != 0 {
            if errno == EINTR { continue }
            throw SidecarError.unsafeDirectory
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }

    func materialize(_ value: Data?, cache: inout [Reference: Data]) throws -> Data? {
        guard let value else { return nil }
        guard let reference = Self.reference(from: value) else { return value }
        if let cached = cache[reference] { return cached }
        let data = try read(reference)
        cache[reference] = data
        return data
    }

    /// Returns the marker to persist for a large payload. Existing content
    /// addressed files are verified and reused (with refreshed mtime so the
    /// grace period stays current), so repeated saves never rewrite a multi-GB
    /// baseline while corrupted sidecars self-heal automatically.
    func externalize(_ value: Data?) throws -> Data? {
        guard let value else { return nil }
        if Self.isMarker(value) { return value }
        guard value.count >= Self.inlineThreshold else { return value }
        let digest = Self.cachedDigest(for: value) ?? Data(SHA256.hash(data: value))
        let reference = Reference(byteCount: value.count, digest: digest)
        let url = fileURL(for: digest)
        try ensureDirectory()
        if !existingSidecarMatches(reference, at: url) {
            try writeData(value, url)
        }
        return reference.marker
    }

    private func ensureDirectory() throws {
        let fileManager = FileManager.default
        var info = stat()
        if lstat(directoryURL.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { throw SidecarError.unsafeDirectory }
        } else {
            guard errno == ENOENT else { throw SidecarError.unsafeDirectory }
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
            guard lstat(directoryURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
                throw SidecarError.unsafeDirectory
            }
        }
        try ensureGCLockFile()
    }

    private func ensureGCLockFile() throws {
        let descriptor = open(gcLockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw SidecarError.unsafeDirectory }
        defer { _ = close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else {
            throw SidecarError.unsafeDirectory
        }
    }

    private func existingSidecarMatches(_ reference: Reference, at url: URL) -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        defer { _ = close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_size == reference.byteCount else { return false }
        let urlKey = url.path
        let stamp = FileStamp(info)
        Self.cacheLock.lock()
        let alreadyVerified = Self.verifiedStamps[urlKey] == stamp
        Self.cacheLock.unlock()
        if !alreadyVerified {
            guard Self.digest(of: descriptor, expectedByteCount: reference.byteCount) == reference.digest else {
                return false
            }
        }
        if futimens(descriptor, nil) == 0 {
            var refreshed = stat()
            if fstat(descriptor, &refreshed) == 0 {
                Self.recordVerifiedStamp(FileStamp(refreshed), for: urlKey)
                return true
            }
        }
        Self.recordVerifiedStamp(stamp, for: urlKey)
        return true
    }

    private static func digest(of descriptor: Int32, expectedByteCount: Int) -> Data? {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: min(1_048_576, max(1, expectedByteCount)))
        var offset: off_t = 0
        while offset < expectedByteCount {
            let wanted = min(buffer.count, expectedByteCount - Int(offset))
            let count = pread(descriptor, &buffer, wanted, offset)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            buffer.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: raw.prefix(count)))
            }
            offset += off_t(count)
        }
        return Data(hasher.finalize())
    }

    private func read(_ reference: Reference) throws -> Data {
        guard reference.byteCount > 0, reference.digest.count == 32 else { throw SidecarError.invalidMarker }
        let url = fileURL(for: reference.digest)
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw SidecarError.missingPayload }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_size == reference.byteCount else { throw SidecarError.invalidPayload }
        let mapped = mmap(nil, reference.byteCount, PROT_READ, MAP_PRIVATE, descriptor, 0)
        guard let pointer = mapped, pointer != MAP_FAILED else { throw SidecarError.invalidPayload }
        let byteCount = reference.byteCount
        let address = UInt(bitPattern: pointer)
        let pointerKey = PointerKey(address: address, byteCount: byteCount)
        let urlKey = url.path
        let stamp = FileStamp(info)
        Self.cacheLock.lock()
        Self.pointerDigests[pointerKey] = reference.digest
        let alreadyVerified = Self.verifiedStamps[urlKey] == stamp
        Self.cacheLock.unlock()
        if !alreadyVerified {
            let dataToVerify = Data(bytesNoCopy: pointer, count: byteCount, deallocator: .none)
            guard Data(SHA256.hash(data: dataToVerify)) == reference.digest else {
                Self.cacheLock.lock()
                Self.pointerDigests.removeValue(forKey: pointerKey)
                Self.cacheLock.unlock()
                munmap(pointer, byteCount)
                throw SidecarError.invalidPayload
            }
            Self.recordVerifiedStamp(stamp, for: urlKey)
        }
        let data = Data(bytesNoCopy: pointer, count: byteCount, deallocator: .custom { pointer, count in
            let key = PointerKey(address: UInt(bitPattern: pointer), byteCount: count)
            Self.cacheLock.lock()
            Self.pointerDigests.removeValue(forKey: key)
            Self.cacheLock.unlock()
            munmap(pointer, count)
        })
        return data
    }

    func removeUnreferenced(
        referencedDigests: Set<Data>,
        retainingUnreferencedFor gracePeriod: TimeInterval = Self.defaultUnreferencedGracePeriod,
        now: Date = Date()
    ) {
        let lockDescriptor = open(gcLockURL.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if lockDescriptor >= 0 {
            var lockInfo = stat()
            guard fstat(lockDescriptor, &lockInfo) == 0, lockInfo.st_mode & S_IFMT == S_IFREG,
                  lockInfo.st_uid == getuid(), lockInfo.st_nlink == 1,
                  flock(lockDescriptor, LOCK_EX | LOCK_NB) == 0 else {
                _ = close(lockDescriptor)
                return
            }
        } else if errno != ENOENT {
            return
        }
        defer {
            if lockDescriptor >= 0 {
                _ = flock(lockDescriptor, LOCK_UN)
                _ = close(lockDescriptor)
            }
        }
        let dirFD = open(directoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return }
        defer { _ = close(dirFD) }
        var dirInfo = stat()
        guard fstat(dirFD, &dirInfo) == 0, dirInfo.st_mode & S_IFMT == S_IFDIR,
              dirInfo.st_uid == getuid() else { return }
        let dupFD = dup(dirFD)
        guard dupFD >= 0 else { return }
        guard let stream = fdopendir(dupFD) else { _ = close(dupFD); return }
        defer { closedir(stream) }
        let referenced = Set(referencedDigests.map { $0.map { String(format: "%02x", $0) }.joined() + ".baseline" })
        var candidates: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(validatingUTF8: $0)
                }
            }
            if let name, name.hasSuffix(".baseline"), !referenced.contains(name) {
                candidates.append(name)
            }
        }
        for name in candidates {
            var info = stat()
            guard fstatat(dirFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
            guard now.timeIntervalSince(modified) >= gracePeriod else { continue }
            _ = unlinkat(dirFD, name, 0)
        }
    }
}
