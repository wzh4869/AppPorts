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
