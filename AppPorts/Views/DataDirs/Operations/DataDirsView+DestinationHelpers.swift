import SwiftUI
import AppKit

extension DataDirsView {
    func requestAssociatedAppExit(for item: DataDirItem, associatedApp: AppItem? = nil,
                                          useSelectedApp: Bool = true, retrying: MigrationJob.RetryToken? = nil,
                                          continuing action: @escaping () -> Void) -> Bool {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return true }
        let app = associatedApp ?? (useSelectedApp && selectedTab == .appDirs ? selectedApp : nil)
        let appURL = app.map { (try? resolveRealAppURL($0)) ?? $0.displayURL }
        let bundleID = appURL.flatMap { CodeSigner.bundleIdentifier(at: $0) } ?? item.associatedBundleIdentifier
        let running = NSWorkspace.shared.runningApplications.filter { candidate in
            if let appURL {
                return AppRunningState.matches(appURL: appURL, bundleIdentifier: bundleID,
                    application: .init(bundleURL: candidate.bundleURL, bundleIdentifier: candidate.bundleIdentifier))
            }
            return bundleID != nil && candidate.bundleIdentifier == bundleID
        }
        guard !running.isEmpty else { return false }
        let name = app?.displayName ?? running.first?.localizedName ?? item.name
        confirmRequest = makeConfirmRequest(title: "先退出关联应用".localized, actionTitle: "退出应用并继续".localized,
            message: String(format: "「%@」正在使用这些数据。AppPorts 将请求它正常退出，退出后继续本次操作。".localized, name)) {
                Task { @MainActor in
                    if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
                    for application in running where !application.isTerminated { _ = application.terminate() }
                    let deadline = ProcessInfo.processInfo.systemUptime + 8
                    while running.contains(where: { !$0.isTerminated }), ProcessInfo.processInfo.systemUptime < deadline {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
                    if running.allSatisfy(\.isTerminated) { action() }
                    else {
                        confirmRequest = makeConfirmRequest(title: "等待应用退出".localized, actionTitle: "继续".localized,
                            message: "请先完成关联应用中的保存或退出确认，然后点击继续。".localized, action: action)
                    }
                }
            }
        return true
    }

    func retryPendingOperations(operationID: UUID? = nil) {
        // 依据待处理记录检查关联应用，不能只检查当前选中的应用。
        var pendingApps: [(String, String?, String)] = dataTransfers.filter {
            operationID == nil ? $0.cleanupDisposition != .keep : $0.operationID == operationID
        }.map { ($0.appName, $0.bundleIdentifier, $0.originalPath) }
        if operationID == nil {
            pendingApps += pendingCleanups.map { ($0.mountRecord.appName, $0.mountRecord.bundleIdentifier, $0.localPath) }
            pendingApps += preservedMaterials.compactMap { material in
                material.recoveryRecord.map { ($0.appName, $0.bundleIdentifier, $0.originalPath) }
            }
        }
        if let (name, identifier, path) = pendingApps.first(where: { _, identifier, _ in
            guard let identifier else { return false }
            return !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty
        }) {
            var item = DataDirItem(name: name, path: URL(fileURLWithPath: path),
                type: .containers, priority: .critical, description: "")
            item.associatedBundleIdentifier = identifier
            if requestAssociatedAppExit(for: item, useSelectedApp: false, continuing: { retryPendingOperations(operationID: operationID) }) { return }
        }
        MigrationTaskCenter.shared.submit(title: "继续处理".localized, category: .appData,
            resources: MigrationResources(paths: [], keys: ["all-file-operations"], dataOperationIDs: Set([operationID].compactMap { $0 })), operation: { _ in
                let warnings = await OperationMaintenance.shared.runManagedDataOperations(retryOperationID: operationID)
                try Task.checkCancellation()
                return warnings.isEmpty ? nil : warnings.joined(separator: "\n\n")
            }, completion: { reloadCurrentTab() })
    }

    func suggestedDestinationPath(for item: DataDirItem, under externalRoot: URL) -> URL {
        guard item.type != .dotFolder else {
            return externalRoot.appendingPathComponent(ExternalDirectoryNaming.targetDirectoryName(for: item.type)).appendingPathComponent(item.path.lastPathComponent)
        }

        let standardizedPath = item.path.standardizedFileURL.path
        let libraryRoot = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library").standardizedFileURL.path

        if standardizedPath.hasPrefix(libraryRoot + "/") {
            let relativePath = String(standardizedPath.dropFirst(libraryRoot.count + 1))
            return externalRoot.appendingPathComponent(relativePath)
        }

        return externalRoot.appendingPathComponent(ExternalDirectoryNaming.targetDirectoryName(for: item.type)).appendingPathComponent(item.path.lastPathComponent)
    }

    func validateDestinationParent(_ destinationPath: URL, under externalRoot: URL) -> Bool {
        let parent = destinationPath.deletingLastPathComponent()
        guard ExternalDirectoryNaming.isValidCategoryDestination(parent, under: externalRoot) else {
            AppLogger.shared.logError(
                "请求迁移或整理被拒绝：目标分类目录指向所选外置存储之外或不可用",
                context: [("destination", destinationPath.path), ("external_root", externalRoot.path)],
                relatedURLs: [("parent", parent), ("external_root", externalRoot)]
            )
            errorMessage = DataDirError.destinationEscapesRoot(parent).localizedDescription
            showError = true
            return false
        }
        return true
    }

    func normalizedManagementDestination(for item: DataDirItem, currentTarget: URL) -> URL {
        if let externalDriveURL {
            return suggestedDestinationPath(for: item, under: externalDriveURL)
        }

        if item.type != .dotFolder {
            let libraryRoot = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library").standardizedFileURL.path
            let localPath = item.path.standardizedFileURL.path

            if localPath.hasPrefix(libraryRoot + "/") {
                let relativePath = String(localPath.dropFirst(libraryRoot.count + 1))
                if let range = currentTarget.standardizedFileURL.path.range(of: "/Library/\(relativePath)") {
                    let basePath = String(currentTarget.standardizedFileURL.path[..<range.lowerBound])
                    return URL(fileURLWithPath: basePath).appendingPathComponent(relativePath)
                }
            }
        }

        return currentTarget
    }

    func clearManagedLinkNormalizationState() {
        managedLinkNormalizationItem = nil
        managedLinkNormalizationCurrentTarget = nil
        managedLinkNormalizationRequest = nil
    }

    // MARK: - 权限与运行检查


    /// 检查数据目录关联的应用是否正在运行
    ///
    /// - 应用数据 Tab：检查 `selectedApp` 是否正在运行
    /// - 工具目录 Tab：尝试从目录路径中匹配正在运行的进程（基于 bundle ID 或路径名）
    ///
    /// - Returns: 正在运行的应用显示名称，未运行则返回 nil
    func runningAssociatedAppName(for item: DataDirItem, associatedApp: AppItem? = nil) -> String? {
        let runningApps = NSWorkspace.shared.runningApplications.map {
            AppRunningState.RunningApplication(bundleURL: $0.bundleURL, bundleIdentifier: $0.bundleIdentifier)
        }

        // 已迁移应用的本地路径可能是 Stub，运行进程使用真实外部路径和原始 Bundle ID。
        if let app = associatedApp ?? (selectedTab == .appDirs ? selectedApp : nil) {
            if AppRunningState.isRunning(appURL: app.displayURL, applications: runningApps) {
                AppLogger.shared.logContext(
                    "拒绝操作：关联应用正在运行",
                    details: [("app_name", app.displayName), ("app_path", app.displayURL.path), ("item_name", item.name)],
                    level: "WARN"
                )
                return app.displayName
            }
            return nil
        }

        // 工具目录 Tab：尝试从目录路径或名称推断关联进程
        // 例如 ~/.npm → 检查 node/npm 进程（但通常工具目录不需要强制检查）
        // 当前不做强制阻断，因为工具目录通常不与单个 .app 绑定
        return nil
    }

}
