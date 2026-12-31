//
//  SparseBundleBackend.swift
//  AppPorts
//
//  Native APFS `.sparsebundle` engine: standalone (optionally AES-256 encrypted)
//  images and shared pools that hold several independent APFS subvolumes.
//

import Darwin
import Foundation

/// Ledger and rollover decisions for shared pools. Serialized so two concurrent
/// provisions can never pick the same pool or collide on `AppPortsPool-N`.
actor SparseBundlePoolCoordinator {
    enum Selection: Sendable {
        case existing(BackingPoolRecord)
        case create(index: Int, imageURL: URL)
    }

    private let store: ContainerMountStore

    init(store: ContainerMountStore) {
        self.store = store
    }

    func resolvePool(imagesDirectory: URL,
                     backingVolumeUUID: String?,
                     dataBytes: Int64,
                     policy: PoolPolicy) throws -> Selection {
        let pools = try store.pools()
        let directory = SparseBundleBackend.resolvedPath(imagesDirectory)
        let reusable = pools.filter { pool in
            guard pool.canAccept(additionalBytes: dataBytes, policy: policy) else { return false }
            let requestedUUID = backingVolumeUUID.flatMap { $0.isEmpty ? nil : $0 }
            let poolUUID = pool.backingVolumeUUID.flatMap { $0.isEmpty ? nil : $0 }
            if let requestedUUID, let poolUUID {
                return poolUUID.caseInsensitiveCompare(requestedUUID) == .orderedSame
            }
            if requestedUUID != nil || poolUUID != nil {
                return false
            }
            let poolDirectory = SparseBundleBackend.resolvedPath(URL(fileURLWithPath: pool.imagePath).deletingLastPathComponent())
            return poolDirectory == directory
        }
        if let chosen = reusable.min(by: { $0.poolIndex < $1.poolIndex }) { return .existing(chosen) }
        let nextIndex = (pools.map(\.poolIndex).max() ?? 0) + 1
        return .create(index: nextIndex,
                       imageURL: imagesDirectory.appendingPathComponent(
                        "\(SparseBundleBackend.poolNamePrefix)\(nextIndex).\(SparseBundleBackend.bundleExtension)",
                        isDirectory: true))
    }

    func createPoolRecord(index: Int,
                          imageURL: URL,
                          imageRelativePath: String?,
                          backingVolumeUUID: String?,
                          networkShareURL: String? = nil,
                          containerUUID: String?) throws -> BackingPoolRecord {
        let record = BackingPoolRecord(poolIndex: index,
                                       imagePath: imageURL.path,
                                       imageRelativePath: imageRelativePath,
                                       backingVolumeUUID: backingVolumeUUID?.uppercased(),
                                       networkShareURL: networkShareURL,
                                       containerUUID: containerUUID,
                                       volumeUUIDs: [],
                                       estimatedLogicalBytes: 0,
                                       healthState: .clean)
        try store.upsertPool(record)
        return record
    }

    @discardableResult
    func register(volumeUUID: String,
                  logicalBytes: Int64,
                  containerUUID: String? = nil,
                  in poolID: UUID) throws -> BackingPoolRecord {
        guard var pool = try store.pool(id: poolID) else {
            throw BackingVolumeError.commandFailed("Shared pool ledger entry is missing.")
        }
        let upper = volumeUUID.uppercased()
        var changed = false
        if pool.containerUUID == nil, let containerUUID, !containerUUID.isEmpty {
            pool.containerUUID = containerUUID
            changed = true
        }
        if !pool.volumeUUIDs.contains(upper) {
            pool.volumeUUIDs.append(upper)
            pool.estimatedLogicalBytes += max(0, logicalBytes)
            changed = true
        }
        if changed {
            try store.upsertPool(pool)
        }
        return pool
    }

    @discardableResult
    func remove(volumeUUID: String, from poolID: UUID, logicalBytes: Int64? = nil) throws -> BackingPoolRecord? {
        guard var pool = try store.pool(id: poolID) else { return nil }
        let upper = volumeUUID.uppercased()
        guard pool.volumeUUIDs.contains(upper) else { return pool }
        // The journal requires every recorded pooled volume to stay inside its
        // pool's membership. A record that still names this volume keeps the
        // ledger untouched; release leaves the pool pending until it is retired.
        if try store.recordsStrict().contains(where: {
            $0.poolID == poolID && $0.volumeUUID.caseInsensitiveCompare(volumeUUID) == .orderedSame
        }) {
            return pool
        }
        pool.volumeUUIDs.removeAll { $0 == upper }
        if pool.volumeUUIDs.isEmpty {
            // An empty pool owns no logical bytes; a partial estimate would
            // keep a stale pool looking full if its ledger survived.
            pool.estimatedLogicalBytes = 0
        } else if let logicalBytes, logicalBytes > 0 {
            pool.estimatedLogicalBytes = max(0, pool.estimatedLogicalBytes - logicalBytes)
        }
        try store.upsertPool(pool)
        return pool
    }

    /// Drop a ledger entry only after its image is provably gone and no mount
    /// record still references it.
    func removePoolIfEmpty(poolID: UUID) throws -> Bool {
        guard let pool = try store.pool(id: poolID),
              pool.volumeUUIDs.isEmpty,
              try !store.recordsStrict().contains(where: { $0.poolID == poolID }) else { return false }
        try store.removePool(id: poolID)
        return true
    }
}

struct SparseBundleBackend: BackingVolumeEngine {
    static let imagesDirectoryName = "AppPorts Volumes"
    static let poolNamePrefix = "AppPortsPool-"
    static let standaloneNamePrefix = "AppPorts-"
    static let bundleExtension = "sparsebundle"

    let kind: BackingEngineKind = .sparseBundle

    private let disk: DiskUtility
    private let runner: any ShellCommandRunning
    private let commands: SparseBundleCommandSet
    private let coordinator: SparseBundlePoolCoordinator
    private let store: ContainerMountStore
    private let commandTimeout: TimeInterval
    private let reconnectNetworkShare: @Sendable (URL) async throws -> URL?

    init(store: ContainerMountStore = .shared,
         disk: DiskUtility = DiskUtility(),
         runner: any ShellCommandRunning = ProcessCommandRunner(),
         bandSizeSectors: Int = PoolPolicy.defaultBandSizeSectors,
         commandTimeout: TimeInterval = 600,
         reconnectNetworkShare: @escaping @Sendable (URL) async throws -> URL? = { try await SparseBundleBackend.defaultReconnectNetworkShare($0) }) {
        self.disk = disk
        self.runner = runner
        self.commands = SparseBundleCommandSet(bandSizeSectors: bandSizeSectors)
        self.coordinator = SparseBundlePoolCoordinator(store: store)
        self.store = store
        self.commandTimeout = commandTimeout
        self.reconnectNetworkShare = reconnectNetworkShare
    }

    static func defaultReconnectNetworkShare(_ remote: URL) async throws -> URL? {
        if let mounted = AppLibraryImageRecovery.mountedShare(for: remote) { return mounted }
        try await AppLibraryImageRecovery.connectShare(remote)
        return AppLibraryImageRecovery.mountedShare(for: remote)
    }

    static func captureNetworkShare(for imageURL: URL) -> (shareURL: String, relativePath: String)? {
        guard let values = try? imageURL.resourceValues(forKeys: [.volumeURLKey, .volumeURLForRemountingKey]),
              let root = values.volume,
              let remote = values.volumeURLForRemounting,
              let sanitized = AppLibraryImageRecovery.sanitizedShareURL(remote),
              let relative = AppLibraryImageRecovery.relativeImagePath(image: imageURL, root: root) else {
            return nil
        }
        return (sanitized.absoluteString, relative)
    }

    // MARK: - Provisioning

    func provision(_ request: BackingProvisionRequest) async throws -> ProvisionedBackingVolume {
        guard request.strategy.engineKind == .sparseBundle else {
            throw BackingVolumeError.unsupportedStrategy(request.strategy)
        }
        let destination = request.destination.standardizedFileURL
        let images = destination.appendingPathComponent(Self.imagesDirectoryName, isDirectory: true)
        try Self.ensurePlainDirectory(at: images)
        if request.strategy.usesSharedPool {
            return try await provisionPoolSubvolume(request, imagesDirectory: images)
        }
        return try await provisionStandalone(request, imagesDirectory: images)
    }

    private func provisionStandalone(_ request: BackingProvisionRequest,
                                     imagesDirectory: URL) async throws -> ProvisionedBackingVolume {
        let encrypted = request.strategy.isEncrypted
        if encrypted, request.passphrase?.isEmpty != false {
            throw BackingVolumeError.passphraseRequired(volumeUUID: request.volumeName)
        }
        let shortID = String(request.operationID.uuidString.prefix(8))
        let imageURL = imagesDirectory.appendingPathComponent(
            "\(Self.standaloneNamePrefix)\(Self.sanitize(request.volumeName))-\(shortID).\(Self.bundleExtension)",
            isDirectory: true)
        guard !FileManager.default.fileExists(atPath: imageURL.path) else {
            throw BackingVolumeError.commandFailed("A sparsebundle image already exists at this location.")
        }
        let created = try await runHdiutil(
            commands.createArguments(sizeGiB: Self.capacityGiB(for: request),
                                     volumeName: request.volumeName,
                                     imagePath: imageURL.path,
                                     encrypted: encrypted),
            passphrase: encrypted ? request.passphrase : nil)
        guard created.status == 0, !created.timedOut else {
            try? FileManager.default.removeItem(at: imageURL)
            throw BackingVolumeError.commandFailed(created.combinedText)
        }
        do { try requireBandSize(at: imageURL) }
        catch { try? FileManager.default.removeItem(at: imageURL); throw error }

        let entities = try await attachImage(imageURL, volumeUUID: request.volumeName,
                                             encrypted: encrypted, passphrase: request.passphrase)
        let wholeDisk = SparseBundleCommandSet.deviceIdentifier(entities.first?["dev-entry"])
        do {
            let attached = try await resolveVolume(volumeUUID: nil, entities: entities, wasAlreadyAttached: false)
            // The container UUID, not the transient device reference, is what a
            // later rollback can prove the volume belongs to after a reboot.
            var containerUUID: String?
            if let reference = attached.containerReference, !reference.isEmpty {
                containerUUID = try? await disk.apfsCreationContainerUUID(reference)
            }
            await detachQuietly(wholeDisk)
            let shareLocation = Self.captureNetworkShare(for: imageURL)
            let persistedBackingUUID = shareLocation == nil ? request.backingVolumeUUID?.uppercased() : nil
            return ProvisionedBackingVolume(
                engine: .sparseBundle,
                strategy: request.strategy,
                volumeUUID: attached.volumeUUID,
                volumeName: request.volumeName,
                containerUUID: containerUUID,
                imagePath: imageURL.path,
                imageRelativePath: shareLocation?.relativePath ?? Self.storageRelativePath(for: imageURL,
                                                                                          fallbackDestination: request.destination),
                backingVolumeUUID: persistedBackingUUID,
                networkShareURL: shareLocation?.shareURL,
                poolID: nil,
                isEncrypted: encrypted)
        } catch {
            await detachQuietly(wholeDisk)
            throw error
        }
    }

    private func provisionPoolSubvolume(_ request: BackingProvisionRequest,
                                        imagesDirectory: URL) async throws -> ProvisionedBackingVolume {
        let selection = try await coordinator.resolvePool(imagesDirectory: imagesDirectory,
                                                          backingVolumeUUID: request.backingVolumeUUID,
                                                          dataBytes: request.dataBytes,
                                                          policy: request.poolPolicy)
        let pool: BackingPoolRecord
        switch selection {
        case .existing(let existing):
            pool = existing
        case .create(let index, let imageURL):
            guard !FileManager.default.fileExists(atPath: imageURL.path) else {
                throw BackingVolumeError.commandFailed("A sparsebundle image already exists at this location.")
            }
            let created = try await runHdiutil(
                commands.createArguments(sizeGiB: Self.capacityGiB(for: request),
                                         volumeName: "\(Self.poolNamePrefix)\(index)",
                                         imagePath: imageURL.path,
                                         encrypted: false),
                passphrase: nil)
            guard created.status == 0, !created.timedOut else {
                try? FileManager.default.removeItem(at: imageURL)
                throw BackingVolumeError.commandFailed(created.combinedText)
            }
            do { try requireBandSize(at: imageURL) }
            catch { try? FileManager.default.removeItem(at: imageURL); throw error }
            let shareLocation = Self.captureNetworkShare(for: imageURL)
            let persistedBackingUUID = shareLocation == nil ? request.backingVolumeUUID : nil
            pool = try await coordinator.createPoolRecord(
                index: index,
                imageURL: imageURL,
                imageRelativePath: shareLocation?.relativePath ?? Self.storageRelativePath(for: imageURL,
                                                                                          fallbackDestination: request.destination),
                backingVolumeUUID: persistedBackingUUID,
                networkShareURL: shareLocation?.shareURL,
                containerUUID: nil)
        }

        let imageURL: URL
        if let shareURLString = pool.networkShareURL,
           let remote = URL(string: shareURLString),
           let relative = pool.imageRelativePath, !relative.isEmpty,
           let mountedShare = AppLibraryImageRecovery.mountedShare(for: remote) {
            imageURL = mountedShare.appendingPathComponent(relative).standardizedFileURL
        } else {
            imageURL = Self.resolveLocalImageURL(
                imagePath: pool.imagePath,
                backingVolumeUUID: pool.backingVolumeUUID,
                imageRelativePath: pool.imageRelativePath
            ) ?? URL(fileURLWithPath: pool.imagePath)
        }
        let wasAttached = (try await attachedEntities(for: imageURL)) != nil
        let entities = try await attachImage(imageURL, encrypted: false, passphrase: nil)
        do {
            let container = try await containerReference(in: entities)
            let device = try await addSubvolume(inContainer: container, name: request.volumeName)
            let info = try await disk.volumeInfo(for: device)
            guard let uuid = info.volumeUUID, !uuid.isEmpty else {
                throw BackingVolumeError.commandFailed("Pool subvolume did not report a Volume UUID.")
            }
            let containerUUID = try? await disk.apfsCreationContainerUUID(container)
            let updated = try await coordinator.register(
                volumeUUID: uuid,
                logicalBytes: request.dataBytes,
                containerUUID: containerUUID,
                in: pool.id
            )
            if !wasAttached {
                try? await detachEntities(entities)
            }
            return ProvisionedBackingVolume(
                engine: .sparseBundle,
                strategy: .sharedPoolSparseBundle,
                volumeUUID: uuid,
                volumeName: request.volumeName,
                containerUUID: containerUUID ?? updated.containerUUID,
                imagePath: imageURL.path,
                imageRelativePath: updated.imageRelativePath,
                backingVolumeUUID: updated.networkShareURL == nil ? (updated.backingVolumeUUID ?? request.backingVolumeUUID?.uppercased()) : nil,
                networkShareURL: updated.networkShareURL,
                poolID: updated.id,
                isEncrypted: false)
        } catch {
            if !wasAttached {
                try? await detachEntities(entities)
            }
            throw error
        }
    }

    // MARK: - Attach / verify

    func attach(_ volume: ProvisionedBackingVolume, passphrase: String?) async throws -> AttachedBackingVolume {
        let imageURL = try await resolveImageURLForAttach(volume)
        persistRelocatedImagePathIfNeeded(imageURL, for: volume)
        if volume.isEncrypted, passphrase?.isEmpty != false {
            throw BackingVolumeError.passphraseRequired(volumeUUID: volume.volumeUUID)
        }
        if let entities = try await attachedEntities(for: imageURL) {
            return try await resolveVolume(volumeUUID: volume.volumeUUID, entities: entities, wasAlreadyAttached: true)
        }
        let entities = try await attachImage(imageURL, volumeUUID: volume.volumeUUID,
                                             encrypted: volume.isEncrypted, passphrase: passphrase)
        return try await resolveVolume(volumeUUID: volume.volumeUUID, entities: entities, wasAlreadyAttached: false)
    }

    /// Resolves the on-disk `.sparsebundle` URL, actively reconnecting a recorded
    /// SMB share via NetFS when the share is currently disconnected.
    private func resolveImageURLForAttach(_ volume: ProvisionedBackingVolume) async throws -> URL {
        if let address = volume.networkShareURL, !address.isEmpty {
            if let remote = URL(string: address),
               AppLibraryImageRecovery.sanitizedShareURL(remote)?.absoluteString == address,
               let relative = volume.imageRelativePath,
               AppLibraryImageRecovery.validRelativePath(relative) {
                if let mountedShare = AppLibraryImageRecovery.mountedShare(for: remote) {
                    let candidate = mountedShare.appendingPathComponent(relative).standardizedFileURL
                    if Self.isBundleDirectory(candidate) { return candidate }
                }
                if let imagePath = volume.imagePath, !imagePath.isEmpty {
                    let direct = URL(fileURLWithPath: imagePath)
                    if Self.isBundleDirectory(direct) { return direct }
                }
                if let root = try await reconnectNetworkShare(remote) {
                    let candidate = root.appendingPathComponent(relative)
                    if Self.isBundleDirectory(candidate) {
                        AppLogger.shared.logContext("已通过 NetFS 重连网络共享并定位数据映像",
                            details: [("share", address), ("image", candidate.path)])
                        return candidate
                    }
                }
            } else if let imagePath = volume.imagePath, !imagePath.isEmpty {
                let direct = URL(fileURLWithPath: imagePath)
                if Self.isBundleDirectory(direct) { return direct }
            }
        } else if volume.backingVolumeUUID?.isEmpty != false {
            if let imagePath = volume.imagePath, !imagePath.isEmpty {
                let direct = URL(fileURLWithPath: imagePath)
                if Self.isBundleDirectory(direct) { return direct }
            }
        } else if let resolved = Self.resolveLocalImageURL(imagePath: volume.imagePath,
                                                           backingVolumeUUID: volume.backingVolumeUUID,
                                                           imageRelativePath: volume.imageRelativePath) {
            return resolved
        }
        return try requireImageURL(volume)
    }

    /// Finder renames `/Volumes/USB` to `/Volumes/USB 1` on collision. Writing the
    /// resolved path back keeps compaction, ejection and Finder notifications
    /// pointed at the image that was actually opened.
    private func persistRelocatedImagePathIfNeeded(_ imageURL: URL, for volume: ProvisionedBackingVolume) {
        let newPath = imageURL.standardizedFileURL.path
        if let current = volume.imagePath,
           URL(fileURLWithPath: current).standardizedFileURL.path == newPath { return }
        try? store.updateImagePath(newPath, forVolumeUUID: volume.volumeUUID)
        guard let poolID = volume.poolID else { return }
        try? store.updatePoolImagePath(newPath, forPoolID: poolID)
        for sibling in (try? store.recordsStrict()) ?? [] where sibling.poolID == poolID
            && sibling.volumeUUID.caseInsensitiveCompare(volume.volumeUUID) != .orderedSame {
            try? store.updateImagePath(newPath, forVolumeUUID: sibling.volumeUUID)
        }
    }

    func verifyBeforeMount(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
        if FileManager.default.isExecutableFile(atPath: SparseBundleCommandSet.fsckAPFSPath) {
            func check(live: Bool) async throws -> ShellCommandResult {
                let result = try await runner.run(executable: SparseBundleCommandSet.fsckAPFSPath,
                                                  arguments: SparseBundleCommandSet.readOnlyFsckArguments(device: device, live: live),
                                                  timeout: commandTimeout)
                if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
                return result
            }
            var result = try await check(live: false)
            // fsck_apfs refuses a container with any writable mount, so that failure says nothing
            // about the image. Only an actually mounted volume permits the live check instead.
            if result.status != 0, !result.timedOut,
               let entities = try await attachedEntities(for: try requireImageURL(volume)),
               try await mountedSubvolume(in: entities) != nil {
                result = try await check(live: true)
            }
            return APFSSubvolumeBackend.healthReport(toolUsed: "fsck_apfs", result: result)
        }
        let result = try await runner.run(executable: SparseBundleCommandSet.diskutilPath,
                                          arguments: SparseBundleCommandSet.verifyVolumeArguments(device: device),
                                          timeout: commandTimeout)
        if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
        return APFSSubvolumeBackend.healthReport(toolUsed: "diskutil verifyVolume", result: result)
    }

    /// Foreground only. The background remount agent never calls this.
    func repair(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
        let result = try await runner.run(executable: SparseBundleCommandSet.diskutilPath,
                                          arguments: SparseBundleCommandSet.repairVolumeArguments(device: device),
                                          timeout: commandTimeout)
        if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
        return APFSSubvolumeBackend.healthReport(toolUsed: "diskutil repairVolume", result: result)
    }

    // MARK: - Mount lifecycle

    func mount(_ volume: ProvisionedBackingVolume, at mountPoint: URL, requireOwnership: Bool) async throws {
        let info = try await disk.volumeInfo(for: volume.volumeUUID)
        if let current = info.mountPoint, !current.isEmpty, !DiskUtility.pathsMatch(current, mountPoint.path) {
            throw BackingVolumeError.foreignMountDetected(volumeUUID: volume.volumeUUID, mountPoint: current)
        }
        try await disk.mount(volume: volume.volumeUUID, at: mountPoint, requireOwnership: requireOwnership)
    }

    func unmount(at mountPoint: URL, force: Bool) async throws {
        try await disk.unmount(mountPoint: mountPoint, force: force)
    }

    func detach(_ volume: ProvisionedBackingVolume, force: Bool) async throws {
        let imageURL = try requireImageURL(volume)
        guard let entities = try await attachedEntities(for: imageURL) else { return }
        guard let wholeDisk = SparseBundleCommandSet.deviceIdentifier(entities.first?["dev-entry"]) else {
            throw BackingVolumeError.commandFailed("Attached image did not report a whole-disk device.")
        }
        let result = try await runHdiutil(commands.detachArguments(device: wholeDisk, force: force), passphrase: nil)
        guard result.status == 0, !result.timedOut else {
            throw BackingVolumeError.commandFailed(result.combinedText)
        }
    }

    // MARK: - Release

    func release(_ volume: ProvisionedBackingVolume,
                 requireUnmounted: Bool,
                 evidence: DiskUtility.DeletionAuthorizationEvidence?,
                 beforeRelease: @escaping @Sendable () throws -> Void) async throws {
        let imageURL = try requireImageURL(volume)
        guard let poolID = volume.poolID else {
            // Standalone sparsebundle deletion uses no administrator fallback, so `evidence` is unused.
            _ = evidence
            if let entities = try await attachedEntities(for: imageURL) {
                guard !entities.isEmpty else {
                    throw BackingVolumeError.commandFailed("Attached sparsebundle reported no system entities.")
                }
                try await requireNoMountedSubvolume(in: entities)
                try beforeRelease()
                // An attached image must never dead-end a cleanup or a rollback on
                // `imageStillAttached`: nothing is mounted inside it, so a plain
                // detach is safe and keeps the authorization barrier intact.
                try await detachEntities(entities)
            } else {
                try beforeRelease()
            }
            try Self.removeBundle(at: imageURL)
            BackingEngineRuntimeDefaults.shared.makePassphraseProvider()?
                .removePassphrase(forVolumeUUID: volume.volumeUUID)
            return
        }
        let wasAttached = try await attachedEntities(for: imageURL) != nil
        let entities = try await attachImage(imageURL, encrypted: false, passphrase: nil)
        do {
            let info = try await disk.volumeInfo(for: volume.volumeUUID)
            guard info.volumeUUID?.caseInsensitiveCompare(volume.volumeUUID) == .orderedSame else {
                throw BackingVolumeError.commandFailed("Pool subvolume identity does not match the record.")
            }
            if requireUnmounted, let mountPoint = info.mountPoint, !mountPoint.isEmpty {
                throw BackingVolumeError.foreignMountDetected(volumeUUID: volume.volumeUUID, mountPoint: mountPoint)
            }
            let recordLogicalBytes = (try? store.recordsStrict()
                .first(where: { $0.volumeUUID.caseInsensitiveCompare(volume.volumeUUID) == .orderedSame })?
                .lastKnownLogicalUsedBytes) ?? nil
            try beforeRelease()
            let result = try await runner.run(executable: SparseBundleCommandSet.diskutilPath,
                                              arguments: SparseBundleCommandSet.deleteVolumeArguments(device: info.deviceIdentifier),
                                              timeout: commandTimeout)
            if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
            guard result.status == 0, !result.timedOut else {
                throw BackingVolumeError.commandFailed(result.combinedText)
            }
            let updatedPool = try await coordinator.remove(volumeUUID: volume.volumeUUID,
                                                           from: poolID,
                                                           logicalBytes: recordLogicalBytes)
            let hasRemainingRecords = try store.recordsStrict().contains(where: { $0.poolID == poolID })
            if updatedPool?.volumeUUIDs.isEmpty == true, !hasRemainingRecords {
                try await removeEmptyPoolBundle(at: imageURL, poolID: poolID)
                return
            }
            if !wasAttached { try? await detachEntities(entities) }
        } catch {
            if !wasAttached { try? await detachEntities(entities) }
            throw error
        }
    }

    enum PoolRetirementTarget: Equatable, Sendable {
        case bundle(URL)
        case hostOnlineBundleMissing
        case hostOffline
    }

    static func resolveRetirementTarget(
        imagePath: String,
        backingVolumeUUID: String?,
        imageRelativePath: String?,
        networkShareURL: String?,
        mountedVolumes: [URL]? = nil,
        volumeUUID: (URL) -> String? = { DiskUtility.mountedVolumeUUID(at: $0) },
        mountedShare: (URL) -> URL? = { AppLibraryImageRecovery.mountedShare(for: $0) }
    ) -> PoolRetirementTarget {
        // 1. Network share (SMB): resolve via the currently mounted share root.
        if let shareAddress = networkShareURL, !shareAddress.isEmpty,
           let remote = URL(string: shareAddress) {
            if let shareRoot = mountedShare(remote) {
                if let relative = imageRelativePath, AppLibraryImageRecovery.validRelativePath(relative) {
                    let candidate = shareRoot.appendingPathComponent(relative)
                    if isBundleDirectory(candidate) { return .bundle(candidate) }
                    return .hostOnlineBundleMissing
                }
                let direct = URL(fileURLWithPath: imagePath)
                if DiskEjectionController.path(direct.path, isWithin: shareRoot.path),
                   isBundleDirectory(direct) {
                    return .bundle(direct)
                }
                return .hostOnlineBundleMissing
            }
            return .hostOffline
        }
        // 2. Local physical volume with recorded backingVolumeUUID: resolve by UUID only.
        if let uuid = backingVolumeUUID, !uuid.isEmpty {
            if let resolved = resolveLocalImageURL(
                imagePath: imagePath,
                backingVolumeUUID: uuid,
                imageRelativePath: imageRelativePath,
                mountedVolumes: mountedVolumes,
                volumeUUID: volumeUUID
            ) {
                return .bundle(resolved)
            }
            let volumes = mountedVolumes ?? FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: [.volumeUUIDStringKey], options: []) ?? []
            let matches = volumes.filter { volumeUUID($0)?.caseInsensitiveCompare(uuid) == .orderedSame }
            if matches.count == 1 {
                return .hostOnlineBundleMissing
            }
            let direct = URL(fileURLWithPath: imagePath)
            if !direct.path.hasPrefix("/Volumes/"),
               volumeUUID(direct.deletingLastPathComponent())?.caseInsensitiveCompare(uuid) == .orderedSame {
                return .hostOnlineBundleMissing
            }
            return .hostOffline
        }
        // 3. Legacy/local pool without backingVolumeUUID or networkShareURL: inspect recorded path.
        let direct = URL(fileURLWithPath: imagePath)
        if isBundleDirectory(direct) {
            return .bundle(direct)
        }
        if let volumeRoot = ExternalDriveRegistry.externalVolumeRoot(from: direct.path) {
            guard DiskUtility.isMountPoint(URL(fileURLWithPath: volumeRoot)) else {
                return .hostOffline
            }
        }
        return .hostOnlineBundleMissing
    }

    /// Retires an empty shared pool image and ledger entry after its last mount
    /// record has already been removed (for example after leftover deletion).
    func retireEmptyPoolIfNeeded(poolID: UUID, volume: ProvisionedBackingVolume) async throws {
        guard let pool = try store.pool(id: poolID),
              pool.volumeUUIDs.isEmpty,
              try !store.recordsStrict().contains(where: { $0.poolID == poolID }) else { return }
        switch Self.resolveRetirementTarget(
            imagePath: pool.imagePath,
            backingVolumeUUID: pool.backingVolumeUUID ?? volume.backingVolumeUUID,
            imageRelativePath: pool.imageRelativePath ?? volume.imageRelativePath,
            networkShareURL: volume.networkShareURL
        ) {
        case .bundle(let imageURL):
            try await removeEmptyPoolBundle(at: imageURL, poolID: poolID)
        case .hostOnlineBundleMissing:
            _ = try await coordinator.removePoolIfEmpty(poolID: poolID)
        case .hostOffline:
            // Backing volume or network share is currently offline (or ambiguous): never fall back
            // to a raw `/Volumes/...` path that could belong to another disk, and keep the empty
            // pool ledger entry so cleanup finishes once the real backing volume reconnects.
            return
        }
    }

    private func removeEmptyPoolBundle(at imageURL: URL, poolID: UUID) async throws {
        // The last subvolume is gone and nothing references the pool:
        // the empty image is dead weight on an external disk.
        if let remaining = try await attachedEntities(for: imageURL) {
            try await requireNoMountedSubvolume(in: remaining)
            try await detachEntities(remaining)
        }
        try Self.removeBundle(at: imageURL)
        _ = try? await coordinator.removePoolIfEmpty(poolID: poolID)
        AppLogger.shared.logContext("已清理空共享稀疏映像池",
            details: [("image", imageURL.path), ("pool_id", poolID.uuidString)])
    }

    /// Attaches a shared pool image without requiring `volumeUUID` to still exist,
    /// then confirms whether that subvolume has been removed.
    func verifySubvolumeAbsent(inPoolImage imageURL: URL,
                               volumeUUID: String,
                               expectedContainerUUID: String?) async throws -> Bool {
        guard Self.isBundleDirectory(imageURL) else { return true }
        let wasAttached = try await attachedEntities(for: imageURL) != nil
        let entities = try await attachImage(imageURL, encrypted: false, passphrase: nil)
        do {
            var present = false
            for entity in entities where SparseBundleCommandSet.isAPFSVolume(entity) {
                guard let device = SparseBundleCommandSet.deviceIdentifier(entity["dev-entry"]) else { continue }
                let info = try await disk.volumeInfo(for: device)
                if let uuid = info.volumeUUID, uuid.caseInsensitiveCompare(volumeUUID) == .orderedSame {
                    present = true
                    break
                }
            }
            if !present, let expectedContainerUUID, !expectedContainerUUID.isEmpty {
                present = try await disk.apfsVolumeIsPresent(volumeUUID, inContainer: expectedContainerUUID)
            }
            if !wasAttached { try? await detachEntities(entities) }
            return !present
        } catch {
            if !wasAttached { try? await detachEntities(entities) }
            throw error
        }
    }

    // MARK: - Space reclamation

    func evaluateCompactNeed(_ volume: ProvisionedBackingVolume, logicalUsedBytes: Int64) async throws -> CompactEvaluation {
        let imageURL = try requireImageURL(volume)
        return CompactEvaluation(logicalUsedBytes: logicalUsedBytes,
                                 bandsPhysicalBytes: SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL))
    }

    func reclaim(_ volume: ProvisionedBackingVolume,
                 passphrase: String?,
                 progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> BackingReclaimReport {
        let imageURL = try requireImageURL(volume)
        if try await attachedEntities(for: imageURL) != nil {
            throw BackingVolumeError.imageStillAttached(imageURL.path)
        }
        if volume.isEncrypted, passphrase?.isEmpty != false {
            throw BackingVolumeError.passphraseRequired(volumeUUID: volume.volumeUUID)
        }
        let before = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL)
        progress?(before, before)
        let monitor = CompactProgressMonitor(bundleURL: imageURL,
                                             total: before,
                                             progress: progress)
        monitor.start()
        defer { monitor.stop() }
        let result = try await runHdiutil(
            commands.compactArguments(imagePath: imageURL.path, encrypted: volume.isEncrypted),
            passphrase: volume.isEncrypted ? passphrase : nil)
        guard result.status == 0, !result.timedOut else {
            if volume.isEncrypted, !result.timedOut, Self.isAuthenticationFailure(result.combinedText) {
                throw BackingVolumeError.passphraseRequired(volumeUUID: volume.volumeUUID)
            }
            throw BackingVolumeError.commandFailed(result.combinedText)
        }
        let after = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL)
        progress?(after, before)
        return BackingReclaimReport(imagePath: imageURL.path, beforeBytes: before, afterBytes: after)
    }

    // MARK: - Virtual capacity growth

    /// Grows the image's virtual capacity. `hdiutil resize` is one-way, so a
    /// smaller target is refused rather than silently ignored.
    func resize(_ volume: ProvisionedBackingVolume,
                newCapacityGiB: Int,
                passphrase: String?) async throws -> BackingResizeReport {
        let imageURL = try requireImageURL(volume)
        if try await attachedEntities(for: imageURL) != nil {
            throw BackingVolumeError.imageStillAttached(imageURL.path)
        }
        let before = SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: imageURL) ?? 0
        let targetBytes = Int64(max(1, newCapacityGiB)) * 1_073_741_824
        guard targetBytes > before else {
            throw BackingVolumeError.commandFailed("New sparsebundle capacity must exceed the current virtual capacity.")
        }
        if volume.isEncrypted, passphrase?.isEmpty != false {
            throw BackingVolumeError.passphraseRequired(volumeUUID: volume.volumeUUID)
        }
        let result = try await runHdiutil(
            commands.resizeArguments(imagePath: imageURL.path, newCapacityGiB: newCapacityGiB, encrypted: volume.isEncrypted),
            passphrase: volume.isEncrypted ? passphrase : nil)
        guard result.status == 0, !result.timedOut else {
            if volume.isEncrypted, !result.timedOut, Self.isAuthenticationFailure(result.combinedText) {
                throw BackingVolumeError.passphraseRequired(volumeUUID: volume.volumeUUID)
            }
            throw BackingVolumeError.commandFailed(result.combinedText)
        }
        let after = SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: imageURL) ?? targetBytes
        return BackingResizeReport(imagePath: imageURL.path, beforeCapacityBytes: before, afterCapacityBytes: after)
    }

    // MARK: - Helpers

    private func requireImageURL(_ volume: ProvisionedBackingVolume) throws -> URL {
        guard let imagePath = volume.imagePath, !imagePath.isEmpty else { throw BackingVolumeError.missingImagePath }
        if let address = volume.networkShareURL,
           let remote = URL(string: address),
           AppLibraryImageRecovery.sanitizedShareURL(remote)?.absoluteString == address,
           let relative = volume.imageRelativePath,
           AppLibraryImageRecovery.validRelativePath(relative),
           let mountedShare = AppLibraryImageRecovery.mountedShare(for: remote) {
            let candidate = mountedShare.appendingPathComponent(relative).standardizedFileURL
            if Self.isBundleDirectory(candidate) { return candidate }
        }
        if let imageURL = Self.resolveLocalImageURL(imagePath: imagePath,
                                                    backingVolumeUUID: volume.backingVolumeUUID,
                                                    imageRelativePath: volume.imageRelativePath) {
            return imageURL
        }
        // A stale `/Volumes/<name>` path may now belong to a different disk, so
        // it is never trusted directly. Paths outside `/Volumes` cannot be
        // shadowed by a renamed USB disk and stay usable for fixtures and
        // custom destinations.
        let direct = URL(fileURLWithPath: imagePath)
        if !imagePath.hasPrefix("/Volumes/"), Self.isBundleDirectory(direct) { return direct }
        throw BackingVolumeError.imageNotFound(imagePath)
    }

    /// Locates a local `.sparsebundle` by host-disk Volume UUID first, so a
    /// renamed `/Volumes/USB` -> `/Volumes/USB 1` resolves without ever trusting
    /// whatever now sits at the stale name.
    ///
    /// `nil` means "not resolvable": an ambiguous set of clone disks or a path
    /// owned by a different disk is never guessed.
    static func resolveLocalImageURL(
        imagePath: String?,
        backingVolumeUUID: String?,
        imageRelativePath: String?,
        mountedVolumes: [URL]? = nil,
        volumeUUID: (URL) -> String? = { DiskUtility.mountedVolumeUUID(at: $0) }
    ) -> URL? {
        let recordedPath = imagePath.flatMap { $0.isEmpty ? nil : $0 }
        guard let uuid = backingVolumeUUID, !uuid.isEmpty else {
            guard let recordedPath else { return nil }
            let direct = URL(fileURLWithPath: recordedPath)
            return isBundleDirectory(direct) ? direct : nil
        }
        let volumes = mountedVolumes ?? FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeUUIDStringKey], options: []) ?? []
        let matches = volumes.filter { volumeUUID($0)?.caseInsensitiveCompare(uuid) == .orderedSame }
        guard matches.count == 1 else { return nil }
        let root = matches[0]
        if let relative = imageRelativePath, AppLibraryImageRecovery.validRelativePath(relative) {
            let candidate = root.appendingPathComponent(relative)
            if isBundleDirectory(candidate) { return candidate }
        }
        // Pre-Build-146 records stored `imageRelativePath` relative to the
        // chosen destination folder. Recover the volume-root-relative tail
        // from the recorded `/Volumes/<name>/...` path instead.
        if let recordedPath,
           let legacyRelative = volumeRootRelativePath(fromVolumesPath: recordedPath) {
            let candidate = root.appendingPathComponent(legacyRelative)
            if isBundleDirectory(candidate) { return candidate }
        }
        // Fixture and test records may keep the image outside `/Volumes` while
        // still naming the disk identity; accept it only when that exact path
        // reports the recorded UUID.
        if let recordedPath {
            let direct = URL(fileURLWithPath: recordedPath)
            if isBundleDirectory(direct),
               volumeUUID(direct)?.caseInsensitiveCompare(uuid) == .orderedSame {
                return direct
            }
        }
        return nil
    }

    private static func volumeRootRelativePath(fromVolumesPath path: String) -> String? {
        let prefix = "/Volumes/"
        guard path.hasPrefix(prefix) else { return nil }
        let remainder = path.dropFirst(prefix.count)
        guard let separator = remainder.firstIndex(of: "/") else { return nil }
        let relative = String(remainder[remainder.index(after: separator)...])
        return AppLibraryImageRecovery.validRelativePath(relative) ? relative : nil
    }

    /// Volume-root-relative storage location, matching
    /// `AppLibraryImageRecovery.captureStorageLocation`, so a renamed host disk
    /// can rejoin `imageRelativePath` straight onto its new mount root.
    static func storageRelativePath(for imageURL: URL, fallbackDestination: URL) -> String? {
        // Only a real external volume root (Finder mounts disks under
        // `/Volumes`) can be re-joined after a rename. The internal data volume
        // and custom destination folders keep the recorded destination format.
        if let mountRoot = DiskUtility.mountedVolumePath(containing: imageURL),
           mountRoot.hasPrefix("/Volumes/") {
            let root = URL(fileURLWithPath: mountRoot, isDirectory: true)
            if let relative = relativePath(of: imageURL, under: root),
               AppLibraryImageRecovery.validRelativePath(relative) {
                return relative
            }
        }
        return relativePath(of: imageURL, under: fallbackDestination)
    }

    private func requireBandSize(at imageURL: URL) throws {
        let actual = SparseBundleCommandSet.readBandSizeBytes(bundleURL: imageURL)
        guard actual == commands.bandSizeBytes else {
            throw BackingVolumeError.bandSizeMismatch(expectedBytes: commands.bandSizeBytes, actualBytes: actual)
        }
    }

    private func runHdiutil(_ arguments: [String], passphrase: String?) async throws -> ShellCommandResult {
        let result: ShellCommandResult
        if let passphrase {
            result = try await runner.run(executable: SparseBundleCommandSet.hdiutilPath,
                                          arguments: arguments,
                                          standardInput: SparseBundleCommandSet.passphraseInput(passphrase),
                                          timeout: commandTimeout)
        } else {
            result = try await runner.run(executable: SparseBundleCommandSet.hdiutilPath,
                                          arguments: arguments,
                                          timeout: commandTimeout)
        }
        if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
        return result
    }

    /// `nil` means the image is provably detached. A failed or unreadable
    /// inventory is never that answer: treating it as "detached" would skip the
    /// still-attached check and let a release delete a live image.
    private func attachedEntities(for imageURL: URL) async throws -> [[String: Any]]? {
        let result = try await runner.run(executable: SparseBundleCommandSet.hdiutilPath,
                                          arguments: SparseBundleCommandSet.infoArguments,
                                          timeout: commandTimeout)
        if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
        guard result.status == 0, !result.timedOut else {
            throw BackingVolumeError.commandFailed(result.combinedText)
        }
        guard let plist = SparseBundleCommandSet.propertyList(result.standardOutput),
              let images = plist["images"] as? [[String: Any]] else {
            throw BackingVolumeError.commandFailed("hdiutil info did not return a readable attachment inventory.")
        }
        let target = Self.resolvedPath(imageURL)
        for image in images {
            guard let path = image["image-path"] as? String,
                  Self.resolvedPath(URL(fileURLWithPath: path)) == target else { continue }
            return image["system-entities"] as? [[String: Any]] ?? []
        }
        return nil
    }

    private func mountedSubvolume(in entities: [[String: Any]]) async throws -> (volumeUUID: String, mountPoint: String)? {
        for entity in entities where SparseBundleCommandSet.isAPFSVolume(entity) {
            guard let device = SparseBundleCommandSet.deviceIdentifier(entity["dev-entry"]) else { continue }
            let info = try await disk.volumeInfo(for: device)
            guard let mountPoint = info.mountPoint, !mountPoint.isEmpty else { continue }
            return (info.volumeUUID ?? device, mountPoint)
        }
        return nil
    }

    private func requireNoMountedSubvolume(in entities: [[String: Any]]) async throws {
        guard let mounted = try await mountedSubvolume(in: entities) else { return }
        throw BackingVolumeError.foreignMountDetected(volumeUUID: mounted.volumeUUID, mountPoint: mounted.mountPoint)
    }

    private func detachEntities(_ entities: [[String: Any]]) async throws {
        guard let wholeDisk = SparseBundleCommandSet.deviceIdentifier(entities.first?["dev-entry"]) else {
            throw BackingVolumeError.commandFailed("Attached image did not report a whole-disk device.")
        }
        let result = try await runHdiutil(commands.detachArguments(device: wholeDisk, force: false), passphrase: nil)
        guard result.status == 0, !result.timedOut else {
            throw BackingVolumeError.commandFailed(result.combinedText)
        }
    }

    static func isAuthenticationFailure(_ output: String) -> Bool {
        output.localizedCaseInsensitiveContains("authentication error")
            || output.localizedCaseInsensitiveContains("incorrect passphrase")
            || output.localizedCaseInsensitiveContains("wrong passphrase")
    }

    private func attachImage(_ imageURL: URL, volumeUUID: String? = nil, encrypted: Bool, passphrase: String?) async throws -> [[String: Any]] {
        let reportedVolumeUUID = volumeUUID ?? imageURL.lastPathComponent
        if let entities = try await attachedEntities(for: imageURL), !entities.isEmpty { return entities }
        if encrypted, passphrase?.isEmpty != false {
            throw BackingVolumeError.passphraseRequired(volumeUUID: reportedVolumeUUID)
        }
        let result = try await runHdiutil(commands.attachArguments(imagePath: imageURL.path, encrypted: encrypted),
                                          passphrase: encrypted ? passphrase : nil)
        guard result.status == 0, !result.timedOut else {
            if encrypted, !result.timedOut, Self.isAuthenticationFailure(result.combinedText) {
                throw BackingVolumeError.passphraseRequired(volumeUUID: reportedVolumeUUID)
            }
            throw BackingVolumeError.commandFailed(result.combinedText)
        }
        // `hdiutil attach -plist` describes every entity in full, including
        // `volume-kind`; `hdiutil info` only reports content hints.
        if let plist = SparseBundleCommandSet.propertyList(result.standardOutput),
           let entities = plist["system-entities"] as? [[String: Any]], !entities.isEmpty {
            return entities
        }
        guard let entities = try await attachedEntities(for: imageURL), !entities.isEmpty else {
            throw BackingVolumeError.commandFailed("Attached image did not report any device.")
        }
        return entities
    }

    private func resolveVolume(volumeUUID: String?,
                               entities: [[String: Any]],
                               wasAlreadyAttached: Bool) async throws -> AttachedBackingVolume {
        let wholeDisk = SparseBundleCommandSet.deviceIdentifier(entities.first?["dev-entry"])
        let physicalStore = SparseBundleCommandSet.deviceIdentifier(
            entities.first(where: SparseBundleCommandSet.isAPFSPhysicalStore)?["dev-entry"])
        for entity in entities where SparseBundleCommandSet.isAPFSVolume(entity) {
            guard let device = SparseBundleCommandSet.deviceIdentifier(entity["dev-entry"]) else { continue }
            let info = try await disk.volumeInfo(for: device)
            guard let uuid = info.volumeUUID, !uuid.isEmpty else { continue }
            if let volumeUUID, uuid.caseInsensitiveCompare(volumeUUID) != .orderedSame { continue }
            return AttachedBackingVolume(volumeUUID: uuid,
                                         wholeDiskDevice: wholeDisk,
                                         physicalStoreDevice: physicalStore,
                                         containerReference: info.apfsContainerReference,
                                         volumeDevice: device,
                                         existingMountPoint: info.mountPoint?.isEmpty == false ? info.mountPoint : nil,
                                         wasAlreadyAttached: wasAlreadyAttached)
        }
        throw BackingVolumeError.commandFailed("The sparsebundle image does not contain the recorded APFS volume.")
    }

    private func containerReference(in entities: [[String: Any]]) async throws -> String {
        for entity in entities where SparseBundleCommandSet.isAPFSVolume(entity) {
            guard let device = SparseBundleCommandSet.deviceIdentifier(entity["dev-entry"]) else { continue }
            if let container = try await disk.volumeInfo(for: device).apfsContainerReference, !container.isEmpty {
                return container
            }
        }
        if let hinted = entities.first(where: { ($0["content-hint"] as? String) == SparseBundleCommandSet.apfsContainerContentHint }),
           let device = SparseBundleCommandSet.deviceIdentifier(hinted["dev-entry"]) {
            return device
        }
        throw BackingVolumeError.commandFailed("The sparsebundle image does not expose an APFS container.")
    }

    private func addSubvolume(inContainer container: String, name: String) async throws -> String {
        let result = try await runner.run(executable: SparseBundleCommandSet.diskutilPath,
                                          arguments: SparseBundleCommandSet.addVolumeArguments(containerReference: container, volumeName: name),
                                          timeout: commandTimeout)
        if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
        guard result.status == 0, !result.timedOut else {
            throw BackingVolumeError.commandFailed(result.combinedText)
        }
        guard let device = Self.parseCreatedDevice(result.combinedText) else {
            throw BackingVolumeError.commandFailed("diskutil did not report the new subvolume device.")
        }
        return device
    }

    private func detachQuietly(_ wholeDisk: String?) async {
        guard let wholeDisk else { return }
        _ = try? await runner.run(executable: SparseBundleCommandSet.hdiutilPath,
                                  arguments: commands.detachArguments(device: wholeDisk, force: true),
                                  timeout: commandTimeout)
    }

    static func resolvedPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func isBundleDirectory(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFDIR && url.pathExtension == bundleExtension
    }

    static func ensurePlainDirectory(at url: URL) throws {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT else {
                throw BackingVolumeError.commandFailed("Cannot inspect \(url.lastPathComponent).")
            }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            guard lstat(url.path, &info) == 0 else {
                throw BackingVolumeError.commandFailed("Cannot inspect \(url.lastPathComponent).")
            }
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            throw BackingVolumeError.redLineViolation("\(url.lastPathComponent) is not a real directory.")
        }
    }

    static func removeBundle(at imageURL: URL) throws {
        guard isBundleDirectory(imageURL) else { throw BackingVolumeError.imageNotFound(imageURL.path) }
        try FileManager.default.removeItem(at: imageURL)
    }

    static func relativePath(of url: URL, under base: URL) -> String? {
        let target = url.standardizedFileURL.path
        let prefix = base.standardizedFileURL.path
        guard target.hasPrefix(prefix + "/") else { return nil }
        return String(target.dropFirst(prefix.count + 1))
    }

    static func sanitize(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        let trimmed = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "Volume" : String(trimmed.prefix(48))
    }

    static func capacityGiB(
        for request: BackingProvisionRequest,
        host: SparseBundleCommandSet.HostStorageCapacity? = nil
    ) -> Int {
        let resolvedHost = host ?? SparseBundleCommandSet.hostStorageCapacity(for: request.destination)
        return SparseBundleCommandSet.initialCapacityGiB(
            dataBytes: request.dataBytes,
            host: resolvedHost,
            policy: request.poolPolicy
        )
    }

    /// `diskutil` localizes its human-readable output; the device identifier is not.
    static func parseCreatedDevice(_ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"\bdisk[0-9]+s[0-9]+\b"#) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range)
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
            .last
    }
}

/// Drives the optional `reclaim` progress callback from measured band usage
/// rather than from `hdiutil compact`'s localized output.
private final class CompactProgressMonitor: @unchecked Sendable {
    private let bundleURL: URL
    private let total: Int64
    private let progress: (@Sendable (Int64, Int64) -> Void)?
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    init(bundleURL: URL, total: Int64, progress: (@Sendable (Int64, Int64) -> Void)?) {
        self.bundleURL = bundleURL
        self.total = total
        self.progress = progress
    }

    func start() {
        guard progress != nil else { return }
        let bundleURL = self.bundleURL
        let total = self.total
        let progress = self.progress
        let created = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if Task.isCancelled { break }
                progress?(SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: bundleURL), total)
            }
        }
        lock.lock()
        task = created
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let created = task
        task = nil
        lock.unlock()
        created?.cancel()
    }
}
