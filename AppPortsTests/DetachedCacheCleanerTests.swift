import Foundation
import XCTest
@testable import AppPorts

final class DetachedCacheCleanerTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var driveURL: URL!
    private var store: ContainerMountStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("detached-cache-\(UUID().uuidString)")
        home = root.appendingPathComponent("Home")
        driveURL = root.appendingPathComponent("ExternalDrive")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Caches"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveURL.appendingPathComponent("Caches"), withIntermediateDirectories: true)
        store = ContainerMountStore(fileURL: root.appendingPathComponent("container-mounts.plist"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeExternal(
        name: String,
        type: DataDirType = .caches,
        writeMetadata: Bool = true,
        sourcePathOverride: String? = nil,
        managedBy: String = "com.shimoko.AppPorts",
        bytes: Int = 128
    ) throws -> (external: URL, local: URL) {
        let external = driveURL.appendingPathComponent(type.defaultExternalDirectoryName).appendingPathComponent(name)
        let localParent = DetachedCacheCleaner.localParentDirectory(for: type, homeDir: home)
            ?? home.appendingPathComponent("Library").appendingPathComponent(type.rawValue)
        let local = localParent.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: external.appendingPathComponent("payload.bin"))
        if writeMetadata {
            let meta: [String: Any] = [
                "schemaVersion": 1,
                "managedBy": managedBy,
                "sourcePath": sourcePathOverride ?? local.path,
                "destinationPath": external.path,
                "dataDirType": type.rawValue,
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: meta, format: .xml, options: 0)
            try data.write(to: external.appendingPathComponent(".appports-link-metadata.plist"))
        }
        return (external, local)
    }

    private func drive() -> RegisteredExternalDrive {
        RegisteredExternalDrive(id: "ext-1", path: driveURL.path, displayName: "ExternalDrive", volumeUUID: nil)
    }

    func testDetectsMissingRecreatedAndRelinkedCaches() throws {
        let missing = try makeExternal(name: "MissingCache", bytes: 300)
        let recreated = try makeExternal(name: "RecreatedCache", bytes: 200)
        try FileManager.default.createDirectory(at: recreated.local, withIntermediateDirectories: true)

        let relinked = try makeExternal(name: "RelinkedCache", bytes: 100)
        let otherTarget = root.appendingPathComponent("OtherTarget")
        try FileManager.default.createDirectory(at: otherTarget, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: relinked.local, withDestinationURL: otherTarget)

        let items = DetachedCacheCleaner.scan(
            drives: [drive()],
            homeDir: home,
            store: store,
            claimedPaths: []
        )
        XCTAssertEqual(items.map(\.name), ["MissingCache", "RecreatedCache", "RelinkedCache"])
        XCTAssertEqual(items[0].reason, .localEntryMissing)
        XCTAssertEqual(items[0].externalURL.path, missing.external.path)
        XCTAssertEqual(items[1].reason, .localRecreatedAsDirectory)
        XCTAssertEqual(items[2].reason, .localRelinkedElsewhere)
    }

    func testExcludesActiveSymlinkNonCacheUnownedOtherHomeClaimedAndSymlinkedEntries() throws {
        // 1. Active symlink pointing to external cache
        let active = try makeExternal(name: "ActiveCache")
        try FileManager.default.createSymbolicLink(at: active.local, withDestinationURL: active.external)

        // 2. Non-cache categories with missing local entries
        for type in [DataDirType.applicationSupport, .containers, .groupContainers, .preferences] {
            _ = try makeExternal(name: "CoreData-\(type.rawValue)", type: type)
        }

        // 3. Unowned cache without metadata or managedLink
        _ = try makeExternal(name: "UnownedCache", writeMetadata: false)

        // 4. Wrong managedBy
        _ = try makeExternal(name: "ForeignOwnerCache", managedBy: "com.example.other")

        // 5. Different user home in sourcePath
        _ = try makeExternal(name: "OtherUserCache", sourcePathOverride: "/Users/someoneelse/Library/Caches/OtherUserCache")

        // 6. Claimed by active ledger
        let claimed = try makeExternal(name: "ClaimedCache")

        // 7. Symlink sitting directly inside external Caches
        let symlinkOutside = root.appendingPathComponent("Outside")
        try FileManager.default.createDirectory(at: symlinkOutside, withIntermediateDirectories: true)
        let extSymlink = driveURL.appendingPathComponent("Caches/SymlinkedCache")
        try FileManager.default.createSymbolicLink(at: extSymlink, withDestinationURL: symlinkOutside)

        // 8. Mount point inside external Caches
        let mounted = try makeExternal(name: "MountedCache")

        let items = DetachedCacheCleaner.scan(
            drives: [drive()],
            homeDir: home,
            store: store,
            claimedPaths: [DiskEjectionController.standardizedPath(claimed.external.path)],
            isMountPoint: { $0.standardizedFileURL.path == mounted.external.standardizedFileURL.path }
        )
        XCTAssertTrue(items.isEmpty, "Unexpected items: \(items.map(\.name))")
    }

    func testTrashCleansManagedLinkAndRejectsTOCTOURelink() throws {
        let pair = try makeExternal(name: "IndexedCache")
        let identity = try DataPathIdentity.capture(pair.external)
        let link = ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: pair.local.path,
            destinationPath: pair.external.path,
            destinationIdentity: identity,
            appName: "IndexedCache",
            bundleIdentifier: "com.example.indexed",
            dataDirType: DataDirType.caches.rawValue
        )
        try store.upsertManagedLink(link)

        let scanned = DetachedCacheCleaner.scan(
            drives: [drive()],
            homeDir: home,
            store: store,
            claimedPaths: []
        )
        XCTAssertEqual(scanned.count, 1)
        XCTAssertEqual(scanned[0].managedLink, link)

        // TOCTOU: user re-links before trash runs -> must refuse without trashing
        try FileManager.default.createSymbolicLink(at: pair.local, withDestinationURL: pair.external)
        var trashed: [URL] = []
        XCTAssertThrowsError(
            try DetachedCacheCleaner.trash(
                scanned[0],
                homeDir: home,
                store: store,
                claimedPaths: [],
                trashHandler: { trashed.append($0) }
            )
        )
        XCTAssertTrue(trashed.isEmpty)
        XCTAssertEqual(try store.managedLinks().count, 1)

        // Remove symlink -> trash proceeds and clears managedLink record
        try FileManager.default.removeItem(at: pair.local)
        let didTrash = try DetachedCacheCleaner.trash(
            scanned[0],
            homeDir: home,
            store: store,
            claimedPaths: [],
            trashHandler: { trashed.append($0) }
        )
        XCTAssertTrue(didTrash)
        XCTAssertEqual(trashed.map(\.path), [pair.external.path])
        XCTAssertTrue(try store.managedLinks().isEmpty)
    }

    func testActiveMountExternalRootDoesNotHideDetachedCaches() throws {
        let missing = try makeExternal(name: "DetachedCacheAfterMount")
        let mount = ContainerMountRecord(
            appName: "OtherApp",
            bundleIdentifier: "com.example.otherapp",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: home.appendingPathComponent("Library/Containers/com.example.otherapp").path,
            volumeUUID: UUID().uuidString,
            volumeName: "OtherVol",
            externalRootPath: driveURL.path
        )
        try store.upsert(mount)
        let claimed = try DetachedCacheCleaner.collectLiveClaimedPaths(
            appTransferStore: AppTransferStore(directoryURL: root.appendingPathComponent("app-transfers")),
            mountStore: store
        )
        let items = DetachedCacheCleaner.scan(
            drives: [drive()],
            homeDir: home,
            store: store,
            claimedPaths: claimed
        )
        XCTAssertEqual(items.map(\.externalURL.path), [missing.external.path])
    }

    func testLiveAuditMatchesRealExternalDrives() throws {
        guard ProcessInfo.processInfo.environment["APPPORTS_LIVE_DETACHED_CACHE_AUDIT"] == "1" else {
            throw XCTSkip("Opt-in read-only audit against real external drives")
        }
        let realDrives = [
            RegisteredExternalDrive(id: "appdisks", path: "/Volumes/hano/appdisks", displayName: "appdisks", volumeUUID: nil),
            RegisteredExternalDrive(id: "hackintosh", path: "/Volumes/Hackintosh", displayName: "Hackintosh", volumeUUID: nil),
        ]
        let claimed = try DetachedCacheCleaner.collectLiveClaimedPaths()
        let items = DetachedCacheCleaner.scan(
            drives: realDrives,
            homeDir: FileManager.default.homeDirectoryForCurrentUser,
            store: .shared,
            claimedPaths: claimed
        )
        print("LIVE_AUDIT_COUNT=\(items.count)")
        for item in items {
            print("LIVE_AUDIT_ITEM: name=\(item.name) type=\(item.dataDirType.rawValue) reason=\(item.reason) bytes=\(item.sizeBytes) path=\(item.externalURL.path)")
        }
    }
}
