//
//  OverviewAndCompactTests.swift
//  AppPortsTests
//
//  Tests for on-demand external drive speed benchmark, SMB NetFS reconnect on
//  data sparsebundles, and overview dashboard zero-count filtering.
//

import Foundation
import Testing
@testable import AppPorts

@Suite("Overview, benchmark, and SMB reconnect")
struct OverviewAndCompactTests {
    @Test("Speed benchmark measures sequential write and uncached read and deletes its temporary file")
    func speedBenchmarkCleansUpTemporaryFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-SpeedBench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let benchmark = ExternalDriveSpeedBenchmark()
        let result = try await benchmark.measure(in: dir, sampleBytes: 2 * 1024 * 1024)
        #expect(result.sampleBytes == 2 * 1024 * 1024)
        #expect(result.writeBytesPerSecond > 0)
        #expect(result.readBytesPerSecond > 0)
        #expect(!result.formattedSummary.isEmpty)

        let leftover = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(leftover.isEmpty)
    }

    @Test("Speed benchmark propagates outer task cancellation and deletes its temporary file")
    func speedBenchmarkPropagatesCancellationAndCleansTempFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-SpeedBenchCancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let benchmark = ExternalDriveSpeedBenchmark()
        let task = Task {
            try await benchmark.measure(in: dir, sampleBytes: 512 * 1024 * 1024)
        }
        // Cancel immediately (and certainly before 512 MiB finishes) to verify
        // cancellation reaches the detached worker and triggers temp file cleanup.
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        let leftover = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(leftover.isEmpty)
    }

    @Test("Speed benchmark recommends 64 MiB for network shares and 256 MiB for local drives")
    func speedBenchmarkSampleSizes() {
        #expect(ExternalDriveSpeedBenchmark.recommendedSampleBytes(for: .apfs) == 256 * 1024 * 1024)
        #expect(ExternalDriveSpeedBenchmark.recommendedSampleBytes(for: .exFAT) == 256 * 1024 * 1024)
        #expect(ExternalDriveSpeedBenchmark.recommendedSampleBytes(for: .network("SMBFS")) == 64 * 1024 * 1024)
        #expect(ExternalDriveSpeedBenchmark.sampleSizeLabel(for: .apfs) == "256 MB")
        #expect(ExternalDriveSpeedBenchmark.sampleSizeLabel(for: .network("SMBFS")) == "64 MB")
    }

    @Test("Speed benchmark rejects an unavailable directory")
    func speedBenchmarkRejectsMissingDirectory() async {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-Missing-\(UUID().uuidString)", isDirectory: true)
        let benchmark = ExternalDriveSpeedBenchmark()
        await #expect(throws: (any Error).self) {
            _ = try await benchmark.measure(in: missing, sampleBytes: 1024 * 1024)
        }
    }

    @Test("Data sparsebundle attach reconnects a disconnected SMB share via NetFS before attaching")
    func sparseBundleAttachReconnectsSMBShare() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-SMBReconnect-\(UUID().uuidString)", isDirectory: true)
        let remountedShareRoot = root.appendingPathComponent("RemountedShare", isDirectory: true)
        let relative = "AppPorts Volumes/AppPortsPool-1.sparsebundle"
        let bundleURL = remountedShareRoot.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let targetUUID = UUID().uuidString.uppercased()
        let runner = StubAttachRunner(imageURL: bundleURL, volumeUUID: targetUUID)
        let reconnectedShares = LockedBox<[URL]>([])

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("ledger.plist"))
        let backend = SparseBundleBackend(
            store: store,
            disk: DiskUtility(runner: runner),
            runner: runner,
            reconnectNetworkShare: { remote in
                reconnectedShares.append(remote)
                return remountedShareRoot
            }
        )

        let volume = ProvisionedBackingVolume(
            engine: .sparseBundle,
            strategy: .sharedPoolSparseBundle,
            volumeUUID: targetUUID,
            volumeName: "AppPorts-Test",
            imagePath: root.appendingPathComponent("StaleMount/\(relative)").path,
            imageRelativePath: relative,
            networkShareURL: "smb://nas.local/MacBackup"
        )

        let attached = try await backend.attach(volume, passphrase: nil)
        #expect(attached.volumeUUID == targetUUID)
        #expect(reconnectedShares.value.map(\.absoluteString) == ["smb://nas.local/MacBackup"])
    }

    @Test("Overview dashboard hides zero-count categories on a clean APFS drive")
    @MainActor
    func overviewHidesZeroCountCategories() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-Overview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "WeChat",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("WeChatData").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WeChat",
            externalRootPath: root.path
        ))

        let model = OverviewDashboardModel(store: store)
        model.refresh(externalDriveURL: root, externalApps: [], legacyImageRecord: nil)
        for _ in 0..<40 where model.isRefreshing {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let kinds = model.categories.map(\.kind)
        #expect(kinds == [.apfsVolumes])
        #expect(!kinds.contains(.apps))
        #expect(!kinds.contains(.sparseImages))
        #expect(!kinds.contains(.symlinks))
    }

    @Test("External storage breakdown splits AppPorts apps, data, and other usage without overflow")
    func storageBreakdownPartitionsAndClampsToUsedSpace() {
        let space = StorageSpaceSnapshot(total: 500_000_000_000, available: 150_000_000_000) // used = 350 GB
        let normal = OverviewDashboardModel.makeStorageBreakdown(
            space: space,
            appMigrationBytes: 80_000_000_000,
            apfsVolumeDataBytes: 90_000_000_000,
            sparseImageDataBytes: 20_000_000_000,
            symlinkDataBytes: 10_000_000_000,
            appCount: 12
        )
        #expect(normal.usedBytes == 350_000_000_000)
        #expect(normal.appMigrationBytes == 80_000_000_000)
        #expect(normal.dataMigrationBytes == 120_000_000_000)
        #expect(normal.otherBytes == 150_000_000_000)
        #expect(normal.appMigrationBytes + normal.dataMigrationBytes + normal.otherBytes == normal.usedBytes)
        #expect(normal.appPortsTotalBytes == 200_000_000_000)
        #expect(normal.hasAppPortsUsage == true)

        // When clonefile/dedup makes logical estimates exceed used space, clamp cleanly without negatives.
        let clamped = OverviewDashboardModel.makeStorageBreakdown(
            space: space,
            appMigrationBytes: 300_000_000_000,
            apfsVolumeDataBytes: 100_000_000_000,
            sparseImageDataBytes: 50_000_000_000,
            symlinkDataBytes: 20_000_000_000,
            appCount: 30
        )
        #expect(clamped.appMigrationBytes == 300_000_000_000)
        #expect(clamped.dataMigrationBytes == 50_000_000_000)
        #expect(clamped.otherBytes == 0)
        #expect(clamped.appMigrationBytes + clamped.dataMigrationBytes + clamped.otherBytes == clamped.usedBytes)
    }

    @Test("APFS volume capacity plist parser extracts CapacityInUse and container identifiers")
    func parseAPFSVolumeCapacityMapExtractsCapacityInUseAndCapacityUsed() throws {
        let uuidA = "AAAAAAAA-1111-2222-3333-444444444444"
        let uuidB = "bbbbbbbb-1111-2222-3333-444444444444"
        let plistObject: [String: Any] = [
            "Containers": [
                [
                    "ContainerReference": "disk5",
                    "Volumes": [
                        ["APFSVolumeUUID": uuidA, "CapacityInUse": NSNumber(value: Int64(42_000_000_000))],
                        ["APFSVolumeUUID": uuidB, "CapacityUsed": NSNumber(value: Int64(18_500_000_000))]
                    ]
                ]
            ]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plistObject, format: .xml, options: 0)
        let parsed = OverviewDashboardModel.parseAPFSVolumeCapacityMap(fromPlistData: data)
        #expect(parsed[uuidA] == 42_000_000_000)
        #expect(parsed[uuidB.uppercased()] == 18_500_000_000)
        #expect(OverviewDashboardModel.apfsContainerIdentifier(for: "/dev/disk5s2") == "disk5")
        #expect(OverviewDashboardModel.apfsContainerIdentifier(for: "/dev/disk12s1") == "disk12")
    }

    @Test("Overview refresh populates segmented storage breakdown and data category sizes")
    @MainActor
    func overviewRefreshPopulatesStorageBreakdownAndCategorySizes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewBreakdown-\(UUID().uuidString)", isDirectory: true)
        let symlinkDest = root.appendingPathComponent("LinkedData", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkDest, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let volUUID = UUID().uuidString.uppercased()
        try store.upsert(ContainerMountRecord(
            appName: "WeChat",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("WeChatData").path,
            volumeUUID: volUUID,
            volumeName: "AppPorts-WeChat",
            externalRootPath: root.path
        ))
        let destIdentity = try DataPathIdentity.capture(symlinkDest)
        try store.upsertManagedLink(ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: root.appendingPathComponent("LocalLinked").path,
            destinationPath: symlinkDest.path,
            destinationIdentity: destIdentity,
            appName: "Custom",
            dataDirType: "custom"
        ))

        let app = AppItem(
            name: "Xcode.app",
            path: root.appendingPathComponent("Xcode.app"),
            status: "已链接",
            size: "10 GB",
            sizeBytes: 10_000_000_000
        )

        let model = OverviewDashboardModel(
            store: store,
            apfsVolumeUsageProvider: { _, uuids in
                uuids.contains(volUUID) ? 25_000_000_000 : 0
            },
            directorySizeProvider: { _ in 5_000_000_000 }
        )
        model.refresh(externalDriveURL: root, externalApps: [app], legacyImageRecord: nil)
        for _ in 0..<80 {
            if !model.isRefreshing,
               let breakdown = model.storageBreakdown,
               breakdown.apfsVolumeDataBytes == 25_000_000_000,
               breakdown.symlinkDataBytes == 5_000_000_000 {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let breakdown = try #require(model.storageBreakdown)
        #expect(breakdown.appMigrationBytes == 10_000_000_000)
        #expect(breakdown.apfsVolumeDataBytes == 25_000_000_000)
        #expect(breakdown.symlinkDataBytes == 5_000_000_000)
        #expect(breakdown.dataMigrationBytes == 30_000_000_000)
        #expect(breakdown.appMigrationBytes + breakdown.dataMigrationBytes + breakdown.otherBytes == breakdown.usedBytes)
        #expect(model.categories.first(where: { $0.kind == .apfsVolumes })?.sizeText != nil)
        #expect(model.categories.first(where: { $0.kind == .symlinks })?.sizeText != nil)
    }

    @Test("Overview dashboard persists speed benchmark results across instances and survives suppressed lookup")
    @MainActor
    func overviewPersistsSpeedBenchmarkAcrossInstances() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewBench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "com.shimoko.AppPorts.OverviewBenchTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ContainerMountStore(fileURL: dir.appendingPathComponent("mounts.plist"))
        let firstModel = OverviewDashboardModel(store: store, defaults: defaults)
        #expect(firstModel.currentBenchmarkResult(for: dir) == nil)

        firstModel.runSpeedBenchmark(at: dir, sampleBytes: 1 * 1024 * 1024)
        for _ in 0..<80 where firstModel.isBenchmarking {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let measured = try #require(firstModel.currentBenchmarkResult(for: dir))
        #expect(measured.writeBytesPerSecond > 0)
        #expect(measured.readBytesPerSecond > 0)

        let secondModel = OverviewDashboardModel(store: store, defaults: defaults)
        let reloaded = try #require(secondModel.currentBenchmarkResult(for: dir))
        #expect(reloaded.writeBytesPerSecond == measured.writeBytesPerSecond)
        #expect(reloaded.readBytesPerSecond == measured.readBytesPerSecond)
        #expect(secondModel.currentBenchmarkResult(for: dir, suppressVolumeAccess: true) == reloaded)
    }

    @Test("Overview dashboard strips .app suffix in APFS volume summary and skips disk reads when suppressed")
    @MainActor
    func overviewSuppressesVolumeAccessAndFormatsAppNames() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewSuppress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "WeChat.app",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("WeChatData").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WeChat",
            externalRootPath: root.path
        ))

        let model = OverviewDashboardModel(store: store)
        model.refresh(
            externalDriveURL: root,
            externalApps: [],
            legacyImageRecord: nil,
            suppressVolumeAccess: true
        )
        for _ in 0..<40 where model.isRefreshing {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let drive = try #require(model.drive)
        #expect(drive.space == nil)
        let apfsSummary = try #require(model.categories.first { $0.kind == .apfsVolumes })
        let itemTitle = try #require(apfsSummary.items.first?.title)
        #expect(itemTitle.contains("WeChat"))
        #expect(!itemTitle.contains("WeChat.app"))
    }

    @Test("Attention items follow the fixed priority and never double-report a dirty image as unmounted")
    @MainActor
    func attentionItemsPriorityAndDirtyDedupe() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewAttention-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "WeChat.app",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("WeChatData").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WeChat",
            externalRootPath: drive.path
        ))
        try store.upsert(ContainerMountRecord(
            appName: "Mail.app",
            bundleIdentifier: "com.apple.mail",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("MailData").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Mail",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: drive.appendingPathComponent("AppPorts-Mail.sparsebundle").path,
            imageHealth: .dirty
        ))
        try store.beginTransfer(DataTransferRecord(
            mode: .symlink,
            direction: .migrate,
            appName: "Pending",
            dataDirType: "custom",
            originalPath: root.appendingPathComponent("PendingData").path,
            activePath: root.appendingPathComponent("PendingData").path,
            destinationPath: drive.appendingPathComponent("PendingData").path,
            sourceIdentity: DataPathIdentity(device: 1, inode: 2)
        ))

        let signatureApp = AppItem(
            name: "Demo.app",
            path: drive.appendingPathComponent("Demo.app"),
            status: AppStatus.external,
            signatureReplaced: true
        )

        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { _ in false },
            agentReadyProvider: { false },
            lowSpaceEvaluator: { _ in false }
        )
        model.refresh(externalDriveURL: drive, externalApps: [signatureApp], legacyImageRecord: nil)
        try await waitForRefresh(model)

        #expect(model.attentionItems.map(\.kind) == [
            .pendingLedger, .dirtySparseImage, .unmountedVolumes, .agentDisabled, .signatureIssue
        ])
        let pending = try #require(model.attentionItems.first { $0.kind == .pendingLedger })
        #expect(pending.isProminent)
        #expect(pending.action == .openPendingRecoverySheet)
        let dirty = try #require(model.attentionItems.first { $0.kind == .dirtySparseImage })
        #expect(dirty.action == .recheckAndRemount)
        #expect(dirty.isActionEnabled)
        let unmounted = try #require(model.attentionItems.first { $0.kind == .unmountedVolumes })
        #expect(unmounted.detail.contains("WeChat"))
        #expect(!unmounted.detail.contains("Mail"))
        let agent = try #require(model.attentionItems.first { $0.kind == .agentDisabled })
        #expect(agent.action == .openSettings)
        let signature = try #require(model.attentionItems.first { $0.kind == .signatureIssue })
        #expect(signature.action == .repairSingleApp(signatureApp))

        let suppressed = OverviewDashboardModel(
            store: store,
            isMountPoint: { _ in false },
            agentReadyProvider: { false }
        )
        suppressed.refresh(
            externalDriveURL: drive,
            externalApps: [signatureApp],
            legacyImageRecord: nil,
            suppressVolumeAccess: true
        )
        try await waitForRefresh(suppressed)

        #expect(!suppressed.attentionItems.map(\.kind).contains(.unmountedVolumes))
        let suppressedDirty = try #require(suppressed.attentionItems.first { $0.kind == .dirtySparseImage })
        #expect(!suppressedDirty.isActionEnabled)
    }

    @Test("Explicitly kept old copies stay out of attention items and form their own category")
    @MainActor
    func keptTransfersLandInRetainedBackupsOnly() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewKept-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let baseline = try PropertyListSerialization.data(
            fromPropertyList: [String: Any](),
            format: .binary,
            options: 0
        )
        var stage = DataTransferRecord(
            mode: .symlink,
            direction: .migrate,
            appName: "KeptApp",
            bundleIdentifier: "test.kept",
            dataDirType: "custom",
            originalPath: root.appendingPathComponent("KeptData").path,
            activePath: root.appendingPathComponent("KeptData").path,
            destinationPath: drive.appendingPathComponent("KeptData").path,
            backupPath: root.appendingPathComponent(".appports-migration-backup-KeptData").path,
            sourceIdentity: DataPathIdentity(device: 1, inode: 2)
        )
        try store.beginTransfer(stage)
        stage.phase = .copying
        try store.updateTransfer(stage)
        stage.phase = .verified
        stage.destinationIdentity = DataPathIdentity(device: 3, inode: 4)
        stage.baseline = baseline
        try store.updateTransfer(stage)
        stage.phase = .switching
        try store.updateTransfer(stage)
        stage.phase = .awaitingUserVerification
        try store.updateTransfer(stage)

        let saved = try #require(try store.transfer(operationID: stage.operationID))
        try store.setCleanupDisposition(.keep, expected: saved)
        #expect(try store.recordsForInspection().validationError == nil)

        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { _ in true },
            agentReadyProvider: { true }
        )
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        #expect(model.attentionItems.isEmpty)
        let retained = try #require(model.categories.first { $0.kind == .retainedBackups })
        #expect(retained.count == 1)
        #expect(retained.items.first?.title == "KeptApp")
        #expect(model.categories.last?.kind == .retainedBackups)
        #expect(model.totalDataItemsCount == 0)
    }

    @Test("Offline rows are restored from the last online snapshot without touching the drive")
    @MainActor
    func offlineSnapshotSurvivesDisconnection() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewOffline-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "com.shimoko.AppPorts.OverviewOfflineTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let mountPoint = root.appendingPathComponent("DemoData")
        try store.upsert(ContainerMountRecord(
            appName: "Demo.app",
            bundleIdentifier: "test.demo",
            dataDirType: "containers",
            mountPointPath: mountPoint.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Demo",
            externalRootPath: drive.path
        ))
        let app = AppItem(
            name: "Demo.app",
            path: drive.appendingPathComponent("Demo.app"),
            status: AppStatus.external
        )

        let iconCache = OverviewAppIconCache(cacheDirectory: root.appendingPathComponent("IconCache", isDirectory: true))
        let online = OverviewDashboardModel(
            store: store,
            defaults: defaults,
            iconCache: iconCache,
            isMountPoint: { _ in true },
            agentReadyProvider: { true }
        )
        online.refresh(externalDriveURL: drive, externalApps: [app], legacyImageRecord: nil)
        try await waitForRefresh(online)
        #expect(online.drive?.isOnline == true)
        #expect(online.offlineApps.isEmpty)

        try FileManager.default.removeItem(at: drive)

        let offline = OverviewDashboardModel(
            store: store,
            defaults: defaults,
            iconCache: iconCache,
            isMountPoint: { _ in false },
            agentReadyProvider: { true }
        )
        offline.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(offline)

        #expect(offline.drive?.isOnline == false)
        #expect(offline.offlineApps.map(\.name) == ["Demo.app"])
        #expect(offline.offlineApps.first?.appPath == app.displayURL.standardizedFileURL.path)
        let volume = try #require(offline.offlineVolumes.first)
        #expect(offline.offlineVolumes.count == 1)
        #expect(volume.directoryName == "DemoData")
        #expect(volume.mountPointPath == mountPoint.path)
        #expect(!volume.isMounted)
    }

    @Test("Reconnect window suppresses unmounted reports and clears itself once every volume is back")
    @MainActor
    func reconnectWindowCompletesWhenEveryVolumeMounts() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewReconnect-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let firstMount = root.appendingPathComponent("FirstData")
        let secondMount = root.appendingPathComponent("SecondData")
        for (name, mountPoint) in [("First.app", firstMount), ("Second.app", secondMount)] {
            try store.upsert(ContainerMountRecord(
                appName: name,
                bundleIdentifier: "test.\(name.lowercased())",
                dataDirType: "containers",
                mountPointPath: mountPoint.path,
                volumeUUID: UUID().uuidString.uppercased(),
                volumeName: "AppPorts-\(name)",
                externalRootPath: drive.path
            ))
        }

        let mounted = MountedPathBox()
        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { mounted.contains($0.standardizedFileURL.path) },
            agentReadyProvider: { true },
            reconnectGraceDuration: 10,
            reconnectPollInterval: 0.05
        )

        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(model.drive?.isOnline == false)
        #expect(model.reconnectProgress == nil)

        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        #expect(model.drive?.isOnline == true)
        let progress = try #require(model.reconnectProgress)
        #expect(progress.totalCount == 2)
        #expect(progress.mountedCount == 0)
        #expect(progress.currentMountingName == "First")
        #expect(!model.attentionItems.map(\.kind).contains(.unmountedVolumes))

        mounted.set([firstMount.standardizedFileURL.path, secondMount.standardizedFileURL.path])
        for _ in 0..<400 where model.reconnectNotice == nil {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let notice = try #require(model.reconnectNotice)
        #expect(!notice.isPartial)
        #expect(model.reconnectProgress == nil)
        try await waitForRefresh(model)
        #expect(!model.attentionItems.map(\.kind).contains(.unmountedVolumes))
    }

    @Test("Reconnect window times out with a partial notice and then reports unmounted volumes")
    @MainActor
    func reconnectWindowTimesOutWithPartialNotice() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewReconnectTimeout-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "Slow.app",
            bundleIdentifier: "test.slow",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("SlowData").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Slow",
            externalRootPath: drive.path
        ))

        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { _ in false },
            agentReadyProvider: { true },
            reconnectGraceDuration: 0.4,
            reconnectPollInterval: 0.05
        )

        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(model.drive?.isOnline == false)

        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(model.reconnectProgress != nil)

        for _ in 0..<400 where model.reconnectNotice == nil {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let notice = try #require(model.reconnectNotice)
        #expect(notice.isPartial)
        #expect(model.reconnectProgress == nil)

        try await waitForRefresh(model)
        #expect(model.attentionItems.map(\.kind).contains(.unmountedVolumes))
    }

    @Test("Live APFS volumes on the same container appear in categories and offline fallback even without a ledger")
    @MainActor
    func liveAPFSVolumesSurfaceAndDeduplicate() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewLiveAPFS-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "com.shimoko.AppPorts.OverviewLiveAPFS.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let ledgerUUID = UUID().uuidString.uppercased()
        let ledgerMountPath = root.appendingPathComponent("LedgerData").path
        try store.upsert(ContainerMountRecord(
            appName: "QQ",
            bundleIdentifier: "com.tencent.qq",
            dataDirType: "containers",
            mountPointPath: ledgerMountPath,
            volumeUUID: ledgerUUID,
            volumeName: "AppPorts-com.tencent.qq-QQ-59f007",
            externalRootPath: drive.path
        ))

        let liveWeChat = OverviewDashboardModel.LiveMountedAPFSVolume(
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-com.tencent.xinWeChat-file-628db3",
            mountPointPath: root.appendingPathComponent("WeChatFile").path,
            appName: "微信",
            bundleIdentifier: "com.tencent.xinWeChat",
            directoryName: "file"
        )
        let duplicateLedger = OverviewDashboardModel.LiveMountedAPFSVolume(
            volumeUUID: ledgerUUID,
            volumeName: "AppPorts-com.tencent.qq-QQ-59f007",
            mountPointPath: ledgerMountPath,
            appName: "QQ",
            bundleIdentifier: "com.tencent.qq",
            directoryName: "QQ"
        )

        let model = OverviewDashboardModel(
            store: store,
            defaults: defaults,
            iconCache: OverviewAppIconCache(cacheDirectory: root.appendingPathComponent("Icons", isDirectory: true)),
            isMountPoint: { _ in true },
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [liveWeChat, duplicateLedger] }
        )

        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        let apfsCategory = try #require(model.categories.first { $0.kind == .apfsVolumes })
        #expect(apfsCategory.count == 2)
        #expect(model.totalDataItemsCount == 2)
        #expect(model.offlineVolumes.count == 2)
        #expect(model.offlineVolumes.contains { $0.bundleIdentifier == "com.tencent.xinWeChat" && $0.directoryName == "file" })

        // When the drive disconnects, the cached live volume still populates offlineVolumes.
        try FileManager.default.removeItem(at: drive)
        let offlineModel = OverviewDashboardModel(
            store: store,
            defaults: defaults,
            iconCache: OverviewAppIconCache(cacheDirectory: root.appendingPathComponent("Icons", isDirectory: true)),
            isMountPoint: { _ in false },
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] }
        )
        offlineModel.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(offlineModel)
        #expect(offlineModel.drive?.isOnline == false)
        #expect(offlineModel.offlineVolumes.count == 2)
        #expect(offlineModel.offlineVolumes.contains { $0.bundleIdentifier == "com.tencent.xinWeChat" && !$0.isMounted })
    }

    @Test("AppPorts APFS volume name parsing and appex host resolution")
    func parsesVolumeMetadataAndAppexHost() {
        let wechat = OverviewDashboardModel.parseAppPortsVolumeMetadata(
            volumeName: "AppPorts-com.tencent.xinWeChat-file-628db3",
            mountPointPath: "/Users/test/Library/Containers/com.tencent.xinWeChat/Data/Documents/msg/file"
        )
        #expect(wechat.bundleIdentifier == "com.tencent.xinWeChat")
        #expect(wechat.directoryName == "file")

        let npm = OverviewDashboardModel.parseAppPortsVolumeMetadata(
            volumeName: "AppPorts-npm_缓存-npm-918e28",
            mountPointPath: "/Users/test/.npm"
        )
        #expect(npm.bundleIdentifier == nil)
        #expect(npm.appName == "npm 缓存")
        #expect(npm.directoryName == ".npm")

        #expect(OverviewDashboardModel.apfsContainerDevicePrefix(for: "/dev/disk7s1") == "/dev/disk7s")
        #expect(OverviewDashboardModel.apfsContainerDevicePrefix(for: "smb://nas/share") == nil)

        let appexURL = URL(fileURLWithPath: "/Volumes/hano/appdisks/AppPorts.noindex/Keka.app/Contents/PlugIns/KekaFinderIntegration.appex")
        let hostURL = OverviewDashboardModel.hostApplicationBundleURL(for: appexURL)
        #expect(hostURL?.path == "/Volumes/hano/appdisks/AppPorts.noindex/Keka.app")

        let regularAppURL = URL(fileURLWithPath: "/Volumes/hano/appdisks/AppPorts.noindex/FlClash.app")
        #expect(OverviewDashboardModel.hostApplicationBundleURL(for: regularAppURL) == nil)
    }

    @Test("Safe eject lsof parser resolves nested Electron/Code helper PIDs to outermost GUI app and excludes Finder and self")
    func safeEjectResolvesOpenFileHoldingApps() {
        let lsofOutput = """
        p101
        cAppPorts
        p202
        cFinder
        p305
        crg
        p410
        clanguage_server
        p500
        cWeChat
        """
        let parsedPIDs = OverviewDashboardModel.parseLsofPIDs(from: lsofOutput, excludingPID: 101)
        #expect(parsedPIDs == [202, 305, 410, 500])

        let runningApps: [pid_t: OverviewDashboardModel.RunningProcessDescriptor] = [
            101: .init(pid: 101, name: "AppPorts", bundleIdentifier: "com.shimoko.AppPorts", bundlePath: "/Applications/AppPorts.app", isUserFacing: true),
            202: .init(pid: 202, name: "Finder", bundleIdentifier: "com.apple.finder", bundlePath: "/System/Library/CoreServices/Finder.app", isUserFacing: true),
            301: .init(pid: 301, name: "Code", bundleIdentifier: "com.microsoft.VSCode", bundlePath: "/Applications/Visual Studio Code.app", isUserFacing: true),
            302: .init(pid: 302, name: "Code Helper", bundleIdentifier: "com.microsoft.VSCode.helper", bundlePath: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper.app", isUserFacing: true),
            401: .init(pid: 401, name: "Antigravity", bundleIdentifier: "com.google.antigravity", bundlePath: "/Applications/Antigravity.app", isUserFacing: true),
            500: .init(pid: 500, name: "WeChat", bundleIdentifier: "com.tencent.xinWeChat", bundlePath: "/Applications/WeChat.app", isUserFacing: true)
        ]
        let parents: [pid_t: pid_t] = [
            305: 302,
            302: 301,
            301: 1,
            410: 401,
            401: 1,
            500: 1
        ]
        let existing = [
            OverviewDashboardModel.ActiveExternalApp(
                pid: 500,
                name: "WeChat",
                bundleIdentifier: "com.tencent.xinWeChat",
                bundlePath: "/Applications/WeChat.app",
                detail: "正在使用外置数据目录「file」"
            )
        ]

        let resolved = OverviewDashboardModel.resolveHoldingApps(
            lsofPIDs: parsedPIDs,
            runningApps: runningApps,
            parentLookup: { parents[$0] },
            existingApps: existing,
            ownPID: 101,
            ownBundleIdentifier: "com.shimoko.AppPorts"
        )

        #expect(resolved.map(\.name) == ["Antigravity", "Code", "WeChat"])
        #expect(resolved.first { $0.name == "Code" }?.pid == 301)
        #expect(resolved.first { $0.name == "WeChat" }?.detail == "正在使用外置数据目录「file」")
        #expect(!resolved.contains { $0.name == "Finder" || $0.name == "AppPorts" })
    }

    @Test("Offline icon cluster prioritizes external apps and app-backed volumes over generic tool folders")
    func offlineClusterPrioritizesRealAppIcons() {
        let apps = [
            OverviewDashboardModel.OfflineAppEntry(id: "a1", name: "Xcode.app", appPath: "/Volumes/hano/Xcode.app", bundleIdentifier: "com.apple.dt.Xcode"),
            OverviewDashboardModel.OfflineAppEntry(id: "a2", name: "Figma.app", appPath: "/Volumes/hano/Figma.app", bundleIdentifier: "com.figma.Desktop")
        ]
        let volumes = [
            OverviewDashboardModel.OfflineVolumeEntry(id: "v1", appName: "Android", bundleIdentifier: nil, directoryName: ".android", mountPointPath: "/Users/t/.android", engineLabel: "物理 APFS", isMounted: false),
            OverviewDashboardModel.OfflineVolumeEntry(id: "v2", appName: "Gradle", bundleIdentifier: nil, directoryName: ".gradle", mountPointPath: "/Users/t/.gradle", engineLabel: "物理 APFS", isMounted: false),
            OverviewDashboardModel.OfflineVolumeEntry(id: "v3", appName: "npm", bundleIdentifier: nil, directoryName: ".npm", mountPointPath: "/Users/t/.npm", engineLabel: "物理 APFS", isMounted: false),
            OverviewDashboardModel.OfflineVolumeEntry(id: "v4", appName: "微信", bundleIdentifier: "com.tencent.xinWeChat", directoryName: "file", mountPointPath: "/Users/t/WeChat", engineLabel: "物理 APFS", isMounted: false),
            OverviewDashboardModel.OfflineVolumeEntry(id: "v5", appName: "Figma", bundleIdentifier: "com.figma.Desktop", directoryName: "cache", mountPointPath: "/Users/t/Figma", engineLabel: "物理 APFS", isMounted: false)
        ]

        let entries = OverviewDashboardModel.prioritizedOfflineClusterEntries(apps: apps, volumes: volumes, limit: 7)
        // 2 external apps + 1 unique app-backed volume (WeChat; Figma deduped) + at most 1 generic folder backfill
        #expect(entries.count == 4)
        #expect(entries[0] == .app(apps[0]))
        #expect(entries[1] == .app(apps[1]))
        #expect(entries[2] == .volume(volumes[3]))
        #expect(entries[3] == .volume(volumes[0]))
    }

    @Test("Online mounted volumes float active-app volumes first and online icon cluster deduplicates active apps")
    func onlineVolumesAndClusterPrioritization() {
        let wechatApp = OverviewDashboardModel.ActiveExternalApp(
            pid: 4201,
            name: "微信",
            bundleIdentifier: "com.tencent.xinWeChat",
            bundlePath: "/Applications/WeChat.app",
            detail: "正在使用外置数据目录「file、video」"
        )
        let volumes = [
            OverviewDashboardModel.OfflineVolumeEntry(id: "v-android", appName: "Android", bundleIdentifier: nil, directoryName: ".android", mountPointPath: "/Users/t/.android", engineLabel: "物理 APFS", isMounted: true),
            OverviewDashboardModel.OfflineVolumeEntry(id: "v-gradle", appName: "Gradle", bundleIdentifier: nil, directoryName: ".gradle", mountPointPath: "/Users/t/.gradle", engineLabel: "物理 APFS", isMounted: true),
            OverviewDashboardModel.OfflineVolumeEntry(id: "v-unmounted", appName: "Docker", bundleIdentifier: "com.docker.docker", directoryName: "data", mountPointPath: "/Users/t/Docker", engineLabel: "物理 APFS", isMounted: false),
            OverviewDashboardModel.OfflineVolumeEntry(id: "v-wework", appName: "WeWork", bundleIdentifier: "com.tencent.WeWorkMac", directoryName: "cefcache", mountPointPath: "/Users/t/WeWork/cefcache", engineLabel: "物理 APFS", isMounted: true),
            OverviewDashboardModel.OfflineVolumeEntry(id: "v-wechat-video", appName: "微信", bundleIdentifier: "COM.TENCENT.XINWECHAT", directoryName: "video", mountPointPath: "/Users/t/WeChat/video", engineLabel: "物理 APFS", isMounted: true),
            OverviewDashboardModel.OfflineVolumeEntry(id: "v-wechat-file", appName: "微信", bundleIdentifier: "com.tencent.xinWeChat", directoryName: "file", mountPointPath: "/Users/t/WeChat/file", engineLabel: "物理 APFS", isMounted: true)
        ]

        let sortedOnline = OverviewDashboardModel.prioritizedOnlineVolumes(
            volumes: volumes,
            activeApps: [wechatApp]
        )
        #expect(sortedOnline.map(\.id) == [
            "v-wechat-file",
            "v-wechat-video",
            "v-android",
            "v-gradle",
            "v-wework"
        ])

        let cluster = OverviewDashboardModel.prioritizedOnlineClusterEntries(
            apps: [wechatApp],
            volumes: sortedOnline,
            limit: 6
        )
        // Active WeChat + WeWork volume (WeChat volumes deduped, unmounted Docker ignored) + at most 1 generic folder (Android)
        #expect(cluster == [
            .app(wechatApp),
            .volume(volumes[3]),
            .volume(volumes[0])
        ])
    }

    @Test("Misplaced /Volumes/AppPorts-* volumes are excluded from healthy APFS counts and surfaced as orphaned attention")
    @MainActor
    func misplacedAutoMountVolumesSurfaceAsOrphanedAttention() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewOrphan-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let conflictTarget = root.appendingPathComponent(".gemini/antigravity").path
        let stranded = OverviewDashboardModel.LiveMountedAPFSVolume(
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Antigravity-antigravity-ce2003",
            mountPointPath: "/Volumes/AppPorts-Antigravity-antigravity-ce2003",
            appName: "Antigravity 数据",
            bundleIdentifier: nil,
            directoryName: "antigravity",
            isMisplacedAutoMount: true,
            targetMountPointPath: conflictTarget,
            blockReason: "not_empty"
        )

        let model = OverviewDashboardModel(
            store: store,
            iconCache: OverviewAppIconCache(cacheDirectory: root.appendingPathComponent("Icons", isDirectory: true)),
            isMountPoint: { _ in false },
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [stranded] }
        )

        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        #expect(!model.categories.contains { $0.kind == .apfsVolumes })
        #expect(model.totalDataItemsCount == 0)
        let orphanAlert = try #require(model.attentionItems.first { $0.kind == .orphanedVolumes })
        #expect(orphanAlert.isProminent)
        #expect(orphanAlert.action == .revealInFinder(URL(fileURLWithPath: conflictTarget)))

        // Backward compatibility: legacy cached JSON without new optional fields still decodes.
        let legacyJSON = """
        {"volumeUUID":"1111","volumeName":"AppPorts-Demo","mountPointPath":"/Users/t/.npm","appName":"npm","bundleIdentifier":null,"directoryName":".npm"}
        """
        let decoded = try JSONDecoder().decode(
            OverviewDashboardModel.LiveMountedAPFSVolume.self,
            from: Data(legacyJSON.utf8)
        )
        #expect(!decoded.isMisplacedAutoMount)
        #expect(decoded.targetMountPointPath == nil)
        #expect(decoded.blockReason == nil)
    }

    @Test("Headless .appex extensions use SIGTERM with force fallback while regular GUI apps strictly use terminate() only")
    @MainActor
    func headlessAppexTerminationContract() async throws {
        let appexPath = "/Volumes/hano/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/PlugIns/Icon Composer Thumbnail.appex"
        #expect(OverviewDashboardModel.isHeadlessAppExtension(bundlePath: appexPath, activationPolicy: .prohibited))
        #expect(!OverviewDashboardModel.isHeadlessAppExtension(bundlePath: appexPath, activationPolicy: .regular))
        #expect(!OverviewDashboardModel.isHeadlessAppExtension(bundlePath: "/Applications/Xcode.app", activationPolicy: .prohibited))
        #expect(!OverviewDashboardModel.isHeadlessAppExtension(bundlePath: "/Applications/Xcode.app", activationPolicy: .regular))

        // Case 1: Headless .appex exits cleanly on SIGTERM (no terminate(), no forceTerminate()).
        var case1Alive: Set<pid_t> = [5001]
        var case1Terminated: [pid_t] = []
        var case1Sigtermed: [pid_t] = []
        var case1Forced: [pid_t] = []
        try await OverviewDashboardModel.terminateApplicationsGracefully(
            targetPIDs: [5001],
            timeout: 1.0,
            extensionForceGracePeriod: 0.15,
            pollIntervalNanoseconds: 20_000_000,
            runningSnapshot: {
                case1Alive.contains(5001)
                    ? [.init(pid: 5001, name: "Icon Composer Thumbnail", bundlePath: appexPath, activationPolicy: .prohibited)]
                    : []
            },
            sendTerminate: { case1Terminated.append($0) },
            sendSigterm: {
                case1Sigtermed.append($0)
                case1Alive.remove($0)
            },
            sendForceTerminate: { case1Forced.append($0) },
            isKernelAlive: { case1Alive.contains($0) }
        )
        #expect(case1Terminated.isEmpty)
        #expect(case1Sigtermed == [5001])
        #expect(case1Forced.isEmpty)

        // Case 2: Stubborn headless .appex ignores SIGTERM and escalates to forceTerminate after grace period.
        var case2Alive: Set<pid_t> = [5002]
        var case2Sigtermed: [pid_t] = []
        var case2Forced: [pid_t] = []
        try await OverviewDashboardModel.terminateApplicationsGracefully(
            targetPIDs: [5002],
            timeout: 1.0,
            extensionForceGracePeriod: 0.08,
            pollIntervalNanoseconds: 20_000_000,
            runningSnapshot: {
                case2Alive.contains(5002)
                    ? [.init(pid: 5002, name: "Icon Composer Thumbnail", bundlePath: appexPath, activationPolicy: .prohibited)]
                    : []
            },
            sendTerminate: { _ in Issue.record("Headless .appex must not use AppleEvent terminate()") },
            sendSigterm: { case2Sigtermed.append($0) },
            sendForceTerminate: {
                case2Forced.append($0)
                case2Alive.remove($0)
            },
            isKernelAlive: { case2Alive.contains($0) }
        )
        #expect(case2Sigtermed == [5002])
        #expect(case2Forced == [5002])

        // Case 3: Regular GUI app strictly receives terminate() only and throws appsStillRunning if it declines to quit.
        var case3Terminated: [pid_t] = []
        var case3Sigtermed: [pid_t] = []
        var case3Forced: [pid_t] = []
        do {
            try await OverviewDashboardModel.terminateApplicationsGracefully(
                targetPIDs: [6001],
                timeout: 0.12,
                extensionForceGracePeriod: 0.04,
                pollIntervalNanoseconds: 20_000_000,
                runningSnapshot: {
                    [.init(pid: 6001, name: "StubbornEditor", bundlePath: "/Applications/StubbornEditor.app", activationPolicy: .regular)]
                },
                sendTerminate: { case3Terminated.append($0) },
                sendSigterm: { case3Sigtermed.append($0) },
                sendForceTerminate: { case3Forced.append($0) },
                isKernelAlive: { $0 == 6001 }
            )
            Issue.record("Expected appsStillRunning error for stubborn regular GUI app")
        } catch ManualSparseCompactService.CompactError.appsStillRunning(let names) {
            #expect(names == ["StubbornEditor"])
        }
        #expect(case3Terminated == [6001])
        #expect(case3Sigtermed.isEmpty)
        #expect(case3Forced.isEmpty)
    }

    @Test("Open-file probe passes mounted APFS subvolumes in a single lsof call and stays silent when suppressed")
    @MainActor
    func openFileProbeCoversMountedSubvolumesAndRespectsSuppression() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewLsofRoots-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let mountedSubvol = root.appendingPathComponent("MountedSubvol", isDirectory: true)
        let unmountedSubvol = root.appendingPathComponent("UnmountedSubvol", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountedSubvol, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "MountedTool",
            bundleIdentifier: nil,
            dataDirType: "tools",
            mountPointPath: mountedSubvol.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-MountedTool",
            externalRootPath: drive.path
        ))
        try store.upsert(ContainerMountRecord(
            appName: "UnmountedTool",
            bundleIdentifier: nil,
            dataDirType: "tools",
            mountPointPath: unmountedSubvol.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-UnmountedTool",
            externalRootPath: drive.path
        ))

        let recordedArgs = LockedBox<[[String]]>([])
        let stubRunner = RecordingLsofRunner(recordedArgs: recordedArgs)
        let mountedPath = mountedSubvol.standardizedFileURL.path
        let model = OverviewDashboardModel(
            store: store,
            iconCache: OverviewAppIconCache(cacheDirectory: root.appendingPathComponent("Icons", isDirectory: true)),
            isMountPoint: { $0.standardizedFileURL.path == mountedPath },
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] },
            openFileProbeRunner: stubRunner
        )

        // When suppressed, refresh must never invoke lsof.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil, suppressVolumeAccess: true)
        try await waitForRefresh(model)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(recordedArgs.value.isEmpty)

        // When online and unsuppressed, openFileProbeRoots includes mounted subvolumes only,
        // and inspectAppsBlockingEjection sends them in a single lsof +f call.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil, suppressVolumeAccess: false)
        try await waitForRefresh(model)
        let probeRoots = model.openFileProbeRoots(externalDriveURL: drive, legacyImageRecord: nil)
        #expect(probeRoots.contains(mountedPath))
        #expect(!probeRoots.contains(unmountedSubvol.standardizedFileURL.path))
        #expect(!probeRoots.contains("/"))
        #expect(!probeRoots.contains("/System/Volumes/Data"))

        let callsBefore = recordedArgs.value.count
        _ = await model.inspectAppsBlockingEjection(externalDriveURL: drive, legacyImageRecord: nil, runner: stubRunner)
        let newCalls = Array(recordedArgs.value.dropFirst(callsBefore))
        #expect(newCalls.count == 1)
        let args = try #require(newCalls.first)
        #expect(args.prefix(5) == ["-nP", "-F", "pc", "+f", "--"])
        #expect(args.contains(mountedPath))
        #expect(!args.contains(unmountedSubvol.standardizedFileURL.path))
    }

    @Test("Cold-open enters reconnect window while operation.lock is held and extends past initial grace while mounting")
    @MainActor
    func coldOpenEntersReconnectWindowWhileRemountLockIsHeld() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewColdReconnect-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let m1 = root.appendingPathComponent("Vol1")
        let m2 = root.appendingPathComponent("Vol2")
        let m3 = root.appendingPathComponent("Vol3")
        for (name, mp) in [("Vol1", m1), ("Vol2", m2), ("Vol3", m3)] {
            try store.upsert(ContainerMountRecord(
                appName: name,
                bundleIdentifier: nil,
                dataDirType: "tools",
                mountPointPath: mp.path,
                volumeUUID: UUID().uuidString.uppercased(),
                volumeName: "AppPorts-\(name)",
                externalRootPath: drive.path
            ))
        }

        let mounted = MountedPathBox()
        mounted.set([m1.standardizedFileURL.path])
        let lockHeld = LockedBox<Bool>(true)

        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { mounted.contains($0.standardizedFileURL.path) },
            agentReadyProvider: { true },
            remountActiveProvider: { lockHeld.value },
            reconnectGraceDuration: 0.2,
            initialReconnectProbeDuration: 0.1,
            reconnectPostLockGraceDuration: 0.12,
            reconnectMaxDuration: 5,
            reconnectPollInterval: 0.03
        )

        // Drive is ALREADY online on first observation (cold open while agent is mounting).
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        let progress = try #require(model.reconnectProgress)
        #expect(progress.mountedCount == 1)
        #expect(progress.totalCount == 3)
        #expect(!model.attentionItems.map(\.kind).contains(.unmountedVolumes))

        // Wait longer than reconnectGraceDuration (0.2s) while lock is still held: must NOT time out prematurely.
        try await Task.sleep(nanoseconds: 320_000_000)
        #expect(model.reconnectProgress != nil)
        #expect(!model.attentionItems.map(\.kind).contains(.unmountedVolumes))

        // Mount remaining volumes and release lock -> completes cleanly with full-reconnect notice.
        mounted.set([m1.standardizedFileURL.path, m2.standardizedFileURL.path, m3.standardizedFileURL.path])
        lockHeld.set(false)
        for _ in 0..<200 where model.reconnectNotice == nil {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let notice = try #require(model.reconnectNotice)
        #expect(!notice.isPartial)
        #expect(model.reconnectProgress == nil)
        try await waitForRefresh(model)
        #expect(!model.attentionItems.map(\.kind).contains(.unmountedVolumes))
    }

    @Test("Cold-open with agent ready probes briefly, then shows unmounted attention without re-looping if stalled")
    @MainActor
    func coldOpenWithAgentReadyProbesBrieflyThenReportsFailureIfStalled() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewColdProbe-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let m1 = root.appendingPathComponent("MountedVol")
        let m2 = root.appendingPathComponent("FailedVol")
        for (name, mp) in [("MountedVol", m1), ("FailedVol", m2)] {
            try store.upsert(ContainerMountRecord(
                appName: name,
                bundleIdentifier: nil,
                dataDirType: "tools",
                mountPointPath: mp.path,
                volumeUUID: UUID().uuidString.uppercased(),
                volumeName: "AppPorts-\(name)",
                externalRootPath: drive.path
            ))
        }

        let mounted = MountedPathBox()
        mounted.set([m1.standardizedFileURL.path])

        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { mounted.contains($0.standardizedFileURL.path) },
            agentReadyProvider: { true },
            remountActiveProvider: { false },
            reconnectGraceDuration: 1.0,
            initialReconnectProbeDuration: 0.14,
            reconnectPostLockGraceDuration: 0.1,
            reconnectMaxDuration: 5,
            reconnectPollInterval: 0.03
        )

        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(model.reconnectProgress != nil)
        #expect(!model.attentionItems.map(\.kind).contains(.unmountedVolumes))

        // Wait for brief initial probe to expire with zero progress.
        for _ in 0..<200 where model.reconnectProgress != nil {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try await waitForRefresh(model)
        #expect(model.reconnectProgress == nil)
        #expect(model.reconnectNotice == nil)
        #expect(model.attentionItems.map(\.kind).contains(.unmountedVolumes))

        // A subsequent refresh must NOT re-enter the cold-open probe loop when nothing changed.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(model.reconnectProgress == nil)
        #expect(model.attentionItems.map(\.kind).contains(.unmountedVolumes))
    }

    @Test("OperationLock.isCurrentlyHeld probes flock without creating files")
    func operationLockNonBlockingProbe() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-LockProbe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let lockURL = root.appendingPathComponent("operation.lock")
        #expect(!OperationLock.isCurrentlyHeld(fileURL: lockURL))
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))

        let lock = OperationLock(fileURL: lockURL, writerAdmissionCheck: {})
        #expect(lock.tryAcquire())
        #expect(OperationLock.isCurrentlyHeld(fileURL: lockURL))

        lock.release()
        #expect(!OperationLock.isCurrentlyHeld(fileURL: lockURL))
    }

    @Test("Workspace willUnmount only yields for the external drive root, ignoring sibling AppPorts-* relocations")
    func willUnmountFilterIgnoresSiblingSubvolumeRelocations() {
        let externalDrive = URL(fileURLWithPath: "/Volumes/hano/appdisks")
        #expect(OverviewDashboardModel.shouldYieldForWillUnmount(
            unmountingVolumeURL: URL(fileURLWithPath: "/Volumes/hano"),
            externalDriveURL: externalDrive
        ))
        #expect(!OverviewDashboardModel.shouldYieldForWillUnmount(
            unmountingVolumeURL: URL(fileURLWithPath: "/Volumes/AppPorts-Antigravity_IDE_数据-antigravity-ide-ce2003"),
            externalDriveURL: externalDrive
        ))
        #expect(!OverviewDashboardModel.shouldYieldForWillUnmount(
            unmountingVolumeURL: URL(fileURLWithPath: "/Volumes/OtherDisk"),
            externalDriveURL: externalDrive
        ))
        #expect(!OverviewDashboardModel.shouldYieldForWillUnmount(
            unmountingVolumeURL: nil,
            externalDriveURL: externalDrive
        ))
    }

    @Test("Orphan background CLI processes are surfaced as blockers while system daemons and Finder children are filtered out")
    func resolveHoldingAppsSurfacesOrphanBackgroundCLIProcessesAndFiltersSystemDaemons() {
        let lsofOutput = """
        p101
        cAppPorts
        p202
        cFinder
        p203
        cquicklookd
        p305
        crg
        p701
        cnode
        p702
        cjava
        p801
        cmds_stores
        p802
        clsof
        p803
        cfseventsd
        """
        let entries = OverviewDashboardModel.parseLsofEntries(from: lsofOutput, excludingPID: 101)
        let commandNames = Dictionary(uniqueKeysWithValues: entries.map { ($0.pid, $0.command) })

        let runningApps: [pid_t: OverviewDashboardModel.RunningProcessDescriptor] = [
            101: .init(pid: 101, name: "AppPorts", bundleIdentifier: "com.shimoko.AppPorts", bundlePath: "/Applications/AppPorts.app", isUserFacing: true),
            202: .init(pid: 202, name: "Finder", bundleIdentifier: "com.apple.finder", bundlePath: "/System/Library/CoreServices/Finder.app", isUserFacing: true),
            301: .init(pid: 301, name: "Code", bundleIdentifier: "com.microsoft.VSCode", bundlePath: "/Applications/Visual Studio Code.app", isUserFacing: true)
        ]
        let parents: [pid_t: pid_t] = [
            203: 202, // child of Finder -> excluded
            305: 301, // child of VS Code -> collapses to VS Code
            701: 1,   // orphan node daemon -> surfaced as background process
            702: 1,   // orphan Gradle java daemon -> surfaced as background process
            801: 1,   // Spotlight mds_stores -> filtered out
            802: 1,   // concurrent lsof -> filtered out
            803: 1    // fseventsd -> filtered out
        ]
        let execPaths: [pid_t: String] = [
            701: "/opt/homebrew/bin/node",
            702: "/Library/Java/JavaVirtualMachines/temurin.jdk/Contents/Home/bin/java",
            801: "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Versions/A/Support/mds_stores",
            802: "/usr/sbin/lsof",
            803: "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/FSEvents.framework/Versions/A/Support/fseventsd"
        ]

        let resolved = OverviewDashboardModel.resolveHoldingApps(
            lsofPIDs: entries.map(\.pid),
            runningApps: runningApps,
            parentLookup: { parents[$0] },
            existingApps: [],
            ownPID: 101,
            ownBundleIdentifier: "com.shimoko.AppPorts",
            commandNames: commandNames,
            executablePathLookup: { execPaths[$0] }
        )

        #expect(resolved.map(\.name) == ["Code", "java", "node"])
        let code = resolved.first { $0.name == "Code" }
        #expect(code?.isBackgroundProcess == false)
        let node = resolved.first { $0.name == "node" }
        #expect(node?.isBackgroundProcess == true)
        #expect(node?.pid == 701)
        let java = resolved.first { $0.name == "java" }
        #expect(java?.isBackgroundProcess == true)
        #expect(java?.pid == 702)
    }

    @Test("Container sibling mount discovery covers every mounted volume in the same APFS container")
    func containerSiblingMountPathsCoversAllVolumesInSameAPFSContainer() {
        let mountTable: [String: String] = [
            "/dev/disk3s1": "/",
            "/dev/disk3s5": "/System/Volumes/Data",
            "/dev/disk7s1": "/Volumes/hano",
            "/dev/disk7s2": "/Users/test/.gradle",
            "/dev/disk7s9": "/Volumes/UnrecordedSibling",
            "/dev/disk8s1": "/Volumes/OtherExternal"
        ]
        let siblings = OverviewDashboardModel.containerSiblingMountPaths(
            for: "/Volumes/hano",
            in: mountTable
        )
        #expect(siblings == ["/Users/test/.gradle", "/Volumes/UnrecordedSibling", "/Volumes/hano"])
    }

    @Test("Background CLI processes receive POSIX SIGTERM only and never forceTerminate")
    @MainActor
    func backgroundCLIProcessesReceiveSigtermOnlyNeverForceTerminate() async throws {
        // Case 1: CLI daemon exits cleanly on SIGTERM.
        var alive1: Set<pid_t> = [7001]
        var sigtermed1: [pid_t] = []
        var forced1: [pid_t] = []
        try await OverviewDashboardModel.terminateApplicationsGracefully(
            targetPIDs: [7001],
            backgroundProcessNames: [7001: "node"],
            timeout: 1.0,
            extensionForceGracePeriod: 0.08,
            pollIntervalNanoseconds: 20_000_000,
            runningSnapshot: { [] },
            sendTerminate: { _ in Issue.record("CLI process must not use AppleEvent terminate()") },
            sendSigterm: {
                sigtermed1.append($0)
                alive1.remove($0)
            },
            sendForceTerminate: { forced1.append($0) },
            isKernelAlive: { alive1.contains($0) }
        )
        #expect(sigtermed1 == [7001])
        #expect(forced1.isEmpty)

        // Case 2: Stubborn CLI daemon ignores SIGTERM -> must NEVER SIGKILL, must throw appsStillRunning.
        var sigtermed2: [pid_t] = []
        var forced2: [pid_t] = []
        do {
            try await OverviewDashboardModel.terminateApplicationsGracefully(
                targetPIDs: [7002],
                backgroundProcessNames: [7002: "java"],
                timeout: 0.14,
                extensionForceGracePeriod: 0.04,
                pollIntervalNanoseconds: 20_000_000,
                runningSnapshot: { [] },
                sendTerminate: { _ in Issue.record("CLI process must not use AppleEvent terminate()") },
                sendSigterm: { sigtermed2.append($0) },
                sendForceTerminate: { forced2.append($0) },
                isKernelAlive: { $0 == 7002 }
            )
            Issue.record("Expected appsStillRunning when background CLI ignores SIGTERM")
        } catch ManualSparseCompactService.CompactError.appsStillRunning(let names) {
            #expect(names == ["java"])
        }
        #expect(sigtermed2 == [7002])
        #expect(forced2.isEmpty)
    }

    @Test("Standalone blocker inspection used by sidebar eject button probes ledger and live APFS volumes in one lsof call")
    @MainActor
    func standaloneInspectAppsBlockingEjectionCoversLedgerAndLiveVolumes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-SidebarEjectProbe-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let ledgerVol = root.appendingPathComponent("LedgerVol", isDirectory: true)
        let liveVol = root.appendingPathComponent("LiveVol", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ledgerVol, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: liveVol, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "LedgerTool",
            bundleIdentifier: nil,
            dataDirType: "tools",
            mountPointPath: ledgerVol.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-LedgerTool",
            externalRootPath: drive.path
        ))
        let liveEntry = OverviewDashboardModel.LiveMountedAPFSVolume(
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-LiveTool",
            mountPointPath: liveVol.path,
            appName: "LiveTool",
            bundleIdentifier: nil,
            directoryName: "LiveVol"
        )

        let ledgerPath = ledgerVol.standardizedFileURL.path
        let livePath = liveVol.standardizedFileURL.path
        let recordedArgs = LockedBox<[[String]]>([])
        let stubRunner = RecordingLsofRunner(recordedArgs: recordedArgs)

        _ = await OverviewDashboardModel.inspectAppsBlockingEjection(
            externalDriveURL: drive,
            legacyImageRecord: nil,
            store: store,
            isMountPoint: {
                let p = $0.standardizedFileURL.path
                return p == ledgerPath || p == livePath
            },
            liveAPFSVolumeDiscoverer: { _ in [liveEntry] },
            kernelMountTableProvider: { [:] },
            runner: stubRunner
        )

        #expect(recordedArgs.value.count == 1)
        let args = try #require(recordedArgs.value.first)
        #expect(args.prefix(5) == ["-nP", "-F", "pc", "+f", "--"])
        #expect(args.contains(ledgerPath))
        #expect(args.contains(livePath))
    }

    @Test("Standalone blocker inspection ignores mounted records belonging to other drives")
    @MainActor
    func standaloneInspectAppsBlockingEjectionIgnoresOtherDrives() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-SidebarEjectOtherDrive-\(UUID().uuidString)", isDirectory: true)
        let driveA = root.appendingPathComponent("DriveA", isDirectory: true)
        let driveB = root.appendingPathComponent("DriveB", isDirectory: true)
        let wechatVol = root.appendingPathComponent("WeChatVol", isDirectory: true)
        try FileManager.default.createDirectory(at: driveA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wechatVol, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "WeChat",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: wechatVol.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WeChat",
            externalRootPath: driveA.path,
            backingVolumeUUID: "UUID-DRIVE-A"
        ))

        let wechatPath = wechatVol.standardizedFileURL.path
        let recordedArgs = LockedBox<[[String]]>([])
        let stubRunner = RecordingLsofRunner(recordedArgs: recordedArgs)

        let blockers = await OverviewDashboardModel.inspectAppsBlockingEjection(
            externalDriveURL: driveB,
            legacyImageRecord: nil,
            store: store,
            isMountPoint: { $0.standardizedFileURL.path == wechatPath },
            liveAPFSVolumeDiscoverer: { _ in [] },
            kernelMountTableProvider: { [:] },
            runner: stubRunner
        )

        #expect(blockers.isEmpty)
        let allArgs = recordedArgs.value.flatMap { $0 }
        #expect(!allArgs.contains(wechatPath))
    }

    @Test("Active mounted sparsebundle with normal dirty write-flag does not false-alarm as uncleanly detached")
    @MainActor
    func mountedSparsebundleWithDirtyFlagDoesNotFalseAlarm() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewMountedDirty-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let mountedMountPoint = root.appendingPathComponent("MountedData", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountedMountPoint, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("container-mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "WeChat.app",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: mountedMountPoint.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WeChat",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: drive.appendingPathComponent("AppPorts-Pool-1.sparsebundle").path,
            imageHealth: .dirty
        ))

        let mountedPath = mountedMountPoint.standardizedFileURL.path
        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { $0.standardizedFileURL.path == mountedPath },
            agentReadyProvider: { true }
        )
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        #expect(!model.attentionItems.map(\.kind).contains(.dirtySparseImage))
        let sparseCategory = try #require(model.categories.first { $0.kind == .sparseImages })
        #expect(sparseCategory.badge == nil)
        #expect(sparseCategory.items.first?.status == "在线".localized)
    }

    @Test("Overview enumerates every sparsebundle image, flags capacity near ceiling, and surfaces direct unlock and repair actions")
    @MainActor
    func overviewMultiSparseImagesCapacityUnlockAndRepair() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewMultiSparse-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let pool1URL = drive.appendingPathComponent("AppPortsPool-1.sparsebundle", isDirectory: true)
        let pool2URL = drive.appendingPathComponent("AppPortsPool-2.sparsebundle", isDirectory: true)
        let encryptedURL = drive.appendingPathComponent("AppPorts-Secret.sparsebundle", isDirectory: true)
        for url in [pool1URL, pool2URL, encryptedURL] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        // Write Info.plist with virtual size = 100 GiB on pool1 (near ceiling via logical used = 90 GiB)
        // and 200 GiB on pool2 (comfortable).
        let gib: Int64 = 1_073_741_824
        func writeInfoPlist(at bundleURL: URL, sizeBytes: Int64) throws {
            let plist: [String: Any] = ["band-size": 67_108_864, "size": sizeBytes]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: bundleURL.appendingPathComponent("Info.plist"))
        }
        try writeInfoPlist(at: pool1URL, sizeBytes: 100 * gib)
        try writeInfoPlist(at: pool2URL, sizeBytes: 200 * gib)
        try writeInfoPlist(at: encryptedURL, sizeBytes: 100 * gib)

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("container-mounts.plist"))
        let pool1UUID = UUID().uuidString.uppercased()
        let pool2UUID = UUID().uuidString.uppercased()
        let encUUID = UUID().uuidString.uppercased()

        var pool1 = BackingPoolRecord(
            poolIndex: 1,
            imagePath: pool1URL.path,
            volumeUUIDs: [pool1UUID],
            estimatedLogicalBytes: 90 * gib,
            lastKnownLogicalUsedBytes: 90 * gib,
            healthState: .clean
        )
        pool1.lastKnownLogicalUsedBytes = 90 * gib
        let pool2 = BackingPoolRecord(
            poolIndex: 2,
            imagePath: pool2URL.path,
            volumeUUIDs: [pool2UUID],
            estimatedLogicalBytes: 20 * gib,
            lastKnownLogicalUsedBytes: 20 * gib,
            healthState: .dirty
        )
        try store.upsertPool(pool1)
        try store.upsertPool(pool2)

        let pool1Mount = root.appendingPathComponent("Pool1Mount")
        let pool2Mount = root.appendingPathComponent("Pool2Mount")
        let encMount = root.appendingPathComponent("EncMount")
        try store.upsert(ContainerMountRecord(
            appName: "WeChat.app",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: pool1Mount.path,
            volumeUUID: pool1UUID,
            volumeName: "AppPorts-WeChat",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: pool1URL.path,
            poolID: pool1.id,
            imageHealth: .dirty
        ))
        try store.upsert(ContainerMountRecord(
            appName: "Slack.app",
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            dataDirType: "containers",
            mountPointPath: pool2Mount.path,
            volumeUUID: pool2UUID,
            volumeName: "AppPorts-Slack",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: pool2URL.path,
            poolID: pool2.id,
            imageHealth: .dirty
        ))
        try store.upsert(ContainerMountRecord(
            appName: "Notes.app",
            bundleIdentifier: "com.apple.Notes",
            dataDirType: "containers",
            mountPointPath: encMount.path,
            volumeUUID: encUUID,
            volumeName: "AppPorts-Notes",
            externalRootPath: drive.path,
            isEncrypted: true,
            backingEngine: .sparseBundle,
            imagePath: encryptedURL.path,
            imageHealth: .dirty
        ))

        // Record a dirtyImageBlocked intervention on pool2 (failed read-only fsck_apfs).
        let dirtyBlockedMessage = try #require(
            SparseBundleRecoveryAdvisor.advice(for: BackingVolumeError.dirtyImageBlocked(volumeUUID: pool2UUID, summary: "corrupt"))?.message
        )
        try store.setRemountIntervention(volumeUUID: pool2UUID, reason: dirtyBlockedMessage)

        let mountedPool1Path = pool1Mount.standardizedFileURL.path
        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { $0.standardizedFileURL.path == mountedPool1Path },
            agentReadyProvider: { true },
            hasStoredPassphrase: { uuid in uuid.caseInsensitiveCompare(encUUID) != .orderedSame }
        )
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        // 1. All 3 distinct sparsebundles are enumerated with per-image targets & ceiling info.
        let sparseCategory = try #require(model.categories.first { $0.kind == .sparseImages })
        #expect(sparseCategory.sparseImages.count == 3)
        let pool1Entry = try #require(sparseCategory.sparseImages.first { $0.displayName == "AppPortsPool-1.sparsebundle" })
        #expect(pool1Entry.virtualCapacityBytes == 100 * gib)
        #expect(pool1Entry.isNearCapacityCeiling)
        let expectedRecommended = SparseBundleCommandSet.recommendedExpandedCapacityGiB(
            currentCapacityBytes: 100 * gib,
            usedBytes: pool1Entry.usedBytesForCeiling,
            bandsPhysicalBytes: pool1Entry.bandsBytes,
            host: SparseBundleCommandSet.hostStorageCapacity(for: pool1URL)
        )
        #expect(pool1Entry.recommendedExpandedGiB == expectedRecommended)
        #expect((pool1Entry.recommendedExpandedGiB ?? 0) > 100)
        let pool2Entry = try #require(sparseCategory.sparseImages.first { $0.displayName == "AppPortsPool-2.sparsebundle" })
        #expect(pool2Entry.virtualCapacityBytes == 200 * gib)
        #expect(!pool2Entry.isNearCapacityCeiling)
        let encEntry = try #require(sparseCategory.sparseImages.first { $0.displayName == "AppPorts-Secret.sparsebundle" })
        #expect(encEntry.isEncrypted)

        // 2. Attention items surface direct unlock, direct repair, and capacity-near-limit without duplicating pendingLedger or dirtySparseImage.
        let kinds = model.attentionItems.map(\.kind)
        #expect(kinds.contains(.sparsePassphraseRequired))
        #expect(kinds.contains(.sparseRepairNeeded))
        #expect(kinds.contains(.sparseCapacityNearLimit))
        #expect(!kinds.contains(.pendingLedger))
        #expect(!kinds.contains(.dirtySparseImage))
        #expect(!kinds.contains(.unmountedVolumes))

        let unlockItem = try #require(model.attentionItems.first { $0.kind == .sparsePassphraseRequired })
        if case .unlockSparseImage(let rec) = unlockItem.action {
            #expect(rec.volumeUUID == encUUID)
        } else {
            Issue.record("Expected unlockSparseImage action")
        }
        let repairItem = try #require(model.attentionItems.first { $0.kind == .sparseRepairNeeded })
        if case .repairSparseImage(let rec) = repairItem.action {
            #expect(rec.volumeUUID == pool2UUID)
        } else {
            Issue.record("Expected repairSparseImage action")
        }
        let expandItem = try #require(model.attentionItems.first { $0.kind == .sparseCapacityNearLimit })
        if case .expandSparseImage(let entry) = expandItem.action {
            #expect(entry.displayName == "AppPortsPool-1.sparsebundle")
        } else {
            Issue.record("Expected expandSparseImage action")
        }
    }

    @MainActor
    @Test("Overview surfaces direct unlock card for encrypted APFS volumes without stored Keychain passphrase and avoids unmounted duplication")
    func overviewSurfacesDirectUnlockForEncryptedAPFSVolumes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OverviewAPFSUnlock-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("EncryptedSSD", isDirectory: true)
        let mount1 = root.appendingPathComponent("Containers/WeChat", isDirectory: true)
        let mount2 = root.appendingPathComponent("GroupContainers/WeChat", isDirectory: true)
        let pausedMount = root.appendingPathComponent("Containers/PausedApp", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mount1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mount2, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pausedMount, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let uuid1 = "APFS-ENC-0001-1111"
        let uuid2 = "APFS-ENC-0002-2222"
        let pausedUUID = "APFS-ENC-0003-3333"
        let rec1 = ContainerMountRecord(
            appName: "WeChat.app", bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: mount1.path, volumeUUID: uuid1, volumeName: "AppPorts-WeChat-1",
            externalRootPath: drive.path, isEncrypted: true
        )
        let rec2 = ContainerMountRecord(
            appName: "WeChat.app", bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: DataDirType.groupContainers.rawValue,
            mountPointPath: mount2.path, volumeUUID: uuid2, volumeName: "AppPorts-WeChat-2",
            externalRootPath: drive.path, isEncrypted: true
        )
        let pausedRec = ContainerMountRecord(
            appName: "Paused.app", bundleIdentifier: "com.example.paused",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: pausedMount.path, volumeUUID: pausedUUID, volumeName: "AppPorts-Paused",
            externalRootPath: drive.path, isEncrypted: true
        )
        try store.upsert(rec1)
        try store.upsert(rec2)
        try store.upsert(pausedRec)
        try store.setManuallyUnmounted(true, record: pausedRec)

        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { _ in false },
            agentReadyProvider: { true },
            hasStoredAPFSPassphrase: { _ in false }
        )
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        let kinds = model.attentionItems.map(\.kind)
        #expect(kinds.contains(.apfsPassphraseRequired))
        #expect(!kinds.contains(.unmountedVolumes))
        let unlockItem = try #require(model.attentionItems.first { $0.kind == .apfsPassphraseRequired })
        #expect(unlockItem.isProminent)
        #expect(unlockItem.isActionEnabled)
        if case .unlockAPFSVolumes(let records) = unlockItem.action {
            let uuids = Set(records.map(\.volumeUUID))
            #expect(uuids == [uuid1, uuid2])
        } else {
            Issue.record("Expected unlockAPFSVolumes action")
        }
    }

    @MainActor
    @Test("Overview localizes built-in tool directory names across languages while preserving user app names")
    func overviewLocalizesBuiltInToolDirectoryNames() {
        let originalLanguage = LanguageManager.shared.language
        defer { LanguageManager.shared.language = originalLanguage }

        LanguageManager.shared.language = "en"
        #expect(
            OverviewDashboardModel.localizedMountDisplayName(
                appName: "Android 开发数据",
                mountPointPath: "/Users/tester/.android",
                homePath: "/Users/tester"
            ) == "Android Development Data"
        )
        #expect(
            OverviewDashboardModel.localizedMountDisplayName(
                appName: "Gradle 缓存",
                mountPointPath: nil
            ) == "Gradle Cache"
        )
        #expect(
            OverviewDashboardModel.localizedMountDisplayName(
                appName: "WeChat.app",
                mountPointPath: "/Users/tester/Library/Containers/com.tencent.xinWeChat",
                homePath: "/Users/tester"
            ) == "WeChat"
        )

        LanguageManager.shared.language = "zh-Hans"
        #expect(
            OverviewDashboardModel.localizedMountDisplayName(
                appName: "Android Development Data",
                mountPointPath: "/Users/tester/.android",
                homePath: "/Users/tester"
            ) == "Android 开发数据"
        )
    }

    @MainActor
    @Test("Low external space threshold covers small drives and avoids premature alerts on large drives")
    func lowExternalSpaceThresholdCoversSmallAndLargeDrives() {
        let gib: Int64 = 1_073_741_824
        // 64 GiB drive: 5 GiB (< 10 GiB) -> low; 12 GiB (18.75%) -> ok
        #expect(OverviewDashboardModel.isExternalSpaceLow(StorageSpaceSnapshot(total: 64 * gib, available: 5 * gib)))
        #expect(!OverviewDashboardModel.isExternalSpaceLow(StorageSpaceSnapshot(total: 64 * gib, available: 12 * gib)))
        // 256 GiB drive: 20 GiB (7.8% < 10% and < 50 GiB) -> low; 30 GiB (11.7%) -> ok
        #expect(OverviewDashboardModel.isExternalSpaceLow(StorageSpaceSnapshot(total: 256 * gib, available: 20 * gib)))
        #expect(!OverviewDashboardModel.isExternalSpaceLow(StorageSpaceSnapshot(total: 256 * gib, available: 30 * gib)))
        // 4 TB drive: 300 GiB (7.5% but >= 50 GiB) -> NOT low; 40 GiB (< 10% and < 50 GiB) -> low
        #expect(!OverviewDashboardModel.isExternalSpaceLow(StorageSpaceSnapshot(total: 4096 * gib, available: 300 * gib)))
        #expect(OverviewDashboardModel.isExternalSpaceLow(StorageSpaceSnapshot(total: 4096 * gib, available: 40 * gib)))
        // 100 GiB drive: 9 GiB (< 10 GiB) -> low
        #expect(OverviewDashboardModel.isExternalSpaceLow(StorageSpaceSnapshot(total: 100 * gib, available: 9 * gib)))
    }

    @Test("Pending app transfers surface one-click cleanup, recovery sheet, and multi-drive attention dot")
    @MainActor
    func pendingAppTransfersSurfaceOneClickCleanupAndMultiDriveDot() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewAppTransfer-\(UUID().uuidString)", isDirectory: true)
        let driveA = root.appendingPathComponent("DriveA", isDirectory: true)
        let driveB = root.appendingPathComponent("DriveB", isDirectory: true)
        try FileManager.default.createDirectory(at: driveA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let dummyID = DataPathIdentity(device: 1, inode: 1)

        var committedRecord = AppTransferRecord(
            operationID: UUID(),
            appName: "Xcode.app",
            direction: .migrate,
            usesFolderOperation: false,
            sourcePath: "/Applications/Xcode.app",
            destinationPath: driveA.appendingPathComponent("Xcode.app").path,
            sourceIdentity: dummyID,
            sourceParentIdentity: dummyID,
            destinationParentIdentity: dummyID,
            createdAt: Date(),
            stagePath: root.appendingPathComponent("stageA").path,
            portalStagePath: nil,
            portalKind: nil,
            protectDestination: false
        )
        committedRecord.committedAt = Date()
        committedRecord.phase = .committed

        let otherDriveRecord = AppTransferRecord(
            operationID: UUID(),
            appName: "Docker.app",
            direction: .migrate,
            usesFolderOperation: false,
            sourcePath: "/Applications/Docker.app",
            destinationPath: driveB.appendingPathComponent("Docker.app").path,
            sourceIdentity: dummyID,
            sourceParentIdentity: dummyID,
            destinationParentIdentity: dummyID,
            createdAt: Date(),
            stagePath: root.appendingPathComponent("stageB").path,
            portalStagePath: nil,
            portalKind: nil,
            protectDestination: false
        )

        let regA = RegisteredExternalDrive(id: "drive-a", path: driveA.path, displayName: "DriveA")
        let regB = RegisteredExternalDrive(id: "drive-b", path: driveB.path, displayName: "DriveB")

        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] },
            appTransferInventoryProvider: {
                AppTransferStore.Inventory(records: [committedRecord, otherDriveRecord], issues: [])
            }
        )

        // Focusing DriveA: committed record only -> one-click cleanup primary + details secondary, and DriveB gets dot.
        model.refresh(
            externalDriveURL: driveA,
            externalApps: [],
            legacyImageRecord: nil,
            registeredDrives: [regA, regB]
        )
        try await waitForRefresh(model)

        let itemA = try #require(model.attentionItems.first(where: { $0.kind == .appTransferPending }))
        #expect(itemA.action == .cleanupAllAppTransfers([committedRecord.operationID]))
        #expect(itemA.secondaryAction == .openAppTransferRecoverySheet)
        #expect(model.otherDriveAttentionIDs.contains("drive-b"))

        // Focusing DriveB: uncommitted record -> recovery sheet primary, and DriveA gets dot.
        model.refresh(
            externalDriveURL: driveB,
            externalApps: [],
            legacyImageRecord: nil,
            registeredDrives: [regA, regB]
        )
        try await waitForRefresh(model)

        let itemB = try #require(model.attentionItems.first(where: { $0.kind == .appTransferPending }))
        #expect(itemB.action == .openAppTransferRecoverySheet)
        #expect(itemB.secondaryAction == nil)
        #expect(model.otherDriveAttentionIDs.contains("drive-a"))
    }

    @Test("Overview pending app transfer with only unclaimed staging artifacts offers one-click Finder action")
    @MainActor
    func overviewPendingAppTransferWithUnclaimedArtifactsOffersOneClickFinderAction() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewUnclaimedStage-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let stage = drive.appendingPathComponent("Applications/AppPorts.noindex/.appports-transfer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let dummyID = DataPathIdentity(device: 1, inode: 1)

        var unclaimedRecord = AppTransferRecord(
            operationID: UUID(),
            appName: "Sketch.app",
            direction: .migrate,
            usesFolderOperation: false,
            sourcePath: "/Applications/Sketch.app",
            destinationPath: drive.appendingPathComponent("Applications/AppPorts.noindex/Sketch.app").path,
            sourceIdentity: dummyID,
            sourceParentIdentity: dummyID,
            destinationParentIdentity: dummyID,
            createdAt: Date(),
            stagePath: stage.path,
            portalStagePath: nil,
            portalKind: nil,
            protectDestination: false
        )
        unclaimedRecord.phase = .committed
        unclaimedRecord.committedAt = Date()
        unclaimedRecord.signatureFactsCommitted = true
        unclaimedRecord.dockSynchronized = true
        unclaimedRecord.stagingCleanupComplete = false
        unclaimedRecord.unclaimedPaths = [stage.path]

        let reg = RegisteredExternalDrive(id: "drive-main", path: drive.path, displayName: "Drive")
        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] },
            appTransferInventoryProvider: {
                AppTransferStore.Inventory(records: [unclaimedRecord], issues: [])
            }
        )

        model.refresh(
            externalDriveURL: drive,
            externalApps: [],
            legacyImageRecord: nil,
            registeredDrives: [reg]
        )
        try await waitForRefresh(model)

        let item = try #require(model.attentionItems.first(where: { $0.kind == .appTransferPending }))
        #expect(item.action == .revealInFinder(URL(fileURLWithPath: stage.path)))
        #expect(item.actionTitle == "在访达中查看".localized)
        #expect(item.secondaryAction == .openAppTransferRecoverySheet)
    }

    @Test("Overview retainedBackups category aggregates preserved materials and signature snapshots with combined sizes")
    @MainActor
    func overviewRetainedBackupsAggregatesPreservedMaterialsAndSignatureSnapshots() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewRetainedAll-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let preservedDir = root.appendingPathComponent(".appports-restore-\(UUID().uuidString)", isDirectory: true)
        let signatureSnapshot = root.appendingPathComponent("SignatureBackup.app", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: preservedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: signatureSnapshot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let transfer = DataTransferRecord(
            mode: .symlink,
            direction: .migrate,
            appName: "LegacyData",
            dataDirType: "custom",
            originalPath: root.appendingPathComponent("local-legacy").path,
            activePath: root.appendingPathComponent("local-legacy").path,
            destinationPath: drive.appendingPathComponent("legacy").path,
            stagingPath: preservedDir.path,
            sourceIdentity: DataPathIdentity(device: 1, inode: 10)
        )
        try store.beginTransfer(transfer)
        try store.endUnswitchedTransfer(transfer, preserving: "保留的历史数据目录", verifyingFilesystem: {})

        let sigMaterial = SignatureMaterial(
            id: "sig-backup-1",
            kind: .historicalSnapshot,
            url: signatureSnapshot,
            appURL: drive.appendingPathComponent("SignedApp.app"),
            appName: "SignedApp.app",
            bundleIdentifier: "com.example.signed",
            sizeBytes: 300_000_000,
            detail: "历史签名恢复原件",
            canResume: false,
            canCancel: false,
            canRestore: true,
            canDelete: true
        )

        let normalizedPreserved = DiskEjectionController.standardizedPath(preservedDir.path)
        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            signatureMaterialsProvider: { [sigMaterial] },
            directorySizeMapProvider: { paths in
                var map: [String: Int64] = [:]
                for path in paths where DiskEjectionController.standardizedPath(path) == normalizedPreserved {
                    map[normalizedPreserved] = 200_000_000
                }
                return map
            }
        )

        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        for _ in 0..<40 {
            if let retained = model.categories.first(where: { $0.kind == .retainedBackups }),
               retained.items.first(where: { $0.title == "LegacyData" })?.sizeBytes == 200_000_000 {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let retained = try #require(model.categories.first(where: { $0.kind == .retainedBackups }))
        #expect(retained.count == 2)
        #expect(retained.hasManageableDataRetainedCopies == true)
        #expect(retained.items.contains(where: { $0.title == "LegacyData" && $0.sizeBytes == 200_000_000 }))
        #expect(retained.items.contains(where: { $0.title == "SignedApp" && $0.sizeBytes == 300_000_000 }))
        #expect(retained.sizeText != nil)
    }

    @Test("Orphan retained artifact scanner discovers unowned backups and strictly ignores active runtime markers and claimed paths")
    func discoverOrphanRetainedArtifactsFindsUnownedBackupsAndIgnoresRuntimeMarkers() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("AppPorts-OrphanScan-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let localDir = root.appendingPathComponent("Applications", isDirectory: true)
        let externalDir = root.appendingPathComponent("External", isDirectory: true)
        let noindexDir = externalDir.appendingPathComponent("AppPorts.noindex", isDirectory: true)
        try fm.createDirectory(at: localDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: noindexDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func writeInfoPlist(for appURL: URL, displayName: String? = nil, bundleName: String? = nil) throws {
            let contentsDir = appURL.appendingPathComponent("Contents", isDirectory: true)
            try fm.createDirectory(at: contentsDir, withIntermediateDirectories: true)
            var plist: [String: Any] = ["CFBundleIdentifier": "com.example.test"]
            if let displayName { plist["CFBundleDisplayName"] = displayName }
            if let bundleName { plist["CFBundleName"] = bundleName }
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contentsDir.appendingPathComponent("Info.plist"))
        }

        // 1. Genuine unowned leftovers that MUST be discovered
        let forceRestoreDir = localDir.appendingPathComponent(".appports-force-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: forceRestoreDir.appendingPathComponent("Parallels Desktop.app", isDirectory: true), withIntermediateDirectories: true)
        try Data("receipt".utf8).write(to: forceRestoreDir.appendingPathComponent("recovery.plist"))

        let entryDir = localDir.appendingPathComponent(".appports-entry-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: entryDir.appendingPathComponent("Xcode.app", isDirectory: true), withIntermediateDirectories: true)

        let appBackupsDir = externalDir.appendingPathComponent(".appports-app-backups", isDirectory: true)
        let backupChildApp = appBackupsDir.appendingPathComponent("DeepSeek-0.2.2-manual-backup.app", isDirectory: true)
        try writeInfoPlist(for: backupChildApp, displayName: "DeepSeek Harness")

        let unownedShipIt = noindexDir.appendingPathComponent(".appports-shipit-backup-\(UUID().uuidString).app", isDirectory: true)
        try writeInfoPlist(for: unownedShipIt, bundleName: "ShipItApp")

        // 2. Empty / receipt-only shells that MUST be skipped
        let emptyForceRestore = localDir.appendingPathComponent(".appports-force-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: emptyForceRestore, withIntermediateDirectories: true)
        try Data("receipt".utf8).write(to: emptyForceRestore.appendingPathComponent("recovery.plist"))
        try Data([0x01]).write(to: emptyForceRestore.appendingPathComponent(".DS_Store"))

        let emptyEntry = localDir.appendingPathComponent(".appports-entry-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: emptyEntry, withIntermediateDirectories: true)

        // 3. Claimed paths (already owned by active ledgers or .updateBackups) MUST be excluded
        let claimedShipIt = noindexDir.appendingPathComponent(".appports-shipit-backup-\(UUID().uuidString).app", isDirectory: true)
        try writeInfoPlist(for: claimedShipIt, bundleName: "ClaimedShipIt")
        let claimedStage = noindexDir.appendingPathComponent(".appports-transfer-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: claimedStage.appendingPathComponent("Active.app", isDirectory: true), withIntermediateDirectories: true)

        // 4. Active runtime infrastructure & symlinks MUST NEVER be surfaced
        let tauriTmp = noindexDir.appendingPathComponent(".appports-tmp-501-com.motrix.next", isDirectory: true)
        try fm.createDirectory(at: tauriTmp, withIntermediateDirectories: true)
        try Data("tmp".utf8).write(to: tauriTmp.appendingPathComponent("marker"))

        let exclusionJournal = noindexDir.appendingPathComponent(".appports-exclusion-\(UUID().uuidString).json")
        try Data("{}".utf8).write(to: exclusionJournal)

        let exclusionStage = localDir.appendingPathComponent(".appports-exclusion-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: exclusionStage.appendingPathComponent("original", isDirectory: true), withIntermediateDirectories: true)

        let recoveryArchive = noindexDir.appendingPathComponent(".appports-recovery-archive", isDirectory: true)
        try fm.createDirectory(at: recoveryArchive, withIntermediateDirectories: true)
        try Data("archived".utf8).write(to: recoveryArchive.appendingPathComponent("old.json"))

        try Data("plist".utf8).write(to: localDir.appendingPathComponent(".appports-folder-portal.plist"))
        try fm.createDirectory(at: externalDir.appendingPathComponent(".appports-brew", isDirectory: true), withIntermediateDirectories: true)
        try Data("meta".utf8).write(to: externalDir.appendingPathComponent(".appports-mount-metadata.plist"))
        try Data("alias".utf8).write(to: externalDir.appendingPathComponent(".appports-alias-abc.plist"))

        let symlinkStage = localDir.appendingPathComponent(".appports-transfer-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: symlinkStage, withDestinationURL: entryDir)

        let results = OverviewDashboardModel.discoverOrphanRetainedArtifacts(
            localDirectories: [localDir],
            externalDirectories: [externalDir, noindexDir],
            claimedPaths: [claimedShipIt.path, claimedStage.path]
        )

        #expect(results.count == 4)
        #expect(results.contains(where: { $0.url.standardizedFileURL == forceRestoreDir.standardizedFileURL && $0.displayTitle == "Parallels Desktop" && !$0.isExternal }))
        #expect(results.contains(where: { $0.url.standardizedFileURL == entryDir.standardizedFileURL && $0.displayTitle == "Xcode" && !$0.isExternal }))
        #expect(results.contains(where: { $0.url.standardizedFileURL == appBackupsDir.standardizedFileURL && $0.displayTitle == "DeepSeek Harness" && $0.isExternal }))
        #expect(results.contains(where: { $0.url.standardizedFileURL == unownedShipIt.standardizedFileURL && $0.displayTitle == "ShipItApp" && $0.isExternal }))
    }

    @Test("Overview exposes orphan retained artifacts with async sizes, sets non-data action flag, and skips scanner during ejection yield")
    @MainActor
    func overviewSurfacesOrphanRetainedArtifactsWithMeasuredSizesAndSuppressesDuringYield() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewOrphan-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let orphanDir = root.appendingPathComponent(".appports-force-restore-\(UUID().uuidString)", isDirectory: true)
        let trackedShipIt = drive.appendingPathComponent(".appports-shipit-backup-\(UUID().uuidString).app", isDirectory: true)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        try fm.createDirectory(at: orphanDir.appendingPathComponent("Parallels Desktop.app", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: trackedShipIt, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let probeCount = LockedBox(0)
        let seenClaimed = LockedBox<Set<String>>([])
        let trackedBackup = ShipItUpdateRecovery.RetainedBackup(
            id: "shipit-1",
            receiptKey: "shipit-1",
            appName: "Tracked.app",
            bundleIdentifier: "com.example.tracked",
            version: "1.0",
            backupURL: trackedShipIt,
            targetBundleURL: drive.appendingPathComponent("Tracked.app"),
            volumeUUID: nil,
            backupIdentity: try DataPathIdentity.capture(trackedShipIt)
        )
        let normalizedOrphan = DiskEjectionController.standardizedPath(orphanDir.path)

        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            updateRetainedBackupsProvider: { [trackedBackup] },
            orphanRetainedArtifactsProvider: { _, claimed in
                probeCount.set(probeCount.value + 1)
                seenClaimed.set(claimed)
                return [
                    OverviewDashboardModel.OrphanRetainedArtifact(
                        url: orphanDir,
                        displayTitle: "Parallels Desktop",
                        isExternal: false
                    )
                ]
            },
            directorySizeMapProvider: { paths in
                var map: [String: Int64] = [:]
                for path in paths where DiskEjectionController.standardizedPath(path) == normalizedOrphan {
                    map[normalizedOrphan] = 368_000_000
                }
                return map
            }
        )

        // 1. Ejection yield suppresses orphan scanning completely.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil, suppressVolumeAccess: true)
        try await waitForRefresh(model)
        #expect(probeCount.value == 0)
        #expect(!model.categories.contains(where: { $0.kind == .retainedBackups }))

        // 2. Online refresh passes claimed ShipIt paths, populates .retainedBackups, and measures size.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        for _ in 0..<40 {
            if model.categories.first(where: { $0.kind == .retainedBackups })?.sizeText != nil { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        #expect(probeCount.value == 1)
        #expect(seenClaimed.value.contains(DiskEjectionController.standardizedPath(trackedShipIt.path)))
        let retained = try #require(model.categories.first(where: { $0.kind == .retainedBackups }))
        #expect(retained.count == 1)
        #expect(retained.hasManageableDataRetainedCopies == false)
        #expect(retained.items.first?.title == "Parallels Desktop")
        #expect(retained.items.first?.sizeBytes == 368_000_000)
        #expect(retained.items.first?.revealURL == orphanDir)
        #expect(retained.items.first?.retainedDeletionTarget == .orphanArtifact(orphanDir))
        #expect(retained.sizeText != nil)
    }

    @Test("Safe orphan artifact Trash helper enforces parent whitelist, allowlist, symlink, claimed, and running-app guards")
    func trashOrphanRetainedArtifactEnforcesSafetyGuards() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("AppPorts-OrphanTrash-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let allowedDir = root.appendingPathComponent("Applications", isDirectory: true)
        let outsideDir = root.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: allowedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let validStage = allowedDir.appendingPathComponent(".appports-force-restore-\(UUID().uuidString)", isDirectory: true)
        let nestedApp = validStage.appendingPathComponent("Parallels Desktop.app", isDirectory: true)
        try fm.createDirectory(at: nestedApp, withIntermediateDirectories: true)

        let outsideStage = outsideDir.appendingPathComponent(".appports-force-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: outsideStage, withIntermediateDirectories: true)

        let normalApp = allowedDir.appendingPathComponent("RealApp.app", isDirectory: true)
        try fm.createDirectory(at: normalApp, withIntermediateDirectories: true)

        let symlinkStage = allowedDir.appendingPathComponent(".appports-entry-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: symlinkStage, withDestinationURL: outsideStage)

        var trashed: [URL] = []
        let recorder: (URL) throws -> Void = { url in
            trashed.append(url)
            try fm.removeItem(at: url)
        }

        // 1. Rejects path outside allowed parent directories.
        #expect(throws: OverviewDashboardModel.OrphanArtifactTrashError.invalidLocation) {
            try OverviewDashboardModel.trashOrphanRetainedArtifact(
                at: outsideStage,
                allowedParentDirectories: [allowedDir],
                claimedPaths: [],
                trashHandler: recorder
            )
        }

        // 2. Rejects non-allowlisted names (never touches real apps or user folders).
        #expect(throws: OverviewDashboardModel.OrphanArtifactTrashError.invalidLocation) {
            try OverviewDashboardModel.trashOrphanRetainedArtifact(
                at: normalApp,
                allowedParentDirectories: [allowedDir],
                claimedPaths: [],
                trashHandler: recorder
            )
        }

        // 3. Rejects symlinks even when name matches prefix.
        #expect(throws: OverviewDashboardModel.OrphanArtifactTrashError.invalidLocation) {
            try OverviewDashboardModel.trashOrphanRetainedArtifact(
                at: symlinkStage,
                allowedParentDirectories: [allowedDir],
                claimedPaths: [],
                trashHandler: recorder
            )
        }

        // 4. Rejects paths claimed by any active ledger.
        #expect(throws: OverviewDashboardModel.OrphanArtifactTrashError.stillClaimed) {
            try OverviewDashboardModel.trashOrphanRetainedArtifact(
                at: validStage,
                allowedParentDirectories: [allowedDir],
                claimedPaths: [validStage.path],
                trashHandler: recorder
            )
        }

        // 5. Rejects when a running application bundle lives inside the artifact.
        #expect(throws: OverviewDashboardModel.OrphanArtifactTrashError.runningApplicationInside) {
            try OverviewDashboardModel.trashOrphanRetainedArtifact(
                at: validStage,
                allowedParentDirectories: [allowedDir],
                claimedPaths: [],
                runningBundlePaths: [nestedApp.path],
                trashHandler: recorder
            )
        }

        #expect(trashed.isEmpty)
        #expect(fm.fileExists(atPath: validStage.path))

        // 6. Happy path trashes the verified artifact; calling a second time is idempotent (`false`).
        let first = try OverviewDashboardModel.trashOrphanRetainedArtifact(
            at: validStage,
            allowedParentDirectories: [allowedDir],
            claimedPaths: [],
            trashHandler: recorder
        )
        #expect(first == true)
        #expect(trashed.count == 1)
        #expect(!fm.fileExists(atPath: validStage.path))

        let second = try OverviewDashboardModel.trashOrphanRetainedArtifact(
            at: validStage,
            allowedParentDirectories: [allowedDir],
            claimedPaths: [],
            trashHandler: recorder
        )
        #expect(second == false)
    }

    @Test("Pure retained data copies offer one-click cleanup and kept copies expose retained cleanup IDs")
    @MainActor
    func pendingDataRetainedCopiesOfferOneClickCleanup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewDataCleanup-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let baseline = try PropertyListSerialization.data(
            fromPropertyList: [String: Any](),
            format: .binary,
            options: 0
        )

        var pendingTransfer = DataTransferRecord(
            mode: .symlink,
            direction: .migrate,
            appName: "WeChat",
            dataDirType: "custom",
            originalPath: root.appendingPathComponent("local-wechat").path,
            activePath: root.appendingPathComponent("local-wechat").path,
            destinationPath: drive.appendingPathComponent("wechat").path,
            backupPath: root.appendingPathComponent("local-wechat.bak").path,
            sourceIdentity: DataPathIdentity(device: 1, inode: 10)
        )
        try store.beginTransfer(pendingTransfer)
        pendingTransfer.phase = .copying
        try store.updateTransfer(pendingTransfer)
        pendingTransfer.phase = .verified
        pendingTransfer.destinationIdentity = DataPathIdentity(device: 2, inode: 11)
        pendingTransfer.baseline = baseline
        try store.updateTransfer(pendingTransfer)
        pendingTransfer.phase = .switching
        try store.updateTransfer(pendingTransfer)
        pendingTransfer.phase = .awaitingUserVerification
        pendingTransfer.recoverableReason = "permission denied"
        try store.updateTransfer(pendingTransfer)

        var keptTransfer = DataTransferRecord(
            mode: .symlink,
            direction: .migrate,
            appName: "Slack",
            dataDirType: "custom",
            originalPath: root.appendingPathComponent("local-slack").path,
            activePath: root.appendingPathComponent("local-slack").path,
            destinationPath: drive.appendingPathComponent("slack").path,
            backupPath: root.appendingPathComponent("local-slack.bak").path,
            sourceIdentity: DataPathIdentity(device: 1, inode: 20)
        )
        try store.beginTransfer(keptTransfer)
        keptTransfer.phase = .copying
        try store.updateTransfer(keptTransfer)
        keptTransfer.phase = .verified
        keptTransfer.destinationIdentity = DataPathIdentity(device: 2, inode: 21)
        keptTransfer.baseline = baseline
        try store.updateTransfer(keptTransfer)
        keptTransfer.phase = .switching
        try store.updateTransfer(keptTransfer)
        keptTransfer.phase = .awaitingUserVerification
        try store.updateTransfer(keptTransfer)
        try store.setCleanupDisposition(.keep, expected: keptTransfer)

        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] }
        )
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        let ledgerItem = try #require(model.attentionItems.first(where: { $0.kind == .pendingLedger }))
        #expect(ledgerItem.action == .cleanupPendingDataTransfers([pendingTransfer.id]))
        #expect(ledgerItem.secondaryAction == .openPendingRecoverySheet)

        let retainedCat = try #require(model.categories.first(where: { $0.kind == .retainedBackups }))
        #expect(retainedCat.retainedCleanupOperationIDs == [keptTransfer.id])
    }

    @Test("Update guardian attention surfaces only when external apps exist and guardian reports an issue")
    @MainActor
    func updateGuardianNotReadySurfacesOnlyWithExternalApps() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewGuardian-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] },
            updateGuardianIssueProvider: { .notReady }
        )

        // No external apps -> no guardian warning.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(!model.attentionItems.map(\.kind).contains(.updateGuardianNotReady))

        // With external app -> guardian warning appears and links to Settings.
        let app = AppItem(
            name: "Cursor.app",
            path: drive.appendingPathComponent("Cursor.app"),
            status: "已链接",
            isSystemApp: false,
            isRunning: false,
            sizeBytes: 1_500_000_000
        )
        model.refresh(externalDriveURL: drive, externalApps: [app], legacyImageRecord: nil)
        try await waitForRefresh(model)
        let item = try #require(model.attentionItems.first(where: { $0.kind == .updateGuardianNotReady }))
        #expect(item.action == .openSettings)
    }

    @Test("Per-item APFS volume sizes, symlink sizes, and app overflow populate sorted detail items")
    @MainActor
    func perItemAPFSAndSymlinkSizesAndAppOverflowPopulateSortedDetails() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewPerItemSizes-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let uuidSmall = "11111111-2222-3333-4444-555555555555"
        let uuidLarge = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        try store.upsert(ContainerMountRecord(
            appName: "Alpha.app",
            bundleIdentifier: "com.example.alpha",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("alpha-mp").path,
            volumeUUID: uuidSmall,
            volumeName: "AppPorts-Alpha",
            externalRootPath: drive.path
        ))
        try store.upsert(ContainerMountRecord(
            appName: "Beta.app",
            bundleIdentifier: "com.example.beta",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("beta-mp").path,
            volumeUUID: uuidLarge,
            volumeName: "AppPorts-Beta",
            externalRootPath: drive.path
        ))

        let linkSmallPath = drive.appendingPathComponent("SmallLink").path
        let linkLargePath = drive.appendingPathComponent("LargeLink").path
        try store.upsertManagedLink(ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: root.appendingPathComponent("orig-small").path,
            destinationPath: linkSmallPath,
            destinationIdentity: DataPathIdentity(device: 2, inode: 101),
            appName: "Custom",
            dataDirType: "custom"
        ))
        try store.upsertManagedLink(ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: root.appendingPathComponent("orig-large").path,
            destinationPath: linkLargePath,
            destinationIdentity: DataPathIdentity(device: 2, inode: 102),
            appName: "Custom",
            dataDirType: "custom"
        ))

        let apps = (1...15).map { idx in
            AppItem(
                name: "App\(idx).app",
                path: drive.appendingPathComponent("App\(idx).app"),
                status: "已链接",
                isSystemApp: false,
                isRunning: false,
                sizeBytes: Int64(idx) * 1_000_000_000
            )
        }

        let normSmall = DiskEjectionController.standardizedPath(linkSmallPath)
        let normLarge = DiskEjectionController.standardizedPath(linkLargePath)
        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { _ in true },
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] },
            apfsVolumeUsageMapProvider: { _, _ in
                [uuidSmall: 5_000_000_000, uuidLarge: 25_000_000_000]
            },
            directorySizeMapProvider: { _ in
                [normSmall: 2_000_000_000, normLarge: 9_000_000_000]
            }
        )

        model.refresh(externalDriveURL: drive, externalApps: apps, legacyImageRecord: nil)
        try await waitForRefresh(model)

        // Wait briefly for the async storageBreakdownTask to populate per-item sizes.
        for _ in 0..<100 {
            let apfs = model.categories.first(where: { $0.kind == .apfsVolumes })
            let sym = model.categories.first(where: { $0.kind == .symlinks })
            if apfs?.items.first?.sizeBytes != nil && sym?.items.first?.sizeBytes != nil {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let appsCat = try #require(model.categories.first(where: { $0.kind == .apps }))
        #expect(appsCat.items.count == 5)
        #expect(appsCat.overflowCount == 10)
        #expect(appsCat.items.first?.title == "App15.app")
        #expect(appsCat.items.first?.sizeBytes == 15_000_000_000)
        #expect(appsCat.items.first?.launchURL != nil)

        let apfsCat = try #require(model.categories.first(where: { $0.kind == .apfsVolumes }))
        #expect(apfsCat.items.count == 2)
        #expect(apfsCat.items[0].volumeUUID == uuidLarge)
        #expect(apfsCat.items[0].sizeBytes == 25_000_000_000)
        #expect(apfsCat.items[1].volumeUUID == uuidSmall)
        #expect(apfsCat.items[1].sizeBytes == 5_000_000_000)

        let symCat = try #require(model.categories.first(where: { $0.kind == .symlinks }))
        #expect(symCat.items.count == 2)
        #expect(symCat.items[0].sizeBytes == 9_000_000_000)
        #expect(symCat.items[1].sizeBytes == 2_000_000_000)
    }

    @Test("Low external space attention routes to leftover cleanup, sparse compact, or Finder reveal")
    @MainActor
    func lowExternalSpaceAttentionRoutesToBestRecoveryAction() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewLowSpaceRoute-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let app = AppItem(
            name: "Heavy.app",
            path: drive.appendingPathComponent("Heavy.app"),
            status: "已链接",
            isSystemApp: false,
            isRunning: false,
            sizeBytes: 10_000_000_000
        )

        // 1. Only external apps -> routes to revealInFinder(drive)
        let modelFinder = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] },
            lowSpaceEvaluator: { _ in true }
        )
        modelFinder.refresh(externalDriveURL: drive, externalApps: [app], legacyImageRecord: nil)
        try await waitForRefresh(modelFinder)
        let finderItem = try #require(modelFinder.attentionItems.first(where: { $0.kind == .lowExternalSpace }))
        #expect(finderItem.action == .revealInFinder(drive))

        // 2. With sparse image -> routes to compactSparseImage
        let sparseImage = drive.appendingPathComponent("AppPorts.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: sparseImage, withIntermediateDirectories: true)
        let sparseMountPoint = root.appendingPathComponent("SparseMount", isDirectory: true)
        try FileManager.default.createDirectory(at: sparseMountPoint, withIntermediateDirectories: true)
        try store.upsert(ContainerMountRecord(
            appName: "WeChat",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "containers",
            mountPointPath: sparseMountPoint.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-WeChat",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: sparseImage.path,
            imageHealth: .clean
        ))
        let modelSparse = OverviewDashboardModel(
            store: store,
            isMountPoint: { _ in true },
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] },
            lowSpaceEvaluator: { _ in true }
        )
        modelSparse.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(modelSparse)
        let sparseItem = try #require(modelSparse.attentionItems.first(where: { $0.kind == .lowExternalSpace }))
        if case .compactSparseImage = sparseItem.action {
            // expected
        } else {
            Issue.record("Expected compactSparseImage action, got \(sparseItem.action)")
        }
    }

    @Test("Live local symlink discovery detects pre-index symlinks without touching external volumes and deduplicates ledger entries")
    @MainActor
    func liveLocalSymlinkDiscoveryDetectsLegacySymlinksAndDeduplicates() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewLiveSymlinks-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let appSupport = fakeHome.appendingPathComponent("Library/Application Support", isDirectory: true)
        let caches = fakeHome.appendingPathComponent("Library/Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Symlinks point to non-existent `/Volumes/TestDisk/...` paths to prove discovery works offline with zero volume I/O.
        let targetDrive = URL(fileURLWithPath: "/Volumes/TestDisk/appdisks")
        let otherDriveDest = "/Volumes/OtherDisk/appdisks/Application Support/OtherApp"
        let codeLink = appSupport.appendingPathComponent("Code")
        let cacheLink = caches.appendingPathComponent("DemoCache")
        let otherLink = appSupport.appendingPathComponent("OtherApp")
        let localLink = appSupport.appendingPathComponent("LocalLink")

        try FileManager.default.createSymbolicLink(
            atPath: codeLink.path,
            withDestinationPath: "/Volumes/TestDisk/appdisks/Application Support/Code"
        )
        try FileManager.default.createSymbolicLink(
            atPath: cacheLink.path,
            withDestinationPath: "/Volumes/TestDisk/appdisks/Caches/DemoCache"
        )
        try FileManager.default.createSymbolicLink(
            atPath: otherLink.path,
            withDestinationPath: otherDriveDest
        )
        try FileManager.default.createSymbolicLink(
            atPath: localLink.path,
            withDestinationPath: "/tmp/not-external"
        )

        let discovered = OverviewDashboardModel.discoverLiveExternalSymlinks(
            for: targetDrive,
            targetVolumeRoot: "/Volumes/TestDisk",
            homeDirectory: fakeHome,
            customLocalPaths: []
        )
        #expect(discovered.map(\.displayName) == ["Code", "DemoCache"])

        // When Code is already in managedLinks, refresh deduplicates it and includes DemoCache + per-item size.
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let recordedDest = drive.appendingPathComponent("Code").path
        let liveDest = drive.appendingPathComponent("DemoCache").path
        try store.upsertManagedLink(ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: codeLink.path,
            destinationPath: recordedDest,
            destinationIdentity: DataPathIdentity(device: 1, inode: 1),
            appName: "Code",
            dataDirType: "Application Support"
        ))

        let normRecorded = DiskEjectionController.standardizedPath(recordedDest)
        let normLive = DiskEjectionController.standardizedPath(liveDest)
        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] },
            liveSymlinkDiscoverer: { _, _ in
                [
                    OverviewDashboardModel.LiveExternalSymlink(
                        originalPath: codeLink.path,
                        destinationPath: recordedDest,
                        displayName: "Code"
                    ),
                    OverviewDashboardModel.LiveExternalSymlink(
                        originalPath: cacheLink.path,
                        destinationPath: liveDest,
                        displayName: "DemoCache"
                    )
                ]
            },
            directorySizeMapProvider: { _ in
                [normRecorded: 3_000_000_000, normLive: 8_000_000_000]
            }
        )
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        for _ in 0..<100 {
            if model.categories.first(where: { $0.kind == .symlinks })?.items.first?.sizeBytes != nil {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let symCat = try #require(model.categories.first(where: { $0.kind == .symlinks }))
        #expect(symCat.count == 2)
        #expect(symCat.items.count == 2)
        #expect(symCat.items[0].title == "DemoCache")
        #expect(symCat.items[0].sizeBytes == 8_000_000_000)
        #expect(symCat.items[0].revealURL?.standardizedFileURL.path == DiskEjectionController.standardizedPath(liveDest))
        #expect(symCat.items[0].localEntryURL?.standardizedFileURL.path == DiskEjectionController.standardizedPath(cacheLink.path))
        #expect(symCat.items[1].title == "Code")
        #expect(symCat.items[1].sizeBytes == 3_000_000_000)
        #expect(symCat.items[1].localEntryURL?.standardizedFileURL.path == DiskEjectionController.standardizedPath(codeLink.path))
        #expect(model.totalDataItemsCount == 2)
    }

    @Test("Speed benchmark result formats relative age and Overview tracks search exclusion library while respecting suppression")
    @MainActor
    func benchmarkRelativeAgeAndSearchExclusionDetectionRespectSuppression() async throws {
        let now = Date()
        let justNow = ExternalDriveSpeedBenchmark.Result(
            writeBytesPerSecond: 600_000_000,
            readBytesPerSecond: 700_000_000,
            sampleBytes: 64 * 1024 * 1024,
            measuredAt: now.addingTimeInterval(-15)
        )
        #expect(justNow.formattedRelativeAge(relativeTo: now, locale: Locale(identifier: "zh-Hans")) == "刚刚".localized)

        let hoursAgo = ExternalDriveSpeedBenchmark.Result(
            writeBytesPerSecond: 600_000_000,
            readBytesPerSecond: 700_000_000,
            sampleBytes: 64 * 1024 * 1024,
            measuredAt: now.addingTimeInterval(-7200)
        )
        let ageText = hoursAgo.formattedRelativeAge(relativeTo: now, locale: Locale(identifier: "en"))
        #expect(!ageText.isEmpty)
        #expect(ageText != "刚刚".localized)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewDriveInfo-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] }
        )

        // Online without AppPorts.noindex -> false
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(model.hasSearchExclusionLibrary == false)

        // Create AppPorts.noindex -> true
        let noindexDir = AppSearchExclusionService.library(in: drive)
        try FileManager.default.createDirectory(at: noindexDir, withIntermediateDirectories: true)
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(model.hasSearchExclusionLibrary == true)

        // When suppressed -> nil (never touches external volume)
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil, suppressVolumeAccess: true)
        try await waitForRefresh(model)
        #expect(model.hasSearchExclusionLibrary == nil)
    }

    @Test("Suppressed overview refresh skips sparsebundle bands and Info.plist disk reads")
    @MainActor
    func suppressedOverviewRefreshSkipsSparseImageDiskIO() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewSuppressedSparse-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let bundleURL = drive.appendingPathComponent("AppPortsPool-1.sparsebundle", isDirectory: true)
        let bandsURL = bundleURL.appendingPathComponent("bands", isDirectory: true)
        try FileManager.default.createDirectory(at: bandsURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let gib: Int64 = 1_073_741_824
        let plist: [String: Any] = ["band-size": 67_108_864, "size": 100 * gib]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: bundleURL.appendingPathComponent("Info.plist"))
        try Data(repeating: 0xAB, count: 16_384).write(to: bandsURL.appendingPathComponent("0"))

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let volUUID = UUID().uuidString.uppercased()
        try store.upsert(ContainerMountRecord(
            appName: "Demo.app",
            bundleIdentifier: "com.example.demo",
            dataDirType: "containers",
            mountPointPath: root.appendingPathComponent("Mount").path,
            volumeUUID: volUUID,
            volumeName: "AppPorts-Demo",
            externalRootPath: drive.path,
            backingEngine: .sparseBundle,
            imagePath: bundleURL.path,
            imageHealth: .clean
        ))

        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { _ in false },
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] }
        )

        // Online unsuppressed refresh reads real bands and virtual capacity.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil, suppressVolumeAccess: false)
        try await waitForRefresh(model)
        let onlineImage = try #require(model.categories.first { $0.kind == .sparseImages }?.sparseImages.first)
        #expect(onlineImage.bandsBytes > 0)
        #expect(onlineImage.virtualCapacityBytes == 100 * gib)

        // Suppressed refresh skips sparsebundle disk I/O completely.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil, suppressVolumeAccess: true)
        try await waitForRefresh(model)
        let suppressedImage = try #require(model.categories.first { $0.kind == .sparseImages }?.sparseImages.first)
        #expect(suppressedImage.bandsBytes == 0)
        #expect(suppressedImage.virtualCapacityBytes == nil)
    }

    @Test("Finishing reconnect window preserves registeredDrives and suppressedDriveIDs in follow-up refresh")
    @MainActor
    func reconnectWindowCompletionPreservesRegisteredDrives() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-ReconnectDrives-\(UUID().uuidString)", isDirectory: true)
        let driveA = root.appendingPathComponent("DriveA", isDirectory: true)
        let driveB = root.appendingPathComponent("DriveB", isDirectory: true)
        let mountA = root.appendingPathComponent("MountA", isDirectory: true)
        try FileManager.default.createDirectory(at: driveA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountA, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "AppA.app",
            bundleIdentifier: "com.example.appa",
            dataDirType: "containers",
            mountPointPath: mountA.path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-AppA",
            externalRootPath: driveA.path
        ))

        let registeredA = RegisteredExternalDrive(
            id: "drive-a",
            path: DiskEjectionController.standardizedPath(driveA.path),
            displayName: "DriveA",
            volumeUUID: nil
        )
        let registeredB = RegisteredExternalDrive(
            id: "drive-b",
            path: DiskEjectionController.standardizedPath(driveB.path),
            displayName: "DriveB",
            volumeUUID: nil
        )

        let mounted = MountedPathBox()
        let mountAPath = mountA.standardizedFileURL.path
        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { mounted.contains($0.standardizedFileURL.path) },
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] },
            reconnectGraceDuration: 0.4,
            initialReconnectProbeDuration: 0.2,
            reconnectPostLockGraceDuration: 0.1,
            reconnectMaxDuration: 1.0,
            reconnectPollInterval: 0.03
        )

        // Start reconnect watch while mountA is still unmounted.
        model.beginManualReconnectWatch(for: driveA)
        model.refresh(
            externalDriveURL: driveA,
            externalApps: [],
            legacyImageRecord: nil,
            registeredDrives: [registeredA, registeredB],
            suppressedDriveIDs: [registeredB.id]
        )
        try await waitForRefresh(model)

        // Mount comes back, causing finishReconnectWindow to trigger its follow-up refresh.
        mounted.set([mountAPath])
        for _ in 0..<80 where model.reconnectProgress != nil {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try await waitForRefresh(model)

        #expect(model.reconnectProgress == nil)
        let statusB = try #require(model.driveStatusesByID[registeredB.id])
        #expect(!statusB.isOnline)
    }

    @Test("Cancelling and immediately restarting speed benchmark does not clear active state from stale defer")
    @MainActor
    func cancelAndImmediateRestartSpeedBenchmarkKeepsActiveState() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-BenchmarkGen-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let defaultsSuite = "AppPorts.BenchmarkGen.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let model = OverviewDashboardModel(
            store: store,
            defaults: defaults,
            agentReadyProvider: { true },
            liveAPFSVolumeDiscoverer: { _ in [] }
        )

        // Start a benchmark, immediately cancel, and immediately restart.
        model.runSpeedBenchmark(at: drive, sampleBytes: 8 * 1024 * 1024)
        #expect(model.isBenchmarking)
        model.cancelBenchmark()
        #expect(!model.isBenchmarking)
        model.runSpeedBenchmark(at: drive, sampleBytes: 2 * 1024 * 1024)
        #expect(model.isBenchmarking)

        // Wait for the restarted benchmark to finish cleanly and persist its result.
        for _ in 0..<200 where model.isBenchmarking {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(!model.isBenchmarking)
        #expect(model.benchmarkResultsByTarget[drive.standardizedFileURL.path] != nil)
        #expect(model.errorMessage == nil)
    }

    @Test("Multi-drive Overview retains symlink-restore transfers and flags other-drive attention")
    @MainActor
    func multiDriveScopingIncludesSymlinkRestoreTransfersAndOtherDriveAttention() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-MultiDriveSymlinkRestore-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let driveA = root.appendingPathComponent("DriveA", isDirectory: true)
        let driveB = root.appendingPathComponent("DriveB", isDirectory: true)
        let localDir = root.appendingPathComponent("Home/Library/Application Support/MyApp", isDirectory: true)
        let retainedBackupOnA = driveA.appendingPathComponent("Application Support/MyApp", isDirectory: true)
        try FileManager.default.createDirectory(at: driveA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: retainedBackupOnA, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let localID = try DataPathIdentity.capture(localDir)
        let backupID = try DataPathIdentity.capture(retainedBackupOnA)
        let restoreID = UUID()
        var transfer = DataTransferRecord(
            operationID: restoreID,
            mode: .symlink,
            direction: .restore,
            appName: "MyApp",
            bundleIdentifier: "com.example.myapp",
            dataDirType: DataDirType.applicationSupport.rawValue,
            originalPath: localDir.path,
            activePath: localDir.path,
            destinationPath: localDir.path,
            backupPath: retainedBackupOnA.path,
            stagingPath: root.appendingPathComponent("stage-\(restoreID.uuidString)").path,
            sourceIdentity: backupID
        )
        try store.beginTransfer(transfer)
        transfer.phase = .copying
        try store.updateTransfer(transfer)
        transfer.baseline = Data([0x01])
        transfer.destinationIdentity = localID
        transfer.backupIdentity = backupID
        transfer.phase = .verified
        try store.updateTransfer(transfer)
        transfer.phase = .switching
        try store.updateTransfer(transfer)
        try store.finalizeTransfer(operationID: restoreID, baseline: Data([0x01]))

        let regA = RegisteredExternalDrive(
            id: "path:\(driveA.path)",
            path: driveA.path,
            displayName: "DriveA",
            volumeUUID: nil
        )
        let regB = RegisteredExternalDrive(
            id: "path:\(driveB.path)",
            path: driveB.path,
            displayName: "DriveB",
            volumeUUID: nil
        )
        let model = OverviewDashboardModel(store: store, isMountPoint: { _ in false }, agentReadyProvider: { true })

        // 1. Selecting DriveA surfaces the symlink restore's retained copy in pendingLedger.
        model.refresh(externalDriveURL: driveA, externalApps: [], legacyImageRecord: nil, registeredDrives: [regA, regB])
        try await waitForRefresh(model)
        #expect(model.attentionItems.contains(where: { $0.kind == .pendingLedger }))

        // 2. Selecting DriveB flags DriveA in `otherDriveAttentionIDs` and does not show DriveA's transfer on DriveB.
        model.refresh(externalDriveURL: driveB, externalApps: [], legacyImageRecord: nil, registeredDrives: [regA, regB])
        try await waitForRefresh(model)
        #expect(model.otherDriveAttentionIDs.contains(regA.id))
        #expect(!model.attentionItems.contains(where: { $0.kind == .pendingLedger }))

        // 3. Marking the symlink restore as `.keep` surfaces it under DriveA's `.retainedBackups` category (not DriveB).
        let currentTransfer = try #require(try store.transfer(operationID: restoreID))
        try store.setCleanupDisposition(.keep, expected: currentTransfer)
        model.refresh(externalDriveURL: driveA, externalApps: [], legacyImageRecord: nil, registeredDrives: [regA, regB])
        try await waitForRefresh(model)
        #expect(model.categories.contains(where: { $0.kind == .retainedBackups }))
        model.refresh(externalDriveURL: driveB, externalApps: [], legacyImageRecord: nil, registeredDrives: [regA, regB])
        try await waitForRefresh(model)
        #expect(!model.categories.contains(where: { $0.kind == .retainedBackups }))
    }

    @Test("finishReconnectWindow cancels orphaned polling task and yieldForEjection suppresses benchmark I/O errors")
    @MainActor
    func finishReconnectCancelsPollingAndYieldSuppressesBenchmarkError() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-YieldReconnect-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let mountA = root.appendingPathComponent("MountA", isDirectory: true)
        let mountB = root.appendingPathComponent("MountB", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let uuidA = UUID().uuidString.uppercased()
        let uuidB = UUID().uuidString.uppercased()
        try store.upsert(ContainerMountRecord(
            appName: "AppA", bundleIdentifier: "com.example.a", dataDirType: "containers",
            mountPointPath: mountA.path, volumeUUID: uuidA, volumeName: "VolA", externalRootPath: drive.path
        ))
        try store.upsert(ContainerMountRecord(
            appName: "AppB", bundleIdentifier: "com.example.b", dataDirType: "containers",
            mountPointPath: mountB.path, volumeUUID: uuidB, volumeName: "VolB", externalRootPath: drive.path
        ))
        try store.setRemountIntervention(volumeUUID: uuidB, reason: "Needs password")

        let mounted = MountedPathBox()
        let model = OverviewDashboardModel(
            store: store,
            isMountPoint: { mounted.contains($0.standardizedFileURL.path) },
            agentReadyProvider: { true },
            reconnectGraceDuration: 0.4,
            reconnectPollInterval: 0.05
        )
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)

        // Manual reconnect watch excludes intervention-blocked uuidB, tracking only uuidA.
        model.beginManualReconnectWatch(for: drive)
        #expect(model.reconnectProgress?.totalCount == 1)

        // Once uuidA mounts, refresh triggers finishReconnectWindow and cancels the sleeping poll task.
        mounted.set([mountA.standardizedFileURL.path])
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(model.reconnectProgress == nil)
        #expect(model.reconnectNotice?.isPartial == false)

        // Waiting past multiple poll intervals must never resurrect reconnectProgress or overwrite the success notice.
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(model.reconnectProgress == nil)
        #expect(model.reconnectNotice?.isPartial == false)

        // Yielding for ejection while a benchmark fails with non-CancellationError never surfaces an error alert.
        let missingDrive = root.appendingPathComponent("MissingDrive", isDirectory: true)
        let failingModel = OverviewDashboardModel(store: store, agentReadyProvider: { true })
        failingModel.runSpeedBenchmark(at: missingDrive, sampleBytes: 2 * 1024 * 1024)
        #expect(failingModel.isBenchmarking)
        failingModel.yieldForEjection()
        #expect(!failingModel.isBenchmarking)
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(failingModel.errorMessage == nil)
    }

    @Test("Overview aggregates update guardian attention items and scopes multi-drive indicators")
    @MainActor
    func overviewAggregatesUpdateRecoveryAttentionAndScopesMultiDrive() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewUpdateAttn-\(UUID().uuidString)", isDirectory: true)
        let driveA = root.appendingPathComponent("DriveA", isDirectory: true)
        let driveB = root.appendingPathComponent("DriveB", isDirectory: true)
        try FileManager.default.createDirectory(at: driveA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let regA = RegisteredExternalDrive(id: "drive-a", path: driveA.path, displayName: "Drive A")
        let regB = RegisteredExternalDrive(id: "drive-b", path: driveB.path, displayName: "Drive B")

        let attnA = ShipItUpdateRecovery.AttentionSummary(
            id: "key-a",
            observedKey: "key-a",
            appName: "Alpha.app",
            externalPath: driveA.appendingPathComponent("Alpha.app").path,
            volumeUUID: nil,
            message: "接手失败：权限不足",
            isPendingRollback: false
        )
        let attnB = ShipItUpdateRecovery.AttentionSummary(
            id: "key-b",
            observedKey: "key-b",
            appName: "Beta.app",
            externalPath: driveB.appendingPathComponent("Beta.app").path,
            volumeUUID: nil,
            message: "回退尚未完成，可重试回退更新。",
            isPendingRollback: true
        )

        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            updateRecoveryAttentionProvider: { [attnA, attnB] }
        )
        model.refresh(
            externalDriveURL: driveA,
            externalApps: [],
            legacyImageRecord: nil,
            registeredDrives: [regA, regB]
        )
        try await waitForRefresh(model)

        let attention = model.attentionItems.first { $0.kind == .updateRecoveryAttention }
        #expect(attention != nil)
        #expect(attention?.action == .openUpdateRecoveryTask("key-a"))
        #expect(attention?.title.contains("Alpha") == true)
        #expect(model.otherDriveAttentionIDs.contains("drive-b"))

        // Multiple attention items on the same drive route to Tasks tab (.openUpdateRecoveryTask(nil)).
        let attnA2 = ShipItUpdateRecovery.AttentionSummary(
            id: "key-a2",
            observedKey: "key-a2",
            appName: "Gamma.app",
            externalPath: driveA.appendingPathComponent("Gamma.app").path,
            volumeUUID: nil,
            message: "需要处理",
            isPendingRollback: false
        )
        let multiModel = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            updateRecoveryAttentionProvider: { [attnA, attnA2] }
        )
        multiModel.refresh(externalDriveURL: driveA, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(multiModel)
        let multiAttention = multiModel.attentionItems.first { $0.kind == .updateRecoveryAttention }
        #expect(multiAttention?.action == .openUpdateRecoveryTask(nil))
    }

    @Test("Overview surfaces ShipIt retained backups online with async sizes and skips provider offline or while yielding")
    @MainActor
    func overviewSurfacesUpdateBackupsOnlineAndStaysOfflineSafe() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewBackups-\(UUID().uuidString)", isDirectory: true)
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let backupURL = drive.appendingPathComponent(".appports-shipit-backup-test.app")
        try FileManager.default.createDirectory(at: backupURL, withIntermediateDirectories: true)
        let backupIdentity = try DataPathIdentity.capture(backupURL)
        let backup = ShipItUpdateRecovery.RetainedBackup(
            id: "receipt-1",
            receiptKey: "receipt-1",
            appName: "DeepSeek.app",
            bundleIdentifier: "com.deepseek.dsh",
            version: "0.2.1",
            backupURL: backupURL,
            targetBundleURL: drive.appendingPathComponent("DeepSeek.app"),
            volumeUUID: nil,
            backupIdentity: backupIdentity
        )

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let probeCount = LockedBox(0)
        let normalizedBackupPath = DiskEjectionController.standardizedPath(backupURL.path)
        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            updateRetainedBackupsProvider: {
                probeCount.set(probeCount.value + 1)
                return [backup]
            },
            directorySizeMapProvider: { paths in
                var map: [String: Int64] = [:]
                for p in paths where DiskEjectionController.standardizedPath(p) == normalizedBackupPath {
                    map[normalizedBackupPath] = 524_288_000
                }
                return map
            }
        )

        // 1. Suppressed (ejection yield) must never call backup provider or expose the category.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil, suppressVolumeAccess: true)
        try await waitForRefresh(model)
        #expect(probeCount.value == 0)
        #expect(!model.categories.contains { $0.kind == .updateBackups })

        // 2. Offline drive must never call backup provider.
        let offlineDrive = root.appendingPathComponent("OfflineDrive", isDirectory: true)
        model.refresh(externalDriveURL: offlineDrive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        #expect(probeCount.value == 0)
        #expect(!model.categories.contains { $0.kind == .updateBackups })

        // 3. Online non-suppressed drive shows .updateBackups with measured sizes.
        model.refresh(externalDriveURL: drive, externalApps: [], legacyImageRecord: nil)
        try await waitForRefresh(model)
        for _ in 0..<40 {
            if model.categories.first(where: { $0.kind == .updateBackups })?.sizeText != nil { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(probeCount.value == 1)
        let category = try #require(model.categories.first { $0.kind == .updateBackups })
        #expect(category.retainedUpdateBackupKeys == ["receipt-1"])
        #expect(category.sizeText != nil)
        #expect(category.items.first?.sizeBytes == 524_288_000)
        #expect(category.items.first?.updateBackupReceiptKey == "receipt-1")
    }

    @Test("Overview aggregates pending move-out apps from guardian notices and live local scan with multi-drive scoping")
    @MainActor
    func overviewAggregatesPendingMoveOutAppsAndScopesMultiDrive() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPorts-OverviewMoveOut-\(UUID().uuidString)", isDirectory: true)
        let driveA = root.appendingPathComponent("DriveA", isDirectory: true)
        let driveB = root.appendingPathComponent("DriveB", isDirectory: true)
        let localDir = root.appendingPathComponent("Applications", isDirectory: true)
        let localAlpha = localDir.appendingPathComponent("Alpha.app", isDirectory: true)
        let localBeta = localDir.appendingPathComponent("Beta.app", isDirectory: true)
        try FileManager.default.createDirectory(at: driveA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localAlpha, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localBeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let regA = RegisteredExternalDrive(id: "drive-a", path: driveA.path, displayName: "Drive A")
        let regB = RegisteredExternalDrive(id: "drive-b", path: driveB.path, displayName: "Drive B")

        let noticeA = UpdateGuardianMaintenance.PendingLocalReplacement(
            appName: "Alpha.app",
            bundleIdentifier: "com.example.alpha",
            localPath: localAlpha.path,
            externalPath: driveA.appendingPathComponent("Alpha.app").path,
            volumeUUID: nil,
            localVersion: "2.0",
            externalVersion: "1.0",
            localIdentity: try DataPathIdentity.capture(localAlpha),
            notifiedVersion: "2.0"
        )
        let noticeB = UpdateGuardianMaintenance.PendingLocalReplacement(
            appName: "Beta.app",
            bundleIdentifier: "com.example.beta",
            localPath: localBeta.path,
            externalPath: driveB.appendingPathComponent("Beta.app").path,
            volumeUUID: nil,
            localVersion: "3.0",
            externalVersion: "2.0",
            localIdentity: try DataPathIdentity.capture(localBeta),
            notifiedVersion: "3.0"
        )

        // Live local scan also flags Alpha.app as 待迁出 -> must deduplicate to 1 item for Drive A, and mark Drive B in otherDriveAttentionIDs.
        let duplicateLiveApp = AppItem(name: "Alpha.app", path: localAlpha, status: AppStatus.pendingMoveOut)
        let model = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            pendingLocalReplacementsProvider: { [noticeA, noticeB] }
        )
        model.refresh(
            externalDriveURL: driveA,
            localApps: [duplicateLiveApp],
            externalApps: [],
            legacyImageRecord: nil,
            registeredDrives: [regA, regB]
        )
        try await waitForRefresh(model)

        let singleCard = try #require(model.attentionItems.first { $0.kind == .pendingMoveOutApps })
        #expect(singleCard.action == .openApps)
        #expect(singleCard.title.contains("Alpha"))
        #expect(model.otherDriveAttentionIDs.contains("drive-b"))

        // Single-drive mode with 2 pending move-out items produces the multi-app summary card.
        let localGamma = localDir.appendingPathComponent("Gamma.app", isDirectory: true)
        try FileManager.default.createDirectory(at: localGamma, withIntermediateDirectories: true)
        let liveGamma = AppItem(name: "Gamma.app", path: localGamma, status: AppStatus.pendingMoveOut)
        let multiModel = OverviewDashboardModel(
            store: store,
            agentReadyProvider: { true },
            pendingLocalReplacementsProvider: { [noticeA] }
        )
        multiModel.refresh(
            externalDriveURL: driveA,
            localApps: [duplicateLiveApp, liveGamma],
            externalApps: [],
            legacyImageRecord: nil
        )
        try await waitForRefresh(multiModel)

        let multiCard = try #require(multiModel.attentionItems.first { $0.kind == .pendingMoveOutApps })
        #expect(multiCard.action == .openApps)
        #expect(multiCard.title.contains("2"))
        #expect(multiCard.detail.contains("Alpha"))
        #expect(multiCard.detail.contains("Gamma"))
    }

    @MainActor
    private func waitForRefresh(_ model: OverviewDashboardModel) async throws {
        for _ in 0..<400 where model.isRefreshing {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value
    init(_ value: Value) { self.storage = value }
    var value: Value { lock.withLock { storage } }
    func set(_ newValue: Value) { lock.withLock { storage = newValue } }
    func append<Element>(_ element: Element) where Value == [Element] {
        lock.withLock { storage.append(element) }
    }
}

private final class MountedPathBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Set<String> = []

    func contains(_ path: String) -> Bool {
        lock.withLock { storage.contains(path) }
    }

    func set(_ paths: Set<String>) {
        lock.withLock { storage = paths }
    }
}

private struct StubAttachRunner: ShellCommandRunning {
    let imageURL: URL
    let volumeUUID: String

    func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
        if executable == "/usr/bin/hdiutil", arguments == ["info", "-plist"] {
            let plist: [String: Any] = ["images": []]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
        }
        if executable == "/usr/bin/hdiutil", arguments.first == "attach" {
            let resolvedPath = imageURL.resolvingSymlinksInPath().standardizedFileURL.path
            let passedPath = arguments.dropFirst().first.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }
            #expect(passedPath == resolvedPath)
            let plist: [String: Any] = [
                "system-entities": [
                    ["dev-entry": "/dev/disk98", "content-hint": "GUID_partition_scheme"],
                    ["dev-entry": "/dev/disk98s1", "content-hint": "Apple_APFS"],
                    ["dev-entry": "/dev/disk99s1", "content-hint": "41504653-0000-11AA-AA11-00306543ECAC", "volume-kind": "apfs"]
                ]
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
        }
        if executable == "/usr/sbin/diskutil", arguments.prefix(2) == ["info", "-plist"] {
            let plist: [String: Any] = [
                "DeviceIdentifier": "disk99s1",
                "VolumeUUID": volumeUUID,
                "FilesystemType": "apfs",
                "APFSContainerReference": "disk99"
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
        }
        return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data("unexpected".utf8), timedOut: false)
    }
}

private struct RecordingLsofRunner: ShellCommandRunning {
    let recordedArgs: LockedBox<[[String]]>

    func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
        if executable == "/usr/sbin/lsof" {
            recordedArgs.append(arguments)
        }
        return ShellCommandResult(status: 0, standardOutput: Data(), standardError: Data(), timedOut: false)
    }
}
