import SwiftUI
import AppKit

extension DataDirsView {
    func performMountMigrate(_ item: DataDirItem,
                                     destination: URL? = nil,
                                     encryption: APFSVolumeEncryption.Credentials? = nil,
                                     strategy: BackingStorageStrategy? = nil,
                                     retrying: MigrationJob.RetryToken? = nil) {
        // 与符号链接迁移同样要求目录安静：卷挂载同样要把内容整体搬走。
        // 重试路径跳过，避免用户重试时被再次拦住。
        if retrying == nil {
            guardNoWriters(at: item.path) {
                performMountMigrateNow(item, destination: destination, encryption: encryption, strategy: strategy, retrying: nil)
            }
            return
        }
        performMountMigrateNow(item, destination: destination, encryption: encryption, strategy: strategy, retrying: retrying)
    }

    func performMountMigrateNow(_ item: DataDirItem,
                                        destination: URL? = nil,
                                        encryption: APFSVolumeEncryption.Credentials? = nil,
                                        strategy: BackingStorageStrategy? = nil,
                                        retrying: MigrationJob.RetryToken? = nil) {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
        if retrying == nil, !AppInstallationLocation.confirmIfNeeded() { return }
        if retrying == nil, weChatMigrationMode.isSplit, selectedWeChatPolicy.isAccount(item.path) {
            performWeChatSplitOperation(item, mode: weChatMigrationMode, restoring: false,
                                        destination: destination, encryption: encryption, strategy: strategy, retrying: retrying)
            return
        }
        guard let dest = destination ?? externalDriveURL else { return }
        if requestAssociatedAppExit(for: item, retrying: retrying, continuing: {
            performMountMigrate(item, destination: dest, encryption: encryption, strategy: strategy, retrying: retrying)
        }) { return }
        // 镜像文件迁移在复制前先核对挂载点红线，避免复制完才发现位置不合格。
        if strategy?.engineKind == .sparseBundle {
            do {
                try BackingEngineWiring.redLineValidator().validateMountPoint(
                    item.path, imageURL: nil,
                    existingManagedPaths: try ContainerMountStore.shared.recordsStrict().map(\.mountPointPath))
            } catch {
                errorMessage = SparseBundleRecoveryAdvisor.message(for: error)
                showError = true
                return
            }
        }
        // 工具目录页也能走到这里。那边没有「当前应用」的概念，若沿用应用数据页
        // 选中的应用，会为它建 AppDataMigrationPreparation，随后 refresh 找不到
        // 这个工具目录而抛 Failure.changed。只有应用数据页才使用 selectedApp。
        let app = selectedTab == .appDirs ? selectedApp : nil
        let name = app?.displayName ?? item.name
        let bundleID = app.flatMap { (try? resolveRealAppURL($0)).flatMap { CodeSigner.bundleIdentifier(at: $0) } }
            ?? item.associatedBundleIdentifier
        let wholeWeChatAccount = selectedWeChatPolicy.isAccount(item.path)
        let preparation = retrying == nil
            ? appDataPreparation(for: app, destination: dest, splitMode: wholeWeChatAccount ? false : nil)
            : nil
        submitDataTask(item, title: "挂载迁移「%@」".localizedFormat(item.name),
                       mount: true, retrying: retrying, recovery: { error, retry in
            presentAPFSFailure(error, item: item, retryToken: retry, retry: {
                performMountMigrate(item, destination: dest, encryption: encryption, strategy: strategy, retrying: retry)
            })
        }) { progress in
            let fresh = try await preparation?.refresh(item, progress: progress) ?? item
            let result = try await BackingEngineWiring.migrator(encryption: encryption, strategy: strategy).migrateAndComplete(
                item: fresh, externalRootURL: dest, appName: name, bundleIdentifier: bundleID,
                progressHandler: { progress.update($0) })
            return result.cleanupWarning?.message
        }
    }

    func performMount(_ item: DataDirItem, retrying: MigrationJob.RetryToken? = nil) {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
        if retrying == nil, let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        let paths = item.weChatSplitMembers.isEmpty ? [item.path] : item.weChatSplitMembers.map(\.path)
        let records = paths.compactMap { ContainerMountStore.shared.record(forMountPoint: $0) }
        guard !records.isEmpty else {
            errorMessage = "找不到该目录的挂载记录".localized
            showError = true
            return
        }
        submitDataTask(item, title: "挂载「%@」".localizedFormat(item.name),
                       mount: true, requireAppStopped: false, retrying: retrying, recovery: { error, retry in
            presentAPFSFailure(error, item: item, retryToken: retry, retry: { performMount(item, retrying: retry) })
        }) { progress in
            progress.configureUnits(records.map { URL(fileURLWithPath: $0.mountPointPath) })
            let migrator = BackingEngineWiring.migrator()
            for record in records {
                try await MigrationExecution.control?.checkpointAsync()
                try Task.checkCancellation()
                progress.setDirectory(URL(fileURLWithPath: record.mountPointPath))
                progress.begin(.switching)
                try await migrator.mount(record: record, resumingManualPause: true)
            }
            return nil
        }
    }

    func performUnmount(_ item: DataDirItem) {
        if let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        guard let record = ContainerMountStore.shared.record(forMountPoint: item.path) else {
            errorMessage = "找不到该目录的挂载记录".localized
            showError = true
            return
        }
        guardNoWriters(at: item.path) {
            submitDataTask(item, title: "卸载「%@」".localizedFormat(item.name), mount: true) { _ in
                try await BackingEngineWiring.migrator().unmount(record: record)
                return nil
            }
        }
    }

    func askMountRestore(_ item: DataDirItem) {
        if let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        if item.status == DataDirStatus.restored {
            let paths = [item.path] + item.weChatSplitMembers.map(\.path)
            requestedRestoredPaths = Set(paths.map { $0.standardizedFileURL.path })
            refreshOperationRecords()
            return
        }
        if !item.weChatSplitMembers.isEmpty {
            if requestAssociatedAppExit(for: item, continuing: { askMountRestore(item) }) { return }
            let restoreMode: WeChatAccountMigrationService.Mode = item.isWeChatFilesAndVideosSplit ? .filesAndVideos : .split
            let restoreMessage = item.isWeChatFilesAndVideosSplit
                ? "将这个账号的 msg/file 与 msg/video 一起还原到本地。校验并切换成功后，自动清理外置旧副本。".localized
                : "将这个账号的 msg 和 business 一起还原到本地。校验并切换成功后，自动清理外置旧副本。".localized
            confirmRequest = makeConfirmRequest(title: "还原微信账号数据".localized, actionTitle: "还原".localized,
                message: restoreMessage) {
                    performWeChatSplitOperation(item, mode: restoreMode, restoring: true)
                }
            return
        }
        if requestAssociatedAppExit(for: item, continuing: { askMountRestore(item) }) { return }
        guard let record = try? ContainerMountStore.shared.recordForRestore(at: item.path) else {
            errorMessage = "无法确认原位置对应的迁移记录，数据已保留，未执行还原。".localized
            showError = true
            return
        }

        confirmRequest = makeConfirmRequest(
            title: "还原挂载迁移目录".localized,
            actionTitle: "继续".localized,
            message: String(
                format: "将「%@」还原到本地。\n\n外部来源：%@\n还原到：%@\n\n校验和切换成功后自动清理外部旧副本，还原直接完成。".localized,
                item.name,
                record.volumeName,
                item.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            ),
            action: { performMountRestore(item, record: record) }
        )
    }

    func performMountRestore(_ item: DataDirItem, record: ContainerMountRecord,
                                     retrying: MigrationJob.RetryToken? = nil) {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
        // 与迁移一致：重试路径跳过，避免刚结束进程又被重新拦住。
        // 必须走独立的 Now 版本，否则闭包里再进来还是 retrying == nil，会无限递归。
        if retrying == nil {
            guardNoWriters(at: item.path) {
                performMountRestoreNow(item, record: record, retrying: nil)
            }
            return
        }
        performMountRestoreNow(item, record: record, retrying: retrying)
    }

    func performMountRestoreNow(_ item: DataDirItem, record: ContainerMountRecord,
                                        retrying: MigrationJob.RetryToken? = nil) {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
        if requestAssociatedAppExit(for: item, retrying: retrying, continuing: {
            performMountRestoreNow(item, record: record, retrying: retrying)
        }) { return }
        submitDataTask(item, title: "还原「%@」".localizedFormat(item.name),
                       mount: true, retrying: retrying, recovery: { error, retry in
            presentAPFSFailure(error, item: item, retryToken: retry,
                retry: { performMountRestoreNow(item, record: record, retrying: retry) })
        }) { progress in
            try await BackingEngineWiring.migrator().restoreAndComplete(record: record,
                estimatedTotalBytes: item.sizeBytes, progressHandler: { progress.update($0) })?.message
        }
    }

    func performWeChatSplitOperation(_ item: DataDirItem,
                                               mode: WeChatAccountMigrationService.Mode = .split,
                                               restoring: Bool,
                                               destination: URL? = nil,
                                               encryption: APFSVolumeEncryption.Credentials? = nil,
                                               strategy: BackingStorageStrategy? = nil,
                                               retrying: MigrationJob.RetryToken? = nil) {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
        let resolvedDestination = destination ?? externalDriveURL
        if requestAssociatedAppExit(for: item, retrying: retrying, continuing: {
            performWeChatSplitOperation(item, mode: mode, restoring: restoring,
                                        destination: resolvedDestination, encryption: encryption, strategy: strategy, retrying: retrying)
        }) { return }
        let appName = selectedApp?.displayName ?? item.name
        let splitEnabled = partialWeChatMigrationEnabled
        let containerIdentifier = weChatContainerIdentifier
        let preparation = !restoring && retrying == nil && !item.hasMountTransferRecord
            ? appDataPreparation(for: selectedApp, destination: resolvedDestination, splitMode: true, preferredSplitGroup: mode.splitGroup)
            : nil
        let fallbackGroup = mode.splitGroup ?? .media
        let members: [URL] = {
            if restoring, !item.weChatSplitMembers.isEmpty {
                return item.weChatSplitMembers.map(\.path)
            }
            let previewService = WeChatAccountMigrationService(enabled: splitEnabled, containerIdentifier: containerIdentifier)
            let planned = (try? previewService.plannedMembers(of: item.path, for: mode)) ?? []
            return planned.isEmpty ? selectedWeChatPolicy.members(of: item.path, group: fallbackGroup) : planned
        }()
        submitDataTask(item, title: restoring ? "还原微信账号数据".localized : "拆分迁移微信账号数据".localized,
                       destinations: members, mount: true, retrying: retrying, recovery: { error, retry in
            presentAPFSFailure(error, item: item, retryToken: retry, retry: {
                performWeChatSplitOperation(item, mode: mode, restoring: restoring,
                                            destination: resolvedDestination, encryption: encryption, strategy: strategy, retrying: retry)
            })
        }) { progress in
            let fresh: DataDirItem
            let preverifiedSources: Set<String>
            if let preparation {
                fresh = try await preparation.refresh(item, progress: progress)
                let sources = fresh.weChatSplitMembers.isEmpty ? [fresh] : fresh.weChatSplitMembers
                preverifiedSources = Set(sources.map { $0.path.standardizedFileURL.path })
            } else {
                fresh = item
                preverifiedSources = []
            }
            let service = WeChatAccountMigrationService(enabled: splitEnabled,
                containerIdentifier: containerIdentifier, encryption: encryption, strategy: strategy)
            let activeUnits: [URL]
            if restoring {
                activeUnits = members
            } else {
                let planned = try service.plannedMembers(of: fresh.path, for: mode)
                activeUnits = planned.isEmpty ? members : planned
            }
            progress.configureUnits(activeUnits)
            let warnings: [String]
            if restoring {
                warnings = try await service.restoreSplit(account: item.path, progress: { progress.update($0) })
            } else {
                guard let resolvedDestination else { throw DataOperationSafety.Failure.inspection("请先选择外部存储路径".localized) }
                warnings = try await service.migrate(account: fresh.path, mode: mode, externalRoot: resolvedDestination,
                    appName: appName, preverifiedSources: preverifiedSources, progress: { progress.update($0) })
            }
            return warnings.isEmpty ? nil : warnings.joined(separator: "\n")
        }
    }

    func presentAPFSFailure(_ error: Error, item: DataDirItem,
                                    retryToken: MigrationJob.RetryToken? = nil,
                                    retry: @escaping () -> Void) {
        if let retryToken, !MigrationTaskCenter.shared.canRetry(retryToken) { return }
        if case APFSVolumeEncryption.Failure.waitingForUnlock(let uuid) = error {
            confirmRequest = WarningSheetRequest(title: "等待解锁".localized, tint: .orange,
                intro: error.localizedDescription, cancelTitle: "稍后".localized,
                actions: [WarningAction("解锁数据卷".localized, style: .preferred) {
                    if let retryToken, !MigrationTaskCenter.shared.canRetry(retryToken) { return }
                    DispatchQueue.main.async {
                        encryptedMigrationRequest = EncryptedMigrationRequest(item: item, volumeUUID: uuid,
                            retryToken: retryToken, retry: retry)
                    }
                }])
            return
        }
        if let request = SparseBundleRecoveryAdvisor.request(
            for: error, retry: retry,
            repair: { presentSparseBundleRepair(for: item, error: error) },
            supplyPassphrase: { presentSparsePassphraseEntry(for: error, retry: retry) }
        ) {
            confirmRequest = request
            return
        }
        var actions: [WarningAction] = []
        let occupiedPath = DataOperationIssue.occupiedPath(error)
        if DataOperationIssue.needsAccessPermission(error) {
            actions.append(WarningAction("访问权限设置".localized) {
                if let retryToken, !MigrationTaskCenter.shared.canRetry(retryToken) { return }
                FullDiskAccessGuide.shared.openSettings()
                // Keep the same operation available when the user returns.
                presentAPFSFailure(error, item: item, retryToken: retryToken, retry: retry)
            })
        }
        if let occupiedPath {
            actions.append(WarningAction("处理占用进程并重试".localized, style: .preferred) {
                if let retryToken, !MigrationTaskCenter.shared.canRetry(retryToken) { return }
                guardNoWriters(at: URL(fileURLWithPath: occupiedPath)) {
                    retry()
                }
            })
        }
        actions.append(WarningAction("重试".localized, style: occupiedPath == nil ? .preferred : .normal, handler: retry))
        confirmRequest = WarningSheetRequest(title: "数据操作未完成".localized, tint: .orange,
            intro: error.localizedDescription, cancelTitle: "稍后".localized, actions: actions)
    }

    /// 修复前再确认一次：修复期间目录保持离线，结果不一定能找回全部文件。
    func presentSparseBundleRepair(for item: DataDirItem, error: Error) {
        guard let advice = SparseBundleRecoveryAdvisor.advice(for: error) else { return }
        confirmRequest = makeConfirmRequest(
            title: advice.title, actionTitle: "修复数据镜像".localized,
            message: advice.message + "\n\n" + "修复会检查并修正镜像里的文件系统错误，需要一点时间。修复期间这个目录保持离线，请先结束正在使用它的应用。".localized
        ) {
            DispatchQueue.main.async { performSparseBundleRepair(item) }
        }
    }

    func performSparseBundleRepair(_ item: DataDirItem) {
        guard let record = ContainerMountStore.shared.record(forMountPoint: item.path) else {
            errorMessage = "找不到该目录的挂载记录".localized
            showError = true
            return
        }
        submitDataTask(item, title: "修复数据镜像「%@」".localizedFormat(item.name), mount: true) { _ in
            let store = ContainerMountStore.shared
            let report = try await SparseBundleRecoveryAdvisor.repair(
                record: record, engine: SparseBundleBackend(store: store, disk: DiskUtility()),
                store: store, passphraseProvider: SparseBundleEncryptionService.shared)
            guard report.status == .clean else {
                throw DataOperationSafety.Failure.inspection(SparseBundleRecoveryAdvisor.advice(for: report).message)
            }
            return SparseBundleRecoveryAdvisor.advice(for: report).message
        }
    }

    /// 钥匙串里没有密码时，由用户输入一次并保存，然后重试。
    func presentSparsePassphraseEntry(for error: Error, retry: @escaping () -> Void) {
        guard case BackingVolumeError.passphraseRequired(let volumeUUID)? = error as? BackingVolumeError else { return }
        SparseBundleRecoveryAdvisor.presentPassphraseSheet(purpose: .unlock) { result in
            guard case .passphrase(let passphrase) = result, !operationState.blocksInteraction else { return }
            do {
                try SparseBundleEncryptionService.shared.savePassphrase(passphrase, forVolumeUUID: volumeUUID, saveToKeychain: true)
            } catch {
                errorMessage = error.localizedDescription
                showError = true
                return
            }
            retry()
        }
    }

}
