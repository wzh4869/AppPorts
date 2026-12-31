import Foundation
import XCTest
@testable import AppPorts

final class OfflineLaunchReconnectTests: XCTestCase {
    private actor FakeDeliverer: OfflineLaunchReconnectDelivering {
        var status: MigrationNotificationService.AuthorizationStatus
        var delivered: [OfflineLaunchReconnectMonitor.Payload] = []

        init(status: MigrationNotificationService.AuthorizationStatus = .authorized) {
            self.status = status
        }

        func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus { status }
        func deliver(_ payload: OfflineLaunchReconnectMonitor.Payload) async throws {
            delivered.append(payload)
        }
        func allDelivered() -> [OfflineLaunchReconnectMonitor.Payload] { delivered }
    }

    func testFallbackDriveNameParsesVolumesPath() {
        XCTAssertEqual(OfflineLaunchStore.fallbackDriveName(fromRealAppPath: "/Volumes/Samsung T7/Apps/Foo.app"), "Samsung T7")
        XCTAssertNil(OfflineLaunchStore.fallbackDriveName(fromRealAppPath: "/Applications/Foo.app"))
        XCTAssertNil(OfflineLaunchStore.fallbackDriveName(fromRealAppPath: "/Volumes"))
    }

    func testStoreDeduplicatesExpiresAtSixtySecondsAndConsumesOpenRequest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineLaunchStore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OfflineLaunchStore(fileURL: dir.appendingPathComponent("pending.json"))
        let base = Date(timeIntervalSince1970: 1_800_000_000)

        let first = OfflineLaunchRecord(
            portalPath: "/Applications/Demo.app",
            realAppPath: "/Volumes/T7/Apps/Demo.app",
            appName: "Demo",
            bundleIdentifier: "org.example.demo",
            driveName: "T7",
            volumeUUID: "UUID-1",
            storageKind: .externalDisk,
            failedAt: base,
            openAppPortsRequested: false
        )
        store.record(first, now: base)

        let updated = OfflineLaunchRecord(
            portalPath: first.portalPath,
            realAppPath: first.realAppPath,
            appName: first.appName,
            bundleIdentifier: first.bundleIdentifier,
            driveName: first.driveName,
            volumeUUID: first.volumeUUID,
            storageKind: first.storageKind,
            failedAt: base.addingTimeInterval(10),
            openAppPortsRequested: true
        )
        store.record(updated, now: base.addingTimeInterval(10))

        let validAt50 = store.loadValid(now: base.addingTimeInterval(50))
        XCTAssertEqual(validAt50.count, 1)
        XCTAssertTrue(validAt50[0].openAppPortsRequested)

        let opened = store.consumeLatestOpenRequest(now: base.addingTimeInterval(25))
        XCTAssertEqual(opened?.bundleIdentifier, "org.example.demo")
        XCTAssertNil(store.consumeLatestOpenRequest(now: base.addingTimeInterval(26)))

        // Still valid for reconnect within 60s of updated.failedAt (t=10 -> expires at t=70).
        XCTAssertEqual(store.loadValid(now: base.addingTimeInterval(70)).count, 1)
        XCTAssertTrue(store.loadValid(now: base.addingTimeInterval(71)).isEmpty)
    }

    func testMonitorDeliversOnceSkipsRunningAndRejectsForgedPortal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineMonitor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let portalURL = root.appendingPathComponent("Demo.app")
        let targetPath = "/Volumes/T7/Apps/Demo.app"
        try writeValidPortal(at: portalURL, bundleID: "org.example.demo", realAppPath: targetPath)

        let store = OfflineLaunchStore(fileURL: root.appendingPathComponent("pending.json"))
        let deliverer = FakeDeliverer(status: .authorized)
        let monitor = OfflineLaunchReconnectMonitor(store: store, deliverer: deliverer)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let record = OfflineLaunchRecord(
            portalPath: portalURL.path,
            realAppPath: targetPath,
            appName: "Demo",
            bundleIdentifier: "org.example.demo",
            driveName: "T7",
            volumeUUID: "VOL-1",
            storageKind: .externalDisk,
            failedAt: now
        )
        store.record(record, now: now)

        // First pass: target comes online -> delivers and consumes.
        let delivered = await monitor.checkAndNotify(
            now: now.addingTimeInterval(15),
            realAppExists: { $0 == targetPath },
            realAppVolumeUUID: { _ in "VOL-1" },
            isAppRunning: { _, _ in false }
        )
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered[0].portalPath, portalURL.path)

        // Second pass: already consumed -> no duplicate notification.
        let second = await monitor.checkAndNotify(
            now: now.addingTimeInterval(20),
            realAppExists: { $0 == targetPath },
            realAppVolumeUUID: { _ in "VOL-1" },
            isAppRunning: { _, _ in false }
        )
        XCTAssertTrue(second.isEmpty)

        // Running app -> consumed silently without notifying.
        store.record(record, now: now)
        let runningPass = await monitor.checkAndNotify(
            now: now.addingTimeInterval(15),
            realAppExists: { $0 == targetPath },
            realAppVolumeUUID: { _ in "VOL-1" },
            isAppRunning: { _, _ in true }
        )
        XCTAssertTrue(runningPass.isEmpty)
        XCTAssertTrue(store.loadValid(now: now.addingTimeInterval(16)).isEmpty)

        // Forged portal path -> rejected and consumed without notifying.
        let forged = OfflineLaunchRecord(
            portalPath: root.appendingPathComponent("Forged.app").path,
            realAppPath: targetPath,
            appName: "Forged",
            bundleIdentifier: "org.example.forged",
            driveName: "T7",
            volumeUUID: "VOL-1",
            storageKind: .externalDisk,
            failedAt: now
        )
        store.record(forged, now: now)
        let forgedPass = await monitor.checkAndNotify(
            now: now.addingTimeInterval(15),
            realAppExists: { $0 == targetPath },
            realAppVolumeUUID: { _ in "VOL-1" },
            isAppRunning: { _, _ in false }
        )
        XCTAssertTrue(forgedPass.isEmpty)
        XCTAssertTrue(store.loadValid(now: now.addingTimeInterval(16)).isEmpty)
    }

    @MainActor
    func testNotificationClickValidatesPortalAndLaunchesOnlyValidTarget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineClick-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let portalURL = root.appendingPathComponent("Demo.app")
        let targetPath = "/Volumes/T7/Apps/Demo.app"
        try writeValidPortal(at: portalURL, bundleID: "org.example.demo", realAppPath: targetPath)

        var openedURLs: [URL] = []
        let ok = OfflineLaunchReconnectMonitor.handleNotificationClick(
            portalPath: portalURL.path,
            bundleIdentifier: "org.example.demo",
            realAppExists: { $0 == targetPath },
            openPortal: { openedURLs.append($0) },
            openAppPortsFallback: { XCTFail("Should not fall back when target is online") }
        )
        XCTAssertTrue(ok)
        XCTAssertEqual(openedURLs.map(\.path), [portalURL.path])

        let rejected = OfflineLaunchReconnectMonitor.handleNotificationClick(
            portalPath: portalURL.path,
            bundleIdentifier: "org.example.wrong",
            realAppExists: { _ in true },
            openPortal: { _ in XCTFail("Forged bundle ID must not launch") },
            openAppPortsFallback: {}
        )
        XCTAssertFalse(rejected)
    }

    private func writeValidPortal(at portalURL: URL, bundleID: String, realAppPath: String) throws {
        let contents = portalURL.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleExecutable": "launcher",
            "AppPortsTargetBundleIdentifier": bundleID,
            "CFBundleIdentifier": bundleID + ".appports.stub"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        try realAppPath.write(to: resources.appendingPathComponent("real_app_path.txt"), atomically: true, encoding: .utf8)
    }
}
