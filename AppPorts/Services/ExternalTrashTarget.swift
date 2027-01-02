import Darwin
import Foundation

enum ExternalDisposalError: LocalizedError {
    case unsafeTarget
    case ledgerUpdateFailed

    var errorDescription: String? {
        switch self {
        case .unsafeTarget:
            return "无法确认外部项目的身份或关联状态，请刷新后重试。".localized
        case .ledgerUpdateFailed:
            return "数据已移入废纸篓，但迁移记录更新失败。".localized
        }
    }
}

/// Bind a confirmation to the real directory and its ancestry, including the library itself.
struct ExternalTrashTarget: Sendable, Equatable {
    let url: URL
    private let parentIdentities: [DataPathIdentity]
    private let identity: DataPathIdentity

    static func capture(_ url: URL, under root: URL) throws -> ExternalTrashTarget {
        let path = url.pathComponents
        let base = root.pathComponents
        guard url.isFileURL, root.isFileURL, url.baseURL == nil, root.baseURL == nil,
              base.count > 1, path.count > base.count, path.starts(with: base),
              !path.contains(".."), !path.contains("."), !url.path.utf8.contains(0),
              !InstalledAppPresenceSnapshot.isTrashedURL(url) else {
            throw ExternalDisposalError.unsafeTarget
        }
        let parents = try ancestry(of: url)
        let identity = try directoryIdentity(url)
        // The final ancestors, starting at the selected root, must stay on one device.
        let libraryParents = parents.suffix(path.count - base.count)
        guard libraryParents.allSatisfy({ $0.device == identity.device }) else {
            throw ExternalDisposalError.unsafeTarget
        }
        return ExternalTrashTarget(url: url, parentIdentities: parents, identity: identity)
    }

    private static func ancestry(of url: URL) throws -> [DataPathIdentity] {
        var parent = URL(fileURLWithPath: "/", isDirectory: true)
        return try url.pathComponents.dropFirst().dropLast().map { name in
            parent.appendPathComponent(name, isDirectory: true)
            return try directoryIdentity(parent)
        }
    }

    private static func directoryIdentity(_ url: URL) throws -> DataPathIdentity {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_ino != 0 else {
            throw ExternalDisposalError.unsafeTarget
        }
        return DataPathIdentity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino))
    }

    func validateParent() throws {
        guard try Self.ancestry(of: url) == parentIdentities else { throw ExternalDisposalError.unsafeTarget }
    }

    func validate() throws {
        try validateParent()
        guard try Self.directoryIdentity(url) == identity else { throw ExternalDisposalError.unsafeTarget }
    }

    @discardableResult
    func trash() throws -> URL? {
        try validate()
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}
