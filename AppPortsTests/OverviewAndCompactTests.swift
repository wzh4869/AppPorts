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
