import Foundation
import Testing
@testable import AppPorts

@Suite("Migration system notifications")
@MainActor
struct MigrationNotificationServiceTests {
    private actor RecordingDeliverer: MigrationNotificationDelivering {
        var status: MigrationNotificationService.AuthorizationStatus
        var grantOnRequest: Bool
        private(set) var requestCount = 0
        private(set) var delivered: [MigrationNotificationService.Payload] = []

        init(status: MigrationNotificationService.AuthorizationStatus = .authorized, grantOnRequest: Bool = true) {
            self.status = status
            self.grantOnRequest = grantOnRequest
        }

        func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus {
            status
        }

        func requestAuthorization() async -> Bool {
            requestCount += 1
            if grantOnRequest {
                status = .authorized
            } else {
                status = .denied
            }
            return grantOnRequest
        }

        func deliver(_ payload: MigrationNotificationService.Payload) async throws {
            delivered.append(payload)
        }
    }

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "AppPortsTests.MigrationNotificationService.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    @Test("Completed and attention jobs deliver notifications; cancelled jobs and disabled preference do not")
    func deliveryRulesRespectOutcomeAndPreference() async {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let deliverer = RecordingDeliverer(status: .notDetermined, grantOnRequest: true)
        let service = MigrationNotificationService(defaults: defaults, deliverer: deliverer)
        #expect(service.isEnabled)

        let resources = MigrationResources(paths: [URL(fileURLWithPath: "/tmp/demo")])

        let completedJob = MigrationJob(title: "迁移目录 · Demo", category: .directories, resources: resources)
        completedJob.status = .completed
        await service.notify(job: completedJob)?.value

        let failedJob = MigrationJob(title: "迁移目录 · Demo", category: .directories, resources: resources)
        failedJob.status = .attention
        failedJob.message = "磁盘空间不足\n第二行补充说明"
        await service.notify(job: failedJob)?.value

        let cancelledJob = MigrationJob(title: "迁移目录 · Demo", category: .directories, resources: resources)
        cancelledJob.status = .cancelled
        let cancelledTask = service.notify(job: cancelledJob)
        #expect(cancelledTask == nil)

        service.isEnabled = false
        let disabledTask = service.notify(job: completedJob)
        #expect(disabledTask == nil)

        let delivered = await deliverer.delivered
        let requests = await deliverer.requestCount
        #expect(requests == 1)
        #expect(delivered.count == 2)
        #expect(delivered[0].outcome == .completed)
        #expect(delivered[0].title == "迁移任务已完成".localized)
        #expect(delivered[0].body == "迁移目录 · Demo")
        #expect(delivered[1].outcome == .attention)
        #expect(delivered[1].title == "迁移任务需要处理".localized)
        #expect(delivered[1].body == "迁移目录 · Demo\n磁盘空间不足")
    }

    @Test("Denied authorization suppresses delivery without crashing and updates published status")
    func deniedAuthorizationSkipsDelivery() async {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let deliverer = RecordingDeliverer(status: .denied, grantOnRequest: false)
        let service = MigrationNotificationService(defaults: defaults, deliverer: deliverer)
        let job = MigrationJob(
            title: "迁移应用 · Demo",
            category: .apps,
            resources: MigrationResources(paths: [URL(fileURLWithPath: "/tmp/demo.app")])
        )
        job.status = .completed
        await service.notify(job: job)?.value

        #expect(service.authorizationStatus == .denied)
        #expect(await deliverer.delivered.isEmpty)
        #expect(await deliverer.requestCount == 0)
    }

    @Test("MigrationTaskCenter notifies on completion and attention and skips cancellation")
    func taskCenterIntegrationNotifiesOnFinishedOutcomes() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MigrationNotificationCenterTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let deliverer = RecordingDeliverer(status: .authorized)
        let service = MigrationNotificationService(defaults: defaults, deliverer: deliverer)
        let lockURL = root.appendingPathComponent("operation.lock")
        let center = MigrationTaskCenter(
            historyStore: MigrationTaskHistoryStore(fileURL: root.appendingPathComponent("history.json")),
            operationState: AppOperationState(notificationCenter: NotificationCenter()),
            makeOperationLock: { OperationLock(fileURL: lockURL, writerAdmissionCheck: {}) },
            notificationService: service
        )
        let resources = MigrationResources(paths: [root.appendingPathComponent("payload")])

        let okID = center.submit(title: "迁移目录 · Alpha", category: .directories, resources: resources) { _ in
            return nil
        }
        await center.jobs.first(where: { $0.id == okID })?.worker?.value

        struct SampleError: LocalizedError {
            var errorDescription: String? { "模拟失败原因" }
        }
        let failID = center.submit(title: "迁移目录 · Beta", category: .directories, resources: resources) { _ in
            throw SampleError()
        }
        await center.jobs.first(where: { $0.id == failID })?.worker?.value

        let cancelID = center.submit(title: "迁移目录 · Gamma", category: .directories, resources: resources) { _ in
            throw CancellationError()
        }
        await center.jobs.first(where: { $0.id == cancelID })?.worker?.value

        // 等待异步通知投递完成
        for _ in 0..<20 {
            if await deliverer.delivered.count >= 2 { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        let delivered = await deliverer.delivered
        #expect(delivered.count == 2)
        #expect(delivered.map(\.jobID) == [okID, failID])
        #expect(delivered.map(\.outcome) == [.completed, .attention])
    }
}
