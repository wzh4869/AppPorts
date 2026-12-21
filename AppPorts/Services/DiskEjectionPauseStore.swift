import Darwin
import Foundation

enum DiskEjectionError: LocalizedError {
    case unavailable, busy, paused, invalidState, finder(String)
    /// An app still holds a sparsebundle-backed data volume on the disk.
    case sparseBundleInUse(String)
    /// An image could not be unmounted or detached; the pause is kept and the disk stays online.
    case sparseBundleBlocked

    var errorDescription: String? {
        switch self {
        case .unavailable: return "无法确认外置物理磁盘，请连接磁盘后重试。".localized
        case .busy: return "应用操作正在进行，请稍后重试。".localized
        case .paused: return "此磁盘的自动挂载已暂停。请重新插入设备以恢复自动挂载。".localized
        case .invalidState: return "无法读取弹出状态，已暂停自动恢复。请重试或检查日志。".localized
        case .sparseBundleInUse(let path):
            return "有应用正在使用这块外部存储上的数据，磁盘未弹出。请结束相关应用后重试。".localized + "\n" + path
        case .sparseBundleBlocked:
            return "外部存储上的数据镜像未能安全卸载，自动挂载保持暂停，磁盘未弹出。请稍后重试或查看日志。".localized
        case .finder(let detail): return "无法请求 Finder 弹出磁盘。请检查自动化权限后重试。".localized + "\n" + detail
        }
    }
}

/// All writes and reconciliation are made while holding the dataset's OperationLock.
/// This separate document does not change the migration ledger's schema.
struct DiskEjectionPauseStore: Sendable {
    struct ImagePause: Codable, Equatable, Sendable {
        let imagePath: String
        let volumeUUIDs: Set<String>
        let mountPaths: Set<String>
        /// Kernel mount session fingerprint (`<bootSession>:<fsid0>:<fsid1>`) for
        /// managed data sparsebundles hosted on a network share. Always `nil` for
        /// legacy App Library Image explicit unmounts, which only resume manually.
        var shareMountSessionID: String? = nil
        var shareRoot: String? = nil
        var networkShareURL: String? = nil
    }

    enum NetworkSharePauseState: Equatable, Sendable {
        /// Share is still mounted under the exact same kernel mount session (eject blocked/pending).
        case sameSessionOnline
        /// Share is no longer mounted; pause stays active to prevent NetFS auto-reconnect.
        case offline
        /// Share is mounted under a brand-new mount session; eligible for locked reconcile.
        case reconnected
        /// Mount inventory unavailable or ambiguous match; stay paused fail-closed.
        case unknown
    }

    struct Pause: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let displayName: String
        let connectionID: String
        let volumeUUIDs: Set<String>
        let containerUUIDs: Set<String>
        let mountPaths: Set<String>

        init(disk: ExternalDiskInventory.Disk) {
            id = UUID()
            displayName = disk.displayName
            connectionID = disk.connectionID
            volumeUUIDs = disk.volumeUUIDs
            containerUUIDs = disk.containerUUIDs
            mountPaths = disk.mountPaths
        }
    }

    struct Snapshot: Sendable {
        let pauses: [Pause]
        var images: [ImagePause] = []

        func blocksImage(_ record: AppLibraryImageService.Record) -> Bool {
            blocks(volumeUUIDs: [record.volumeUUID, record.backingVolumeUUID],
                   paths: [record.imagePath, record.libraryPath ?? record.mountPath])
        }

        func blocks(volumeUUIDs: [String?] = [], paths: [String] = [], containerUUID: String? = nil) -> Bool {
            let uuids = Set(volumeUUIDs.compactMap { $0?.uppercased() })
            return images.contains { image in
                !image.volumeUUIDs.isDisjoint(with: uuids)
                    || paths.contains { path in
                        path == image.imagePath || image.mountPaths.contains { root in
                            path == root || path.hasPrefix(root + "/")
                        }
                    }
            } || pauses.contains { pause in
                !pause.volumeUUIDs.isDisjoint(with: uuids)
                    || containerUUID.map { pause.containerUUIDs.contains($0.uppercased()) } == true
                    || paths.contains { path in pause.mountPaths.contains { root in
                        path == root || path.hasPrefix(root + "/")
                    } }
            }
        }

        func blocks(_ record: ContainerMountRecord) -> Bool {
            blocks(
                volumeUUIDs: [record.volumeUUID, record.backingVolumeUUID],
                paths: [record.mountPointPath, record.externalRootPath, record.imagePath].compactMap { $0 }
            )
        }

        func blocks(_ transfer: DataTransferRecord) -> Bool {
            blocks(volumeUUIDs: [transfer.createdVolumeUUID, transfer.sourceIdentity.volumeUUID,
                    transfer.destinationIdentity?.volumeUUID, transfer.destinationVolumeUUID,
                    transfer.recoveryMountRecord?.volumeUUID],
                paths: [transfer.originalPath, transfer.activePath, transfer.destinationPath]
                    + [transfer.backupPath, transfer.stagingPath].compactMap { $0 },
                containerUUID: transfer.volumeCreationContainerUUID)
        }

        func blocks(_ backup: SignatureBackup) -> Bool {
            blocks(volumeUUIDs: [backup.applicationIdentity?.volumeUUID, backup.snapshotIdentity?.volumeUUID,
                backup.snapshotLocation?.volumeUUID, backup.applicationParentLocation?.volumeUUID,
                backup.relocation?.sourceIdentity.volumeUUID, backup.relocation?.sourceParentIdentity.volumeUUID,
                backup.relocation?.destination.volumeUUID],
                paths: [backup.originalPath] + [backup.snapshotLocation?.path,
                    backup.applicationParentLocation?.path, backup.relocation?.destination.path].compactMap { $0 })
        }

        func blocks(_ deletion: SignatureMaterialDeletion) -> Bool {
            blocks(volumeUUIDs: [deletion.parentIdentity.volumeUUID, deletion.targetIdentity.volumeUUID,
                deletion.targetLocation?.volumeUUID, deletion.recordParentIdentity?.volumeUUID],
                paths: [deletion.targetPath] + [deletion.targetLocation?.path].compactMap { $0 })
        }
    }

    private struct Document: Codable {
        var schemaVersion = 1
        var pauses: [Pause]
        var images: [ImagePause]?
    }

    let fileURL: URL
    init(directory: URL) { fileURL = directory.appendingPathComponent("disk-ejection-pauses.plist") }
    init(store: ContainerMountStore = .shared) {
        self.init(directory: store.fileURLForDeletionAuthorization.deletingLastPathComponent())
    }

    func snapshot() throws -> Snapshot {
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return Snapshot(pauses: []) }
            throw DiskEjectionError.invalidState
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= 1_048_576 else { throw DiskEjectionError.invalidState }
        do {
            let document = try PropertyListDecoder().decode(Document.self, from: handle.readToEnd() ?? Data())
            let images = document.images ?? []
            guard [1, 2].contains(document.schemaVersion),
                  document.schemaVersion == 2 || images.isEmpty,
                  Set(images.map(\.imagePath)).count == images.count,
                  images.allSatisfy({ $0.imagePath.hasPrefix("/") && !$0.volumeUUIDs.isEmpty
                    && $0.volumeUUIDs.allSatisfy { UUID(uuidString: $0) != nil }
                    && $0.mountPaths.allSatisfy { $0.hasPrefix("/") && $0 != "/" }
                    && ($0.shareMountSessionID == nil || $0.shareMountSessionID?.isEmpty == false)
                    && ($0.shareRoot == nil || ($0.shareRoot!.hasPrefix("/") && $0.shareRoot != "/")) }),
                  Set(document.pauses.map(\.id)).count == document.pauses.count,
                  Set(document.pauses.map(\.connectionID)).count == document.pauses.count,
                  document.pauses.allSatisfy({ !$0.connectionID.isEmpty && !$0.volumeUUIDs.isEmpty
                    && $0.mountPaths.allSatisfy({ $0.hasPrefix("/") && $0 != "/" }) }) else {
                throw DiskEjectionError.invalidState
            }
            return Snapshot(pauses: document.pauses, images: images)
        } catch { throw DiskEjectionError.invalidState }
    }

    func save(_ pauses: [Pause]) throws {
        try save(pauses, images: snapshot().images)
    }

    private func save(_ pauses: [Pause], images: [ImagePause]) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        // Older agents reject version 2 instead of silently ignoring image pauses.
        let document = Document(schemaVersion: images.isEmpty ? 1 : 2, pauses: pauses,
                                images: images.isEmpty ? nil : images)
        try DurableFileIO.write(try encoder.encode(document), to: fileURL)
    }

    func pauseImage(_ record: AppLibraryImageService.Record, volumeUUIDs: Set<String>, mountPaths: Set<String>) throws {
        let current = try snapshot()
        let previous = current.images.first { $0.imagePath == record.imagePath }
        let uuids = volumeUUIDs.union(previous?.volumeUUIDs ?? [])
            .union([record.volumeUUID].compactMap { $0?.uppercased() })
        guard !uuids.isEmpty, uuids.allSatisfy({ UUID(uuidString: $0) != nil }) else {
            throw DiskEjectionError.invalidState
        }
        let image = ImagePause(imagePath: record.imagePath, volumeUUIDs: uuids,
            mountPaths: mountPaths.union(previous?.mountPaths ?? []).union([record.libraryPath ?? record.mountPath]))
        try save(current.pauses, images: current.images.filter { $0.imagePath != record.imagePath } + [image])
    }

    /// Only an explicit, successful mount resumes an image; reconnecting its host does not.
    func resumeImage(_ record: AppLibraryImageService.Record) throws {
        let current = try snapshot()
        let images = current.images.filter {
            $0.imagePath != record.imagePath && !($0.volumeUUIDs.contains(record.volumeUUID?.uppercased() ?? ""))
        }
        if images != current.images { try save(current.pauses, images: images) }
    }

    /// Persists pauses for managed data sparsebundles on a network share. The
    /// share root joins every mount path so remount agents and UI access are
    /// both blocked for the whole share, not just individual subvolumes.
    func pauseManagedImages(
        shareRoot: String,
        records: [ContainerMountRecord],
        mountSessionID: String? = nil,
        networkShareURL: String? = nil
    ) throws {
        let normalizedShareRoot = DiskEjectionController.standardizedPath(shareRoot)
        guard normalizedShareRoot.hasPrefix("/"), normalizedShareRoot != "/" else {
            throw DiskEjectionError.invalidState
        }
        let cleanedSessionID = mountSessionID?.isEmpty == false ? mountSessionID : nil
        var grouped: [String: [ContainerMountRecord]] = [:]
        for record in records {
            guard let imagePath = record.imagePath, imagePath.hasPrefix("/") else { continue }
            grouped[imagePath, default: []].append(record)
        }
        guard !grouped.isEmpty else { return }
        let current = try snapshot()
        var images = current.images
        var changed = false
        for (imagePath, members) in grouped.sorted(by: { $0.key < $1.key }) {
            let uuids = Set(members.map { $0.volumeUUID.uppercased() }
                .filter { UUID(uuidString: $0) != nil })
            guard !uuids.isEmpty else { continue }
            let mountPaths = Set(Set(members.map(\.mountPointPath)).union([normalizedShareRoot])
                .filter { $0.hasPrefix("/") && $0 != "/" })
            guard !mountPaths.isEmpty else { continue }
            let previous = images.first { $0.imagePath == imagePath }
            let resolvedShareURL = networkShareURL
                ?? members.compactMap(\.networkShareURL).first
                ?? previous?.networkShareURL
            let merged = ImagePause(
                imagePath: imagePath,
                volumeUUIDs: uuids.union(previous?.volumeUUIDs ?? []),
                mountPaths: mountPaths.union(previous?.mountPaths ?? []),
                shareMountSessionID: cleanedSessionID ?? previous?.shareMountSessionID,
                shareRoot: normalizedShareRoot,
                networkShareURL: resolvedShareURL
            )
            guard previous != merged else { continue }
            images.removeAll { $0.imagePath == imagePath }
            images.append(merged)
            changed = true
        }
        if changed { try save(current.pauses, images: images) }
    }

    /// Observes a network-share-bound `ImagePause` against live kernel network mounts.
    /// Returns `nil` for legacy App Library Image pauses (`shareMountSessionID == nil`).
    static func observeNetworkSharePause(
        _ image: ImagePause,
        in sessions: [DiskUtility.NetworkMountSession]?
    ) -> NetworkSharePauseState? {
        guard let pausedSession = image.shareMountSessionID, !pausedSession.isEmpty else { return nil }
        guard let sessions else { return .unknown }
        let normalizedRoot = image.shareRoot.map(DiskEjectionController.standardizedPath)
        let normalizedURL = image.networkShareURL?.lowercased()
        let matches = sessions.filter { session in
            let rootMatch = normalizedRoot.map {
                DiskEjectionController.standardizedPath(session.mountPath) == $0
            } == true
            let urlMatch = normalizedURL.map { expected in
                session.sanitizedShareURL?.lowercased() == expected
            } == true
            return rootMatch || urlMatch
        }
        let uniqueSessions = Set(matches.map(\.sessionID))
        if uniqueSessions.isEmpty { return .offline }
        if uniqueSessions.count > 1 { return .unknown }
        return uniqueSessions.first == pausedSession ? .sameSessionOnline : .reconnected
    }

    /// Clears network-share `ImagePause` records only when the share is observed
    /// mounted again under a new kernel mount session. Offline shares remain paused
    /// so background agents never silently reconnect an intentionally ejected NAS via NetFS.
    /// Legacy App Library Image pauses (`shareMountSessionID == nil`) are never touched.
    @discardableResult
    func reconcileNetworkShares(_ sessions: [DiskUtility.NetworkMountSession]) throws -> Snapshot {
        let current = try snapshot()
        let before = current.images
        let after = before.filter { image in
            Self.observeNetworkSharePause(image, in: sessions) != .reconnected
        }
        if before != after { try save(current.pauses, images: after) }
        return Snapshot(pauses: current.pauses, images: after)
    }

    /// Clears pauses for managed images hosted under a network share root.
    @discardableResult
    func resumeManagedImages(under shareRoot: String) throws -> Bool {
        let normalizedShareRoot = DiskEjectionController.standardizedPath(shareRoot)
        guard normalizedShareRoot.hasPrefix("/"), normalizedShareRoot != "/" else { return false }
        let current = try snapshot()
        let images = current.images.filter { image in
            let imageIsWithinShare = DiskEjectionController.path(image.imagePath, isWithin: normalizedShareRoot)
            let mountMatchesShare = image.mountPaths.contains { mountPath in
                DiskEjectionController.path(mountPath, isWithin: normalizedShareRoot)
                    || DiskEjectionController.path(normalizedShareRoot, isWithin: mountPath)
            }
            return !imageIsWithinShare && !mountMatchesShare
        }
        guard images != current.images else { return false }
        try save(current.pauses, images: images)
        return images.count != current.images.count
    }

    @discardableResult
    func pause(_ disk: ExternalDiskInventory.Disk) throws -> Pause {
        let current = try snapshot()
        var pauses = current.pauses
        if let existing = pauses.first(where: { $0.connectionID == disk.connectionID }) { return existing }
        let pause = Pause(disk: disk)
        pauses.append(pause)
        try save(pauses, images: current.images)
        return pause
    }


    /// Missing media or failed queries never clear intent. The same volume UUID
    /// must appear on a different physical connection before resuming automatically.
    @discardableResult
    func reconcile(_ inventory: ExternalDiskInventory) throws -> Snapshot {
        let current = try snapshot()
        let before = current.pauses
        let after = before.filter { pause in
            let matches = inventory.disks.filter { !$0.volumeUUIDs.isDisjoint(with: pause.volumeUUIDs) }
            return matches.count != 1 || matches[0].connectionID == pause.connectionID
        }
        if before != after { try save(after, images: current.images) }
        return Snapshot(pauses: after, images: current.images)
    }

    @discardableResult
    func removePauses(matching shouldRemove: (Pause) -> Bool) throws -> Snapshot {
        let current = try snapshot()
        let before = current.pauses
        let after = before.filter { !shouldRemove($0) }
        if before != after {
            try save(after, images: current.images)
        }
        return Snapshot(pauses: after, images: current.images)
    }

    func refreshed(
        using disk: DiskUtility,
        networkSessions: @Sendable () throws -> [DiskUtility.NetworkMountSession] = {
            try DiskUtility.kernelNetworkMountSessions()
        }
    ) async throws -> Snapshot {
        var current = try snapshot()
        if !current.pauses.isEmpty {
            current = try reconcile(await disk.ejectionInventory())
        }
        if current.images.contains(where: { $0.shareMountSessionID != nil }) {
            let sessions = try networkSessions()
            current = try reconcileNetworkShares(sessions)
        }
        return current
    }
}

/// Single-volume intent is independent of whole-disk ejection and reconnection.
enum ManualMountPauseError: LocalizedError {
    case paused, retryPaused
    var errorDescription: String? {
        switch self {
        case .paused: return "自动挂载已暂停。点击“挂载”可恢复。".localized
        case .retryPaused: return "自动挂载已暂停，本次未执行。请先恢复自动挂载后重试。".localized
        }
    }
}
