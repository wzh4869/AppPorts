import CryptoKit
import Darwin
import Foundation

/// Binds a confirmed local remnant to its exact entry type, filesystem identity,
/// real-directory ancestry chain, and optional content digest for config files.
struct LocalTrashTarget: Sendable, Equatable {
    enum EntryKind: Sendable, Equatable {
        case directory
        case regularFile
        case symbolicLink
    }

    let url: URL
    let kind: EntryKind
    private let parentIdentities: [DataPathIdentity]
    private let identity: DataPathIdentity
    private let contentSHA256: Data?

    static func capture(
        _ url: URL,
        under root: URL,
        expectedKind: EntryKind,
        requireContentDigest: Bool = false
    ) throws -> LocalTrashTarget {
        let canonicalRoot = Self.canonicalizePrefix(root)
        let standardizedRootPath = root.standardizedFileURL.path
        let standardizedURL = url.standardizedFileURL
        let canonicalURL: URL
        if standardizedURL.path.hasPrefix(standardizedRootPath + "/") {
            // Replace only the enclosing root prefix (e.g. /var -> /private/var, /tmp -> /private/tmp)
            // while keeping every component beneath root verbatim so symlinks inside root are rejected.
            let relative = String(standardizedURL.path.dropFirst(standardizedRootPath.count + 1))
            canonicalURL = canonicalRoot.appendingPathComponent(relative, isDirectory: expectedKind == .directory).standardizedFileURL
        } else if url.path.hasPrefix("/var/folders/") {
            canonicalURL = Self.canonicalizeParentKeepingLeaf(url)
        } else {
            canonicalURL = standardizedURL
        }

        let pathComponents = canonicalURL.pathComponents
        let baseComponents = canonicalRoot.pathComponents
        guard canonicalURL.isFileURL,
              canonicalRoot.isFileURL,
              canonicalURL.baseURL == nil,
              canonicalRoot.baseURL == nil,
              baseComponents.count > 1,
              pathComponents.count > baseComponents.count,
              pathComponents.starts(with: baseComponents),
              !pathComponents.contains(".."),
              !pathComponents.contains("."),
              !canonicalURL.path.utf8.contains(0),
              !InstalledAppPresenceSnapshot.isTrashedURL(canonicalURL) else {
            throw ExternalDisposalError.unsafeTarget
        }

        let parents = try ancestry(of: canonicalURL)
        let identity = try entryIdentity(canonicalURL, expectedKind: expectedKind)
        var digest: Data?
        if requireContentDigest, expectedKind == .regularFile {
            digest = try sha256OfRegularFile(at: canonicalURL, maxBytes: 1024 * 1024)
        }

        return LocalTrashTarget(
            url: canonicalURL,
            kind: expectedKind,
            parentIdentities: parents,
            identity: identity,
            contentSHA256: digest
        )
    }

    static func canonicalizePrefix(_ url: URL) -> URL {
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved), isDirectory: true).standardizedFileURL
        }
        return url.standardizedFileURL
    }

    static func canonicalizeParentKeepingLeaf(_ url: URL) -> URL {
        let leaf = url.lastPathComponent
        let parent = url.deletingLastPathComponent()
        if let resolved = realpath(parent.path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
                .appendingPathComponent(leaf, isDirectory: false)
                .standardizedFileURL
        }
        return url.standardizedFileURL
    }

    private static func ancestry(of url: URL) throws -> [DataPathIdentity] {
        var parent = URL(fileURLWithPath: "/", isDirectory: true)
        return try url.pathComponents.dropFirst().dropLast().map { name in
            parent.appendPathComponent(name, isDirectory: true)
            return try entryIdentity(parent, expectedKind: .directory)
        }
    }

    private static func entryIdentity(_ url: URL, expectedKind: EntryKind) throws -> DataPathIdentity {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_ino != 0 else {
            throw ExternalDisposalError.unsafeTarget
        }
        let fileType = info.st_mode & S_IFMT
        let matches: Bool
        switch expectedKind {
        case .directory: matches = fileType == S_IFDIR
        case .regularFile: matches = fileType == S_IFREG
        case .symbolicLink: matches = fileType == S_IFLNK
        }
        guard matches else {
            throw ExternalDisposalError.unsafeTarget
        }
        return DataPathIdentity(
            device: UInt64(UInt32(bitPattern: info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private static func sha256OfRegularFile(at url: URL, maxBytes: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ExternalDisposalError.unsafeTarget }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= maxBytes else {
            throw ExternalDisposalError.unsafeTarget
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        return Data(SHA256.hash(data: data))
    }

    func validateParent() throws {
        guard try Self.ancestry(of: url) == parentIdentities else {
            throw ExternalDisposalError.unsafeTarget
        }
    }

    func validate() throws {
        try validateParent()
        guard try Self.entryIdentity(url, expectedKind: kind) == identity else {
            throw ExternalDisposalError.unsafeTarget
        }
        if let expectedDigest = contentSHA256 {
            let currentDigest = try Self.sha256OfRegularFile(at: url, maxBytes: 1024 * 1024)
            guard currentDigest == expectedDigest else {
                throw ExternalDisposalError.unsafeTarget
            }
        }
    }

    /// Moves the verified target to the system Trash. Never falls back to permanent removal.
    @discardableResult
    func trash() throws -> URL? {
        try validate()
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}
