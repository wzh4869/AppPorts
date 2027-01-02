import Darwin
import Foundation

struct PortableManifest: Codable, Equatable, Sendable {
    static let filename = ".appports-manifest.json"
    static let maximumBytes = 4 * 1024 * 1024
    let version: Int
    let diskUUID: String
    let entries: [Entry]

    struct Entry: Codable, Equatable, Sendable {
        let owner: UUID
        let asset: PortableAsset
    }

    static func read(root: URL, uuid: String) throws -> Self? {
        let file = root.appendingPathComponent(filename)
        guard let bytes = try readRegularFile(file, maximumBytes: maximumBytes) else { return nil }
        let manifest = try JSONDecoder().decode(Self.self, from: bytes)
        guard manifest.version == 1, manifest.diskUUID.caseInsensitiveCompare(uuid) == .orderedSame,
              Set(manifest.entries.map { $0.asset.id }).count == manifest.entries.count else { throw AssetError.invalid }
        return manifest
    }

    static func readRegularFile(_ file: URL, maximumBytes: Int) throws -> Data? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw AssetError.invalid
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maximumBytes,
              let bytes = try handle.read(upToCount: maximumBytes + 1), bytes.count == info.st_size else { throw AssetError.invalid }
        return bytes
    }

    static func reconcile(root: URL, uuid: String, owner: UUID, current: [PortableAsset],
                          allowWrite: Bool, missing: Set<String> = [], verify: () throws -> Void) throws -> [PortableAsset] {
        let previous = try read(root: root, uuid: uuid)
        let ids = Set(current.map(\.id))
        guard ids.count == current.count else { throw AssetError.invalid }
        // Missing local records may mean a lost ledger. Only retire our own entries
        // when the corresponding object is also known to be absent on this disk.
        let foreign = (previous?.entries ?? []).filter {
            !ids.contains($0.asset.id) && ($0.owner != owner || !missing.contains($0.asset.id))
        }
        let entries = (foreign + current.map { Entry(owner: owner, asset: $0) }).sorted { $0.asset.id < $1.asset.id }
        let next = Self(version: 1, diskUUID: uuid, entries: entries)
        if allowWrite, previous != next, !current.isEmpty || previous?.entries.contains(where: { $0.owner == owner }) == true {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(next)
            guard data.count <= maximumBytes else { throw AssetError.invalid }
            try verify()
            guard try read(root: root, uuid: uuid) == previous else { throw AssetError.invalid }
            try DurableFileIO.write(data, to: root.appendingPathComponent(filename))
        }
        return foreign.map(\.asset)
    }
}

struct AdoptionCandidate: Identifiable, Sendable {
    let root: URL
    let diskUUID: String
    let asset: PortableAsset
    var id: String { diskUUID + ":" + asset.id }

    func verifyDisk() throws {
        guard DiskUtility.isMountPoint(root), DiskUtility.mountedVolumeUUID(at: root) == diskUUID,
              try !DiskEjectionPauseStore().snapshot().blocks(volumeUUIDs: [diskUUID], paths: [root.path]),
              let manifest = try PortableManifest.read(root: root, uuid: diskUUID),
              manifest.entries.contains(where: { $0.asset == asset }) else { throw AssetError.invalid }
    }
}

enum AssetDiscovery {
    static func externalRoots() -> [URL] {
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsInternalKey]
        let roots = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                         options: [.skipHiddenVolumes]) ?? []
        return roots.filter { root in
            guard root.path.hasPrefix("/Volumes/"), let values = try? root.resourceValues(forKeys: keys),
                  values.volumeIsLocal == true, values.volumeIsInternal == false else { return false }
            return SignatureBackupStorage.isPhysicalExternalVolume(root)
        }
    }

    static func scan(owner: UUID, home: URL, allowWrite: Bool) async throws -> [AdoptionCandidate] {
        let roots = externalRoots()
        guard !roots.isEmpty else { return [] }
        let pauses = try DiskEjectionPauseStore().snapshot()
        let inventory = try AssetInventory.load()
        let groups = Dictionary(grouping: inventory.assets, by: { $0.root.path })
        var result: [AdoptionCandidate] = []
        for root in roots {
            try Task.checkCancellation()
            guard !pauses.blocks(paths: [root.path]),
                  await !DiskEjectionController.shared.suppressesVolumeAccess(at: root),
                  DiskUtility.isMountPoint(root), let uuid = DiskUtility.mountedVolumeUUID(at: root),
                  !pauses.blocks(volumeUUIDs: [uuid]) else { continue }
            do {
                let writable = (try? root.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == false
                let candidates = try await sync(root: root, uuid: uuid, home: home, owner: owner,
                    assets: groups[root.path] ?? [], allowWrite: allowWrite && writable, retireMissing: inventory.pending == 0,
                    lock: OperationLock(), acquireLockForWrite: true)
                result += candidates
            } catch is CancellationError { throw CancellationError() }
            catch {
                AppLogger.shared.logError("无法同步随盘资产清单", error: error, relatedURLs: [("drive", root)])
            }
        }
        return result.sorted { $0.id < $1.id }
    }

    static func sync(root: URL, uuid: String, home: URL, owner: UUID, assets: [ManagedAsset],
                     allowWrite: Bool, retireMissing: Bool, lock: OperationLock,
                     acquireLockForWrite: Bool = false) async throws -> [AdoptionCandidate] {
        let previous = try PortableManifest.read(root: root, uuid: uuid)
        guard previous != nil || !assets.isEmpty else { return [] }
        let disk = DiskUtility(commandTimeout: 5)
        var current: [PortableAsset] = []
        for asset in assets {
            try Task.checkCancellation()
            guard let portable = asset.portable(home: home, root: root),
                  (try? await asset.belongsToDisk(uuid: uuid, disk: disk)) == true else { continue }
            current.append(portable)
        }
        let ids = Set(current.map { $0.id })
        var missing = Set<String>()
        for entry in previous?.entries ?? [] where !ids.contains(entry.asset.id) {
            try Task.checkCancellation()
            let asset = entry.asset
            if asset.kind == .volume, let volume = asset.volumeUUID, UUID(uuidString: volume) != nil {
                if let container = try? await disk.apfsContainerUUID(containingVolume: uuid),
                   (try? await disk.apfsVolumeIsPresent(volume, inContainer: container)) == false { missing.insert(asset.id) }
            } else if let path = asset.relativeTarget, let url = try? PortableAsset.child(path, of: root) {
                var info = stat()
                if lstat(url.path, &info) != 0 && errno == ENOENT { missing.insert(asset.id) }
            }
        }
        try Task.checkCancellation()
        // Acquire the global lock only around the manifest write critical section so
        // read-only diskutil/lstat probes never block foreground migrations or ejections.
        let writeLock: OperationLock?
        if allowWrite, acquireLockForWrite {
            let candidate = OperationLock()
            if candidate.tryAcquire() {
                writeLock = candidate
            } else {
                AppLogger.shared.log("全局锁繁忙，跳过本次随盘资产清单写入")
                writeLock = nil
            }
        } else {
            writeLock = nil
        }
        defer { writeLock?.release() }
        let activeLock = writeLock ?? lock
        let canWriteNow = allowWrite && (!acquireLockForWrite || writeLock != nil)
        let candidates = try PortableManifest.reconcile(root: root, uuid: uuid, owner: owner, current: current,
            allowWrite: canWriteNow, missing: retireMissing ? missing : []) {
                try activeLock.recheckWriterAdmission()
                let latestPauses = try DiskEjectionPauseStore().snapshot()
                guard !latestPauses.blocks(volumeUUIDs: [uuid], paths: [root.path]),
                      DiskUtility.isMountPoint(root), DiskUtility.mountedVolumeUUID(at: root) == uuid,
                      try PortableManifest.read(root: root, uuid: uuid) == previous else { throw AssetError.invalid }
            }
        return candidates.compactMap { asset in
            guard !missing.contains(asset.id), (try? asset.localURL(home: home)) != nil else { return nil }
            return AdoptionCandidate(root: root, diskUUID: uuid, asset: asset)
        }
    }
}
