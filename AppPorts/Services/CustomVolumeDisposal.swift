import Foundation

/// A user-confirmed custom volume must still be mounted at its own configured path.
/// The ordinary external directory derived from the config has no role in this operation.
struct CustomVolumeDisposal: Sendable {
    let record: ContainerMountRecord
    private let config: CustomDirConfig
    private let store: ContainerMountStore
    private let configs: @Sendable () -> [CustomDirConfig]
    private let mountedUUID: @Sendable (URL) -> String?
    private let home: URL
    private let parent: DataPathIdentity
    private let image: ExternalTrashTarget?

    var backingPath: String { image?.url.path ?? record.externalRootPath }

    static func prepare(_ config: CustomDirConfig,
                        store: ContainerMountStore = .shared,
                        home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        configs: @escaping @Sendable () -> [CustomDirConfig] = { CustomDirConfig.loadSavedConfigs() },
                        mountedUUID: @escaping @Sendable (URL) -> String? = {
                            DiskUtility.isMountPoint($0) ? DiskUtility.mountedVolumeUUID(at: $0) : nil
                        }) throws -> Self {
        guard config.isVolumeCarrier, configs().contains(config),
              config.localPath == config.localURL.path,
              config.localPath.hasPrefix(home.standardizedFileURL.path + "/"),
              !CustomDirValidator.containsSymbolicLinkInLocalPath(config.localURL, homeURL: home, fileManager: .default),
              let record = try store.recordsStrict().first(where: { $0.mountPointPath == config.localPath }),
              record.dataDirType == DataDirType.custom.rawValue, record.bundleIdentifier == nil,
              mountedUUID(config.localURL)?.caseInsensitiveCompare(record.volumeUUID) == .orderedSame,
              let marker = OrphanedVolumeAdoption.readMarker(at: config.localURL),
              marker.volumeUUID.caseInsensitiveCompare(record.volumeUUID) == .orderedSame,
              marker.mountPointPath == record.mountPointPath, marker.dataDirType == record.dataDirType,
              marker.appName == record.appName else { throw ExternalDisposalError.unsafeTarget }

        var image: ExternalTrashTarget?
        if record.effectiveBackingEngine == .sparseBundle {
            guard let url = resolvedImage(record),
                  url.deletingLastPathComponent().lastPathComponent == SparseBundleBackend.imagesDirectoryName else {
                throw ExternalDisposalError.unsafeTarget
            }
            image = try ExternalTrashTarget.capture(url, under: url.deletingLastPathComponent())
        }
        let plan = Self(record: record, config: config, store: store, configs: configs, mountedUUID: mountedUUID, home: home,
                        parent: try DataPathIdentity.capture(config.localURL.deletingLastPathComponent()), image: image)
        try plan.validateLedger()
        return plan
    }

    func execute() async throws {
        let lock = OperationLock(fileURL: store.fileURLForDeletionAuthorization.deletingLastPathComponent()
            .appendingPathComponent("operation.lock"))
        guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else {
            throw lock.diagnosticFailure(scope: .global)
        }
        defer { lock.release() }
        try Task.checkCancellation()
        try validateForRelease()
        if let image {
            try await SparseBundleBackend(store: store).requireAttachedVolume(record, at: image.url)
        }
        try await ContainerVolumeMigrator(store: store).deleteLeftoverVolume(record: record, customDirectory: self)
    }

    func validateMounted(at url: URL?) throws {
        guard url?.path == record.mountPointPath,
              mountedUUID(config.localURL)?.caseInsensitiveCompare(record.volumeUUID) == .orderedSame else {
            throw ExternalDisposalError.unsafeTarget
        }
        try validateForRelease()
    }

    func validateForRelease() throws {
        try Task.checkCancellation()
        guard configs().contains(config), isOriginalMountParent else {
            throw ExternalDisposalError.unsafeTarget
        }
        if let image {
            guard Self.resolvedImage(record)?.path == image.url.path else { throw ExternalDisposalError.unsafeTarget }
            try image.validate()
        }
        try validateLedger()
    }

    var isOriginalMountParent: Bool {
        !CustomDirValidator.containsSymbolicLinkInLocalPath(config.localURL, homeURL: home, fileManager: .default)
            && (try? DataPathIdentity.capture(config.localURL.deletingLastPathComponent())) == parent
    }

    private func validateLedger() throws {
        let snapshot = try store.recordsForInspection()
        if let error = snapshot.validationError { throw error }
        guard snapshot.mounts.contains(record), !LeftoverDataVolumeService.hasPendingOperation(
            for: record, transfers: snapshot.transfers, cleanups: snapshot.cleanups,
            preservedMaterials: snapshot.preservedMaterials
        ) else { throw DataOperationSafety.Failure.conflict(record.mountPointPath) }
    }

    private static func resolvedImage(_ record: ContainerMountRecord) -> URL? {
        SparseBundleBackend.resolveLocalImageURL(imagePath: record.imagePath,
                                                backingVolumeUUID: record.backingVolumeUUID,
                                                imageRelativePath: record.imageRelativePath)
    }
}
