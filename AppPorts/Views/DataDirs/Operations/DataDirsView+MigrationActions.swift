import SwiftUI
import AppKit

extension DataDirsView {
    // MARK: - 迁移 / 还原 确认

    func askMigrate(_ item: DataDirItem) {
        if let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        if selectedTab == .appDirs, !AppInstallationLocation.confirmIfNeeded() { return }
        let needsMount = (!item.weChatSplitMembers.isEmpty && item.hasMountTransferRecord)
            || (partialWeChatMigrationEnabled && selectedWeChatPolicy.isAccount(item.path))
            || (item.requiresMountMigration && !classicModeActive)
            || item.symlinkMigrationBlockedReason != nil
        if ExternalDriveRegistry.shared.hasMultipleOnlineDrives(suppressVolumeAccess: { diskEjection.suppressesVolumeAccess(at: $0) }) {
            targetDrivePickerRequest = DataDirTargetDrivePickerRequest(
                item: item,
                isMountMigration: needsMount
            )
            return
        }
        if needsMount {
            continueAskMountMigrate(item, destination: externalDriveURL)
            return
        }
        continueAskMigrate(item, destination: externalDriveURL)
    }

    func continueAskMigrate(_ item: DataDirItem, destination: URL?) {
        guard let dest = destination else {
            AppLogger.shared.logError(
                "请求迁移数据目录被拒绝：未选择外部路径",
                context: [("item_name", item.name), ("path", item.path.path)],
                relatedURLs: [("item", item.path)]
            )
            presentError("请先选择外部存储路径".localized)
            return
        }

        // 检查关联应用是否正在运行
        if let runningAppName = runningAssociatedAppName(for: item) {
            presentError(String(format: "「%@」正在运行中，请先关闭该应用后再迁移其数据目录。".localized, runningAppName))
            return
        }

        let destPath = suggestedDestinationPath(for: item, under: dest)
        guard validateDestinationParent(destPath, under: dest) else { return }

        presentMigrationConfirmation(for: item, destinationPath: destPath,
                                     expectedRoot: dest,
                                     associatedApp: selectedTab == .appDirs ? selectedApp : nil)
    }

    func askRestore(_ item: DataDirItem) {
        if let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        if !item.weChatSplitMembers.isEmpty { askMountRestore(item); return }
        // 检查关联应用是否正在运行
        if let runningAppName = runningAssociatedAppName(for: item) {
            errorMessage = String(format: "「%@」正在运行中，请先关闭该应用后再还原其数据目录。".localized, runningAppName)
            showError = true
            return
        }

        let linkedDest = item.linkedDestination?.path ?? "（未知）".localized

        confirmRequest = makeConfirmRequest(
            title: "还原数据目录".localized,
            actionTitle: "继续".localized,
            message: String(format: "将「%@」还原到本地。\n\n外部来源：%@\n还原到：%@\n\n校验和切换成功后自动清理外部旧副本，还原直接完成。".localized,
                item.name, linkedDest, item.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")),
            action: { performRestore(item) }
        )
    }

    func isContainerSymlinkOperationBlocked(_ item: DataDirItem) -> Bool {
        guard item.type == .containers || item.type == .groupContainers, !classicModeActive else { return false }
        errorMessage = "容器目录不再使用符号链接迁移。请先「还原」到本地，再使用「挂载迁移」。".localized
        showError = true
        return true
    }

    func askManageExistingLink(_ item: DataDirItem) {
        guard !item.isUserDirectoryLink else { return }
        if let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        guard let linkedDest = item.linkedDestination else {
            AppLogger.shared.logError(
                "请求接管现有软链失败：无法读取目标路径",
                context: [("item_name", item.name), ("path", item.path.path)],
                relatedURLs: [("item", item.path)]
            )
            errorMessage = "无法读取现有软链的目标路径".localized
            showError = true
            return
        }

        // Existing container links may be brought home without enabling classic migration.
        if (item.type == .containers || item.type == .groupContainers), !classicModeActive {
            confirmRequest = makeConfirmRequest(title: "还原数据目录".localized, actionTitle: "还原".localized,
                message: String(format: "将「%@」还原到本地。\n\n外部来源：%@\n还原到：%@\n\n校验和切换成功后自动清理外部旧副本，还原直接完成。".localized,
                    item.name, linkedDest.path, item.path.path)) {
                    submitDataTask(item, title: "还原数据目录".localized, destinations: [linkedDest]) { progress in
                        let result = try await DataDirMover().restoreAndComplete(item: item,
                            progressHandler: { progress.update($0) })
                        return result.cleanupWarning
                    }
                }
            return
        }

        let canNormalize = DataDirMover.canNormalizeExistingLinkTarget(linkedDest)

        confirmRequest = WarningSheetRequest(
            title: "现有软链".localized,
            icon: "link",
            tint: .accentColor,
            intro: String(format: "检测到「%@」已经是一个现有软链。\n\n软链路径：%@\n目标路径：%@\n\n选择「规范化管理」后，AppPorts 会将这条软链接纳入受管状态，后续可直接还原。".localized,
                item.name, item.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), linkedDest.path),
            bullets: canNormalize ? [] : [
                WarningBullet("exclamationmark.circle", String(format: "外部存储目录不存在：%@".localized, linkedDest.path))
            ],
            detail: "强制解绑只移除本地软链并创建空目录，保留外部目标数据，无需连接外置盘。".localized,
            acknowledgementTitle: "解绑后，此目录将从空目录重新开始，原有数据不会自动恢复。".localized,
            actions: [
                WarningAction("强制解绑".localized, style: .destructive, requiresAcknowledgement: true) {
                    submitDataTask(item, title: "强制解绑".localized) { _ in
                        try await DataDirMover().resetExistingLink(item: item, expectedDestination: linkedDest)
                        return nil
                    }
                },
                WarningAction("规范化管理".localized, style: .preferred, isDisabled: !canNormalize) {
                    queueManagedLinkNormalization(item, currentTarget: linkedDest)
                }
            ]
        )
    }

    func askNormalizeManagedLink(_ item: DataDirItem) {
        if let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        if isContainerSymlinkOperationBlocked(item) { return }
        // 检查关联应用是否正在运行
        if let runningAppName = runningAssociatedAppName(for: item) {
            errorMessage = String(format: "「%@」正在运行中，请先关闭该应用后再整理其数据目录。".localized, runningAppName)
            showError = true
            return
        }

        guard let linkedDest = item.linkedDestination else {
            AppLogger.shared.logError(
                "请求规范化受管软链失败：无法读取目标路径",
                context: [("item_name", item.name), ("path", item.path.path)],
                relatedURLs: [("item", item.path)]
            )
            errorMessage = "无法读取已链接目录的目标路径".localized
            showError = true
            return
        }

        let normalizedTarget = normalizedManagementDestination(for: item, currentTarget: linkedDest)
        if let externalDriveURL, !validateDestinationParent(normalizedTarget, under: externalDriveURL) {
            return
        }

        confirmRequest = makeConfirmRequest(
            title: "整理已链接目录".localized,
            actionTitle: "继续".localized,
            message: String(format: "检测到「%@」已经由 AppPorts 接管，但外部目标仍位于旧路径。\n\n当前外部路径：%@\n规范后路径：%@\n\n继续后将进入二次确认，并执行真实迁移。".localized,
                item.name, linkedDest.path, normalizedTarget.path),
            action: { queueManagedLinkNormalization(item, currentTarget: linkedDest) }
        )
    }

    func queueManagedLinkNormalization(_ item: DataDirItem, currentTarget: URL) {
        let normalizedTarget = normalizedManagementDestination(for: item, currentTarget: currentTarget)
        if let externalDriveURL, !validateDestinationParent(normalizedTarget, under: externalDriveURL) {
            return
        }
        let currentPath = currentTarget.path
        let normalizedPath = normalizedTarget.path
        let note = currentPath == normalizedPath
            ? "当前路径已经符合 AppPorts 的规范路径。".localized
            : "当前路径与规范路径不同。本次操作会将外部数据移动到规范路径，并重建本地软链接。".localized

        managedLinkNormalizationItem = item
        managedLinkNormalizationCurrentTarget = currentTarget
        let request = WarningSheetRequest(
            title: "确认规范化管理".localized,
            icon: "questionmark.circle.fill",
            tint: .accentColor,
            intro: String(format: "请确认是否继续规范化管理「%@」。\n\n现在的路径：%@\n规范后路径：%@\n\n%@".localized,
                item.name, currentPath, normalizedPath, note),
            onCancel: { clearManagedLinkNormalizationState() },
            actions: [
                WarningAction("确认".localized, style: .preferred) {
                    if let item = managedLinkNormalizationItem,
                       let target = managedLinkNormalizationCurrentTarget {
                        performManageExistingLink(item, target: target)
                    }
                    clearManagedLinkNormalizationState()
                }
            ]
        )
        confirmRequest = nil
        // 先关掉上一个弹窗，下一拍再开这一个，避免同一帧内切换 sheet。
        DispatchQueue.main.async {
            self.managedLinkNormalizationRequest = request
        }
    }

    func askRelinkExternalData(_ item: DataDirItem) {
        if let job = activeJob(for: item) { migrationTasks.openJobDetail(job); return }
        if isContainerSymlinkOperationBlocked(item) { return }
        // 检查关联应用是否正在运行
        if let runningAppName = runningAssociatedAppName(for: item) {
            errorMessage = String(format: "「%@」正在运行中，请先关闭该应用后再接回其数据目录。".localized, runningAppName)
            showError = true
            return
        }

        guard let linkedDest = item.linkedDestination else {
            AppLogger.shared.logError(
                "请求接回外部数据失败：无法读取目标路径",
                context: [("item_name", item.name), ("path", item.path.path)],
                relatedURLs: [("item", item.path)]
            )
            errorMessage = "无法读取外部目录路径".localized
            showError = true
            return
        }

        confirmRequest = makeConfirmRequest(
            title: "接回外部数据".localized,
            actionTitle: "接回".localized,
            message: String(format: "检测到「%@」的数据目录已存在于外部存储，但本地原路径尚未建立链接。\n\n本地原路径：%@\n外部目录：%@\n\n选择「接回」后，AppPorts 会在原路径补建符号链接，并将其纳入受管状态。".localized,
                item.name, item.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), linkedDest.path),
            action: { performRelinkExternalData(item, target: linkedDest) }
        )
    }

    // 任务提交与错误提示

    func presentError(_ message: String) {
        errorMessage = message
        showError = true
    }

    func submitDataTask(_ item: DataDirItem, title: String, destinations: [URL] = [],
                                associatedApp: AppItem? = nil, mount: Bool = false,
                                requireAppStopped: Bool = true,
                                retrying: MigrationJob.RetryToken? = nil,
                                recovery: (@MainActor (Error, MigrationJob.RetryToken) -> Void)? = nil,
                                operation: @escaping @Sendable (DataTransferProgress) async throws -> String?) {
        let app = associatedApp ?? (selectedTab == .appDirs ? selectedApp : nil)
        if requireAppStopped, let name = runningAssociatedAppName(for: item, associatedApp: app) {
            errorMessage = String(format: "「%@」正在运行中，请先退出应用。".localized, name)
            showError = true
            return
        }
        var subjectPaths = [item.path] + destinations + item.weChatSplitMembers.map(\.path)
        if let target = item.linkedDestination { subjectPaths.append(target) }
        var paths = subjectPaths
        if let app { paths += [app.path, app.displayURL] }
        var keys: Set<String> = mount ? ["apfs-layout"] : []
        let identifier = app.flatMap { try? resolveRealAppURL($0) }.flatMap { CodeSigner.bundleIdentifier(at: $0) }
            ?? item.associatedBundleIdentifier
        if let identifier {
            keys.insert("application:" + identifier)
        }
        let category: MigrationCategory = item.type == .dotFolder ? .tools : .appData
        let taskTitle = title.contains(item.name) ? title : title + " · " + item.name
        MigrationTaskCenter.shared.submit(title: taskTitle, category: category,
            resources: MigrationResources(paths: paths, keys: keys, subjectPaths: subjectPaths),
            retrying: retrying, recovery: recovery, operation: { progress in
                try await MigrationExecution.control?.checkpointAsync()
                let directory = ContainerMountStore.shared.fileURLForDeletionAuthorization.deletingLastPathComponent()
                    .appendingPathComponent("launch-locks", isDirectory: true)
                return try await ApplicationLaunchProtection.run(identifier: requireAppStopped ? identifier : nil, directory: directory) {
                    if requireAppStopped,
                       await MigrationApplicationState.isRunning(appURL: app?.displayURL, bundleIdentifier: identifier) {
                        throw AppMoverError.appIsRunning
                    }
                    progress.setDirectory(item.path)
                    return try await operation(progress)
                }
            }, completion: { reloadCurrentTab() })
    }


    func appDataPreparation(
        for app: AppItem?,
        destination: URL?,
        splitMode: Bool? = nil,
        preferredSplitGroup: PartialWeChatMigrationPolicy.SplitGroup? = nil
    ) -> AppDataMigrationPreparation? {
        app.map {
            AppDataMigrationPreparation(
                app: $0,
                externalRoot: destination,
                splitMode: splitMode ?? partialWeChatMigrationEnabled,
                preferredSplitGroup: preferredSplitGroup,
                containerIdentifier: weChatContainerIdentifier
            )
        }
    }

    func configuredWeChatMigrationItem(
        _ item: DataDirItem,
        mode: WeChatAccountMigrationService.Mode,
        sizing: WeChatAccountMigrationService.Sizing?
    ) -> DataDirItem {
        var configured = item
        switch mode {
        case .whole:
            configured.weChatSplitMembers = []
            configured.weChatExpectedMemberCount = PartialWeChatMigrationPolicy.memberNames.count
            if let sizing { configured.applySize(sizing.total) }
        case .split:
            let members = selectedWeChatPolicy.existingDirectoryMembers(of: item.path, group: .media).map { url in
                var member = DataDirItem(
                    name: PartialWeChatMigrationPolicy.displayMemberLabel(for: url),
                    path: url,
                    type: .containers,
                    priority: .critical,
                    description: "容器内部数据目录"
                )
                member.isMigratable = true
                member.requiresMountMigration = true
                return member
            }
            configured.weChatSplitMembers = members
            configured.weChatExpectedMemberCount = PartialWeChatMigrationPolicy.memberNames.count
            if let sizing { configured.applySize(sizing.media) }
        case .filesAndVideos:
            let members = selectedWeChatPolicy.existingDirectoryMembers(of: item.path, group: .filesAndVideos).map { url in
                var member = DataDirItem(
                    name: PartialWeChatMigrationPolicy.displayMemberLabel(for: url),
                    path: url,
                    type: .containers,
                    priority: .critical,
                    description: "容器内部数据目录"
                )
                member.isMigratable = true
                member.requiresMountMigration = true
                return member
            }
            configured.weChatSplitMembers = members
            configured.weChatExpectedMemberCount = max(1, members.count)
            if let sizing { configured.applySize(sizing.filesAndVideos) }
        }
        return configured
    }

    func performMigrate(_ item: DataDirItem, to dest: URL, expectedRoot: URL? = nil, associatedApp: AppItem? = nil) {
        // 迁移要求目录在复制期间不被写入，否则搬过去的内容可能不完整。
        // 先探测，再有占用时交给用户结束进程；结束后重新探测确认。
        guardNoWriters(at: item.path) {
            performMigrateNow(item, to: dest, expectedRoot: expectedRoot, associatedApp: associatedApp)
        }
    }

}
