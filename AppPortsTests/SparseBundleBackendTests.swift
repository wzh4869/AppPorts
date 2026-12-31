import Darwin
import Foundation
import Testing
@testable import AppPorts

/// Argument-shape, ledger and real-disk coverage for the native APFS
/// `.sparsebundle` engine. The end-to-end cases create and destroy real images
/// inside a private temporary directory and never touch anything already
/// attached on the machine.
struct SparseBundleBackendTests {

    // MARK: - Command shapes

    @Test("Every hdiutil and diskutil argument array is built exactly as specified")
    func commandShapes() {
        let commands = SparseBundleCommandSet()
        #expect(commands.bandSizeSectors == PoolPolicy.defaultBandSizeSectors)
        #expect(commands.bandSizeBytes == 64 * 1024 * 1024)
        #expect(commands.createArguments(sizeGiB: 0, volumeName: "Demo", imagePath: "/tmp/a.sparsebundle", encrypted: false) == [
            "create", "-size", "1g", "-type", "SPARSEBUNDLE", "-fs", "APFS",
            "-volname", "Demo", "-imagekey", "sparse-band-size=131072", "/tmp/a.sparsebundle"
        ])
        #expect(commands.createArguments(sizeGiB: 8, volumeName: "Demo", imagePath: "/tmp/a.sparsebundle", encrypted: true) == [
            "create", "-size", "8g", "-type", "SPARSEBUNDLE", "-fs", "APFS",
            "-volname", "Demo", "-imagekey", "sparse-band-size=131072",
            "-encryption", "AES-256", "-stdinpass", "/tmp/a.sparsebundle"
        ])
        #expect(commands.attachArguments(imagePath: "/tmp/a.sparsebundle", encrypted: false)
            == ["attach", "/tmp/a.sparsebundle", "-plist", "-nobrowse", "-nomount"])
        #expect(commands.attachArguments(imagePath: "/tmp/a.sparsebundle", encrypted: true)
            == ["attach", "/tmp/a.sparsebundle", "-plist", "-nobrowse", "-nomount", "-stdinpass"])
        #expect(commands.detachArguments(device: "disk10", force: false) == ["detach", "disk10"])
        #expect(commands.detachArguments(device: "disk10", force: true) == ["detach", "disk10", "-force"])
        #expect(commands.compactArguments(imagePath: "/tmp/a.sparsebundle", encrypted: false)
            == ["compact", "/tmp/a.sparsebundle", "-batteryallowed"])
        #expect(commands.compactArguments(imagePath: "/tmp/a.sparsebundle", encrypted: true)
            == ["compact", "-stdinpass", "/tmp/a.sparsebundle", "-batteryallowed"])
        #expect(SparseBundleCommandSet.infoArguments == ["info", "-plist"])
        #expect(SparseBundleCommandSet.addVolumeArguments(containerReference: "disk10s2", volumeName: "App")
            == ["apfs", "addVolume", "disk10s2", "APFS", "App", "-nomount"])
        #expect(SparseBundleCommandSet.deleteVolumeArguments(device: "disk10s3")
            == ["apfs", "deleteVolume", "disk10s3"])
        #expect(SparseBundleCommandSet.verifyVolumeArguments(device: "disk10s3") == ["verifyVolume", "disk10s3"])
        #expect(SparseBundleCommandSet.repairVolumeArguments(device: "disk10s3") == ["repairVolume", "disk10s3"])
        #expect(SparseBundleCommandSet.readOnlyFsckArguments(device: "disk10s3") == ["-n", "/dev/disk10s3"])
        #expect(SparseBundleCommandSet.readOnlyFsckArguments(device: "/dev/disk10s3") == ["-n", "/dev/disk10s3"])
        #expect(SparseBundleCommandSet.deviceIdentifier("/dev/disk10s3") == "disk10s3")
        #expect(SparseBundleCommandSet.deviceIdentifier("disk10s3") == "disk10s3")
        #expect(SparseBundleCommandSet.deviceIdentifier(nil) == nil)
    }

    @Test("A passphrase reaches hdiutil only as NUL-terminated standard input")
    func passphraseNeverReachesArguments() {
        let secret = "correct horse battery staple"
        let input = SparseBundleCommandSet.passphraseInput(secret)
        #expect(input == Data((secret + "\0").utf8))
        #expect(input.last == 0)
        #expect(input.count == secret.utf8.count + 1)
        let commands = SparseBundleCommandSet()
        for arguments in [commands.createArguments(sizeGiB: 1, volumeName: "Demo", imagePath: "/tmp/a.sparsebundle", encrypted: true),
                          commands.attachArguments(imagePath: "/tmp/a.sparsebundle", encrypted: true),
                          commands.compactArguments(imagePath: "/tmp/a.sparsebundle", encrypted: true)] {
            #expect(!arguments.contains { $0.contains(secret) })
        }
    }

    @Test("Name sanitizing and relative image paths stay inside the destination")
    func pathHelpers() {
        #expect(SparseBundleBackend.sanitize("WeChat/消息 2026") == "WeChat-消息-2026")
        #expect(SparseBundleBackend.sanitize("///") == "Volume")
        #expect(SparseBundleBackend.sanitize(String(repeating: "a", count: 80)).count == 48)
        let base = URL(fileURLWithPath: "/Volumes/Ext")
        #expect(SparseBundleBackend.relativePath(of: URL(fileURLWithPath: "/Volumes/Ext/AppPorts Volumes/A.sparsebundle"),
                                                 under: base) == "AppPorts Volumes/A.sparsebundle")
        #expect(SparseBundleBackend.relativePath(of: URL(fileURLWithPath: "/Volumes/Other/A.sparsebundle"), under: base) == nil)
        #expect(SparseBundleBackend.parseCreatedDevice("已创建卷 disk10s3") == "disk10s3")
        #expect(SparseBundleBackend.parseCreatedDevice("created disk2s1 then disk10s4") == "disk10s4")
        #expect(SparseBundleBackend.parseCreatedDevice("no device here") == nil)
    }

    // MARK: - Pool ledger

    @Test("A shared pool rolls over only when its own limits are exhausted")
    func poolRollover() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let coordinator = SparseBundlePoolCoordinator(store: fixture.store)
        let images = fixture.external.appendingPathComponent(SparseBundleBackend.imagesDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let policy = PoolPolicy(maxVolumes: 2, maxBytes: 10 * 1024 * 1024 * 1024, sparseCapacityGiB: 1)

        let first = try await coordinator.resolvePool(imagesDirectory: images, backingVolumeUUID: "HOST",
                                                     dataBytes: 1024, policy: policy)
        var poolIndex = 0
        var poolImage = URL(fileURLWithPath: "/")
        if case .create(let index, let imageURL) = first {
            poolIndex = index
            poolImage = imageURL
        } else {
            Issue.record("The first selection must create a pool")
        }
        #expect(poolIndex == 1)
        #expect(poolImage.lastPathComponent == "AppPortsPool-1.sparsebundle")
        let pool = try await coordinator.createPoolRecord(index: poolIndex, imageURL: poolImage,
                                                          imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
                                                          backingVolumeUUID: "HOST", containerUUID: nil)
        try await coordinator.register(volumeUUID: "sub-a", logicalBytes: 1024, in: pool.id)
        try await coordinator.register(volumeUUID: "SUB-A", logicalBytes: 1024, in: pool.id)

        let reused = try await coordinator.resolvePool(imagesDirectory: images, backingVolumeUUID: "HOST",
                                                       dataBytes: 1024, policy: policy)
        var reusedID: UUID?
        if case .existing(let existing) = reused {
            reusedID = existing.id
            #expect(existing.volumeUUIDs == ["SUB-A"])
            #expect(existing.estimatedLogicalBytes == 1024)
        } else {
            Issue.record("A pool with room must be reused")
        }
        #expect(reusedID == pool.id)

        // A full pool must not be reused even on the same host disk.
        try await coordinator.register(volumeUUID: "SUB-B", logicalBytes: 9 * 1024 * 1024 * 1024, in: pool.id)
        let rolled = try await coordinator.resolvePool(imagesDirectory: images, backingVolumeUUID: "HOST",
                                                       dataBytes: 1024, policy: policy)
        var rolledIndex = 0
        if case .create(let index, _) = rolled { rolledIndex = index }
        else { Issue.record("A full pool must roll over") }
        #expect(rolledIndex == 2)

        // A different host disk never shares another disk's pool.
        let foreign = try await coordinator.resolvePool(imagesDirectory: images, backingVolumeUUID: "OTHER-HOST",
                                                        dataBytes: 1024, policy: policy)
        var foreignIndex = 0
        if case .create(let index, _) = foreign { foreignIndex = index }
        else { Issue.record("A foreign host disk must not reuse a pool") }
        #expect(foreignIndex == 2)

        // A different host disk never shares another disk's pool even when that pool
        // still has capacity and shares the same mount directory name.
        let imagesWithCapacity = images.appendingPathComponent("SharedName", isDirectory: true)
        let openPool = try await coordinator.createPoolRecord(
            index: 3,
            imageURL: imagesWithCapacity.appendingPathComponent("AppPortsPool-3.sparsebundle", isDirectory: true),
            imageRelativePath: "AppPorts Volumes/AppPortsPool-3.sparsebundle",
            backingVolumeUUID: "HOST-A",
            containerUUID: nil
        )
        try await coordinator.register(volumeUUID: "SUB-OPEN", logicalBytes: 1024, in: openPool.id)
        let foreignOnSameMountName = try await coordinator.resolvePool(
            imagesDirectory: imagesWithCapacity,
            backingVolumeUUID: "HOST-B",
            dataBytes: 1024,
            policy: policy
        )
        if case .create(let index, _) = foreignOnSameMountName {
            #expect(index == 4)
        } else {
            Issue.record("A foreign host disk must not reuse a non-full pool at the same mount path")
        }

        // Same host UUID still reuses the pool even when mounted under a renamed volume path.
        let renamedMountDir = images.appendingPathComponent("RenamedMount", isDirectory: true)
        let sameHostRenamed = try await coordinator.resolvePool(
            imagesDirectory: renamedMountDir,
            backingVolumeUUID: "HOST-A",
            dataBytes: 1024,
            policy: policy
        )
        if case .existing(let matched) = sameHostRenamed {
            #expect(matched.id == openPool.id)
        } else {
            Issue.record("Same host UUID must still reuse its existing pool after a volume rename")
        }

        #expect(try await coordinator.remove(volumeUUID: "SUB-A", from: pool.id)?.volumeUUIDs == ["SUB-B"])
        #expect(try await coordinator.remove(volumeUUID: "MISSING", from: pool.id)?.volumeUUIDs == ["SUB-B"])
        #expect(try await coordinator.remove(volumeUUID: "SUB-A", from: UUID()) == nil)
    }

    @Test("Pool capacity arithmetic refuses a single oversized request")
    func poolCapacityRefusesOversizedRequest() throws {
        let policy = PoolPolicy()
        #expect(PoolPolicy.minimumMaxVolumes == 15)
        #expect(PoolPolicy.maximumMaxVolumes == 20)
        #expect(PoolPolicy().maxVolumes == 15)
        #expect(PoolPolicy(maxVolumes: 99).maxVolumes == 20)
        #expect(PoolPolicy(maxVolumes: 0).maxVolumes == 1)
        #expect(PoolPolicy().bandSizeBytes == 64 * 1024 * 1024)
        #expect(PoolPolicy(bandSizeSectors: 1).bandSizeSectors == 2048)
        let pool = BackingPoolRecord(poolIndex: 1, imagePath: "/Volumes/Ext/AppPortsPool-1.sparsebundle",
                                     estimatedLogicalBytes: 0)
        #expect(pool.canAccept(additionalBytes: 1024, policy: policy))
        #expect(!pool.canAccept(additionalBytes: policy.maxBytes + 1, policy: policy))
    }

    // MARK: - Compact threshold

    @Test("Compact only triggers above both the absolute and the relative threshold")
    func compactThreshold() {
        func evaluation(logical: Int64, physical: Int64) -> CompactEvaluation {
            CompactEvaluation(logicalUsedBytes: logical, bandsPhysicalBytes: physical)
        }
        let gibibyte: Int64 = 1024 * 1024 * 1024
        // Reclaimable bytes below the absolute floor never compact, whatever the ratio.
        let belowAbsolute = evaluation(logical: 3 * gibibyte / 2, physical: 3 * gibibyte)
        #expect(!belowAbsolute.shouldCompact)
        #expect(belowAbsolute.reclaimableBytes == 3 * gibibyte / 2)
        #expect(belowAbsolute.reclaimableRatio > CompactEvaluation.minimumReclaimableRatio)
        // Reclaimable bytes above the floor but under 20% never compact either.
        let belowRatio = evaluation(logical: 17 * gibibyte, physical: 20 * gibibyte)
        #expect(!belowRatio.shouldCompact)
        #expect(belowRatio.reclaimableBytes > CompactEvaluation.minimumReclaimableBytes)
        #expect(belowRatio.reclaimableRatio < CompactEvaluation.minimumReclaimableRatio)
        // Both thresholds satisfied.
        let large = evaluation(logical: 2 * gibibyte, physical: 5 * gibibyte)
        #expect(large.shouldCompact)
        #expect(large.reclaimableBytes == 3 * gibibyte)
        // An exact boundary is not enough: both comparisons are strict.
        #expect(!evaluation(logical: 4 * gibibyte, physical: 6 * gibibyte).shouldCompact)
        #expect(!evaluation(logical: 5, physical: 5).shouldCompact)
        #expect(evaluation(logical: -5, physical: -5).reclaimableBytes == 0)
        #expect(CompactEvaluation.minimumReclaimableBytes == 2 * gibibyte)
        #expect(CompactEvaluation.minimumReclaimableRatio == 0.20)
    }

    // MARK: - Mount point lease sealing

    @Test("An offline mount point is sealed 0500 + immutable and can be reopened")
    func offlineMountPointSealing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Lease-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sealed = root.appendingPathComponent("sealed")
        let physical = root.appendingPathComponent("physical")
        for url in [sealed, physical] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: url.path)
        }
        try MountPointLease.lockOfflineMountPoint(at: sealed, engine: .sparseBundle)
        var info = stat()
        #expect(lstat(sealed.path, &info) == 0)
        #expect(info.st_mode & 0o7777 == 0o500)
        #expect(info.st_flags & UInt32(UF_IMMUTABLE) != 0)
        // A sealed directory refuses new local content until it is explicitly reopened.
        #expect(FileManager.default.createFile(atPath: sealed.appendingPathComponent("x").path, contents: Data()) == false)

        try MountPointLease.lockOfflineMountPoint(at: physical, engine: .apfsSubvolume)
        var physicalInfo = stat()
        #expect(lstat(physical.path, &physicalInfo) == 0)
        #expect(physicalInfo.st_mode & 0o7777 == 0o500)
        #expect(physicalInfo.st_flags & UInt32(UF_IMMUTABLE) == 0)

        // Clearing the flag keeps every other flag and identity intact.
        try MountPointLease.clearImmutableFlag(at: sealed)
        #expect(lstat(sealed.path, &info) == 0)
        #expect(info.st_flags & UInt32(UF_IMMUTABLE) == 0)
        #expect(info.st_mode & 0o7777 == 0o500)
        // Clearing twice is idempotent and a missing path carries no flag.
        try MountPointLease.clearImmutableFlag(at: sealed)
        try MountPointLease.clearImmutableFlag(at: sealed.appendingPathComponent("missing"))
        let regularFile = root.appendingPathComponent("regular")
        try Data("x".utf8).write(to: regularFile)
        #expect(throws: MountPointLease.Failure.self) { try MountPointLease.clearImmutableFlag(at: regularFile) }
        #expect(throws: (any Error).self) {
            try MountPointLease.lockOfflineMountPoint(at: sealed.appendingPathComponent("missing"), engine: .sparseBundle)
        }
        // A directory with content is never sealed: the guard must refuse, not silently chmod.
        let populated = root.appendingPathComponent("populated")
        try FileManager.default.createDirectory(at: populated, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: populated.appendingPathComponent("file"))
        #expect(throws: MountPointLease.Failure.self) {
            try MountPointLease.lockOfflineMountPoint(at: populated, engine: .sparseBundle)
        }
    }

    // MARK: - Real disk end to end

    @Test("A shared pool image holds a real APFS subvolume, seals its mount point, compacts and releases")
    func sharedPoolEndToEnd() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let runner = RecordingRunner()
        let disk = DiskUtility(runner: runner, administratorRunner: nil)
        let engine = SparseBundleBackend(store: fixture.store, disk: disk, runner: runner)
        #expect(engine.kind == .sparseBundle)

        let volume = try await engine.provision(BackingProvisionRequest(
            operationID: UUID(), volumeName: "AppPortsPooled", dataBytes: 64 * 1024 * 1024,
            strategy: .sharedPoolSparseBundle, destination: fixture.external,
            backingVolumeUUID: "HOST-UUID", poolPolicy: PoolPolicy(sparseCapacityGiB: 2)))
        defer { fixture.detachAll(attachedTo: volume) }

        #expect(volume.engine == .sparseBundle)
        #expect(volume.strategy == .sharedPoolSparseBundle)
        #expect(volume.poolID != nil)
        #expect(volume.containerUUID?.isEmpty == false)
        #expect(volume.isEncrypted == false)
        let imagePath = try #require(volume.imagePath)
        #expect(SparseBundleBackend.isBundleDirectory(URL(fileURLWithPath: imagePath)))
        let bandSize = try #require(SparseBundleCommandSet.readBandSizeBytes(bundleURL: URL(fileURLWithPath: imagePath)))
        #expect(bandSize == 64 * 1024 * 1024)
        #expect(volume.imageRelativePath == "AppPorts Volumes/AppPortsPool-1.sparsebundle")
        #expect(volume.backingVolumeUUID == "HOST-UUID")
        let poolID = try #require(volume.poolID)
        let pool = try #require(try fixture.store.pool(id: poolID))
        #expect(pool.volumeUUIDs == [volume.volumeUUID.uppercased()])
        #expect(pool.containerUUID == volume.containerUUID)
        #expect(pool.poolIndex == 1)

        // Attach is idempotent and the fresh image proves clean before mounting.
        let attached = try await engine.attach(volume, passphrase: nil)
        #expect(attached.volumeUUID.caseInsensitiveCompare(volume.volumeUUID) == .orderedSame)
        let again = try await engine.attach(volume, passphrase: nil)
        #expect(again.wasAlreadyAttached)
        let health = try await engine.verifyBeforeMount(volume, device: attached.volumeDevice)
        #expect(health.status == .clean)

        let mountPoint = fixture.root.appendingPathComponent("mount-point")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: mountPoint.path)
        try await engine.mount(volume, at: mountPoint, requireOwnership: false)
        #expect(DiskUtility.isMountPoint(mountPoint))

        // Hard link and clonefile both work inside the sparse subvolume.
        let original = mountPoint.appendingPathComponent("payload.bin")
        let payload = Data((0..<(96 * 1024 * 1024)).map { UInt8($0 % 251) })
        try payload.write(to: original)
        let hardlinked = mountPoint.appendingPathComponent("payload.hardlink")
        #expect(link(original.path, hardlinked.path) == 0)
        let cloned = mountPoint.appendingPathComponent("payload.clone")
        #expect(clonefile(original.path, cloned.path, 0) == 0)
        #expect(try Data(contentsOf: hardlinked) == payload)
        #expect(try Data(contentsOf: cloned) == payload)
        var originalInfo = stat()
        var hardlinkInfo = stat()
        #expect(lstat(original.path, &originalInfo) == 0 && lstat(hardlinked.path, &hardlinkInfo) == 0)
        #expect(originalInfo.st_ino == hardlinkInfo.st_ino)
        #expect(hardlinkInfo.st_nlink == 2)
        let digest = payload.reduce(into: 0) { $0 = ($0 &* 31) &+ Int($1) }

        try await engine.unmount(at: mountPoint, force: false)
        #expect(!DiskUtility.isMountPoint(mountPoint))
        try MountPointLease.lockOfflineMountPoint(at: mountPoint, engine: .sparseBundle)
        var sealedInfo = stat()
        #expect(lstat(mountPoint.path, &sealedInfo) == 0)
        #expect(sealedInfo.st_mode & 0o7777 == 0o500)
        #expect(sealedInfo.st_flags & UInt32(UF_IMMUTABLE) != 0)
        try MountPointLease.clearImmutableFlag(at: mountPoint)

        // Lossless migrate-back: reattach, remount and read the bytes back.
        try await engine.detach(volume, force: false)
        let reattached = try await engine.attach(volume, passphrase: nil)
        #expect(!reattached.wasAlreadyAttached)
        try await engine.mount(volume, at: mountPoint, requireOwnership: false)
        #expect(try Data(contentsOf: original) == payload)
        #expect(try Data(contentsOf: original).reduce(into: 0) { $0 = ($0 &* 31) &+ Int($1) } == digest)
        #expect(try Data(contentsOf: hardlinked) == payload)
        #expect(try Data(contentsOf: cloned) == payload)

        // Delete the bulk data, then measure real band reclamation.
        for url in [original, hardlinked, cloned] { try FileManager.default.removeItem(at: url) }
        try await engine.unmount(at: mountPoint, force: false)
        try await engine.detach(volume, force: false)
        let before = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: URL(fileURLWithPath: imagePath))
        #expect(before > 0)
        let evaluation = try await engine.evaluateCompactNeed(volume, logicalUsedBytes: 0)
        #expect(evaluation.bandsPhysicalBytes == before)
        let report = try await engine.reclaim(volume, passphrase: nil, progress: nil)
        #expect(report.imagePath == imagePath)
        #expect(report.beforeBytes == before)
        #expect(report.afterBytes == SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: URL(fileURLWithPath: imagePath)))
        #expect(report.reclaimedBytes == max(0, report.beforeBytes - report.afterBytes))

        // Growing the detached image's virtual ceiling succeeds and updates Info.plist size.
        let beforeCeiling = try #require(SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: URL(fileURLWithPath: imagePath)))
        let resized = try await engine.resize(volume, newCapacityGiB: 4, passphrase: nil)
        #expect(resized.beforeCapacityBytes == beforeCeiling)
        #expect(resized.afterCapacityBytes > beforeCeiling)
        #expect(SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: URL(fileURLWithPath: imagePath)) == resized.afterCapacityBytes)

        // Releasing a pool subvolume while a sibling still lives in the pool deletes only that
        // subvolume and retains the shared pool image; releasing the final subvolume cleans up
        // the empty pool image and removes its ledger entry.
        let sibling = try await engine.provision(BackingProvisionRequest(
            operationID: UUID(), volumeName: "AppPortsPooledSibling", dataBytes: 16 * 1024 * 1024,
            strategy: .sharedPoolSparseBundle, destination: fixture.external,
            backingVolumeUUID: "HOST-UUID", poolPolicy: PoolPolicy(sparseCapacityGiB: 2)))
        #expect(sibling.poolID == poolID)
        let poolURL = URL(fileURLWithPath: imagePath)
        #expect(try await engine.verifySubvolumeAbsent(inPoolImage: poolURL,
                                                       volumeUUID: volume.volumeUUID,
                                                       expectedContainerUUID: volume.containerUUID) == false)
        try await engine.release(volume, requireUnmounted: true, evidence: nil, beforeRelease: {})
        #expect(FileManager.default.fileExists(atPath: imagePath))
        #expect(try fixture.store.pool(id: pool.id)?.volumeUUIDs == [sibling.volumeUUID.uppercased()])
        #expect(try fixture.store.pools().count == 1)
        // Confirming absence after release must attach the pool image cleanly without
        // failing just because the deleted subvolume no longer exists.
        #expect(try await engine.verifySubvolumeAbsent(inPoolImage: poolURL,
                                                       volumeUUID: volume.volumeUUID,
                                                       expectedContainerUUID: volume.containerUUID) == true)

        // Releasing the last remaining subvolume removes the now-empty pool bundle and ledger.
        try await engine.release(sibling, requireUnmounted: true, evidence: nil, beforeRelease: {})
        #expect(!FileManager.default.fileExists(atPath: imagePath))
        #expect(try fixture.store.pool(id: pool.id) == nil)
        #expect(try fixture.store.pools().isEmpty)
        #expect(try await engine.verifySubvolumeAbsent(inPoolImage: poolURL,
                                                       volumeUUID: sibling.volumeUUID,
                                                       expectedContainerUUID: sibling.containerUUID) == true)
    }

    @Test("A pool member can be verified and mounted while its sibling stays mounted")
    func verifiesPoolMemberBesideMountedSibling() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let engine = SparseBundleBackend(store: fixture.store, disk: DiskUtility(administratorRunner: nil))
        func provision(_ name: String) async throws -> ProvisionedBackingVolume {
            try await engine.provision(BackingProvisionRequest(
                operationID: UUID(), volumeName: name, dataBytes: 16 * 1024 * 1024,
                strategy: .sharedPoolSparseBundle, destination: fixture.external,
                backingVolumeUUID: "HOST-UUID", poolPolicy: PoolPolicy(sparseCapacityGiB: 2)))
        }
        func verifyAndMount(_ volume: ProvisionedBackingVolume, _ name: String) async throws -> URL {
            let attached = try await engine.attach(volume, passphrase: nil)
            let report = try await engine.verifyBeforeMount(volume, device: attached.volumeDevice)
            #expect(report.status == .clean, "\(report.summary)")
            let mountPoint = fixture.root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: false)
            try await engine.mount(volume, at: mountPoint, requireOwnership: false)
            try Data(name.utf8).write(to: mountPoint.appendingPathComponent("payload"))
            return mountPoint
        }

        let first = try await provision("AppPortsFirst")
        defer { fixture.detachAll(attachedTo: first) }
        let firstMount = try await verifyAndMount(first, "first")
        let second = try await provision("AppPortsSecond")
        #expect(second.poolID == first.poolID)
        let secondMount = try await verifyAndMount(second, "second")
        #expect(DiskUtility.isMountPoint(firstMount) && DiskUtility.isMountPoint(secondMount))
        #expect(try Data(contentsOf: firstMount.appendingPathComponent("payload")) == Data("first".utf8))
        try await engine.unmount(at: secondMount, force: false)
        try await engine.unmount(at: firstMount, force: false)
    }

    @Test("Only a mounted sibling permits a live check, and a failed live check still blocks",
          arguments: [(false, Int32(0), BackingHealthReport.Status.dirty), (true, 0, .clean), (true, 1, .corrupt)])
    func liveCheckRequiresMountedSibling(siblingMounted: Bool, liveStatus: Int32, expected: BackingHealthReport.Status) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let image = fixture.external.appendingPathComponent("Pool.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: image, withIntermediateDirectories: false)
        let runner = IntegrityRunner(image: image, siblingMounted: siblingMounted, liveStatus: liveStatus)
        let engine = SparseBundleBackend(store: fixture.store, disk: DiskUtility(runner: runner, administratorRunner: nil), runner: runner)
        let volume = ProvisionedBackingVolume(engine: .sparseBundle, strategy: .sharedPoolSparseBundle,
                                              volumeUUID: UUID().uuidString, volumeName: "Member", imagePath: image.path, poolID: UUID())
        let report = try await engine.verifyBeforeMount(volume, device: "disk90s2")
        #expect(report.status == expected)
        #expect(runner.checks == [["-n", "/dev/disk90s2"]] + (siblingMounted ? [["-n", "-l", "/dev/disk90s2"]] : []))
    }

    @Test("A standalone AES-256 image attaches only with the right passphrase and is removed only after the barrier")
    func encryptedStandaloneEndToEnd() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let secret = "appports-e2e-passphrase"
        let runner = RecordingRunner(secret: secret)
        let disk = DiskUtility(runner: runner, administratorRunner: nil)
        let engine = SparseBundleBackend(store: fixture.store, disk: disk, runner: runner)

        let volume = try await engine.provision(BackingProvisionRequest(
            operationID: UUID(), volumeName: "AppPorts Secret", dataBytes: 32 * 1024 * 1024,
            strategy: .encryptedStandaloneSparseBundle, destination: fixture.external,
            backingVolumeUUID: "HOST-UUID", passphrase: secret, savePassphraseToKeychain: false,
            poolPolicy: PoolPolicy(sparseCapacityGiB: 1)))
        defer { fixture.detachAll(attachedTo: volume) }

        #expect(volume.strategy == .encryptedStandaloneSparseBundle)
        #expect(volume.isEncrypted)
        #expect(volume.poolID == nil)
        #expect(try fixture.store.pools().isEmpty)
        let imagePath = try #require(volume.imagePath)
        #expect(imagePath.contains("AppPorts-Secret-"))
        let bandSize = try #require(SparseBundleCommandSet.readBandSizeBytes(bundleURL: URL(fileURLWithPath: imagePath)))
        #expect(bandSize == 64 * 1024 * 1024)
        #expect(!runner.leaked)

        // No passphrase at all, and a wrong one, must both refuse.
        await #expect(throws: BackingVolumeError.self) { try await engine.attach(volume, passphrase: nil) }
        await #expect(throws: BackingVolumeError.self) { try await engine.attach(volume, passphrase: "wrong-passphrase") }
        #expect(!runner.leaked)

        let attached = try await engine.attach(volume, passphrase: secret)
        #expect(attached.volumeUUID.caseInsensitiveCompare(volume.volumeUUID) == .orderedSame)
        #expect(try await engine.verifyBeforeMount(volume, device: attached.volumeDevice).status == .clean)

        let mountPoint = fixture.root.appendingPathComponent("secret-mount")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: false)
        try await engine.mount(volume, at: mountPoint, requireOwnership: false)
        let payload = Data("encrypted round trip".utf8)
        try payload.write(to: mountPoint.appendingPathComponent("note.txt"))
        try await engine.unmount(at: mountPoint, force: false)

        // An attached image can never be compacted, and a live mount still
        // blocks a release: nothing may be torn down under a mount point.
        await #expect(throws: BackingVolumeError.self) { try await engine.reclaim(volume, passphrase: secret, progress: nil) }
        try await engine.mount(volume, at: mountPoint, requireOwnership: false)
        await #expect(throws: BackingVolumeError.self) {
            try await engine.release(volume, requireUnmounted: true, evidence: nil, beforeRelease: {})
        }
        try await engine.unmount(at: mountPoint, force: false)
        #expect(FileManager.default.fileExists(atPath: imagePath))

        try await engine.detach(volume, force: false)
        #expect(try await engine.reclaim(volume, passphrase: secret, progress: nil).afterBytes
            == SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: URL(fileURLWithPath: imagePath)))
        #expect(!runner.leaked)

        // An attached image with nothing mounted inside it must not dead-end a
        // cleanup or a rollback: the release detaches it and keeps the
        // authorization barrier intact.
        try await engine.attach(volume, passphrase: secret)
        let barrierReached = Flag()
        try await engine.release(volume, requireUnmounted: true, evidence: nil, beforeRelease: { barrierReached.set() })
        #expect(barrierReached.isSet)
        #expect(!FileManager.default.fileExists(atPath: imagePath))
        #expect(!runner.leaked)
    }

    @Test("An unreadable attachment inventory fails closed instead of proving the image detached",
          arguments: ["failed", "unreadable"])
    func unreadableInventoryFailsClosed(scenario: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SparseBundleFailClosed-\(UUID())")
        let image = root.appendingPathComponent("AppPorts-Demo.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: image, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let runner = FailingInventoryRunner(scenario: scenario)
        let engine = SparseBundleBackend(store: ContainerMountStore(fileURL: root.appendingPathComponent("state.plist")),
                                         disk: DiskUtility(runner: runner, administratorRunner: nil), runner: runner)
        let volume = ProvisionedBackingVolume(engine: .sparseBundle, strategy: .standaloneSparseBundle,
                                              volumeUUID: "VOLUME-UUID", volumeName: "Demo", imagePath: image.path)

        // Treating an unreadable inventory as "detached" would skip the
        // still-attached check and let a release delete a live image.
        await #expect(throws: BackingVolumeError.self) {
            try await engine.release(volume, requireUnmounted: true, evidence: nil, beforeRelease: {})
        }
        await #expect(throws: BackingVolumeError.self) { try await engine.attach(volume, passphrase: nil) }
        await #expect(throws: BackingVolumeError.self) { try await engine.reclaim(volume, passphrase: nil, progress: nil) }
        #expect(FileManager.default.fileExists(atPath: image.path))
    }

    @Test("A band size that is not the requested one fails provisioning instead of being silently accepted")
    func bandSizeMismatchIsFatal() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        // The image really is created on disk, but with a band size the engine
        // did not ask for: it must refuse rather than downgrade or retry.
        let runner = RecordingRunner(rewritingCreateBandSize: 8 * 1024)
        let engine = SparseBundleBackend(store: fixture.store, disk: DiskUtility(runner: runner, administratorRunner: nil),
                                         runner: runner)
        await #expect(throws: BackingVolumeError.self) {
            _ = try await engine.provision(BackingProvisionRequest(
                operationID: UUID(), volumeName: "Mismatch", dataBytes: 1024,
                strategy: .standaloneSparseBundle, destination: fixture.external,
                poolPolicy: PoolPolicy(sparseCapacityGiB: 1)))
        }
        // The rejected image is removed; nothing is left behind to be reused.
        let images = fixture.external.appendingPathComponent(SparseBundleBackend.imagesDirectoryName)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: images.path)) ?? []
        #expect(leftovers.isEmpty)
        #expect(try fixture.store.pools().isEmpty)
    }

    @Test("Empty pool retirement resolves relocated SMB shares and stays conservative when backing storage is offline")
    func resolveRetirementTargetRespectsNetworkSharesAndOfflineHosts() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        // 1. Relocated SMB share: resolves bundle via mounted share root + relative path.
        let smbMount = fixture.root.appendingPathComponent("Volumes/NAS-1", isDirectory: true)
        let smbBundle = smbMount.appendingPathComponent("AppPorts Volumes/AppPortsPool-1.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: smbBundle, withIntermediateDirectories: true)
        let smbFound = SparseBundleBackend.resolveRetirementTarget(
            imagePath: "/Volumes/NAS/AppPorts Volumes/AppPortsPool-1.sparsebundle",
            backingVolumeUUID: nil,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            networkShareURL: "smb://nas.local/Share",
            mountedShare: { _ in smbMount }
        )
        #expect(smbFound == .bundle(smbBundle))

        // 2. Offline SMB share: never touches raw path, stays `.hostOffline`.
        let smbOffline = SparseBundleBackend.resolveRetirementTarget(
            imagePath: smbBundle.path,
            backingVolumeUUID: nil,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            networkShareURL: "smb://nas.local/Share",
            mountedShare: { _ in nil }
        )
        #expect(smbOffline == .hostOffline)

        // 3. Local physical disk offline while another disk occupies the raw path: stays `.hostOffline`.
        let impostorDisk = fixture.root.appendingPathComponent("Volumes/USB", isDirectory: true)
        let impostorBundle = impostorDisk.appendingPathComponent("AppPorts Volumes/AppPortsPool-1.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: impostorBundle, withIntermediateDirectories: true)
        let localOffline = SparseBundleBackend.resolveRetirementTarget(
            imagePath: impostorBundle.path,
            backingVolumeUUID: "REAL-USB-UUID",
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            networkShareURL: nil,
            mountedVolumes: [impostorDisk],
            volumeUUID: { _ in "IMPOSTOR-USB-UUID" }
        )
        #expect(localOffline == .hostOffline)

        // 4. Local physical disk uniquely online and bundle already absent: reports `.hostOnlineBundleMissing`.
        let realDisk = fixture.root.appendingPathComponent("Volumes/USB-Real", isDirectory: true)
        try FileManager.default.createDirectory(at: realDisk, withIntermediateDirectories: true)
        let localMissing = SparseBundleBackend.resolveRetirementTarget(
            imagePath: "/Volumes/USB/AppPorts Volumes/AppPortsPool-1.sparsebundle",
            backingVolumeUUID: "REAL-USB-UUID",
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            networkShareURL: nil,
            mountedVolumes: [realDisk],
            volumeUUID: { $0 == realDisk ? "REAL-USB-UUID" : nil }
        )
        #expect(localMissing == .hostOnlineBundleMissing)
    }

    // MARK: - Helpers

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        var isSet: Bool {
            lock.lock(); defer { lock.unlock() }
            return value
        }

        func set() {
            lock.lock()
            value = true
            lock.unlock()
        }
    }

    private final class RecordingRunner: ShellCommandRunning, @unchecked Sendable {
        private let inner = ProcessCommandRunner()
        private let secret: String?
        private let rewritingCreateBandSize: Int?
        private let lock = NSLock()
        private var leakedSecret = false

        init(secret: String? = nil, rewritingCreateBandSize: Int? = nil) {
            self.secret = secret
            self.rewritingCreateBandSize = rewritingCreateBandSize
        }

        /// True when any argument vector carried the passphrase.
        var leaked: Bool {
            lock.lock(); defer { lock.unlock() }
            return leakedSecret
        }

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            try await inner.run(executable: executable, arguments: rewritten(arguments), timeout: timeout)
        }

        func run(executable: String, arguments: [String], standardInput: Data, timeout: TimeInterval) async throws -> ShellCommandResult {
            try await inner.run(executable: executable, arguments: rewritten(arguments),
                                standardInput: standardInput, timeout: timeout)
        }

        private func rewritten(_ arguments: [String]) -> [String] {
            record(arguments)
            guard let rewritingCreateBandSize, arguments.first == "create" else { return arguments }
            return arguments.map { $0.hasPrefix("sparse-band-size=") ? "sparse-band-size=\(rewritingCreateBandSize)" : $0 }
        }

        private func record(_ arguments: [String]) {
            guard let secret, !secret.isEmpty else { return }
            lock.lock()
            if arguments.contains(where: { $0.contains(secret) }) { leakedSecret = true }
            lock.unlock()
        }
    }

    /// The offline check always fails; the live check returns the configured status.
    private final class IntegrityRunner: ShellCommandRunning, @unchecked Sendable {
        private let image: URL
        private let siblingMounted: Bool
        private let liveStatus: Int32
        private let lock = NSLock()
        private var recorded: [[String]] = []
        var checks: [[String]] { lock.withLock { recorded } }

        init(image: URL, siblingMounted: Bool, liveStatus: Int32) {
            self.image = image
            self.siblingMounted = siblingMounted
            self.liveStatus = liveStatus
        }

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            if executable == SparseBundleCommandSet.fsckAPFSPath {
                lock.withLock { recorded.append(arguments) }
                let live = arguments.contains("-l")
                return ShellCommandResult(status: live ? liveStatus : 1, standardOutput: Data(),
                                          standardError: Data((live ? "volume is corrupt" : "check refused").utf8), timedOut: false)
            }
            let plist: [String: Any]
            if arguments == SparseBundleCommandSet.infoArguments {
                plist = ["images": [["image-path": image.path, "system-entities": [
                    ["dev-entry": "/dev/disk89"],
                    ["dev-entry": "/dev/disk90s1", "volume-kind": "apfs"],
                    ["dev-entry": "/dev/disk90s2", "volume-kind": "apfs"]
                ]]]]
            } else {
                let device = try #require(arguments.last)
                var info: [String: Any] = ["DeviceIdentifier": device, "VolumeUUID": UUID().uuidString, "FilesystemType": "apfs"]
                if device == "disk90s1", siblingMounted { info["MountPoint"] = "/private/tmp/sibling" }
                plist = info
            }
            return ShellCommandResult(status: 0, standardOutput: try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
                                      standardError: Data(), timedOut: false)
        }
    }

    private struct FailingInventoryRunner: ShellCommandRunning {
        let scenario: String

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            guard arguments == SparseBundleCommandSet.infoArguments else {
                return ShellCommandResult(status: 0, standardOutput: Data(), standardError: Data(), timedOut: false)
            }
            if scenario == "failed" {
                return ShellCommandResult(status: 1, standardOutput: Data(),
                                          standardError: Data("hdiutil: unavailable".utf8), timedOut: false)
            }
            return ShellCommandResult(status: 0, standardOutput: Data("not a property list".utf8),
                                      standardError: Data(), timedOut: false)
        }

        func run(executable: String, arguments: [String], standardInput: Data,
                 timeout: TimeInterval) async throws -> ShellCommandResult {
            ShellCommandResult(status: 0, standardOutput: Data(), standardError: Data(), timedOut: false)
        }
    }

    private struct Fixture {
        let root: URL
        let external: URL
        let file: URL
        let store: ContainerMountStore

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("SparseBundle-\(UUID())").resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            external = root.appendingPathComponent("external", isDirectory: true)
            try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
            file = root.appendingPathComponent("state.plist")
            store = ContainerMountStore(fileURL: file)
        }

        /// Best-effort teardown that only ever touches images this test created.
        func detachAll(attachedTo volume: ProvisionedBackingVolume) {
            guard let imagePath = volume.imagePath else { return }
            let target = SparseBundleBackend.resolvedPath(URL(fileURLWithPath: imagePath))
            guard let data = Self.capture(SparseBundleCommandSet.hdiutilPath, SparseBundleCommandSet.infoArguments),
                  let plist = SparseBundleCommandSet.propertyList(data),
                  let images = plist["images"] as? [[String: Any]] else { return }
            for image in images {
                guard let path = image["image-path"] as? String,
                      SparseBundleBackend.resolvedPath(URL(fileURLWithPath: path)) == target,
                      let entities = image["system-entities"] as? [[String: Any]],
                      let wholeDisk = SparseBundleCommandSet.deviceIdentifier(entities.first?["dev-entry"]) else { continue }
                _ = Self.capture(SparseBundleCommandSet.hdiutilPath, ["detach", wholeDisk, "-force"])
            }
        }

        private static func capture(_ executable: String, _ arguments: [String]) -> Data? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return data
        }

        func remove() {
            for candidate in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                var info = stat()
                if lstat(candidate.path, &info) == 0, info.st_flags & UInt32(UF_IMMUTABLE) != 0 {
                    _ = lchflags(candidate.path, info.st_flags & ~UInt32(UF_IMMUTABLE))
                }
                if let contents = try? FileManager.default.contentsOfDirectory(at: candidate, includingPropertiesForKeys: nil) {
                    for nested in contents {
                        var nestedInfo = stat()
                        if lstat(nested.path, &nestedInfo) == 0, nestedInfo.st_flags & UInt32(UF_IMMUTABLE) != 0 {
                            _ = lchflags(nested.path, nestedInfo.st_flags & ~UInt32(UF_IMMUTABLE))
                        }
                        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: nested.path)
                    }
                }
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: candidate.path)
            }
            try? FileManager.default.removeItem(at: root)
        }
    }
}
