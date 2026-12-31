import Foundation
import XCTest
@testable import AppPorts

final class CustomVolumeDisposalTests: XCTestCase {
    func testConfirmedVolumeUnmountsBeforeDeletionAndRetiresRecord() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let record = fixture.record
        try fixture.store.upsert(record)
        try fixture.writeMarker()
        let plan = try CustomVolumeDisposal.prepare(fixture.config, store: fixture.store, home: fixture.home,
            configs: { [fixture.config] }, mountedUUID: { _ in record.volumeUUID })
        let runner = VolumeRunner(record: record)
        let migrator = ContainerVolumeMigrator(
            disk: DiskUtility(runner: runner, administratorRunner: nil),
            store: fixture.store, isMountPoint: { _ in true },
            mountedVolumeUUID: { $0.standardizedFileURL.path == record.mountPointURL.standardizedFileURL.path ? record.volumeUUID : nil },
            synchronizeAgent: { _ in }
        )
        try await migrator.deleteLeftoverVolume(record: record, customDirectory: plan, detectWriters: { _ in [] })
        let deleted = await runner.deleted
        XCTAssertTrue(deleted)
        XCTAssertTrue(try fixture.store.recordsStrict().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.mountPointPath))
    }

    private actor VolumeRunner: ShellCommandRunning {
        let record: ContainerMountRecord
        private var mounted = true
        private(set) var deleted = false

        init(record: ContainerMountRecord) { self.record = record }

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            var output = Data()
            if arguments == ["info", "-plist", record.volumeUUID] || arguments == ["info", "-plist", "disk7s9"] {
                var info = ["DeviceIdentifier": "disk7s9", "VolumeUUID": record.volumeUUID, "FilesystemType": "apfs"]
                if mounted { info["MountPoint"] = record.mountPointPath }
                output = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            } else if arguments == ["unmount", "disk7s9"], mounted {
                let marker = record.mountPointURL.appendingPathComponent(OrphanedVolumeAdoption.markerFileName)
                try FileManager.default.removeItem(at: marker)
                try MountPointLease.lockOfflineMountPoint(at: record.mountPointURL, engine: .apfsSubvolume)
                mounted = false
            } else if arguments == ["apfs", "deleteVolume", "disk7s9"], !mounted {
                deleted = true
            } else {
                throw POSIXError(.EINVAL)
            }
            return ShellCommandResult(status: 0, standardOutput: output, standardError: Data(), timedOut: false)
        }
    }

    func testRequiresMountedUUIDMarkerAndUnchangedCustomLedger() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let record = fixture.record
        let store = fixture.store
        let config = fixture.config
        func prepare(_ uuid: String?) throws -> CustomVolumeDisposal {
            try CustomVolumeDisposal.prepare(config, store: store, home: fixture.home,
                                             configs: { [config] }, mountedUUID: { _ in uuid })
        }

        try store.upsert(record)
        XCTAssertThrowsError(try prepare(record.volumeUUID))
        try fixture.writeMarker()
        XCTAssertThrowsError(try prepare(nil))
        XCTAssertThrowsError(try prepare(UUID().uuidString))
        let plan = try prepare(record.volumeUUID)
        XCTAssertEqual(plan.record, record)
        try plan.validateForRelease()
        try store.recordMigration(record, cleanup: ContainerCleanupRecord(kind: .migrationBackup,
            mountRecord: record, localPath: fixture.home.appendingPathComponent("backup").path))
        XCTAssertThrowsError(try plan.validateForRelease())
        XCTAssertThrowsError(try prepare(record.volumeUUID))
        XCTAssertEqual(try store.recordsStrict(), [record])
    }

    func testRejectsSwappedMountParentAndMissingConfiguration() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let config = fixture.config
        let store = fixture.store
        try store.upsert(fixture.record)
        try fixture.writeMarker()
        XCTAssertThrowsError(try CustomVolumeDisposal.prepare(config, store: store, home: fixture.home,
            configs: { [] }, mountedUUID: { _ in fixture.record.volumeUUID }))
        let plan = try CustomVolumeDisposal.prepare(config, store: store, home: fixture.home,
            configs: { [config] }, mountedUUID: { _ in fixture.record.volumeUUID })
        let parent = config.localURL.deletingLastPathComponent()
        let moved = fixture.home.appendingPathComponent("renamed")
        try FileManager.default.moveItem(at: parent, to: moved)
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: moved)
        XCTAssertThrowsError(try plan.validateForRelease())
        XCTAssertThrowsError(try CustomVolumeDisposal.prepare(config, store: store, home: fixture.home,
            configs: { [config] }, mountedUUID: { _ in fixture.record.volumeUUID }))
    }

    func testDeletingPooledSubvolumeRetiresOnlyItsMembership() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        var record = fixture.record
        let sibling = UUID().uuidString
        let pool = BackingPoolRecord(poolIndex: 1, imagePath: fixture.root.appendingPathComponent("Pool.sparsebundle").path,
                                     volumeUUIDs: [record.volumeUUID, sibling], estimatedLogicalBytes: 800)
        record.poolID = pool.id
        record.imagePath = pool.imagePath
        record.backingEngine = .sparseBundle
        record.lastKnownLogicalUsedBytes = 300
        try store.upsertPool(pool)
        try store.upsert(record)
        try store.removeLeftoverMount(record)
        let remaining = try XCTUnwrap(store.pool(id: pool.id))
        XCTAssertEqual(remaining.volumeUUIDs, [sibling])
        XCTAssertEqual(remaining.estimatedLogicalBytes, 500)
        XCTAssertTrue(try store.recordsStrict().isEmpty)
    }

    private struct Fixture {
        let root: URL
        let home: URL
        let config: CustomDirConfig
        let record: ContainerMountRecord
        let store: ContainerMountStore

        init() throws {
            root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            home = root.appendingPathComponent("Home")
            let mount = home.appendingPathComponent("Documents/Projects")
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            let drive = root.appendingPathComponent("Drive")
            config = CustomDirConfig(localPath: mount.path, externalBasePath: drive.path, carrier: .volume)
            store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
            record = ContainerMountRecord(appName: "Projects", bundleIdentifier: nil, dataDirType: DataDirType.custom.rawValue,
                mountPointPath: mount.path, volumeUUID: UUID().uuidString, volumeName: "AppPorts-Projects", externalRootPath: drive.path)
        }

        func writeMarker() throws {
            let plist: [String: Any] = ["schemaVersion": 1, "managedBy": OrphanedVolumeAdoption.managedIdentifier,
                "mountPointPath": record.mountPointPath, "volumeUUID": record.volumeUUID,
                "dataDirType": record.dataDirType, "appName": record.appName, "createdAt": record.createdAt]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: record.mountPointURL.appendingPathComponent(OrphanedVolumeAdoption.markerFileName))
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}
