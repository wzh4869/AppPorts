import Foundation

/// Internal completion of the original user request. Calls coalesce and each
/// owning service retains its journal until the actual work has finished.
actor OperationMaintenance {
    static let shared = OperationMaintenance()
    private struct RunningMaintenance {
        let task: Task<[String], Never>
        let progress: DataTransferProgress
    }

    private var active: RunningMaintenance?
    private var lastFinishedAt: Date?
    private let perform: @Sendable () async -> [String]

    init(perform: (@Sendable () async -> [String])? = nil) {
        self.perform = perform ?? { await OperationMaintenance.performMaintenance() }
    }

    /// A foreground retry adopts the worker's reporter, including when it
    /// joins maintenance that already began in the background.
    func run(minimumInterval: TimeInterval = 0, observeProgress: (@Sendable (DataTransferProgress) async -> Void)? = nil) async -> [String] {
        if let active {
            await observeProgress?(active.progress)
            return await active.task.value
        }
        if let lastFinishedAt, Date().timeIntervalSince(lastFinishedAt) < minimumInterval { return [] }
        let progress = DataTransferProgress()
        let perform = self.perform
        let task = Task.detached(priority: .utility) {
            await progress.track { _ in
                progress.begin(.recovering)
                return await perform()
            }
        }
        active = RunningMaintenance(task: task, progress: progress)
        defer { active = nil; lastFinishedAt = Date() }
        await observeProgress?(progress)
        return await task.value
    }


    private static func performMaintenance() async -> [String] {
        var warnings = await finishDataOperations()
        let applications = AppMigrationService()
        do {
            let inventory = try applications.pendingTransferInspection()
            warnings += inventory.issues.map(\.message)
            // Retry everything that can still advance, then close out whatever
            // provably cannot. Both are AppPorts' own bookkeeping: a stuck record
            // keeps its paths blocked, so leaving it for the user would hand them
            // a state they cannot act on and an app they cannot operate.
            for record in inventory.records {
                guard !applications.retryDisposition(for: record).isTerminal else { continue }
                do {
                    let result = try await applications.retryTransfer(operationID: record.operationID)
                    if let message = result.pendingMessage { warnings.append(message) }
                } catch { warnings.append(record.appName + ": " + error.localizedDescription) }
            }
            warnings += applications.retireUnrecoverableTransfers()
        } catch { warnings.append(error.localizedDescription) }
        // Signature work acquires its own locks, after data/app locks release.
        warnings += await CodeSigner().performAutomaticMaintenance()
        if !warnings.isEmpty {
            AppLogger.shared.logContext("操作自动收尾尚未完成", details: [("reason", warnings.joined(separator: "\n"))], level: "WARN")
        }
        return warnings
    }

    /// A managed retry retains the caller's progress and cancellation context.
    /// It is scheduled exclusively against all other foreground file jobs.
    func runManagedDataOperations(retryOperationID: UUID? = nil) async -> [String] {
        await Self.finishDataOperations(interactive: true, retryOperationID: retryOperationID)
    }

    private static func finishDataOperations(interactive: Bool = false, retryOperationID: UUID? = nil) async -> [String] {
        let warnings = await CleanupRetryContext.$automatic.withValue(!interactive) {
            await finishScheduledDataOperations(interactive: interactive, retryOperationID: retryOperationID)
        }
        // Diagnostics cannot delay entry recovery or hold its operation lock.
        await VolumeStateReporting.collect()
        return warnings
    }

    static func retryDataTransfer(_ id: UUID, store: ContainerMountStore, migrator: ContainerVolumeMigrator,
                                  mover: DataDirMover) async -> [String] {
        do {
            guard let transfer = try store.transfer(operationID: id) else { return [] }
            if transfer.mode == .mount, try store.manualMountPauseBlocks(transfer) {
                return [ManualMountPauseError.retryPaused.localizedDescription]
            }
            if transfer.cleanupDisposition != nil { try store.setCleanupDisposition(nil, expected: transfer) }
            if transfer.isDataSwitchComplete {
                if transfer.mode == .mount { try await migrator.cleanupRetainedTransfer(operationID: id) }
                else { try await mover.cleanupRetainedTransfer(operationID: id) }
                return []
            }
            if transfer.mode == .symlink {
                let warning = try await mover.resumeVerifiedTransfer(operationID: id, progressHandler: nil)
                return warning.map { [$0] } ?? []
            }
            return await migrator.performAutomaticMaintenance(only: id, ignoresRetryBackoff: true)
        } catch { return [error.localizedDescription] }
    }

    /// Idle-window space reclamation for detached sparsebundle images.
    ///
    /// This never repairs anything: a dirty image stays blocked until an
    /// explicit foreground decision. The operation lock is held for the whole
    /// pass, and an image is only entered while every record that uses it is
    /// unmounted.
    static func runIdleSparseBundleCompactIfNeeded(store: ContainerMountStore,
                                                   engine: any BackingVolumeEngine,
                                                   passphraseProvider: (any SparseBundlePassphraseProviding)? = nil,
                                                   lock: OperationLock = OperationLock()) async -> [BackingReclaimReport] {
        guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else { return [] }
        defer { lock.release() }
        // A force-killed process can leave `.maintenance` behind with nothing
        // left to resume it. Reset those to `.dirty` so the next mount proves
        // the image with a read-only fsck instead of skipping it forever.
        _ = try? store.reconcileStaleMaintenanceStates()
        let records: [ContainerMountRecord]
        let pools: [BackingPoolRecord]
        do {
            records = try store.recordsStrict().filter { $0.effectiveBackingEngine == .sparseBundle }
            pools = try store.pools()
        } catch { return [] }
        var reports: [BackingReclaimReport] = []
        var handled = Set<String>()
        for record in records where record.imageHealth != .maintenance {
            guard let imagePath = record.imagePath, !imagePath.isEmpty,
                  handled.insert(imagePath).inserted else { continue }
            // An attached image cannot be compacted; `hdiutil compact` would
            // fail and the record must keep its normal remount behaviour.
            let stillMounted = records.contains {
                $0.imagePath == imagePath && DiskUtility.isMountPoint($0.mountPointURL)
            }
            guard !stillMounted else { continue }
            let volume = record.provisionedBackingVolume
            // No measured usage means the image has never been unmounted
            // cleanly. Reading that as 0 would reclaim on every idle pass.
            let pool = record.poolID.flatMap { poolID in pools.first { $0.id == poolID } }
            let logical = record.poolID == nil ? record.lastKnownLogicalUsedBytes : pool?.lastKnownLogicalUsedBytes
            guard let logical else { continue }
            guard let evaluation = try? await engine.evaluateCompactNeed(volume, logicalUsedBytes: logical),
                  evaluation.shouldCompact else { continue }
            var passphrase: String?
            if volume.isEncrypted {
                guard let provider = passphraseProvider,
                      let supplied = try? provider.passphrase(forVolumeUUID: volume.volumeUUID, interactive: false),
                      !supplied.isEmpty else { continue }
                passphrase = supplied
            }
            let priorHealth = record.imageHealth ?? .clean
            guard (try? store.updateImageHealth(.maintenance, forVolumeUUID: record.volumeUUID)) != nil else { continue }
            do {
                let report = try await engine.reclaim(volume, passphrase: passphrase, progress: nil)
                reports.append(report)
                if let poolID = record.poolID, var updated = try store.pool(id: poolID) {
                    updated.lastCompactAt = report.completedAt
                    updated.lastCompactBytesReclaimed = report.reclaimedBytes
                    updated.lastKnownLogicalUsedBytes = logical
                    try store.upsertPool(updated)
                }
                // Compaction moves bands around; it proves nothing about the
                // file system. Only a repair may clear a dirty image.
                try store.updateImageHealth(priorHealth == .dirty ? .dirty : .clean, forVolumeUUID: record.volumeUUID)
            } catch {
                // An unconfirmed exit must not leave the record looking healthy.
                try? store.updateImageHealth(.dirty, forVolumeUUID: record.volumeUUID)
                AppLogger.shared.logError("空闲回收稀疏包空间失败", error: error,
                    errorCode: "SPARSEBUNDLE-IDLE-COMPACT-FAILED")
            }
        }
        return reports
    }

    private static func finishScheduledDataOperations(interactive: Bool, retryOperationID: UUID?) async -> [String] {
        let lock = OperationLock()
        guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else {
            let failure = lock.diagnosticFailure(scope: .global)
            AppLogger.shared.logOperationFailure(category: "data_maintenance", operationID: failure.failureID.uuidString,
                error: failure, stage: "waiting")
            return [failure.localizedDescription]
        }
        defer { lock.release() }
        var warnings: [String] = []
        let store = ContainerMountStore.shared
        // 前台修复或后台压缩中断时残留的 `.maintenance` 须在持有操作锁后重置为 `.dirty`，
        // 避免用户关闭后台磁盘维护时卷永久停留在维护态。
        _ = try? store.reconcileStaleMaintenanceStates()
        let ejection: DiskEjectionPauseStore.Snapshot
        do { ejection = try await DiskEjectionPauseStore(store: store).refreshed(using: DiskUtility(administratorRunner: nil)) }
        catch { return [error.localizedDescription] }
        let migrator = ContainerVolumeMigrator(disk: interactive ? DiskUtility() : DiskUtility(administratorRunner: nil))
        if let retryOperationID {
            return await retryDataTransfer(retryOperationID, store: store, migrator: migrator,
                                           mover: DataDirMover(allowsAdministratorPrompt: interactive))
        }
        if interactive {
            do {
                // Only an explicit single-copy retry may reverse a keep decision.
                for transfer in try store.transfers() where transfer.cleanupDisposition == .deferred {
                    try store.setCleanupDisposition(nil, expected: transfer)
                }
            } catch { return [error.localizedDescription] }
        }
        warnings += await migrator.performAutomaticMaintenance(ignoresRetryBackoff: interactive)
        // 台账丢失后已在线的卷没有记录可挂，维护代理也会因为看不到记录而把自己卸载。
        // 先从卷根标记把记录补回来，再交给常规重挂载走完整的安全检查。
        let adoption = OrphanedVolumeAdoption.adopt(store: store, ejection: ejection)
        if !adoption.adopted.isEmpty,
           ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            ContainerMountAgentInstaller.installIfNeeded(store: store)
        }
        let outcomes = await migrator.remountAvailableRecords()
        for outcome in outcomes {
            switch outcome.state {
            case .failed(let reason), .requiresIntervention(let reason): warnings.append(reason)
            case .unavailable: warnings.append(outcome.record.appName + ": " + "请连接保存数据的外部存储。".localized)
            default: break
            }
        }
        do {
            let transfers = try store.transfers()
            let parents = Set(transfers.filter { $0.rollbackCompletedAt == nil }.compactMap(\.priorOperationID))
            for transfer in transfers where transfer.mode == .symlink && transfer.needsAutomaticCompletion && !parents.contains(transfer.operationID) {
                if ejection.blocks(transfer) { continue }
                if !interactive, transfer.isDataSwitchComplete,
                   CleanupRetryBackoff.shouldDefer(until: transfer.nextAutomaticRetryAt, now: Date()) { continue }
                do {
                    let warning = try await DataDirMover(allowsAdministratorPrompt: interactive).resumeVerifiedTransfer(operationID: transfer.operationID, progressHandler: nil)
                    if let warning { warnings.append(warning) }
                    if warning != nil { CleanupRetryContext.recordFailureIfUnchanged(transfer, store: store) }
                } catch {
                    warnings.append(transfer.appName + ": " + error.localizedDescription)
                    CleanupRetryContext.recordFailureIfUnchanged(transfer, store: store)
                }
            }
        } catch { warnings.append(error.localizedDescription) }
        return warnings
    }
}
