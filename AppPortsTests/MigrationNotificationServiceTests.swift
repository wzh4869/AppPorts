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
        failedJob.status = .failed
        failedJob.message = "磁盘空间不足\n第二行补充说明"
        await service.notify(job: failedJob)?.value

        let attentionJob = MigrationJob(title: "迁移目录 · Demo", category: .directories, resources: resources)
        attentionJob.status = .attention
        attentionJob.message = "保留副本需要检查"
        await service.notify(job: attentionJob)?.value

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
        #expect(delivered.count == 3)
        #expect(delivered[0].outcome == .completed)
        #expect(delivered[0].title == "迁移任务已完成".localized)
        #expect(delivered[0].body == "迁移目录 · Demo")
        #expect(delivered[1].outcome == .failed)
        #expect(delivered[1].title == "迁移任务未能完成".localized)
        #expect(delivered[1].body == "迁移目录 · Demo\n磁盘空间不足")
        #expect(delivered[2].outcome == .attention)
        #expect(delivered[2].title == "迁移任务需要处理".localized)
        #expect(delivered[2].body == "迁移目录 · Demo\n保留副本需要检查")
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

        let preflightFailID = center.submit(
            title: "迁移目录 · Delta",
            category: .directories,
            resources: resources,
            preflight: { _ in throw SampleError() },
            operation: { _ in return nil }
        )
        await center.jobs.first(where: { $0.id == preflightFailID })?.worker?.value

        // 等待异步通知投递完成
        for _ in 0..<20 {
            if await deliverer.delivered.count >= 3 { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        let delivered = await deliverer.delivered
        #expect(delivered.count == 3)
        #expect(delivered.map(\.jobID) == [okID, failID, preflightFailID])
        #expect(delivered.map(\.outcome) == [.completed, .attention, .failed])
    }

    // MARK: - Remount System Notifications

    private actor FakeRemountDeliverer: RemountNotificationDelivering {
        var status: MigrationNotificationService.AuthorizationStatus
        var grantOnRequest: Bool
        private(set) var requestCount = 0
        private(set) var delivered: [RemountNotificationService.Payload] = []
        private(set) var removedIdentifiers: [String] = []

        init(status: MigrationNotificationService.AuthorizationStatus = .authorized, grantOnRequest: Bool = true) {
            self.status = status
            self.grantOnRequest = grantOnRequest
        }

        func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus { status }
        func requestAuthorization() async -> Bool {
            requestCount += 1
            if grantOnRequest { status = .authorized }
            return grantOnRequest
        }
        func deliver(_ payload: RemountNotificationService.Payload) async throws {
            delivered.append(payload)
        }
        func removeDelivered(identifiers: [String]) async {
            removedIdentifiers.append(contentsOf: identifiers)
        }
    }

    private func makeMountRecord(name: String, mountPoint: String, externalRoot: String = "/Volumes/hano") -> ContainerMountRecord {
        ContainerMountRecord(
            appName: name,
            bundleIdentifier: nil,
            dataDirType: "tools",
            mountPointPath: mountPoint,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-\(name)",
            externalRootPath: externalRoot
        )
    }

    @Test("Remount session sends strictly two notifications across multiple volumes and retries")
    func remountSessionSendsStrictlyTwoNotificationsAcrossRetries() async {
        let deliverer = FakeRemountDeliverer(status: .authorized)
        let service = RemountNotificationService(deliverer: deliverer, isEnabledProvider: { true })
        let session = RemountNotificationSession(service: service, allowsAuthorizationPrompt: false)

        let r1 = makeMountRecord(name: "WeChat.app", mountPoint: "/Users/t/WeChat")
        let r2 = makeMountRecord(name: "Android 开发数据", mountPoint: "/Users/t/.android")
        let attempted = Set([r1.id, r2.id])

        // Cycle 1: announces start once, mounts r1, r2 transiently fails -> waits for retry without duplicate start.
        await session.beginPassIfNeeded(onlinePendingRecords: [r1, r2], targetNames: ["hano"])
        await session.recordPassOutcomes([
            .init(record: r1, state: .mounted),
            .init(record: r2, state: .failed("busy"))
        ], attemptedRecordIDs: attempted, flushImmediatelyIfSettled: true)

        var delivered = await deliverer.delivered
        #expect(delivered.count == 1)
        #expect(delivered[0].playSound == false)
        #expect(delivered[0].body.contains("hano"))
        #expect(delivered[0].body.contains("2"))

        // Cycle 2: r2 mounts -> immediately flushes single completion notification (replaces same ID).
        await session.beginPassIfNeeded(onlinePendingRecords: [r2], targetNames: ["hano"])
        await session.recordPassOutcomes([
            .init(record: r1, state: .alreadyMounted),
            .init(record: r2, state: .mounted)
        ], attemptedRecordIDs: Set([r2.id]), flushImmediatelyIfSettled: true)
        await session.finishIfStarted()

        delivered = await deliverer.delivered
        #expect(delivered.count == 2)
        #expect(delivered[0].identifier == delivered[1].identifier)
        #expect(delivered[1].playSound == true)
        #expect(delivered[1].title == "外置数据已接回".localized)
        #expect(delivered[1].body.contains("hano"))
        #expect(delivered[1].body.contains("2"))
    }

    @Test("Remount session reports partial failure and names problematic volumes")
    func remountSessionReportsPartialFailure() async {
        let deliverer = FakeRemountDeliverer(status: .authorized)
        let service = RemountNotificationService(deliverer: deliverer, isEnabledProvider: { true })
        let session = RemountNotificationSession(service: service, allowsAuthorizationPrompt: false)

        let r1 = makeMountRecord(name: "WeChat.app", mountPoint: "/Users/t/WeChat")
        let r2 = makeMountRecord(name: "QQ.app", mountPoint: "/Users/t/QQ")
        await session.beginPassIfNeeded(onlinePendingRecords: [r1, r2], targetNames: ["hano"])
        await session.recordPassOutcomes([
            .init(record: r1, state: .mounted),
            .init(record: r2, state: .requiresIntervention("conflict"))
        ], attemptedRecordIDs: Set([r1.id, r2.id]), flushImmediatelyIfSettled: true)

        let delivered = await deliverer.delivered
        #expect(delivered.count == 2)
        #expect(delivered[1].title == "外置数据接回有待处理项".localized)
        #expect(delivered[1].body.contains("1/2"))
        #expect(delivered[1].body.contains("QQ"))
    }

    @Test("Headless mount agent never prompts for notification authorization and clears stale start if drive vanishes")
    func headlessAgentNeverPromptsAndClearsWhenNothingMounted() async {
        // Case 1: .notDetermined under headless agent -> never prompts, 0 deliveries.
        let unauthed = FakeRemountDeliverer(status: .notDetermined)
        let unauthedService = RemountNotificationService(deliverer: unauthed, isEnabledProvider: { true })
        await unauthedService.notifyStarting(targetNames: ["hano"], volumeCount: 3, allowsAuthorizationPrompt: false)
        #expect(await unauthed.requestCount == 0)
        #expect(await unauthed.delivered.isEmpty)

        // Case 2: Drive vanishes before any mount succeeds -> removes starting notification instead of reporting success.
        let authed = FakeRemountDeliverer(status: .authorized)
        let authedService = RemountNotificationService(deliverer: authed, isEnabledProvider: { true })
        let session = RemountNotificationSession(service: authedService, allowsAuthorizationPrompt: false)
        let r1 = makeMountRecord(name: "WeChat.app", mountPoint: "/Users/t/WeChat")
        await session.beginPassIfNeeded(onlinePendingRecords: [r1], targetNames: ["hano"])
        await session.recordPassOutcomes([.init(record: r1, state: .unavailable)], attemptedRecordIDs: Set([r1.id]), flushImmediatelyIfSettled: true)

        #expect(await authed.delivered.count == 1)
        #expect(await authed.removedIdentifiers == [RemountNotificationService.notificationIdentifier])
    }

    @Test("Remount notification setting defaults to enabled and suppresses delivery when turned off")
    func remountNotificationSettingDefaultsOnAndRespectsToggle() async {
        let suiteName = "com.shimoko.AppPorts.RemountNotifPrefTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let defaultEnabled = defaults.object(forKey: RemountNotificationService.enabledDefaultsKey) as? Bool ?? true
        #expect(defaultEnabled == true)

        let deliverer = FakeRemountDeliverer(status: .authorized)
        defaults.set(false, forKey: RemountNotificationService.enabledDefaultsKey)
        let disabledService = RemountNotificationService(
            deliverer: deliverer,
            isEnabledProvider: { defaults.object(forKey: RemountNotificationService.enabledDefaultsKey) as? Bool ?? true }
        )
        await disabledService.notifyStarting(targetNames: ["hano"], volumeCount: 2, allowsAuthorizationPrompt: false)
        await disabledService.notifyCompleted(targetNames: ["hano"], mountedCount: 2, totalCount: 2, problemNames: [], allowsAuthorizationPrompt: false)
        #expect(await deliverer.delivered.isEmpty)
    }

    @Test("Pure App Library image recovery sends strictly two notifications on success and failure")
    func pureLibraryImageSessionSendsTwoNotifications() async {
        // Success path
        let successDeliverer = FakeRemountDeliverer(status: .authorized)
        let successService = RemountNotificationService(deliverer: successDeliverer, isEnabledProvider: { true })
        let successSession = RemountNotificationSession(service: successService, allowsAuthorizationPrompt: false)

        await successSession.beginLibraryImageIfNeeded(imageName: "AppPortsLib")
        await successSession.recordLibraryImageOutcome(imageName: "AppPortsLib", succeeded: true)
        await successSession.finishIfStarted()

        let successPayloads = await successDeliverer.delivered
        #expect(successPayloads.count == 2)
        #expect(successPayloads[0].identifier == successPayloads[1].identifier)
        #expect(successPayloads[0].playSound == false)
        #expect(successPayloads[0].title == "正在接回外置数据".localized)
        #expect(successPayloads[0].body.contains("AppPortsLib"))
        #expect(successPayloads[1].playSound == true)
        #expect(successPayloads[1].title == "外置数据已接回".localized)
        #expect(successPayloads[1].body.contains("AppPortsLib"))

        // Failure path
        let failDeliverer = FakeRemountDeliverer(status: .authorized)
        let failService = RemountNotificationService(deliverer: failDeliverer, isEnabledProvider: { true })
        let failSession = RemountNotificationSession(service: failService, allowsAuthorizationPrompt: false)

        await failSession.beginLibraryImageIfNeeded(imageName: "AppPortsLib")
        await failSession.recordLibraryImageOutcome(imageName: "AppPortsLib", succeeded: false)
        await failSession.finishIfStarted()

        let failPayloads = await failDeliverer.delivered
        #expect(failPayloads.count == 2)
        #expect(failPayloads[1].title == "外置数据接回有待处理项".localized)
        #expect(failPayloads[1].body.contains("AppPortsLib"))
    }

    @Test("Mixed App Library image and data volumes combine into strictly two notifications without duplicates")
    func mixedLibraryImageAndDataVolumesCombineIntoTwoNotifications() async {
        // Case 1: Library image recovered first, then data volumes inside it mount.
        let deliverer1 = FakeRemountDeliverer(status: .authorized)
        let service1 = RemountNotificationService(deliverer: deliverer1, isEnabledProvider: { true })
        let session1 = RemountNotificationSession(service: service1, allowsAuthorizationPrompt: false)

        let r1 = makeMountRecord(name: "WeChat.app", mountPoint: "/Users/t/WeChat", externalRoot: "/Volumes/AppPortsLib")
        let r2 = makeMountRecord(name: "QQ.app", mountPoint: "/Users/t/QQ", externalRoot: "/Volumes/AppPortsLib")
        await session1.beginLibraryImageIfNeeded(imageName: "AppPortsLib")
        await session1.recordLibraryImageOutcome(imageName: "AppPortsLib", succeeded: true, flushImmediately: false)
        await session1.beginPassIfNeeded(onlinePendingRecords: [r1, r2], targetNames: ["AppPortsLib"])
        await session1.recordPassOutcomes([
            .init(record: r1, state: .mounted),
            .init(record: r2, state: .mounted)
        ], attemptedRecordIDs: Set([r1.id, r2.id]), flushImmediatelyIfSettled: false)
        await session1.finishIfStarted()

        let delivered1 = await deliverer1.delivered
        #expect(delivered1.count == 2)
        #expect(delivered1[0].playSound == false)
        #expect(delivered1[1].playSound == true)
        #expect(delivered1[1].title == "外置数据已接回".localized)
        #expect(delivered1[1].body.contains("AppPortsLib"))
        #expect(delivered1[1].body.contains("2"))

        // Case 2: Data volumes mount first, then separate library image mounts before finish -> still strictly 2.
        let deliverer2 = FakeRemountDeliverer(status: .authorized)
        let service2 = RemountNotificationService(deliverer: deliverer2, isEnabledProvider: { true })
        let session2 = RemountNotificationSession(service: service2, allowsAuthorizationPrompt: false)

        await session2.beginPassIfNeeded(onlinePendingRecords: [r1], targetNames: ["ExFATDisk"])
        await session2.recordPassOutcomes([.init(record: r1, state: .mounted)],
                                          attemptedRecordIDs: Set([r1.id]),
                                          flushImmediatelyIfSettled: false)
        await session2.beginLibraryImageIfNeeded(imageName: "AppPortsLib")
        await session2.recordLibraryImageOutcome(imageName: "AppPortsLib", succeeded: true, flushImmediately: false)
        await session2.finishIfStarted()

        let delivered2 = await deliverer2.delivered
        #expect(delivered2.count == 2)
        #expect(delivered2[0].body.contains("ExFATDisk"))
        #expect(delivered2[1].body.contains("AppPortsLib"))
        #expect(delivered2[1].body.contains("1"))
    }

    @Test("AppLibraryImageRecovery.recoverSelected stays silent when offline or already mounted and notifies when mounting online")
    func libraryImageRecoveryNotificationContract() async throws {
        let suite = "AppPortsTests.LibraryImageNotif.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/Volumes/USB/MyLibrary.sparsebundle"))
        let volumeUUID = UUID().uuidString.uppercased()
        record.volumeUUID = volumeUUID
        record.backingVolumeUUID = "USB-BACKING-UUID"
        record.imageRelativePath = "MyLibrary.sparsebundle"
        try AppLibraryImageRecovery.save(record, defaults: defaults)
        defaults.set(record.mountPath, forKey: "ExternalDrivePath")

        // 1. Offline USB disk -> 0 notifications.
        let offlineDeliverer = FakeRemountDeliverer(status: .authorized)
        let offlineSession = RemountNotificationSession(
            service: RemountNotificationService(deliverer: offlineDeliverer, isEnabledProvider: { true }),
            allowsAuthorizationPrompt: false
        )
        let offlineService = AppLibraryImageService(
            mountedUUID: { _ in nil },
            files: AppLibraryImageFileAccess(inspect: { request in
                switch request {
                case .resolve: throw CocoaError(.fileNoSuchFile)
                default: return .init(value: false)
                }
            })
        )
        await AppLibraryImageRecovery.recoverSelected(
            defaults: defaults,
            service: offlineService,
            notificationSession: offlineSession
        )
        await offlineSession.finishIfStarted()
        #expect(await offlineDeliverer.delivered.isEmpty)

        // 2. Already mounted -> 0 notifications.
        let mountedDeliverer = FakeRemountDeliverer(status: .authorized)
        let mountedSession = RemountNotificationSession(
            service: RemountNotificationService(deliverer: mountedDeliverer, isEnabledProvider: { true }),
            allowsAuthorizationPrompt: false
        )
        let mountedService = AppLibraryImageService(
            mountedUUID: { _ in volumeUUID },
            files: AppLibraryImageFileAccess(inspect: { _ in .init(value: true) })
        )
        await AppLibraryImageRecovery.recoverSelected(
            defaults: defaults,
            service: mountedService,
            notificationSession: mountedSession
        )
        await mountedSession.finishIfStarted()
        #expect(await mountedDeliverer.delivered.isEmpty)

        // 3. Online backing image, unmounted, mount fails -> strictly 2 notifications (start + attention).
        let onlineFailDeliverer = FakeRemountDeliverer(status: .authorized)
        let onlineFailSession = RemountNotificationSession(
            service: RemountNotificationService(deliverer: onlineFailDeliverer, isEnabledProvider: { true }),
            allowsAuthorizationPrompt: false
        )
        let failingService = AppLibraryImageService(
            mountedUUID: { _ in nil },
            files: AppLibraryImageFileAccess(inspect: { request in
                switch request {
                case .resolve(let rec): return .init(record: rec)
                case .source: return .init(uuid: "USB-BACKING-UUID", value: true)
                case .occupied: return .init(value: true) // causes mount to fail with occupied mount point
                default: return .init(value: false)
                }
            })
        )
        await AppLibraryImageRecovery.recoverSelected(
            defaults: defaults,
            service: failingService,
            notificationSession: onlineFailSession
        )
        await onlineFailSession.finishIfStarted()
        let failDelivered = await onlineFailDeliverer.delivered
        #expect(failDelivered.count == 2)
        #expect(failDelivered[0].playSound == false)
        #expect(failDelivered[0].body.contains("MyLibrary"))
        #expect(failDelivered[1].playSound == true)
        #expect(failDelivered[1].title == "外置数据接回有待处理项".localized)
        #expect(failDelivered[1].body.contains("MyLibrary"))
    }

    // MARK: - Update Guardian System Notifications

    private actor FakeUpdateGuardianDeliverer: UpdateGuardianNotificationDelivering {
        var status: MigrationNotificationService.AuthorizationStatus
        var grantOnRequest: Bool
        private(set) var requestCount = 0
        private(set) var delivered: [UpdateGuardianNotificationService.Payload] = []

        init(status: MigrationNotificationService.AuthorizationStatus = .authorized, grantOnRequest: Bool = true) {
            self.status = status
            self.grantOnRequest = grantOnRequest
        }

        func authorizationStatus() async -> MigrationNotificationService.AuthorizationStatus { status }

        func requestAuthorization() async -> Bool {
            requestCount += 1
            if grantOnRequest { status = .authorized } else { status = .denied }
            return grantOnRequest
        }

        func deliver(_ payload: UpdateGuardianNotificationService.Payload) async throws {
            delivered.append(payload)
        }
    }

    @Test("UpdateGuardianNotificationService respects headless authorization, preference toggle, and terminal payloads")
    func updateGuardianNotificationRulesRespectHeadlessAndPreference() async {
        // 1. Headless mode (.notDetermined + allowsAuthorizationPrompt: false) never prompts and stays silent.
        let headlessDeliverer = FakeUpdateGuardianDeliverer(status: .notDetermined, grantOnRequest: true)
        let headlessService = UpdateGuardianNotificationService(deliverer: headlessDeliverer, isEnabledProvider: { true })
        await headlessService.notify(
            observedKey: "key-1",
            appName: "DeepSeek",
            outcome: .recovered,
            detail: "AppPorts 已成功接手并完成更新。".localized,
            allowsAuthorizationPrompt: false
        )
        #expect(await headlessDeliverer.requestCount == 0)
        #expect(await headlessDeliverer.delivered.isEmpty)

        // 2. Authorized headless run delivers all three outcomes with deterministic identifiers.
        let authorizedDeliverer = FakeUpdateGuardianDeliverer(status: .authorized)
        let authorizedService = UpdateGuardianNotificationService(deliverer: authorizedDeliverer, isEnabledProvider: { true })
        await authorizedService.notify(
            observedKey: "key-a",
            appName: "DeepSeek",
            outcome: .recovered,
            detail: "AppPorts 已成功接手并完成更新。".localized,
            allowsAuthorizationPrompt: false
        )
        await authorizedService.notify(
            observedKey: "key-b",
            appName: "DeepSeek",
            outcome: .rolledBack,
            detail: "新版签名校验失败，已自动回退至 1.0。\n第二行说明",
            allowsAuthorizationPrompt: false
        )
        await authorizedService.notify(
            observedKey: "key-c",
            appName: "DeepSeek",
            outcome: .attention,
            detail: "接手失败：磁盘已满\n将自动重试",
            allowsAuthorizationPrompt: false
        )
        await authorizedService.notify(
            observedKey: "moveout-deadbeef",
            appName: "Cursor",
            outcome: .pendingMoveOut,
            detail: "2.1.0",
            allowsAuthorizationPrompt: false
        )
        await authorizedService.notify(
            observedKey: "moveout-cafebabe",
            appName: "Slack",
            outcome: .pendingMoveOut,
            detail: nil,
            allowsAuthorizationPrompt: false
        )
        let delivered = await authorizedDeliverer.delivered
        #expect(delivered.count == 5)
        #expect(delivered[0].identifier == "appports-update-guardian-key-a")
        #expect(delivered[0].outcome == .recovered)
        #expect(delivered[0].title == "应用更新已接手完成".localized)
        #expect(delivered[0].body.contains("DeepSeek"))
        #expect(delivered[1].identifier == "appports-update-guardian-key-b")
        #expect(delivered[1].outcome == .rolledBack)
        #expect(delivered[1].title == "应用更新已回退".localized)
        #expect(delivered[1].body == "DeepSeek\n新版签名校验失败，已自动回退至 1.0。")
        #expect(delivered[2].identifier == "appports-update-guardian-key-c")
        #expect(delivered[2].outcome == .attention)
        #expect(delivered[2].title == "应用更新需要处理".localized)
        #expect(delivered[2].body == "DeepSeek\n接手失败：磁盘已满")
        #expect(delivered[3].identifier == "appports-update-guardian-moveout-deadbeef")
        #expect(delivered[3].outcome == .pendingMoveOut)
        #expect(delivered[3].title == "检测到本机新版应用".localized)
        #expect(delivered[3].body.contains("Cursor"))
        #expect(delivered[3].body.contains("2.1.0"))
        #expect(delivered[4].identifier == "appports-update-guardian-moveout-cafebabe")
        #expect(delivered[4].outcome == .pendingMoveOut)
        #expect(delivered[4].body.contains("Slack"))

        // 3. Disabled preference suppresses delivery completely.
        let disabledDeliverer = FakeUpdateGuardianDeliverer(status: .authorized)
        let disabledService = UpdateGuardianNotificationService(deliverer: disabledDeliverer, isEnabledProvider: { false })
        await disabledService.notify(
            observedKey: "key-d",
            appName: "DeepSeek",
            outcome: .recovered,
            detail: nil,
            allowsAuthorizationPrompt: true
        )
        #expect(await disabledDeliverer.delivered.isEmpty)
    }

    @Test("MigrationTaskCenter.updateObserved does not emit duplicate migration notifications")
    func observedUpdateTaskDoesNotTriggerDuplicateMigrationNotification() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ObservedUpdateNoDup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let deliverer = RecordingDeliverer(status: .authorized)
        let service = MigrationNotificationService(defaults: defaults, deliverer: deliverer)
        let center = MigrationTaskCenter(
            historyStore: MigrationTaskHistoryStore(fileURL: root.appendingPathComponent("history.json")),
            operationState: AppOperationState(notificationCenter: NotificationCenter()),
            makeOperationLock: { OperationLock(fileURL: root.appendingPathComponent("operation.lock"), writerAdmissionCheck: {}) },
            notificationService: service
        )
        let resources = MigrationResources(paths: [root.appendingPathComponent("App.app")])
        center.updateObserved(key: "shipit-1", title: "应用更新恢复 · Demo", resources: resources, status: .completed, message: "ok", result: .recovered)
        center.updateObserved(key: "shipit-2", title: "应用更新恢复 · Demo", resources: resources, status: .attention, message: "fail")
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await deliverer.delivered.isEmpty)
    }
}
