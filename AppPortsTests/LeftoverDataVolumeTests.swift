//
//  LeftoverDataVolumeTests.swift
//  AppPortsTests
//

import AppKit
import Foundation
import SwiftUI
import Testing
import XCTest
@testable import AppPorts

struct LeftoverDataVolumeTests {
    @Test("Detects leftover volumes only when host app or associated desktop IDE is absent")
    func detectsLeftoverVolumesSafely() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-LeftoverDetect-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let home = root.appendingPathComponent("Home", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let installedWeChat = ContainerMountRecord(
            appName: "WeChat.app",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: home.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WeChat",
            externalRootPath: drive.path
        )
        let uninstalledApp = ContainerMountRecord(
            appName: "OldEditor.app",
            bundleIdentifier: "com.example.oldeditor",
            dataDirType: DataDirType.applicationSupport.rawValue,
            mountPointPath: home.appendingPathComponent("Library/Application Support/OldEditor").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-OldEditor",
            externalRootPath: drive.path
        )
        let uninstalledToolIDE = ContainerMountRecord(
            appName: "Antigravity IDE 数据",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: home.appendingPathComponent(".gemini/antigravity-ide").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Antigravity_IDE",
            externalRootPath: drive.path
        )
        let cliTool = ContainerMountRecord(
            appName: "npm 缓存",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: home.appendingPathComponent(".npm").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-npm",
            externalRootPath: drive.path
        )
        let stubMigratedApp = ContainerMountRecord(
            appName: "WorkBuddy 插件",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: home.appendingPathComponent(".workbuddy/plugins").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WorkBuddy-plugins",
            externalRootPath: drive.path
        )

        // WorkBuddy.app exists as an `.appports.stub` portal; `.npm` is a CLI tool; WeChat is installed.
        let presence = InstalledAppPresenceSnapshot(
            bundleIdentifiers: ["com.tencent.xinWeChat", "com.tencent.workbuddy.mac.appports.stub"],
            appNames: ["WeChat.app", "WorkBuddy.app"],
            workspaceLookup: { _ in nil }
        )

        let detected = LeftoverDataVolumeService.detectLeftoverVolumes(
            mounts: [installedWeChat, uninstalledApp, uninstalledToolIDE, cliTool, stubMigratedApp],
            transfers: [],
            cleanups: [],
            preservedMaterials: [],
            homeDirectory: home,
            presence: presence,
            isMountPoint: { _ in false },
            measureSizeBytes: { rec, _ in
                rec.volumeName == "AppPorts-Antigravity_IDE" ? 1_590_000_000 : 512_000_000
            }
        )

        #expect(Set(detected.map(\.record.volumeName)) == ["AppPorts-OldEditor", "AppPorts-Antigravity_IDE"])
        let ideItem = try #require(detected.first { $0.record.volumeName == "AppPorts-Antigravity_IDE" })
        #expect(ideItem.sizeBytes == 1_590_000_000)
        if case .toolAppUninstalled(let names) = ideItem.reason {
            #expect(names.contains("Antigravity IDE.app"))
        } else {
            Issue.record("Expected toolAppUninstalled reason")
        }
    }

    @Test("Detects leftover volumes for WorkBuddy root, Qoder, and Qoder CN when host apps are absent")
    func detectsWorkBuddyQoderAndQoderCNLeftoverVolumes() {
        let home = URL(fileURLWithPath: "/tmp/leftover-test-home-wb-qoder")
        let drive = URL(fileURLWithPath: "/Volumes/TestExternal")

        let workBuddyRoot = ContainerMountRecord(
            appName: "WorkBuddy 数据",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: home.appendingPathComponent(".workbuddy").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WorkBuddy",
            externalRootPath: drive.path
        )
        let qoderRoot = ContainerMountRecord(
            appName: "Qoder 数据",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: home.appendingPathComponent(".qoder").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Qoder",
            externalRootPath: drive.path
        )
        let qoderCNRoot = ContainerMountRecord(
            appName: "Qoder CN 数据",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: home.appendingPathComponent(".qoder-cn").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Qoder-CN",
            externalRootPath: drive.path
        )

        let noneInstalled = InstalledAppPresenceSnapshot(
            bundleIdentifiers: [],
            appNames: [],
            workspaceLookup: { _ in nil }
        )
        let detectedAll = LeftoverDataVolumeService.detectLeftoverVolumes(
            mounts: [workBuddyRoot, qoderRoot, qoderCNRoot],
            transfers: [],
            cleanups: [],
            preservedMaterials: [],
            homeDirectory: home,
            presence: noneInstalled,
            isMountPoint: { _ in false },
            measureSizeBytes: { _, _ in 1024 }
        )
        #expect(Set(detectedAll.map(\.record.volumeName)) == ["AppPorts-WorkBuddy", "AppPorts-Qoder", "AppPorts-Qoder-CN"])

        let allInstalled = InstalledAppPresenceSnapshot(
            bundleIdentifiers: ["com.tencent.workbuddy.mac", "com.qoder.app", "com.qodercn.app"],
            appNames: ["WorkBuddy.app", "Qoder.app", "Qoder CN.app"],
            workspaceLookup: { _ in nil }
        )
        let detectedNone = LeftoverDataVolumeService.detectLeftoverVolumes(
            mounts: [workBuddyRoot, qoderRoot, qoderCNRoot],
            transfers: [],
            cleanups: [],
            preservedMaterials: [],
            homeDirectory: home,
            presence: allInstalled,
            isMountPoint: { _ in false },
            measureSizeBytes: { _, _ in 1024 }
        )
        #expect(detectedNone.isEmpty)
    }

    @Test("Trashed app URLs do not prevent leftover volume detection, and pending cleanups block detection")
    func trashedAppAndPendingCleanupGuards() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-LeftoverTrash-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let trashApp = root.appendingPathComponent(".Trash/Ghost.app", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashApp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let ghost = ContainerMountRecord(
            appName: "Ghost.app",
            bundleIdentifier: "com.example.ghost",
            dataDirType: DataDirType.caches.rawValue,
            mountPointPath: root.appendingPathComponent("GhostCache").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Ghost",
            externalRootPath: drive.path
        )
        let pendingCleanupApp = ContainerMountRecord(
            appName: "Pending.app",
            bundleIdentifier: "com.example.pending",
            dataDirType: DataDirType.caches.rawValue,
            mountPointPath: root.appendingPathComponent("PendingCache").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Pending",
            externalRootPath: drive.path
        )

        let presence = InstalledAppPresenceSnapshot(
            bundleIdentifiers: [],
            appNames: [],
            workspaceLookup: { id in
                id == "com.example.ghost" ? trashApp : nil
            }
        )

        let detected = LeftoverDataVolumeService.detectLeftoverVolumes(
            mounts: [ghost, pendingCleanupApp],
            transfers: [],
            cleanups: [ContainerCleanupRecord(
                kind: .migrationBackup,
                mountRecord: pendingCleanupApp,
                localPath: pendingCleanupApp.mountPointPath
            )],
            preservedMaterials: [],
            homeDirectory: root,
            presence: presence,
            isMountPoint: { _ in false },
            measureSizeBytes: { _, _ in nil }
        )

        #expect(detected.map(\.record.volumeName) == ["AppPorts-Ghost"])
    }

    @Test("OverviewDashboardModel surfaces leftover volumes only when online and not suppressed")
    @MainActor
    func overviewSurfacesLeftoverVolumesWhenOnline() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewLeftover-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "Ghost.app",
            bundleIdentifier: "com.example.ghost",
            dataDirType: DataDirType.applicationSupport.rawValue,
            mountPointPath: root.appendingPathComponent("GhostSupport").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Ghost",
            externalRootPath: drive.path
        ))

        let emptyPresence = InstalledAppPresenceSnapshot(
            bundleIdentifiers: [],
            appNames: [],
            workspaceLookup: { _ in nil }
        )
        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { _ in true },
            agentReadyProvider: { true },
            appPresenceProvider: { _, _ in emptyPresence }
        )
        model.refresh(externalDriveURL: drive, localApps: [], externalApps: [], legacyImageRecord: nil)
        for _ in 0..<200 where model.isRefreshing {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        #expect(model.leftoverVolumes.count == 1)
        let item = try #require(model.attentionItems.first { $0.kind == .leftoverVolumes })
        #expect(item.action == .openLeftoverVolumesSheet)

        // When suppressed (ejection yield), leftover attention is hidden.
        model.refresh(externalDriveURL: drive, localApps: [], externalApps: [], legacyImageRecord: nil, suppressVolumeAccess: true)
        for _ in 0..<200 where model.isRefreshing {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(!model.attentionItems.contains { $0.kind == .leftoverVolumes })
    }

    @Test("ContainerMountStore.removeLeftoverMount removes record while preserving safety invariants")
    func storeRemovesLeftoverMountAndRefusesWhenPendingCleanupExists() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-StoreLeftover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let record = ContainerMountRecord(
            appName: "Old.app",
            bundleIdentifier: "com.example.old",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: root.appendingPathComponent("OldData").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Old",
            externalRootPath: root.appendingPathComponent("Drive").path
        )
        try store.upsert(record)
        try store.setManuallyUnmounted(true, record: record)
        try store.setRemountIntervention(volumeUUID: record.volumeUUID, reason: "test")

        try store.removeLeftoverMount(record)
        let after = try store.recordsForInspection()
        #expect(after.mounts.isEmpty)
        #expect(try !store.isManuallyUnmounted(record))
        #expect(after.remountInterventions.isEmpty)
    }

    @Test("ContainerMountStore.removeLeftoverMount removes pooled volume UUID and zeros empty pool estimate")
    func storeRemoveLeftoverMountUpdatesPoolMembershipAndEstimate() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-StorePoolLeftover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let poolID = UUID()
        let firstUUID = UUID().uuidString.uppercased()
        let secondUUID = UUID().uuidString.uppercased()
        let imagePath = root.appendingPathComponent("Drive/AppPorts Volumes/AppPortsPool-1.sparsebundle").path
        try store.upsertPool(BackingPoolRecord(
            id: poolID,
            poolIndex: 1,
            imagePath: imagePath,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            backingVolumeUUID: "HOST-UUID",
            volumeUUIDs: [firstUUID, secondUUID],
            estimatedLogicalBytes: 500_000_000,
            healthState: .clean
        ))
        var first = ContainerMountRecord(
            appName: "First.app",
            bundleIdentifier: "com.example.first",
            dataDirType: DataDirType.applicationSupport.rawValue,
            mountPointPath: root.appendingPathComponent("FirstData").path,
            volumeUUID: firstUUID,
            volumeName: "AppPorts-First",
            externalRootPath: root.appendingPathComponent("Drive").path,
            backingEngine: .sparseBundle,
            imagePath: imagePath,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            backingVolumeUUID: "HOST-UUID",
            poolID: poolID
        )
        first.lastKnownLogicalUsedBytes = 200_000_000
        var second = ContainerMountRecord(
            appName: "Second.app",
            bundleIdentifier: "com.example.second",
            dataDirType: DataDirType.applicationSupport.rawValue,
            mountPointPath: root.appendingPathComponent("SecondData").path,
            volumeUUID: secondUUID,
            volumeName: "AppPorts-Second",
            externalRootPath: root.appendingPathComponent("Drive").path,
            backingEngine: .sparseBundle,
            imagePath: imagePath,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            backingVolumeUUID: "HOST-UUID",
            poolID: poolID
        )
        second.lastKnownLogicalUsedBytes = 150_000_000
        try store.upsert(first)
        try store.upsert(second)

        try store.removeLeftoverMount(first)
        let afterFirst = try #require(try store.pool(id: poolID))
        #expect(afterFirst.volumeUUIDs == [secondUUID])
        #expect(afterFirst.estimatedLogicalBytes == 300_000_000)

        try store.removeLeftoverMount(second)
        let afterSecond = try #require(try store.pool(id: poolID))
        #expect(afterSecond.volumeUUIDs.isEmpty)
        #expect(afterSecond.estimatedLogicalBytes == 0)
    }

    @Test("ContainerVolumeMigrator.deleteLeftoverVolume retires an empty shared pool bundle after removing its last record")
    func migratorRetiresEmptySharedPoolOnLeftoverDeletion() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-MigratorPoolLeftover-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let emptyMount = root.appendingPathComponent("PoolMount", isDirectory: true)
        let bundleURL = drive.appendingPathComponent("AppPorts Volumes/AppPortsPool-1.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyMount, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try Data("info".utf8).write(to: bundleURL.appendingPathComponent("Info.plist"))
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let poolID = UUID()
        let volumeUUID = UUID().uuidString.uppercased()
        try store.upsertPool(BackingPoolRecord(
            id: poolID,
            poolIndex: 1,
            imagePath: bundleURL.path,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            backingVolumeUUID: nil,
            volumeUUIDs: [volumeUUID],
            estimatedLogicalBytes: 128_000_000,
            healthState: .clean
        ))
        var record = ContainerMountRecord(
            appName: "PooledOld.app",
            bundleIdentifier: "com.example.pooled",
            dataDirType: DataDirType.applicationSupport.rawValue,
            mountPointPath: emptyMount.path,
            volumeUUID: volumeUUID,
            volumeName: "AppPorts-PooledOld",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: bundleURL.path,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            poolID: poolID
        )
        record.lastKnownLogicalUsedBytes = 128_000_000
        try store.upsert(record)

        let runner = FakePoolDeletionRunner(bundlePath: bundleURL.path, volumeUUID: volumeUUID)
        let disk = DiskUtility(runner: runner, commandTimeout: 5, administratorRunner: nil)
        let backend = SparseBundleBackend(store: store, disk: disk, runner: runner, commandTimeout: 5)
        let migrator = ContainerVolumeMigrator(
            disk: disk,
            store: store,
            isMountPoint: { _ in false },
            synchronizeAgent: { _ in },
            sparseBundleEngine: backend
        )

        try await migrator.deleteLeftoverVolume(record: record, detectWriters: { _ in [] })

        #expect(!FileManager.default.fileExists(atPath: bundleURL.path))
        #expect(!FileManager.default.fileExists(atPath: emptyMount.path))
        #expect(try store.recordsStrict().isEmpty)
        #expect(try store.pools().isEmpty)
    }

    @Test("ContainerVolumeMigrator.deleteLeftoverVolume deletes standalone sparsebundle and empty protected stub only")
    func migratorDeletesStandaloneSparsebundleWithoutTouchingNonEmptyLocalDir() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-MigratorLeftover-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let emptyMount = root.appendingPathComponent("EmptyMount", isDirectory: true)
        let bundleURL = drive.appendingPathComponent("AppPorts-Old.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: emptyMount, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try Data("info".utf8).write(to: bundleURL.appendingPathComponent("Info.plist"))
        try MountPointLease.lockOfflineMountPoint(at: emptyMount, engine: .sparseBundle)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let record = ContainerMountRecord(
            appName: "Old.app",
            bundleIdentifier: "com.example.old",
            dataDirType: DataDirType.applicationSupport.rawValue,
            mountPointPath: emptyMount.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Old",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: bundleURL.path
        )
        try store.upsert(record)

        let migrator = ContainerVolumeMigrator(
            store: store,
            isMountPoint: { _ in false },
            synchronizeAgent: { _ in }
        )
        try await migrator.deleteLeftoverVolume(record: record, detectWriters: { _ in [] })

        #expect(!FileManager.default.fileExists(atPath: bundleURL.path))
        #expect(!FileManager.default.fileExists(atPath: emptyMount.path))
        #expect(try store.recordsForInspection().mounts.isEmpty)
    }

    /// Conda install roots are app data stored with the custom type.
    @Test("Custom volumes owned by an app stay deletable while user-configured ones need confirmation evidence",
          arguments: ["com.anaconda.navigator", nil] as [String?])
    func customVolumeDeletionDependsOnOwningApp(bundleIdentifier: String?) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-CustomLeftover-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let mount = root.appendingPathComponent("anaconda3", isDirectory: true)
        let bundleURL = drive.appendingPathComponent("AppPorts-Conda.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try Data("info".utf8).write(to: bundleURL.appendingPathComponent("Info.plist"))
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let record = ContainerMountRecord(
            appName: "Anaconda-Navigator",
            bundleIdentifier: bundleIdentifier,
            dataDirType: DataDirType.custom.rawValue,
            mountPointPath: mount.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Conda",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: bundleURL.path
        )
        try store.upsert(record)
        let detected = LeftoverDataVolumeService.detectLeftoverVolumes(
            mounts: [record], transfers: [], cleanups: [], preservedMaterials: [], homeDirectory: root,
            presence: InstalledAppPresenceSnapshot(bundleIdentifiers: [], appNames: [], workspaceLookup: { _ in nil }),
            isMountPoint: { _ in false }, measureSizeBytes: { _, _ in nil }
        )
        let migrator = ContainerVolumeMigrator(store: store, isMountPoint: { _ in false }, synchronizeAgent: { _ in })

        if bundleIdentifier != nil {
            #expect(detected.map(\.record) == [record])
            try await migrator.deleteLeftoverVolume(record: record, detectWriters: { _ in [] })
            #expect(!FileManager.default.fileExists(atPath: bundleURL.path))
            #expect(try store.recordsStrict().isEmpty)
        } else {
            #expect(detected.isEmpty)
            await #expect(throws: ExternalDisposalError.self) {
                try await migrator.deleteLeftoverVolume(record: record, detectWriters: { _ in [] })
            }
            #expect(FileManager.default.fileExists(atPath: bundleURL.path))
            #expect(try store.recordsStrict() == [record])
        }
    }

    @Test("defaultMeasureSizeBytes never leaks host container capacity for non-mount directories")
    func measureSizeIgnoresNonMountDirectoryAndFallsBack() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-LeftoverSize-\(UUID().uuidString)", isDirectory: true)
        let mountDir = root.appendingPathComponent("FakeMount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let withoutLogical = ContainerMountRecord(
            appName: "Ghost.app",
            bundleIdentifier: "com.example.ghost",
            dataDirType: DataDirType.caches.rawValue,
            mountPointPath: mountDir.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Ghost",
            externalRootPath: root.path
        )
        #expect(LeftoverDataVolumeService.mountedVolumeUsedBytes(at: mountDir) == nil)
        #expect(LeftoverDataVolumeService.defaultMeasureSizeBytes(for: withoutLogical, isMounted: true) == nil)

        var withLogical = withoutLogical
        withLogical.lastKnownLogicalUsedBytes = 244_838_400
        #expect(LeftoverDataVolumeService.defaultMeasureSizeBytes(for: withLogical, isMounted: true) == 244_838_400)

        let rootUsed = LeftoverDataVolumeService.mountedVolumeUsedBytes(
            at: URL(fileURLWithPath: "/"),
            isMountPoint: { _ in true }
        )
        #expect((rootUsed ?? 0) > 0)
    }

    @Test("Any DataTransferRecord referencing a volume path or UUID blocks leftover detection")
    func anyTransferRecordBlocksLeftoverDetection() {
        let home = URL(fileURLWithPath: "/tmp/leftover-transfer-guard-home")
        let drive = URL(fileURLWithPath: "/Volumes/TestExternal")
        let mountPath = home.appendingPathComponent("Library/Application Support/GhostApp").path
        let volUUID = UUID().uuidString.uppercased()
        let record = ContainerMountRecord(
            appName: "GhostApp.app",
            bundleIdentifier: "com.example.ghostapp",
            dataDirType: DataDirType.applicationSupport.rawValue,
            mountPointPath: mountPath,
            volumeUUID: volUUID,
            volumeName: "AppPorts-GhostApp",
            externalRootPath: drive.path
        )
        // Even a switched-complete transfer with retained copy kept must block leftover deletion.
        var transfer = DataTransferRecord(
            mode: .mount,
            direction: .migrate,
            appName: "GhostApp.app",
            dataDirType: DataDirType.applicationSupport.rawValue,
            originalPath: mountPath,
            activePath: mountPath,
            destinationPath: mountPath,
            backupPath: mountPath + ".backup",
            sourceIdentity: DataPathIdentity(device: 1, inode: 2),
            phase: .awaitingUserVerification
        )
        transfer.cleanupDisposition = .keep
        transfer.destinationVolumeUUID = volUUID

        let detected = LeftoverDataVolumeService.detectLeftoverVolumes(
            mounts: [record],
            transfers: [transfer],
            cleanups: [],
            preservedMaterials: [],
            homeDirectory: home,
            presence: InstalledAppPresenceSnapshot(bundleIdentifiers: [], appNames: [], workspaceLookup: { _ in nil }),
            isMountPoint: { _ in false },
            measureSizeBytes: { _, _ in nil }
        )
        #expect(detected.isEmpty)
    }

    @Test("deleteLeftoverVolume refuses corrupted store and mismatched mounted volume UUID")
    func deleteLeftoverVolumeFailsClosedOnCorruptedStoreAndMismatchedMount() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-LeftoverGuard-\(UUID().uuidString)", isDirectory: true)
        let mountDir = root.appendingPathComponent("Mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let volUUID = UUID().uuidString.uppercased()
        let record = ContainerMountRecord(
            appName: "Ghost.app",
            bundleIdentifier: "com.example.ghost",
            dataDirType: DataDirType.applicationSupport.rawValue,
            mountPointPath: mountDir.path,
            volumeUUID: volUUID,
            volumeName: "AppPorts-Ghost",
            externalRootPath: root.path
        )

        // 1. Corrupt ledger file -> inspection.validationError must abort deletion before touching anything.
        let corruptStoreURL = root.appendingPathComponent("corrupt.plist")
        try Data("not a valid plist".utf8).write(to: corruptStoreURL)
        let corruptStore = ContainerMountStore(fileURL: corruptStoreURL)
        let corruptMigrator = ContainerVolumeMigrator(
            store: corruptStore,
            isMountPoint: { _ in false },
            synchronizeAgent: { _ in }
        )
        await #expect(throws: Error.self) {
            try await corruptMigrator.deleteLeftoverVolume(record: record, detectWriters: { _ in [] })
        }

        // 2. Valid ledger, APFS volume mounted at mountDir belongs to a DIFFERENT UUID -> must refuse unmount/delete.
        let goodStore = ContainerMountStore(fileURL: root.appendingPathComponent("good.plist"))
        try goodStore.upsert(record)
        let runner = MismatchedMountRunner(expectedUUID: volUUID, mountedPath: mountDir.path)
        let disk = DiskUtility(runner: runner, commandTimeout: 5, administratorRunner: nil)
        let migrator = ContainerVolumeMigrator(
            disk: disk,
            store: goodStore,
            isMountPoint: { $0.standardizedFileURL.path == mountDir.standardizedFileURL.path },
            synchronizeAgent: { _ in }
        )
        await #expect(throws: Error.self) {
            try await migrator.deleteLeftoverVolume(record: record, detectWriters: { _ in [] })
        }
        #expect(runner.unmountCalls == 0)
        #expect(runner.deleteCalls == 0)
    }

    @Test("deleteLeftoverVolume checks writers and unmounts a foreign-mounted sparsebundle subvolume before releasing")
    func deleteLeftoverVolumeUnmountsForeignMountedSparseBundleSubvolume() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-ForeignSparseLeftover-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let localMount = root.appendingPathComponent("LocalMount", isDirectory: true)
        let foreignMount = root.appendingPathComponent("Volumes/AppPorts-Foreign", isDirectory: true)
        let bundleURL = drive.appendingPathComponent("AppPorts Volumes/AppPortsPool-1.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: localMount, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: foreignMount, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try Data("info".utf8).write(to: bundleURL.appendingPathComponent("Info.plist"))
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let poolID = UUID()
        let volumeUUID = UUID().uuidString.uppercased()
        try store.upsertPool(BackingPoolRecord(
            id: poolID,
            poolIndex: 1,
            imagePath: bundleURL.path,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            backingVolumeUUID: nil,
            volumeUUIDs: [volumeUUID],
            estimatedLogicalBytes: 64_000_000,
            healthState: .clean
        ))
        let record = ContainerMountRecord(
            appName: "Foreign.app",
            bundleIdentifier: "com.example.foreign",
            dataDirType: DataDirType.applicationSupport.rawValue,
            mountPointPath: localMount.path,
            volumeUUID: volumeUUID,
            volumeName: "AppPorts-Foreign",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: bundleURL.path,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            poolID: poolID
        )
        try store.upsert(record)

        let runner = FakePoolDeletionRunner(bundlePath: bundleURL.path, volumeUUID: volumeUUID, initialMountPoint: foreignMount.path)
        let disk = DiskUtility(runner: runner, commandTimeout: 5, administratorRunner: nil)
        let backend = SparseBundleBackend(store: store, disk: disk, runner: runner, commandTimeout: 5)
        var inspectedWriterPaths: [String] = []
        let migrator = ContainerVolumeMigrator(
            disk: disk,
            store: store,
            isMountPoint: { $0.standardizedFileURL.path == foreignMount.standardizedFileURL.path },
            mountedVolumeUUID: { $0.standardizedFileURL.path == foreignMount.standardizedFileURL.path ? volumeUUID : nil },
            synchronizeAgent: { _ in },
            sparseBundleEngine: backend
        )

        try await migrator.deleteLeftoverVolume(record: record, detectWriters: { url in
            inspectedWriterPaths.append(url.standardizedFileURL.path)
            return []
        })

        #expect(inspectedWriterPaths == [foreignMount.standardizedFileURL.path])
        #expect(runner.unmountCalls == 1)
        #expect(!FileManager.default.fileExists(atPath: bundleURL.path))
        #expect(try store.recordsStrict().isEmpty)
    }

    private final class MismatchedMountRunner: ShellCommandRunning, @unchecked Sendable {
        let expectedUUID: String
        let mountedPath: String
        private let lock = NSLock()
        private(set) var unmountCalls = 0
        private(set) var deleteCalls = 0

        init(expectedUUID: String, mountedPath: String) {
            self.expectedUUID = expectedUUID
            self.mountedPath = mountedPath
        }

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            if arguments.prefix(2) == ["info", "-plist"] {
                let target = arguments.last ?? ""
                if target == expectedUUID {
                    let plist: [String: Any] = [
                        "DeviceIdentifier": "disk8s2",
                        "VolumeUUID": expectedUUID,
                        "VolumeName": "AppPorts-Ghost",
                        "FilesystemType": "apfs",
                        "APFSContainerReference": "disk8",
                        "MountPoint": ""
                    ]
                    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
                }
                let otherPlist: [String: Any] = [
                    "DeviceIdentifier": "disk8s9",
                    "VolumeUUID": "DIFFERENT-VOLUME-UUID",
                    "VolumeName": "OtherData",
                    "FilesystemType": "apfs",
                    "APFSContainerReference": "disk8",
                    "MountPoint": mountedPath
                ]
                let data = try PropertyListSerialization.data(fromPropertyList: otherPlist, format: .xml, options: 0)
                return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
            }
            if arguments.first == "unmount" {
                lock.withLock { unmountCalls += 1 }
            }
            if arguments.prefix(2) == ["apfs", "deleteVolume"] {
                lock.withLock { deleteCalls += 1 }
            }
            return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data("blocked".utf8), timedOut: false)
        }
    }

    private final class FakePoolDeletionRunner: ShellCommandRunning, @unchecked Sendable {
        let bundlePath: String
        let volumeUUID: String
        private let lock = NSLock()
        private var attached = false
        private var mountPoint: String
        private(set) var unmountCalls = 0

        init(bundlePath: String, volumeUUID: String, initialMountPoint: String = "") {
            self.bundlePath = bundlePath
            self.volumeUUID = volumeUUID
            self.mountPoint = initialMountPoint
            self.attached = !initialMountPoint.isEmpty
        }

        func run(
            executable: String,
            arguments: [String],
            timeout: TimeInterval
        ) async throws -> ShellCommandResult {
            if executable.hasSuffix("hdiutil") {
                switch arguments.first {
                case "info":
                    let images: [[String: Any]] = lock.withLock {
                        guard attached else { return [] }
                        return [[
                            "image-path": bundlePath,
                            "system-entities": [
                                ["dev-entry": "/dev/disk9", "content-hint": "GUID_partition_scheme"],
                                ["dev-entry": "/dev/disk9s2", "content-hint": "Apple_APFS_Volume"]
                            ]
                        ]]
                    }
                    let data = try PropertyListSerialization.data(fromPropertyList: ["images": images], format: .xml, options: 0)
                    return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
                case "attach":
                    lock.withLock { attached = true }
                    let plist: [String: Any] = [
                        "system-entities": [
                            ["dev-entry": "/dev/disk9", "content-hint": "GUID_partition_scheme"],
                            ["dev-entry": "/dev/disk9s2", "content-hint": "Apple_APFS_Volume"]
                        ]
                    ]
                    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
                case "detach":
                    lock.withLock { attached = false }
                    return ShellCommandResult(status: 0, standardOutput: Data(), standardError: Data(), timedOut: false)
                default:
                    break
                }
            }
            if executable.hasSuffix("diskutil") {
                if arguments.prefix(2) == ["info", "-plist"] {
                    let currentMount = lock.withLock { mountPoint }
                    let plist: [String: Any] = [
                        "DeviceIdentifier": "disk9s2",
                        "VolumeUUID": volumeUUID,
                        "VolumeName": "AppPorts-PooledOld",
                        "FilesystemType": "apfs",
                        "APFSContainerReference": "disk9",
                        "MountPoint": currentMount
                    ]
                    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
                }
                if arguments.first == "unmount" {
                    lock.withLock {
                        unmountCalls += 1
                        mountPoint = ""
                    }
                    return ShellCommandResult(status: 0, standardOutput: Data("Unmounted\n".utf8), standardError: Data(), timedOut: false)
                }
                if arguments.prefix(2) == ["apfs", "deleteVolume"] {
                    return ShellCommandResult(status: 0, standardOutput: Data("Deleted\n".utf8), standardError: Data(), timedOut: false)
                }
            }
            return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data("unexpected".utf8), timedOut: false)
        }
    }
}

final class LeftoverVolumeRenderTests: XCTestCase {
    @MainActor
    func testRenderLeftoverVolumesAndDestructiveWarningSheet() async throws {
        guard let outputPath = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"],
              outputPath.hasPrefix("/") else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT for visual review")
        }
        let outputDir = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let items = [
            LeftoverDataVolumeItem(
                record: ContainerMountRecord(
                    appName: "Antigravity IDE 数据",
                    bundleIdentifier: nil,
                    dataDirType: DataDirType.dotFolder.rawValue,
                    mountPointPath: "/Users/wangheng/.gemini/antigravity-ide",
                    volumeUUID: "A74DED03-B35C-4335-99DD-18B277175F9F",
                    volumeName: "AppPorts-Antigravity_IDE_数据-antigravity-ide-ce2003",
                    externalRootPath: "/Volumes/hano"
                ),
                sizeBytes: 1_593_511_936,
                isMounted: true,
                reason: .toolAppUninstalled(appNames: ["Antigravity IDE.app"])
            ),
            LeftoverDataVolumeItem(
                record: ContainerMountRecord(
                    appName: "Trae CN 数据",
                    bundleIdentifier: nil,
                    dataDirType: DataDirType.dotFolder.rawValue,
                    mountPointPath: "/Users/wangheng/.trae-cn",
                    volumeUUID: "B1234567-1234-4321-8888-111122223333",
                    volumeName: "AppPorts-Trae_CN_数据-trae-cn-8a91bc",
                    externalRootPath: "/Volumes/hano"
                ),
                sizeBytes: 842_000_000,
                isMounted: true,
                reason: .toolAppUninstalled(appNames: ["Trae CN.app"])
            )
        ]

        let pickerSheet = LeftoverVolumesSheet(
            items: items,
            initialSelectedIDs: [items[0].id],
            onCancel: {},
            onDeleteSelected: { _ in }
        )
        try await render(
            pickerSheet.environment(\.locale, Locale(identifier: "zh-Hans")),
            size: NSSize(width: 560, height: 390),
            dark: false,
            destination: outputDir.appendingPathComponent("leftover-volumes-picker.png")
        )

        let warningRequest = OverviewDashboardView.makeLeftoverDeleteWarningRequest(for: [items[0]])
        try await render(
            WarningSheet(warningRequest).environment(\.locale, Locale(identifier: "zh-Hans")),
            size: NSSize(width: 520, height: 420),
            dark: false,
            destination: outputDir.appendingPathComponent("leftover-delete-warning-zh-Hans.png")
        )
        try await render(
            WarningSheet(warningRequest).environment(\.locale, Locale(identifier: "zh-Hans")),
            size: NSSize(width: 520, height: 420),
            dark: true,
            destination: outputDir.appendingPathComponent("leftover-delete-warning-dark.png")
        )
    }

    @MainActor
    private func render<V: View>(_ view: V, size: NSSize, dark: Bool, destination: URL) async throws {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let themed = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(AppSettingsStyle.background)
        let host = NSHostingView(rootView: themed)
        host.appearance = appearance
        let fitting = host.fittingSize
        let resolvedSize = NSSize(width: size.width, height: max(size.height, fitting.height))
        let frame = NSRect(origin: .zero, size: resolvedSize)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = appearance
        window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        window.orderFront(nil)
        defer { window.close() }
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 200_000_000)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 1_000)
        try png.write(to: destination)
    }
}
