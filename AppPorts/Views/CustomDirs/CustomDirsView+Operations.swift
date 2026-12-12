import SwiftUI
import AppKit

extension CustomDirsView {
    nonisolated static func migratePair(
        _ pair: CustomDirPair,
        carrier: DirectoryCarrier,
        resolvedVolumeTarget: URL? = nil,
        progressHandler: FileCopier.ProgressHandler?
    ) async throws -> String? {
        let item = pair.local.dataDirItem
        switch carrier {
        case .link:
            let result = try await DataDirMover().migrateAndComplete(
                item: item,
                to: pair.config.externalBaseURL,
                progressHandler: progressHandler
            )
            return result.cleanupWarning
        case .volume:
            let target: URL
            if let resolvedVolumeTarget {
                target = resolvedVolumeTarget
            } else {
                let catalog = await ExternalVolumeCatalog.available()
                let fallbackURL = UserDefaults.standard.string(forKey: LaunchReadinessChecker.externalDrivePathKey)
                    .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                switch ExternalVolumeCatalog.resolveTarget(
                    recordedBaseURL: pair.config.externalBaseURL,
                    catalog: catalog,
                    fallbackURL: fallbackURL
                ) {
                case .ready(let url):
                    target = url
                case .encrypted:
                    throw ContainerVolumeMigrator.MigrationError.encryptedDestination
                case .unavailable:
                    target = pair.config.externalBaseURL
                }
            }
            // 存储方式交给迁移器按目标盘格式自动路由：APFS 盘使用 APFS 卷，非 APFS 盘与网络存储使用稀疏磁盘映像。
            let result = try await BackingEngineWiring.migrator().migrateAndComplete(
                item: item,
                externalRootURL: target,
                appName: item.name,
                bundleIdentifier: nil,
                progressHandler: progressHandler
            )
            return result.cleanupWarning?.message
        }
    }

    func relinkSelected() {
        submitDirectoryTasks(title: "恢复连接".localized, pairs: relinkablePairs) { pair, _ in
            try await DataDirMover().createLink(
                localPath: pair.config.localURL,
                externalPath: pair.config.externalDestinationURL
            )
            return nil
        }
    }

    func restoreSelected() {
        let linkPairs = restorablePairs
        if !linkPairs.isEmpty {
            submitDirectoryTasks(title: "还原目录".localized, pairs: linkPairs) { pair, handler in
                let result = try await DataDirMover().restoreAndComplete(
                    item: pair.local.dataDirItem,
                    progressHandler: handler
                )
                return result.cleanupWarning
            }
        }
        for pair in volumeRestorablePairs {
            restoreVolumeEntry(pair.local)
        }
    }

    func deleteLocalLink(_ entry: CustomDirEntry) {
        if let job = activeJob(for: entry.config) { migrationTasks.openJobDetail(job); return }
        guard entry.kind == .local, let operationID = beginOperation() else { return }

        AppLogger.shared.logContext(
            "用户请求断开目录迁移链接",
            details: [
                ("name", entry.name),
                ("local_path", entry.url.path),
                ("external_path", entry.counterpartURL.path),
                ("status", entry.status)
            ]
        )

        operationState.startTask(for: operationID) { @MainActor in
            let lock = OperationLock()
            let acquired = await lock.acquire(timeout: OperationLock.appWaitTimeout)
            defer {
                if acquired { lock.release() }
                operationState.finish(operationID)
            }
            do {
                guard acquired else { throw DataOperationSafety.Failure.occupied(entry.url.path) }
                try await DataDirMover().deleteLink(localPath: entry.url)
                await MainActor.run {
                    selectedLocalIDs.remove(entry.id)
                    refresh()
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    showError = true
                    refresh()
                }
            }
        }
    }

    func mountEntry(_ entry: CustomDirEntry, retrying: MigrationJob.RetryToken? = nil) {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
        guard entry.kind == .local else { return }
        guard let record = ContainerMountStore.shared.record(forMountPoint: entry.url) else {
            errorMessage = "找不到该目录的挂载记录".localized
            showError = true
            return
        }
        guard let pair = pairs.first(where: { $0.config.id == entry.config.id }) else { return }
        if retrying == nil, entry.status == CustomDirStatus.waitingForUnlock {
            unlockRequest = CustomDirUnlockRequest(
                mountPointPath: entry.url.path,
                volumeUUID: record.volumeUUID,
                retry: { mountEntry(entry) }
            )
            return
        }
        submitDirectoryTasks(
            title: "挂载卷".localized,
            pairs: [pair],
            retrying: retrying,
            recovery: { error, retry in
                handleMountRecovery(error, mountPointPath: entry.url.path, retryToken: retry) {
                    mountEntry(entry, retrying: retry)
                }
            }
        ) { _, _ in
            try await BackingEngineWiring.migrator().mount(record: record, resumingManualPause: true)
            return nil
        }
    }

    func handleMountRecovery(
        _ error: Error,
        mountPointPath: String,
        retryToken: MigrationJob.RetryToken,
        retry: @escaping @MainActor () -> Void
    ) {
        guard MigrationTaskCenter.shared.canRetry(retryToken) else { return }
        if case APFSVolumeEncryption.Failure.waitingForUnlock(let uuid) = error {
            unlockRequest = CustomDirUnlockRequest(
                mountPointPath: mountPointPath,
                volumeUUID: uuid,
                retryToken: retryToken,
                retry: retry
            )
        } else {
            errorMessage = SparseBundleRecoveryAdvisor.message(for: error)
            showError = true
        }
    }

    func restoreVolumeEntry(_ entry: CustomDirEntry, retrying: MigrationJob.RetryToken? = nil) {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
        guard entry.kind == .local else { return }
        guard let record = ContainerMountStore.shared.record(forMountPoint: entry.url) else {
            errorMessage = "找不到该目录的挂载记录".localized
            showError = true
            return
        }
        guard let pair = pairs.first(where: { $0.config.id == entry.config.id }) else { return }
        submitDirectoryTasks(
            title: "还原目录".localized,
            pairs: [pair],
            retrying: retrying,
            recovery: { error, retry in
                handleMountRecovery(error, mountPointPath: entry.url.path, retryToken: retry) {
                    restoreVolumeEntry(entry, retrying: retry)
                }
            }
        ) { _, handler in
            try await BackingEngineWiring.migrator().restoreAndComplete(
                record: record,
                estimatedTotalBytes: pair.local.sizeBytes,
                progressHandler: handler
            )?.message
        }
    }

    func unmountEntry(_ entry: CustomDirEntry) {
        guard entry.kind == .local else { return }
        guard let record = ContainerMountStore.shared.record(forMountPoint: entry.url) else {
            errorMessage = "找不到该目录的挂载记录".localized
            showError = true
            return
        }
        guard let pair = pairs.first(where: { $0.config.id == entry.config.id }) else { return }
        submitDirectoryTasks(title: "卸载卷".localized, pairs: [pair]) { _, _ in
            try await BackingEngineWiring.migrator().unmount(record: record)
            return nil
        }
    }

    func submitDirectoryTasks(
        title: String,
        pairs selectedPairs: [CustomDirPair],
        retrying: MigrationJob.RetryToken? = nil,
        recovery: (@MainActor (Error, MigrationJob.RetryToken) -> Void)? = nil,
        onBeforeSubmit: (@MainActor () -> Void)? = nil,
        operation: @escaping @Sendable (CustomDirPair, FileCopier.ProgressHandler?) async throws -> String?
    ) {
        let sources = selectedPairs.map { $0.config.localURL }
        Task { @MainActor in
            for source in sources {
                let writers: [WriterProcess]
                do {
                    writers = try await DataOperationSafety().detectWriterProcessesForOperation(at: source)
                } catch {
                    AppLogger.shared.logError(
                        "目录操作前占用探测失败",
                        error: error,
                        context: [("local_path", source.path)]
                    )
                    errorMessage = "无法检查目录是否被占用，已停止操作：".localized + source.path
                    showError = true
                    return
                }
                AppLogger.shared.logContext("提交目录任务前的写入者检查", details: [
                    ("path", source.path), ("detected", String(writers.count))
                ])
                guard !writers.isEmpty else { continue }
                let allowed = await WriterInterventionPanel.shared.present(targetPath: source.path, processes: writers)
                guard allowed else {
                    AppLogger.shared.logContext("用户取消了目录操作：目录仍被占用", details: [("path", source.path)])
                    return
                }
            }
            onBeforeSubmit?()
            submitDirectoryTasksNow(
                title: title,
                pairs: selectedPairs,
                retrying: retrying,
                recovery: recovery,
                operation: operation
            )
        }
    }

    private func submitDirectoryTasksNow(
        title: String,
        pairs selectedPairs: [CustomDirPair],
        retrying: MigrationJob.RetryToken? = nil,
        recovery: (@MainActor (Error, MigrationJob.RetryToken) -> Void)? = nil,
        operation: @escaping @Sendable (CustomDirPair, FileCopier.ProgressHandler?) async throws -> String?
    ) {
        for (index, pair) in selectedPairs.enumerated() {
            MigrationTaskCenter.shared.submit(
                title: title + " · " + pair.config.displayName,
                category: .directories,
                resources: MigrationResources(paths: [pair.config.localURL, pair.config.externalDestinationURL]),
                presentDetails: index == 0,
                retrying: index == 0 ? retrying : nil,
                recovery: recovery,
                operation: { progress in
                    try await MigrationExecution.control?.checkpointAsync()
                    progress.setDirectory(pair.config.localURL)
                    return try await operation(pair, { progress.update($0) })
                },
                completion: {
                    selectedLocalIDs.remove(pair.local.id)
                    selectedExternalIDs.remove(pair.external.id)
                    refresh(forceSizeRefresh: true)
                }
            )
        }
    }
}

@MainActor
final class CustomDirConfigStore: ObservableObject {
    static let shared = CustomDirConfigStore()
    private static let key = CustomDirConfig.userDefaultsKey
    private let defaults: UserDefaults
    @Published private(set) var configs: [CustomDirConfig]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        configs = Self.load(defaults)
    }

    private static func load(_ defaults: UserDefaults) -> [CustomDirConfig] {
        CustomDirConfig.loadSavedConfigs(defaults: defaults)
    }

    func insert(_ config: CustomDirConfig, homeURL: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        var current = Self.load(defaults)
        try CustomDirValidator.validate(
            localURL: config.localURL,
            externalBaseURL: config.externalBaseURL,
            existingConfigs: current,
            homeURL: homeURL
        )
        current.append(config)
        try save(current)
    }

    func remove(id: UUID) throws {
        try save(Self.load(defaults).filter { $0.id != id })
    }

    func updateCarrier(_ carrier: DirectoryCarrier, for id: UUID) throws {
        var current = Self.load(defaults)
        guard let index = current.firstIndex(where: { $0.id == id }) else { return }
        guard current[index].carrier != carrier else { return }
        current[index].carrier = carrier
        try save(current)
    }

    private func save(_ current: [CustomDirConfig]) throws {
        defaults.set(try JSONEncoder().encode(current), forKey: Self.key)
        configs = current
    }
}
