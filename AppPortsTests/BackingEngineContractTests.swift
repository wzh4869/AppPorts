import Darwin
import Foundation
import Testing
@testable import AppPorts

/// Contract-level guarantees of the dual-engine backing layer: legacy journals
/// keep decoding, schema 14 is the only way to persist a pool or a sparsebundle
/// mount record, and the physical APFS engine still issues the historical
/// command sequence.
struct BackingEngineContractTests {

    // MARK: - Backward-compatible decoding

    @Test("Records written before the backing layer decode as physical APFS subvolumes")
    func legacyRecordsDecodeAsPhysicalAPFS() throws {
        let mount = Fixture.mount(leaf: "Legacy")
        let encoded = try PropertyListEncoder().encode(mount)
        let decoded = try PropertyListDecoder().decode(ContainerMountRecord.self, from: encoded)
        #expect(decoded.backingEngine == nil)
        #expect(decoded.imagePath == nil)
        #expect(decoded.poolID == nil)
        #expect(decoded.imageHealth == nil)
        #expect(decoded.effectiveBackingEngine == .apfsSubvolume)
        let volume = decoded.provisionedBackingVolume
        #expect(volume.engine == .apfsSubvolume)
        #expect(volume.strategy == .apfsSubvolume)
        #expect(volume.imagePath == nil)
        #expect(volume.poolID == nil)
        #expect(volume.isEncrypted == false)
        #expect(decoded.schemaVersion == ContainerMountRecord.currentSchemaVersion)
        #expect(ContainerMountRecord.currentSchemaVersion == 1)

        var transfer = Fixture.transfer()
        transfer.backingEngine = nil
        let transferData = try PropertyListEncoder().encode(transfer)
        let restored = try PropertyListDecoder().decode(DataTransferRecord.self, from: transferData)
        #expect(restored.backingEngine == nil)
        #expect(restored.poolID == nil)
    }

    @Test("A sparsebundle record keeps every backing fact through a round trip")
    func sparseRecordRoundTrip() throws {
        var mount = Fixture.mount(leaf: "Sparse", volume: "VOLUME-SPARSE")
        mount.backingEngine = .sparseBundle
        mount.imagePath = "/Volumes/Ext/AppPorts Volumes/AppPorts-Demo.sparsebundle"
        mount.imageRelativePath = "AppPorts Volumes/AppPorts-Demo.sparsebundle"
        mount.backingVolumeUUID = "HOST-UUID"
        mount.poolID = nil
        mount.imageHealth = .dirty
        let decoded = try PropertyListDecoder().decode(ContainerMountRecord.self,
                                                       from: try PropertyListEncoder().encode(mount))
        #expect(decoded == mount)
        let volume = decoded.provisionedBackingVolume
        #expect(volume.engine == .sparseBundle)
        #expect(volume.strategy == .standaloneSparseBundle)
        #expect(volume.isEncrypted == false)
        #expect(volume.backingVolumeUUID == "HOST-UUID")

        mount.isEncrypted = true
        let encrypted = try PropertyListDecoder().decode(ContainerMountRecord.self,
                                                         from: try PropertyListEncoder().encode(mount))
        #expect(encrypted.provisionedBackingVolume.strategy == .encryptedStandaloneSparseBundle)
        #expect(encrypted.provisionedBackingVolume.isEncrypted)

        mount.isEncrypted = nil
        mount.poolID = UUID()
        let pooled = try PropertyListDecoder().decode(ContainerMountRecord.self,
                                                      from: try PropertyListEncoder().encode(mount))
        #expect(pooled.provisionedBackingVolume.strategy == .sharedPoolSparseBundle)
    }

    // MARK: - Schema 13 / 14 / 15

    @Test("Schema 13 journals still load and upgrade to 14 only when a backing fact appears")
    func schema13StaysReadable() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let bytes = try PropertyListSerialization.data(fromPropertyList: [
            "schemaVersion": 13, "mounts": [], "cleanups": [], "transfers": [], "manualMountPauses": [:]
        ], format: .binary, options: 0)
        try bytes.write(to: fixture.file)
        #expect(try fixture.store.recordsStrict().isEmpty)
        #expect(try fixture.store.pools().isEmpty)
        #expect(try Data(contentsOf: fixture.file) == bytes)
        try fixture.store.upsertPool(Fixture.pool(index: 1, root: fixture.root))
        let upgraded = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: fixture.file), format: nil) as? [String: Any])
        #expect(upgraded["schemaVersion"] as? Int == 14)
    }

    @Test("A schema 14 journal without pools reads and writes unchanged")
    func schema14WithoutPools() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mount = Fixture.mount(leaf: "Plain", root: fixture.root)
        let encoded = try PropertyListSerialization.propertyList(
            from: PropertyListEncoder().encode(mount), format: nil)
        let bytes = try PropertyListSerialization.data(fromPropertyList: [
            "schemaVersion": 14, "mounts": [encoded], "cleanups": [], "transfers": [], "pools": []
        ], format: .binary, options: 0)
        try bytes.write(to: fixture.file)
        #expect(try fixture.store.recordsStrict() == [mount])
        #expect(try fixture.store.pools().isEmpty)
        #expect(try Data(contentsOf: fixture.file) == bytes)
        let other = Fixture.mount(leaf: "Plain2", root: fixture.root, volume: "VOLUME-B")
        try fixture.store.upsert(other)
        #expect(try fixture.store.recordsStrict() == [mount, other])
        let object = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: fixture.file), format: nil) as? [String: Any])
        #expect(object["schemaVersion"] as? Int == 14)
        #expect((object["pools"] as? [Any])?.isEmpty == true)
    }

    @Test("A schema 14 journal with a pool and its subvolume validates as one unit")
    func schema14WithPool() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var mount = Fixture.mount(leaf: "Pooled", root: fixture.root, volume: "SUBVOLUME-1")
        mount.backingEngine = .sparseBundle
        mount.imagePath = fixture.root.appendingPathComponent("AppPortsPool-1.sparsebundle").path
        mount.imageRelativePath = "AppPortsPool-1.sparsebundle"
        mount.backingVolumeUUID = "HOST-UUID"
        let pool = Fixture.pool(index: 1, root: fixture.root, volumeUUIDs: ["SUBVOLUME-1"])
        mount.poolID = pool.id
        mount.imageHealth = .clean
        try fixture.store.upsertPool(pool)
        try fixture.store.upsert(mount)
        #expect(try fixture.store.pools() == [pool])
        #expect(try fixture.store.pool(id: pool.id) == pool)
        #expect(try fixture.store.recordsStrict() == [mount])
        let reopened = ContainerMountStore(fileURL: fixture.file)
        #expect(try reopened.pools() == [pool])
        try reopened.updatePoolHealth(.maintenance, forPoolID: pool.id)
        #expect(try reopened.pool(id: pool.id)?.healthState == .maintenance)
        try reopened.updateImageHealth(.maintenance, forVolumeUUID: mount.volumeUUID)
        #expect(try reopened.recordsStrict().first?.imageHealth == .maintenance)
        let object = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: fixture.file), format: nil) as? [String: Any])
        #expect(object["schemaVersion"] as? Int == 14)
        try reopened.remove(mountPointPath: mount.mountPointPath)
        try reopened.removePool(id: pool.id)
        #expect(try reopened.pools().isEmpty)
        #expect(throws: ContainerMountStore.StoreError.self) { try reopened.removePool(id: pool.id) }
    }

    @Test("A pool that still owns a recorded volume cannot be removed", arguments: ["pool", "volume"])
    func poolRemovalRefusesWhileOwned(_ scenario: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var mount = Fixture.mount(leaf: "Owned", root: fixture.root, volume: "SUBVOLUME-1")
        mount.backingEngine = .sparseBundle
        mount.imagePath = fixture.root.appendingPathComponent("AppPortsPool-1.sparsebundle").path
        mount.imageRelativePath = "AppPortsPool-1.sparsebundle"
        mount.backingVolumeUUID = "HOST-UUID"
        let pool = Fixture.pool(index: 1, root: fixture.root, volumeUUIDs: ["SUBVOLUME-1"])
        mount.poolID = pool.id
        try fixture.store.upsertPool(pool)
        try fixture.store.upsert(mount)
        #expect(throws: ContainerMountStore.StoreError.self) { try fixture.store.removePool(id: pool.id) }
        if scenario == "volume" {
            try fixture.store.remove(mountPointPath: mount.mountPointPath)
            try fixture.store.removePool(id: pool.id)
            #expect(try fixture.store.pools().isEmpty)
        }
    }

    @Test("Schema 16 is refused and the journal bytes survive untouched")
    func futureSchemaRejected() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let bytes = try PropertyListSerialization.data(fromPropertyList: [
            "schemaVersion": 16, "mounts": [], "cleanups": [], "transfers": [], "pools": []
        ], format: .binary, options: 0)
        try bytes.write(to: fixture.file)
        #expect(throws: ContainerMountStore.StoreError.self) { try fixture.store.recordsStrict() }
        #expect(throws: ContainerMountStore.StoreError.self) { try fixture.store.pools() }
        #expect(throws: ContainerMountStore.StoreError.self) { try fixture.store.upsertPool(Fixture.pool(index: 1, root: fixture.root)) }
        #expect(try Data(contentsOf: fixture.file) == bytes)
    }

    // MARK: - Pool and sparse record validation

    @Test("A sparsebundle mount record below schema 14 is rejected without rewriting the journal")
    func sparseRecordRequiresSchema14() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var mount = Fixture.mount(leaf: "Sparse", root: fixture.root, volume: "SUBVOLUME-1")
        mount.backingEngine = .sparseBundle
        mount.imagePath = fixture.root.appendingPathComponent("AppPorts-1.sparsebundle").path
        mount.imageRelativePath = "AppPorts-1.sparsebundle"
        mount.backingVolumeUUID = "HOST-UUID"
        let encoded = try PropertyListSerialization.propertyList(
            from: PropertyListEncoder().encode(mount), format: nil)
        let bytes = try PropertyListSerialization.data(fromPropertyList: [
            "schemaVersion": 13, "mounts": [encoded], "cleanups": [], "transfers": []
        ], format: .binary, options: 0)
        try bytes.write(to: fixture.file)
        #expect(throws: ContainerMountStore.StoreError.self) { try fixture.store.recordsStrict() }
        #expect(try Data(contentsOf: fixture.file) == bytes)
    }

    @Test("A sparsebundle record missing its image or host identity is rejected")
    func sparseRecordRequiresImageFacts() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let base = Fixture.mount(leaf: "Base", root: fixture.root, volume: "BASE-VOLUME")
        try fixture.store.upsert(base)
        for scenario in ["no-image", "relative-image", "no-host"] {
            var mount = Fixture.mount(leaf: "Sparse", root: fixture.root, volume: "SUBVOLUME-1")
            mount.backingEngine = .sparseBundle
            mount.imagePath = fixture.root.appendingPathComponent("AppPorts-1.sparsebundle").path
            mount.imageRelativePath = "AppPorts-1.sparsebundle"
            mount.backingVolumeUUID = "HOST-UUID"
            switch scenario {
            case "no-image":
                mount.imagePath = nil
                mount.imageRelativePath = nil
            case "relative-image":
                mount.imagePath = "AppPorts-1.sparsebundle"
            default:
                mount.backingVolumeUUID = ""
            }
            #expect(throws: ContainerMountStore.StoreError.self) { try fixture.store.upsert(mount) }
        }
        #expect(try fixture.store.recordsStrict() == [base])
    }

    @Test("A pooled record must be covered by its own pool ledger")
    func pooledRecordRequiresLedgerCoverage() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var mount = Fixture.mount(leaf: "Pooled", root: fixture.root, volume: "SUBVOLUME-1")
        mount.backingEngine = .sparseBundle
        mount.imagePath = fixture.root.appendingPathComponent("AppPortsPool-1.sparsebundle").path
        mount.imageRelativePath = "AppPortsPool-1.sparsebundle"
        mount.backingVolumeUUID = "HOST-UUID"
        let pool = Fixture.pool(index: 1, root: fixture.root, volumeUUIDs: ["OTHER-SUBVOLUME"])
        mount.poolID = pool.id
        try fixture.store.upsertPool(pool)
        #expect(throws: ContainerMountStore.StoreError.self) { try fixture.store.upsert(mount) }
        #expect(try fixture.store.recordsStrict().isEmpty)
    }

    @Test("Two unrelated records may not share one sparsebundle image", arguments: ["different-pool", "standalone"])
    func unrelatedRecordsCannotShareAnImage(_ scenario: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let image = fixture.root.appendingPathComponent("AppPortsPool-1.sparsebundle").path
        func sparse(_ leaf: String, volume: String) -> ContainerMountRecord {
            var record = Fixture.mount(leaf: leaf, root: fixture.root, volume: volume)
            record.backingEngine = .sparseBundle
            record.imagePath = image
            record.imageRelativePath = "AppPortsPool-1.sparsebundle"
            record.backingVolumeUUID = "HOST-UUID"
            return record
        }
        let first = sparse("A", volume: "SUBVOLUME-1")
        try fixture.store.upsert(first)
        var second = sparse("B", volume: "SUBVOLUME-2")
        switch scenario {
        case "different-pool":
            let pool = Fixture.pool(index: 1, root: fixture.root, volumeUUIDs: ["SUBVOLUME-1", "SUBVOLUME-2"])
            second.poolID = pool.id
            // Only one pool may exist, and its image must not overlap the first record's image.
            try fixture.store.upsertPool(pool)
        default:
            second.poolID = nil
        }
        #expect(throws: ContainerMountStore.StoreError.self) { try fixture.store.upsert(second) }
    }

    @Test("Invalid pool ledgers are refused without rewriting the journal",
           arguments: ["duplicate-id", "index", "path", "lowercase", "overlap"])
    func invalidPoolLedgersRefused(_ scenario: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = Fixture.pool(index: 1, root: fixture.root, volumeUUIDs: ["SUBVOLUME-1"])
        let distinct = BackingPoolRecord(poolIndex: 2,
                                         imagePath: fixture.root.appendingPathComponent("AppPortsPool-2.sparsebundle").path,
                                         imageRelativePath: "AppPortsPool-2.sparsebundle",
                                         backingVolumeUUID: "HOST-UUID",
                                         volumeUUIDs: ["SUBVOLUME-2"])
        var brokenFirst = first
        var brokenSecond = distinct
        switch scenario {
        case "duplicate-id":
            brokenSecond = BackingPoolRecord(id: first.id, poolIndex: 2,
                                             imagePath: distinct.imagePath,
                                             imageRelativePath: distinct.imageRelativePath,
                                             backingVolumeUUID: "HOST-UUID",
                                             volumeUUIDs: ["SUBVOLUME-2"])
        case "index":
            brokenFirst.poolIndex = 0
        case "path":
            brokenFirst.imagePath = "AppPortsPool-1.sparsebundle"
        case "lowercase":
            brokenFirst.volumeUUIDs = ["subvolume-1"]
        default:
            brokenSecond.imagePath = first.imagePath + "/nested"
        }
        let encoded = [brokenFirst, brokenSecond].map {
            try! PropertyListSerialization.propertyList(from: PropertyListEncoder().encode($0), format: nil)
        }
        let bytes = try PropertyListSerialization.data(fromPropertyList: [
            "schemaVersion": 14, "mounts": [], "cleanups": [], "transfers": [], "pools": encoded
        ], format: .binary, options: 0)
        try bytes.write(to: fixture.file)
        #expect(throws: ContainerMountStore.StoreError.self) { try fixture.store.pools() }
        #expect(try Data(contentsOf: fixture.file) == bytes)
    }

    // MARK: - Physical APFS zero regression

    @Test("The physical engine issues the historical diskutil sequence and never compacts")
    func physicalEngineCommandSequence() async throws {
        let runner = RecordingRunner()
        let disk = DiskUtility(runner: runner, administratorRunner: nil)
        let engine = APFSSubvolumeBackend(disk: disk, runner: runner)
        #expect(engine.kind == .apfsSubvolume)
        let volume = ProvisionedBackingVolume(engine: .apfsSubvolume, strategy: .apfsSubvolume,
                                              volumeUUID: "VOLUME-A", volumeName: "Demo")
        let mountPoint = URL(fileURLWithPath: "/tmp/appports-physical-mount")
        try await engine.mount(volume, at: mountPoint, requireOwnership: false)
        try await engine.unmount(at: mountPoint, force: false)
        try await engine.unmount(at: mountPoint, force: true)
        try await engine.detach(volume, force: false)
        #expect(runner.calls == [
            .init(executable: DiskUtility.diskutilPath,
                  arguments: ["mount", "nobrowse", "-mountPoint", mountPoint.path, "-mountOptions", "noowners", "VOLUME-A"]),
            .init(executable: DiskUtility.diskutilPath, arguments: ["unmount", mountPoint.path]),
            .init(executable: DiskUtility.diskutilPath, arguments: ["unmount", "force", mountPoint.path])
        ])
        let evaluation = try await engine.evaluateCompactNeed(volume, logicalUsedBytes: 4 * 1024 * 1024 * 1024)
        #expect(evaluation.shouldCompact == false)
        #expect(evaluation.reclaimableBytes == 0)
        await #expect(throws: BackingVolumeError.self) { try await engine.reclaim(volume, passphrase: nil, progress: nil) }
        await #expect(throws: BackingVolumeError.self) {
            try await engine.provision(BackingProvisionRequest(operationID: UUID(), volumeName: "Demo",
                                                               dataBytes: 1, strategy: .sharedPoolSparseBundle,
                                                               destination: URL(fileURLWithPath: "/tmp")))
        }
    }

    @Test("Read-only integrity results map onto the shared health vocabulary")
    func healthReportClassification() {
        func result(status: Int32, output: String = "", timedOut: Bool = false) -> ShellCommandResult {
            ShellCommandResult(status: status, standardOutput: Data(output.utf8), standardError: Data(),
                               timedOut: timedOut)
        }
        #expect(APFSSubvolumeBackend.healthReport(toolUsed: "fsck_apfs", result: result(status: 0)).status == .clean)
        #expect(APFSSubvolumeBackend.healthReport(toolUsed: "fsck_apfs", result: result(status: 1, output: "needs repair")).status == .dirty)
        #expect(APFSSubvolumeBackend.healthReport(toolUsed: "fsck_apfs", result: result(status: 1, output: "volume is corrupt")).status == .corrupt)
        #expect(APFSSubvolumeBackend.healthReport(toolUsed: "fsck_apfs", result: result(status: 0, timedOut: true)).status == .unreadable)
    }

    // MARK: - Runtime defaults

    @Test("Runtime defaults fall back to nil and reset cleanly")
    func runtimeDefaultsReset() {
        let defaults = BackingEngineRuntimeDefaults.shared
        defer { defaults.resetForTesting() }
        defaults.resetForTesting()
        #expect(defaults.makeRouter() == nil)
        #expect(defaults.makeRedLineValidator() == nil)
        #expect(defaults.makePassphraseProvider() == nil)
        #expect(defaults.makeSparseBundleEngine(store: .shared, disk: DiskUtility(administratorRunner: nil)) == nil)
    }

    // MARK: - Idle reclamation and stale maintenance

    @Test("Idle reclamation never reads an unmeasured baseline as zero")
    func idleReclamationSkipsUnmeasuredUsage() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let engine = ReclaimEngine()
        var standalone = Fixture.sparseMount(leaf: "Unmeasured", root: fixture.root, volume: "SUBVOLUME-1")
        standalone.imageHealth = .clean
        let pool = Fixture.pool(index: 1, root: fixture.root, volumeUUIDs: ["SUBVOLUME-2"])
        var pooled = Fixture.sparseMount(leaf: "UnmeasuredPooled", root: fixture.root, volume: "SUBVOLUME-2",
                                         image: "AppPortsPool-1.sparsebundle", poolID: pool.id)
        pooled.imageHealth = .clean
        try fixture.store.upsertPool(pool)
        try fixture.store.upsert(standalone)
        try fixture.store.upsert(pooled)
        #expect(standalone.lastKnownLogicalUsedBytes == nil)
        #expect(pool.lastKnownLogicalUsedBytes == nil)

        let reports = await OperationMaintenance.runIdleSparseBundleCompactIfNeeded(
            store: fixture.store, engine: engine, passphraseProvider: nil, lock: fixture.lock)

        #expect(reports.isEmpty)
        #expect(engine.evaluations.isEmpty)
        #expect(engine.reclaims.isEmpty)
        #expect(try fixture.store.recordsStrict().map(\.imageHealth) == [.clean, .clean])
    }

    @Test("A successful compaction proves nothing about the file system", arguments: [SparseBundleHealthState.dirty, .clean])
    func idleReclamationKeepsHealthFidelity(priorHealth: SparseBundleHealthState) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let engine = ReclaimEngine()
        var record = Fixture.sparseMount(leaf: "Measured", root: fixture.root, volume: "SUBVOLUME-1")
        record.imageHealth = priorHealth
        record.lastKnownLogicalUsedBytes = 2 * 1024 * 1024 * 1024
        try fixture.store.upsert(record)

        let reports = await OperationMaintenance.runIdleSparseBundleCompactIfNeeded(
            store: fixture.store, engine: engine, passphraseProvider: nil, lock: fixture.lock)

        #expect(reports.count == 1)
        #expect(engine.evaluations == [Int64(2) * 1024 * 1024 * 1024])
        #expect(engine.reclaims.map(\.volumeUUID) == ["SUBVOLUME-1"])
        // Compaction moves bands around; only a repair may clear a dirty image.
        #expect(try fixture.store.recordsStrict().first?.imageHealth == priorHealth)
    }

    @Test("A force-killed maintenance state is reset before the idle pass decides anything")
    func idleReclamationReconcilesStaleMaintenance() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let engine = ReclaimEngine()
        var record = Fixture.sparseMount(leaf: "Killed", root: fixture.root, volume: "SUBVOLUME-1")
        record.imageHealth = .maintenance
        record.lastKnownLogicalUsedBytes = 2 * 1024 * 1024 * 1024
        try fixture.store.upsert(record)

        _ = await OperationMaintenance.runIdleSparseBundleCompactIfNeeded(
            store: fixture.store, engine: engine, passphraseProvider: nil, lock: fixture.lock)

        #expect(try fixture.store.recordsStrict().first?.imageHealth == .dirty)
        #expect(engine.reclaims.map(\.volumeUUID) == ["SUBVOLUME-1"])
    }

    @Test("Leftover maintenance states are reset to dirty on both ledgers")
    func staleMaintenanceStatesResetToDirty() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let pool = Fixture.pool(index: 1, root: fixture.root, volumeUUIDs: ["SUBVOLUME-1"])
        var record = Fixture.sparseMount(leaf: "Stale", root: fixture.root, volume: "SUBVOLUME-1",
                                         image: "AppPortsPool-1.sparsebundle", poolID: pool.id)
        record.imageHealth = .maintenance
        try fixture.store.upsertPool(pool)
        try fixture.store.upsert(record)
        try fixture.store.updatePoolHealth(.maintenance, forPoolID: pool.id)

        #expect(try fixture.store.reconcileStaleMaintenanceStates() == 2)
        #expect(try fixture.store.pool(id: pool.id)?.healthState == .dirty)
        #expect(try fixture.store.recordsStrict().first?.imageHealth == .dirty)
        #expect(try fixture.store.reconcileStaleMaintenanceStates() == 0)
    }

    @Test("A measured usage baseline round-trips and an unmeasured one stays nil")
    func usageBaselineRoundTrip() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var record = Fixture.sparseMount(leaf: "Usage", root: fixture.root, volume: "SUBVOLUME-1")
        record.imageHealth = .clean
        #expect(record.lastKnownLogicalUsedBytes == nil)
        try fixture.store.upsert(record)
        #expect(try fixture.store.recordsStrict().first?.lastKnownLogicalUsedBytes == nil)

        try fixture.store.updateLastKnownLogicalUsedBytes(4 * 1024 * 1024 * 1024, forVolumeUUID: record.volumeUUID)
        #expect(try fixture.store.recordsStrict().first?.lastKnownLogicalUsedBytes == 4 * 1024 * 1024 * 1024)
        try fixture.store.updateLastKnownLogicalUsedBytes(nil, forVolumeUUID: record.volumeUUID)
        #expect(try fixture.store.recordsStrict().first?.lastKnownLogicalUsedBytes == nil)
        #expect(throws: ContainerMountStore.StoreError.self) {
            try fixture.store.updateLastKnownLogicalUsedBytes(1, forVolumeUUID: "MISSING")
        }
    }

    @Test("A journal naming a sparsebundle transfer reaches schema 14 before any mount record exists")
    func sparseTransferForcesBackingSchema() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var physical = Fixture.transfer()
        physical.backingEngine = nil
        try fixture.store.beginTransfer(physical)
        #expect(try schemaVersion(of: fixture.file) == 3)

        physical.backingEngine = .sparseBundle
        try fixture.store.updateTransfer(physical)
        #expect(try schemaVersion(of: fixture.file) == 14)

        var pooled = Fixture.transfer(leaf: "B")
        pooled.poolID = UUID()
        try fixture.store.beginTransfer(pooled)
        #expect(try schemaVersion(of: fixture.file) == 14)
    }

    private func schemaVersion(of file: URL) throws -> Int {
        let object = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: file), format: nil) as? [String: Any])
        return try #require(object["schemaVersion"] as? Int)
    }

    // MARK: - Local volume relocation

    @Test("A renamed host disk resolves a volume-root-relative sparsebundle image")
    func relocatedVolumeRootRelativeImage() throws {
        let fixture = try RelocationFixture()
        defer { fixture.remove() }
        let expected = fixture.makeBundle(relative: "AppPorts Volumes/App-Pool.sparsebundle")

        let resolved = SparseBundleBackend.resolveLocalImageURL(
            imagePath: "/Volumes/OLD-USB/AppPorts Volumes/App-Pool.sparsebundle",
            backingVolumeUUID: "USB-UUID",
            imageRelativePath: "AppPorts Volumes/App-Pool.sparsebundle",
            mountedVolumes: [fixture.volumeRoot],
            volumeUUID: fixture.identifier)
        #expect(resolved?.standardizedFileURL.path == expected.standardizedFileURL.path)
    }

    @Test("A pre-Build-146 destination-relative record still finds its image after a rename")
    func relocatedLegacyDestinationRelativeImage() throws {
        let fixture = try RelocationFixture()
        defer { fixture.remove() }
        // Legacy record: `imageRelativePath` was relative to the chosen folder,
        // while `imagePath` carried the whole `/Volumes/<name>/...` tail.
        let expected = fixture.makeBundle(relative: "AppPortsData/AppPorts Volumes/App.sparsebundle")

        let resolved = SparseBundleBackend.resolveLocalImageURL(
            imagePath: "/Volumes/OLD-USB/AppPortsData/AppPorts Volumes/App.sparsebundle",
            backingVolumeUUID: "USB-UUID",
            imageRelativePath: "AppPorts Volumes/App.sparsebundle",
            mountedVolumes: [fixture.volumeRoot],
            volumeUUID: fixture.identifier)
        #expect(resolved?.standardizedFileURL.path == expected.standardizedFileURL.path)
    }

    @Test("A foreign disk that took the recorded path is never read in place of the image")
    func relocationNeverFallsBackToForeignDisk() throws {
        let fixture = try RelocationFixture()
        defer { fixture.remove() }
        // The recorded UUID disk is mounted (renamed) but holds no image; the
        // stale path exists on a different disk with a different UUID.
        let foreignRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ForeignUSB-\(UUID())")
        try FileManager.default.createDirectory(at: foreignRoot.appendingPathComponent("App.sparsebundle"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: foreignRoot) }
        let stalePath = foreignRoot.appendingPathComponent("App.sparsebundle").path

        let resolved = SparseBundleBackend.resolveLocalImageURL(
            imagePath: stalePath,
            backingVolumeUUID: "USB-UUID",
            imageRelativePath: "App.sparsebundle",
            mountedVolumes: [fixture.volumeRoot],
            volumeUUID: { url in
                url.standardizedFileURL.path == fixture.volumeRoot.standardizedFileURL.path
                    ? "usb-uuid" : "foreign-uuid"
            })
        #expect(resolved == nil)
    }

    @Test("Ambiguous clone disks make the image unresolvable instead of guessed")
    func relocationRefusesAmbiguousClones() throws {
        let fixture = try RelocationFixture()
        defer { fixture.remove() }
        let expected = fixture.makeBundle(relative: "App.sparsebundle")
        let cloneRoot = FileManager.default.temporaryDirectory.appendingPathComponent("CloneUSB-\(UUID())")
        try FileManager.default.createDirectory(at: cloneRoot.appendingPathComponent("App.sparsebundle"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cloneRoot) }

        let resolved = SparseBundleBackend.resolveLocalImageURL(
            imagePath: nil,
            backingVolumeUUID: "USB-UUID",
            imageRelativePath: "App.sparsebundle",
            mountedVolumes: [fixture.volumeRoot, cloneRoot],
            volumeUUID: { _ in "usb-uuid" })
        #expect(FileManager.default.fileExists(atPath: expected.path))
        #expect(resolved == nil)
    }

    @Test("Without a host UUID only an existing direct image resolves")
    func directResolutionWithoutHostUUID() throws {
        let fixture = try RelocationFixture()
        defer { fixture.remove() }
        let expected = fixture.makeBundle(relative: "App.sparsebundle")

        #expect(SparseBundleBackend.resolveLocalImageURL(
            imagePath: expected.path, backingVolumeUUID: nil, imageRelativePath: nil, mountedVolumes: [],
            volumeUUID: { _ in nil })?.standardizedFileURL.path == expected.standardizedFileURL.path)
        #expect(SparseBundleBackend.resolveLocalImageURL(
            imagePath: expected.path, backingVolumeUUID: "", imageRelativePath: nil, mountedVolumes: [],
            volumeUUID: { _ in nil })?.standardizedFileURL.path == expected.standardizedFileURL.path)
        #expect(SparseBundleBackend.resolveLocalImageURL(
            imagePath: fixture.root.appendingPathComponent("Missing.sparsebundle").path,
            backingVolumeUUID: nil, imageRelativePath: nil, mountedVolumes: [], volumeUUID: { _ in nil }) == nil)
        // A recorded UUID with no matching mounted volume never guesses.
        #expect(SparseBundleBackend.resolveLocalImageURL(
            imagePath: expected.path, backingVolumeUUID: "USB-UUID", imageRelativePath: "App.sparsebundle",
            mountedVolumes: [], volumeUUID: { _ in nil }) == nil)
    }

    @Test("A relocated image path is written back to the mount and pool ledgers")
    func relocatedImagePathPersists() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let pool = Fixture.pool(index: 1, root: fixture.root, volumeUUIDs: ["SUBVOLUME-1"])
        var mount = Fixture.mount(leaf: "Moved", root: fixture.root, volume: "SUBVOLUME-1")
        mount.backingEngine = .sparseBundle
        mount.imagePath = fixture.root.appendingPathComponent("AppPortsPool-1.sparsebundle").path
        mount.imageRelativePath = "AppPortsPool-1.sparsebundle"
        mount.backingVolumeUUID = "HOST-UUID"
        mount.poolID = pool.id
        try fixture.store.upsertPool(pool)
        try fixture.store.upsert(mount)

        let relocated = "/Volumes/USB 1/AppPorts Volumes/AppPortsPool-1.sparsebundle"
        try fixture.store.updateImagePath(relocated, forVolumeUUID: mount.volumeUUID)
        try fixture.store.updatePoolImagePath(relocated, forPoolID: pool.id)
        #expect(try fixture.store.recordsStrict().first?.imagePath == relocated)
        #expect(try fixture.store.pool(id: pool.id)?.imagePath == relocated)
        #expect(throws: ContainerMountStore.StoreError.self) {
            try fixture.store.updateImagePath(relocated, forVolumeUUID: "MISSING")
        }
        #expect(throws: ContainerMountStore.StoreError.self) {
            try fixture.store.updatePoolImagePath(relocated, forPoolID: UUID())
        }
    }

    // MARK: - Virtual capacity and resize

    @Test("Virtual capacity reads the Info.plist size and resize argv stays exact")
    func virtualCapacityCommands() throws {
        let fixture = try ResizeFixture(initialGiB: 150)
        defer { fixture.remove() }
        #expect(SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: fixture.imageURL) == 150 * Self.gibibyte)
        #expect(SparseBundleCommandSet.readVirtualCapacityBytes(
            bundleURL: fixture.root.appendingPathComponent("Missing.sparsebundle")) == nil)

        let commands = SparseBundleCommandSet()
        #expect(commands.resizeArguments(imagePath: "/tmp/a.sparsebundle", newCapacityGiB: 0, encrypted: false)
            == ["resize", "-size", "1g", "/tmp/a.sparsebundle"])
        #expect(commands.resizeArguments(imagePath: "/tmp/a.sparsebundle", newCapacityGiB: 8, encrypted: true)
            == ["resize", "-size", "8g", "-stdinpass", "/tmp/a.sparsebundle"])
    }

    @Test("Virtual capacity pressure crosses the warning threshold")
    func virtualCapacityStatus() {
        let near = SparseBundleCommandSet.VirtualCapacityStatus(virtualCapacityBytes: 100, usedBytes: 85)
        #expect(near.usageRatio == 0.85)
        #expect(near.isNearCeiling)
        let under = SparseBundleCommandSet.VirtualCapacityStatus(virtualCapacityBytes: 100, usedBytes: 84)
        #expect(under.usageRatio == 0.84)
        #expect(!under.isNearCeiling)
        let overfilled = SparseBundleCommandSet.VirtualCapacityStatus(virtualCapacityBytes: 100, usedBytes: 250)
        #expect(overfilled.usageRatio == 1.0)
        let empty = SparseBundleCommandSet.VirtualCapacityStatus(virtualCapacityBytes: 0, usedBytes: 10)
        #expect(empty.usageRatio == 0)
        #expect(!empty.isNearCeiling)
        let negative = SparseBundleCommandSet.VirtualCapacityStatus(virtualCapacityBytes: 100, usedBytes: -5)
        #expect(negative.usageRatio == 0)
        #expect(!negative.isNearCeiling)
        #expect(SparseBundleCommandSet.VirtualCapacityStatus.warningThresholdRatio == 0.85)
    }

    @Test("Recommended growth steps scale geometrically and honor host capacity")
    func recommendedExpansion() {
        let gib = Self.gibibyte
        #expect(SparseBundleCommandSet.recommendedExpandedCapacityGiB(currentCapacityBytes: 100 * gib) == 192)
        #expect(SparseBundleCommandSet.recommendedExpandedCapacityGiB(currentCapacityBytes: 256 * gib) == 512)
        #expect(SparseBundleCommandSet.recommendedExpandedCapacityGiB(currentCapacityBytes: 512 * gib) == 896)
        #expect(SparseBundleCommandSet.recommendedExpandedCapacityGiB(currentCapacityBytes: 1024 * gib) == 2048)
        #expect(SparseBundleCommandSet.recommendedExpandedCapacityGiB(currentCapacityBytes: 2048 * gib) == 3584)
        #expect(SparseBundleCommandSet.recommendedExpandedCapacityGiB(currentCapacityBytes: 65536 * gib) == 65536)
        #expect(SparseBundleCommandSet.recommendedExpandedCapacityGiB(currentCapacityBytes: 70_000 * gib) == 65536)
        // Host reachable cap bounds manual recommendation honestly without shrinking below current.
        let tightHost = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 500 * gib, availableBytes: 50 * gib)
        #expect(SparseBundleCommandSet.recommendedExpandedCapacityGiB(
            currentCapacityBytes: 100 * gib,
            usedBytes: 85 * gib,
            bandsPhysicalBytes: 85 * gib,
            host: tightHost
        ) == 131)
    }

    @Test("Adaptive initial capacity matches host headroom honestly without pre-allocating disk space")
    func adaptiveInitialCapacitySizing() {
        let gib = Self.gibibyte
        let adaptive = PoolPolicy()
        #expect(adaptive.adaptiveInitialCapacity)

        // 2 TB drive with 1.6 TB free -> scales cleanly up to host available headroom (< 2 TiB)
        let twoTB = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 1863 * gib, availableBytes: 1600 * gib)
        #expect(SparseBundleCommandSet.initialCapacityGiB(dataBytes: 20 * gib, host: twoTB, policy: adaptive) == 1600)

        // 4 TB NAS with 3 TB free -> capped at defaultAdaptiveMaxGiB (2 TiB)
        let fourTB = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 3726 * gib, availableBytes: 3000 * gib)
        #expect(SparseBundleCommandSet.initialCapacityGiB(dataBytes: 20 * gib, host: fourTB, policy: adaptive) == 2048)

        // 2 TB drive with only 40 GiB free -> honest 100 GiB floor, never pretends 2 TiB free
        let nearlyFullTwoTB = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 1863 * gib, availableBytes: 40 * gib)
        #expect(SparseBundleCommandSet.initialCapacityGiB(dataBytes: 10 * gib, host: nearlyFullTwoTB, policy: adaptive) == 100)

        // 256 GB USB stick (238 GiB total, 200 GiB free) -> never larger than physical stick
        let usb256 = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 238 * gib, availableBytes: 200 * gib)
        #expect(SparseBundleCommandSet.initialCapacityGiB(dataBytes: 20 * gib, host: usb256, policy: adaptive) == 200)

        // 64 GB USB stick (59 GiB total, 50 GiB free) -> bounded by totalGiB
        let usb64 = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 59 * gib, availableBytes: 50 * gib)
        #expect(SparseBundleCommandSet.initialCapacityGiB(dataBytes: 5 * gib, host: usb64, policy: adaptive) == 59)

        // Unknown remote NAS capacity -> fallback 1 TiB
        #expect(SparseBundleCommandSet.initialCapacityGiB(dataBytes: 20 * gib, host: .unknown, policy: adaptive) == 1024)

        // Huge single migration (2.5 TiB) exceeds 2 TiB soft cap -> scales with 1.5x headroom
        let eightTB = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 7450 * gib, availableBytes: 6000 * gib)
        #expect(SparseBundleCommandSet.initialCapacityGiB(dataBytes: 2500 * gib, host: eightTB, policy: adaptive) == 4096)

        // Explicit non-default sparseCapacityGiB disables adaptive scaling (preserves small test fixtures)
        let fixed = PoolPolicy(sparseCapacityGiB: 2)
        #expect(!fixed.adaptiveInitialCapacity)
        #expect(SparseBundleCommandSet.initialCapacityGiB(dataBytes: 100 * 1024 * 1024, host: fourTB, policy: fixed) == 2)
    }

    @Test("Auto-expand uses dual triggers, geometric scaling, physical reachable cap and anti-thrash guard")
    func autoExpandPolicyMath() {
        let gib = Self.gibibyte
        let roomyHost = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 4096 * gib, availableBytes: 3000 * gib)

        // Healthy image (70% used, 30 GiB free) -> no expansion
        #expect(SparseBundleCommandSet.evaluateAutoExpand(
            virtualCapacityBytes: 100 * gib, usedBytes: 70 * gib, bandsPhysicalBytes: 70 * gib, host: roomyHost
        ) == .noExpansionNeeded)

        // Dual trigger #1: >= 80% load on 100 GiB -> geometric jump to 192 GiB
        #expect(SparseBundleCommandSet.evaluateAutoExpand(
            virtualCapacityBytes: 100 * gib, usedBytes: 80 * gib, bandsPhysicalBytes: 80 * gib, host: roomyHost
        ) == .expand(currentGiB: 100, targetGiB: 192))

        // Dual trigger #2: < 20 GiB remaining on 64 GiB (only 70.3% load!) -> still triggers!
        #expect(SparseBundleCommandSet.evaluateAutoExpand(
            virtualCapacityBytes: 64 * gib, usedBytes: 45 * gib, bandsPhysicalBytes: 45 * gib, host: roomyHost
        ) == .expand(currentGiB: 64, targetGiB: 128))

        // Large NAS geometric doubling: 1 TiB at 82% -> 2 TiB
        #expect(SparseBundleCommandSet.evaluateAutoExpand(
            virtualCapacityBytes: 1024 * gib, usedBytes: 840 * gib, bandsPhysicalBytes: 840 * gib, host: roomyHost
        ) == .expand(currentGiB: 1024, targetGiB: 2048))

        // Physical reachable cap: host only has 10 GiB free -> refuses to over-promise!
        let lowHost = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 1863 * gib, availableBytes: 10 * gib)
        #expect(SparseBundleCommandSet.evaluateAutoExpand(
            virtualCapacityBytes: 100 * gib, usedBytes: 85 * gib, bandsPhysicalBytes: 85 * gib, host: lowHost
        ) == .insufficientHostSpace)

        // Partially constrained host (50 GiB free, 4 GiB reserve -> reachable 131 GiB, gain +31 GiB >= 16 GiB)
        let partialHost = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 1863 * gib, availableBytes: 50 * gib)
        #expect(SparseBundleCommandSet.evaluateAutoExpand(
            virtualCapacityBytes: 100 * gib, usedBytes: 85 * gib, bandsPhysicalBytes: 85 * gib, host: partialHost
        ) == .expand(currentGiB: 100, targetGiB: 131))

        // Anti-thrash minimum gain guard: reachable 103 GiB (gain +3 GiB < 16 GiB) -> skipped
        let tinyGainHost = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 1863 * gib, availableBytes: 20 * gib)
        #expect(SparseBundleCommandSet.evaluateAutoExpand(
            virtualCapacityBytes: 100 * gib, usedBytes: 85 * gib, bandsPhysicalBytes: 85 * gib, host: tinyGainHost
        ) == .insufficientHostSpace)

        // Hard ceiling reached
        #expect(SparseBundleCommandSet.evaluateAutoExpand(
            virtualCapacityBytes: 65536 * gib, usedBytes: 60000 * gib, bandsPhysicalBytes: 60000 * gib, host: .unknown
        ) == .atHardCeiling)
    }

    @Test("Detached auto-expander honors clean-only, unmounted, encryption and fail-dirty safety invariants")
    func detachedAutoExpanderSafetyInvariants() async throws {
        let gib = Self.gibibyte
        let roomyHost = SparseBundleCommandSet.HostStorageCapacity(totalBytes: 2048 * gib, availableBytes: 1500 * gib)

        func makeBundle(in root: URL, name: String, sizeGiB: Int64) throws -> URL {
            let bundle = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            let plist: [String: Any] = ["size": NSNumber(value: sizeGiB * gib), "band-size": NSNumber(value: 64 * 1024 * 1024)]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: bundle.appendingPathComponent("Info.plist"))
            return bundle
        }

        // 1. Clean detached image at 85% expands cleanly and stays `.clean`
        do {
            let fixture = try Fixture(); defer { fixture.remove() }
            _ = try makeBundle(in: fixture.root, name: "AppPorts-Clean.sparsebundle", sizeGiB: 100)
            let engine = ReclaimEngine()
            var record = Fixture.sparseMount(leaf: "Clean", root: fixture.root, volume: "SUBVOLUME-1",
                                             image: "AppPorts-Clean.sparsebundle")
            record.imageHealth = .clean
            record.lastKnownLogicalUsedBytes = 85 * gib
            try fixture.store.upsert(record)

            let outcome = await SparseBundleAutoExpander.expandDetachedIfNeeded(
                for: record, volume: record.provisionedBackingVolume, store: fixture.store, engine: engine,
                isMountPoint: { _ in false }, hostCapacity: { _ in roomyHost },
                readBandsPhysicalBytes: { _ in 85 * gib }
            )
            guard case .expanded(let report) = outcome else {
                Issue.record("expected .expanded, got \(outcome)")
                return
            }
            #expect(report.afterCapacityBytes == 192 * gib)
            #expect(engine.resizes.count == 1)
            #expect(engine.resizes.first?.newCapacityGiB == 192)
            #expect(try fixture.store.recordsStrict().first?.imageHealth == .clean)
        }

        // 2. Dirty detached image is NEVER resized (must pass read-only fsck first)
        do {
            let fixture = try Fixture(); defer { fixture.remove() }
            _ = try makeBundle(in: fixture.root, name: "AppPorts-Dirty.sparsebundle", sizeGiB: 100)
            let engine = ReclaimEngine()
            var record = Fixture.sparseMount(leaf: "Dirty", root: fixture.root, volume: "SUBVOLUME-1",
                                             image: "AppPorts-Dirty.sparsebundle")
            record.imageHealth = .dirty
            record.lastKnownLogicalUsedBytes = 90 * gib
            try fixture.store.upsert(record)

            let outcome = await SparseBundleAutoExpander.expandDetachedIfNeeded(
                for: record, volume: record.provisionedBackingVolume, store: fixture.store, engine: engine,
                isMountPoint: { _ in false }, hostCapacity: { _ in roomyHost },
                readBandsPhysicalBytes: { _ in 90 * gib }
            )
            #expect(outcome == .skipped)
            #expect(engine.resizes.isEmpty)
            #expect(try fixture.store.recordsStrict().first?.imageHealth == .dirty)
        }

        // 3. Encrypted image without saved passphrase skips silently; with passphrase expands
        do {
            let fixture = try Fixture(); defer { fixture.remove() }
            _ = try makeBundle(in: fixture.root, name: "AppPorts-Enc.sparsebundle", sizeGiB: 100)
            let engine = ReclaimEngine()
            var record = Fixture.sparseMount(leaf: "Enc", root: fixture.root, volume: "SUBVOLUME-1",
                                             image: "AppPorts-Enc.sparsebundle")
            record.imageHealth = .clean
            record.isEncrypted = true
            record.lastKnownLogicalUsedBytes = 88 * gib
            try fixture.store.upsert(record)

            let skipped = await SparseBundleAutoExpander.expandDetachedIfNeeded(
                for: record, volume: record.provisionedBackingVolume, store: fixture.store, engine: engine,
                passphrase: nil, passphraseProvider: nil,
                isMountPoint: { _ in false }, hostCapacity: { _ in roomyHost },
                readBandsPhysicalBytes: { _ in 88 * gib }
            )
            #expect(skipped == .skipped)
            #expect(engine.resizes.isEmpty)

            let expanded = await SparseBundleAutoExpander.expandDetachedIfNeeded(
                for: record, volume: record.provisionedBackingVolume, store: fixture.store, engine: engine,
                passphrase: "secret-pass", passphraseProvider: nil,
                isMountPoint: { _ in false }, hostCapacity: { _ in roomyHost },
                readBandsPhysicalBytes: { _ in 88 * gib }
            )
            guard case .expanded = expanded else {
                Issue.record("expected .expanded with passphrase, got \(expanded)")
                return
            }
            #expect(engine.resizes.first?.passphrase == "secret-pass")
        }

        // 4. Failed resize marks `.dirty` so the next mount runs read-only fsck, and never throws
        do {
            let fixture = try Fixture(); defer { fixture.remove() }
            _ = try makeBundle(in: fixture.root, name: "AppPorts-Fail.sparsebundle", sizeGiB: 100)
            let engine = ReclaimEngine()
            engine.resizeError = BackingVolumeError.commandFailed("simulated hdiutil error")
            var record = Fixture.sparseMount(leaf: "Fail", root: fixture.root, volume: "SUBVOLUME-1",
                                             image: "AppPorts-Fail.sparsebundle")
            record.imageHealth = .clean
            record.lastKnownLogicalUsedBytes = 90 * gib
            try fixture.store.upsert(record)

            let outcome = await SparseBundleAutoExpander.expandDetachedIfNeeded(
                for: record, volume: record.provisionedBackingVolume, store: fixture.store, engine: engine,
                isMountPoint: { _ in false }, hostCapacity: { _ in roomyHost },
                readBandsPhysicalBytes: { _ in 90 * gib }
            )
            #expect(outcome == .failedMarkedDirty)
            #expect(try fixture.store.recordsStrict().first?.imageHealth == .dirty)
        }

        // 5. Idle maintenance compacts FIRST and then auto-expands clean images, skipping paused ones
        do {
            let fixture = try Fixture(); defer { fixture.remove() }
            _ = try makeBundle(in: fixture.root, name: "AppPorts-Idle.sparsebundle", sizeGiB: 100)
            let engine = ReclaimEngine()
            var record = Fixture.sparseMount(leaf: "Idle", root: fixture.root, volume: "SUBVOLUME-1",
                                             image: "AppPorts-Idle.sparsebundle")
            record.imageHealth = .clean
            record.lastKnownLogicalUsedBytes = 86 * gib
            try fixture.store.upsert(record)

            let reports = await OperationMaintenance.runIdleSparseBundleCompactIfNeeded(
                store: fixture.store, engine: engine, passphraseProvider: nil, lock: fixture.lock,
                isMountPoint: { _ in false }, hostCapacity: { _ in roomyHost }
            )
            #expect(reports.count == 1)
            #expect(engine.events == ["reclaim:SUBVOLUME-1", "resize:SUBVOLUME-1:192"])
            #expect(try fixture.store.recordsStrict().first?.imageHealth == .clean)
        }
    }

    @Test("A resize refuses while attached, refuses shrinking and requires the passphrase")
    func resizeGuards() async throws {
        let attachedFixture = try ResizeFixture(initialGiB: 100)
        defer { attachedFixture.remove() }
        attachedFixture.runner.isAttached = true
        await #expect(throws: BackingVolumeError.imageStillAttached(attachedFixture.imageURL.path)) {
            _ = try await attachedFixture.engine.resize(attachedFixture.volume(encrypted: false),
                                                        newCapacityGiB: 200, passphrase: nil)
        }

        let plainFixture = try ResizeFixture(initialGiB: 100)
        defer { plainFixture.remove() }
        await #expect(throws: BackingVolumeError.commandFailed(
            "New sparsebundle capacity must exceed the current virtual capacity.")) {
            _ = try await plainFixture.engine.resize(plainFixture.volume(encrypted: false),
                                                     newCapacityGiB: 100, passphrase: nil)
        }
        #expect(plainFixture.runner.resizeCalls.isEmpty)

        let encryptedFixture = try ResizeFixture(initialGiB: 100)
        defer { encryptedFixture.remove() }
        await #expect(throws: BackingVolumeError.passphraseRequired(volumeUUID: "VOLUME-R")) {
            _ = try await encryptedFixture.engine.resize(encryptedFixture.volume(encrypted: true),
                                                         newCapacityGiB: 200, passphrase: nil)
        }
    }

    @Test("A detached resize grows the image and reports both capacities")
    func resizeSucceedsWhenDetached() async throws {
        let fixture = try ResizeFixture(initialGiB: 100)
        defer { fixture.remove() }
        let report = try await fixture.engine.resize(fixture.volume(encrypted: false),
                                                     newCapacityGiB: 200, passphrase: nil)
        #expect(report.imagePath == fixture.imageURL.path)
        #expect(report.beforeCapacityBytes == 100 * Self.gibibyte)
        #expect(report.afterCapacityBytes == 200 * Self.gibibyte)
        #expect(fixture.runner.resizeCalls.last == ["resize", "-size", "200g", fixture.imageURL.path])
    }

    @Test("An encrypted resize feeds the passphrase only through standard input")
    func encryptedResizeUsesStdinPassphrase() async throws {
        let fixture = try ResizeFixture(initialGiB: 100)
        defer { fixture.remove() }
        let report = try await fixture.engine.resize(fixture.volume(encrypted: true),
                                                     newCapacityGiB: 300, passphrase: "secret")
        #expect(report.afterCapacityBytes == 300 * Self.gibibyte)
        #expect(fixture.runner.resizeCalls.last == ["resize", "-size", "300g", "-stdinpass", fixture.imageURL.path])
        #expect(fixture.runner.standardInputs.last == SparseBundleCommandSet.passphraseInput("secret"))
        #expect(fixture.runner.resizeCalls.allSatisfy { !$0.contains { $0.contains("secret") } })
    }

    // MARK: - Empty pool cleanup

    @Test("Deleting the last pool subvolume removes the empty image and its ledger")
    func emptyPoolCleanupOnLastRelease() async throws {
        let fixture = try PoolReleaseFixture(volumeUUIDs: ["VOLUME-A"], estimatedLogicalBytes: 3 * Self.gibibyte)
        defer { fixture.remove() }
        let barrier = Flag()

        try await fixture.engine.release(fixture.volume(uuid: "VOLUME-A"), requireUnmounted: false,
                                         evidence: nil, beforeRelease: { barrier.set() })

        #expect(barrier.isSet)
        #expect(fixture.runner.deleteVolumeCalls == [["apfs", "deleteVolume", "disk9s2"]])
        #expect(!FileManager.default.fileExists(atPath: fixture.imageURL.path))
        #expect(try fixture.store.pools().isEmpty)
    }

    @Test("Releasing one pooled subvolume keeps a sibling pool image on disk")
    func pooledReleaseKeepsSiblingPool() async throws {
        let fixture = try PoolReleaseFixture(volumeUUIDs: ["VOLUME-A", "VOLUME-B"],
                                             estimatedLogicalBytes: 3 * Self.gibibyte)
        defer { fixture.remove() }
        try fixture.record(volumeUUID: "VOLUME-B", leaf: "sibling")

        try await fixture.engine.release(fixture.volume(uuid: "VOLUME-A"), requireUnmounted: false,
                                         evidence: nil, beforeRelease: {})

        let pool = try #require(try fixture.store.pool(id: fixture.poolID))
        #expect(pool.volumeUUIDs == ["VOLUME-B"])
        #expect(pool.estimatedLogicalBytes == 3 * Self.gibibyte)
        #expect(FileManager.default.fileExists(atPath: fixture.imageURL.path))
        #expect(fixture.runner.detachCalls.count == 1)
    }

    @Test("Pool ledger removal decrements a sibling estimate and resets the last member to zero")
    func poolLedgerRemovalMath() async throws {
        let shared = try PoolReleaseFixture(volumeUUIDs: ["VOLUME-A", "VOLUME-B"],
                                            estimatedLogicalBytes: 3 * Self.gibibyte)
        defer { shared.remove() }
        let sharedCoordinator = SparseBundlePoolCoordinator(store: shared.store)
        let trimmed = try await sharedCoordinator.remove(volumeUUID: "volume-a", from: shared.poolID,
                                                         logicalBytes: Self.gibibyte)
        #expect(trimmed?.volumeUUIDs == ["VOLUME-B"])
        #expect(trimmed?.estimatedLogicalBytes == 2 * Self.gibibyte)

        let single = try PoolReleaseFixture(volumeUUIDs: ["VOLUME-A"], estimatedLogicalBytes: 3 * Self.gibibyte)
        defer { single.remove() }
        let singleCoordinator = SparseBundlePoolCoordinator(store: single.store)
        let emptied = try await singleCoordinator.remove(volumeUUID: "VOLUME-A", from: single.poolID,
                                                         logicalBytes: Self.gibibyte)
        #expect(emptied?.volumeUUIDs.isEmpty == true)
        #expect(emptied?.estimatedLogicalBytes == 0)
        #expect(try await singleCoordinator.removePoolIfEmpty(poolID: single.poolID))
        #expect(try single.store.pools().isEmpty)
    }

    @Test("A mount record still naming a released volume keeps the pool ledger intact")
    func recordedVolumeKeepsPoolMembership() async throws {
        let fixture = try PoolReleaseFixture(volumeUUIDs: ["VOLUME-A"], estimatedLogicalBytes: 2 * Self.gibibyte)
        defer { fixture.remove() }
        try fixture.record(volumeUUID: "VOLUME-A", leaf: "still-recorded", logicalBytes: Self.gibibyte)

        try await fixture.engine.release(fixture.volume(uuid: "VOLUME-A"), requireUnmounted: false,
                                         evidence: nil, beforeRelease: {})

        let pool = try #require(try fixture.store.pool(id: fixture.poolID))
        #expect(pool.volumeUUIDs == ["VOLUME-A"])
        #expect(pool.estimatedLogicalBytes == 2 * Self.gibibyte)
        #expect(FileManager.default.fileExists(atPath: fixture.imageURL.path))
        #expect(fixture.runner.detachCalls.count == 1)
    }

    // MARK: - Helpers

    private static let gibibyte: Int64 = 1_073_741_824

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    private struct RelocationFixture {
        let root: URL
        let volumeRoot: URL

        init() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Relocation-\(UUID())")
            let volumeRoot = root.appendingPathComponent("RenamedUSB", isDirectory: true)
            try FileManager.default.createDirectory(at: volumeRoot, withIntermediateDirectories: true)
            self.root = root
            self.volumeRoot = volumeRoot
        }

        @discardableResult
        func makeBundle(relative: String) -> URL {
            let bundle = volumeRoot.appendingPathComponent(relative, isDirectory: true)
            try? FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            return bundle
        }

        /// Only the renamed volume reports the recorded UUID; everything else
        /// (including a foreign disk at the stale path) reports another one.
        func identifier(_ url: URL) -> String? {
            url.standardizedFileURL.path == volumeRoot.standardizedFileURL.path ? "usb-uuid" : "foreign-uuid"
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private struct ResizeFixture {
        let root: URL
        let imageURL: URL
        let runner: SparseBundleStubRunner
        let engine: SparseBundleBackend

        init(initialGiB: Int64) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Resize-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let imageURL = root.appendingPathComponent("AppPorts-Resize.sparsebundle", isDirectory: true)
            try FileManager.default.createDirectory(at: imageURL, withIntermediateDirectories: true)
            let info: [String: Any] = [
                "size": NSNumber(value: initialGiB * 1_073_741_824),
                "band-size": NSNumber(value: 64 * 1024 * 1024),
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: imageURL.appendingPathComponent("Info.plist"))
            let stub = SparseBundleStubRunner(imageURL: imageURL, volumeUUID: "VOLUME-R")
            self.root = root
            self.imageURL = imageURL
            self.runner = stub
            self.engine = SparseBundleBackend(
                store: ContainerMountStore(fileURL: root.appendingPathComponent("state.plist")),
                disk: DiskUtility(runner: stub, administratorRunner: nil), runner: stub)
        }

        func volume(encrypted: Bool) -> ProvisionedBackingVolume {
            ProvisionedBackingVolume(
                engine: .sparseBundle,
                strategy: encrypted ? .encryptedStandaloneSparseBundle : .standaloneSparseBundle,
                volumeUUID: "VOLUME-R", volumeName: "Resize", imagePath: imageURL.path, isEncrypted: encrypted)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private struct PoolReleaseFixture {
        let root: URL
        let imageURL: URL
        let store: ContainerMountStore
        let runner: SparseBundleStubRunner
        let engine: SparseBundleBackend
        let poolID: UUID

        init(volumeUUIDs: [String], estimatedLogicalBytes: Int64) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("PoolRelease-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let imageURL = root.appendingPathComponent("AppPortsPool-1.sparsebundle", isDirectory: true)
            try FileManager.default.createDirectory(at: imageURL, withIntermediateDirectories: true)
            let store = ContainerMountStore(fileURL: root.appendingPathComponent("state.plist"))
            let id = UUID()
            try store.upsertPool(BackingPoolRecord(
                id: id, poolIndex: 1, imagePath: imageURL.path,
                imageRelativePath: "AppPortsPool-1.sparsebundle",
                volumeUUIDs: volumeUUIDs, estimatedLogicalBytes: estimatedLogicalBytes))
            let stub = SparseBundleStubRunner(imageURL: imageURL, volumeUUID: "VOLUME-A")
            self.root = root
            self.imageURL = imageURL
            self.store = store
            self.poolID = id
            self.runner = stub
            self.engine = SparseBundleBackend(store: store,
                                              disk: DiskUtility(runner: stub, administratorRunner: nil), runner: stub)
        }

        func record(volumeUUID: String, leaf: String, logicalBytes: Int64? = nil) throws {
            var record = ContainerMountRecord(
                appName: "Fixture", bundleIdentifier: "test.fixture", dataDirType: "fixture",
                mountPointPath: root.appendingPathComponent(leaf).path, volumeUUID: volumeUUID,
                volumeName: "Fixture", externalRootPath: root.path,
                backingEngine: .sparseBundle, imagePath: imageURL.path,
                imageRelativePath: "AppPortsPool-1.sparsebundle", poolID: poolID)
            record.lastKnownLogicalUsedBytes = logicalBytes
            try store.upsert(record)
        }

        func volume(uuid: String) -> ProvisionedBackingVolume {
            ProvisionedBackingVolume(
                engine: .sparseBundle, strategy: .sharedPoolSparseBundle, volumeUUID: uuid,
                volumeName: "Fixture", imagePath: imageURL.path,
                imageRelativePath: "AppPortsPool-1.sparsebundle", poolID: poolID)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    /// Answers the exact hdiutil/diskutil shapes the sparsebundle backend asks
    /// for, and rewrites the virtual capacity on a resize like hdiutil would.
    private final class SparseBundleStubRunner: ShellCommandRunning, @unchecked Sendable {
        let imageURL: URL
        var volumeUUID: String
        var isAttached = false
        var resizeFails = false
        private let lock = NSLock()
        private(set) var resizeCalls: [[String]] = []
        private(set) var standardInputs: [Data] = []
        private(set) var deleteVolumeCalls: [[String]] = []
        private(set) var detachCalls: [[String]] = []

        init(imageURL: URL, volumeUUID: String) {
            self.imageURL = imageURL
            self.volumeUUID = volumeUUID
        }

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            handle(executable: executable, arguments: arguments, standardInput: nil)
        }

        func run(executable: String, arguments: [String], standardInput: Data,
                 timeout: TimeInterval) async throws -> ShellCommandResult {
            handle(executable: executable, arguments: arguments, standardInput: standardInput)
        }

        private func handle(executable: String, arguments: [String], standardInput: Data?) -> ShellCommandResult {
            lock.lock()
            let attached = isAttached
            let uuid = volumeUUID
            let shouldFailResize = resizeFails
            if let standardInput { standardInputs.append(standardInput) }
            lock.unlock()

            if executable == SparseBundleCommandSet.diskutilPath {
                switch arguments.first {
                case "info":
                    return plist(["DeviceIdentifier": "disk9s2", "VolumeUUID": uuid,
                                  "FilesystemType": "apfs", "MountPoint": ""])
                case "apfs":
                    if arguments.dropFirst().first == "deleteVolume" {
                        lock.lock(); deleteVolumeCalls.append(arguments); lock.unlock()
                    }
                    return ok()
                default:
                    return ok()
                }
            }
            switch arguments.first {
            case "info":
                let images: [[String: Any]] = attached
                    ? [["image-path": imageURL.path, "system-entities": [["dev-entry": "/dev/disk9"]]]]
                    : []
                return plist(["images": images])
            case "attach":
                return plist(["system-entities": [["dev-entry": "/dev/disk9"]]])
            case "detach":
                lock.lock(); detachCalls.append(arguments); lock.unlock()
                return ok()
            case "resize":
                lock.lock(); resizeCalls.append(arguments); lock.unlock()
                guard !shouldFailResize else {
                    return ShellCommandResult(status: 1, standardOutput: Data(),
                                              standardError: Data("resize failed".utf8), timedOut: false)
                }
                if let index = arguments.firstIndex(of: "-size"), arguments.indices.contains(index + 1) {
                    rewriteCapacityGiB(Int(arguments[index + 1].dropLast()) ?? 0)
                }
                return ok()
            default:
                return ok()
            }
        }

        private func rewriteCapacityGiB(_ giB: Int) {
            let info: [String: Any] = ["size": NSNumber(value: Int64(giB) * 1_073_741_824)]
            guard let data = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            else { return }
            try? data.write(to: imageURL.appendingPathComponent("Info.plist"))
        }

        private func plist(_ object: [String: Any]) -> ShellCommandResult {
            let data = (try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0))
                ?? Data()
            return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
        }

        private func ok() -> ShellCommandResult {
            ShellCommandResult(status: 0, standardOutput: Data(), standardError: Data(), timedOut: false)
        }
    }

    private struct Call: Equatable {
        let executable: String
        let arguments: [String]
    }

    private final class RecordingRunner: ShellCommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [Call] = []

        var calls: [Call] {
            lock.lock(); defer { lock.unlock() }
            return recorded
        }

        private func append(_ call: Call) {
            lock.lock()
            recorded.append(call)
            lock.unlock()
        }

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            append(Call(executable: executable, arguments: arguments))
            return ShellCommandResult(status: 0, standardOutput: Data(), standardError: Data(), timedOut: false)
        }

        func run(executable: String, arguments: [String], standardInput: Data, timeout: TimeInterval) async throws -> ShellCommandResult {
            append(Call(executable: executable, arguments: arguments))
            return ShellCommandResult(status: 0, standardOutput: Data(), standardError: Data(), timedOut: false)
        }
    }

    private final class ReclaimEngine: BackingVolumeEngine, @unchecked Sendable {
        let kind = BackingEngineKind.sparseBundle
        var evaluation = CompactEvaluation(logicalUsedBytes: 2 * 1024 * 1024 * 1024,
                                           bandsPhysicalBytes: 5 * 1024 * 1024 * 1024)
        private let lock = NSLock()
        private(set) var evaluations: [Int64] = []
        private(set) var reclaims: [(volumeUUID: String, passphrase: String?)] = []
        private(set) var resizes: [(volumeUUID: String, newCapacityGiB: Int, passphrase: String?)] = []
        private(set) var events: [String] = []
        var resizeError: Error? = nil

        func provision(_ request: BackingProvisionRequest) async throws -> ProvisionedBackingVolume {
            throw BackingVolumeError.unsupportedStrategy(request.strategy)
        }
        func attach(_ volume: ProvisionedBackingVolume, passphrase: String?) async throws -> AttachedBackingVolume {
            AttachedBackingVolume(volumeUUID: volume.volumeUUID, wholeDiskDevice: "disk9", physicalStoreDevice: nil,
                                  containerReference: "disk9s1", volumeDevice: "disk9s2", existingMountPoint: nil,
                                  wasAlreadyAttached: false)
        }
        func verifyBeforeMount(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
            BackingHealthReport(status: .clean, toolUsed: "fsck_apfs", summary: "")
        }
        func mount(_ volume: ProvisionedBackingVolume, at mountPoint: URL, requireOwnership: Bool) async throws {}
        func unmount(at mountPoint: URL, force: Bool) async throws {}
        func detach(_ volume: ProvisionedBackingVolume, force: Bool) async throws {}
        func release(_ volume: ProvisionedBackingVolume, requireUnmounted: Bool,
                     evidence: DiskUtility.DeletionAuthorizationEvidence?,
                     beforeRelease: @escaping @Sendable () throws -> Void) async throws {}
        func evaluateCompactNeed(_ volume: ProvisionedBackingVolume, logicalUsedBytes: Int64) async throws -> CompactEvaluation {
            lock.lock(); evaluations.append(logicalUsedBytes); lock.unlock()
            return evaluation
        }
        func reclaim(_ volume: ProvisionedBackingVolume, passphrase: String?,
                     progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> BackingReclaimReport {
            lock.lock()
            reclaims.append((volume.volumeUUID, passphrase))
            events.append("reclaim:\(volume.volumeUUID)")
            lock.unlock()
            return BackingReclaimReport(imagePath: volume.imagePath ?? "", beforeBytes: 5 * 1024 * 1024 * 1024,
                                        afterBytes: 2 * 1024 * 1024 * 1024)
        }
        func resize(_ volume: ProvisionedBackingVolume, newCapacityGiB: Int,
                    passphrase: String?) async throws -> BackingResizeReport {
            lock.lock()
            resizes.append((volume.volumeUUID, newCapacityGiB, passphrase))
            events.append("resize:\(volume.volumeUUID):\(newCapacityGiB)")
            let error = resizeError
            lock.unlock()
            if let error { throw error }
            return BackingResizeReport(
                imagePath: volume.imagePath ?? "",
                beforeCapacityBytes: 100 * 1_073_741_824,
                afterCapacityBytes: Int64(newCapacityGiB) * 1_073_741_824
            )
        }
        func repair(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
            BackingHealthReport(status: .clean, toolUsed: "fsck_apfs", summary: "")
        }
    }

    private struct Fixture {
        let root: URL
        let file: URL
        let store: ContainerMountStore
        /// The process-wide lock refuses the default data directory under unit
        /// tests, so idle reclamation is proven against a fixture-scoped lock.
        let lock: OperationLock

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("BackingContract-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            file = root.appendingPathComponent("state.plist")
            store = ContainerMountStore(fileURL: file)
            lock = OperationLock(fileURL: root.appendingPathComponent("operation.lock"))
        }

        static func mount(leaf: String, root: URL? = nil, volume: String = "VOLUME-A") -> ContainerMountRecord {
            let base = root ?? URL(fileURLWithPath: "/tmp/appports-contract")
            return ContainerMountRecord(appName: "Fixture", bundleIdentifier: "test.fixture", dataDirType: "fixture",
                mountPointPath: base.appendingPathComponent(leaf).path, volumeUUID: volume,
                volumeName: "Fixture", externalRootPath: base.appendingPathComponent("external").path)
        }

        static func sparseMount(leaf: String, root: URL, volume: String,
                                image: String = "AppPorts-Demo.sparsebundle",
                                poolID: UUID? = nil) -> ContainerMountRecord {
            var record = mount(leaf: leaf, root: root, volume: volume)
            record.backingEngine = .sparseBundle
            record.imagePath = root.appendingPathComponent(image).path
            record.imageRelativePath = image
            record.backingVolumeUUID = "HOST-UUID"
            record.poolID = poolID
            return record
        }

        static func transfer(leaf: String = "A") -> DataTransferRecord {
            DataTransferRecord(mode: .mount, direction: .migrate, appName: "Fixture", bundleIdentifier: "test.fixture",
                dataDirType: "fixture", originalPath: "/tmp/appports-contract/\(leaf)",
                activePath: "/tmp/appports-contract/\(leaf)", destinationPath: "/tmp/appports-contract/\(leaf)",
                backupPath: "/tmp/appports-contract/\(leaf).backup",
                sourceIdentity: DataPathIdentity(device: 1, inode: 42))
        }

        static func pool(index: Int, root: URL, volumeUUIDs: [String] = []) -> BackingPoolRecord {
            BackingPoolRecord(poolIndex: index,
                              imagePath: root.appendingPathComponent("AppPortsPool-\(index).sparsebundle").path,
                              imageRelativePath: "AppPortsPool-\(index).sparsebundle",
                              backingVolumeUUID: "HOST-UUID",
                              volumeUUIDs: volumeUUIDs)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
