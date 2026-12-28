import AppKit
import Foundation
import UserNotifications

extension Notification.Name {
    static let appPortsOpenOverviewForDrive = Notification.Name("AppPorts.openOverviewForDrive")
}

/// Delivery abstraction for reconnect-to-launch notifications so unit tests
/// never touch `UNUserNotificationCenter`.
protocol OfflineLaunchReconnectDelivering: Sendable {
    func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus
    func deliver(_ payload: OfflineLaunchReconnectMonitor.Payload) async throws
}

/// Observes disk reconnection within the 60-second window after an offline Stub Portal
/// launch failed, and sends a single clickable notification to open the app via its portal.
/// Works in both the running GUI app and the headless `--mount-agent` pass.
final class OfflineLaunchReconnectMonitor: @unchecked Sendable {
    static let shared = OfflineLaunchReconnectMonitor()
    static let notificationKind = "offline-launch-reconnect"
    static let portalPathUserInfoKey = "portalPath"
    static let bundleIdentifierUserInfoKey = "bundleIdentifier"

    struct Payload: Equatable, Sendable {
        let identifier: String
        let portalPath: String
        let bundleIdentifier: String
        let title: String
        let body: String
    }

    enum EvaluationAction: Equatable, Sendable {
        case notify(OfflineLaunchRecord, Payload)
        case consumeRunning(OfflineLaunchRecord)
        case skipInvalidPortal(OfflineLaunchRecord)
        case waitOffline(OfflineLaunchRecord)
    }

    private let store: OfflineLaunchStore
    private let deliverer: any OfflineLaunchReconnectDelivering
    private let lock = NSLock()
    private var mountObserver: NSObjectProtocol?
    private var pendingCheckTask: Task<Void, Never>?

    init(
        store: OfflineLaunchStore = .shared,
        deliverer: (any OfflineLaunchReconnectDelivering)? = nil
    ) {
        self.store = store
        self.deliverer = deliverer ?? SystemOfflineLaunchReconnectDeliverer()
    }

    deinit {
        stop()
    }

    /// Starts observing `NSWorkspace.didMountNotification` in the main app process.
    func start() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        lock.lock()
        defer { lock.unlock() }
        guard mountObserver == nil else { return }
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            guard !GitHubUpdatePackage.isUpdateStagingMount(volumeURL) else { return }
            self?.scheduleCheck(delayNanoseconds: 800_000_000)
        }
    }

    func stop() {
        lock.lock()
        let observer = mountObserver
        mountObserver = nil
        let task = pendingCheckTask
        pendingCheckTask = nil
        lock.unlock()
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        task?.cancel()
    }

    private func scheduleCheck(delayNanoseconds: UInt64) {
        lock.lock()
        pendingCheckTask?.cancel()
        pendingCheckTask = Task.detached(priority: .utility) { [weak self] in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled else { return }
            await self?.checkAndNotify()
        }
        lock.unlock()
    }

    static func makePayload(for record: OfflineLaunchRecord) -> Payload {
        let title: String
        if record.driveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = "外置存储已连接".localized
        } else {
            title = String(format: "「%@」已连接".localized, record.driveName)
        }
        let body = String(format: "点击立即打开「%@」".localized, record.appName)
        return Payload(
            identifier: "appports-offline-reconnect-\(record.bundleIdentifier)",
            portalPath: record.portalPath,
            bundleIdentifier: record.bundleIdentifier,
            title: title,
            body: body
        )
    }

    static func verifyPortal(
        at portalPath: String,
        expectedBundleIdentifier: String,
        expectedRealAppPath: String? = nil
    ) -> String? {
        guard portalPath.hasPrefix("/"), !expectedBundleIdentifier.isEmpty else { return nil }
        let portalURL = URL(fileURLWithPath: portalPath)
        let contentsURL = portalURL.appendingPathComponent("Contents", isDirectory: true)
        let infoURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: infoURL),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleExecutable"] as? String == "launcher",
              info["AppPortsTargetBundleIdentifier"] as? String == expectedBundleIdentifier,
              info["CFBundleIdentifier"] as? String == expectedBundleIdentifier + ".appports.stub" else {
            return nil
        }
        let pathFileURL = contentsURL.appendingPathComponent("Resources/real_app_path.txt", isDirectory: false)
        guard let rawTarget = try? String(contentsOf: pathFileURL, encoding: .utf8) else { return nil }
        let targetPath = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard targetPath.hasPrefix("/") else { return nil }
        if let expectedRealAppPath,
           URL(fileURLWithPath: targetPath).standardizedFileURL.path != URL(fileURLWithPath: expectedRealAppPath).standardizedFileURL.path {
            return nil
        }
        return targetPath
    }

    static func evaluatePendingRecords(
        _ records: [OfflineLaunchRecord],
        realAppExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        realAppVolumeUUID: (String) -> String? = { path in
            try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        },
        verifyPortalTarget: (String, String, String) -> Bool = { portalPath, bundleID, realAppPath in
            verifyPortal(at: portalPath, expectedBundleIdentifier: bundleID, expectedRealAppPath: realAppPath) != nil
        },
        isAppRunning: (String, String) -> Bool = { bundleID, realAppPath in
            let running = NSWorkspace.shared.runningApplications.map {
                AppRunningState.RunningApplication(bundleURL: $0.bundleURL, bundleIdentifier: $0.bundleIdentifier)
            }
            if running.contains(where: { $0.bundleIdentifier == bundleID }) { return true }
            return AppRunningState.isRunning(appURL: URL(fileURLWithPath: realAppPath), applications: running)
        }
    ) -> [EvaluationAction] {
        records.map { record in
            guard realAppExists(record.realAppPath) else {
                return .waitOffline(record)
            }
            if let expectedUUID = record.volumeUUID, !expectedUUID.isEmpty,
               let actualUUID = realAppVolumeUUID(record.realAppPath),
               actualUUID.caseInsensitiveCompare(expectedUUID) != .orderedSame {
                return .waitOffline(record)
            }
            guard verifyPortalTarget(record.portalPath, record.bundleIdentifier, record.realAppPath) else {
                return .skipInvalidPortal(record)
            }
            if isAppRunning(record.bundleIdentifier, record.realAppPath) {
                return .consumeRunning(record)
            }
            return .notify(record, makePayload(for: record))
        }
    }

    @discardableResult
    func checkAndNotify(
        now: Date = Date(),
        realAppExists: ((String) -> Bool)? = nil,
        realAppVolumeUUID: ((String) -> String?)? = nil,
        verifyPortalTarget: ((String, String, String) -> Bool)? = nil,
        isAppRunning: ((String, String) -> Bool)? = nil
    ) async -> [Payload] {
        let pending = store.loadValid(now: now)
        guard !pending.isEmpty else { return [] }

        let actions = Self.evaluatePendingRecords(
            pending,
            realAppExists: realAppExists ?? { FileManager.default.fileExists(atPath: $0) },
            realAppVolumeUUID: realAppVolumeUUID ?? { path in
                try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            },
            verifyPortalTarget: verifyPortalTarget ?? { portalPath, bundleID, realAppPath in
                Self.verifyPortal(at: portalPath, expectedBundleIdentifier: bundleID, expectedRealAppPath: realAppPath) != nil
            },
            isAppRunning: isAppRunning ?? { bundleID, realAppPath in
                let running = NSWorkspace.shared.runningApplications.map {
                    AppRunningState.RunningApplication(bundleURL: $0.bundleURL, bundleIdentifier: $0.bundleIdentifier)
                }
                if running.contains(where: { $0.bundleIdentifier == bundleID }) { return true }
                return AppRunningState.isRunning(appURL: URL(fileURLWithPath: realAppPath), applications: running)
            }
        )

        var toConsume = Set<String>()
        var toDeliver: [Payload] = []
        for action in actions {
            switch action {
            case .notify(let record, let payload):
                toConsume.insert(record.portalPath)
                toDeliver.append(payload)
            case .consumeRunning(let record), .skipInvalidPortal(let record):
                toConsume.insert(record.portalPath)
            case .waitOffline:
                break
            }
        }
        if !toConsume.isEmpty {
            store.consume(portalPaths: toConsume, now: now)
        }
        guard !toDeliver.isEmpty else { return [] }

        // Reuse existing system notification permission without popping an unexpected prompt on plug-in.
        guard await deliverer.authorizationStatus() == .authorized else {
            return []
        }

        var delivered: [Payload] = []
        for payload in toDeliver {
            if await deliverBounded(payload) {
                delivered.append(payload)
            }
        }
        return delivered
    }

    /// Safely handles notification clicks by re-verifying the portal before launching.
    @MainActor
    @discardableResult
    static func handleNotificationClick(
        portalPath: String?,
        bundleIdentifier: String?,
        verify: (String, String) -> String? = { verifyPortal(at: $0, expectedBundleIdentifier: $1) },
        realAppExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        openPortal: (URL) -> Void = { portalURL in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: portalURL, configuration: config) { _, error in
                if let error {
                    AppLogger.shared.logError("断盘重连通知启动应用失败", error: error,
                                              relatedURLs: [("portal", portalURL)])
                }
            }
        },
        openAppPortsFallback: (() -> Void)? = nil
    ) -> Bool {
        guard let portalPath, let bundleIdentifier,
              let targetPath = verify(portalPath, bundleIdentifier) else {
            AppLogger.shared.log("断盘重连通知被拒绝：入口校验未通过", level: "WARN")
            return false
        }
        guard realAppExists(targetPath) else {
            if let openAppPortsFallback {
                openAppPortsFallback()
            } else {
                NSApp.activate(ignoringOtherApps: true)
                AppDelegate.bringMainWindowToFront()
            }
            return false
        }
        openPortal(URL(fileURLWithPath: portalPath))
        return true
    }

    private func deliverBounded(_ payload: Payload, timeoutNanoseconds: UInt64 = 3_000_000_000) async -> Bool {
        let deliverer = self.deliverer
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    try await deliverer.deliver(payload)
                    return true
                } catch {
                    AppLogger.shared.logError("发送断盘重连系统通知失败", error: error,
                                              context: [("bundle_id", payload.bundleIdentifier)])
                    return false
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }
}

private struct SystemOfflineLaunchReconnectDeliverer: OfflineLaunchReconnectDelivering {
    private static var canUseUserNotifications: Bool {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return false
        }
        return Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus {
        guard Self.canUseUserNotifications else { return .unavailable }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    func deliver(_ payload: OfflineLaunchReconnectMonitor.Payload) async throws {
        guard Self.canUseUserNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        content.userInfo = [
            "kind": OfflineLaunchReconnectMonitor.notificationKind,
            OfflineLaunchReconnectMonitor.portalPathUserInfoKey: payload.portalPath,
            OfflineLaunchReconnectMonitor.bundleIdentifierUserInfoKey: payload.bundleIdentifier
        ]
        let request = UNNotificationRequest(identifier: payload.identifier, content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }
}

/// Holds a cold-start or distributed-notification request from an offline portal's
///「打开 AppPorts」button until `ContentView` is mounted and ready to switch tabs/drives.
@MainActor
final class PendingOfflineDriveFocusStore {
    static let shared = PendingOfflineDriveFocusStore()
    private(set) var pendingRecord: OfflineLaunchRecord?

    func enqueue(_ record: OfflineLaunchRecord) {
        pendingRecord = record
    }

    func consume() -> OfflineLaunchRecord? {
        let current = pendingRecord
        pendingRecord = nil
        return current
    }
}
