import Darwin
import XCTest
@testable import AppPorts

final class PortableAssetTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let owner = UUID()
    private let uuid = UUID().uuidString
    private let tool = PortableAsset(kind: .directory, name: "MLX", local: "~/.cache/mlx", relativeTarget: "Tools/mlx",
                                     dataType: DataDirType.dotFolder.rawValue, bundleID: nil)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testUnregisteredDestinationIsSelectableAndWrongDiskCannotInheritFolder() {
        let a = RegisteredExternalDrive(id: "a", path: "/Volumes/A", displayName: "A", volumeUUID: "A")
        let b = RegisteredExternalDrive(id: "b", path: "/Volumes/B", displayName: "B", volumeUUID: "B")
        var folder = a
        folder.path += "/Chosen"
        XCTAssertEqual(ExternalTransferDisk.destinations(online: [a, b], registered: [folder]), [folder, b])
        folder.volumeUUID = "OLD"
        XCTAssertEqual(ExternalTransferDisk.destinations(online: [a, b], registered: [folder]), [a, b])
    }

    func testManifestRetainsUnselectedAndLostLedgerButRetiresConfirmedMissing() throws {
        let app = PortableAsset(kind: .application, name: "Fixture", local: "~/Applications/Fixture.app",
                                relativeTarget: "Apps/Fixture.app", dataType: nil, bundleID: nil)
        func sync(_ entries: [PortableAsset], by id: UUID, absent: Set<String> = []) throws -> [PortableAsset] {
            try PortableManifest.reconcile(root: root, uuid: uuid, owner: id, current: entries,
                                           allowWrite: true, missing: absent) { }
        }
        XCTAssertEqual(try sync([tool, app], by: owner), [])
        XCTAssertEqual(try sync([], by: owner), [app, tool])
        let next = UUID()
        XCTAssertEqual(try sync([tool], by: next), [app])
        XCTAssertEqual(try sync([], by: next, absent: [app.id, tool.id]), [app])
        XCTAssertThrowsError(try PortableManifest.read(root: root, uuid: UUID().uuidString))
        XCTAssertEqual(try PortableManifest.read(root: root, uuid: uuid)?.entries.first?.owner, owner)
        XCTAssertThrowsError(try sync([tool, tool], by: next))
    }

    func testUntrustedManifestAndParentsCannotRedirectWrites() throws {
        let marker = root.appendingPathComponent(PortableManifest.filename)
        let protected = root.appendingPathComponent("protected")
        let bytes = Data("must survive".utf8)
        try bytes.write(to: protected)
        try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: protected)
        XCTAssertThrowsError(try PortableManifest.reconcile(root: root, uuid: uuid, owner: owner, current: [tool], allowWrite: true) {})
        XCTAssertEqual(try Data(contentsOf: protected), bytes)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".cache"), withDestinationURL: root)
        XCTAssertThrowsError(try tool.localURL(home: root))
        for path in ["../item", "/item", "foo/../bar", "foo//bar", ".", ""] {
            XCTAssertThrowsError(try PortableAsset.child(path, of: root))
        }
        XCTAssertTrue(tool.matchesOriginal("/Users/old/.cache/mlx", home: root))
        XCTAssertFalse(tool.matchesOriginal("/Users/old/Documents/.cache/mlx", home: root))
        XCTAssertFalse(tool.matchesOriginal("/tmp/old/.cache/mlx", home: root))
    }

    func testInvalidOrOversizeManifestAndAbortedWrites() throws {
        let file = root.appendingPathComponent(PortableManifest.filename)
        XCTAssertThrowsError(try PortableManifest.reconcile(root: root, uuid: uuid, owner: owner, current: [tool],
            allowWrite: true) { throw AssetError.invalid })
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        for data in [Data("{}".utf8), Data(repeating: 0, count: PortableManifest.maximumBytes + 1)] {
            try data.write(to: file)
            XCTAssertThrowsError(try PortableManifest.reconcile(root: root, uuid: uuid, owner: owner, current: [tool], allowWrite: true) {})
            XCTAssertEqual(try Data(contentsOf: file), data)
        }
    }

    func testInventoryUsesDiskAndObjectIdentityAndSurfacesBrokenJournal() throws {
        let target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("store.plist"))
        let journal = AppTransferStore(directoryURL: root.appendingPathComponent("journal"))
        let apps = AppSearchRecordStore(fileURL: root.appendingPathComponent("apps.json"))
        let local = root.appendingPathComponent(".cache/mlx")
        let link = ManagedDataLinkRecord(operationID: UUID(), originalPath: local.path, destinationPath: target.path,
            destinationIdentity: try DataPathIdentity.capture(target), appName: "mlx", dataDirType: DataDirType.dotFolder.rawValue)
        try store.upsertManagedLink(link)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: uuid))
        defer { defaults.removePersistentDomain(forName: uuid) }
        let rows = try AssetInventory.load(store: store, apps: apps, defaults: defaults, transfers: journal)
        let row = try XCTUnwrap(rows.assets.first)
        XCTAssertEqual(row.portable(home: root, root: root)?.local, "~/.cache/mlx")
        XCTAssertNoThrow(try row.verifyOnline())
        try FileManager.default.moveItem(at: target, to: root.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        XCTAssertThrowsError(try row.verifyOnline())
        try FileManager.default.createDirectory(at: journal.directoryURL, withIntermediateDirectories: true)
        try Data("bad".utf8).write(to: journal.directoryURL.appendingPathComponent(UUID().uuidString + ".plist"))
        XCTAssertEqual(try AssetInventory.load(store: store, apps: apps, defaults: defaults, transfers: journal).pending, 1)
    }
}

/// Exercises the real disk and portal APIs, opt-in only with the private APFS coordinator.
final class PortableDiskTests: XCTestCase {
    func testCrossUserAdoption() async throws {
        guard Bundle.main.bundleIdentifier == "org.appports.validation.lifecycle" else { throw XCTSkip("Isolated test host required") }
        let fixture = try RealMountFixture()
        let root = URL(fileURLWithPath: "/Volumes/AP-" + fixture.record.nonce)
        let uuid = fixture.record.initialVolumeUUID
        let inventory = try await PrivateImageDiskRunner(fixture: fixture).inventory()
        try requireRealMount(try inventory.volumes.count == 1 && DiskUtility.isMountPoint(root)
            && DiskUtility.mountedVolumeUUID(at: root) == uuid
            && String(contentsOf: root.appendingPathComponent("coordinator-sentinel.txt"), encoding: .utf8) == fixture.record.nonce,
            "Private APFS identity changed")
        let fm = FileManager.default
        let home = fixture.home
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let store = ContainerMountStore(fileURL: fixture.root.appendingPathComponent("new/ledger.plist"))
        let apps = AppSearchRecordStore(fileURL: fixture.root.appendingPathComponent("new/apps.json"))
        let journal = AppTransferStore(directoryURL: fixture.root.appendingPathComponent("new/Journal"))
        let service = AppMigrationService(dockShortcutUpdater: { _, _ in 0 }, transferStore: journal,
            signatureFactStore: SignatureFactStore(backupDirectoryURL: fixture.root.appendingPathComponent("Backups")),
            runningApplications: { [] })
        let defaults = try XCTUnwrap(UserDefaults(suiteName: fixture.record.nonce))
        defer { defaults.removePersistentDomain(forName: fixture.record.nonce) }
        let adoption = AssetAdoption(home: home, store: store, apps: apps, defaults: defaults, migration: service)
        let id = "org.appports.portable.fixture"
        let app = PortableAsset(kind: .application, name: "Fixture", local: "~/Applications/Fixture.app",
                                relativeTarget: "Apps/Fixture.app", dataType: nil, bundleID: id)
        let tool = PortableAsset(kind: .directory, name: "MLX", local: "~/.cache/mlx", relativeTarget: "Tools/mlx",
                                 dataType: DataDirType.dotFolder.rawValue, bundleID: nil)
        let custom = PortableAsset(kind: .directory, name: "Project", local: "~/Documents/Project", relativeTarget: "Files/Project",
                                   dataType: DataDirType.custom.rawValue, bundleID: nil, custom: true)
        let contents = root.appendingPathComponent("Apps/Fixture.app/Contents")
        try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let binary = contents.appendingPathComponent("MacOS/Fixture")
        let bytes = Data("#!/bin/sh\nexit 0\n".utf8)
        try bytes.write(to: binary)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Fixture", "CFBundleName": "Fixture",
                    "CFBundlePackageType": "APPL", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        for asset in [tool, custom] {
            let relative = try XCTUnwrap(asset.relativeTarget)
            let target = root.appendingPathComponent(relative)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try bytes.write(to: target.appendingPathComponent("payload"))
            let metadata: [String: Any] = ["schemaVersion": 1, "managedBy": "com.shimoko.AppPorts",
                "sourcePath": "/Users/previous" + asset.local.dropFirst(), "destinationPath": "/Volumes/OldName/" + relative,
                "dataDirType": try XCTUnwrap(asset.dataType)]
            try PropertyListSerialization.data(fromPropertyList: metadata, format: .binary, options: 0)
                .write(to: target.appendingPathComponent(".appports-link-metadata.plist"))
        }
        let owner = UUID()
        let lock = OperationLock(fileURL: fixture.root.appendingPathComponent("sync.lock"))
        func scan(_ assets: [ManagedAsset]) async throws -> [AdoptionCandidate] {
            try requireRealMount(await lock.acquire(timeout: 5), "No fixture lock")
            defer { lock.release() }
            return try await AssetDiscovery.sync(root: root, uuid: uuid, home: home, owner: owner, assets: assets,
                                                 allowWrite: true, retireMissing: true, lock: lock)
        }
        _ = try PortableManifest.reconcile(root: root, uuid: uuid, owner: UUID(), current: [app, tool, custom], allowWrite: true) {}
        let candidates = try await scan([])
        XCTAssertEqual(candidates.count, 3)
        let local = home.appendingPathComponent("Applications/Fixture.app")
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        try bytes.write(to: local.appendingPathComponent("existing"))
        let application = try XCTUnwrap(candidates.first { $0.asset == app })
        do { try await adoption.adopt(application); XCTFail("Existing app must not be replaced") } catch { }
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("existing")), bytes)
        try fm.moveItem(at: local, to: home.appendingPathComponent("preserved"))
        try await adoption.adopt(application)
        XCTAssertEqual(AppScanner().resolveSizeCalculationURL(for: local).path, contents.deletingLastPathComponent().path)
        XCTAssertEqual(try Data(contentsOf: binary), bytes)
        let interim = try AssetInventory.load(store: store, apps: apps, defaults: defaults, transfers: journal)
        let remaining = try await scan(interim.assets)
        XCTAssertEqual(remaining.count, 2)
        for candidate in remaining { try await adoption.adopt(candidate) }
        let final = try AssetInventory.load(store: store, apps: apps, defaults: defaults, transfers: journal)
        XCTAssertEqual(final.assets.count, 3)
        XCTAssertEqual(final.pending, 0)
        let unclaimed = try await scan(final.assets)
        XCTAssertTrue(unclaimed.isEmpty)
        XCTAssertEqual(CustomDirConfig.loadSavedConfigs(defaults: defaults).first?.externalDestinationURL.path,
                       root.appendingPathComponent("Files/Project").path)
        for relative in [".cache/mlx", "Documents/Project"] {
            XCTAssertEqual(try Data(contentsOf: home.appendingPathComponent(relative + "/payload")), bytes)
        }
        let manifest = try XCTUnwrap(PortableManifest.read(root: root, uuid: uuid))
        XCTAssertTrue(manifest.entries.allSatisfy { $0.owner == owner && $0.asset.local.hasPrefix("~/") })
        let report = ["status": "passed", "nonce": fixture.record.nonce, "uuid": uuid,
                      "verified": "existing app preserved, portal rebuilt, partial selection, renamed user and disk, tool, custom, three records"]
        try DurableFileIO.write(try JSONEncoder().encode(report), to: fixture.root.appendingPathComponent("adoption.json"))
    }
}
