import Foundation
import Testing
@testable import AppPorts

@MainActor
struct MigrationTaskCenterTests {
    @Test("Single-record and global maintenance queue separately and repeated requests reuse their own row")
    func targetedMaintenanceDoesNotAdoptGlobalRetry() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hold = try #require(fixture.state.begin())
        let first = UUID(), second = UUID()
        func submit(_ ids: Set<UUID>) -> UUID {
            fixture.center.submit(title: "Retry", category: .appData,
                resources: MigrationResources(paths: [], keys: ["all-file-operations"], dataOperationIDs: ids),
                operation: { _ in nil })
        }
        let global = submit([]), a = submit([first]), b = submit([second])
        #expect(Set([global, a, b]).count == 3)
        #expect(submit([first]) == a)
        #expect(submit([]) == global)
        fixture.center.cancel([global, a, b])
        fixture.state.finish(hold)
    }

    @Test("A structured failure keeps one association across task display, history and diagnostics")
    func blockedTaskKeepsDiagnosticAssociation() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let failure = OperationBlockage(reason: .signaturePreparation,
            applicationURL: fixture.root.appendingPathComponent("Example.app"),
            blockingOperationID: UUID(), blockingPhase: "prepared")
        fixture.center.submit(title: "Synthetic signature dependency", category: .apps, resources: fixture.resources,
            operation: { progress in
                progress.begin(.verifying)
                throw failure
            })
        let job = try #require(fixture.center.detail)
        let worker = try #require(job.worker)
        await worker.value
        #expect(job.status == .attention)
        #expect(job.message == failure.localizedDescription)
        #expect(fixture.history.load().first?.message == job.message)
        #expect(fixture.reopen().jobs.first?.message == job.message)
        let summary = try #require(AppLogger.shared.recentOperationSummariesSnapshot().last { $0.operationID == job.id.uuidString })
        #expect(summary.errorCode == failure.diagnosticCode)
        #expect(summary.details["failure_stage"] == "verifying")
        #expect(summary.details["attempt_id"].flatMap(UUID.init(uuidString:)) != nil)
        #expect(summary.details["cause_failure_id"] == failure.failureID.uuidString)
        #expect(summary.details["cause_blocking_operation_id"] == failure.blockingOperationID?.uuidString)
    }

    @Test("An explicit retry replaces the failed attempt in the list and saved history")
    func retryUpdatesTheOriginalTask() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let center = fixture.center
        var retry: MigrationJob.RetryToken?
        let id = center.submit(title: "Migrate payload", category: .appData, resources: fixture.resources,
            recovery: { _, token in retry = token }, operation: { progress in
                progress.begin(.switching)
                throw Failure.applicationRunning
            })
        let original = try #require(center.detail)
        let firstWorker = try #require(original.worker)
        await firstWorker.value
        #expect(original.status == .attention)
        #expect(original.fraction > 0)
        #expect(center.hasAttention)
        #expect(!fixture.state.isBusy)
        #expect(retry == nil, "Recovery requires an explicit user action")
        original.recoveryAction?()
        let token = try #require(retry)

        // Old controls can outlive their sheet; a retry must own fresh controls.
        original.control.pause()
        original.control.cancel()
        let retriedID = center.submit(title: original.title, category: original.category,
            resources: fixture.resources, retrying: token, operation: { _ in nil })
        let retried = try #require(center.detail)
        #expect(retriedID == id)
        #expect(center.jobs.count == 1)
        #expect(retried !== original)
        #expect(retried.retryToken != token)
        #expect(retried.status == .running)
        #expect(retried.message.isEmpty)
        #expect(retried.fraction == 0)
        #expect(retried.finishedAt == nil)
        #expect(retried.createdAt >= original.createdAt)
        #expect(retried.startedAt != nil)
        #expect(retried.progress !== original.progress)
        #expect(!retried.control.snapshot().pauseRequested)
        #expect(!retried.control.snapshot().cancelled)
        #expect(fixture.state.isBusy)
        #expect(!center.hasAttention)
        let savedRunning = try #require(fixture.history.load().first)
        #expect(savedRunning.id == id)
        #expect(savedRunning.status == .running)
        #expect(savedRunning.fraction == 0)

        let retryWorker = try #require(retried.worker)
        await retryWorker.value
        #expect(retried.status == .completed)
        #expect(retried.fraction == 1)
        #expect(!center.hasAttention)
        #expect(!fixture.state.isBusy)
        let saved = fixture.history.load()
        #expect(saved.count == 1)
        #expect(saved.first?.id == id)
        #expect(saved.first?.status == .completed)
        #expect(saved.first?.paused == false)

        let reopened = fixture.reopen()
        #expect(reopened.jobs.count == 1)
        #expect(reopened.jobs.first?.id == id)
        #expect(reopened.jobs.first?.status == .completed)
        #expect(reopened.jobs.first?.fraction == 1)
        #expect(reopened.jobs.first?.recoveryAction == nil)
        #expect(!reopened.hasAttention)
    }

    @Test("Duplicate or late retry callbacks cannot execute again")
    func staleRetryIsIgnored() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let center = fixture.center
        let original = try await fixture.fail()
        let token = original.retryToken
        center.submit(title: original.title, category: original.category,
            resources: fixture.resources, retrying: token, operation: { _ in nil })
        let retry = try #require(center.detail)
        #expect(!center.canRetry(token))

        // Both clicks happen before the worker gets its first turn.
        center.submit(title: original.title, category: original.category,
            resources: fixture.resources, retrying: token, operation: { _ in
                Issue.record("A repeated click executed a second operation")
                return nil
            })
        #expect(center.jobs.count == 1)
        #expect(center.detail === retry)
        let worker = try #require(retry.worker)
        await worker.value

        center.submit(title: original.title, category: original.category,
            resources: fixture.resources, retrying: token, operation: { _ in
                Issue.record("A completed task was retried by an old callback")
                return nil
            })
        #expect(center.detail === retry)
        #expect(retry.status == .completed)
        #expect(retry.worker == nil)
        center.removeFinished([retry.id])
        center.submit(title: original.title, category: original.category,
            resources: fixture.resources, retrying: token, operation: { _ in
                Issue.record("A removed task was recreated by an old callback")
                return nil
            })
        #expect(center.jobs.isEmpty)
        #expect(fixture.history.load().isEmpty)
    }

    @Test("A failed retry keeps its latest error and rejects the previous attempt's dialog")
    func aNewFailureInvalidatesTheOldRetry() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try await fixture.fail()
        let center = fixture.center
        var nextRetry: MigrationJob.RetryToken?
        center.submit(title: original.title, category: original.category,
            resources: fixture.resources, retrying: original.retryToken,
            recovery: { _, token in nextRetry = token }, operation: { _ in throw Failure.offline })
        let failedRetry = try #require(center.detail)
        let worker = try #require(failedRetry.worker)
        await worker.value
        #expect(failedRetry.status == .attention)
        #expect(failedRetry.message == Failure.offline.localizedDescription)
        failedRetry.recoveryAction?()
        #expect(nextRetry == failedRetry.retryToken)
        #expect(center.canRetry(failedRetry.retryToken))
        #expect(!center.canRetry(original.retryToken))
        center.submit(title: original.title, category: original.category,
            resources: fixture.resources, retrying: original.retryToken, operation: { _ in
                Issue.record("A previous attempt's dialog retried a newer failure")
                return nil
            })
        #expect(center.detail === failedRetry)
        #expect(failedRetry.worker == nil)
        #expect(center.jobs.count == 1)
        #expect(fixture.history.load().first?.message == Failure.offline.localizedDescription)
    }

    @Test("A separate operation on the same paths does not rewrite a prior failure")
    func samePathsDoNotImplyARetry() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try await fixture.fail()
        let id = fixture.center.submit(title: original.title, category: original.category,
            resources: fixture.resources, operation: { _ in nil })
        let newJob = try #require(fixture.center.detail)
        let worker = try #require(newJob.worker)
        await worker.value
        #expect(id != original.id)
        #expect(fixture.center.jobs.count == 2)
        #expect(original.status == .attention)
        #expect(newJob.status == .completed)
    }

    @Test("A cleanup warning is still attention after retry and restart")
    func cleanupWarningDoesNotBecomeMigrationSuccess() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try await fixture.fail()
        fixture.center.submit(title: original.title, category: original.category,
            resources: fixture.resources, retrying: original.retryToken,
            operation: { _ in "Retained copy requires attention" })
        let retried = try #require(fixture.center.detail)
        let worker = try #require(retried.worker)
        await worker.value
        #expect(retried.status == .attention)
        #expect(retried.recoveryAction == nil, "Cleanup must use the ledger, not repeat the migration")
        #expect(fixture.reopen().jobs.first?.status == .attention)
    }

    @Test("Restarted history is display-only", arguments: [MigrationJob.Status.queued, .running, .attention])
    func interruptedHistoryNeverExecutes(status: MigrationJob.Status) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let job = MigrationJob(title: "Migrate payload", category: .appData, resources: fixture.resources)
        job.status = status
        job.restoredElapsed = 120
        job.restoredFraction = 0.88
        fixture.history.save([.init(job)])
        let center = fixture.reopen()
        center.schedule()
        let loaded = try #require(center.jobs.first)
        #expect(loaded.status == .attention)
        #expect(loaded.elapsed == 120)
        #expect(loaded.fraction == 0.88)
        #expect(loaded.worker == nil)
        #expect(loaded.operation == nil)
        #expect(loaded.recoveryAction == nil)
        #expect(!center.canRetry(job.retryToken), "Retry tokens do not survive process restart")
        #expect(!center.hasUnfinishedJobs)
    }

    private enum Failure: String, LocalizedError {
        case applicationRunning, offline
        var errorDescription: String? { rawValue }
    }

    @Test("Observed updates keep one persisted result without claiming migration execution")
    func observedUpdateHistoryAndControls() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let job = fixture.center.updateObserved(key: "update-request", title: "Update fixture", resources: fixture.resources,
            status: .running, message: "Copying")
        #expect(fixture.center.unfinishedCount == 1)
        let token = try #require(fixture.state.begin(), "Observed work must not block its worker's operation token")
        fixture.center.pause([job.id])
        fixture.center.cancel([job.id])
        #expect(!job.control.snapshot().pauseRequested)
        #expect(!job.control.snapshot().cancelled)
        #expect(job.worker == nil && job.operation == nil)
        fixture.state.finish(token)
        var rollbackCalls = 0
        fixture.center.updateObserved(key: "update-request", title: "Update fixture", resources: fixture.resources,
            status: .attention, message: "Failed", recovery: { rollbackCalls += 1 })
        fixture.center.updateObserved(key: "update-request", title: "Update fixture", resources: fixture.resources,
            status: .running, message: "Retrying")
        #expect(fixture.center.jobs.count == 1)
        #expect(fixture.center.jobs.first?.id == job.id)
        job.recoveryAction?()
        #expect(rollbackCalls == 1, "Rollback stays reachable during automatic retry")
        fixture.center.updateObserved(key: "update-request", title: "Update fixture", resources: fixture.resources,
            status: .completed, message: "Rolled back", result: .rolledBack)
        #expect(job.recoveryAction == nil)
        let loaded = try #require(fixture.reopen().jobs.first)
        #expect(loaded.observedKey == "update-request")
        #expect(loaded.observedResult == .rolledBack)
        #expect(loaded.message == "Rolled back")
        #expect(!loaded.supportsExecutionControls)
    }

    @Test("Existing history without observed fields still loads")
    func existingHistoryRemainsCompatible() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let job = MigrationJob(title: "Original history", category: .apps, resources: fixture.resources)
        job.status = .completed
        let encoded = try JSONEncoder().encode([MigrationTaskHistoryStore.Entry(job)])
        var entries = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        entries[0].removeValue(forKey: "observedKey")
        entries[0].removeValue(forKey: "observedResult")
        try JSONSerialization.data(withJSONObject: entries).write(to: fixture.root.appendingPathComponent("history.json"))
        let loaded = try #require(fixture.reopen().jobs.first)
        #expect(loaded.title == "Original history")
        #expect(loaded.supportsExecutionControls)
    }

    @Test("Conflicting unfinished operations on overlapping subjectPaths reuse the running job instead of queuing")
    func conflictingOperationOnSameSubjectOpensRunningJob() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let account = fixture.root.appendingPathComponent("xwechat_files/wxid_1")
        let member = account.appendingPathComponent("msg/file")
        let firstResources = MigrationResources(
            paths: [account, member, fixture.root.appendingPathComponent("WeChat.app")],
            keys: ["apfs-layout", "application:com.tencent.xinWeChat"],
            subjectPaths: [account, member]
        )
        let runningID = fixture.center.submit(
            title: "Migrate split",
            category: .appData,
            resources: firstResources,
            presentDetails: true,
            operation: { _ in
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                throw CancellationError()
            }
        )
        fixture.center.detailID = nil

        let reverseResources = MigrationResources(
            paths: [account, member, fixture.root.appendingPathComponent("WeChat.app")],
            keys: ["apfs-layout", "application:com.tencent.xinWeChat"],
            subjectPaths: [account, member]
        )
        let duplicateID = fixture.center.submit(
            title: "Restore split",
            category: .appData,
            resources: reverseResources,
            presentDetails: true,
            operation: { _ in
                Issue.record("Conflicting reverse task must not enqueue")
                return nil
            }
        )
        #expect(duplicateID == runningID)
        #expect(fixture.center.jobs.count == 1)
        #expect(fixture.center.detailID == runningID)
        fixture.center.cancel([runningID])
        await fixture.center.jobs.first?.worker?.value
    }

    @Test("Disjoint subjectPaths sharing lock keys still queue while row matching stays scoped")
    func disjointSubjectsSharingAppQueueCleanly() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let appURL = fixture.root.appendingPathComponent("WeChat.app")
        let account1 = fixture.root.appendingPathComponent("xwechat_files/wxid_1")
        let account2 = fixture.root.appendingPathComponent("xwechat_files/wxid_2")
        let id1 = fixture.center.submit(
            title: "Migrate account 1",
            category: .appData,
            resources: MigrationResources(
                paths: [account1, appURL],
                keys: ["apfs-layout", "application:com.tencent.xinWeChat"],
                subjectPaths: [account1]
            ),
            operation: { _ in
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                throw CancellationError()
            }
        )
        let id2 = fixture.center.submit(
            title: "Migrate account 2",
            category: .appData,
            resources: MigrationResources(
                paths: [account2, appURL],
                keys: ["apfs-layout", "application:com.tencent.xinWeChat"],
                subjectPaths: [account2]
            ),
            operation: { _ in nil }
        )
        #expect(id1 != id2)
        #expect(fixture.center.jobs.count == 2)
        #expect(fixture.center.activeJob(overlappingSubject: [account1])?.id == id1)
        #expect(fixture.center.activeJob(overlappingSubject: [account2])?.id == id2)
        #expect(fixture.center.activeJob(overlappingAllPaths: [appURL])?.id == id1)
        #expect(fixture.center.jobs.first(where: { $0.id == id2 })?.badgeStatus == "等待中")
        fixture.center.cancel([id1])
        await fixture.center.jobs.first(where: { $0.id == id1 })?.worker?.value
        await fixture.center.jobs.first(where: { $0.id == id2 })?.worker?.value
        #expect(fixture.center.jobs.first(where: { $0.id == id2 })?.status == .completed)
    }

    @Test("Queued wait time is excluded from elapsed duration")
    func queuedWaitExcludedFromElapsedDuration() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hold = try #require(fixture.state.begin())
        let id = fixture.center.submit(title: "Queued wait", category: .appData, resources: fixture.resources) { _ in
            try await Task.sleep(nanoseconds: 30_000_000)
            return nil
        }
        let job = try #require(fixture.center.jobs.first(where: { $0.id == id }))
        #expect(job.status == .queued)
        #expect(job.elapsed == 0)
        try await Task.sleep(nanoseconds: 60_000_000)
        #expect(job.elapsed == 0)
        fixture.state.finish(hold)
        fixture.center.schedule()
        await job.worker?.value
        #expect(job.status == .completed)
        let started = try #require(job.startedUptime)
        let finished = try #require(job.finishedAt)
        #expect(started >= job.createdAt)
        #expect(job.elapsed == finished - started)
    }

    @Test("Paused jobs freeze elapsed duration until resumed or finished")
    func pausedJobFreezesElapsedDuration() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let gate = AsyncGate()
        let reachedCheckpoint = AsyncGate()
        let pauseApplied = AsyncGate()
        let id = fixture.center.submit(title: "Paused elapsed", category: .appData, resources: fixture.resources) { _ in
            try await Task.sleep(nanoseconds: 40_000_000)
            await reachedCheckpoint.open()
            await pauseApplied.wait()
            try await MigrationExecution.control?.checkpointAsync()
            await gate.wait()
            return nil
        }
        let job = try #require(fixture.center.jobs.first(where: { $0.id == id }))
        await reachedCheckpoint.wait()
        fixture.center.pause([id])
        await pauseApplied.open()
        let deadline = Date().addingTimeInterval(2)
        while !job.control.snapshot().paused, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(job.control.snapshot().paused)
        let frozen = job.elapsed
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(abs(job.elapsed - frozen) < 0.001)

        fixture.center.resume([id])
        try await Task.sleep(nanoseconds: 80_000_000)
        await gate.open()
        await job.worker?.value
        #expect(job.status == .completed)
        #expect(job.elapsed >= frozen + 0.05)
        #expect(job.elapsed < frozen + 0.5)
    }

    @Test("Pause requested inside critical section does not persist as paused after completion")
    func pauseRequestedInCriticalSectionClearsOnCompletion() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let gate = AsyncGate()
        let entered = AsyncGate()
        let id = fixture.center.submit(title: "Critical completion", category: .appData, resources: fixture.resources) { _ in
            MigrationExecution.control?.setCriticalSection(true)
            await entered.open()
            await gate.wait()
            MigrationExecution.control?.setCriticalSection(false)
            return nil
        }
        let job = try #require(fixture.center.jobs.first(where: { $0.id == id }))
        await entered.wait()
        fixture.center.pause([id])
        #expect(job.control.snapshot().pauseRequested)
        await gate.open()
        await job.worker?.value
        #expect(job.status == .completed)
        #expect(!job.restoredPaused)
        #expect(!job.control.snapshot().pauseRequested)
        #expect(MigrationTaskHistoryStore.Entry(job).paused == false)
        let reloaded = try #require(fixture.reopen().jobs.first(where: { $0.id == id }))
        #expect(reloaded.status == .completed)
        #expect(!reloaded.restoredPaused)
        #expect(reloaded.stateTitle == MigrationJob.Status.completed.title)
    }

    @Test("activeJob returns nil once jobs finish and still matches unfinished jobs")
    func activeJobSkipsFinishedJobsAndMatchesUnfinished() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let appURL = fixture.root.appendingPathComponent("Sample.app")
        let completedResources = MigrationResources(paths: [appURL], keys: ["application:sample"], subjectPaths: [appURL])

        #expect(fixture.center.activeJob(overlappingSubject: [appURL]) == nil)
        #expect(fixture.center.activeJob(overlappingAllPaths: [appURL]) == nil)

        let finishedID = fixture.center.submit(title: "Finished job", category: .apps, resources: completedResources) { _ in nil }
        let finishedJob = try #require(fixture.center.jobs.first(where: { $0.id == finishedID }))
        await finishedJob.worker?.value
        #expect(finishedJob.status == .completed)

        #expect(fixture.center.activeJob(overlappingSubject: [appURL]) == nil)
        #expect(fixture.center.activeJob(overlappingAllPaths: [appURL]) == nil)

        let gate = AsyncGate()
        let runningID = fixture.center.submit(title: "Running job", category: .apps, resources: completedResources) { _ in
            await gate.wait()
            return nil
        }
        #expect(fixture.center.activeJob(overlappingSubject: [appURL])?.id == runningID)
        #expect(fixture.center.activeJob(overlappingAllPaths: [appURL])?.id == runningID)

        await gate.open()
        let runningJob = try #require(fixture.center.jobs.first(where: { $0.id == runningID }))
        await runningJob.worker?.value
        #expect(fixture.center.activeJob(overlappingSubject: [appURL]) == nil)
        #expect(fixture.center.activeJob(overlappingAllPaths: [appURL]) == nil)
    }

    @Test("Clean automatic rollback marks job as rolledBackCleanly and persists across reload")
    func cleanAutomaticRollbackPersistsFlag() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let cleanID = fixture.center.submit(title: "Clean rollback", category: .directories, resources: fixture.resources) { _ in
            throw ContainerVolumeMigrator.AutomaticRecoveryError.restored(
                operation: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
                retainedDetails: nil
            )
        }
        let cleanJob = try #require(fixture.center.jobs.first(where: { $0.id == cleanID }))
        await cleanJob.worker?.value
        #expect(cleanJob.status == .failed)
        #expect(cleanJob.rolledBackCleanly)
        #expect(!fixture.center.hasAttention)

        let retainedID = fixture.center.submit(title: "Retained rollback", category: .directories, resources: fixture.resources) { _ in
            throw ContainerVolumeMigrator.AutomaticRecoveryError.restored(
                operation: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
                retainedDetails: "Retained copy remains"
            )
        }
        let retainedJob = try #require(fixture.center.jobs.first(where: { $0.id == retainedID }))
        await retainedJob.worker?.value
        #expect(retainedJob.status == .attention)
        #expect(!retainedJob.rolledBackCleanly)
        #expect(fixture.center.hasAttention)

        let reopened = fixture.reopen()
        #expect(reopened.jobs.first(where: { $0.id == cleanID })?.status == .failed)
        #expect(reopened.jobs.first(where: { $0.id == cleanID })?.rolledBackCleanly == true)
        #expect(reopened.jobs.first(where: { $0.id == retainedID })?.status == .attention)
        #expect(reopened.jobs.first(where: { $0.id == retainedID })?.rolledBackCleanly == false)
    }

    @Test("Pre-operation failures finish as non-actionable failed and clear with completed history")
    func preOperationFailuresAreFailedAndClearable() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let preflightID = fixture.center.submit(
            title: "Preflight blocked",
            category: .apps,
            resources: fixture.resources,
            preflight: { _ in throw Failure.offline },
            operation: { _ in return nil }
        )
        let preflightJob = try #require(fixture.center.jobs.first { $0.id == preflightID })
        await preflightJob.worker?.value
        #expect(preflightJob.status == .failed)
        #expect(preflightJob.recoveryAction == nil)
        #expect(!fixture.center.hasAttention)

        let dummyProc = WriterProcessIdentity(processID: 999, userID: 501, startSeconds: 1, startMicroseconds: 0, executablePath: "/tmp/AppPorts")
        let admissionID = fixture.center.submit(
            title: "Writer admission blocked",
            category: .apps,
            resources: fixture.resources,
            operation: { _ in throw WriterAdmissionError.incompatibleWriter(dummyProc, "no presence") }
        )
        let admissionJob = try #require(fixture.center.jobs.first { $0.id == admissionID })
        await admissionJob.worker?.value
        #expect(admissionJob.status == .failed)
        #expect(admissionJob.recoveryAction == nil)
        #expect(!fixture.center.hasAttention)

        let lockBlockID = fixture.center.submit(
            title: "Lock busy",
            category: .directories,
            resources: fixture.resources,
            operation: { _ in throw OperationBlockage(reason: .globalLockBusy) }
        )
        let lockBlockJob = try #require(fixture.center.jobs.first { $0.id == lockBlockID })
        await lockBlockJob.worker?.value
        #expect(lockBlockJob.status == .failed)
        #expect(!fixture.center.hasAttention)

        // saveHistoryForExit drops clearable (.completed/.failed) when enabled
        let prev = UserDefaults.standard.object(forKey: MigrationTaskHistoryStore.clearCompletedOnExitKey)
        defer {
            if let prev {
                UserDefaults.standard.set(prev, forKey: MigrationTaskHistoryStore.clearCompletedOnExitKey)
            } else {
                UserDefaults.standard.removeObject(forKey: MigrationTaskHistoryStore.clearCompletedOnExitKey)
            }
        }
        UserDefaults.standard.set(true, forKey: MigrationTaskHistoryStore.clearCompletedOnExitKey)
        fixture.center.saveHistoryForExit()
        #expect(fixture.history.load().isEmpty)

        // clearCompleted removes .failed while leaving .attention intact
        let pendingJob = try await fixture.fail()
        #expect(fixture.center.hasAttention)
        fixture.center.clearCompleted()
        #expect(fixture.center.jobs.map(\.id) == [pendingJob.id])
    }

    @Test("In-operation failure uses pending ledger check to decide between failed and attention")
    func pendingLedgerCheckClassifiesOperationFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MigrationTaskLedgerCheck-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lockURL = root.appendingPathComponent("operation.lock")
        let resources = MigrationResources(paths: [root.appendingPathComponent("payload")])

        let cleanCenter = MigrationTaskCenter(
            historyStore: MigrationTaskHistoryStore(fileURL: root.appendingPathComponent("clean.json")),
            operationState: AppOperationState(notificationCenter: NotificationCenter()),
            makeOperationLock: { OperationLock(fileURL: lockURL, writerAdmissionCheck: {}) },
            pendingLedgerCheck: { _ in false }
        )
        let cleanID = cleanCenter.submit(title: "No ledger", category: .apps, resources: resources) { _ in
            throw Failure.offline
        }
        let cleanJob = try #require(cleanCenter.jobs.first { $0.id == cleanID })
        await cleanJob.worker?.value
        #expect(cleanJob.status == .failed)
        #expect(!cleanCenter.hasAttention)

        let pendingCenter = MigrationTaskCenter(
            historyStore: MigrationTaskHistoryStore(fileURL: root.appendingPathComponent("pending.json")),
            operationState: AppOperationState(notificationCenter: NotificationCenter()),
            makeOperationLock: { OperationLock(fileURL: lockURL, writerAdmissionCheck: {}) },
            pendingLedgerCheck: { _ in true }
        )
        let pendingID = pendingCenter.submit(title: "Has ledger", category: .apps, resources: resources) { _ in
            throw Failure.offline
        }
        let pendingJob = try #require(pendingCenter.jobs.first { $0.id == pendingID })
        await pendingJob.worker?.value
        #expect(pendingJob.status == .attention)
        #expect(pendingCenter.hasAttention)
    }

    @Test("reconcileAttentionHistory downgrades only legacy attention rows with no pending records")
    func reconcileAttentionHistoryDowngradesStaleRows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MigrationTaskReconcile-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = MigrationTaskHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        let lockURL = root.appendingPathComponent("operation.lock")
        let staleURL = root.appendingPathComponent("MoveChat.app")
        let activeURL = root.appendingPathComponent("KeepMe.app")

        let staleJob = MigrationJob(title: "迁移应用 · MoveChat.app", category: .apps, resources: MigrationResources(paths: [staleURL]))
        staleJob.status = .attention
        staleJob.message = "old writer admission error"

        let activeLedgerJob = MigrationJob(title: "迁移应用 · KeepMe.app", category: .apps, resources: MigrationResources(paths: [activeURL]))
        activeLedgerJob.status = .attention
        activeLedgerJob.message = "pending record"

        let observedJob = MigrationJob(title: "更新接手 · Observed.app", category: .apps,
                                       resources: MigrationResources(paths: [staleURL]), observedKey: "obs-1")
        observedJob.status = .attention
        observedJob.message = "needs rollback"

        let stalePausedJob = MigrationJob(title: "迁移应用 · PausedStale.app", category: .apps,
                                          resources: MigrationResources(paths: [staleURL]))
        stalePausedJob.status = .attention
        stalePausedJob.restoredPaused = true
        stalePausedJob.message = "paused without ledger"

        let activePausedJob = MigrationJob(title: "迁移应用 · PausedActive.app", category: .apps,
                                           resources: MigrationResources(paths: [activeURL]))
        activePausedJob.status = .attention
        activePausedJob.restoredPaused = true
        activePausedJob.message = "paused with ledger"

        history.save([.init(staleJob), .init(activeLedgerJob), .init(observedJob), .init(stalePausedJob), .init(activePausedJob)])

        let center = MigrationTaskCenter(
            historyStore: history,
            operationState: AppOperationState(notificationCenter: NotificationCenter()),
            makeOperationLock: { OperationLock(fileURL: lockURL, writerAdmissionCheck: {}) },
            pendingLedgerCheck: { scope in
                scope.resources.paths.contains(activeURL.standardizedFileURL.path)
            }
        )
        #expect(center.hasAttention)
        await center.reconcileAttentionHistory()

        #expect(center.jobs.first(where: { $0.id == staleJob.id })?.status == .failed)
        #expect(center.jobs.first(where: { $0.id == activeLedgerJob.id })?.status == .attention)
        #expect(center.jobs.first(where: { $0.id == observedJob.id })?.status == .attention)
        #expect(center.jobs.first(where: { $0.id == stalePausedJob.id })?.status == .failed)
        #expect(center.jobs.first(where: { $0.id == stalePausedJob.id })?.restoredPaused == false)
        #expect(center.jobs.first(where: { $0.id == activePausedJob.id })?.status == .attention)
        #expect(center.jobs.first(where: { $0.id == activePausedJob.id })?.restoredPaused == true)
        #expect(center.hasAttention)
        #expect(history.load().first(where: { $0.id == staleJob.id })?.status == .failed)
        #expect(history.load().first(where: { $0.id == stalePausedJob.id })?.status == .failed)
    }

    @Test("recoveryHandler only triggers attention for actionable errors or pending ledger records")
    func recoveryHandlerFiltersUnactionableErrors() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MigrationTaskRecoveryFilter-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lockURL = root.appendingPathComponent("operation.lock")
        let resources = MigrationResources(paths: [root.appendingPathComponent("payload")])

        let center = MigrationTaskCenter(
            historyStore: MigrationTaskHistoryStore(fileURL: root.appendingPathComponent("history.json")),
            operationState: AppOperationState(notificationCenter: NotificationCenter()),
            makeOperationLock: { OperationLock(fileURL: lockURL, writerAdmissionCheck: {}) },
            pendingLedgerCheck: { _ in false }
        )

        let plainID = center.submit(
            title: "Plain mount failure",
            category: .directories,
            resources: resources,
            recovery: { _, _ in },
            operation: { _ in throw Failure.offline }
        )
        let plainJob = try #require(center.jobs.first { $0.id == plainID })
        await plainJob.worker?.value
        #expect(plainJob.status == .failed)
        #expect(plainJob.recoveryAction == nil)
        #expect(!center.hasAttention)

        let unlockID = center.submit(
            title: "Locked APFS volume",
            category: .directories,
            resources: resources,
            recovery: { _, _ in },
            operation: { _ in throw APFSVolumeEncryption.Failure.waitingForUnlock("VOL-1") }
        )
        let unlockJob = try #require(center.jobs.first { $0.id == unlockID })
        await unlockJob.worker?.value
        #expect(unlockJob.status == .attention)
        #expect(unlockJob.recoveryAction != nil)
        #expect(center.hasAttention)

        let passphraseID = center.submit(
            title: "Encrypted sparsebundle",
            category: .directories,
            resources: resources,
            recovery: { _, _ in },
            operation: { _ in throw BackingVolumeError.passphraseRequired(volumeUUID: "VOL-2") }
        )
        let passphraseJob = try #require(center.jobs.first { $0.id == passphraseID })
        await passphraseJob.worker?.value
        #expect(passphraseJob.status == .attention)
        #expect(passphraseJob.recoveryAction != nil)
    }

    @Test("Exclusive all-file-operations jobs with distinct subjects or categories queue separately without swallowing")
    func distinctSubjectAllFileOperationsQueueSeparately() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hold = try #require(fixture.state.begin())
        let imageA = fixture.root.appendingPathComponent("PoolA.sparsebundle")
        let imageB = fixture.root.appendingPathComponent("PoolB.sparsebundle")

        let compactA = fixture.center.submit(
            title: "Compact A",
            category: .directories,
            resources: MigrationResources(paths: [imageA], keys: ["all-file-operations"]),
            operation: { _ in nil }
        )
        let compactB = fixture.center.submit(
            title: "Compact B",
            category: .directories,
            resources: MigrationResources(paths: [imageB], keys: ["all-file-operations"]),
            operation: { _ in nil }
        )
        let globalData = fixture.center.submit(
            title: "Retry Data",
            category: .appData,
            resources: MigrationResources(paths: [], keys: ["all-file-operations"]),
            operation: { _ in nil }
        )
        let globalApps = fixture.center.submit(
            title: "Cleanup Apps",
            category: .apps,
            resources: MigrationResources(paths: [], keys: ["all-file-operations"]),
            operation: { _ in nil }
        )

        // All four represent distinct work items and must not swallow one another.
        #expect(Set([compactA, compactB, globalData, globalApps]).count == 4)

        // Duplicate clicks on the same subject or same global category still deduplicate.
        let duplicateA = fixture.center.submit(
            title: "Compact A again",
            category: .directories,
            resources: MigrationResources(paths: [imageA], keys: ["all-file-operations"]),
            operation: { _ in nil }
        )
        let duplicateData = fixture.center.submit(
            title: "Retry Data again",
            category: .appData,
            resources: MigrationResources(paths: [], keys: ["all-file-operations"]),
            operation: { _ in nil }
        )
        #expect(duplicateA == compactA)
        #expect(duplicateData == globalData)

        fixture.center.cancel([compactA, compactB, globalData, globalApps])
        fixture.state.finish(hold)
    }

    @Test("Cancelling a queued job invokes its completion closure so UI busy flags cannot stick")
    func cancellingQueuedJobInvokesCompletion() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hold = try #require(fixture.state.begin())
        var completionCalled = false

        let id = fixture.center.submit(
            title: "Queued Consolidation",
            category: .appData,
            resources: MigrationResources(paths: [fixture.root.appendingPathComponent("Dir")], keys: ["all-file-operations"]),
            operation: { _ in nil },
            completion: { completionCalled = true }
        )
        let job = try #require(fixture.center.jobs.first(where: { $0.id == id }))
        #expect(job.status == .queued)
        #expect(!completionCalled)

        fixture.center.cancel([id])
        #expect(job.status == .cancelled)
        #expect(completionCalled)
        fixture.state.finish(hold)
    }

    @Test("Clean automatic rollback of a cancelled operation marks job cancelled instead of attention")
    func cleanRollbackOfCancelledOperationMarksCancelled() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let cancelledID = fixture.center.submit(title: "Cancelled mount migration", category: .appData, resources: fixture.resources) { _ in
            throw ContainerVolumeMigrator.AutomaticRecoveryError.restored(
                operation: CancellationError(),
                retainedDetails: nil
            )
        }
        let cancelledJob = try #require(fixture.center.jobs.first(where: { $0.id == cancelledID }))
        await cancelledJob.worker?.value
        #expect(cancelledJob.status == .cancelled)
        #expect(cancelledJob.rolledBackCleanly)

        // When rollback left retained items behind, keep `.attention` so the user still sees cleanup guidance.
        let retainedCancelID = fixture.center.submit(title: "Cancelled with retained cleanup", category: .appData, resources: fixture.resources) { _ in
            throw ContainerVolumeMigrator.AutomaticRecoveryError.restored(
                operation: CancellationError(),
                retainedDetails: "Retained copy remains"
            )
        }
        let retainedJob = try #require(fixture.center.jobs.first(where: { $0.id == retainedCancelID }))
        await retainedJob.worker?.value
        #expect(retainedJob.status == .attention)
        #expect(!retainedJob.rolledBackCleanly)

        let reopened = fixture.reopen()
        #expect(reopened.jobs.first(where: { $0.id == cancelledID })?.status == .cancelled)
        #expect(reopened.jobs.first(where: { $0.id == cancelledID })?.rolledBackCleanly == true)
    }

    @Test("DataTransferProgress latches failureStage before recovery/cleanup and resets on new copy")
    func failureStageLatchesBeforeRecoveryAndResets() {
        var now: TimeInterval = 100
        let progress = DataTransferProgress(clock: { now })
        progress.begin(.preparing)
        progress.begin(.scanning)
        progress.begin(.copying)
        #expect(progress.snapshot().failureStage == nil)

        progress.begin(.recovering)
        #expect(progress.snapshot().stage == .recovering)
        #expect(progress.snapshot().failureStage == .copying)

        // Rollback cleanup must not overwrite the latched failure stage.
        progress.begin(.cleaning)
        #expect(progress.snapshot().stage == .cleaning)
        #expect(progress.snapshot().failureStage == .copying)

        progress.clearFailureStage()
        #expect(progress.snapshot().failureStage == nil)

        progress.begin(.verifying)
        progress.begin(.recovering)
        #expect(progress.snapshot().failureStage == .verifying)

        progress.observeNewCopy(tracksEntrySwitchBoundaries: true)
        #expect(progress.snapshot().failureStage == nil)
    }

    @Test("任务提交后立即展示详情与进度，不等待耗时操作完成")
    func detailAppearsBeforeOperationFinishes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let started = AsyncGate()
        let release = AsyncGate()
        let id = fixture.center.submit(title: "目录迁移", category: .directories,
            resources: fixture.resources,
            operation: { progress in
                progress.begin(.preparing, detail: "正在检查…")
                await started.open()
                await release.wait()
                return nil
            })
        let job = try #require(fixture.center.detail)
        #expect(job.id == id)
        #expect(fixture.center.detailID == id)
        #expect(!job.status.isFinished)
        await started.wait()
        #expect(job.status == .running)
        await release.open()
        let worker = try #require(job.worker)
        await worker.value
        #expect(job.status == .completed)
    }

    @Test("preflight 在获取全局 OperationLock 之前运行，且取消不会误判为失败")
    func preflightRunsBeforeAcquiringOperationLock() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let externalLock = OperationLock(fileURL: fixture.lockURL, writerAdmissionCheck: {})
        #expect(await externalLock.acquire(timeout: 2))

        let preflightStarted = AsyncGate()
        let operationStarted = AsyncGate()
        let id = fixture.center.submit(
            title: "目录迁移",
            category: .directories,
            resources: fixture.resources,
            preflight: { progress in
                progress.begin(.preparing, detail: "正在检查…")
                await preflightStarted.open()
            },
            operation: { _ in
                await operationStarted.open()
                return nil
            }
        )
        let job = try #require(fixture.center.jobs.first { $0.id == id })
        // Preflight must run immediately even while externalLock holds OperationLock.
        await preflightStarted.wait()
        #expect(job.status == .running)
        externalLock.release()
        await operationStarted.wait()
        let worker = try #require(job.worker)
        await worker.value
        #expect(job.status == .completed)

        // Cancellation inside preflight marks the job .cancelled rather than .attention.
        let cancelID = fixture.center.submit(
            title: "目录迁移取消",
            category: .directories,
            resources: fixture.resources,
            preflight: { _ in throw CancellationError() },
            operation: { _ in return nil }
        )
        let cancelJob = try #require(fixture.center.jobs.first { $0.id == cancelID })
        if let cancelWorker = cancelJob.worker { await cancelWorker.value }
        #expect(cancelJob.status == .cancelled)
    }

    @Test("WriterInterventionPanel 在展示中或排队中被取消任务时立即释放并推进队列")
    func writerInterventionPanelRespondsToTaskCancellation() async throws {
        var shownPaths: [String] = []
        var dismissedPaths: [String] = []
        var completions: [String: @MainActor (Bool) -> Void] = [:]
        let firstShown = AsyncGate()
        let thirdShown = AsyncGate()

        let panel = WriterInterventionPanel { targetPath, _, complete in
            shownPaths.append(targetPath)
            completions[targetPath] = complete
            if targetPath == "/tmp/first" {
                Task { await firstShown.open() }
            } else if targetPath == "/tmp/third" {
                Task { await thirdShown.open() }
            }
            return { dismissedPaths.append(targetPath) }
        }
        let writer = WriterProcess(pid: 4242, name: "Editor", paths: ["/tmp/first/data"])

        // 1. Queued cancellation: cancel second while first is active; second must never be shown.
        let firstTask = Task { await panel.present(targetPath: "/tmp/first", processes: [writer]) }
        await firstShown.wait()
        let secondTask = Task { await panel.present(targetPath: "/tmp/second", processes: [writer]) }
        let thirdTask = Task { await panel.present(targetPath: "/tmp/third", processes: [writer]) }
        while panel.queuedCountForTesting < 2 {
            await Task.yield()
        }
        secondTask.cancel()
        #expect(await secondTask.value == false)
        #expect(!shownPaths.contains("/tmp/second"))

        // 2. Active cancellation: cancel first while it is displayed; first dismisses and third advances.
        firstTask.cancel()
        #expect(await firstTask.value == false)
        #expect(dismissedPaths.contains("/tmp/first"))
        await thirdShown.wait()
        #expect(shownPaths == ["/tmp/first", "/tmp/third"])

        // Completing third normally returns true.
        completions["/tmp/third"]?(true)
        #expect(await thirdTask.value == true)

        // 3. Cancelling a MigrationTaskCenter job while awaiting WriterInterventionPanel finishes as .cancelled.
        let fixture = try Fixture()
        defer { fixture.remove() }
        let jobPromptShown = AsyncGate()
        let jobPanel = WriterInterventionPanel { _, _, _ in
            Task { await jobPromptShown.open() }
            return {}
        }
        let jobID = fixture.center.submit(
            title: "目录迁移占用弹窗取消",
            category: .directories,
            resources: fixture.resources,
            preflight: { _ in
                let allowed = await jobPanel.present(targetPath: "/tmp/job", processes: [writer])
                guard allowed else { throw CancellationError() }
            },
            operation: { _ in
                Issue.record("Cancelled job must not execute operation after writer prompt cancellation")
                return nil
            }
        )
        let job = try #require(fixture.center.jobs.first { $0.id == jobID })
        await jobPromptShown.wait()
        fixture.center.cancel([jobID])
        if let worker = job.worker { await worker.value }
        #expect(job.status == .cancelled)
    }

    @MainActor
    private struct Fixture {
        let root: URL
        let lockURL: URL
        let history: MigrationTaskHistoryStore
        let state: AppOperationState
        let center: MigrationTaskCenter
        let resources: MigrationResources

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("MigrationTaskCenterTests-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            history = MigrationTaskHistoryStore(fileURL: root.appendingPathComponent("history.json"))
            state = AppOperationState(notificationCenter: NotificationCenter())
            lockURL = root.appendingPathComponent("operation.lock")
            let sharedLockURL = lockURL
            center = MigrationTaskCenter(historyStore: history, operationState: state,
                makeOperationLock: { OperationLock(fileURL: sharedLockURL, writerAdmissionCheck: {}) })
            resources = MigrationResources(paths: [root.appendingPathComponent("payload")])
        }

        func fail() async throws -> MigrationJob {
            center.submit(title: "Migrate payload", category: .appData, resources: resources,
                operation: { _ in throw Failure.applicationRunning })
            let job = try #require(center.detail)
            let worker = try #require(job.worker)
            await worker.value
            #expect(job.status == .attention)
            return job
        }

        func reopen() -> MigrationTaskCenter {
            let lockURL = root.appendingPathComponent("operation.lock")
            return MigrationTaskCenter(historyStore: history,
                operationState: AppOperationState(notificationCenter: NotificationCenter()),
                makeOperationLock: { OperationLock(fileURL: lockURL, writerAdmissionCheck: {}) })
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private actor AsyncGate {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            opened = true
            let ready = waiters
            waiters.removeAll()
            ready.forEach { $0.resume() }
        }
    }
}
