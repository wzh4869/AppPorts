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

    @Test("CustomDirsView.resolveVolumeMigrationTarget supports online non-APFS/SMB drives without redirecting to unrelated APFS")
    func customDirVolumeTargetResolutionSupportsOnlineNonAPFS() {
        let apfsDrive = URL(fileURLWithPath: "/Volumes/APFS_SSD")
        let exfatDrive = URL(fileURLWithPath: "/Volumes/ExFAT_Share")
        let offlineDrive = URL(fileURLWithPath: "/Volumes/Offline_USB")
        let apfsCandidate = ExternalVolumeCatalog.Candidate(
            deviceIdentifier: "disk5",
            model: "SSD",
            totalBytes: 1_000_000_000,
            availableBytes: 500_000_000,
            url: apfsDrive,
            mountedVolumeURLs: [apfsDrive],
            isEncrypted: false
        )

        // 1. Online non-APFS/SMB recorded drive must stay on itself, never redirected to APFS fallback.
        let resolvedExfat = CustomDirsView.resolveVolumeMigrationTarget(
            recordedBaseURL: exfatDrive,
            catalog: [apfsCandidate],
            fallbackURL: apfsDrive,
            isOnlineExternal: { $0.path == exfatDrive.path }
        )
        if case .ready(let target) = resolvedExfat {
            #expect(target == exfatDrive)
        } else {
            Issue.record("Expected online non-APFS recorded drive to resolve as .ready")
        }

        // 2. Offline recorded drive falls back to an online non-APFS/SMB fallback drive when APFS catalog is empty.
        let resolvedFallback = CustomDirsView.resolveVolumeMigrationTarget(
            recordedBaseURL: offlineDrive,
            catalog: [],
            fallbackURL: exfatDrive,
            isOnlineExternal: { $0.path == exfatDrive.path }
        )
        if case .ready(let target) = resolvedFallback {
            #expect(target == exfatDrive)
        } else {
            Issue.record("Expected online non-APFS fallback drive to resolve as .ready")
        }

        // 3. Offline recorded drive with offline fallback resolves as .unavailable.
        let unavailable = CustomDirsView.resolveVolumeMigrationTarget(
            recordedBaseURL: offlineDrive,
            catalog: [],
            fallbackURL: offlineDrive,
            isOnlineExternal: { _ in false }
        )
        if case .unavailable = unavailable {
            // Expected
        } else {
            Issue.record("Expected .unavailable when neither recorded nor fallback drive is online")
        }
    }

    @Test("CustomDirConfigStore.updateCarrier updates externalBasePath when volume migration falls back to another drive")
    @MainActor
    func customDirConfigStoreUpdateCarrierSyncsExternalBasePath() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-CustomStoreSync-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let localDir = home.appendingPathComponent("Work", isDirectory: true)
        let driveA = root.appendingPathComponent("DriveA", isDirectory: true)
        let driveB = root.appendingPathComponent("DriveB", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = CustomDirConfigStore(defaults: defaults)
        let config = CustomDirConfig(localPath: localDir.path, externalBasePath: driveA.path, carrier: .link)
        try store.insert(config, homeURL: home)

        try store.updateCarrier(.volume, externalBasePath: driveB.path, for: config.id)
        let updated = try #require(store.configs.first)
        #expect(updated.carrier == .volume)
        #expect(updated.externalBasePath == driveB.path)
    }

    @Test("Batch migration records carrier only for the pair whose own probe passed")
    @MainActor
    func batchMigrationCarrierUpdateIsScopedToPassedPair() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-CarrierScope-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let localA = home.appendingPathComponent("WorkA", isDirectory: true)
        let localB = home.appendingPathComponent("WorkB", isDirectory: true)
        let driveA = root.appendingPathComponent("DriveA", isDirectory: true)
        let driveA2 = root.appendingPathComponent("DriveA2", isDirectory: true)
        let driveB = root.appendingPathComponent("DriveB", isDirectory: true)
        for directory in [localA, localB, driveA, driveA2, driveB] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        let store = CustomDirConfigStore(defaults: defaults)
        let configA = CustomDirConfig(localPath: localA.path, externalBasePath: driveA.path, carrier: .link)
        let configB = CustomDirConfig(localPath: localB.path, externalBasePath: driveA2.path, carrier: .link)
        try store.insert(configA, homeURL: home)
        try store.insert(configB, homeURL: home)

        CustomDirsView.recordCarrierForStartedMigration(
            pair: CustomDirPair.pendingMigration(for: configA),
            carrier: .volume,
            resolvedTarget: driveB,
            configStore: store
        )

        let updatedA = try #require(store.configs.first { $0.id == configA.id })
        let untouchedB = try #require(store.configs.first { $0.id == configB.id })
        #expect(updatedA.carrier == .volume)
        #expect(updatedA.externalBasePath == driveB.path)
        #expect(untouchedB.carrier == .link)
        #expect(untouchedB.externalBasePath == driveA2.path)
    }

    @Test("ExternalDriveRegistry deduplicates renamed drive entries during register and updateMetadata")
    @MainActor
    func externalDriveRegistryDeduplicatesOnRegisterAndUpdateMetadata() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = ExternalDriveRegistry(defaults: defaults)
        let oldURL = URL(fileURLWithPath: "/Volumes/SSD_Old")
        let newURL = URL(fileURLWithPath: "/Volumes/SSD_New")

        // Seed an old UUID-backed entry and a path-only entry for the renamed mount path.
        _ = registry.register(url: oldURL, displayName: "SSD_Old", volumeUUID: "RENAME-UUID-1", probeVolume: false)
        _ = registry.register(url: newURL, displayName: "SSD_New", volumeUUID: nil, probeVolume: false)
        #expect(registry.drives.count == 2)

        // Probing/registering the renamed path with the physical UUID must collapse duplicates to 1 unique ID.
        let merged = registry.register(url: newURL, displayName: "SSD_New", volumeUUID: "RENAME-UUID-1", probeVolume: false)
        #expect(registry.drives.count == 1)
        #expect(Set(registry.drives.map(\.id)).count == 1)
        #expect(merged.id == "uuid:RENAME-UUID-1")
        #expect(merged.path == newURL.path)

        // Repeat the same collision path via `updateMetadata`.
        let anotherURL = URL(fileURLWithPath: "/Volumes/SSD_ThirdName")
        _ = registry.register(url: anotherURL, displayName: "SSD_ThirdName", volumeUUID: nil, probeVolume: false)
        #expect(registry.drives.count == 2)
        registry.updateMetadata(for: anotherURL, volumeUUID: "RENAME-UUID-1", formatHint: "APFS", isNetworkShare: false)
        #expect(registry.drives.count == 1)
        #expect(Set(registry.drives.map(\.id)).count == 1)
        #expect(registry.drives.first?.path == anotherURL.path)
        #expect(registry.drives.first?.formatHint == "APFS")
    }

    @Test("Offline drive pruning refuses to prune on corrupt ledger and preserves drives with native APFS or external backup records")
    @MainActor
    func pruneOfflineDrivesGuardsLedgerAndRecognizesNativeAPFSAndBackup() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-PruneGuard-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let registry = ExternalDriveRegistry(defaults: defaults)
        let onlineDrive = registry.register(url: URL(fileURLWithPath: "/Volumes/OnlineSSD"), volumeUUID: "ONLINE-UUID", probeVolume: false)
        let offlineDrive = registry.register(url: URL(fileURLWithPath: "/Volumes/OfflineAPFS"), volumeUUID: "APFS-SUBVOL-UUID", probeVolume: false)

        // 1. Corrupt ledger file -> `recordsForInspection()` throws -> must NOT prune offline drives.
        let corruptFile = root.appendingPathComponent("corrupt-mounts.plist")
        try Data("not-a-valid-plist".utf8).write(to: corruptFile)
        let corruptStore = ContainerMountStore(fileURL: corruptFile)
        let removedOnCorrupt = registry.pruneOfflineUnmigratedDrives(
            store: corruptStore,
            isOnlineCheck: { $0.id == onlineDrive.id }
        )
        #expect(removedOnCorrupt.isEmpty)
        #expect(registry.drives.count == 2)

        // 2. Native APFS mount record matched by `volumeUUID` protects offline drive from pruning.
        let mountRecord = ContainerMountRecord(
            appName: "Example",
            bundleIdentifier: "com.example.apfs",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: "/Users/test/Library/Containers/com.example.apfs",
            volumeUUID: "APFS-SUBVOL-UUID",
            volumeName: "AppPorts-Example",
            externalRootPath: "/Volumes/RenamedSSD",
            backingEngine: .apfsSubvolume
        )
        let apfsInspection = ContainerMountStore.Inspection(
            mounts: [mountRecord],
            cleanups: [],
            transfers: [],
            managedLinks: [],
            remountInterventions: [:],
            preservedMaterials: [],
            pools: [],
            validationError: nil
        )
        #expect(ExternalDriveRegistry.hasMigratedAssets(
            for: offlineDrive,
            inspection: apfsInspection,
            customDirConfigs: [],
            legacyImageRecord: nil,
            linkedAppTargetPaths: []
        ))

        // 3. Symlink-restore transfer with external `backupPath` protects offline drive from pruning.
        let restoreBackupDrive = RegisteredExternalDrive(
            id: "uuid:RESTORE-DISK-UUID",
            path: "/Volumes/RestoreDisk",
            displayName: "RestoreDisk",
            volumeUUID: "RESTORE-DISK-UUID"
        )
        let restoreTransfer = DataTransferRecord(
            mode: .symlink,
            direction: .restore,
            appName: "Example",
            dataDirType: DataDirType.applicationSupport.rawValue,
            originalPath: "/Users/test/Library/Application Support/Example",
            activePath: "/Users/test/Library/Application Support/Example",
            destinationPath: "/Users/test/Library/Application Support/Example",
            backupPath: "/Volumes/RestoreDisk/AppData/Example",
            sourceIdentity: DataPathIdentity(device: 1, inode: 2, volumeUUID: "RESTORE-DISK-UUID"),
            backupIdentity: DataPathIdentity(device: 1, inode: 2, volumeUUID: "RESTORE-DISK-UUID")
        )
        let backupInspection = ContainerMountStore.Inspection(
            mounts: [],
            cleanups: [],
            transfers: [restoreTransfer],
            managedLinks: [],
            remountInterventions: [:],
            preservedMaterials: [],
            pools: [],
            validationError: nil
        )
        #expect(ExternalDriveRegistry.hasMigratedAssets(
            for: restoreBackupDrive,
            inspection: backupInspection,
            customDirConfigs: [],
            legacyImageRecord: nil,
            linkedAppTargetPaths: []
        ))
    }

    @Test("ContentView.moveOutBlockedMessage explains non-movable apps and yields nil when any app is movable")
    func moveOutBlockedMessageExplainsBlockedDrops() {
        let running = AppItem(name: "Running.app", path: URL(fileURLWithPath: "/Applications/Running.app"), status: AppStatus.local, isRunning: true)
        let system = AppItem(name: "Safari.app", path: URL(fileURLWithPath: "/System/Applications/Safari.app"), status: AppStatus.local, isSystemApp: true)
        let linked = AppItem(name: "Moved.app", path: URL(fileURLWithPath: "/Applications/Moved.app"), status: AppStatus.linked)
        let movable = AppItem(name: "Normal.app", path: URL(fileURLWithPath: "/Applications/Normal.app"), status: AppStatus.local)

        #expect(ContentView.moveOutBlockedMessage(for: [], hasActiveJob: { _ in false }) == nil)
        #expect(ContentView.moveOutBlockedMessage(for: [running, movable], hasActiveJob: { _ in false }) == nil)
        #expect(ContentView.moveOutBlockedMessage(for: [running], hasActiveJob: { _ in false }) == String(format: "「%@」正在运行中，请先退出应用。".localized, running.displayName))
        #expect(ContentView.moveOutBlockedMessage(for: [system], hasActiveJob: { _ in false }) == "系统自带应用无法迁移。".localized)
        #expect(ContentView.moveOutBlockedMessage(for: [linked], hasActiveJob: { _ in false }) == "已迁移到外部存储".localized)
        #expect(ContentView.moveOutBlockedMessage(for: [movable], hasActiveJob: { _ in true }) == "任务正在处理中".localized)
    }
}
