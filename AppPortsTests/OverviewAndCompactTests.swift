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
            agentReadyProvider: { false }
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
