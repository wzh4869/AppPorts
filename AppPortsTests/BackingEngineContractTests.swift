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

    @Test("Schema 15 is refused and the journal bytes survive untouched")
    func futureSchemaRejected() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let bytes = try PropertyListSerialization.data(fromPropertyList: [
            "schemaVersion": 15, "mounts": [], "cleanups": [], "transfers": [], "pools": []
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
        #expect(engine.evaluations == [2 * 1024 * 1024 * 1024])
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

    // MARK: - Helpers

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
            lock.lock(); reclaims.append((volume.volumeUUID, passphrase)); lock.unlock()
            return BackingReclaimReport(imagePath: volume.imagePath ?? "", beforeBytes: 5 * 1024 * 1024 * 1024,
                                        afterBytes: 2 * 1024 * 1024 * 1024)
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
