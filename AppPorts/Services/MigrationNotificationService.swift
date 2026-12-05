import AppKit
import Combine
import Foundation
import UserNotifications

/// 通知底层投递抽象，便于单元测试验证规则而不触碰系统通知中心。
protocol MigrationNotificationDelivering: Sendable {
    func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus
    func requestAuthorization() async -> Bool
    func deliver(_ payload: MigrationNotificationService.Payload) async throws
}

/// 统一负责迁移任务完成与异常的 macOS 系统通知发送、授权查询与点击跳转。
@MainActor
final class MigrationNotificationService: NSObject, ObservableObject {
    static let shared = MigrationNotificationService()
    static let enabledDefaultsKey = "migrationSystemNotificationsEnabled"
    private nonisolated static let jobIDUserInfoKey = "jobID"

    enum Outcome: Equatable, Sendable {
        case completed
        case attention
    }

    enum AuthorizationStatus: Equatable, Sendable {
        case notDetermined
        case authorized
        case denied
        case unavailable
    }

    struct Payload: Equatable, Sendable {
        let identifier: String
        let jobID: UUID
        let title: String
        let body: String
        let outcome: Outcome
    }

    @Published private(set) var authorizationStatus: AuthorizationStatus = .notDetermined

    private let defaults: UserDefaults
    private let deliverer: any MigrationNotificationDelivering
    private let openJobHandler: @MainActor (UUID) -> Void

    init(
        defaults: UserDefaults = .standard,
        deliverer: (any MigrationNotificationDelivering)? = nil,
        openJobHandler: (@MainActor (UUID) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.deliverer = deliverer ?? SystemMigrationNotificationDeliverer()
        self.openJobHandler = openJobHandler ?? { jobID in
            NSApp.activate(ignoringOtherApps: true)
            AppDelegate.bringMainWindowToFront()
            let center = MigrationTaskCenter.shared
            if let job = center.jobs.first(where: { $0.id == jobID }) {
                center.openJobDetail(job)
            } else {
                center.detailID = nil
                center.showsList = true
            }
        }
        super.init()
    }

    var isEnabled: Bool {
        get {
            defaults.object(forKey: Self.enabledDefaultsKey) as? Bool ?? true
        }
        set {
            defaults.set(newValue, forKey: Self.enabledDefaultsKey)
            objectWillChange.send()
        }
    }

    /// 注册通知中心代理，让前后台横幅与点击跳转生效。
    func configureDelegate() {
        guard SystemMigrationNotificationDeliverer.canUseUserNotifications else {
            authorizationStatus = .unavailable
            return
        }
        UNUserNotificationCenter.current().delegate = self
    }

    func refreshAuthorizationStatus() {
        Task { @MainActor in
            authorizationStatus = await deliverer.authorizationStatus()
        }
    }

    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        let current = await deliverer.authorizationStatus()
        authorizationStatus = current
        switch current {
        case .authorized:
            return true
        case .notDetermined:
            let granted = await deliverer.requestAuthorization()
            authorizationStatus = await deliverer.authorizationStatus()
            if !granted {
                AppLogger.shared.log("用户未授予系统通知权限", level: "INFO")
            }
            return granted
        case .denied, .unavailable:
            return false
        }
    }

    /// 构造通知文案，纯函数便于单测核对。
    static func makePayload(jobID: UUID, title: String, outcome: Outcome, detail: String?) -> Payload {
        let notificationTitle: String
        let notificationBody: String
        switch outcome {
        case .completed:
            notificationTitle = "迁移任务已完成".localized
            notificationBody = title
        case .attention:
            notificationTitle = "迁移任务需要处理".localized
            let summary = summarizeDetail(detail)
            notificationBody = summary.map { "\(title)\n\($0)" } ?? title
        }
        return Payload(
            identifier: "appports-migration-\(jobID.uuidString)-\(outcome == .completed ? "done" : "attention")",
            jobID: jobID,
            title: notificationTitle,
            body: notificationBody,
            outcome: outcome
        )
    }

    private static func summarizeDetail(_ detail: String?) -> String? {
        guard let detail else { return nil }
        let firstLine = detail
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        guard let firstLine, !firstLine.isEmpty else { return nil }
        let limit = 120
        guard firstLine.count > limit else { return firstLine }
        return String(firstLine.prefix(limit)) + "…"
    }

    /// 任务结束进入完成或异常态时触发通知；取消态不打扰。
    @discardableResult
    func notify(job: MigrationJob) -> Task<Void, Never>? {
        guard isEnabled else { return nil }
        let outcome: Outcome
        switch job.status {
        case .completed:
            outcome = .completed
        case .attention:
            outcome = .attention
        default:
            return nil
        }
        let payload = Self.makePayload(
            jobID: job.id,
            title: job.displayTitle,
            outcome: outcome,
            detail: job.message
        )
        return Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.requestAuthorizationIfNeeded() else { return }
            do {
                try await self.deliverer.deliver(payload)
            } catch {
                AppLogger.shared.logError("发送系统通知失败", error: error,
                                          context: [("job_id", payload.jobID.uuidString)])
            }
        }
    }

    static func openSystemNotificationSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}

extension MigrationNotificationService: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let rawID = response.notification.request.content.userInfo[Self.jobIDUserInfoKey] as? String
        if let rawID, let jobID = UUID(uuidString: rawID) {
            Task { @MainActor in
                self.openJobHandler(jobID)
            }
        }
        completionHandler()
    }
}

/// 真实系统通知投递实现；在非 `.app` 进程或单元测试宿主下自动静默降级，
/// 避免 `UNUserNotificationCenter.current()` 在无 app bundle 环境下抛异常。
private struct SystemMigrationNotificationDeliverer: MigrationNotificationDelivering {
    static var canUseUserNotifications: Bool {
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

    func requestAuthorization() async -> Bool {
        guard Self.canUseUserNotifications else { return false }
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            AppLogger.shared.logError("请求系统通知权限失败", error: error)
            return false
        }
    }

    func deliver(_ payload: MigrationNotificationService.Payload) async throws {
        guard Self.canUseUserNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        content.userInfo = ["jobID": payload.jobID.uuidString]
        let request = UNNotificationRequest(identifier: payload.identifier, content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }
}
