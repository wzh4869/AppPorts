import AppKit
import Combine
import Foundation
import UserNotifications

extension Notification.Name {
    static let appPortsOpenAppsTab = Notification.Name("AppPorts.openAppsTab")
}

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
    nonisolated static let enabledDefaultsKey = "migrationSystemNotificationsEnabled"
    private nonisolated static let jobIDUserInfoKey = "jobID"

    enum Outcome: Equatable, Sendable {
        case completed
        case failed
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
    private let openObservedUpdateTaskHandler: @MainActor (String?) -> Void
    private let openAppsTabHandler: @MainActor () -> Void

    init(
        defaults: UserDefaults = .standard,
        deliverer: (any MigrationNotificationDelivering)? = nil,
        openJobHandler: (@MainActor (UUID) -> Void)? = nil,
        openObservedUpdateTaskHandler: (@MainActor (String?) -> Void)? = nil,
        openAppsTabHandler: (@MainActor () -> Void)? = nil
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
        self.openObservedUpdateTaskHandler = openObservedUpdateTaskHandler ?? { observedKey in
            NSApp.activate(ignoringOtherApps: true)
            AppDelegate.bringMainWindowToFront()
            ShipItTaskObserver.shared.refresh()
            let center = MigrationTaskCenter.shared
            if let observedKey,
               let job = center.jobs.first(where: { $0.observedKey == observedKey }) {
                center.openJobDetail(job)
            } else {
                center.detailID = nil
                center.showsList = true
            }
        }
        self.openAppsTabHandler = openAppsTabHandler ?? {
            NSApp.activate(ignoringOtherApps: true)
            AppDelegate.bringMainWindowToFront()
            NotificationCenter.default.post(name: .appPortsOpenAppsTab, object: nil)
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

    nonisolated static func currentSystemAuthorizationStatus() async -> AuthorizationStatus {
        await SystemMigrationNotificationDeliverer().authorizationStatus()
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
        case .failed:
            notificationTitle = "迁移任务未能完成".localized
            let summary = summarizeDetail(detail)
            notificationBody = summary.map { "\(title)\n\($0)" } ?? title
        case .attention:
            notificationTitle = "迁移任务需要处理".localized
            let summary = summarizeDetail(detail)
            notificationBody = summary.map { "\(title)\n\($0)" } ?? title
        }
        let suffix: String
        switch outcome {
        case .completed: suffix = "done"
        case .failed: suffix = "failed"
        case .attention: suffix = "attention"
        }
        return Payload(
            identifier: "appports-migration-\(jobID.uuidString)-\(suffix)",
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
        case .failed:
            outcome = .failed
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
        let userInfo = response.notification.request.content.userInfo
        if let rawID = userInfo[Self.jobIDUserInfoKey] as? String,
           let jobID = UUID(uuidString: rawID) {
            Task { @MainActor in
                self.openJobHandler(jobID)
            }
        } else if (userInfo["kind"] as? String) == UpdateGuardianNotificationService.notificationKind {
            let observedKey = userInfo[UpdateGuardianNotificationService.observedKeyUserInfoKey] as? String
            Task { @MainActor in
                self.openObservedUpdateTaskHandler(observedKey)
            }
        } else if (userInfo["kind"] as? String) == UpdateGuardianNotificationService.pendingMoveOutNotificationKind {
            Task { @MainActor in
                self.openAppsTabHandler()
            }
        } else if (userInfo["kind"] as? String) == RemountNotificationService.notificationKind {
            Task { @MainActor in
                NSApp.activate(ignoringOtherApps: true)
                AppDelegate.bringMainWindowToFront()
            }
        } else if (userInfo["kind"] as? String) == OfflineLaunchReconnectMonitor.notificationKind {
            let portalPath = userInfo[OfflineLaunchReconnectMonitor.portalPathUserInfoKey] as? String
            let bundleIdentifier = userInfo[OfflineLaunchReconnectMonitor.bundleIdentifierUserInfoKey] as? String
            Task { @MainActor in
                OfflineLaunchReconnectMonitor.handleNotificationClick(
                    portalPath: portalPath,
                    bundleIdentifier: bundleIdentifier
                )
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

// MARK: - Remount System Notifications (Main App & Headless --mount-agent)

/// Abstraction for delivering two-stage external-drive remount notifications
/// (1: remount started, 2: remount completed or needs attention).
protocol RemountNotificationDelivering: Sendable {
    func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus
    func requestAuthorization() async -> Bool
    func deliver(_ payload: RemountNotificationService.Payload) async throws
    func removeDelivered(identifiers: [String]) async
}

/// Sends at most two macOS system notifications for an external-disk remount batch:
/// once when AppPorts actually starts remounting online volumes, and once when finished.
/// Works identically from the GUI app and from the headless `--mount-agent` LaunchAgent
/// (which executes inside `/Applications/AppPorts.app` with the same bundle identifier).
final class RemountNotificationService: Sendable {
    static let shared = RemountNotificationService()
    static let enabledDefaultsKey = "remountSystemNotificationsEnabled"
    static let notificationIdentifier = "appports-remount-status"
    static let notificationKind = "remount"

    struct Payload: Equatable, Sendable {
        let identifier: String
        let title: String
        let body: String
        let playSound: Bool
    }

    private let deliverer: any RemountNotificationDelivering
    private let isEnabledProvider: @Sendable () -> Bool

    init(
        deliverer: (any RemountNotificationDelivering)? = nil,
        isEnabledProvider: (@Sendable () -> Bool)? = nil
    ) {
        self.deliverer = deliverer ?? SystemRemountNotificationDeliverer()
        self.isEnabledProvider = isEnabledProvider ?? {
            UserDefaults.standard.object(forKey: Self.enabledDefaultsKey) as? Bool ?? true
        }
    }

    static func makeStartingPayload(targetNames: [String], volumeCount: Int) -> Payload {
        let title = "正在接回外置数据".localized
        let body: String
        if targetNames.count == 1, let target = targetNames.first, !target.isEmpty {
            body = "AppPorts 正在接回「%@」上的 %d 项数据卷".localizedFormat(target, volumeCount)
        } else {
            body = "AppPorts 正在接回 %d 项外置数据卷".localizedFormat(volumeCount)
        }
        return Payload(
            identifier: notificationIdentifier,
            title: title,
            body: body,
            playSound: false
        )
    }

    static func makeLibraryImageStartingPayload(imageName: String) -> Payload {
        Payload(
            identifier: notificationIdentifier,
            title: "正在接回外置数据".localized,
            body: String(format: "AppPorts 正在接回应用库映像「%@」".localized, imageName),
            playSound: false
        )
    }

    static func makeCompletionPayload(
        targetNames: [String],
        mountedCount: Int,
        totalCount: Int,
        problemNames: [String],
        mountedLibraryImageName: String? = nil,
        failedLibraryImageName: String? = nil
    ) -> Payload {
        // Pure App Library image batch (no data volumes mounted or problematic).
        if mountedCount == 0 && problemNames.isEmpty {
            if let failedLibraryImageName, !failedLibraryImageName.isEmpty {
                return Payload(
                    identifier: notificationIdentifier,
                    title: "外置数据接回有待处理项".localized,
                    body: String(format: "应用库映像「%@」未能接回，请打开 AppPorts 处理".localized, failedLibraryImageName),
                    playSound: true
                )
            }
            if let mountedLibraryImageName, !mountedLibraryImageName.isEmpty {
                return Payload(
                    identifier: notificationIdentifier,
                    title: "外置数据已接回".localized,
                    body: String(format: "已接回应用库映像「%@」".localized, mountedLibraryImageName),
                    playSound: true
                )
            }
        }

        var allProblems = problemNames
        if let failedLibraryImageName, !failedLibraryImageName.isEmpty,
           !allProblems.contains(failedLibraryImageName) {
            allProblems.insert(failedLibraryImageName, at: 0)
        }

        if allProblems.isEmpty {
            let title = "外置数据已接回".localized
            let body: String
            if let mountedLibraryImageName, !mountedLibraryImageName.isEmpty, mountedCount > 0 {
                body = "已接回应用库映像「%@」及 %d 项数据卷".localizedFormat(mountedLibraryImageName, mountedCount)
            } else if targetNames.count == 1, let target = targetNames.first, !target.isEmpty {
                body = "已接回「%@」上的 %d 项数据卷".localizedFormat(target, mountedCount)
            } else {
                body = "已接回 %d 项外置数据卷".localizedFormat(mountedCount)
            }
            return Payload(
                identifier: notificationIdentifier,
                title: title,
                body: body,
                playSound: true
            )
        }

        let title = "外置数据接回有待处理项".localized
        let preview = allProblems.prefix(3).localizedListJoined
        let effectiveMountedCount = mountedCount + (mountedLibraryImageName != nil ? 1 : 0)
        let body: String
        if effectiveMountedCount > 0 {
            body = String(
                format: "已接回 %d/%d 项，另有 %d 项待处理（%@）".localized,
                effectiveMountedCount,
                max(totalCount, effectiveMountedCount + allProblems.count),
                allProblems.count,
                preview
            )
        } else {
            body = "有 %d 项数据卷未能接回（%@），请打开 AppPorts 处理".localizedFormat(
                allProblems.count,
                preview
            )
        }
        return Payload(
            identifier: notificationIdentifier,
            title: title,
            body: body,
            playSound: true
        )
    }

    func notifyStarting(
        targetNames: [String],
        volumeCount: Int,
        allowsAuthorizationPrompt: Bool
    ) async {
        guard volumeCount > 0, isEnabledProvider() else { return }
        guard await ensureAuthorized(allowsPrompt: allowsAuthorizationPrompt) else { return }
        let payload = Self.makeStartingPayload(targetNames: targetNames, volumeCount: volumeCount)
        await deliverBounded(payload)
    }

    func notifyLibraryImageStarting(
        imageName: String,
        allowsAuthorizationPrompt: Bool
    ) async {
        guard !imageName.isEmpty, isEnabledProvider() else { return }
        guard await ensureAuthorized(allowsPrompt: allowsAuthorizationPrompt) else { return }
        let payload = Self.makeLibraryImageStartingPayload(imageName: imageName)
        await deliverBounded(payload)
    }

    func notifyCompleted(
        targetNames: [String],
        mountedCount: Int,
        totalCount: Int,
        problemNames: [String],
        mountedLibraryImageName: String? = nil,
        failedLibraryImageName: String? = nil,
        allowsAuthorizationPrompt: Bool
    ) async {
        guard isEnabledProvider() else { return }
        guard await ensureAuthorized(allowsPrompt: allowsAuthorizationPrompt) else { return }
        let payload = Self.makeCompletionPayload(
            targetNames: targetNames,
            mountedCount: mountedCount,
            totalCount: totalCount,
            problemNames: problemNames,
            mountedLibraryImageName: mountedLibraryImageName,
            failedLibraryImageName: failedLibraryImageName
        )
        await deliverBounded(payload)
    }

    func clearStartingNotification() async {
        await deliverer.removeDelivered(identifiers: [Self.notificationIdentifier])
    }

    private func ensureAuthorized(allowsPrompt: Bool) async -> Bool {
        let status = await deliverer.authorizationStatus()
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            guard allowsPrompt else { return false }
            return await deliverer.requestAuthorization()
        case .denied, .unavailable:
            return false
        }
    }

    /// Ensures notification XPC never hangs a headless `--mount-agent` exit.
    private func deliverBounded(_ payload: Payload, timeoutNanoseconds: UInt64 = 3_000_000_000) async {
        let deliverer = self.deliverer
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    try await deliverer.deliver(payload)
                } catch {
                    AppLogger.shared.logError("发送数据卷接回系统通知失败", error: error)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            }
            await group.next()
            group.cancelAll()
        }
    }
}

/// Tracks a multi-cycle remount session (e.g. `ContainerRemountLoop` in `--mount-agent`
/// or a single `OperationMaintenance` pass) so the user receives strictly at most two
/// notifications: once when mounting starts, and once when the whole batch finishes.
actor RemountNotificationSession {
    private let service: RemountNotificationService
    private let allowsAuthorizationPrompt: Bool

    private var hasNotifiedStart = false
    private var targetNames: [String] = []
    private var initialTotalCount = 0
    private var trackedRecordIDs: Set<String> = []
    private var mountedRecordIDs: Set<String> = []
    private var problemNamesByRecordID: [String: String] = [:]
    private var retryingFailedRecordIDs: Set<String> = []
    private var mountedLibraryImageName: String?
    private var failedLibraryImageName: String?
    private var libraryImagePending = false

    init(
        service: RemountNotificationService = .shared,
        allowsAuthorizationPrompt: Bool
    ) {
        self.service = service
        self.allowsAuthorizationPrompt = allowsAuthorizationPrompt
    }

    func beginPassIfNeeded(onlinePendingRecords: [ContainerMountRecord], targetNames: [String]) async {
        guard !onlinePendingRecords.isEmpty else { return }
        let newIDs = Set(onlinePendingRecords.map(\.id))
        if !hasNotifiedStart {
            hasNotifiedStart = true
            self.targetNames = targetNames
            self.initialTotalCount = onlinePendingRecords.count
            self.trackedRecordIDs = newIDs
            self.mountedRecordIDs = []
            self.problemNamesByRecordID = [:]
            self.retryingFailedRecordIDs = []
            self.mountedLibraryImageName = nil
            self.failedLibraryImageName = nil
            self.libraryImagePending = false
            await service.notifyStarting(
                targetNames: targetNames,
                volumeCount: onlinePendingRecords.count,
                allowsAuthorizationPrompt: allowsAuthorizationPrompt
            )
        } else {
            trackedRecordIDs.formUnion(newIDs)
            for name in targetNames where !self.targetNames.contains(name) {
                self.targetNames.append(name)
            }
            let imageSlot = (mountedLibraryImageName != nil || failedLibraryImageName != nil || libraryImagePending) ? 1 : 0
            initialTotalCount = max(initialTotalCount, trackedRecordIDs.count + imageSlot)
        }
    }

    func beginLibraryImageIfNeeded(imageName: String) async {
        guard !imageName.isEmpty else { return }
        libraryImagePending = true
        if !hasNotifiedStart {
            hasNotifiedStart = true
            self.targetNames = []
            self.initialTotalCount = 1
            self.trackedRecordIDs = []
            self.mountedRecordIDs = []
            self.problemNamesByRecordID = [:]
            self.retryingFailedRecordIDs = []
            self.mountedLibraryImageName = nil
            self.failedLibraryImageName = nil
            await service.notifyLibraryImageStarting(
                imageName: imageName,
                allowsAuthorizationPrompt: allowsAuthorizationPrompt
            )
        } else {
            initialTotalCount = max(initialTotalCount, trackedRecordIDs.count + 1)
        }
    }

    /// Records the result of an App Library sparsebundle recovery.
    /// Pass `succeeded = nil` if the attempt was abandoned (e.g. user changed selection mid-flight).
    func recordLibraryImageOutcome(
        imageName: String,
        succeeded: Bool?,
        flushImmediately: Bool = false
    ) async {
        guard hasNotifiedStart else { return }
        libraryImagePending = false
        switch succeeded {
        case true:
            mountedLibraryImageName = imageName
            failedLibraryImageName = nil
        case false:
            mountedLibraryImageName = nil
            failedLibraryImageName = imageName
        case nil:
            break
        }
        if flushImmediately && retryingFailedRecordIDs.isEmpty {
            await finishIfStarted()
        }
    }

    /// Updates batch state from one `remountAvailableRecords` pass.
    /// If every tracked online volume has reached a terminal outcome (mounted, alreadyMounted,
    /// requiresIntervention, or unavailable — with zero retryable `.failed` items remaining),
    /// immediately delivers the completion notification so an unrelated offline disk waiting
    /// in `ContainerRemountLoop` never delays notification #2.
    func recordPassOutcomes(
        _ outcomes: [ContainerVolumeMigrator.RemountOutcome],
        attemptedRecordIDs: Set<String>,
        flushImmediatelyIfSettled: Bool
    ) async {
        guard hasNotifiedStart else { return }
        for outcome in outcomes {
            let id = outcome.record.id
            let cleanName = outcome.record.appName.hasSuffix(".app")
                ? String(outcome.record.appName.dropLast(4))
                : outcome.record.appName
            switch outcome.state {
            case .mounted:
                mountedRecordIDs.insert(id)
                problemNamesByRecordID.removeValue(forKey: id)
                retryingFailedRecordIDs.remove(id)
            case .alreadyMounted:
                problemNamesByRecordID.removeValue(forKey: id)
                retryingFailedRecordIDs.remove(id)
            case .requiresIntervention:
                if attemptedRecordIDs.contains(id) {
                    problemNamesByRecordID[id] = cleanName
                }
                retryingFailedRecordIDs.remove(id)
            case .failed:
                if attemptedRecordIDs.contains(id) {
                    problemNamesByRecordID[id] = cleanName
                    retryingFailedRecordIDs.insert(id)
                }
            case .unavailable:
                retryingFailedRecordIDs.remove(id)
            }
        }
        if flushImmediatelyIfSettled && retryingFailedRecordIDs.isEmpty && !libraryImagePending {
            await finishIfStarted()
        }
    }

    /// Delivers notification #2 before the agent sleeps waiting for another offline disk,
    /// provided no retryable volumes or library image recovery are still in progress.
    func flushIfSettled() async {
        guard hasNotifiedStart, retryingFailedRecordIDs.isEmpty, !libraryImagePending else { return }
        await finishIfStarted()
    }

    func finishIfStarted() async {
        guard hasNotifiedStart else { return }
        let mountedCount = mountedRecordIDs.count
        let problemNames = Array(Set(problemNamesByRecordID.values)).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        let targets = targetNames
        let mountedImage = mountedLibraryImageName
        let failedImage = failedLibraryImageName
        let effectiveMounted = mountedCount + (mountedImage != nil ? 1 : 0)
        let effectiveProblems = problemNames.count + (failedImage != nil ? 1 : 0)
        let total = max(initialTotalCount, effectiveMounted + effectiveProblems)

        hasNotifiedStart = false
        targetNames = []
        initialTotalCount = 0
        trackedRecordIDs = []
        mountedRecordIDs = []
        problemNamesByRecordID = [:]
        retryingFailedRecordIDs = []
        mountedLibraryImageName = nil
        failedLibraryImageName = nil
        libraryImagePending = false

        if effectiveMounted == 0 && effectiveProblems == 0 {
            await service.clearStartingNotification()
            return
        }
        await service.notifyCompleted(
            targetNames: targets,
            mountedCount: mountedCount,
            totalCount: total,
            problemNames: problemNames,
            mountedLibraryImageName: mountedImage,
            failedLibraryImageName: failedImage,
            allowsAuthorizationPrompt: allowsAuthorizationPrompt
        )
    }
}

private struct SystemRemountNotificationDeliverer: RemountNotificationDelivering {
    func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus {
        guard SystemMigrationNotificationDeliverer.canUseUserNotifications else { return .unavailable }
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
        guard SystemMigrationNotificationDeliverer.canUseUserNotifications else { return false }
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            AppLogger.shared.logError("请求系统通知权限失败", error: error)
            return false
        }
    }

    func deliver(_ payload: RemountNotificationService.Payload) async throws {
        guard SystemMigrationNotificationDeliverer.canUseUserNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        if payload.playSound {
            content.sound = .default
        }
        content.userInfo = ["kind": RemountNotificationService.notificationKind]
        let request = UNNotificationRequest(identifier: payload.identifier, content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }

    func removeDelivered(identifiers: [String]) async {
        guard SystemMigrationNotificationDeliverer.canUseUserNotifications else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

// MARK: - Update Guardian System Notifications (Main App & Headless --update-agent)

/// Abstraction for delivering update-guardian outcome notifications from either
/// the GUI app or the headless `--update-agent` LaunchAgent.
protocol UpdateGuardianNotificationDelivering: Sendable {
    func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus
    func requestAuthorization() async -> Bool
    func deliver(_ payload: UpdateGuardianNotificationService.Payload) async throws
}

/// Sends macOS system notifications for terminal update-guardian outcomes
/// (recovery succeeded, rollback completed, or recovery/rollback needs attention).
/// Works identically from the GUI and the headless `--update-agent` LaunchAgent
/// (bounded timeout, never prompting for authorization in headless mode).
final class UpdateGuardianNotificationService: Sendable {
    static let shared = UpdateGuardianNotificationService()
    static let enabledDefaultsKey = "updateGuardianSystemNotificationsEnabled"
    static let notificationKind = "update-guardian"
    static let pendingMoveOutNotificationKind = "update-guardian-pending-moveout"
    static let observedKeyUserInfoKey = "observedKey"

    enum Outcome: Equatable, Sendable {
        case recovered
        case rolledBack
        case attention
        case pendingMoveOut
    }

    struct Payload: Equatable, Sendable {
        let identifier: String
        let observedKey: String
        let title: String
        let body: String
        let outcome: Outcome
    }

    private let deliverer: any UpdateGuardianNotificationDelivering
    private let isEnabledProvider: @Sendable () -> Bool

    init(
        deliverer: (any UpdateGuardianNotificationDelivering)? = nil,
        isEnabledProvider: (@Sendable () -> Bool)? = nil
    ) {
        self.deliverer = deliverer ?? SystemUpdateGuardianNotificationDeliverer()
        self.isEnabledProvider = isEnabledProvider ?? {
            UserDefaults.standard.object(forKey: Self.enabledDefaultsKey) as? Bool ?? true
        }
    }

    static func summarizeDetail(_ detail: String?) -> String? {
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

    static func makePayload(
        observedKey: String,
        appName: String,
        outcome: Outcome,
        detail: String?
    ) -> Payload {
        let summary = summarizeDetail(detail)
        let title: String
        let body: String
        switch outcome {
        case .recovered:
            title = "应用更新已接手完成".localized
            body = String(format: "「%@」已自动完成更新恢复。".localized, appName)
        case .rolledBack:
            title = "应用更新已回退".localized
            if let summary {
                body = "\(appName)\n\(summary)"
            } else {
                body = String(format: "「%@」已回退到更新前版本。".localized, appName)
            }
        case .attention:
            title = "应用更新需要处理".localized
            if let summary {
                body = "\(appName)\n\(summary)"
            } else {
                body = String(format: "「%@」的自动更新恢复未完成，请打开 AppPorts 查看或回退。".localized, appName)
            }
        case .pendingMoveOut:
            title = "检测到本机新版应用".localized
            if let summary {
                body = String(format: "「%@」（%@）已安装在本机，可打开 AppPorts 重新迁出至外置存储。".localized, appName, summary)
            } else {
                body = String(format: "「%@」的新版本已安装在本机，可打开 AppPorts 重新迁出至外置存储。".localized, appName)
            }
        }
        return Payload(
            identifier: "appports-update-guardian-\(observedKey)",
            observedKey: observedKey,
            title: title,
            body: body,
            outcome: outcome
        )
    }

    func notify(
        observedKey: String,
        appName: String,
        outcome: Outcome,
        detail: String?,
        allowsAuthorizationPrompt: Bool
    ) async {
        guard isEnabledProvider() else { return }
        guard await ensureAuthorized(allowsPrompt: allowsAuthorizationPrompt) else { return }
        let payload = Self.makePayload(
            observedKey: observedKey,
            appName: appName,
            outcome: outcome,
            detail: detail
        )
        await deliverBounded(payload)
    }

    private func ensureAuthorized(allowsPrompt: Bool) async -> Bool {
        let status = await deliverer.authorizationStatus()
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            guard allowsPrompt else { return false }
            return await deliverer.requestAuthorization()
        case .denied, .unavailable:
            return false
        }
    }

    /// Ensures notification XPC never hangs a headless `--update-agent` shutdown.
    private func deliverBounded(_ payload: Payload, timeoutNanoseconds: UInt64 = 3_000_000_000) async {
        let deliverer = self.deliverer
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    try await deliverer.deliver(payload)
                } catch {
                    AppLogger.shared.logError("发送更新守护系统通知失败", error: error)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            }
            await group.next()
            group.cancelAll()
        }
    }
}

private struct SystemUpdateGuardianNotificationDeliverer: UpdateGuardianNotificationDelivering {
    func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus {
        guard SystemMigrationNotificationDeliverer.canUseUserNotifications else { return .unavailable }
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
        guard SystemMigrationNotificationDeliverer.canUseUserNotifications else { return false }
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            AppLogger.shared.logError("请求系统通知权限失败", error: error)
            return false
        }
    }

    func deliver(_ payload: UpdateGuardianNotificationService.Payload) async throws {
        guard SystemMigrationNotificationDeliverer.canUseUserNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        let kind = payload.outcome == .pendingMoveOut
            ? UpdateGuardianNotificationService.pendingMoveOutNotificationKind
            : UpdateGuardianNotificationService.notificationKind
        content.userInfo = [
            "kind": kind,
            UpdateGuardianNotificationService.observedKeyUserInfoKey: payload.observedKey
        ]
        let request = UNNotificationRequest(identifier: payload.identifier, content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }
}
