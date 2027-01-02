import Darwin
import Foundation
import XCTest
@testable import AppPorts

/// Only the isolated, single-test coordinator supplies both image manifests.
final class ExternalVolumeRoundTripTests: XCTestCase {
    func testEncryptionUpgradeCanRollbackOnlyWithItsMatchingReservation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("records.plist"))
        func record(_ name: String, encrypted: Bool) -> ContainerMountRecord {
            ContainerMountRecord(appName: "Fixture", bundleIdentifier: nil, dataDirType: DataDirType.custom.rawValue,
                mountPointPath: root.appendingPathComponent("local").path, volumeUUID: UUID().uuidString,
                volumeName: name, externalRootPath: "/Volumes/" + name, isEncrypted: encrypted)
        }
        let old = record("A", encrypted: false)
        let new = record("B", encrypted: true)
        try store.upsert(old)
        let reserved = try store.reserveRelocation(new, replacing: old)
        let retained = try store.switchRelocatedMount(from: old, to: new, reservation: reserved)
        XCTAssertThrowsError(try store.switchRelocatedMount(from: new, to: old, reservation: retained))
        XCTAssertThrowsError(try store.rollbackRelocation(from: new, to: old, retained: retained, reservation: retained))
        try store.rollbackRelocation(from: new, to: old, retained: retained, reservation: reserved)
        XCTAssertEqual(try store.recordsStrict(), [old])
        XCTAssertEqual(try store.preservedMaterials(), [reserved])
    }

    func testAbortedRelocationCleanupReleasesOnlyUncommittedCandidate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = root.appendingPathComponent("local")
        let targetRoot = root.appendingPathComponent("target")
        let imagesDir = targetRoot.appendingPathComponent(SparseBundleBackend.imagesDirectoryName)
        let staging = root.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        final class SpyEngine: BackingVolumeEngine, @unchecked Sendable {
            let kind: BackingEngineKind = .sparseBundle
            private let lock = NSLock()
            private var _released: [String] = []
            var released: [String] { lock.lock(); defer { lock.unlock() }; return _released }
            func provision(_ request: BackingProvisionRequest) async throws -> ProvisionedBackingVolume { fatalError() }
            func attach(_ volume: ProvisionedBackingVolume, passphrase: String?) async throws -> AttachedBackingVolume { fatalError() }
            func verifyBeforeMount(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport { fatalError() }
            func mount(_ volume: ProvisionedBackingVolume, at mountPoint: URL, requireOwnership: Bool) async throws { fatalError() }
            func unmount(at mountPoint: URL, force: Bool) async throws { fatalError() }
            func detach(_ volume: ProvisionedBackingVolume, force: Bool) async throws { fatalError() }
            func release(_ volume: ProvisionedBackingVolume, requireUnmounted: Bool,
                         evidence: DiskUtility.DeletionAuthorizationEvidence?,
                         beforeRelease: @escaping @Sendable () throws -> Void) async throws {
                try beforeRelease()
                lock.lock(); _released.append(volume.volumeUUID); lock.unlock()
            }
            func evaluateCompactNeed(_ volume: ProvisionedBackingVolume, logicalUsedBytes: Int64) async throws -> CompactEvaluation { fatalError() }
            func reclaim(_ volume: ProvisionedBackingVolume, passphrase: String?,
                         progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> BackingReclaimReport { fatalError() }
            func repair(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport { fatalError() }
        }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("records.plist"))
        let old = ContainerMountRecord(
            appName: "Fixture", bundleIdentifier: nil, dataDirType: DataDirType.custom.rawValue,
            mountPointPath: local.path, volumeUUID: UUID().uuidString,
            volumeName: "Old", externalRootPath: "/Volumes/A"
        )
        let poolID = UUID()
        let hostUUID = UUID().uuidString
        let imagePath = imagesDir.appendingPathComponent("AppPortsPool-1.sparsebundle").path
        let new = ContainerMountRecord(
            appName: "Fixture", bundleIdentifier: nil, dataDirType: DataDirType.custom.rawValue,
            mountPointPath: local.path, volumeUUID: UUID().uuidString,
            volumeName: "New", externalRootPath: targetRoot.path,
            backingEngine: .sparseBundle,
            imagePath: imagePath,
            backingVolumeUUID: hostUUID, poolID: poolID
        )
        try store.upsert(old)
        try store.upsertPool(BackingPoolRecord(
            id: poolID, poolIndex: 1, imagePath: imagePath,
            backingVolumeUUID: hostUUID, volumeUUIDs: [new.volumeUUID]
        ))
        let reservation = try store.reserveRelocation(new, replacing: old)
        let spy = SpyEngine()
        let migrator = ContainerVolumeMigrator(
            store: store,
            isMountPoint: { $0.standardizedFileURL.path == local.standardizedFileURL.path },
            mountedVolumeUUID: { $0.standardizedFileURL.path == local.standardizedFileURL.path ? old.volumeUUID : nil },
            sparseBundleEngine: spy
        )

        // Pre-switch abort releases uncommitted candidate, removes empty pool dir & reservation.
        await migrator.cleanupAbortedRelocationCandidate(
            new: new, old: old, root: targetRoot, reservation: reservation, staging: staging
        )
        XCTAssertEqual(spy.released, [new.volumeUUID])
        XCTAssertTrue(try store.preservedMaterials().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: imagesDir.path))

        // Post-switch state must never release an active volume.
        let reservation2 = try store.reserveRelocation(new, replacing: old)
        let retained = try store.switchRelocatedMount(from: old, to: new, reservation: reservation2)
        await migrator.cleanupAbortedRelocationCandidate(
            new: new, old: old, root: targetRoot, reservation: retained, staging: nil
        )
        XCTAssertEqual(spy.released, [new.volumeUUID])
        XCTAssertEqual(try store.preservedMaterials(), [retained])
    }

    func testPartialPoolAdoptionKeepsUnselectedMemberWithoutMountingIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("records.plist"))
        let pool = UUID(), host = UUID().uuidString
        func record(_ name: String) -> ContainerMountRecord {
            ContainerMountRecord(appName: name, bundleIdentifier: nil, dataDirType: DataDirType.custom.rawValue,
                mountPointPath: root.appendingPathComponent(name).path, volumeUUID: UUID().uuidString,
                volumeName: name, externalRootPath: "/Volumes/A", backingEngine: .sparseBundle,
                imagePath: "/Volumes/A/pool.sparsebundle", backingVolumeUUID: host, poolID: pool)
        }
        let first = record("One"), other = record("Two")
        let members: Set<String> = [first.volumeUUID, other.volumeUUID]
        try store.adoptExternalRecord(first, poolMembers: members)
        XCTAssertEqual(try store.recordsStrict(), [first])
        let snapshot = try store.recordsForInspection()
        XCTAssertTrue(snapshot.alreadyClaims(first.volumeUUID, excludingPool: pool))
        XCTAssertFalse(snapshot.alreadyClaims(other.volumeUUID, excludingPool: pool))
        XCTAssertTrue(snapshot.alreadyClaims(other.volumeUUID, excludingPool: UUID()))
        try store.removeLeftoverMount(first)
        XCTAssertEqual(try store.pool(id: pool)?.volumeUUIDs, [other.volumeUUID])
        try store.adoptExternalRecord(other, poolMembers: [other.volumeUUID])
        XCTAssertEqual(try store.recordsStrict(), [other])
        XCTAssertEqual(try store.pool(id: pool)?.volumeUUIDs, [other.volumeUUID])
    }

    func testPrivateAPFSRelocationRoundTrip() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let first = environment["APPPORTS_REAL_MOUNT_ROOT"],
              let second = environment["APPPORTS_SECOND_MOUNT_ROOT"], first != second else {
            throw XCTSkip("Requires two fresh private APFS images and an isolated test host")
        }
        let a = try RealMountFixture()
        let b = try Self.secondFixture(second, restoring: first)
        try requireRealMount(a.record.containerUUID != b.record.containerUUID && a.record.imageIdentity != b.record.imageIdentity,
                             "Expected two independent private APFS images")
        let runner = PairDiskRunner(a, b)
        let rootA = try await runner.verifyInitialVolume(a)
        let rootB = try await runner.verifyInitialVolume(b)
        let lock = OperationLock(fileURL: a.root.appendingPathComponent("operation.lock"))
        try requireRealMount(await lock.acquire(timeout: 5), "Private operation lock unavailable")
        defer { lock.release() }
        let store = ContainerMountStore(fileURL: a.root.appendingPathComponent("data-records.plist"))
        let disk = DiskUtility(runner: runner, commandTimeout: 90, administratorRunner: nil)
        let migrator = ContainerVolumeMigrator(disk: disk, store: store, stagingMountRootURL: a.privateMounts,
            automaticMountRootURL: a.privateMounts, synchronizeAgent: { _ in }, homeDirectory: a.home,
            redLineValidator: BackingMountRedLines(homeDirectory: a.home), backingStrategyOverride: .apfsSubvolume)
        let source = a.home.appendingPathComponent("Library/Containers/org.appports.synthetic.mount/Data/Library/Application Support/Business")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let payload = source.appendingPathComponent("payload")
        let original = Data(repeating: 0x53, count: 65_536)
        try original.write(to: payload)
        let item = DataDirItem(name: "Business", path: source, type: .containers, priority: .recommended, description: "")
        let result = try await migrator.migrateAndComplete(item: item, externalRootURL: rootA,
            appName: "Synthetic Mount", bundleIdentifier: "org.appports.synthetic.mount", progressHandler: nil)
        try requireRealMount(result.cleanupWarning == nil, "Initial migration left a cleanup warning")
        try await runner.verifyActive(result.record, on: a, store: store)
        try requireRealMount(try Data(contentsOf: payload) == original, "Initial payload changed")
        do {
            _ = try await migrator.transferExternal(record: result.record, to: rootA, progress: nil)
            XCTFail("Must reject a relocation onto the same disk")
        } catch DataOperationSafety.Failure.conflict { }
        try await runner.verifyActive(result.record, on: a, store: store)
        try requireRealMount(try Data(contentsOf: payload) == original, "Rejected relocation changed the source")
        let adopted = try await Self.recover(record: result.record, root: rootA, fixture: a,
            migrator: migrator, store: store, passphrase: nil)
        try await runner.verifyActive(adopted, on: a, store: store)
        try requireRealMount(try Data(contentsOf: payload) == original, "Adoption changed the payload")
        let added = source.appendingPathComponent("written-after-first-mount")
        try Data("on A".utf8).write(to: added)
        let encrypted = environment["APPPORTS_TEST_ENCRYPTED_IMAGE"] == "1"
        let credentials = encrypted ? APFSVolumeEncryption.Credentials(passphrase: UUID().uuidString, saveToKeychain: false) : nil
        BackingEngineRuntimeDefaults.shared.resetForTesting()
        func transferAgent(_ strategy: BackingStorageStrategy) -> ContainerVolumeMigrator {
            ContainerVolumeMigrator(disk: disk, store: store, stagingMountRootURL: a.privateMounts,
                automaticMountRootURL: a.privateMounts, synchronizeAgent: { _ in }, homeDirectory: a.home,
                encryption: credentials, sparseBundleEngine: SparseBundleBackend(store: store, disk: disk, runner: runner),
                redLineValidator: BackingMountRedLines(homeDirectory: a.home), backingStrategyOverride: strategy)
        }
        let outbound = transferAgent(encrypted ? .encryptedStandaloneSparseBundle : .apfsSubvolume)
        let warning = try await outbound.transferExternal(record: adopted, to: rootB, progress: nil)
        try requireRealMount(warning == nil, warning ?? "A to B cleanup failed")
        var moved = try XCTUnwrap(store.recordsStrict().first)
        if let credentials {
            try requireRealMount(moved.effectiveBackingEngine == .sparseBundle && moved.isEncrypted == true,
                                 "Expected an encrypted sparsebundle")
            moved = try await Self.recover(record: moved, root: rootB, fixture: a, migrator: outbound,
                                           store: store, passphrase: credentials.passphrase)
        }
        try requireRealMount(moved.mountPointPath == source.path && moved.volumeUUID != result.record.volumeUUID,
                             "The original mount point must now use a new volume")
        try await runner.verifyActive(moved, on: b, store: store)
        try requireRealMount(try Data(contentsOf: payload) == original && Data(contentsOf: added) == Data("on A".utf8),
                             "The live payload on B is incomplete")
        try Data("on B".utf8).write(to: added)
        let inbound = transferAgent(.apfsSubvolume)
        let returnWarning = try await inbound.transferExternal(record: moved, to: rootA, progress: nil)
        try requireRealMount(returnWarning == nil, returnWarning ?? "B to A cleanup failed")
        var returned = try XCTUnwrap(store.recordsStrict().first)
        if let credentials {
            try requireRealMount(returned.isEncrypted == true, "Reverse transfer dropped encryption")
            returned = try await Self.recover(record: returned, root: rootA, fixture: a, migrator: inbound,
                                              store: store, passphrase: credentials.passphrase)
            let image = try XCTUnwrap(moved.imagePath)
            try requireRealMount(!FileManager.default.fileExists(atPath: image), "Retired image still present")
        }
        try requireRealMount(returned.mountPointPath == source.path && returned.volumeUUID != moved.volumeUUID,
                             "The reverse relocation did not switch volumes")
        try await runner.verifyActive(returned, on: a, store: store)
        try requireRealMount(try Data(contentsOf: payload) == original && Data(contentsOf: added) == Data("on B".utf8),
                             "Reverse relocation lost live writes")
        let restore = try await migrator.restoreAndComplete(record: returned, estimatedTotalBytes: Int64(original.count + 4), progressHandler: nil)
        try requireRealMount(restore == nil && !DiskUtility.isMountPoint(source), "Failed to restore the private local directory")
        try requireRealMount(try Data(contentsOf: payload) == original && Data(contentsOf: added) == Data("on B".utf8),
                             "Local restore lost live writes")
        try requireRealMount(try store.recordsStrict().isEmpty && store.pendingCleanups().isEmpty && store.transfers().isEmpty
            && store.preservedMaterials().isEmpty, "Unexpected records after restore")
        _ = try await runner.verifyInitialVolume(a)
        _ = try await runner.verifyInitialVolume(b)
        let report = ["status": "passed", "nonceA": a.record.nonce, "nonceB": b.record.nonce,
                      "encryptedImage": String(encrypted), "markerRetry": "passed", "crossUserAdoption": adopted.volumeUUID,
                      "first": result.record.volumeUUID, "second": moved.volumeUUID, "returned": returned.volumeUUID]
        try DurableFileIO.write(try JSONEncoder().encode(report), to: a.root.appendingPathComponent("relocation.json"))
    }

    private static func recover(record: ContainerMountRecord, root: URL, fixture: RealMountFixture,
                                migrator: ContainerVolumeMigrator, store: ContainerMountStore,
                                passphrase: String?) async throws -> ContainerMountRecord {
        let local = record.mountPointURL
        let selected = try XCTUnwrap(ManagedAsset(source: .mount(record), local: local, external: root,
            name: record.appName, custom: false).portable(home: fixture.home, root: root))
        let foreign = PortableAsset(kind: .directory, name: "Untouched", local: "~/Untouched",
                                   relativeTarget: "Untouched", dataType: DataDirType.custom.rawValue, bundleID: nil)
        let host = try XCTUnwrap(DiskUtility.mountedVolumeUUID(at: root))
        let candidate = AdoptionCandidate(root: root, diskUUID: host, asset: selected)
        let untouched = root.appendingPathComponent("Untouched")
        let sentinel = untouched.appendingPathComponent("sentinel")
        if !FileManager.default.fileExists(atPath: untouched.path) {
            try FileManager.default.createDirectory(at: untouched, withIntermediateDirectories: false)
            try Data(host.utf8).write(to: sentinel, options: .withoutOverwriting)
        }
        _ = try PortableManifest.reconcile(root: root, uuid: host, owner: UUID(), current: [selected, foreign], allowWrite: true) {
            try requireRealMount(DiskUtility.mountedVolumeUUID(at: root) == host, "Fixture drive changed")
        }
        let metadata = ContainerVolumeMigrator.volumeMarkerFileName
        let marker = local.appendingPathComponent(metadata)
        var properties = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: marker), format: nil) as? [String: Any])
        let previous = "/Users/previous-user/" + selected.local.dropFirst(2)
        properties["mountPointPath"] = previous
        try DurableFileIO.write(PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0), to: marker)
        try await migrator.unmountVolume(mountPoint: local)
        try store.remove(mountPointPath: local.path)
        if record.effectiveBackingEngine == .apfsSubvolume {
            let auto = fixture.privateMounts.appendingPathComponent(record.volumeName)
            if let passphrase {
                let disk = await migrator.disk
                try requireRealMount(try await disk.volumeInfo(for: record.volumeUUID).isLocked, "Expected a locked APFS volume")
                try await disk.unlockVolume(record.volumeUUID, passphrase: passphrase)
            }
            try await migrator.mountVolume(record.volumeUUID, at: auto, operationID: UUID().uuidString, allowRelocation: false)
            if passphrase != nil {
                APFSVolumeEncryption.forgetTransientPassphrase(for: record.volumeUUID)
                do {
                    try await migrator.adoptPortableVolume(candidate, home: fixture.home, local: local, passphrase: UUID().uuidString)
                    XCTFail("An unlocked APFS volume must reject a wrong password")
                } catch APFSVolumeEncryption.Failure.commandFailed {
                    try requireRealMount(try store.recordsStrict().isEmpty && !DiskUtility.isMountPoint(local)
                        && DiskUtility.mountedVolumeUUID(at: auto) == record.volumeUUID
                        && OrphanedVolumeAdoption.readMarker(at: auto)?.mountPointPath == previous,
                        "Wrong password changed the original marker or mount")
                }
            }
            let protected = auto.appendingPathComponent(metadata)
            try requireRealMount(lchflags(protected.path, UInt32(UF_IMMUTABLE)) == 0, "Cannot protect marker")
            do {
                try await migrator.adoptPortableVolume(candidate, home: fixture.home, local: local, passphrase: passphrase)
                XCTFail("An immutable cross-user marker cannot authorize adoption")
            } catch {
                try requireRealMount(try store.recordsStrict().isEmpty && !DiskUtility.isMountPoint(local)
                    && DiskUtility.mountedVolumeUUID(at: auto) == record.volumeUUID
                    && OrphanedVolumeAdoption.readMarker(at: auto)?.mountPointPath == previous, "Unexpected adoption after marker write failure")
            }
            try requireRealMount(lchflags(protected.path, 0) == 0, "Cannot unprotect marker")
        } else {
            let engine = await migrator.engine(for: .sparseBundle)
            try await engine.detach(record.provisionedBackingVolume, force: false)
            if passphrase != nil {
                do {
                    try await migrator.adoptPortableVolume(candidate, home: fixture.home, local: local, passphrase: UUID().uuidString)
                    XCTFail("A wrong passphrase must never authorize a locked volume")
                } catch {
                    try requireRealMount(try store.recordsStrict().isEmpty && !DiskUtility.isMountPoint(local), "Wrong password claimed a volume")
                }
            }
        }
        try await migrator.adoptPortableVolume(candidate, home: fixture.home, local: local, passphrase: passphrase)
        let adopted = try XCTUnwrap(store.recordsStrict().first)
        try requireRealMount(adopted.volumeUUID == record.volumeUUID && adopted.mountPointPath == local.path
            && OrphanedVolumeAdoption.readMarker(at: local)?.mountPointPath == local.path, "Missing new user marker")
        try requireRealMount(try Data(contentsOf: sentinel) == Data(host.utf8)
            && !FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("Untouched").path)
            && PortableManifest.read(root: root, uuid: host)?.entries.contains(where: { $0.asset == foreign }) == true,
            "An unselected asset changed")
        return adopted
    }

    private static func secondFixture(_ second: String, restoring first: String) throws -> RealMountFixture {
        // RealMountFixture reads one environment key. This test runs alone in a disposable host.
        try requireRealMount(setenv("APPPORTS_REAL_MOUNT_ROOT", second, 1) == 0, "Cannot select second fixture")
        defer { setenv("APPPORTS_REAL_MOUNT_ROOT", first, 1) }
        return try RealMountFixture()
    }
}

private struct PairDiskRunner: ShellCommandRunning {
    let first: RealMountFixture
    let runners: [PrivateImageDiskRunner]

    init(_ a: RealMountFixture, _ b: RealMountFixture) {
        first = a
        runners = [PrivateImageDiskRunner(fixture: a), PrivateImageDiskRunner(fixture: b)]
    }

    func verifyInitialVolume(_ fixture: RealMountFixture) async throws -> URL {
        let root = URL(fileURLWithPath: "/Volumes/AP-" + fixture.record.nonce)
        let inventory = try await PrivateImageDiskRunner(fixture: fixture).inventory()
        try requireRealMount(inventory.volumes.count == 1 && DiskUtility.isMountPoint(root)
            && DiskUtility.mountedVolumeUUID(at: root) == fixture.record.initialVolumeUUID,
            "Private image lacks a unique, verified /Volumes mount")
        try requireRealMount(try String(contentsOf: root.appendingPathComponent("coordinator-sentinel.txt"), encoding: .utf8) == fixture.record.nonce,
                             "Invalid image sentinel")
        return root
    }

    func verifyActive(_ record: ContainerMountRecord, on fixture: RealMountFixture, store: ContainerMountStore) async throws {
        try requireRealMount(try store.recordsStrict() == [record] && store.transfers().isEmpty
            && store.pendingCleanups().isEmpty && store.preservedMaterials().isEmpty, "Ledger not fully settled")
        try requireRealMount(record.externalRootPath == "/Volumes/AP-" + fixture.record.nonce && DiskUtility.isMountPoint(record.mountPointURL)
            && DiskUtility.mountedVolumeUUID(at: record.mountPointURL) == record.volumeUUID, "Wrong live mount")
        for runner in runners {
            let container = runner.fixture.record
            var expected: Set<String> = [container.initialVolumeUUID]
            if container.nonce == fixture.record.nonce && record.effectiveBackingEngine == .apfsSubvolume {
                expected.insert(record.volumeUUID)
            }
            let inventory = try await runner.inventory()
            try requireRealMount(Set(inventory.volumes.map(\.uuid)) == expected, "Unexpected APFS volumes after transfer")
        }
    }

    func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
        if executable == "/usr/bin/hdiutil" {
            if arguments != ["info", "-plist"] {
                let attachment = try await privateAttachment()
                try requireRealMount(arguments == ["detach", attachment.whole], "Refusing unrelated detach")
            }
            return try await ProcessCommandRunner().run(executable: executable, arguments: arguments, timeout: timeout)
        }
        let diskutil = executable == "/usr/sbin/diskutil"
        if diskutil && (arguments.starts(with: ["info", "-plist"]) || arguments.starts(with: ["apfs", "list", "-plist"])) {
            return try await runners[0].run(executable: executable, arguments: arguments, timeout: timeout)
        }
        for runner in runners {
            let fixture = runner.fixture
            if diskutil && arguments.starts(with: ["apfs", "addVolume", fixture.record.containerReference]) {
                return try await runner.run(executable: executable, arguments: arguments, timeout: timeout)
            }
            let volumes = try await runner.inventory().volumes.filter { $0.uuid != fixture.record.initialVolumeUUID }
            guard let last = arguments.last else { break }
            let target = arguments.first == "unmount" || executable == "/sbin/mount"
                ? DiskUtility.mountedVolumeUUID(at: URL(fileURLWithPath: last)) : last
            guard let target, volumes.contains(where: { $0.uuid == target || $0.device == target }) else { continue }
            // Only B's data volume needs to mount outside its own directory, under A's private root.
            if fixture.record.nonce != first.record.nonce && diskutil && arguments.first == "mount" {
                try first.requireOwnedFiles()
                try requireRealMount(arguments.count == 7 && arguments.starts(with: ["mount", "nobrowse", "-mountPoint"])
                    && arguments[4] == "-mountOptions" && arguments[5] == "noowners", "Unexpected cross-image mount")
                let path = URL(fileURLWithPath: arguments[3]).standardizedFileURL
                try requireRealMount(path.resolvingSymlinksInPath().path == path.path && path.path.hasPrefix(first.root.path + "/")
                    && !DiskUtility.isMountPoint(path), "Untrusted mount point")
                return try await ProcessCommandRunner().run(executable: executable, arguments: arguments, timeout: timeout)
            }
            return try await runner.run(executable: executable, arguments: arguments, timeout: timeout)
        }
        if ProcessInfo.processInfo.environment["APPPORTS_TEST_ENCRYPTED_IMAGE"] == "1" {
            let attachment = try await privateAttachment()
            if executable == "/sbin/fsck_apfs" && arguments == SparseBundleCommandSet.readOnlyFsckArguments(device: attachment.device) {
                return try await ProcessCommandRunner().run(executable: executable, arguments: arguments, timeout: timeout)
            }
            if diskutil, arguments.count == 7, arguments.starts(with: ["mount", "nobrowse", "-mountPoint"]),
               arguments.suffix(3) == ["-mountOptions", "noowners", attachment.uuid] {
                let path = URL(fileURLWithPath: arguments[3]).standardizedFileURL
                try requireRealMount(path.resolvingSymlinksInPath().path == path.path && path.path.hasPrefix(first.root.path + "/")
                    && !DiskUtility.isMountPoint(path), "Untrusted image mount point")
                return try await ProcessCommandRunner().run(executable: executable, arguments: arguments, timeout: timeout)
            }
            if diskutil, arguments.count == 2, arguments.first == "unmount" {
                let path = URL(fileURLWithPath: arguments[1]).standardizedFileURL
                try requireRealMount(path.path.hasPrefix(first.root.path + "/") && DiskUtility.isMountPoint(path)
                    && DiskUtility.mountedVolumeUUID(at: path) == attachment.uuid, "Not the private image volume")
                return try await ProcessCommandRunner().run(executable: executable, arguments: arguments, timeout: timeout)
            }
        }
        throw NSError(domain: "AppPorts.PrivateAPFSValidation", code: 13,
                      userInfo: [NSLocalizedDescriptionKey: "Refusing out-of-fixture command: " + arguments.joined(separator: " ")])
    }

    func run(executable: String, arguments: [String], standardInput: Data, timeout: TimeInterval) async throws -> ShellCommandResult {
        try requireRealMount(ProcessInfo.processInfo.environment["APPPORTS_TEST_ENCRYPTED_IMAGE"] == "1", "Private encryption disabled")
        if executable == "/usr/bin/hdiutil" {
            let root = try await verifyInitialVolume(runners[1].fixture)
            let path = arguments.first == "create" ? arguments.last : arguments.dropFirst().first
            let image = URL(fileURLWithPath: try XCTUnwrap(path)).standardizedFileURL
            try requireImage(image, on: root)
            let commands = SparseBundleCommandSet()
            if arguments.first == "create" {
                try requireRealMount(arguments.count == 15 && arguments[8].hasPrefix("AppPorts-org.appports.synthetic.mount-Business-")
                    && arguments == commands.createArguments(sizeGiB: Int(arguments[2].dropLast()) ?? 0,
                        volumeName: arguments[8], imagePath: image.path, encrypted: true)
                    && !FileManager.default.fileExists(atPath: image.path), "Unexpected image creation arguments")
            } else {
                try requireRealMount(arguments == commands.attachArguments(imagePath: image.path, encrypted: true), "Unexpected attach")
            }
        } else {
            let inventory = try await runners[0].inventory()
            try requireRealMount(executable == "/usr/sbin/diskutil", "Unexpected credential consumer")
            if arguments.starts(with: ["apfs", "addVolume", first.record.containerReference, "APFS"]) {
                try requireRealMount(inventory.volumes.count == 1 && arguments.count == 7
                    && arguments[4].hasPrefix("AppPorts-org.appports.synthetic.mount-Business-")
                    && arguments.suffix(2) == ["-nomount", "-stdinpassphrase"], "Unexpected encrypted subvolume creation")
            } else {
                try requireRealMount(arguments.count == 7 && arguments.starts(with: ["apfs", "unlockVolume"])
                    && inventory.volumes.contains { $0.uuid == arguments[2] && $0.uuid != first.record.initialVolumeUUID }
                    && (arguments[3...6] == ["-user", "disk", "-stdinpassphrase", "-nomount"]
                        || arguments[3...6] == ["-user", arguments[2], "-stdinpassphrase", "-verify"]), "Unexpected passphrase operation")
            }
        }
        return try await ProcessCommandRunner().run(executable: executable, arguments: arguments,
                                                     standardInput: standardInput, timeout: timeout)
    }

    private func requireImage(_ image: URL, on root: URL) throws {
        try requireRealMount(image.deletingLastPathComponent().path == root.appendingPathComponent(SparseBundleBackend.imagesDirectoryName).path
            && image.lastPathComponent.hasPrefix("AppPorts-") && image.pathExtension == "sparsebundle"
            && image.resolvingSymlinksInPath().path == image.path, "Image path escaped private B volume")
    }

    private func privateAttachment() async throws -> (whole: String, device: String, uuid: String) {
        try first.requireOwnedFiles()
        let root = try await verifyInitialVolume(runners[1].fixture)
        let listing = try await ProcessCommandRunner().run(executable: "/usr/bin/hdiutil", arguments: ["info", "-plist"], timeout: 30)
        let attachments = try XCTUnwrap(SparseBundleCommandSet.propertyList(listing.standardOutput)?["images"] as? [[String: Any]])
        let selected = attachments.filter { ($0["image-path"] as? String)?.hasPrefix(root.path + "/") == true }
        try requireRealMount(selected.count == 1, "Not a unique private attachment")
        try requireImage(URL(fileURLWithPath: try XCTUnwrap(selected[0]["image-path"] as? String)), on: root)
        let entities = try XCTUnwrap(selected[0]["system-entities"] as? [[String: Any]])
        let whole = try XCTUnwrap(SparseBundleCommandSet.deviceIdentifier(entities.first?["dev-entry"]))
        let volumes = entities.filter(SparseBundleCommandSet.isAPFSVolume)
        try requireRealMount(volumes.count == 1, "Not a standalone image")
        let device = try XCTUnwrap(SparseBundleCommandSet.deviceIdentifier(volumes[0]["dev-entry"]))
        let info = try await DiskUtility(runner: runners[1], administratorRunner: nil).volumeInfo(for: device)
        return (whole, device, try XCTUnwrap(info.volumeUUID))
    }
}

extension ExternalVolumeRoundTripTests {
    func testPrivatePoolSelectiveAdoption() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard Bundle.main.bundleIdentifier == "org.appports.validation.lifecycle",
              let first = environment["APPPORTS_REAL_MOUNT_ROOT"], let second = environment["APPPORTS_SECOND_MOUNT_ROOT"],
              first != second, environment["APPPORTS_TEST_SHARED_POOL"] == "1" else {
            throw XCTSkip("Requires the isolated shared-pool image coordinator")
        }
        let a = try RealMountFixture(), b = try Self.secondFixture(second, restoring: first)
        try requireRealMount(a.record.containerUUID != b.record.containerUUID && a.record.imageIdentity != b.record.imageIdentity,
                             "Expected independent private images")
        let pair = PairDiskRunner(a, b)
        _ = try await pair.verifyInitialVolume(a)
        let root = try await pair.verifyInitialVolume(b)
        let host = b.record.initialVolumeUUID
        let lock = OperationLock(fileURL: a.root.appendingPathComponent("operation.lock"))
        try requireRealMount(await lock.acquire(timeout: 5), "Private operation lock unavailable")
        defer { lock.release() }
        let runner = PrivatePoolRunner(pair: pair, root: root)
        let disk = DiskUtility(runner: runner, commandTimeout: 90, administratorRunner: nil)
        let originalStore = ContainerMountStore(fileURL: a.root.appendingPathComponent("original.plist"))
        let original = SparseBundleBackend(store: originalStore, disk: disk, runner: runner)
        let store = ContainerMountStore(fileURL: a.root.appendingPathComponent("data-records.plist"))
        let backend = SparseBundleBackend(store: store, disk: disk, runner: runner)
        let migrator = ContainerVolumeMigrator(disk: disk, store: store, stagingMountRootURL: a.privateMounts,
            synchronizeAgent: { _ in }, homeDirectory: a.home, sparseBundleEngine: backend,
            redLineValidator: BackingMountRedLines(homeDirectory: a.home), backingStrategyOverride: .sharedPoolSparseBundle)
        let oldHome = URL(fileURLWithPath: "/Users/previous-user")
        let markerName = ContainerVolumeMigrator.volumeMarkerFileName
        let fm = FileManager.default
        let owner = UUID()
        let names = ["Alpha", "Beta"]
        let payloads = [Data(repeating: 0x41, count: 65_537), Data(repeating: 0x42, count: 98_301)]
        var assets: [ManagedAsset] = [], members: [ProvisionedBackingVolume] = [], markers: [Data] = []
        let probe = a.privateMounts.appendingPathComponent("inspect")
        try fm.createDirectory(at: probe, withIntermediateDirectories: true)
        for (index, name) in names.enumerated() {
            let volume = try await original.provision(.init(operationID: UUID(), volumeName: "AppPorts-Fixture-" + name,
                dataBytes: Int64(payloads[index].count), strategy: .sharedPoolSparseBundle, destination: root,
                backingVolumeUUID: host, poolPolicy: PoolPolicy(sparseCapacityGiB: 8)))
            let local = oldHome.appendingPathComponent("Documents/" + name)
            let record = ContainerMountRecord(appName: name, bundleIdentifier: nil, dataDirType: DataDirType.custom.rawValue,
                mountPointPath: local.path, volumeUUID: volume.volumeUUID, volumeName: volume.volumeName,
                externalRootPath: root.path, backingEngine: .sparseBundle, imagePath: volume.imagePath,
                imageRelativePath: volume.imageRelativePath, backingVolumeUUID: host, poolID: volume.poolID)
            let metadata: [String: Any] = ["schemaVersion": 1, "managedBy": "com.shimoko.AppPorts", "appName": name,
                "mountPointPath": local.path, "volumeUUID": volume.volumeUUID, "dataDirType": record.dataDirType, "createdAt": Date()]
            let marker = try PropertyListSerialization.data(fromPropertyList: metadata, format: .binary, options: 0)
            _ = try await original.attach(volume, passphrase: nil)
            try await disk.mount(volume: volume.volumeUUID, at: probe)
            try requireRealMount(DiskUtility.mountedVolumeUUID(at: probe) == volume.volumeUUID, "Wrong fixture member mounted")
            try DurableFileIO.write(marker, to: probe.appendingPathComponent(markerName))
            try DurableFileIO.write(payloads[index], to: probe.appendingPathComponent("payload"))
            try await disk.unmount(mountPoint: probe)
            try await original.detach(volume, force: false)
            assets.append(ManagedAsset(source: .mount(record), local: local, external: root, name: name, custom: false))
            members.append(volume)
            markers.append(marker)
        }
        let pool = try XCTUnwrap(members[0].poolID)
        let path = try XCTUnwrap(members[0].imagePath)
        try requireRealMount(members[1].poolID == pool && members[1].imagePath == path
            && members[0].volumeUUID != members[1].volumeUUID, "Expected distinct members of one pool")
        _ = try await AssetDiscovery.sync(root: root, uuid: host, home: oldHome, owner: UUID(), assets: assets,
                                          allowWrite: true, retireMissing: true, lock: lock)
        func scan() async throws -> [AdoptionCandidate] {
            let current = try store.recordsStrict().map { record in
                ManagedAsset(source: .mount(record), local: record.mountPointURL, external: root, name: record.appName, custom: false)
            }
            return try await AssetDiscovery.sync(root: root, uuid: host, home: a.home, owner: owner, assets: current,
                                                 allowWrite: true, retireMissing: true, lock: lock)
        }
        let initial = try await scan()
        try requireRealMount(initial.count == 2, "Both members should be discoverable")
        var report = ["nonceA": a.record.nonce, "nonceB": b.record.nonce, "pool": pool.uuidString,
                      "first": members[0].volumeUUID, "second": members[1].volumeUUID]
        for index in names.indices {
            let candidates = try await scan()
            let selected = try XCTUnwrap(candidates.first { $0.asset.volumeUUID == members[index].volumeUUID })
            let local = try selected.asset.localURL(home: a.home)
            try await migrator.adoptPortableVolume(selected, home: a.home, local: local, passphrase: nil)
            let record = try XCTUnwrap(store.recordsStrict().first)
            try requireRealMount(try store.recordsStrict() == [record] && record.volumeUUID == members[index].volumeUUID
                && DiskUtility.mountedVolumeUUID(at: local) == record.volumeUUID
                && OrphanedVolumeAdoption.readMarker(at: local)?.mountPointPath == local.path
                && Data(contentsOf: local.appendingPathComponent("payload")) == payloads[index], "Wrong active member or payload")
            let remaining = try await scan()
            if index == 0 {
                try requireRealMount(remaining.map { $0.asset.volumeUUID } == [members[1].volumeUUID]
                    && !fm.fileExists(atPath: a.home.appendingPathComponent("Documents/Beta").path), "Unselected member claimed")
                report["onlyFirstClaimed"] = "passed"
            }
            let warning = try await migrator.restoreAndComplete(record: record, estimatedTotalBytes: Int64(payloads[index].count), progressHandler: nil)
            try requireRealMount(warning == nil, warning?.message ?? "Unexpected restore warning")
            try requireRealMount(try !DiskUtility.isMountPoint(local) && Data(contentsOf: local.appendingPathComponent("payload")) == payloads[index]
                && store.recordsStrict().isEmpty && store.pendingCleanups().isEmpty && store.transfers().isEmpty
                && store.preservedMaterials().isEmpty, "Incomplete restore")
            if index == 0 {
                try requireRealMount(try store.pool(id: pool)?.volumeUUIDs == [members[1].volumeUUID]
                    && fm.fileExists(atPath: path), "First restore discarded the shared pool")
                _ = try await backend.attach(members[1], passphrase: nil)
                try await disk.mount(volume: members[1].volumeUUID, at: probe, readOnly: true)
                try requireRealMount(try DiskUtility.mountedVolumeUUID(at: probe) == members[1].volumeUUID
                    && Data(contentsOf: probe.appendingPathComponent("payload")) == payloads[1]
                    && Data(contentsOf: probe.appendingPathComponent(markerName)) == markers[1], "Unselected data or marker changed")
                try await disk.unmount(mountPoint: probe)
                try await backend.detach(members[1], force: false)
                report["untouchedPayloadAndMarker"] = "passed"
                report["candidatesAfterFirstRestore"] = try await scan().map { $0.asset.name }.sorted().joined(separator: ",")
            }
        }
        let final = try await scan()
        try requireRealMount(try final.isEmpty && !fm.fileExists(atPath: path) && store.pools().isEmpty,
                             "Empty pool not retired or stale candidates remain")
        for (index, name) in names.enumerated() {
            let local = a.home.appendingPathComponent("Documents/" + name)
            try requireRealMount(try !DiskUtility.isMountPoint(local) && Data(contentsOf: local.appendingPathComponent("payload")) == payloads[index],
                                 "Final local data mismatch")
        }
        report["status"] = "passed"
        try DurableFileIO.write(try JSONEncoder().encode(report), to: a.root.appendingPathComponent("pool.json"))
    }
}

private struct PrivatePoolRunner: ShellCommandRunning {
    let pair: PairDiskRunner
    let root: URL

    func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
        let commands = SparseBundleCommandSet()
        let hdi = executable == SparseBundleCommandSet.hdiutilPath
        let diskutil = executable == DiskUtility.diskutilPath
        let system = ProcessCommandRunner()
        if diskutil && (arguments.starts(with: ["info", "-plist"]) || arguments.starts(with: ["apfs", "list", "-plist"]))
            || hdi && arguments == SparseBundleCommandSet.infoArguments {
            return try await system.run(executable: executable, arguments: arguments, timeout: timeout)
        }
        try pair.first.requireOwnedFiles()
        let verified = try await pair.verifyInitialVolume(pair.runners[1].fixture)
        let seed = SparseBundleBackend.poolNamePrefix + "1"
        let image = root.appendingPathComponent(SparseBundleBackend.imagesDirectoryName).appendingPathComponent(seed + ".sparsebundle")
        try requireRealMount(verified.path == root.path && image.resolvingSymlinksInPath().path == image.path, "Untrusted pool path")
        if hdi && (arguments == commands.createArguments(sizeGiB: 8, volumeName: seed, imagePath: image.path, encrypted: false)
            || arguments == commands.attachArguments(imagePath: image.path, encrypted: false)) {
            return try await system.run(executable: executable, arguments: arguments, timeout: timeout)
        }
        let inventory = try await system.run(executable: SparseBundleCommandSet.hdiutilPath, arguments: ["info", "-plist"], timeout: 30)
        let attachments = try XCTUnwrap(SparseBundleCommandSet.propertyList(inventory.standardOutput)?["images"] as? [[String: Any]])
        let matches = attachments.filter { $0["image-path"] as? String == image.path }
        try requireRealMount(matches.count == 1, "Not a unique pool attachment")
        let entities = try XCTUnwrap(matches[0]["system-entities"] as? [[String: Any]])
        let whole = try XCTUnwrap(SparseBundleCommandSet.deviceIdentifier(entities.first?["dev-entry"]))
        let disk = DiskUtility(runner: pair.runners[1], administratorRunner: nil)
        let allowed = ["AppPorts-Fixture-Alpha", "AppPorts-Fixture-Beta"]
        var permitted = hdi && arguments == ["detach", whole]
        for entry in entities where SparseBundleCommandSet.isAPFSVolume(entry) {
            let device = try XCTUnwrap(SparseBundleCommandSet.deviceIdentifier(entry["dev-entry"]))
            let info = try await disk.volumeInfo(for: device)
            let container = try XCTUnwrap(info.apfsContainerReference)
            if info.volumeName == seed, diskutil, allowed.contains(where: {
                arguments == SparseBundleCommandSet.addVolumeArguments(containerReference: container, volumeName: $0)
            }) { permitted = true }
            guard let name = info.volumeName, allowed.contains(name), let uuid = info.volumeUUID else { continue }
            if diskutil && arguments == ["apfs", "deleteVolume", device] && info.mountPoint?.isEmpty != false { permitted = true }
            if executable == SparseBundleCommandSet.fsckAPFSPath && arguments == SparseBundleCommandSet.readOnlyFsckArguments(device: device) {
                permitted = true
            }
            if diskutil, [7, 8].contains(arguments.count), arguments.first == "mount" {
                let path = URL(fileURLWithPath: arguments[arguments.count - 4]).standardizedFileURL
                let expected = ["mount"] + (arguments.count == 8 ? ["readOnly"] : [])
                    + ["nobrowse", "-mountPoint", path.path, "-mountOptions", "noowners", uuid]
                if arguments == expected && path.resolvingSymlinksInPath().path == path.path
                    && path.path.hasPrefix(pair.first.root.path + "/") && !DiskUtility.isMountPoint(path) { permitted = true }
            }
            if diskutil, arguments.count == 2, arguments.first == "unmount", let mount = info.mountPoint {
                let path = URL(fileURLWithPath: arguments[1]).standardizedFileURL
                if path.path.hasPrefix(pair.first.root.path + "/") && DiskUtility.pathsMatch(mount, path.path)
                    && DiskUtility.mountedVolumeUUID(at: path) == uuid { permitted = true }
            }
        }
        try requireRealMount(permitted, "Refusing command outside private pool: " + arguments.joined(separator: " "))
        return try await system.run(executable: executable, arguments: arguments, timeout: timeout)
    }
}
