//
//  MultiDriveAndDropTests.swift
//  AppPortsTests
//
//  Unit tests for multi-drive registration/scoping and Overview drag-and-drop classification.
//

import Foundation
import Testing
@testable import AppPorts

@Suite("Multi-drive registry, overview scoping, and drag-and-drop classification")
struct MultiDriveAndDropTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "com.shimoko.AppPorts.MultiDriveTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    @Test("ExternalDriveRegistry registers, deduplicates by UUID and path, persists, and removes without touching disk")
    @MainActor
    func registryRegistersDeduplicatesAndRemoves() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-Registry-\(UUID().uuidString)", isDirectory: true)
        let driveA = root.appendingPathComponent("DriveA", isDirectory: true)
        let driveB = root.appendingPathComponent("DriveB", isDirectory: true)
        try FileManager.default.createDirectory(at: driveA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = ExternalDriveRegistry(defaults: defaults)
        #expect(registry.drives.isEmpty)

        let first = registry.register(url: driveA, displayName: "SSD-A", volumeUUID: "aaaa-1111", formatHint: "APFS", probeVolume: false)
        let second = registry.register(url: driveB, displayName: "SSD-B", volumeUUID: "bbbb-2222", formatHint: "exFAT", probeVolume: false)
        #expect(registry.drives.count == 2)
        #expect(first.volumeUUID == "AAAA-1111")
        #expect(second.formatHint == "exFAT")

        // Re-registering the same path updates metadata in place rather than duplicating.
        _ = registry.register(url: driveA, displayName: "SSD-A-Renamed", volumeUUID: "AAAA-1111", formatHint: "APFS", probeVolume: false)
        #expect(registry.drives.count == 2)
        #expect(registry.drives.first(where: { $0.path == first.path })?.displayName == "SSD-A-Renamed")

        // Reloading from UserDefaults restores persisted drives.
        let reloaded = ExternalDriveRegistry(defaults: defaults)
        #expect(reloaded.drives.count == 2)

        // Removing from registry preserves the directory on disk.
        reloaded.remove(id: first.id)
        #expect(reloaded.drives.count == 1)
        #expect(FileManager.default.fileExists(atPath: driveA.path))
    }

    @Test("ExternalDriveRegistry collapses subdirectories on the same physical volume across register, seed, and reload")
    @MainActor
    func registryDeduplicatesSamePhysicalVolumeSubdirectories() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-Dedup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        // 1. Legacy persisted duplicates under `/Volumes/hano/appdisks` and `/Volumes/hano` collapse on load, preferring ExternalDrivePath.
        let legacyEntries = [
            RegisteredExternalDrive(
                id: "path:/Volumes/hano/appdisks",
                path: "/Volumes/hano/appdisks",
                displayName: "appdisks",
                volumeUUID: "304887CE-13A4-4631-81FC-772DB32D13BE",
                formatHint: "APFS",
                lastUsedAt: Date(timeIntervalSince1970: 200)
            ),
            RegisteredExternalDrive(
                id: "uuid:304887CE-13A4-4631-81FC-772DB32D13BE",
                path: "/Volumes/hano",
                displayName: "hano",
                volumeUUID: "304887CE-13A4-4631-81FC-772DB32D13BE",
                formatHint: "APFS",
                lastUsedAt: Date(timeIntervalSince1970: 100)
            )
        ]
        defaults.set(try JSONEncoder().encode(legacyEntries), forKey: ExternalDriveRegistry.defaultsKey)
        defaults.set("/Volumes/hano", forKey: "ExternalDrivePath")

        let registry = ExternalDriveRegistry(defaults: defaults)
        #expect(registry.drives.count == 1)
        #expect(registry.drives.first?.path == "/Volumes/hano")
        #expect(registry.drives.first?.displayName == "hano")
        #expect(registry.drives.first?.id == "uuid:304887CE-13A4-4631-81FC-772DB32D13BE")

        // 2. Seeding from historical mounts at `/Volumes/hano/appdisks` must not re-add a duplicate entry or overwrite `/Volumes/hano`.
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "WeChat",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("LocalWeChat").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WeChat",
            externalRootPath: "/Volumes/hano/appdisks",
            backingVolumeUUID: nil
        ))
        registry.seedFromExistingState(
            currentURL: URL(fileURLWithPath: "/Volumes/hano"),
            store: store,
            probeVolume: false
        )
        #expect(registry.drives.count == 1)
        #expect(registry.drives.first?.path == "/Volumes/hano")

        // 3. Offline `/Volumes/OfflineDisk` and `/Volumes/OfflineDisk/sub` without UUIDs collapse by volume root.
        let offlineEntries = [
            RegisteredExternalDrive(id: "path:/Volumes/OfflineDisk/sub", path: "/Volumes/OfflineDisk/sub", displayName: "sub", volumeUUID: nil),
            RegisteredExternalDrive(id: "path:/Volumes/OfflineDisk", path: "/Volumes/OfflineDisk", displayName: "OfflineDisk", volumeUUID: nil)
        ]
        let offlineDeduped = ExternalDriveRegistry.deduplicate(offlineEntries, preferredActivePath: nil)
        #expect(offlineDeduped.count == 1)
        #expect(offlineDeduped.first?.path == "/Volumes/OfflineDisk")
    }

    @Test("ExternalDriveRegistry.belongsToDrive matches UUIDs, nested paths, and offline volume roots accurately")
    func belongsToDriveMatchingRules() {
        let driveA = URL(fileURLWithPath: "/Volumes/SSD1")
        let driveB = URL(fileURLWithPath: "/Volumes/SSD2")

        #expect(ExternalDriveRegistry.belongsToDrive(
            recordPath: "/Volumes/SSD1/AppPorts/WeChat",
            recordVolumeUUID: nil,
            targetURL: driveA,
            targetVolumeRoot: "/Volumes/SSD1",
            targetVolumeUUID: "UUID-A"
        ))
        #expect(!ExternalDriveRegistry.belongsToDrive(
            recordPath: "/Volumes/SSD2/AppPorts/WeChat",
            recordVolumeUUID: "UUID-B",
            targetURL: driveA,
            targetVolumeRoot: "/Volumes/SSD1",
            targetVolumeUUID: "UUID-A"
        ))
        // Renamed mount point still matches via backing volume UUID.
        #expect(ExternalDriveRegistry.belongsToDrive(
            recordPath: "/Volumes/OldName/AppPorts.sparsebundle",
            recordVolumeUUID: "uuid-b",
            targetURL: driveB,
            targetVolumeRoot: "/Volumes/SSD2",
            targetVolumeUUID: "UUID-B"
        ))
        // Auto-mount staging roots under /Volumes/AppPorts-* are excluded from externalVolumeRoot.
        #expect(ExternalDriveRegistry.externalVolumeRoot(from: "/Volumes/AppPorts-WeChat-abc123") == nil)
        #expect(ExternalDriveRegistry.externalVolumeRoot(from: "/Volumes/SSD1/Apps") == "/Volumes/SSD1")
    }

    @Test("OverviewDashboardModel scopes categories and attention items to the active drive in multi-drive mode")
    @MainActor
    func overviewScopesCategoriesAndAttentionPerDrive() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-MultiDriveOverview-\(UUID().uuidString)", isDirectory: true)
        let driveA = root.appendingPathComponent("SSD1", isDirectory: true)
        let driveB = root.appendingPathComponent("SSD2", isDirectory: true)
        let linkDestA = driveA.appendingPathComponent("LinkedA", isDirectory: true)
        let linkDestB = driveB.appendingPathComponent("LinkedB", isDirectory: true)
        try FileManager.default.createDirectory(at: linkDestA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: linkDestB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let mountA = ContainerMountRecord(
            appName: "WeChat",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("LocalWeChat").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WeChat",
            externalRootPath: driveA.path,
            backingVolumeUUID: "DISK-A-UUID"
        )
        let mountB = ContainerMountRecord(
            appName: "Docker",
            bundleIdentifier: "com.docker.docker",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("LocalDocker").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Docker",
            externalRootPath: driveB.path,
            backingVolumeUUID: "DISK-B-UUID"
        )
        try store.upsert(mountA)
        try store.upsert(mountB)
        try store.upsertManagedLink(ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: root.appendingPathComponent("OrigA").path,
            destinationPath: linkDestA.path,
            destinationIdentity: try DataPathIdentity.capture(linkDestA),
            appName: "CustomA",
            dataDirType: "custom"
        ))
        try store.upsertManagedLink(ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: root.appendingPathComponent("OrigB").path,
            destinationPath: linkDestB.path,
            destinationIdentity: try DataPathIdentity.capture(linkDestB),
            appName: "CustomB",
            dataDirType: "custom"
        ))

        let registered = [
            RegisteredExternalDrive(id: "drive-a", path: driveA.path, displayName: "SSD1", volumeUUID: "DISK-A-UUID", formatHint: "APFS"),
            RegisteredExternalDrive(id: "drive-b", path: driveB.path, displayName: "SSD2", volumeUUID: "DISK-B-UUID", formatHint: "APFS")
        ]

        // Mark mountA as mounted, mountB as unmounted -> SSD2 has an unmounted attention item.
        let mountedPaths: Set<String> = [DiskEjectionController.standardizedPath(mountA.mountPointPath)]
        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { url in mountedPaths.contains(DiskEjectionController.standardizedPath(url.path)) },
            agentReadyProvider: { true },
            remountActiveProvider: { false }
        )

        model.refresh(
            externalDriveURL: driveA,
            externalApps: [],
            legacyImageRecord: nil,
            registeredDrives: registered
        )
        for _ in 0..<60 where model.isRefreshing {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        // Viewing SSD1: sees only 1 APFS volume + 1 symlink, knows SSD2 has 2 other items and pending attention.
        #expect(model.totalDataItemsCount == 2)
        #expect(model.otherDrivesAssetCount == 2)
        #expect(model.otherDriveAttentionIDs.contains("drive-b"))
        let apfsItemsA = model.categories.first(where: { $0.kind == .apfsVolumes })?.items ?? []
        #expect(apfsItemsA.count == 1)
        #expect(apfsItemsA.first?.title.contains("WeChat") == true)

        // Switching to SSD2: sees only Docker + LinkedB, and SSD1 has no pending attention.
        model.refresh(
            externalDriveURL: driveB,
            externalApps: [],
            legacyImageRecord: nil,
            registeredDrives: registered
        )
        for _ in 0..<60 where model.isRefreshing {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(model.totalDataItemsCount == 2)
        #expect(model.otherDrivesAssetCount == 2)
        #expect(!model.otherDriveAttentionIDs.contains("drive-a"))
        let apfsItemsB = model.categories.first(where: { $0.kind == .apfsVolumes })?.items ?? []
        #expect(apfsItemsB.count == 1)
        #expect(apfsItemsB.first?.title.contains("Docker") == true)

        // Switching back to SSD1 synchronously restores cached categories before the async refresh finishes.
        model.refresh(
            externalDriveURL: driveA,
            externalApps: [],
            legacyImageRecord: nil,
            registeredDrives: registered
        )
        let restoredImmediately = model.categories.first(where: { $0.kind == .apfsVolumes })?.items ?? []
        #expect(restoredImmediately.count == 1)
        #expect(restoredImmediately.first?.title.contains("WeChat") == true)
    }

    @Test("OverviewDropClassifier separates local apps and folders and rejects unsafe or unsupported drops")
    func dropClassifierValidatesBoundaries() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-DropTest-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let fakeExternal = root.appendingPathComponent("External", isDirectory: true)
        let validApp = root.appendingPathComponent("Demo.app", isDirectory: true)
        let invalidApp = root.appendingPathComponent("Broken.app", isDirectory: true)
        let validFolder = fakeHome.appendingPathComponent("Projects/Clips", isDirectory: true)
        let protectedFolder = fakeHome.appendingPathComponent("Documents", isDirectory: true)
        let externalFolder = fakeExternal.appendingPathComponent("AlreadyOutside", isDirectory: true)
        let plainFile = fakeHome.appendingPathComponent("notes.txt")
        let symlinkURL = fakeHome.appendingPathComponent("LinkedFolder")

        try FileManager.default.createDirectory(at: validApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("<plist/>".utf8).write(to: validApp.appendingPathComponent("Contents/Info.plist"))
        try FileManager.default.createDirectory(at: invalidApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: validFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: protectedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalFolder, withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: plainFile)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: validFolder)
        defer { try? FileManager.default.removeItem(at: root) }

        let result = OverviewDropClassifier.classify(
            urls: [
                validApp,
                validApp, // duplicate should be deduplicated
                invalidApp,
                validFolder,
                protectedFolder,
                fakeHome,
                externalFolder,
                plainFile,
                symlinkURL
            ],
            externalDriveURL: fakeExternal,
            existingCustomDirConfigs: [],
            homeURL: fakeHome
        )

        #expect(result.applications.count == 1)
        #expect(result.applications.first?.lastPathComponent == "Demo.app")
        #expect(result.folders.count == 1)
        #expect(result.folders.first?.lastPathComponent == "Clips")
        #expect(result.rejected.count == 6)
    }

    @Test("ExternalDriveRegistry prunes offline transient drives without migrated assets while preserving migrated or sole drives")
    @MainActor
    func pruneOfflineUnmigratedDrivesBehavior() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-PruneDrives-\(UUID().uuidString)", isDirectory: true)
        let hano = root.appendingPathComponent("hano", isDirectory: true)
        let transient = root.appendingPathComponent("Install macOS Sequoia", isDirectory: true)
        let migratedOffline = root.appendingPathComponent("WorkSSD", isDirectory: true)
        try FileManager.default.createDirectory(at: hano, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: transient, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: migratedOffline, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = ExternalDriveRegistry(defaults: defaults)
        let hanoDrive = registry.register(url: hano, displayName: "hano", volumeUUID: "HANO-UUID", formatHint: "APFS", probeVolume: false)
        let transientDrive = registry.register(url: transient, displayName: "Install macOS Sequoia", volumeUUID: "SEQ-UUID", formatHint: "HFS+", probeVolume: false)
        let migratedOfflineDrive = registry.register(url: migratedOffline, displayName: "WorkSSD", volumeUUID: "WORK-UUID", formatHint: "APFS", probeVolume: false)

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "Docker",
            bundleIdentifier: "com.docker.docker",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("LocalDocker").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Docker",
            externalRootPath: migratedOffline.path,
            backingVolumeUUID: "WORK-UUID"
        ))

        // Only `hano` is online. `transient` has zero migrated assets -> pruned; `migratedOffline` has a mount record -> kept.
        let removed = registry.pruneOfflineUnmigratedDrives(
            store: store,
            isOnlineCheck: { $0.id == hanoDrive.id }
        )
        #expect(removed.map(\.id) == [transientDrive.id])
        #expect(Set(registry.drives.map(\.id)) == [hanoDrive.id, migratedOfflineDrive.id])

        // Even if every remaining drive goes offline and unmigrated, a sole drive is never removed.
        let singleDefaults = makeIsolatedDefaults()
        defer { singleDefaults.0.removePersistentDomain(forName: singleDefaults.1) }
        let singleRegistry = ExternalDriveRegistry(defaults: singleDefaults.0)
        _ = singleRegistry.register(url: transient, displayName: "OnlyDrive", volumeUUID: "ONLY-UUID", probeVolume: false)
        let removedFromSingle = singleRegistry.pruneOfflineUnmigratedDrives(isOnlineCheck: { _ in false })
        #expect(removedFromSingle.isEmpty)
        #expect(singleRegistry.drives.count == 1)
    }

    @Test("DiskEjectionPauseStore.removePauses removes matching pauses while preserving other drives and DiskEjectionController scopes relevantPauses")
    @MainActor
    func ejectionPausesAreScopedAndRemovablePerDrive() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-PauseScope-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let mountStore = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let store = DiskEjectionPauseStore(store: mountStore)
        let seqDisk = ExternalDiskInventory.Disk(
            deviceIdentifier: "disk8",
            connectionID: "boot:88",
            displayName: "Install macOS Sequoia",
            volumeUUIDs: ["SEQ-UUID"],
            containerUUIDs: [],
            mountPaths: ["/Volumes/Install macOS Sequoia"]
        )
        let hanoDisk = ExternalDiskInventory.Disk(
            deviceIdentifier: "disk5",
            connectionID: "boot:55",
            displayName: "hano",
            volumeUUIDs: ["HANO-UUID"],
            containerUUIDs: [],
            mountPaths: ["/Volumes/hano"]
        )
        _ = try store.pause(seqDisk)
        let keptPause = try store.pause(hanoDisk)

        let controller = DiskEjectionController(
            service: DiskEjectionService(
                store: mountStore,
                inventory: { .init(disks: []) },
                physicalState: { _ in .offline }
            )
        )
        await controller.refresh()
        #expect(controller.pauses.count == 2)
        #expect(controller.relevantPauses(for: URL(fileURLWithPath: "/Volumes/hano/appdisks")).map(\.connectionID) == ["boot:55"])
        #expect(controller.relevantPauses(for: URL(fileURLWithPath: "/Volumes/Install macOS Sequoia")).map(\.connectionID) == ["boot:88"])
        #expect(controller.relevantPauses(for: URL(fileURLWithPath: "/Volumes/OtherSSD")).isEmpty)

        let afterRemoval = try store.removePauses { $0.connectionID == "boot:88" }
        #expect(afterRemoval.pauses == [keptPause])
    }

    @Test("ExternalDriveRegistry.deduplicate transitively merges groups bridged by volume root and UUID")
    @MainActor
    func deduplicateTransitivelyMergesBridgedGroups() {
        let entries = [
            RegisteredExternalDrive(
                id: "uuid:DISK-1",
                path: "/Volumes/Disk1",
                displayName: "Disk1",
                volumeUUID: "DISK-1",
                lastUsedAt: Date(timeIntervalSince1970: 100)
            ),
            RegisteredExternalDrive(
                id: "path:/Volumes/Disk1Renamed/Apps",
                path: "/Volumes/Disk1Renamed/Apps",
                displayName: "Apps",
                volumeUUID: nil,
                lastUsedAt: Date(timeIntervalSince1970: 200)
            ),
            // Bridges group 0 (same UUID DISK-1) and group 1 (same volume root /Volumes/Disk1Renamed).
            RegisteredExternalDrive(
                id: "uuid:DISK-1-bridge",
                path: "/Volumes/Disk1Renamed",
                displayName: "Disk1Renamed",
                volumeUUID: "DISK-1",
                lastUsedAt: Date(timeIntervalSince1970: 300)
            )
        ]

        let deduplicated = ExternalDriveRegistry.deduplicate(entries, preferredActivePath: "/Volumes/Disk1Renamed")
        #expect(deduplicated.count == 1)
        #expect(deduplicated.first?.path == "/Volumes/Disk1Renamed")
        #expect(deduplicated.first?.id == "uuid:DISK-1")
    }

    @Test("OverviewDropClassifier rejects nested parent-child folders dropped in the same batch")
    func dropClassifierRejectsNestedFoldersInSameBatch() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-DropOverlap-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let fakeExternal = root.appendingPathComponent("External", isDirectory: true)
        let parentFolder = fakeHome.appendingPathComponent("Documents/Projects", isDirectory: true)
        let childFolder = parentFolder.appendingPathComponent("ClientA", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeExternal, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: childFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let result = OverviewDropClassifier.classify(
            urls: [parentFolder, childFolder],
            externalDriveURL: fakeExternal,
            existingCustomDirConfigs: [],
            homeURL: fakeHome
        )
        #expect(result.folders.count == 1)
        #expect(result.folders.first?.standardizedFileURL == parentFolder.standardizedFileURL)
        #expect(result.rejected.count == 1)
        #expect(result.rejected.first?.url.standardizedFileURL == childFolder.standardizedFileURL)
    }
}
