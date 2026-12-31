import SwiftUI
import AppKit

extension DataDirsView {
    func performMigrateNow(_ item: DataDirItem, to dest: URL, expectedRoot: URL? = nil, associatedApp: AppItem? = nil) {
        let app = associatedApp ?? (selectedTab == .appDirs ? selectedApp : nil)
        if app != nil, !AppInstallationLocation.confirmIfNeeded() { return }
        let resolvedRoot = expectedRoot ?? externalDriveURL
        if let resolvedRoot,
           !validateDestinationParent(dest.appendingPathComponent(item.path.lastPathComponent), under: resolvedRoot) {
            return
        }
        let preparation = appDataPreparation(for: app, destination: resolvedRoot)
        submitDataTask(item, title: "迁移「%@」".localizedFormat(item.name),
                       destinations: [dest.appendingPathComponent(item.path.lastPathComponent)], associatedApp: associatedApp) { progress in
            let fresh = try await preparation?.refresh(item, progress: progress) ?? item
            let result = try await DataDirMover().migrateAndComplete(item: fresh, to: dest,
                expectedRoot: resolvedRoot,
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

    func presentMigrationConfirmation(for item: DataDirItem, destinationPath: URL, expectedRoot: URL? = nil, associatedApp: AppItem? = nil) {
        let sizeInfo = item.size.map { String(format: "，大小约 %@".localized, $0) } ?? ""
        let detail = String(format: "将「%@」迁移到外部存储%@。\n\n源路径：%@\n目标路径：%@\n\n校验和切换成功后自动清理旧副本。应用签名保持不变。".localized,
                            item.name, sizeInfo, item.path.path, destinationPath.path)
        let ownershipNote = ownershipStorageNote(for: destinationPath)
        let execute = {
            performMigrate(item, to: destinationPath.deletingLastPathComponent(),
                           expectedRoot: expectedRoot, associatedApp: associatedApp)
        }
        if classicModeActive, item.requiresMountMigration {
            var actions: [WarningAction] = [
                WarningAction("改用挂载迁移".localized) {
                    DispatchQueue.main.async {
                        if let expectedRoot {
                            continueAskMountMigrate(item, destination: expectedRoot)
                        } else {
                            askMountMigrate(item)
                        }
                    }
                }
            ]
            if let associatedApp, let onResignApp {
                actions.append(WarningAction("先手动重签".localized) { onResignApp(associatedApp) })
            }
            actions.append(WarningAction("仅迁移数据".localized, style: .preferred, handler: execute))
            migrationRiskRequest = WarningSheetRequest(
                title: "经典模式迁移".localized, tint: .orange,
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
            icon: "questionmark.circle.fill",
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
        if ExternalDriveRegistry.shared.hasMultipleOnlineDrives(suppressVolumeAccess: { diskEjection.suppressesVolumeAccess(at: $0) }) {
            targetDrivePickerRequest = DataDirTargetDrivePickerRequest(
                item: item,
                isMountMigration: true
            )
            return
        }
        continueAskMountMigrate(item, destination: externalDriveURL)
    }

    func continueAskMountMigrate(_ item: DataDirItem, destination: URL?) {
        if !item.weChatSplitMembers.isEmpty, item.hasMountTransferRecord {
            weChatMigrationMode = item.isWeChatFilesAndVideosSplit ? .filesAndVideos : .split
            checkMountMigrationDestination(for: item, destination: destination)
            return
        }
        if partialWeChatMigrationEnabled, selectedWeChatPolicy.isAccount(item.path) {
            if requestAssociatedAppExit(for: item, continuing: { continueAskMountMigrate(item, destination: destination) }) { return }
            weChatMigrationDestination = destination
            weChatMigrationItem = item
            return
        }
        weChatMigrationMode = .whole
        checkMountMigrationDestination(for: item, destination: destination)
    }

    func checkMountMigrationDestination(for item: DataDirItem, destination: URL?) {
        guard AppInstallationLocation.confirmIfNeeded() else { return }
        if requestAssociatedAppExit(for: item, continuing: { checkMountMigrationDestination(for: item, destination: destination) }) { return }
        guard !isCheckingMountDestination else { return }
        isCheckingMountDestination = true
        let sourceTab = selectedTab
        let sourceApp = selectedTab == .appDirs ? selectedApp : nil
        let sourceAppID = sourceApp?.id
        let bundleIdentifier = sourceApp.flatMap { (try? resolveRealAppURL($0)).flatMap { CodeSigner.bundleIdentifier(at: $0) } }
            ?? item.associatedBundleIdentifier
        Task { @MainActor in
            // 先只读检查目标盘（格式、加密、空间），再决定给确认框还是给引导。
            let outcome = await MountMigrationPreflight().evaluate(
                destination: destination,
                dataBytes: item.sizeBytes,
                bundleIdentifier: bundleIdentifier
            )
            isCheckingMountDestination = false
            guard selectedTab == sourceTab,
                  (sourceTab != .appDirs || selectedApp?.id == sourceAppID),
                  !operationState.blocksInteraction else { return }
            AppLogger.shared.logContext(
                "挂载迁移前检查目标盘",
                details: [
                    ("item_name", item.name),
                    ("external_root", destination?.path),
                    ("outcome", String(describing: outcome))
                ]
            )
            presentMountMigrationGuidance(for: item, destination: destination, outcome: outcome, sourceTab: sourceTab)
        }
    }

    /// 按检查结果展示确认框或引导。只有「可以迁移」时才有「迁移数据」按钮。
    func presentMountMigrationGuidance(
        for item: DataDirItem,
        destination: URL?,
        outcome: MountMigrationPreflight.Outcome,
        sourceTab: DataTab? = nil
    ) {
        let effectiveTab = sourceTab ?? selectedTab
        let displayAppName = effectiveTab == .appDirs ? (selectedApp?.displayName ?? item.name) : item.name
        let estimatedDurationText = destination.flatMap {
            ExternalDriveSpeedBenchmark.cachedResult(for: $0)?
                .estimatedTransferDuration(forBytes: item.sizeBytes)?
                .formattedBulletText
        }
        let guidance = MountMigrationGuidance.make(
            outcome: outcome,
            appName: displayAppName,
            dataSize: item.size,
            sourcePath: item.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
            destinationPath: destination?.path,
            estimatedTransferDurationText: estimatedDurationText
        )
        // 确认框里写明的存储方式随「迁移数据」原样交给迁移器，只属于这一次检查结果：
        // 换目录、换目标盘或重新检查都会得到各自的方案，弹窗之间互不串扰。
        // 独立加密不经过这里，由「加密后迁移…」收齐密码后直接开始。
        let confirmedStrategy: BackingStorageStrategy?
        if case .ready(_, let route) = outcome { confirmedStrategy = route.strategy } else { confirmedStrategy = nil }
        mountMigrationRequest = WarningSheetRequest(
            title: guidance.title,
            icon: guidance.icon,
            tint: guidance.isReady ? .accentColor : .orange,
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
                                encryptedMigrationRequest = EncryptedMigrationRequest(item: item, destination: destination)
                            }
                        } else if confirmedStrategy?.isEncrypted == true {
                            DispatchQueue.main.async { presentSparseEncryptionSheet(for: item, destination: destination) }
                        } else { performMountMigrate(item, destination: destination, strategy: confirmedStrategy) }
                    case .chooseDestination:
                        if let chosenDestination = onSelectExternalDrive() {
                            checkMountMigrationDestination(for: item, destination: chosenDestination)
                        }
                    case .encryptedMigrate:
                        DispatchQueue.main.async { presentSparseEncryptionSheet(for: item, destination: destination) }
                    case .openGuide(let page, let anchor):
                        NSWorkspace.shared.open(DocumentationLink.url(page: page, anchor: anchor))
                    case .recheck:
                        DispatchQueue.main.async {
                            let targetDestination = destination ?? externalDriveURL
                            if !item.weChatSplitMembers.isEmpty, item.hasMountTransferRecord {
                                checkMountMigrationDestination(for: item, destination: targetDestination)
                            } else if destination != nil {
                                checkMountMigrationDestination(for: item, destination: targetDestination)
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
    func presentSparseEncryptionSheet(for item: DataDirItem, destination: URL? = nil) {
        SparseBundleRecoveryAdvisor.presentPassphraseSheet(purpose: .migrate) { result in
            guard !operationState.blocksInteraction else { return }
            switch result {
            case .notEncrypted:
                checkMountMigrationDestination(for: item, destination: destination ?? externalDriveURL)
            case .generated, .passphrase:
                performEncryptedSparseMigrate(item, destination: destination, supplied: result)
            }
        }
    }

    private func performEncryptedSparseMigrate(_ item: DataDirItem,
                                               destination: URL? = nil,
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
                            destination: destination,
                            encryption: APFSVolumeEncryption.Credentials(passphrase: passphrase, saveToKeychain: true),
                            strategy: .encryptedStandaloneSparseBundle)
    }

}
