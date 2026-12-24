import SwiftUI
import AppKit

extension ContentView {
    // MARK: - 签名被替换的应用提醒

    var signatureRepairReminderMessage: String {
        let names = signatureRepairReminderApps.map(\.displayName).localizedListJoined
        let count = Int64(signatureRepairReminderApps.count)
        if !MigrationPreferences.isMacOS27OrLater {
            return "AppPorts 曾用 Ad-hoc 签名替换了 %lld 个应用的开发者签名：\n\n%@\n\n升级到 macOS 27 后它们可能无法打开。建议升级前检查一遍：点这些应用右侧的「修复」按钮。".localizedFormat(count, names)
        }
        return "AppPorts 曾用 Ad-hoc 签名替换了 %lld 个应用的开发者签名：\n\n%@\n\n在 macOS 27 上它们可能无法打开。能正常打开的可以先不处理；打不开的点右侧的「修复」按钮。".localizedFormat(count, names)
    }

    var manualResignConfirmMessage: String {
        pendingManualResignTarget?.confirmationMessage ?? ""
    }

    func confirmManualResign() {
        let app = pendingManualResignApp
        let approvedTarget = pendingManualResignTarget
        pendingManualResignApp = nil
        pendingManualResignTarget = nil
        guard let app, let approvedTarget else { return }
        DispatchQueue.main.async {
            self.performSingleResign(app: app, approvedTarget: approvedTarget)
        }
    }

    func signatureRepairSheet(for app: AppItem) -> some View {
        SignatureRepairSheet(
            app: localApps.first(where: { $0.id == app.id })
                ?? externalApps.first(where: { $0.id == app.id })
                ?? externalAppsCacheByPath.values.lazy.flatMap({ $0 }).first(where: { $0.id == app.id })
                ?? app,
            onRestoreSignature: { target in
                DispatchQueue.main.async { performRestoreSignature(app: target) }
            },
            onMoveBack: { target in
                DispatchQueue.main.async { performMoveBack(app: target) }
            },
            onOpenDataDirs: { target in
                selectedDataDirsApp = target
                selectedDataDirsTab = .appDirs
                mainTab = .dataDirs
            },
            onDismiss: { signatureRepairApp = nil },
            onChooseOfficialOriginal: { target in
                DispatchQueue.main.async {
                    offerOriginalApplication(for: target, reason: "选择同版本的官方原版应用".localized)
                }
            }
        )
    }

    /// 启动时的独立检查：不等首次完整扫描，直接查「签名已被替换」的应用并提醒。
    @MainActor
    func checkSignatureReplacedAppsOnLaunch() {
        guard !hasShownSignatureRepairReminder else { return }
        let roots = [localAppsURL] + customLocalScanPaths.map { URL(fileURLWithPath: $0) }
        Task.detached(priority: .userInitiated) {
            let scanner = AppScanner()
            let replaced = await scanner.signatureReplacedApps(searchRoots: roots)
            await MainActor.run {
                self.presentSignatureRepairReminderIfNeeded(apps: replaced)
            }
        }
    }

    /// 提醒一次；「以后再说」按当前应用集合记住，集合变化才再提醒。
    /// 本会话已提醒过就不再弹（含扫描完成时的兜底路径）。
    @MainActor
    func presentSignatureRepairReminderIfNeeded(apps: [SignatureReplacedApp]) {
        guard !hasShownSignatureRepairReminder, !operationState.isBusy else { return }
        guard !apps.isEmpty else { return }
        let keys = Set(apps.map(\.dismissalKey))
        if keys.isSubset(of: MigrationPreferences.dismissedSignatureRepairApps) { return }
        hasShownSignatureRepairReminder = true
        signatureRepairReminderApps = apps
        AppLogger.shared.logContext(
            "提醒用户处理签名已被替换的应用",
            details: [("count", String(apps.count)), ("apps", apps.map(\.displayName).joined(separator: ", "))],
            level: "WARN"
        )
        signatureRepairReminderRequest = WarningSheetRequest(
            title: "检测到签名已被替换的应用".localized,
            icon: "exclamationmark.shield.fill",
            tint: .red,
            intro: signatureRepairReminderMessage,
            cancelTitle: "以后再说".localized,
            onCancel: { dismissSignatureRepairReminder() },
            actions: [
                WarningAction("查看".localized, style: .preferred) {
                    localAppFilter = .signatureReplaced
                    mainTab = .apps
                }
            ]
        )
    }

    func dismissSignatureRepairReminder() {
        var dismissed = MigrationPreferences.dismissedSignatureRepairApps
        for app in signatureRepairReminderApps {
            dismissed.insert(app.dismissalKey)
        }
        MigrationPreferences.dismissedSignatureRepairApps = dismissed
    }

    // MARK: - 容器卷自动挂载

    /// 插拔后目录监控的旧描述符不能复用；同时刷新外部列表和本地入口状态。
    @MainActor
    func startObservingVolumeMounts() {
        stopObservingVolumeMounts()
        let observer = AppLibraryVolumeObserver(center: NSWorkspace.shared.notificationCenter)
        observer.start { isMount in
            guard self.isVisible else { return }
            if let root = self.externalDriveURL {
                let mountedRoot = DiskEjectionController.mountedExternalVolumeRoot(for: root)
                if mountedRoot == nil {
                    self.unmountingVolumePaths.removeAll()
                    self.unmountGraceTask?.cancel()
                    self.unmountGraceTask = nil
                } else if isMount {
                    self.unmountingVolumePaths.removeAll()
                    self.unmountGraceTask?.cancel()
                    self.unmountGraceTask = nil
                }
            }
            if isMount {
                self.remountContainerVolumes(trigger: "volume-mounted")
            } else {
                self.pruneOfflineUnmigratedExternalDrives()
            }
            if self.isExternalVolumeSuppressedAndMounted(self.externalDriveURL) {
                return
            }
            // Reuse the scan debounce so sibling APFS volume events coalesce.
            // Its callback rebuilds monitoring at the current mount and scans both panes.
            self.scheduleMonitorRescan(local: false)
        }
        libraryVolumeObserver = observer
    }

    @MainActor
    func stopObservingVolumeMounts() {
        libraryVolumeObserver?.stop()
        libraryVolumeObserver = nil
    }

    @MainActor
    func remountContainerVolumes(trigger: String) {
        // 前台操作已经执行过自己的收尾；失败后交由定时检查或用户手动重试。
        guard trigger != "operation-finished",
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              !operationState.isBusy else { return }
        Task {
            _ = await OperationMaintenance.shared.run(
                minimumInterval: trigger == "retry" ? 60 : 0,
                ignoresAppTransferBackoff: trigger == "overview-recheck"
            )
        }
    }
}

/// 统一防抖器：合并 FolderMonitor 的扫描请求，避免列表连续跳动
final class RescanDebouncer {
    var work: DispatchWorkItem?
    let queue = DispatchQueue(label: "com.shimoko.AppPorts.rescanDebounce")

    func cancel() {
        queue.async { self.work?.cancel(); self.work = nil }
    }

    func schedule(action: @escaping () -> Void) {
        queue.async {
            self.work?.cancel()
            let item = DispatchWorkItem { action() }
            self.work = item
            self.queue.asyncAfter(deadline: .now() + 1.0, execute: item)
        }
    }
}
