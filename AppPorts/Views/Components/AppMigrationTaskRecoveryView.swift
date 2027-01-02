import SwiftUI
import AppKit
import Darwin

/// Opens Finder for a pending app transfer artifact.
///
/// Hidden dot-prefixed staging directories (`.appports-transfer-*` /
/// `.appports-entry-*`) cannot be highlighted reliably with
/// `activateFileViewerSelecting` because Finder hides dot-prefixed entries in
/// their parent directory by default. Opening plain non-package directories
/// directly with `NSWorkspace.open` drops the user straight inside the folder
/// so they can inspect, move, or delete retained files immediately.
enum AppTransferFinderReveal {
    enum Action: Equatable, Sendable {
        case openDirectory(URL)
        case revealItem(URL)
    }

    static func action(
        for url: URL,
        isFilePackage: (String) -> Bool = { NSWorkspace.shared.isFilePackage(atPath: $0) }
    ) -> Action {
        let standardized = url.standardizedFileURL
        var info = stat()
        if lstat(standardized.path, &info) == 0 {
            if (info.st_mode & S_IFMT) == S_IFDIR && !isFilePackage(standardized.path) {
                return .openDirectory(standardized)
            }
            return .revealItem(standardized)
        }
        var cursor = standardized.deletingLastPathComponent()
        while cursor.path != "/" {
            var parentInfo = stat()
            if lstat(cursor.path, &parentInfo) == 0, (parentInfo.st_mode & S_IFMT) == S_IFDIR {
                return .openDirectory(cursor)
            }
            let next = cursor.deletingLastPathComponent()
            if next.path == cursor.path { break }
            cursor = next
        }
        return .openDirectory(URL(fileURLWithPath: "/"))
    }

    @MainActor
    static func openInFinder(_ url: URL) {
        switch action(for: url) {
        case .openDirectory(let directory):
            NSWorkspace.shared.open(directory)
        case .revealItem(let item):
            NSWorkspace.shared.activateFileViewerSelecting([item])
        }
    }
}

/// Recovery reads the durable transaction, rather than relying on an error callback.
@MainActor
struct AppMigrationTaskRecoveryView: View {
    let job: MigrationJob?
    let scopeDriveURL: URL?
    let onCompleted: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var records: [AppTransferRecord] = []
    @State private var message = ""
    @State private var loading = true
    @State private var forcedOperation: ForcedRecoveryRequest?
    @State private var recordIssues: [AppTransferRecordIssue] = []
    @State private var appManagementState: AppManagementPermission.State = .unknown

    init(
        job: MigrationJob? = nil,
        scopeDriveURL: URL? = nil,
        onCompleted: (() -> Void)? = nil
    ) {
        self.job = job
        self.scopeDriveURL = scopeDriveURL
        self.onCompleted = onCompleted
    }

    private struct ForcedRecoveryRequest: Identifiable {
        let id: UUID
        let appName: String
        let restore: Bool
        let sourcePath: String?
        let destinationPath: String?
    }

    private var allSwitchComplete: Bool {
        !records.isEmpty && records.allSatisfy(\.isSwitchComplete)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("处理应用迁移异常".localized).font(AppDialogTypography.title)
            if let jobMessage = job?.message, !jobMessage.isEmpty {
                Text(verbatim: jobMessage).font(AppDialogTypography.body).textSelection(.enabled)
            } else {
                Text("以下应用迁移记录上次中断或仍有旧副本待清理，可重试收尾、强制回迁或归档。".localized)
                    .font(AppDialogTypography.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if needsAppManagementGuidance {
                VStack(alignment: .leading, spacing: 8) {
                    Text("AppPorts 尚未获得系统的「App 管理」权限，可能导致替换或清理本地应用时被拒绝。开启权限后点击下方「重试处理」即可继续，无需重新复制。".localized)
                        .font(AppDialogTypography.body)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("前往「App 管理」设置".localized) {
                        FullDiskAccessGuide.shared.openSettings(for: .appManagement, dismiss: {})
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.orange.opacity(0.3), lineWidth: 1)
                )
            }
            if loading {
                ProgressView()
            } else {
                if !message.isEmpty {
                    Text(verbatim: message).font(AppDialogTypography.body).foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(records) { record in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: record.appName).font(AppDialogTypography.body)
                                ForEach(record.pendingTasks) { task in
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(verbatim: task.message)
                                            if let path = task.path {
                                                Text(verbatim: path).foregroundStyle(.secondary).textSelection(.enabled)
                                            }
                                        }
                                        Spacer()
                                        if let path = task.path {
                                            Button("在访达中查看".localized) {
                                                AppTransferFinderReveal.openInFinder(URL(fileURLWithPath: path))
                                            }
                                        }
                                    }
                                    .font(AppDialogTypography.body)
                                }
                                HStack {
                                    if record.hasOnlyUnclaimedArtifactsRemaining,
                                       let firstUnclaimed = record.unclaimedPaths.first {
                                        Button("在访达中查看".localized) {
                                            AppTransferFinderReveal.openInFinder(URL(fileURLWithPath: firstUnclaimed))
                                        }
                                        .buttonStyle(.borderedProminent)
                                    }
                                    Button(record.isSwitchComplete ? "清理旧副本".localized : "重试处理".localized) {
                                        retry(record)
                                    }
                                }
                                HStack {
                                    Button("忽略错误强制回迁".localized) {
                                        forcedOperation = .init(
                                            id: record.operationID,
                                            appName: record.appName,
                                            restore: true,
                                            sourcePath: record.sourcePath,
                                            destinationPath: record.destinationPath
                                        )
                                    }
                                    .disabled(record.direction == .relocate)
                                    Button("忽略错误结束任务".localized) {
                                        forcedOperation = .init(
                                            id: record.operationID,
                                            appName: record.appName,
                                            restore: false,
                                            sourcePath: record.sourcePath,
                                            destinationPath: record.destinationPath
                                        )
                                    }
                                }
                                .font(AppDialogTypography.body)
                            }
                        }
                        ForEach(recordIssues) { issue in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: issue.appName).font(AppDialogTypography.body)
                                Text(verbatim: issue.message).font(AppDialogTypography.body)
                                if let id = UUID(uuidString: issue.url.deletingPathExtension().lastPathComponent) {
                                    Button("忽略错误结束任务".localized) {
                                        forcedOperation = .init(
                                            id: id,
                                            appName: issue.appName,
                                            restore: false,
                                            sourcePath: issue.knownPaths.first,
                                            destinationPath: issue.knownPaths.dropFirst().first
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
            HStack {
                if job == nil {
                    Button("刷新".localized) { Task { await loadRecords() } }
                }
                if !records.isEmpty {
                    Button(allSwitchComplete ? "一键清理全部旧副本".localized : "一键重试全部".localized) {
                        retryAll(records)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
                Button("关闭".localized) { dismiss() }
            }
        }
        .padding(20)
        .appDialogTypography()
        .frame(width: 500)
        .task { await loadRecords() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshAppManagementState() }
        }
        .alert(item: $forcedOperation) { request in
            Alert(
                title: Text(request.restore ? "忽略错误强制回迁".localized : "忽略错误结束任务".localized),
                message: Text(request.restore
                    ? "将外置盘上的应用复制到本地，不进行内容校验。复制成功后替换本地链接，保留外置盘原文件和已有本地副本；原迁移记录归档为未完成。".localized
                    : "只将这条迁移记录强制归档为未完成，解除其占用，不删除任何文件；下次迁移可以重新开始。".localized),
                primaryButton: .destructive(Text("继续".localized)) { forceRecover(request) },
                secondaryButton: .cancel(Text("取消".localized)))
        }
    }

    private var needsAppManagementGuidance: Bool {
        guard appManagementState == .denied else { return false }
        let texts = (job.map { [$0.message] } ?? [])
            + records.compactMap(\.recoverableReason)
            + records.flatMap(\.pendingTasks).map(\.message)
        return texts.contains { text in
            text.localizedCaseInsensitiveContains("permission denied")
                || text.localizedCaseInsensitiveContains("operation not permitted")
                || text.contains("权限被拒绝")
                || text.contains("不允许")
                || text.contains("权限不足")
                || text.contains("App 管理")
                || text.contains("EACCES")
                || text.contains("EPERM")
        }
    }

    private func refreshAppManagementState() async {
        let state = await Task.detached(priority: .utility) {
            AppManagementPermission.state()
        }.value
        guard !Task.isCancelled else { return }
        appManagementState = state
    }

    nonisolated static func filterInventory(
        _ inventory: AppTransferStore.Inventory,
        paths: Set<String>?,
        operationIDs: Set<UUID>,
        scopeDrive: URL?
    ) -> (records: [AppTransferRecord], issues: [AppTransferRecordIssue]) {
        if let paths {
            let matches = inventory.records.filter {
                operationIDs.contains($0.operationID)
                    || paths.contains($0.sourcePath)
                    || paths.contains($0.destinationPath)
            }
            let relatedIssues = inventory.issues.filter { issue in
                let issueID = UUID(uuidString: issue.url.deletingPathExtension().lastPathComponent)
                return (issueID.map { operationIDs.contains($0) } ?? false)
                    || !paths.isDisjoint(with: issue.knownPaths)
            }
            return (matches, relatedIssues)
        } else if let scopeDrive {
            let scopeRoot = ExternalDriveRegistry.externalVolumeRoot(from: scopeDrive.path)
            let matches = inventory.records.filter { rec in
                ExternalDriveRegistry.belongsToDrive(
                    recordPath: rec.destinationPath,
                    recordVolumeUUID: nil,
                    targetURL: scopeDrive,
                    targetVolumeRoot: scopeRoot,
                    targetVolumeUUID: nil
                ) || ExternalDriveRegistry.belongsToDrive(
                    recordPath: rec.sourcePath,
                    recordVolumeUUID: nil,
                    targetURL: scopeDrive,
                    targetVolumeRoot: scopeRoot,
                    targetVolumeUUID: nil
                )
            }
            let relatedIssues = inventory.issues.filter { issue in
                issue.knownPaths.isEmpty || issue.knownPaths.contains { path in
                    ExternalDriveRegistry.belongsToDrive(
                        recordPath: path,
                        recordVolumeUUID: nil,
                        targetURL: scopeDrive,
                        targetVolumeRoot: scopeRoot,
                        targetVolumeUUID: nil
                    )
                }
            }
            return (matches, relatedIssues)
        } else {
            return (inventory.records, inventory.issues)
        }
    }

    private func loadRecords() async {
        loading = true
        let paths = job?.resources.paths
        let operationIDs = job?.resources.dataOperationIDs ?? []
        let scopeDrive = scopeDriveURL
        let result = await Task.detached(priority: .utility) { () -> ([AppTransferRecord], [AppTransferRecordIssue], String, AppManagementPermission.State) in
            let permissionState = AppManagementPermission.state()
            do {
                let inventory = try AppMigrationService().pendingTransferInspection()
                let filtered = Self.filterInventory(inventory, paths: paths, operationIDs: operationIDs, scopeDrive: scopeDrive)
                let issues = filtered.issues.map(\.message).joined(separator: "\n")
                return (filtered.records, filtered.issues, issues, permissionState)
            } catch { return ([], [], error.localizedDescription, permissionState) }
        }.value
        guard !Task.isCancelled else { return }
        records = result.0
        recordIssues = result.1
        message = result.2
        appManagementState = result.3
        if records.isEmpty && recordIssues.isEmpty && message.isEmpty {
            message = "未找到待处理的迁移记录，可能已由后台完成收尾。请关闭窗口后刷新应用列表。".localized
        }
        loading = false
    }

    private func resources(for request: ForcedRecoveryRequest) -> MigrationResources {
        if let job { return job.resources }
        let urls = [request.sourcePath, request.destinationPath]
            .compactMap { $0 }
            .map { URL(fileURLWithPath: $0) }
        return MigrationResources(paths: urls, keys: ["all-file-operations"])
    }

    private func resources(for record: AppTransferRecord) -> MigrationResources {
        if let job { return job.resources }
        return MigrationResources(
            paths: [URL(fileURLWithPath: record.sourcePath), URL(fileURLWithPath: record.destinationPath)],
            keys: ["all-file-operations"]
        )
    }

    private func forceRecover(_ request: ForcedRecoveryRequest) {
        let originalJobID = job?.id
        let callback = onCompleted
        MigrationTaskCenter.shared.submit(
            title: (request.restore ? "强制回迁".localized : "归档未完成任务".localized) + " · " + request.appName,
            category: .apps, resources: resources(for: request),
            operation: { progress in
                let message = try await AppMigrationService().recoverTransferIgnoringErrors(
                    operationID: request.id, restore: request.restore, progress: progress)
                if let originalJobID {
                    await MainActor.run {
                        MigrationTaskCenter.shared.markArchivedIncomplete(originalJobID, message: message)
                    }
                }
                // The override action can finish, but an unverified restored app remains a warning.
                return request.restore ? message : nil
            },
            completion: {
                callback?()
            })
        dismiss()
    }

    private func retry(_ record: AppTransferRecord) {
        let callback = onCompleted
        MigrationTaskCenter.shared.submit(
            title: (record.isSwitchComplete ? "清理旧副本".localized : "重试处理".localized) + " · " + record.appName,
            category: .apps, resources: resources(for: record),
            operation: { progress in
                progress.setDirectory(URL(fileURLWithPath: record.sourcePath))
                let result = try await AppMigrationService().retryTransfer(
                    operationID: record.operationID,
                    allowsAdministratorPrompt: true,
                    progressHandler: { progress.update($0) }
                )
                return result.pendingMessage
            },
            completion: {
                callback?()
            })
        dismiss()
    }

    private func retryAll(_ targets: [AppTransferRecord]) {
        guard !targets.isEmpty else { return }
        let callback = onCompleted
        let urls = targets.flatMap { [URL(fileURLWithPath: $0.sourcePath), URL(fileURLWithPath: $0.destinationPath)] }
        let title = allSwitchComplete ? "一键清理全部旧副本".localized : "一键重试全部".localized
        MigrationTaskCenter.shared.submit(
            title: title,
            category: .apps,
            resources: MigrationResources(paths: urls, keys: ["all-file-operations"]),
            operation: { progress in
                var warnings: [String] = []
                let service = AppMigrationService()
                for record in targets {
                    try Task.checkCancellation()
                    progress.setDirectory(URL(fileURLWithPath: record.sourcePath))
                    do {
                        let result = try await service.retryTransfer(
                            operationID: record.operationID,
                            allowsAdministratorPrompt: true,
                            progressHandler: { progress.update($0) }
                        )
                        if let pending = result.pendingMessage, !pending.isEmpty {
                            warnings.append("\(record.appName): \(pending)")
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        warnings.append("\(record.appName): \(error.localizedDescription)")
                    }
                }
                return warnings.isEmpty ? nil : warnings.joined(separator: "\n\n")
            },
            completion: {
                callback?()
            }
        )
        dismiss()
    }
}
