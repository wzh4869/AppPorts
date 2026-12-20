import SwiftUI
import AppKit

extension ContentView {
    func performRestoreSignature(app: AppItem) {
        if let job = activeJob(for: app) { migrationTasks.openJobDetail(job); return }
        restoreSignature(app: app, originalApplication: nil)
    }

    func restoreSignature(app: AppItem, originalApplication: URL?) {
        guard !isAppRunning(url: app.displayURL) else {
            showError(title: "签名失败".localized, message: AppMoverError.appIsRunning.localizedDescription)
            return
        }
        guard let activityToken = operationState.begin() else { return }
        progressTitle = "恢复原始签名".localized
        progressAppName = app.displayName
        progressCurrent = 1
        progressTotal = 1
        showProgress = true
        let task = Task { @MainActor in
            defer {
                showProgress = false
                operationState.finish(activityToken)
            }
            let signer = CodeSigner()
            do {
                let realURL = try resolveRealAppURL(for: app)
                guard let bundleID = getBundleIdentifier(from: realURL) else {
                    throw CodeSigner.SigningError.restoreFailed("无法读取应用 Bundle Identifier".localized)
                }
                AppLogger.shared.logContext(
                    "用户请求恢复原始签名",
                    details: [("app_name", app.displayName), ("real_path", realURL.path), ("bundle_id", bundleID)]
                )
                guard !isAppRunning(url: realURL) else { throw AppMoverError.appIsRunning }
                let result = try await signer.restoreSignature(appURL: realURL, bundleIdentifier: bundleID, originalApplication: originalApplication)
                if let warning = result.cleanupWarning {
                    showError(title: "应用已恢复，正在完成收尾".localized, message: warning)
                }
                await MainActor.run {
                    scanBothApps()
                }
            } catch CodeSigner.SigningError.noBackupFound {
                offerOriginalApplication(for: app, reason: "没有内置原版备份，请选择同版本官方原件。".localized)
            } catch CodeSigner.SigningError.legacyBackupIncomplete {
                offerOriginalApplication(for: app, reason: CodeSigner.SigningError.legacyBackupIncomplete.localizedDescription)
            } catch CodeSigner.SigningError.applicationChanged {
                offerOriginalApplication(for: app, reason: CodeSigner.SigningError.applicationChanged.localizedDescription)
            } catch CodeSigner.SigningError.snapshotInvalid {
                offerOriginalApplication(for: app, reason: CodeSigner.SigningError.snapshotInvalid.localizedDescription)
            } catch is DecodingError {
                offerOriginalApplication(for: app, reason: CodeSigner.SigningError.snapshotInvalid.localizedDescription)
            } catch {
                await MainActor.run {
                    AppLogger.shared.logOperationFailure(category: "signature_restore",
                        operationID: AppLogger.shared.makeOperationID(prefix: "signature-restore"), error: error,
                        details: [("application_path", app.displayURL.path)])
                    showError(title: "恢复签名失败".localized, message: error.localizedDescription)
                }
            }
        }
        operationState.registerCancellation(for: activityToken) { task.cancel() }
    }

    func offerOriginalApplication(for app: AppItem, reason: String) {
        signatureRestoreSourceRequest = WarningSheetRequest(
            title: "恢复原始签名".localized,
            icon: "arrow.counterclockwise",
            tint: .accentColor,
            intro: reason + "\n\n" + "选择同版本的官方原版 .app 后，AppPorts 会校验并替换当前应用文件。应用数据目录不会被替换；本地启动入口仍指向当前应用位置。".localized,
            onCancel: {},
            actions: [WarningAction("选择原版应用…".localized, style: .preferred) {
                let panel = NSOpenPanel()
                panel.title = "选择同版本的官方原版应用".localized
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.treatsFilePackagesAsDirectories = false
                panel.allowsMultipleSelection = false
                panel.allowedContentTypes = [.applicationBundle]
                panel.begin { response in
                    guard response == .OK, let source = panel.url else { return }
                    restoreSignature(app: app, originalApplication: source)
                }
            }]
        )
    }

    /// 从指定 URL 读取 Bundle Identifier
    nonisolated func getBundleIdentifier(from url: URL) -> String? {
        CodeSigner.bundleIdentifier(at: url)
    }

    /// 解析应用的真实路径（外部真实应用或本地真实应用），而非假壳
    /// 单应用文件夹从 displayURL 解析其内部 .app；找不到目标时终止签名。
    nonisolated func resolveRealAppURL(for app: AppItem) throws -> URL {
        try CodeSigner.resolveAppURL(at: app.displayURL)
    }

    /// Manual signing is independent of every migration action.
    func performResign(target: DataMigrationWorkflow.SigningTarget, allowSandboxed: Bool) async throws {
        let result = try await CodeSigner().sign(
            appURL: target.url,
            bundleIdentifier: getBundleIdentifier(from: target.url),
            allowSandboxed: allowSandboxed,
            expectedFingerprint: target.fingerprint,
            expectedIdentity: target.identity
        )
        if let warning = result.cleanupWarning {
            showError(title: "签名已完成，正在完成收尾".localized, message: warning)
        }
        scanBothApps()
    }

    // MARK: - Monitoring Helpers
    
    func startMonitoringLocal() {
        localMonitor?.stopMonitoring()
        customLocalMonitors.forEach { $0.stopMonitoring() }
        customLocalMonitors.removeAll()

        AppLogger.shared.logContext("启动本地目录监控", details: [("path", localAppsURL.path)])

        let monitor = FolderMonitor(url: localAppsURL)
        monitor.startMonitoring { [self] in
            scheduleMonitorRescan(local: true)
        }
        self.localMonitor = monitor

        // 监控自定义目录
        for path in customLocalScanPaths {
            let url = URL(fileURLWithPath: path)
            let customMonitor = FolderMonitor(url: url)
            customMonitor.startMonitoring { [self] in
                scheduleMonitorRescan(local: true)
            }
            customLocalMonitors.append(customMonitor)
        }
    }

    func startMonitoringExternal(url: URL) {
        externalMonitor?.stopMonitoring()
        externalLibraryMonitor?.stopMonitoring()
        externalLibraryMonitor = nil
        externalMonitor = nil
        guard !isExternalAccessSuppressed(for: url) else {
            AppLogger.shared.logContext("外盘处于弹出退让期，暂不启动外部目录监控", details: [("path", url.path)], level: "DIAG")
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        AppLogger.shared.logContext("启动外部目录监控", details: [("path", url.path)])

        let monitor = FolderMonitor(url: url)
        monitor.startMonitoring { [self] in
            scheduleMonitorRescan(local: false)
        }
        self.externalMonitor = monitor
        let library = AppSearchExclusionService.library(in: url)
        if library != url, FileManager.default.fileExists(atPath: library.path) {
            let libraryMonitor = FolderMonitor(url: library)
            libraryMonitor.startMonitoring { [self] in scheduleMonitorRescan(local: false) }
            externalLibraryMonitor = libraryMonitor
        }
    }

    /// 统一防抖：合并两个 monitor 的扫描请求，避免列表连续跳两下
    func scheduleMonitorRescan(local: Bool) {
        monitorRescanDebouncer.schedule { [self] in
            Task { @MainActor in
                guard self.isVisible else { return }
                if self.isExternalVolumeSuppressedAndMounted(self.externalDriveURL) {
                    return
                }
                AppLogger.shared.logContext("Monitor 防抖触发扫描", details: [("trigger", local ? "local" : "external")], level: "TRACE")
                if let root = self.externalDriveURL { self.startMonitoringExternal(url: root) }
                self.scanBothApps()
            }
        }
    }

    func stopMonitoringExternal() {
        AppLogger.shared.log("停止外部目录监控", level: "TRACE")
        externalMonitor?.stopMonitoring()
        externalLibraryMonitor?.stopMonitoring()
        externalLibraryMonitor = nil
        externalMonitor = nil
    }

    @MainActor
    func isExternalAccessSuppressed(for url: URL?) -> Bool {
        guard let url else { return false }
        if diskEjection.suppressesVolumeAccess(at: url) { return true }
        return unmountingVolumePaths.contains { DiskEjectionController.path(url.path, isWithin: $0) }
    }

    @MainActor
    func isExternalVolumeSuppressedAndMounted(_ url: URL?) -> Bool {
        guard let url, isExternalAccessSuppressed(for: url) else { return false }
        return DiskEjectionController.mountedExternalVolumeRoot(for: url) != nil
    }

    @MainActor
    func yieldExternalVolumeAccess(reason: String) {
        monitorRescanDebouncer.cancel()
        stopMonitoringExternal()
        localAppScanTask?.cancel()
        localAppScanTask = nil
        externalAppScanTask?.cancel()
        externalAppScanTask = nil
        localScanState.cancelInFlight()
        externalScanState.cancelInFlight()
        needsAppRescan = false
        AppLogger.shared.logContext(
            "外盘即将卸载，暂停外部扫描与目录监控",
            details: [("reason", reason), ("path", externalDriveURL?.path)],
            level: "DIAG"
        )
    }

    @MainActor
    func handleWorkspaceWillUnmount(_ notification: Notification) {
        guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
              let external = externalDriveURL else { return }
        let volumePath = DiskEjectionController.standardizedPath(volumeURL.path)
        guard DiskEjectionController.path(external.path, isWithin: volumePath) else { return }
        unmountingVolumePaths.insert(volumePath)
        yieldExternalVolumeAccess(reason: "workspace-will-unmount")
        unmountGraceTask?.cancel()
        unmountGraceTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
            unmountingVolumePaths.remove(volumePath)
            unmountGraceTask = nil
            resumeExternalMonitoringAfterEjectionIfNeeded(triggerScan: false)
        }
    }

    @MainActor
    func resumeExternalMonitoringAfterEjectionIfNeeded(triggerScan: Bool = true) {
        guard isVisible, let root = externalDriveURL,
              !isExternalAccessSuppressed(for: root),
              DiskEjectionController.mountedExternalVolumeRoot(for: root) != nil,
              externalMonitor == nil else { return }
        startMonitoringExternal(url: root)
        if triggerScan { scanBothApps() }
    }

}
