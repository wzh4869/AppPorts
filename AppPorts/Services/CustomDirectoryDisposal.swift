import Darwin
import Foundation

/// A confirmation refers to this exact directory, its missing local entry and its
/// persistent index. The scanner's “待接回” status alone proves none of these.
struct CustomDirectoryDisposal: Sendable {
    private let config: CustomDirConfig
    private let link: ManagedDataLinkRecord
    private let localParent: DataPathIdentity
    private let target: ExternalTrashTarget
    private let safety: DataOperationSafety
    private let configurations: @Sendable () -> [CustomDirConfig]
    private let trash: @Sendable (ExternalTrashTarget) throws -> URL?

    static func prepare(
        _ config: CustomDirConfig,
        safety: DataOperationSafety = DataOperationSafety(),
        configurations: @escaping @Sendable () -> [CustomDirConfig] = { CustomDirConfig.loadSavedConfigs() },
        trash: @escaping @Sendable (ExternalTrashTarget) throws -> URL? = { try $0.trash() }
    ) throws -> Self {
        guard !config.isVolumeCarrier,
              config.localPath == config.localURL.path, config.externalBasePath == config.externalBaseURL.path,
              let link = try safety.store.managedLink(forOriginalPath: config.localPath),
              link.originalPath == config.localPath, link.destinationPath == config.externalDestinationURL.path else {
            throw ExternalDisposalError.unsafeTarget
        }
        let target = try ExternalTrashTarget.capture(config.externalDestinationURL, under: config.externalBaseURL)
        let parent = try DataPathIdentity.capture(config.localURL.deletingLastPathComponent())
        let request = Self(config: config, link: link, localParent: parent, target: target, safety: safety,
                           configurations: configurations, trash: trash)
        try safety.store.requireDisposableLink(link)
        try request.validate()
        return request
    }

    func execute() async throws {
        let directory = safety.store.fileURLForDeletionAuthorization.deletingLastPathComponent()
        let lock = OperationLock(fileURL: directory.appendingPathComponent("operation.lock"))
        guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else {
            throw lock.diagnosticFailure(scope: .global)
        }
        defer { lock.release() }
        try Task.checkCancellation()
        try validate()
        try safety.requireNoManagedDescendants(at: target.url)
        try await safety.requireNoKnownWriters(at: target.url, bundleIdentifier: link.bundleIdentifier)
        try lock.recheckWriterAdmission()
        var moved = false
        var trashedURL: URL?
        do {
            try safety.store.disposeManagedLink(link) {
                try Task.checkCancellation()
                try validate()
                trashedURL = try trash(target)
                moved = true
            }
        } catch {
            guard moved else { throw error }
            // A durable save may fail after publishing the new file. Only undo
            // the move when the original index is still present and unchanged.
            do {
                guard let trashedURL,
                      try safety.store.managedLink(forOriginalPath: link.originalPath) == link,
                      link.destinationIdentity.matchesFilesystemObject(try DataPathIdentity.capture(trashedURL)) else {
                    throw ExternalDisposalError.ledgerUpdateFailed
                }
                try target.validateParent()
                // DataTreeRelocator opens both parents for reading. Without Full Disk Access
                // macOS denies that for the Trash, but still allows an exclusive rename out of it.
                guard renamex_np(trashedURL.path, target.url.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } catch {
                throw ExternalDisposalError.ledgerUpdateFailed
            }
            throw error
        }
    }

    private func validate() throws {
        let local = config.localURL
        let home = safety.homeDirectory.standardizedFileURL
        let current = configurations()
        var info = stat()
        guard current.contains(config), local.path != home.path, local.pathComponents.starts(with: home.pathComponents),
              !DataPathTopology.overlaps(DataPathTopology.relationship(home.path, target.url.path)),
              !CustomDirValidator.containsSymbolicLinkInLocalPath(local, homeURL: home, fileManager: .default),
              DataOperationSafety.redirectedAncestor(of: local, below: home, isMountPoint: DiskUtility.isMountPoint) == nil,
              try DataPathIdentity.capture(local.deletingLastPathComponent()) == localParent,
              lstat(local.path, &info) == -1, errno == ENOENT else { throw ExternalDisposalError.unsafeTarget }
        try safety.requirePolicy(at: local)
        for other in current where other != config {
            guard other.id != config.id, ![other.localURL, other.externalDestinationURL].contains(where: { path in
                DataPathTopology.overlaps(DataPathTopology.relationship(path.path, local.path))
                    || DataPathTopology.overlaps(DataPathTopology.relationship(path.path, target.url.path))
            }) else { throw DataOperationSafety.Failure.conflict(other.localPath) }
        }
        try target.validate()
        let actual = try DataPathIdentity.capture(target.url)
        guard link.destinationIdentity.matchesFilesystemObject(actual),
              link.destinationIdentity.volumeUUID == nil || actual.volumeUUID != nil else {
            throw ExternalDisposalError.unsafeTarget
        }
        try DataDirMover.requireDisposalMarker(for: link)
    }
}
