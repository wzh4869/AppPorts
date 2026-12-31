import AppKit
import Darwin
import Foundation

struct DiskEjectionService: Sendable {
    /// Wait briefly for transient background maintenance, mount-agent checks, or
    /// LaunchAgent synchronization before reporting the operation lock as busy.
    static let defaultLockWaitTimeout: TimeInterval = 5

    let disk: DiskUtility
    let pauses: DiskEjectionPauseStore
    let makeLock: @Sendable () -> OperationLock
    let lockWaitTimeout: TimeInterval
    let inventory: @Sendable () async throws -> ExternalDiskInventory
    let physicalState: @Sendable (String) -> PhysicalDiskState
    let mountedDevices: @Sendable () throws -> Set<String>
    let networkMountSessions: @Sendable () throws -> [DiskUtility.NetworkMountSession]
    let mountedVolumePath: @Sendable (URL) -> String?
    let networkShareRoot: @Sendable (URL) -> String?
    let requestFinderEject: @Sendable (URL) async throws -> Void
    let selectedImage: @Sendable () -> AppLibraryImageService.Record?
    let imageService: AppLibraryImageService
    let mountStore: ContainerMountStore
    let sparseBundleEngine: any BackingVolumeEngine
    let sparseWriterCheck: @Sendable (URL, String?) async throws -> Void
    let lockOfflineMountPoint: @Sendable (URL) throws -> Void
    let isMountPoint: @Sendable (URL) -> Bool

    init(disk: DiskUtility = DiskUtility(administratorRunner: nil), store: ContainerMountStore = .shared,
         lockWaitTimeout: TimeInterval = DiskEjectionService.defaultLockWaitTimeout,
         inventory: (@Sendable () async throws -> ExternalDiskInventory)? = nil,
         physicalState: @escaping @Sendable (String) -> PhysicalDiskState = { PhysicalDiskState.query($0) },
         mountedDevices: @escaping @Sendable () throws -> Set<String> = { Set(try DiskUtility.kernelMountTable().keys) },
         networkMountSessions: @escaping @Sendable () throws -> [DiskUtility.NetworkMountSession] = {
             try DiskUtility.kernelNetworkMountSessions()
         },
         mountedVolumePath: @escaping @Sendable (URL) -> String? = { DiskUtility.mountedVolumePath(containing: $0) },
         networkShareRoot: @escaping @Sendable (URL) -> String? = {
             DiskEjectionService.defaultNetworkShareRoot(for: $0)
         },
         requestFinderEject: @escaping @Sendable (URL) async throws -> Void = { try await Self.ejectUsingFinder($0) },
         selectedImage: @escaping @Sendable () -> AppLibraryImageService.Record? = { AppLibraryImageRecovery.selectedRecord() },
         imageService: AppLibraryImageService = AppLibraryImageService(),
         sparseBundleEngine: (any BackingVolumeEngine)? = nil,
         writerCheck: @escaping @Sendable (URL, String?) async throws -> Void = { url, bundleIdentifier in
             try await DataOperationSafety().requireNoKnownWriters(at: url, bundleIdentifier: bundleIdentifier,
                                                                   preferWholeVolumeInspection: true, mode: .anyVolumeReference)
         },
         lockOfflineMountPoint: @escaping @Sendable (URL) throws -> Void = {
             try MountPointLease.lockOfflineMountPoint(at: $0, engine: .sparseBundle)
         },
         isMountPoint: @escaping @Sendable (URL) -> Bool = { DiskUtility.isMountPoint($0) }) {
        self.disk = disk
        self.lockWaitTimeout = max(0, lockWaitTimeout)
        self.physicalState = physicalState
        self.mountedDevices = mountedDevices
        self.networkMountSessions = networkMountSessions
        self.mountedVolumePath = mountedVolumePath
        self.networkShareRoot = networkShareRoot
        self.pauses = DiskEjectionPauseStore(store: store)
        let lockURL = store.fileURLForDeletionAuthorization.deletingLastPathComponent().appendingPathComponent("operation.lock")
        self.makeLock = { OperationLock(fileURL: lockURL) }
        self.inventory = inventory ?? { try await disk.ejectionInventory() }
        self.requestFinderEject = requestFinderEject
        self.selectedImage = selectedImage
        self.imageService = imageService
        self.mountStore = store
        self.sparseBundleEngine = sparseBundleEngine ?? SparseBundleBackend(store: store, disk: disk)
        self.sparseWriterCheck = writerCheck
        self.lockOfflineMountPoint = lockOfflineMountPoint
        self.isMountPoint = isMountPoint
    }

    /// Sparsebundle images whose host volume belongs to the disk about to be ejected.
    struct SparseBundleImages: Sendable {
        var records: [ContainerMountRecord] = []
        /// Pools no longer referenced by a mount record; nothing else would detach them.
        var orphanPools: [BackingPoolRecord] = []
    }

    func sparseBundleImages(on target: ExternalDiskInventory.Disk) throws -> SparseBundleImages {
        let uuids = Set(target.volumeUUIDs.map { $0.uppercased() })
        func hosted(backingVolumeUUID: String?, imagePath: String?) -> Bool {
            if let backingVolumeUUID, uuids.contains(backingVolumeUUID.uppercased()) { return true }
            guard let imagePath, imagePath.hasPrefix("/") else { return false }
            let path = URL(fileURLWithPath: imagePath).standardizedFileURL.path
            return target.mountPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        let records = try mountStore.recordsStrict().filter {
            $0.effectiveBackingEngine == .sparseBundle
                && hosted(backingVolumeUUID: $0.backingVolumeUUID, imagePath: $0.imagePath)
        }
        let recordedPoolIDs = Set(try mountStore.recordsStrict().compactMap(\.poolID))
        let orphans = try mountStore.pools().filter {
            hosted(backingVolumeUUID: $0.backingVolumeUUID, imagePath: $0.imagePath) && !recordedPoolIDs.contains($0.id)
        }
        return SparseBundleImages(records: records, orphanPools: orphans)
    }

    /// Detects a mounted network share via `statfs` without touching the network.
    static func defaultNetworkShareRoot(for url: URL) -> String? {
        var info = statfs()
        guard statfs(url.standardizedFileURL.path, &info) == 0,
              (info.f_flags & UInt32(MNT_LOCAL)) == 0 else { return nil }
        let mountName = withUnsafePointer(to: &info.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) { String(cString: $0) }
        }
        let candidate = mountName.isEmpty ? DiskEjectionController.mountedExternalVolumeRoot(for: url) : mountName
        guard let candidate else { return nil }
        let root = DiskEjectionController.standardizedPath(candidate)
        guard root.hasPrefix("/"), root != "/", root != "/System/Volumes/Data" else { return nil }
        return root
    }

    /// Sparsebundle images whose image file or root directory belongs to the network share.
    func sparseBundleImages(onNetworkShare shareRoot: String) throws -> SparseBundleImages {
        func hosted(_ path: String?) -> Bool {
            guard let path, path.hasPrefix("/") else { return false }
            return DiskEjectionController.path(path, isWithin: shareRoot)
        }
        let records = try mountStore.recordsStrict().filter {
            $0.effectiveBackingEngine == .sparseBundle
                && (hosted($0.imagePath) || DiskEjectionController.path($0.externalRootPath, isWithin: shareRoot))
        }
        let recordedPoolIDs = Set(try mountStore.recordsStrict().compactMap(\.poolID))
        let orphans = try mountStore.pools().filter {
            hosted($0.imagePath) && !recordedPoolIDs.contains($0.id)
        }
        return SparseBundleImages(records: records, orphanPools: orphans)
    }

    /// Unmounts every sparsebundle subvolume and detaches the images before
    /// Finder ejects the disk. Any failure keeps the pause and skips the eject.
    private func drainSparseBundleImages(_ images: SparseBundleImages,
                                         persistPause: () throws -> Void) async throws {
        let ordered = images.records.sorted { $0.mountPointPath < $1.mountPointPath }
        let mounted = ordered.filter { isMountPoint($0.mountPointURL) }
        for record in mounted {
            do {
                try await sparseWriterCheck(record.mountPointURL, record.bundleIdentifier)
            } catch {
                AppLogger.shared.logError("弹出前检查镜像数据卷占用失败，未弹出磁盘", error: error,
                                          context: [("mount_point", record.mountPointPath)])
                throw DiskEjectionError.sparseBundleInUse(record.mountPointPath)
            }
        }
        try persistPause()
        var drained: Set<String> = []
        var mountedMemberIDs: Set<String> = []
        // Sample live APFS container logical usage right before unmounting so both
        // idle compaction and detached pre-mount auto-expansion have an accurate baseline.
        var sampledLogicalUsedByGroup: [String: Int64] = [:]
        for record in ordered {
            if isMountPoint(record.mountPointURL) {
                let groupKey = record.imagePath ?? record.volumeUUID.uppercased()
                if sampledLogicalUsedByGroup[groupKey] == nil,
                   let values = try? record.mountPointURL.resourceValues(
                       forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
                   ),
                   let total = values.volumeTotalCapacity,
                   let available = values.volumeAvailableCapacity,
                   total > 0 {
                    sampledLogicalUsedByGroup[groupKey] = Int64(max(0, total - available))
                }
                do {
                    try await sparseBundleEngine.unmount(at: record.mountPointURL, force: false)
                    try lockOfflineMountPoint(record.mountPointURL)
                    mountedMemberIDs.insert(record.id)
                } catch {
                    AppLogger.shared.logError("弹出前卸载镜像数据卷失败，保留暂停且未弹出磁盘", error: error,
                                              context: [("mount_point", record.mountPointPath)])
                    throw DiskEjectionError.sparseBundleBlocked
                }
            }
            drained.insert(record.volumeUUID.uppercased())
        }
        var grouped: [String: [ContainerMountRecord]] = [:]
        for record in ordered {
            grouped[record.imagePath ?? record.volumeUUID.uppercased(), default: []].append(record)
        }
        for (groupKey, members) in grouped.sorted(by: { $0.key < $1.key }) {
            guard members.allSatisfy({ drained.contains($0.volumeUUID.uppercased()) }) else { continue }
            let volume = members[0].provisionedBackingVolume
            try await detachSparseBundleImage(
                volume,
                members: members,
                mountedMemberIDs: mountedMemberIDs,
                sampledLogicalUsedBytes: sampledLogicalUsedByGroup[groupKey]
            )
        }
        for pool in images.orphanPools {
            try await detachSparseBundleImage(ProvisionedBackingVolume(
                engine: .sparseBundle, strategy: .sharedPoolSparseBundle,
                volumeUUID: pool.volumeUUIDs.first ?? pool.id.uuidString, volumeName: "AppPortsPool-\(pool.poolIndex)",
                imagePath: pool.imagePath, imageRelativePath: pool.imageRelativePath,
                backingVolumeUUID: pool.backingVolumeUUID, poolID: pool.id
            ), members: [], mountedMemberIDs: [], sampledLogicalUsedBytes: nil)
        }
    }

    private func detachSparseBundleImage(_ volume: ProvisionedBackingVolume,
                                         members: [ContainerMountRecord],
                                         mountedMemberIDs: Set<String>,
                                         sampledLogicalUsedBytes: Int64?) async throws {
        do {
            try await sparseBundleEngine.detach(volume, force: false)
        } catch {
            AppLogger.shared.logError("弹出前断开数据镜像失败，保留暂停且未弹出磁盘", error: error,
                                      context: [("image_path", volume.imagePath ?? "")])
            throw DiskEjectionError.sparseBundleBlocked
        }
        if let sampledLogicalUsedBytes {
            if let poolID = volume.poolID, var pool = try? mountStore.pool(id: poolID) {
                pool.lastKnownLogicalUsedBytes = sampledLogicalUsedBytes
                do { try mountStore.upsertPool(pool) }
                catch { AppLogger.shared.logError("记录共享池逻辑用量失败", error: error) }
            } else if let primary = members.first {
                do { try mountStore.updateLastKnownLogicalUsedBytes(sampledLogicalUsedBytes, forVolumeUUID: primary.volumeUUID) }
                catch { AppLogger.shared.logError("记录镜像逻辑用量失败", error: error) }
            }
        }
        for member in members {
            // Only a member that was actually mounted and cleanly unmounted clears
            // its active-write `.dirty` flag. A pre-existing unmounted `.dirty` or
            // `.maintenance` member must retain its fault state so the next mount
            // still runs read-only `fsck_apfs -n`.
            let nextHealth: SparseBundleHealthState
            if mountedMemberIDs.contains(member.id) {
                nextHealth = .clean
            } else if let existing = member.imageHealth, existing == .dirty || existing == .maintenance {
                nextHealth = existing
            } else {
                nextHealth = .clean
            }
            guard nextHealth != member.imageHealth else { continue }
            do { try mountStore.updateImageHealth(nextHealth, forVolumeUUID: member.volumeUUID) }
            catch { AppLogger.shared.logError("更新镜像健康状态失败", error: error) }
        }
        if let poolID = volume.poolID {
            let existingPoolHealth = (try? mountStore.pool(id: poolID))?.healthState
            let nextPoolHealth: SparseBundleHealthState
            if members.isEmpty {
                if let existingPoolHealth, existingPoolHealth == .dirty || existingPoolHealth == .maintenance {
                    nextPoolHealth = existingPoolHealth
                } else {
                    nextPoolHealth = .clean
                }
            } else if members.contains(where: { !mountedMemberIDs.contains($0.id) && $0.imageHealth == .maintenance }) {
                nextPoolHealth = .maintenance
            } else {
                let derived = ManualSparseCompactService.postMaintenanceHealth(
                    members: members,
                    mountedMemberIDs: mountedMemberIDs
                )
                if derived == .clean,
                   mountedMemberIDs.isDisjoint(with: Set(members.map(\.id))),
                   let existingPoolHealth,
                   existingPoolHealth == .dirty || existingPoolHealth == .maintenance {
                    nextPoolHealth = existingPoolHealth
                } else {
                    nextPoolHealth = derived
                }
            }
            if nextPoolHealth != existingPoolHealth {
                do { try mountStore.updatePoolHealth(nextPoolHealth, forPoolID: poolID) }
                catch { AppLogger.shared.logError("更新共享池健康状态失败", error: error) }
            }
        }
    }

    private func resolvedVolumeTarget(for url: URL, in inventory: ExternalDiskInventory) -> String {
        if let mounted = mountedVolumePath(url), mounted != "/" {
            return mounted
        }
        let path = url.standardizedFileURL.path
        let matches = Set(inventory.disks.flatMap(\.mountPaths).filter { root in
            path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
        })
        if let longestLength = matches.map(\.count).max() {
            let longest = matches.filter { $0.count == longestLength }
            if longest.count == 1, let root = longest.first {
                return root
            }
        }
        return path
    }

    enum RequestOutcome: Equatable, Sendable {
        case imageUnmounted
        case networkShareRequested(String)
        case physicalDiskRequested(DiskEjectionPauseStore.Pause)
    }

    /// Finder's eject event is asynchronous: returning is not proof of ejection.
    /// Keep the durable pause on every post-publication outcome, including denial.
    @discardableResult
    func request(at url: URL?, retrying pauseID: UUID? = nil) async throws -> RequestOutcome {
        let lock = makeLock()
        guard await lock.acquire(timeout: lockWaitTimeout) else {
            try Task.checkCancellation()
            throw lock.admissionFailureReason.map { DiskEjectionError.finder($0) } ?? .busy
        }
        defer { lock.release() }
        if pauseID == nil, let url, let image = selectedImage(),
           PortalImageLaunchPreparation.contains(url.path, in: image.libraryPath ?? image.mountPath) {
            try await imageService.unmount(image, pauses: pauses)
            AppLogger.shared.log("应用库映像已卸载，自动挂载保持暂停", level: "INFO")
            return .imageUnmounted
        }
        if pauseID == nil, let url, let shareRoot = networkShareRoot(url) {
            let sparseImages = try sparseBundleImages(onNetworkShare: shareRoot)
            if !sparseImages.records.isEmpty || !sparseImages.orphanPools.isEmpty {
                let normalizedShareRoot = DiskEjectionController.standardizedPath(shareRoot)
                let activeSession = (try? networkMountSessions())?.first {
                    DiskEjectionController.standardizedPath($0.mountPath) == normalizedShareRoot
                }
                try await drainSparseBundleImages(sparseImages) {
                    try self.pauses.pauseManagedImages(
                        shareRoot: shareRoot,
                        records: sparseImages.records,
                        mountSessionID: activeSession?.sessionID,
                        networkShareURL: activeSession?.sanitizedShareURL
                    )
                }
                AppLogger.shared.log("网络共享上的镜像数据卷已全部卸载并断开，继续推出共享", level: "INFO")
            }
            try await requestFinderEject(URL(fileURLWithPath: shareRoot))
            AppLogger.shared.log("已向 Finder 请求推出网络共享", level: "INFO")
            return .networkShareRequested(shareRoot)
        }
        let inventory = try await inventory()
        let current = try pauses.reconcile(inventory)
        let target: ExternalDiskInventory.Disk
        if let pauseID {
            guard let pause = current.pauses.first(where: { $0.id == pauseID }),
                  let candidate = inventory.disks.first(where: { $0.connectionID == pause.connectionID }) else {
                throw DiskEjectionError.unavailable
            }
            target = candidate
        } else {
            guard let url else { throw DiskEjectionError.unavailable }
            let volumeTarget = resolvedVolumeTarget(for: url, in: inventory)
            guard let uuid = try await disk.volumeInfo(for: volumeTarget).volumeUUID else {
                throw DiskEjectionError.unavailable
            }
            target = try inventory.disk(volumeUUID: uuid)
        }
        // Resolve an actually mounted member, even if an earlier attempt already
        // unmounted the visible base volume. Never fall back to a name or stale diskN.
        var member: (uuid: String, path: String)?
        for uuid in target.volumeUUIDs.sorted() {
            if let info = try? await disk.volumeInfo(for: uuid), let path = info.mountPoint, !path.isEmpty {
                member = (uuid, path)
                if url == nil || url?.path == path || url?.path.hasPrefix(path + "/") == true { break }
            }
        }
        guard let member else { throw DiskEjectionError.unavailable }
        let sparseImages = try sparseBundleImages(on: target)
        if !sparseImages.records.isEmpty || !sparseImages.orphanPools.isEmpty {
            try await drainSparseBundleImages(sparseImages) { _ = try self.pauses.pause(target) }
            AppLogger.shared.log("镜像数据卷已全部卸载并断开，继续弹出磁盘", level: "INFO")
        }
        let pause = try pauses.pause(target)
        let rechecked = try await self.inventory().disk(volumeUUID: member.uuid)
        let info = try await disk.volumeInfo(for: member.path)
        guard rechecked.connectionID == target.connectionID,
              info.volumeUUID?.uppercased() == member.uuid else { throw DiskEjectionError.unavailable }
        try await requestFinderEject(URL(fileURLWithPath: member.path))
        AppLogger.shared.log("已向 Finder 请求弹出外盘，自动挂载保持暂停", level: "INFO")
        return .physicalDiskRequested(pause)
    }

    static func ejectUsingFinder(_ url: URL) async throws {
        let path = AppMigrationService.appleScriptStringLiteral(url.path)
        let script = "tell application id \"com.apple.finder\" to eject (POSIX file \(path) as alias)"
        let result = try await ProcessCommandRunner().run(executable: "/usr/bin/osascript",
            arguments: ["-e", script], timeout: 60)
        guard result.status == 0 else { throw DiskEjectionError.finder(result.combinedText) }
    }
}

@MainActor
final class DiskEjectionController: ObservableObject {
    static let shared = DiskEjectionController()
    @Published private(set) var pauses: [DiskEjectionPauseStore.Pause] = []
    @Published private(set) var imagePauses: [DiskEjectionPauseStore.ImagePause] = []
    @Published private(set) var connectionStates: [String: PhysicalDiskState] = [:]
    @Published private(set) var networkSharePauseStates: [String: DiskEjectionPauseStore.NetworkSharePauseState] = [:]
    @Published private(set) var isRequestingEjection = false
    /// Volume or directory roots currently being ejected so UI monitors, scans,
    /// and storage polling yield immediately before Finder unmounts the volume.
    @Published private(set) var activeEjectionPaths: Set<String> = []
    /// Incremented right before dispatching an ejection so active views cancel
    /// in-flight scans and close external monitors before Finder runs unmount.
    @Published private(set) var yieldRevision: UInt64 = 0
    private var availableDisks: [ExternalDiskInventory.Disk] = []
    var connected: Set<String> { Set(connectionStates.filter { $0.value == .online || $0.value == .unmounted }.map(\.key)) }
    @Published private(set) var isWorking = false
    @Published private(set) var needsRefresh = true
    @Published var errorMessage: String?
    private let service: DiskEjectionService
    private let operationState: AppOperationState
    private let onNetworkShareAutoResumed: @MainActor () -> Void
    private var revision: UInt64 = 0
    private var lastRefreshError: String?

    init(service: DiskEjectionService = DiskEjectionService(),
         operationState: AppOperationState? = nil,
         onNetworkShareAutoResumed: (@MainActor () -> Void)? = nil) {
        self.service = service
        self.operationState = operationState ?? .shared
        self.onNetworkShareAutoResumed = onNetworkShareAutoResumed ?? {
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            NotificationCenter.default.post(name: .appPortsRecordsDidChange, object: nil)
            Task { _ = await OperationMaintenance.shared.run() }
        }
    }

    var hasSessionNetworkImagePause: Bool {
        imagePauses.contains { $0.shareMountSessionID != nil }
    }

    /// Observed state of a network-share-bound managed image pause matching `url`, if any.
    func managedImagePauseState(at url: URL?) -> DiskEjectionPauseStore.NetworkSharePauseState? {
        guard let url else { return nil }
        let path = Self.standardizedPath(url.path)
        let matching = imagePauses.filter { image in
            image.shareMountSessionID != nil && (
                Self.path(path, isWithin: image.imagePath)
                    || image.mountPaths.contains { Self.path(path, isWithin: $0) }
            )
        }
        guard !matching.isEmpty else { return nil }
        let states = matching.map { networkSharePauseStates[$0.imagePath] ?? .unknown }
        if states.contains(.sameSessionOnline) { return .sameSessionOnline }
        if states.contains(.unknown) { return .unknown }
        if states.allSatisfy({ $0 == .offline }) { return .offline }
        if states.contains(.reconnected) { return .reconnected }
        return .unknown
    }

    private var refreshing = false
    private var refreshAgain = false

    func state(for pause: DiskEjectionPauseStore.Pause) -> PhysicalDiskState {
        connectionStates[pause.connectionID] ?? .unknown
    }

    nonisolated static func standardizedPath(_ rawPath: String) -> String {
        let normalized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        if normalized.count > 1, normalized.hasSuffix("/") {
            return String(normalized.dropLast())
        }
        return normalized
    }

    nonisolated static func path(_ candidate: String, isWithin root: String) -> Bool {
        let normalizedCandidate = standardizedPath(candidate)
        let normalizedRoot = standardizedPath(root)
        if normalizedCandidate == normalizedRoot { return true }
        guard normalizedRoot != "/" else { return normalizedCandidate.hasPrefix("/") }
        return normalizedCandidate.hasPrefix(normalizedRoot + "/")
    }

    /// Reads only the in-memory kernel mount table (`getmntinfo_r_np`) without opening
    /// or stating any path on the target volume.
    nonisolated static func mountedExternalVolumeRoot(for url: URL) -> String? {
        guard let table = try? DiskUtility.kernelMountTable() else { return nil }
        let candidate = standardizedPath(url.path)
        return table.values
            .compactMap { root -> String? in
                let normalized = standardizedPath(root)
                guard normalized != "/", normalized != "/System/Volumes/Data",
                      path(candidate, isWithin: normalized) else { return nil }
                return normalized
            }
            .max(by: { $0.count < $1.count })
    }

    /// Returns true while the volume containing `url` is actively being ejected or
    /// carries an unresumed ejection pause for that exact physical disk/image.
    func suppressesVolumeAccess(at url: URL?) -> Bool {
        guard let url else { return false }
        let candidate = Self.standardizedPath(url.path)
        if activeEjectionPaths.contains(where: { Self.path(candidate, isWithin: $0) || Self.path($0, isWithin: candidate) }) {
            return true
        }
        if imagePauses.contains(where: { image in
            Self.path(candidate, isWithin: image.imagePath)
                || image.mountPaths.contains { Self.path(candidate, isWithin: $0) }
        }) {
            return true
        }
        if let owner = uniqueAvailableDisk(containing: candidate) {
            return pauses.contains { $0.connectionID == owner.connectionID
                || !$0.volumeUUIDs.isDisjoint(with: owner.volumeUUIDs) }
        }
        return pauses.contains { pause in
            pause.mountPaths.contains { Self.path(candidate, isWithin: $0) }
        }
    }

    private func uniqueAvailableDisk(containing path: String) -> ExternalDiskInventory.Disk? {
        let owners = availableDisks.compactMap { disk -> (ExternalDiskInventory.Disk, Int)? in
            guard let length = disk.mountPaths.filter({ Self.path(path, isWithin: $0) }).map(\.count).max() else { return nil }
            return (disk, length)
        }
        guard let longest = owners.map(\.1).max() else { return nil }
        let candidates = owners.filter { $0.1 == longest }
        guard candidates.count == 1 else { return nil }
        return candidates[0].0
    }

    private func ejectionTargetPaths(at url: URL?, retrying pauseID: UUID?) -> Set<String> {
        var targets: Set<String> = []
        if let pauseID, let pause = pauses.first(where: { $0.id == pauseID }) {
            targets.formUnion(pause.mountPaths.map(Self.standardizedPath))
            if let disk = availableDisks.first(where: { $0.connectionID == pause.connectionID }) {
                targets.formUnion(disk.mountPaths.map(Self.standardizedPath))
            }
        }
        if let url {
            let normalized = Self.standardizedPath(url.path)
            targets.insert(normalized)
            if let root = Self.mountedExternalVolumeRoot(for: url) {
                targets.insert(root)
            } else if let root = service.mountedVolumePath(url), Self.standardizedPath(root) != "/" {
                targets.insert(Self.standardizedPath(root))
            }
            if let disk = uniqueAvailableDisk(containing: normalized) {
                targets.formUnion(disk.mountPaths.map(Self.standardizedPath))
            }
        }
        return targets
    }

    private func recordPublishedPause(_ pause: DiskEjectionPauseStore.Pause) {
        if let index = pauses.firstIndex(where: { $0.connectionID == pause.connectionID }) {
            pauses[index] = pause
        } else {
            pauses.append(pause)
        }
    }

    private func isSelectedLegacyImage(_ path: String) -> Bool {
        guard let record = service.selectedImage() else { return false }
        return PortalImageLaunchPreparation.contains(path, in: record.libraryPath ?? record.mountPath)
    }

    /// True while the volume or share containing `url` has a paused managed image.
    func hasManagedImagePause(at url: URL?) -> Bool {
        guard let url else { return false }
        let path = Self.standardizedPath(url.path)
        return imagePauses.contains { image in
            Self.path(path, isWithin: image.imagePath)
                || image.mountPaths.contains { Self.path(path, isWithin: $0) }
        }
    }

    /// One eject action per disk. A replacement mounted at the same path is a
    /// different target and may still have its own initial eject action.
    func offersInitialEjection(at url: URL?) -> Bool {
        guard let url else { return false }
        let path = Self.standardizedPath(url.path)
        if !isSelectedLegacyImage(path), hasManagedImagePause(at: url) { return false }
        if let selected = uniqueAvailableDisk(containing: path) {
            return !pauses.contains { $0.connectionID == selected.connectionID
                || !$0.volumeUUIDs.isDisjoint(with: selected.volumeUUIDs) }
        }
        return !pauses.contains { $0.mountPaths.contains { Self.path(path, isWithin: $0) } }
    }

    /// Returns only the physical-disk ejection pauses that correspond to `url` (or all when `url == nil`).
    func relevantPauses(for url: URL?) -> [DiskEjectionPauseStore.Pause] {
        guard let url else { return pauses }
        let candidate = Self.standardizedPath(url.path)
        let candidateRoot = ExternalDriveRegistry.externalVolumeRoot(from: candidate)
        if let owner = uniqueAvailableDisk(containing: candidate) {
            return pauses.filter {
                $0.connectionID == owner.connectionID
                    || !$0.volumeUUIDs.isDisjoint(with: owner.volumeUUIDs)
                    || $0.mountPaths.contains { Self.path(candidate, isWithin: $0) || Self.path($0, isWithin: candidate) }
            }
        }
        return pauses.filter { pause in
            pause.mountPaths.contains { mountPath in
                Self.path(candidate, isWithin: mountPath)
                    || Self.path(mountPath, isWithin: candidate)
                    || (candidateRoot != nil && ExternalDriveRegistry.externalVolumeRoot(from: mountPath) == candidateRoot)
            }
        }
    }

    /// Removes persisted ejection pauses associated with the supplied pruned drives.
    func clearPauses(for drives: [RegisteredExternalDrive]) {
        guard !drives.isEmpty else { return }
        let targetUUIDs = Set(drives.compactMap { $0.volumeUUID?.uppercased() })
        let targetPaths = drives.map(\.path)
        let targetRoots = Set(drives.compactMap { ExternalDriveRegistry.externalVolumeRoot(from: $0.path) })
        let service = self.service
        Task.detached(priority: .utility) { [weak self] in
            let lock = service.makeLock()
            guard lock.tryAcquire() else { return }
            defer { lock.release() }
            guard let snapshot = try? service.pauses.removePauses(matching: { pause in
                let pauseUUIDs = Set(pause.volumeUUIDs.map { $0.uppercased() })
                if !targetUUIDs.isDisjoint(with: pauseUUIDs) {
                    return true
                }
                return pause.mountPaths.contains { mountPath in
                    targetPaths.contains { Self.path(mountPath, isWithin: $0) || Self.path($0, isWithin: mountPath) }
                        || (ExternalDriveRegistry.externalVolumeRoot(from: mountPath).map { targetRoots.contains($0) } ?? false)
                }
            }) else { return }
            let controller = self
            await MainActor.run {
                controller?.pauses = snapshot.pauses
                controller?.imagePauses = snapshot.images
            }
        }
    }

    /// Clears stale offline disk-ejection pauses whose disks are unregistered (or unmigrated)
    /// and have zero AppPorts-migrated assets in the ledger.
    func clearStaleOfflinePauses(
        registeredDrives: [RegisteredExternalDrive],
        store: ContainerMountStore = .shared,
        customDirConfigs: [CustomDirConfig] = [],
        legacyImageRecord: AppLibraryImageService.Record? = nil
    ) {
        let service = self.service
        Task.detached(priority: .utility) { [weak self] in
            let lock = service.makeLock()
            guard lock.tryAcquire() else { return }
            defer { lock.release() }
            guard let inspection = try? store.recordsForInspection(),
                  inspection.validationError == nil else { return }
            guard let snapshot = try? service.pauses.removePauses(matching: { pause in
                guard service.physicalState(pause.connectionID) == .offline else { return false }
                let pauseUUIDs = Set(pause.volumeUUIDs.map { $0.uppercased() })
                let matchedDrive = registeredDrives.first { drive in
                    if let uuid = drive.volumeUUID?.uppercased(), pauseUUIDs.contains(uuid) {
                        return true
                    }
                    let driveRoot = ExternalDriveRegistry.externalVolumeRoot(from: drive.path)
                    return pause.mountPaths.contains { mountPath in
                        Self.path(mountPath, isWithin: drive.path)
                            || Self.path(drive.path, isWithin: mountPath)
                            || (driveRoot != nil && ExternalDriveRegistry.externalVolumeRoot(from: mountPath) == driveRoot)
                    }
                }
                if let matchedDrive {
                    return !ExternalDriveRegistry.hasMigratedAssets(
                        for: matchedDrive,
                        inspection: inspection,
                        customDirConfigs: customDirConfigs,
                        legacyImageRecord: legacyImageRecord,
                        linkedAppTargetPaths: []
                    )
                }
                let hasPathAssets = pause.mountPaths.contains { mountPath in
                    let candidate = RegisteredExternalDrive(
                        id: "pause:\(mountPath)",
                        path: mountPath,
                        displayName: pause.displayName,
                        volumeUUID: nil
                    )
                    return ExternalDriveRegistry.hasMigratedAssets(
                        for: candidate,
                        inspection: inspection,
                        customDirConfigs: customDirConfigs,
                        legacyImageRecord: legacyImageRecord,
                        linkedAppTargetPaths: []
                    )
                }
                let hasUUIDAssets = pauseUUIDs.contains { uuid in
                    let candidate = RegisteredExternalDrive(
                        id: "pause-uuid:\(uuid)",
                        path: pause.mountPaths.first ?? "",
                        displayName: pause.displayName,
                        volumeUUID: uuid
                    )
                    return ExternalDriveRegistry.hasMigratedAssets(
                        for: candidate,
                        inspection: inspection,
                        customDirConfigs: customDirConfigs,
                        legacyImageRecord: legacyImageRecord,
                        linkedAppTargetPaths: []
                    )
                }
                return !hasPathAssets && !hasUUIDAssets
            }) else { return }
            let controller = self
            await MainActor.run {
                controller?.pauses = snapshot.pauses
                controller?.imagePauses = snapshot.images
            }
        }
    }

    func resumePausedImages(under url: URL, onResumed: (() -> Void)? = nil) {
        guard !isWorking, let token = operationState.begin() else { return }
        revision &+= 1
        isWorking = true
        let service = service
        let operationState = operationState
        operationState.startTask(for: token) { [weak self] in
            let shareRoot = service.networkShareRoot(url)
                ?? DiskEjectionController.mountedExternalVolumeRoot(for: url)
                ?? url.path
            var didResume = false
            var failure: Error?
            do {
                let lock = service.makeLock()
                guard await lock.acquire(timeout: service.lockWaitTimeout) else {
                    try Task.checkCancellation()
                    throw lock.admissionFailureReason.map { DiskEjectionError.finder($0) } ?? DiskEjectionError.busy
                }
                defer { lock.release() }
                didResume = try service.pauses.resumeManagedImages(under: shareRoot)
            } catch is CancellationError {
            } catch {
                failure = error
            }
            if let snapshot = try? service.pauses.snapshot() {
                self?.pauses = snapshot.pauses
                self?.imagePauses = snapshot.images
            }
            if let failure {
                self?.errorMessage = failure.localizedDescription
                AppLogger.shared.logError("恢复自动挂载未完成", error: failure, errorCode: "DISK-EJECT-FAILED")
            }
            self?.isWorking = false
            operationState.finish(token, publishRecordsChange: didResume)
            if didResume { onResumed?() }
            await self?.refresh()
        }
    }

    func observeDisks() async {
        let monitor = PhysicalDiskMonitor()
        let changes = monitor.changes()
        defer { monitor.stop() }
        await refresh()
        for await _ in changes {
            guard !Task.isCancelled else { break }
            await refresh()
        }
    }

    private struct Observation: Sendable {
        let pauses: [DiskEjectionPauseStore.Pause]
        let imagePauses: [DiskEjectionPauseStore.ImagePause]
        let states: [String: PhysicalDiskState]
        let networkShareStates: [String: DiskEjectionPauseStore.NetworkSharePauseState]
        let disks: [ExternalDiskInventory.Disk]
        let reconnectedNetworkShares: Bool
        let needsRetry: Bool
        let error: String?
    }

    func refresh() async {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            let revision = revision
            let service = service
            do {
                let result = try await Task.detached(priority: .utility) { () -> Observation in
                    let lock = service.makeLock()
                    let acquired = lock.tryAcquire()
                    defer { if acquired { lock.release() } }
                    var saved = try service.pauses.snapshot()
                    var inventory: ExternalDiskInventory?
                    var errorMessage: String?
                    var reconnectedNetworkShares = false
                    // Never reconcile a new intent against a pre-lock inventory.
                    // A busy writer only prevents reconciliation, not observation.
                    if acquired, !saved.pauses.isEmpty {
                        do {
                            let current = try await service.inventory()
                            inventory = current
                            saved = try service.pauses.reconcile(current)
                        } catch { errorMessage = error.localizedDescription }
                    }
                    var networkSessions: [DiskUtility.NetworkMountSession]?
                    let hasNetworkImagePauses = saved.images.contains { $0.shareMountSessionID != nil }
                    if hasNetworkImagePauses {
                        do {
                            let sessions = try service.networkMountSessions()
                            networkSessions = sessions
                            if acquired {
                                let beforeCount = saved.images.count
                                saved = try service.pauses.reconcileNetworkShares(sessions)
                                if saved.images.count < beforeCount {
                                    reconnectedNetworkShares = true
                                }
                            }
                        } catch {
                            errorMessage = errorMessage ?? error.localizedDescription
                        }
                    }
                    var mounts: Set<String>?
                    if !saved.pauses.isEmpty {
                        do { mounts = try service.mountedDevices() }
                        catch { errorMessage = errorMessage ?? error.localizedDescription }
                    }
                    let states = Dictionary(uniqueKeysWithValues: saved.pauses.map { pause in
                        let direct = service.physicalState(pause.connectionID)
                        let disk = inventory?.disks.first { $0.connectionID == pause.connectionID }
                        let physical = direct == .unknown && disk != nil ? PhysicalDiskState.online : direct
                        return (pause.connectionID, PhysicalDiskState.observed(physical: physical, disk: disk, mountedDevices: mounts))
                    })
                    var networkShareStates: [String: DiskEjectionPauseStore.NetworkSharePauseState] = [:]
                    for image in saved.images {
                        if let observed = DiskEjectionPauseStore.observeNetworkSharePause(image, in: networkSessions) {
                            networkShareStates[image.imagePath] = observed
                        }
                    }
                    let networkNeedsRetry = networkShareStates.values.contains(.unknown)
                        || networkShareStates.values.contains(.reconnected)
                    return Observation(
                        pauses: saved.pauses,
                        imagePauses: saved.images,
                        states: states,
                        networkShareStates: networkShareStates,
                        disks: inventory?.disks ?? [],
                        reconnectedNetworkShares: reconnectedNetworkShares,
                        needsRetry: !acquired || errorMessage != nil || states.values.contains(.unknown) || networkNeedsRetry,
                        error: errorMessage
                    )
                }.value
                guard revision == self.revision else { refreshAgain = true; continue }
                pauses = result.pauses
                imagePauses = result.imagePauses
                connectionStates = result.states
                networkSharePauseStates = result.networkShareStates
                availableDisks = result.disks
                needsRefresh = result.needsRetry
                if let message = result.error, message != lastRefreshError {
                    AppLogger.shared.log("外盘状态查询失败，保留暂停并等待设备重新连接：\(message)", level: "WARN")
                }
                lastRefreshError = result.error
                if result.reconnectedNetworkShares {
                    AppLogger.shared.log("检测到网络共享已在新会话中重新连接，已自动恢复数据卷挂载", level: "INFO")
                    onNetworkShareAutoResumed()
                }
            } catch {
                guard revision == self.revision else { refreshAgain = true; continue }
                connectionStates = [:]
                networkSharePauseStates = [:]
                needsRefresh = true
                errorMessage = error.localizedDescription
            }
        } while refreshAgain && !Task.isCancelled
    }

    func eject(at url: URL?, retrying pauseID: UUID? = nil) {
        guard !isWorking, let token = operationState.begin() else { return }
        revision &+= 1
        needsRefresh = true
        isWorking = true
        isRequestingEjection = true
        activeEjectionPaths = ejectionTargetPaths(at: url, retrying: pauseID)
        yieldRevision &+= 1
        let service = service
        let operationState = operationState
        operationState.startTask(for: token) { [weak self] in
            var publishRecordsChange = false
            let requestTask = Task.detached { try await service.request(at: url, retrying: pauseID) }
            do {
                let outcome = try await withTaskCancellationHandler {
                    try await requestTask.value
                } onCancel: {
                    requestTask.cancel()
                }
                switch outcome {
                case .imageUnmounted:
                    publishRecordsChange = true
                case .networkShareRequested:
                    // Finder's eject event is asynchronous: do not publish recordsRevision here,
                    // or UI observers will immediately rescan the share Finder is unmounting.
                    publishRecordsChange = false
                    if let snapshot = try? service.pauses.snapshot() {
                        self?.pauses = snapshot.pauses
                        self?.imagePauses = snapshot.images
                    }
                case .physicalDiskRequested(let pause):
                    // Finder's eject event is asynchronous: do not publish recordsRevision here,
                    // or UI observers will immediately rescan the volume Finder is unmounting.
                    publishRecordsChange = false
                    self?.recordPublishedPause(pause)
                }
            } catch is CancellationError {
                publishRecordsChange = false
            } catch DiskEjectionError.busy {
                publishRecordsChange = false
                self?.errorMessage = DiskEjectionError.busy.localizedDescription
                AppLogger.shared.logError("外盘弹出请求未完成", error: DiskEjectionError.busy, errorCode: "DISK-EJECT-FAILED")
            } catch {
                publishRecordsChange = false
                if let snapshot = try? service.pauses.snapshot() {
                    self?.pauses = snapshot.pauses
                    self?.imagePauses = snapshot.images
                }
                self?.errorMessage = error.localizedDescription
                AppLogger.shared.logError("外盘弹出请求未完成", error: error, errorCode: "DISK-EJECT-FAILED")
            }
            self?.activeEjectionPaths = []
            self?.isRequestingEjection = false
            self?.isWorking = false
            operationState.finish(token, publishRecordsChange: publishRecordsChange)
            await self?.refresh()
        }
    }

}
