import SwiftUI
import AppKit

extension DataDirsView {
    func performMigrateNow(_ item: DataDirItem, to dest: URL, associatedApp: AppItem? = nil) {
        let app = associatedApp ?? (selectedTab == .appDirs ? selectedApp : nil)
        if app != nil, !AppInstallationLocation.confirmIfNeeded() { return }
        let expectedRoot = externalDriveURL
        if let expectedRoot,
           !validateDestinationParent(dest.appendingPathComponent(item.path.lastPathComponent), under: expectedRoot) {
            return
        }
        let preparation = appDataPreparation(for: app, destination: dest)
        submitDataTask(item, title: "迁移「%@」".localizedFormat(item.name),
                       destinations: [dest.appendingPathComponent(item.path.lastPathComponent)], associatedApp: associatedApp) { progress in
            let fresh = try await preparation?.refresh(item, progress: progress) ?? item
            let result = try await DataDirMover().migrateAndComplete(item: fresh, to: dest,
                expectedRoot: expectedRoot,
                progressHandler: { progress.update($0) })
            return result.cleanupWarning
        }
    }

    /// 目录里还有进程在写就先拦下，让用户结束它们；没有则直接继续。
    func guardNoWriters(at url: URL, proceed: @escaping () -> Void) {
        Task { @MainActor in
            let safety = DataOperationSafety()
            let writers: [WriterProcess]
            do {
                writers = try await safety.detectWriterProcessesForOperation(at: url)
            } catch {
                // 探测失败不能当作「没有占用」放行：那正是数据可能被写坏的场景。
                AppLogger.shared.logError("迁移前占用探测失败", error: error,
                                          context: [("path", url.path)])
                errorMessage = "无法检查目录是否被占用，已停止迁移：".localized + url.path
                showError = true
                return
            }
            AppLogger.shared.logContext("迁移前的写入者检查", details: [
                ("path", url.path), ("detected", String(writers.count))
            ])
            guard !writers.isEmpty else { proceed(); return }
            AppLogger.shared.logContext("迁移前发现目录仍被占用", details: [
                ("path", url.path),
                ("count", String(writers.count)),
                ("pids", writers.map { String($0.pid) }.joined(separator: ","))
            ], level: "WARN")
            let allowed = await WriterInterventionPanel.shared.present(targetPath: url.path, processes: writers)
            guard allowed else {
                AppLogger.shared.logContext("用户取消了迁移：目录仍被占用", details: [("path", url.path)])
                return
            }
            proceed()
        }
    }

    func presentMigrationConfirmation(for item: DataDirItem, destinationPath: URL, associatedApp: AppItem? = nil) {
        let sizeInfo = item.size.map { String(format: "，大小约 %@".localized, $0) } ?? ""
        let detail = String(format: "将「%@」迁移到外部存储%@。\n\n源路径：%@\n目标路径：%@\n\n校验和切换成功后自动清理旧副本。应用签名保持不变。".localized,
                            item.name, sizeInfo, item.path.path, destinationPath.path)
        let ownershipNote = ownershipStorageNote(for: destinationPath)
        let execute = { performMigrate(item, to: destinationPath.deletingLastPathComponent(), associatedApp: associatedApp) }
        if classicModeActive, item.requiresMountMigration {
            var actions: [WarningAction] = [
                WarningAction("改用标准无缝模式".localized) {
                    DispatchQueue.main.async { askMountMigrate(item) }
                }
            ]
            if let associatedApp, let onResignApp {
                actions.append(WarningAction("先手动重签".localized) { onResignApp(associatedApp) })
            }
            actions.append(WarningAction("仅迁移数据".localized, style: .preferred, handler: execute))
            migrationRiskRequest = WarningSheetRequest(
                title: "经典模式迁移".localized, tint: AppPalette.danger,
                intro: detail + "\n\n" + "仍受沙盒限制的应用可能无法读取链接位置。迁移不会自动重签；仅搬完数据不代表应用兼容性已验证。".localized
                    + ownershipNote,
                actions: actions)
        } else {
            let warning = item.migrationWarning.map { "\n\n" + $0 } ?? ""
            confirmRequest = makeConfirmRequest(title: "迁移数据目录".localized, actionTitle: "继续".localized,
                                               message: detail + warning + ownershipNote, action: execute)
        }
    }

    /// 目标盘存不住文件所有者时，在确认框里补一句说明。只提示、不阻断。
    func ownershipStorageNote(for destinationPath: URL) -> String {
        let advisory = OwnershipStorageAdvisory()
        guard let limitation = advisory.limitation(for: destinationPath) else { return "" }
        let driveName = MountMigrationGuidance.driveName(for: destinationPath.path)
        AppLogger.shared.logContext(
            "迁移目标盘不保存文件所有者",
            details: [
                ("destination", destinationPath.path),
                ("drive_name", driveName),
                ("limitation", String(describing: limitation))
            ],
            level: "WARN"
        )
        return "\n\n" + limitation.advisoryMessage(driveName: driveName)
    }

    /// 组装一个「标题 + 正文 + 单个继续按钮」的确认弹窗。
    func makeConfirmRequest(
        title: String,
        actionTitle: String,
        message: String,
        action: @escaping () -> Void
    ) -> WarningSheetRequest {
        WarningSheetRequest(
            title: title,
            icon: "questionmark.circle",
            tint: .accentColor,
            intro: message,
            actions: [WarningAction(actionTitle, style: .preferred, handler: action)]
        )
    }

    func performRestore(_ item: DataDirItem) {
        // 还原要把外部数据整体搬回本地，期间本地目录同样不能被写入。
        guardNoWriters(at: item.path) {
            submitDataTask(item, title: "还原「%@」".localizedFormat(item.name)) { progress in
                let result = try await DataDirMover().restoreAndComplete(item: item,
                    progressHandler: { progress.update($0) })
                return result.cleanupWarning
            }
        }
    }

    func performManageExistingLink(_ item: DataDirItem, target: URL) {
        let normalizedTarget = normalizedManagementDestination(for: item, currentTarget: target)
        let expectedRoot = externalDriveURL
        if let expectedRoot, !validateDestinationParent(normalizedTarget, under: expectedRoot) {
            return
        }
        submitDataTask(item, title: "整理已链接目录".localized,
                       destinations: [target, normalizedTarget]) { progress in
            let result = try await DataDirMover().normalizeManagedLinkAndComplete(
                localPath: item.path, currentExternalPath: target, normalizedExternalPath: normalizedTarget,
                expectedRoot: expectedRoot, sourceType: item.type,
                progressHandler: { progress.update($0) })
            return result.cleanupWarning
        }
    }

    func performRelinkExternalData(_ item: DataDirItem, target: URL) {
        submitDataTask(item, title: "接回外部数据".localized, destinations: [target]) { _ in
            try await DataDirMover().createLink(localPath: item.path, externalPath: target,
                bundleIdentifier: item.associatedBundleIdentifier, appName: item.associatedAppName, sourceType: item.type)
            return nil
        }
    }

    // MARK: - 挂载迁移（沙盒应用容器数据）

    func askMountMigrate(_ item: DataDirItem) {
        if let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        guard AppInstallationLocation.confirmIfNeeded() else { return }
        if partialWeChatMigrationEnabled, selectedWeChatPolicy.isAccount(item.path) {
            if requestAssociatedAppExit(for: item, continuing: { askMountMigrate(item) }) { return }
            weChatMigrationItem = item
            return
        }
        weChatMigrationMode = .whole
        checkMountMigrationDestination(for: item, destination: externalDriveURL)
    }

    func checkMountMigrationDestination(for item: DataDirItem, destination: URL?) {
        guard AppInstallationLocation.confirmIfNeeded() else { return }
        if requestAssociatedAppExit(for: item, continuing: { checkMountMigrationDestination(for: item, destination: destination) }) { return }
        guard !isCheckingMountDestination else { return }
        isCheckingMountDestination = true
        let sourceAppID = selectedApp?.id
        Task { @MainActor in
            // 先只读检查目标盘（格式、加密、空间），再决定给确认框还是给引导。
            let outcome = await MountMigrationPreflight().evaluate(destination: destination, dataBytes: item.sizeBytes)
            isCheckingMountDestination = false
            guard selectedApp?.id == sourceAppID, !operationState.blocksInteraction else { return }
            AppLogger.shared.logContext(
                "挂载迁移前检查目标盘",
                details: [
                    ("item_name", item.name),
                    ("external_root", destination?.path),
                    ("outcome", String(describing: outcome))
                ]
            )
            presentMountMigrationGuidance(for: item, destination: destination, outcome: outcome)
        }
    }

    /// 按检查结果展示确认框或引导。只有「可以迁移」时才有「迁移数据」按钮。
    func presentMountMigrationGuidance(
        for item: DataDirItem,
        destination: URL?,
        outcome: MountMigrationPreflight.Outcome
    ) {
        let guidance = MountMigrationGuidance.make(
            outcome: outcome,
            appName: selectedApp?.displayName ?? item.name,
            dataSize: item.size,
            sourcePath: item.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
            destinationPath: destination?.path
        )
        // 确认框里写明的存储方式随「迁移数据」原样交给迁移器，只属于这一次检查结果：
        // 换目录、换目标盘或重新检查都会得到各自的方案，弹窗之间互不串扰。
        // 独立加密不经过这里，由「加密后迁移…」收齐密码后直接开始。
        let confirmedStrategy: BackingStorageStrategy?
        if case .ready(_, let route) = outcome { confirmedStrategy = route.strategy } else { confirmedStrategy = nil }
        mountMigrationRequest = WarningSheetRequest(
            title: guidance.title,
            icon: guidance.icon,
            tint: guidance.isReady ? .accentColor : AppPalette.danger,
            intro: guidance.intro,
            bullets: guidance.bullets.map { WarningBullet($0.icon, $0.text) },
            detail: guidance.detail,
            cancelTitle: guidance.cancelTitle,
            actions: guidance.actions.map { action in
                WarningAction(action.title, style: action.isPrimary ? .preferred : .normal) {
                    switch action.kind {
                    case .migrate:
                        if case .encrypted = outcome {
                            DispatchQueue.main.async {
                                encryptedMigrationRequest = EncryptedMigrationRequest(item: item)
                            }
                        } else if confirmedStrategy?.isEncrypted == true {
                            DispatchQueue.main.async { presentSparseEncryptionSheet(for: item) }
                        } else { performMountMigrate(item, strategy: confirmedStrategy) }
                    case .chooseDestination:
                        if let chosenDestination = onSelectExternalDrive() {
                            checkMountMigrationDestination(for: item, destination: chosenDestination)
                        }
                    case .encryptedMigrate:
                        DispatchQueue.main.async { presentSparseEncryptionSheet(for: item) }
                    case .openGuide(let page, let anchor):
                        NSWorkspace.shared.open(DocumentationLink.url(page: page, anchor: anchor))
                    case .recheck:
                        DispatchQueue.main.async {
                            if !item.weChatSplitMembers.isEmpty, item.hasMountTransferRecord {
                                checkMountMigrationDestination(for: item, destination: externalDriveURL)
                            } else {
                                askMountMigrate(item)
                            }
                        }
                    }
                }
            }
        )
    }
    /// 可选的独立加密：输入密码或留空自动生成，密码只保存到本机钥匙串。
    func presentSparseEncryptionSheet(for item: DataDirItem) {
        SparseBundleRecoveryAdvisor.presentPassphraseSheet(purpose: .migrate) { result in
            guard !operationState.blocksInteraction else { return }
            switch result {
            case .notEncrypted:
                checkMountMigrationDestination(for: item, destination: externalDriveURL)
            case .generated, .passphrase:
                performEncryptedSparseMigrate(item, supplied: result)
            }
        }
    }

    private func performEncryptedSparseMigrate(_ item: DataDirItem,
                                               supplied: SparseBundlePassphraseSheet.Result) {
        let passphrase: String
        do {
            if case .passphrase(let value) = supplied { passphrase = value }
            else { passphrase = try SparseBundleEncryptionService.generatePassphrase() }
            try APFSVolumeEncryption.validate(passphrase)
        } catch {
            errorMessage = error.localizedDescription
            showError = true
            return
        }
        performMountMigrate(item,
                            encryption: APFSVolumeEncryption.Credentials(passphrase: passphrase, saveToKeychain: true),
                            strategy: .encryptedStandaloneSparseBundle)
    }

    // MARK: - 工具目录多选批量操作执行

    /// 行内单一「迁移」入口：支持双模式迁出时弹出迁移方式选择弹窗，由用户明确选择无缝挂载或快捷方式。
    func askChooseMigrationMode(_ item: DataDirItem) {
        if let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        if selectedTab == .appDirs, !AppInstallationLocation.confirmIfNeeded() { return }
        if !item.weChatSplitMembers.isEmpty, item.hasMountTransferRecord {
            askMigrate(item)
            return
        }
        if partialWeChatMigrationEnabled, selectedWeChatPolicy.isAccount(item.path) {
            askMountMigrate(item)
            return
        }
        if item.requiresMountMigration || item.symlinkMigrationBlockedReason != nil {
            askMountMigrate(item)
            return
        }
        guard externalDriveURL != nil else { askMigrate(item); return }
        toolDirCarrierChoiceRequest = CustomDirsView.makeCarrierChoiceRequest(
            onLink: { askMigrate(item) },
            onVolume: { askMountMigrate(item) }
        )
    }

    func performSelectedToolDirsMigration(_ items: [DataDirItem]) {
        guard !items.isEmpty else { return }
        if items.count == 1, let single = items.first {
            if single.requiresMountMigration || single.symlinkMigrationBlockedReason != nil {
                askMountMigrate(single)
            } else {
                guard externalDriveURL != nil else { askMigrate(single); return }
                toolDirCarrierChoiceRequest = CustomDirsView.makeCarrierChoiceRequest(
                    onLink: { askMigrate(single) },
                    onVolume: { askMountMigrate(single) }
                )
            }
            return
        }

        guard let dest = externalDriveURL else {
            errorMessage = "请先选择外部存储路径".localized
            showError = true
            return
        }
        let requiresMountOnly = items.contains { $0.requiresMountMigration || $0.symlinkMigrationBlockedReason != nil }
        if requiresMountOnly {
            askBatchMountMigrateToolDirs(items, destination: dest)
        } else {
            toolDirCarrierChoiceRequest = CustomDirsView.makeCarrierChoiceRequest(
                onLink: { askBatchSymlinkMigrateToolDirs(items, to: dest) },
                onVolume: { askBatchMountMigrateToolDirs(items, destination: dest) }
            )
        }
    }

    private func askBatchSymlinkMigrateToolDirs(_ items: [DataDirItem], to dest: URL) {
        if let runningName = items.compactMap({ runningAssociatedAppName(for: $0) }).first {
            errorMessage = String(format: "「%@」正在运行中，请先关闭该应用后再迁移其数据目录。".localized, runningName)
            showError = true
            return
        }
        for item in items {
            let destPath = suggestedDestinationPath(for: item, under: dest)
            guard validateDestinationParent(destPath, under: dest) else { return }
        }
        let sampleDestination = suggestedDestinationPath(for: items[0], under: dest).deletingLastPathComponent()
        let names = items.map(\.name).joined(separator: "、")
        let note = ownershipStorageNote(for: sampleDestination)
        confirmRequest = makeConfirmRequest(
            title: "迁移数据目录".localized,
            actionTitle: "继续".localized,
            message: "%lld 个目录".localizedFormat(Int64(items.count)) + "（\(names)）\n\n" + sampleDestination.path + note
        ) {
            selectedToolDirIDs.removeAll()
            for item in items {
                let targetParent = suggestedDestinationPath(for: item, under: dest).deletingLastPathComponent()
                performMigrate(item, to: targetParent)
            }
        }
    }

    private func askBatchMountMigrateToolDirs(_ items: [DataDirItem], destination: URL?) {
        guard AppInstallationLocation.confirmIfNeeded() else { return }
        guard !isCheckingMountDestination else { return }
        isCheckingMountDestination = true
        let totalBytes = items.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
        Task { @MainActor in
            let outcome = await MountMigrationPreflight().evaluate(destination: destination, dataBytes: totalBytes)
            isCheckingMountDestination = false
            guard !operationState.blocksInteraction else { return }
            let summaryName = "%lld 个目录".localizedFormat(Int64(items.count))
            let totalText = totalBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: totalBytes) : nil
            let guidance = MountMigrationGuidance.make(
                outcome: outcome,
                appName: summaryName,
                dataSize: totalText,
                sourcePath: items.map { $0.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }.joined(separator: ", "),
                destinationPath: destination?.path
            )
            mountMigrationRequest = WarningSheetRequest(
                title: guidance.title,
                icon: guidance.icon,
                tint: guidance.isReady ? .accentColor : AppPalette.danger,
                intro: guidance.intro,
                bullets: guidance.bullets.map { WarningBullet($0.icon, $0.text) },
                detail: guidance.detail,
                cancelTitle: guidance.cancelTitle,
                actions: guidance.actions.map { action in
                    WarningAction(action.title, style: action.isPrimary ? .preferred : .normal) {
                        switch action.kind {
                        case .migrate:
                            selectedToolDirIDs.removeAll()
                            for item in items { performMountMigrate(item) }
                        case .chooseDestination:
                            if let chosen = onSelectExternalDrive() {
                                askBatchMountMigrateToolDirs(items, destination: chosen)
                            }
                        case .openGuide(let page, let anchor):
                            NSWorkspace.shared.open(DocumentationLink.url(page: page, anchor: anchor))
                        case .recheck:
                            DispatchQueue.main.async {
                                askBatchMountMigrateToolDirs(items, destination: externalDriveURL)
                            }
                        }
                    }
                }
            )
        }
    }

    func performSelectedToolDirsRestore(_ items: [DataDirItem]) {
        guard !items.isEmpty else { return }
        if items.count == 1, let single = items.first {
            if DataDirStatus.mountStatuses.contains(single.status) || (!single.isMigratable && single.hasMountTransferRecord) {
                askMountRestore(single)
            } else {
                askRestore(single)
            }
            return
        }
        let names = items.map(\.name).joined(separator: "、")
        confirmRequest = makeConfirmRequest(
            title: "还原数据目录".localized,
            actionTitle: "继续".localized,
            message: "%lld 个目录".localizedFormat(Int64(items.count)) + "（\(names)）"
        ) {
            selectedToolDirIDs.removeAll()
            for item in items {
                if DataDirStatus.mountStatuses.contains(item.status) || (!item.isMigratable && item.hasMountTransferRecord) {
                    if let record = try? ContainerMountStore.shared.recordForRestore(at: item.path) {
                        performMountRestore(item, record: record)
                    }
                } else {
                    performRestore(item)
                }
            }
        }
    }

    func performSelectedToolDirsRelink(_ items: [DataDirItem]) {
        guard !items.isEmpty else { return }
        if items.count == 1, let single = items.first {
            askRelinkExternalData(single)
            return
        }
        let names = items.map(\.name).joined(separator: "、")
        confirmRequest = makeConfirmRequest(
            title: "恢复连接".localized,
            actionTitle: "恢复连接".localized,
            message: "%lld 个目录".localizedFormat(Int64(items.count)) + "（\(names)）"
        ) {
            selectedToolDirIDs.removeAll()
            for item in items {
                if let target = item.linkedDestination {
                    performRelinkExternalData(item, target: target)
                }
            }
        }
    }

}
