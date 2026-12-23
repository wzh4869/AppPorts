import CryptoKit
import Darwin
import Foundation

/// Content-addressed storage for large copy baselines. The main journal only
/// carries a small marker; the encoded TreeCopySnapshot payload lives in a
/// sidecar file next to the journal. Markers are only valid in schema 15+.
struct TransferBaselineSidecar {
    struct Reference: Equatable, Sendable {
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
        let byteCount: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            byteCount = info.st_size
            modifiedSeconds = Int(info.st_mtimespec.tv_sec)
            modifiedNanoseconds = Int(info.st_mtimespec.tv_nsec)
            changedSeconds = Int(info.st_ctimespec.tv_sec)
            changedNanoseconds = Int(info.st_ctimespec.tv_nsec)
        }
    }

    private static let cacheLock = NSLock()
    /// Maps a live mmap-backed Data pointer back to its content digest, so
    /// validating a giant baseline does not re-hash gigabytes on every read.
    private static var pointerDigests: [PointerKey: Data] = [:]
    /// A sidecar verified once is trusted until its inode/timestamps/size change.
    private static var verifiedStamps: [String: FileStamp] = [:]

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
    let writeData: @Sendable (Data, URL) throws -> Void

    init(plistURL: URL, writeData: @escaping @Sendable (Data, URL) throws -> Void) {
        directoryURL = plistURL.deletingLastPathComponent()
            .appendingPathComponent(plistURL.lastPathComponent + ".baselines", isDirectory: true)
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

    func materialize(_ value: Data?, cache: inout [Data: Data]) throws -> Data? {
        guard let value else { return nil }
        guard let reference = Self.reference(from: value) else { return value }
        if let cached = cache[reference.digest] { return cached }
        let data = try read(reference)
        cache[reference.digest] = data
        return data
    }

    /// Returns the marker to persist for a large payload. Existing content
    /// addressed files are reused, so repeated saves never rewrite a multi-GB
    /// baseline and equal baselines in different fields share one file.
    func externalize(_ value: Data?) throws -> Data? {
        guard let value else { return nil }
        if Self.isMarker(value) { return value }
        guard value.count >= Self.inlineThreshold else { return value }
        let digest = Data(SHA256.hash(data: value))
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
            return
        }
        guard errno == ENOENT else { throw SidecarError.unsafeDirectory }
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        guard lstat(directoryURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw SidecarError.unsafeDirectory
        }
    }

    private func existingSidecarMatches(_ reference: Reference, at url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_size == reference.byteCount else { return false }
        return true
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
        let pointer = mmap(nil, reference.byteCount, PROT_READ, MAP_PRIVATE, descriptor, 0)
        guard pointer != MAP_FAILED else { throw SidecarError.invalidPayload }
        let byteCount = reference.byteCount
        let address = UInt(bitPattern: pointer!)
        let pointerKey = PointerKey(address: address, byteCount: byteCount)
        let urlKey = url.path
        let stamp = FileStamp(info)
        Self.cacheLock.lock()
        Self.pointerDigests[pointerKey] = reference.digest
        let alreadyVerified = Self.verifiedStamps[urlKey] == stamp
        Self.cacheLock.unlock()
        if !alreadyVerified {
            let dataToVerify = Data(bytesNoCopy: pointer!, count: byteCount, deallocator: .none)
            guard Data(SHA256.hash(data: dataToVerify)) == reference.digest else {
                Self.cacheLock.lock()
                Self.pointerDigests.removeValue(forKey: pointerKey)
                Self.cacheLock.unlock()
                munmap(pointer!, byteCount)
                throw SidecarError.invalidPayload
            }
            Self.cacheLock.lock()
            Self.verifiedStamps[urlKey] = stamp
            Self.cacheLock.unlock()
        }
        let data = Data(bytesNoCopy: pointer!, count: byteCount, deallocator: .custom { pointer, count in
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
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path) else { return }
        let referenced = Set(referencedDigests.map { $0.map { String(format: "%02x", $0) }.joined() + ".baseline" })
        for name in names where name.hasSuffix(".baseline") && !referenced.contains(name) {
            let url = directoryURL.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == getuid() else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
            guard now.timeIntervalSince(modified) >= gracePeriod else { continue }
            _ = unlink(url.path)
        }
    }
}
