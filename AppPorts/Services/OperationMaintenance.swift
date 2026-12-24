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
    private let perform: @Sendable (Bool) async -> [String]

    init(perform: (@Sendable () async -> [String])? = nil) {
        if let perform {
            self.perform = { _ in await perform() }
        } else {
            self.perform = { ignoresAppTransferBackoff in
                await OperationMaintenance.performMaintenance(ignoresAppTransferBackoff: ignoresAppTransferBackoff)
            }
        }
    }

    /// A foreground retry adopts the worker's reporter, including when it
    /// joins maintenance that already began in the background.
    func run(
        minimumInterval: TimeInterval = 0,
        ignoresAppTransferBackoff: Bool = false,
        observeProgress: (@Sendable (DataTransferProgress) async -> Void)? = nil
    ) async -> [String] {
        if let active {
            await observeProgress?(active.progress)
            return await active.task.value
        }
        if !ignoresAppTransferBackoff, let lastFinishedAt, Date().timeIntervalSince(lastFinishedAt) < minimumInterval { return [] }
        let progress = DataTransferProgress()
        let perform = self.perform
        let task = Task.detached(priority: .utility) {
            await progress.track { _ in
                progress.begin(.recovering)
                return await perform(ignoresAppTransferBackoff)
            }
        }
        active = RunningMaintenance(task: task, progress: progress)
        defer { active = nil; lastFinishedAt = Date() }
        await observeProgress?(progress)
        return await task.value
    }


    private static func performMaintenance(ignoresAppTransferBackoff: Bool = false) async -> [String] {
        var warnings = await finishDataOperations()
        warnings += await performAppTransferMaintenance(ignoresRetryBackoff: ignoresAppTransferBackoff)
        // Signature work acquires its own locks, after data/app locks release.
        warnings += await CodeSigner().performAutomaticMaintenance()
        if !warnings.isEmpty {
            AppLogger.shared.logContext("操作自动收尾尚未完成", details: [("reason", warnings.joined(separator: "\n"))], level: "WARN")
        }
        return warnings
    }

    static func performAppTransferMaintenance(
        applications: AppMigrationService = AppMigrationService(),
        ignoresRetryBackoff: Bool = false,
        orphanStageScanDirectories: [URL]? = nil,
        now: @Sendable () -> Date = { CleanupRetryContext.now() }
    ) async -> [String] {
        var warnings: [String] = []
        do {
            let inventory = try applications.pendingTransferInspection()
            warnings += inventory.issues.map(\.message)
            // Retry everything that can still advance (respecting per-record
            // exponential backoff), then close out whatever provably cannot.
            // Both are AppPorts' own bookkeeping: a stuck record keeps its paths
            // blocked, so leaving it for the user would hand them a state they
            // cannot act on and an app they cannot operate.
            for record in inventory.records {
                guard !applications.retryDisposition(for: record).isTerminal else { continue }
                if !ignoresRetryBackoff,
                   CleanupRetryBackoff.shouldDefer(until: record.nextAutomaticRetryAt, now: now()) {
                    continue
                }
                do {
                    let result = try await applications.retryTransfer(
                        operationID: record.operationID,
                        recordAutomaticRetryBackoff: !ignoresRetryBackoff,
                        now: now
                    )
                    if let message = result.pendingMessage { warnings.append(message) }
                } catch DiskEjectionError.paused {
                    continue
                } catch { warnings.append(record.appName + ": " + error.localizedDescription) }
            }
            warnings += applications.retireUnrecoverableTransfers(
                orphanStageScanDirectories: orphanStageScanDirectories
            )
        } catch { warnings.append(error.localizedDescription) }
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

    /// Idle-window space reclamation and automatic detached expansion for
    /// sparsebundle images. Compaction always runs before auto-expand so dead
    /// bands are reclaimed (and returned to host free space) before evaluating
    /// virtual capacity pressure.
    ///
    /// This never repairs anything: a dirty image stays blocked until an
    /// explicit foreground decision. The operation lock is held for the whole
    /// pass, and an image is only entered while every record that uses it is
    /// unmounted.
    static func runIdleSparseBundleCompactIfNeeded(
        store: ContainerMountStore,
        engine: any BackingVolumeEngine,
        passphraseProvider: (any SparseBundlePassphraseProviding)? = nil,
        lock: OperationLock = OperationLock(),
        isMountPoint: @Sendable (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        hostCapacity: @Sendable (URL) -> SparseBundleCommandSet.HostStorageCapacity = {
            SparseBundleCommandSet.hostStorageCapacity(for: $0)
        }
    ) async -> [BackingReclaimReport] {
        guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else { return [] }
        defer { lock.release() }
        // A force-killed process can leave `.maintenance` behind with nothing
        // left to resume it. Reset those to `.dirty` so the next mount proves
        // the image with a read-only fsck instead of skipping it forever.
        _ = try? store.reconcileStaleMaintenanceStates()
        let ejection: DiskEjectionPauseStore.Snapshot
        do {
            ejection = try DiskEjectionPauseStore(store: store).snapshot()
        } catch {
            return []
        }
        let records: [ContainerMountRecord]
        let pools: [BackingPoolRecord]
        do {
            records = try store.recordsStrict().filter { $0.effectiveBackingEngine == .sparseBundle }
            pools = try store.pools()
        } catch { return [] }
        var reports: [BackingReclaimReport] = []
        var handled = Set<String>()
        for record in records where record.imageHealth != .maintenance {
            // A renamed host disk still owns the image; resolve it before
            // deduplicating so compaction and mounts agree on one path.
            let effectiveImagePath = SparseBundleBackend.resolveLocalImageURL(
                imagePath: record.imagePath,
                backingVolumeUUID: record.backingVolumeUUID,
                imageRelativePath: record.imageRelativePath
            )?.path ?? record.imagePath
            guard let imagePath = effectiveImagePath, !imagePath.isEmpty,
                  handled.insert(imagePath).inserted else { continue }
            let members = records.filter { candidate in
                let samePool = record.poolID != nil && candidate.poolID == record.poolID
                let candidatePath = SparseBundleBackend.resolveLocalImageURL(
                    imagePath: candidate.imagePath,
                    backingVolumeUUID: candidate.backingVolumeUUID,
                    imageRelativePath: candidate.imageRelativePath
                )?.path ?? candidate.imagePath
                return samePool || candidatePath == imagePath
            }
            guard !members.isEmpty else { continue }
            // Never touch an image if any member is under maintenance, mounted, or blocked by ejection.
            guard members.allSatisfy({ member in
                member.imageHealth != .maintenance
                    && !isMountPoint(member.mountPointURL)
                    && !ejection.blocks(
                        volumeUUIDs: [member.volumeUUID, member.backingVolumeUUID],
                        paths: [member.mountPointPath, member.externalRootPath, imagePath]
                    )
            }) else { continue }
            let volume = record.provisionedBackingVolume
            // Step 1: Compact dead bands first (only when measured logical usage exists;
            // reading nil as 0 would reclaim on every idle pass).
            let pool = record.poolID.flatMap { poolID in pools.first { $0.id == poolID } }
            let logical = record.poolID == nil ? record.lastKnownLogicalUsedBytes : pool?.lastKnownLogicalUsedBytes
            if let logical,
               let evaluation = try? await engine.evaluateCompactNeed(volume, logicalUsedBytes: logical),
               evaluation.shouldCompact {
                var passphrase: String?
                var canCompact = true
                if volume.isEncrypted {
                    if let provider = passphraseProvider,
                       let supplied = try? provider.passphrase(forVolumeUUID: volume.volumeUUID, interactive: false),
                       !supplied.isEmpty {
                        passphrase = supplied
                    } else {
                        canCompact = false
                    }
                }
                if canCompact {
                    let priorHealthByUUID = Dictionary(uniqueKeysWithValues: members.map {
                        ($0.volumeUUID.uppercased(), $0.imageHealth ?? .clean)
                    })
                    let priorPoolHealth = pool?.healthState ?? (priorHealthByUUID.values.contains(.dirty) ? .dirty : .clean)
                    var markedMembers: [ContainerMountRecord] = []
                    var markedAll = true
                    for member in members {
                        do {
                            try store.updateImageHealth(.maintenance, forVolumeUUID: member.volumeUUID)
                            markedMembers.append(member)
                        } catch {
                            markedAll = false
                            for marked in markedMembers {
                                let prior = priorHealthByUUID[marked.volumeUUID.uppercased()] ?? .clean
                                try? store.updateImageHealth(prior, forVolumeUUID: marked.volumeUUID)
                            }
                            break
                        }
                    }
                    if markedAll {
                        if let poolID = record.poolID {
                            try? store.updatePoolHealth(.maintenance, forPoolID: poolID)
                        }
                        do {
                            let report = try await engine.reclaim(volume, passphrase: passphrase, progress: nil)
                            reports.append(report)
                            // Compaction moves bands around; it proves nothing about the
                            // file system. Only a repair may clear a dirty image.
                            let restoredPoolHealth: SparseBundleHealthState =
                                (priorPoolHealth == .dirty || priorHealthByUUID.values.contains(.dirty)) ? .dirty : .clean
                            for member in members {
                                let prior = priorHealthByUUID[member.volumeUUID.uppercased()] ?? .clean
                                try store.updateImageHealth(prior == .dirty ? .dirty : .clean, forVolumeUUID: member.volumeUUID)
                            }
                            if let poolID = record.poolID, var updated = try store.pool(id: poolID) {
                                updated.healthState = restoredPoolHealth
                                updated.lastCompactAt = report.completedAt
                                updated.lastCompactBytesReclaimed = report.reclaimedBytes
                                updated.lastKnownLogicalUsedBytes = logical
                                try store.upsertPool(updated)
                            }
                        } catch {
                            // An unconfirmed exit must not leave any member of the image looking healthy.
                            for member in members {
                                try? store.updateImageHealth(.dirty, forVolumeUUID: member.volumeUUID)
                            }
                            if let poolID = record.poolID {
                                try? store.updatePoolHealth(.dirty, forPoolID: poolID)
                            }
                            AppLogger.shared.logError("空闲回收稀疏包空间失败", error: error,
                                errorCode: "SPARSEBUNDLE-IDLE-COMPACT-FAILED")
                        }
                    }
                }
            }
            // Step 2: Evaluate detached auto-expansion after compaction so reclaimed
            // host space is reflected in host available bytes.
            _ = await SparseBundleAutoExpander.expandDetachedIfNeeded(
                for: record,
                volume: volume,
                store: store,
                engine: engine,
                passphraseProvider: passphraseProvider,
                isMountPoint: isMountPoint,
                hostCapacity: hostCapacity
            )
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
                // Resumable symlink preparations wait for an explicit user retry
                // instead of silently consuming disk I/O or discarding partial copies in the background.
                if !interactive, transfer.isPreparationRecoverable, transfer.sourceBaseline != nil { continue }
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

/// Shared detached-image virtual capacity expansion used by both pre-mount
/// (`ContainerVolumeMigrator.prepareSparseBundleMount`) and background idle
/// maintenance (`OperationMaintenance.runIdleSparseBundleCompactIfNeeded`).
///
/// Safety invariants:
/// - Caller holds `OperationLock`.
/// - Never touches `.dirty` or `.maintenance` images; dirty images must pass
///   read-only `fsck_apfs -n` before any container resize.
/// - Every record backed by the target image must be unmounted and clean.
/// - Never throws or blocks mounting; on resize error/timeout marks affected
///   records `.dirty` so the immediately following mount proves integrity.
enum SparseBundleAutoExpander {
    enum Outcome: Equatable, Sendable {
        case skipped
        case expanded(BackingResizeReport)
        case failedMarkedDirty
    }

    static func resolveDetachedImageURL(for volume: ProvisionedBackingVolume) -> URL? {
        guard let imagePath = volume.imagePath, !imagePath.isEmpty else { return nil }
        if volume.backingVolumeUUID?.isEmpty == false {
            if let relocated = SparseBundleBackend.resolveLocalImageURL(
                imagePath: imagePath,
                backingVolumeUUID: volume.backingVolumeUUID,
                imageRelativePath: volume.imageRelativePath
            ) {
                return relocated
            }
            let direct = URL(fileURLWithPath: imagePath)
            if !imagePath.hasPrefix("/Volumes/"), SparseBundleBackend.isBundleDirectory(direct) {
                return direct
            }
            return nil
        }
        let direct = URL(fileURLWithPath: imagePath)
        return SparseBundleBackend.isBundleDirectory(direct) ? direct : nil
    }

    @discardableResult
    static func expandDetachedIfNeeded(
        for record: ContainerMountRecord,
        volume: ProvisionedBackingVolume,
        store: ContainerMountStore,
        engine: any BackingVolumeEngine,
        passphrase: String? = nil,
        passphraseProvider: (any SparseBundlePassphraseProviding)? = nil,
        isMountPoint: @Sendable (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        hostCapacity: @Sendable (URL) -> SparseBundleCommandSet.HostStorageCapacity = {
            SparseBundleCommandSet.hostStorageCapacity(for: $0)
        },
        readVirtualCapacity: @Sendable (URL) -> Int64? = {
            SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: $0)
        },
        readBandsPhysicalBytes: @Sendable (URL) -> Int64 = {
            SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: $0)
        }
    ) async -> Outcome {
        guard let imageURL = resolveDetachedImageURL(for: volume) else { return .skipped }
        let allRecords: [ContainerMountRecord]
        do {
            allRecords = try store.recordsStrict().filter { $0.effectiveBackingEngine == .sparseBundle }
        } catch {
            return .skipped
        }
        let resolvedPath = imageURL.standardizedFileURL.path
        let members: [ContainerMountRecord]
        if let poolID = volume.poolID {
            members = allRecords.filter { $0.poolID == poolID }
        } else {
            members = allRecords.filter { candidate in
                candidate.volumeUUID.caseInsensitiveCompare(volume.volumeUUID) == .orderedSame
                    || candidate.imagePath.map({ URL(fileURLWithPath: $0).standardizedFileURL.path == resolvedPath }) == true
            }
        }
        guard !members.isEmpty else { return .skipped }
        // Only resize provably clean, completely unmounted images.
        guard members.allSatisfy({
            ($0.imageHealth ?? .clean) == .clean && !isMountPoint($0.mountPointURL)
        }) else {
            return .skipped
        }
        guard let virtualCapacity = readVirtualCapacity(imageURL), virtualCapacity > 0 else {
            return .skipped
        }
        let bandsBytes = readBandsPhysicalBytes(imageURL)
        let logicalUsed: Int64?
        if let poolID = volume.poolID {
            logicalUsed = (try? store.pool(id: poolID))?.lastKnownLogicalUsedBytes
        } else {
            logicalUsed = members.compactMap(\.lastKnownLogicalUsedBytes).reduce(nil) { acc, value in
                (acc ?? 0) + value
            }
        }
        let effectiveUsed = logicalUsed ?? bandsBytes
        let decision = SparseBundleCommandSet.evaluateAutoExpand(
            virtualCapacityBytes: virtualCapacity,
            usedBytes: effectiveUsed,
            bandsPhysicalBytes: bandsBytes,
            host: hostCapacity(imageURL)
        )
        guard case .expand(let currentGiB, let targetGiB) = decision else {
            return .skipped
        }
        var effectivePassphrase = passphrase
        if volume.isEncrypted {
            if effectivePassphrase?.isEmpty != false {
                effectivePassphrase = try? passphraseProvider?.passphrase(
                    forVolumeUUID: volume.volumeUUID,
                    interactive: false
                )
            }
            guard let supplied = effectivePassphrase, !supplied.isEmpty else {
                return .skipped
            }
        }
        var markedUUIDs: [String] = []
        for member in members {
            do {
                try store.updateImageHealth(.maintenance, forVolumeUUID: member.volumeUUID)
                markedUUIDs.append(member.volumeUUID)
            } catch {
                for marked in markedUUIDs {
                    try? store.updateImageHealth(.clean, forVolumeUUID: marked)
                }
                return .skipped
            }
        }
        if let poolID = volume.poolID {
            try? store.updatePoolHealth(.maintenance, forPoolID: poolID)
        }
        var resizeVolume = volume
        if resizeVolume.imagePath != resolvedPath {
            resizeVolume = ProvisionedBackingVolume(
                engine: volume.engine,
                strategy: volume.strategy,
                volumeUUID: volume.volumeUUID,
                volumeName: volume.volumeName,
                containerUUID: volume.containerUUID,
                imagePath: resolvedPath,
                imageRelativePath: volume.imageRelativePath,
                backingVolumeUUID: volume.backingVolumeUUID,
                networkShareURL: volume.networkShareURL,
                poolID: volume.poolID,
                isEncrypted: volume.isEncrypted
            )
        }
        do {
            let report = try await engine.resize(
                resizeVolume,
                newCapacityGiB: targetGiB,
                passphrase: volume.isEncrypted ? effectivePassphrase : nil
            )
            for member in members {
                try? store.updateImageHealth(.clean, forVolumeUUID: member.volumeUUID)
            }
            if let poolID = volume.poolID {
                try? store.updatePoolHealth(.clean, forPoolID: poolID)
            }
            AppLogger.shared.logContext(
                "已自动扩大稀疏磁盘映像虚拟上限",
                details: [
                    ("image_path", resolvedPath),
                    ("before_gib", "\(currentGiB)"),
                    ("after_gib", "\(targetGiB)")
                ]
            )
            return .expanded(report)
        } catch BackingVolumeError.imageStillAttached {
            // Image was already attached before we touched it; no container bytes changed.
            for member in members {
                try? store.updateImageHealth(.clean, forVolumeUUID: member.volumeUUID)
            }
            if let poolID = volume.poolID {
                try? store.updatePoolHealth(.clean, forPoolID: poolID)
            }
            return .skipped
        } catch {
            // Unconfirmed resize outcome: mark `.dirty` so the next mount runs
            // read-only `fsck_apfs -n` before mounting, and never block app launch.
            for member in members {
                try? store.updateImageHealth(.dirty, forVolumeUUID: member.volumeUUID)
            }
            if let poolID = volume.poolID {
                try? store.updatePoolHealth(.dirty, forPoolID: poolID)
            }
            AppLogger.shared.logError(
                "自动扩大稀疏磁盘映像虚拟上限未完成，已跳过并继续正常挂载",
                error: error,
                errorCode: "SPARSEBUNDLE-AUTO-EXPAND-FAILED",
                context: [("image_path", resolvedPath), ("target_gib", "\(targetGiB)")]
            )
            return .failedMarkedDirty
        }
    }
}
