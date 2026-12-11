import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension ContentView {
    /// Publish completed operations before scheduling a fresh scan.
    @MainActor
    func recordCompletedTransfer(_ transfer: AppListTransfer) {
        do { try AppPortalMaintenance.recordCompletedTransfer(transfer) }
        catch { AppLogger.shared.logError("保存应用搜索记录失败", error: error) }
        localScanState.invalidate()
        externalScanState.invalidate()
        let changedIDs = transfer.apply(localApps: &localApps, externalApps: &externalApps)
        for id in changedIDs { sizeCache.removeValue(forKey: id) }
        selectedLocalApps.formIntersection(Set(localApps.map(\.id)))
        selectedExternalApps.formIntersection(Set(externalApps.map(\.id)))
        needsAppRescan = true
        scheduleRunningAppsRefresh()
    }

    func enqueueAppTransfer(_ app: AppItem, destination: URL, restoring: Bool = false,
                                    wholeSymlink: Bool = false, lockExternal: Bool = false,
                                    acceptedRiskBundles: Set<URL> = [],
                                    replacementChoice: AppMigrationService.ReplacementChoice? = nil,
                                    presentDetails: Bool = true) {
        let title = (restoring ? "还原应用".localized : "迁移应用".localized) + " · " + app.displayName
        MigrationTaskCenter.shared.submit(title: title, category: .apps,
            resources: MigrationResources.application(paths: [app.path, app.displayURL, destination], appURL: app.displayURL),
            presentDetails: presentDetails, operation: { progress in
                progress.setDirectory(app.path)
                try await MigrationExecution.control?.checkpointAsync()
                if restoring {
                    let result = try await AppMigrationService().moveBack(app: app, localDestinationURL: destination,
                        progressHandler: { progress.update($0) })
                    await MainActor.run {
                        recordCompletedTransfer(.movedBack(app, localDestination: destination,
                            externalSourceRemains: result.externalSourceRemains,
                            retiredLocalURLs: result.retiredLocalPortalURLs))
                    }
                    return result.transferResult.pendingMessage
                }
                if app.isAppStoreApp && AppMigrationService.isMASExternalInstallSupported {
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                }
                let running = await MigrationApplicationState.isRunning(appURL: app.displayURL)
                let service: AppMigrationService
                if wholeSymlink {
                    service = AppMigrationService(portalCreationOverride: { item, external in
                        try FileManager.default.createSymbolicLink(at: item.path, withDestinationURL: external)
                    })
                } else { service = AppMigrationService() }
                let result = try await service.moveAndLink(appToMove: app, destinationURL: destination,
                    isRunning: running, lockExternal: lockExternal, acceptedRiskBundles: acceptedRiskBundles,
                    replacementChoice: replacementChoice,
                    deleteSourceFallback: AppMigrationService.removeItemViaFinder(at:),
                    progressHandler: { progress.update($0) })
                await MainActor.run {
                    recordCompletedTransfer(.movedOut(app, destination: destination,
                        isMASExternal: !wholeSymlink && app.isAppStoreApp && AppMigrationService.isMASExternalInstallSupported))
                }
                return result.pendingMessage
            }, completion: { scanBothApps() })
    }

    func performMoveOutWholeSymlink(_ app: AppItem) {
        if presentAppPortsMigrationNotice(for: [app], onContinue: { _ in }) { return }
        if let job = activeJob(for: app) { migrationTasks.openJobDetail(job); return }
        guard let dest = externalDriveURL else { return }
        prepareAppTransfers([app], destination: dest, wholeSymlink: true)
    }

    func deleteLink(app: AppItem) throws {
        // Capture targets while the entry still exists. Search exclusion outlives deletion.
        do { try AppPortalMaintenance.rememberEntries(at: app.path) }
        catch { AppLogger.shared.logError("保存删除前的应用搜索记录失败", error: error) }
        try AppMigrationService().deleteLink(app: app)
        do { try AppPortalMaintenance.recordDeletion(at: app.path) }
        catch { AppLogger.shared.logError("保存入口删除后的搜索状态失败", error: error) }
    }

    func presentAppPortsMigrationNotice(for apps: [AppItem], onContinue: @escaping ([AppItem]) -> Void) -> Bool {
        guard let notice = Self.appPortsMigrationNotice(for: apps, service: AppMigrationService(), hasDestination: externalDriveURL != nil, onContinue: onContinue) else { return false }
        appMigrationRiskRequest = notice
        return true
    }

    static func appPortsMigrationNotice(for apps: [AppItem], service: AppMigrationService, hasDestination: Bool,
                                        onContinue: @escaping ([AppItem]) -> Void) -> WarningSheetRequest? {
        let others = apps.filter { service.appPortsBundle(in: $0) == nil }
        guard others.count < apps.count else { return nil }
        let actions = others.isEmpty || !hasDestination ? [] : [WarningAction("仅迁移其他应用".localized, style: .preferred, isDefault: true) {
            onContinue(others)
        }]
        return WarningSheetRequest(title: "AppPorts 需要保留在本机".localized, icon: "laptopcomputer", tint: .accentColor,
            intro: UpdateAvailability.appPorts.explanation, cancelTitle: actions.isEmpty ? "好".localized : "取消".localized, actions: actions)
    }

    func performMoveOut() {
        let selected = localMoveSelection
        if presentAppPortsMigrationNotice(for: selected, onContinue: { others in
            DispatchQueue.main.async { performMoveOut(selectedApps: others) }
        }) { return }
        performMoveOut(selectedApps: selected)
    }

    func performMoveOut(selectedApps: [AppItem]) {
        guard let dest = externalDriveURL else { return }
        
        // 读取用户设置（macOS 15.1+ 自动启用）
        let masSupported = AppMigrationService.isMASExternalInstallSupported
        let allowAppStoreMigration = masSupported || UserDefaults.standard.bool(forKey: "allowAppStoreMigration")
        let allowIOSAppMigration = masSupported || UserDefaults.standard.bool(forKey: "allowIOSAppMigration")
        
        // 获取所有选中且可迁移的应用
        let validApps = selectedApps.filter { app in
            // 基本过滤条件
            guard !app.isSystemApp && !app.isRunning && app.status != AppStatus.linked && activeJob(for: app) == nil else { return false }
            
            // 如果启用了迁移 iOS 应用，iOS 应用可以迁移
            if app.isIOSApp {
                return allowIOSAppMigration
            }
            
            // 如果启用了迁移 App Store 应用，App Store 应用可以迁移
            if app.isAppStoreApp {
                return allowAppStoreMigration
            }
            
            // 普通应用始终可以迁移
            return true
        }
        
        // 检查是否有应用被跳过
        let skippedApps = selectedApps.filter { app in
            guard !app.isSystemApp && app.status != AppStatus.linked else { return false }
            
            if app.isIOSApp && !allowIOSAppMigration {
                return true
            }
            if app.isAppStoreApp && !allowAppStoreMigration {
                return true
            }
            return false
        }
        
        let skippedDetails = selectedApps.compactMap { app -> String? in
            guard let reason = migrationSkipReason(
                for: app,
                allowAppStoreMigration: allowAppStoreMigration,
                allowIOSAppMigration: allowIOSAppMigration
            ) else {
                return nil
            }
            return "\(app.displayName)=\(reason)"
        }
        AppLogger.shared.logContext(
            "用户请求迁移应用",
            details: [
                ("selected_count", String(selectedApps.count)),
                ("selected_apps", joinedAppNames(selectedApps)),
                ("valid_count", String(validApps.count)),
                ("valid_apps", joinedAppNames(validApps)),
                ("skipped_count", String(skippedApps.count)),
                ("skipped_details", skippedDetails.isEmpty ? "(none)" : skippedDetails.joined(separator: "; ")),
                ("destination", dest.path),
                ("allow_app_store", allowAppStoreMigration ? "true" : "false"),
                ("allow_ios", allowIOSAppMigration ? "true" : "false")
            ]
        )
        
        if !skippedApps.isEmpty && validApps.isEmpty {
            // 生成提示信息
            var message = ""
            let hasIOSApps = skippedApps.contains { $0.isIOSApp }
            let hasAppStoreApps = skippedApps.contains { $0.isAppStoreApp && !$0.isIOSApp }
            
            if hasIOSApps && hasAppStoreApps {
                message = "选中的应用包含 App Store 应用和 iOS 应用。\n\n如需迁移，请在设置中启用相应选项。".localized
            } else if hasIOSApps {
                message = "iPhone / iPad (iOS) 应用不支持迁移。\n\n如需迁移，请在设置中启用「允许迁移 iOS 应用」选项。".localized
            } else {
                message = "App Store 应用不支持迁移，因为迁移后将无法通过 App Store 更新。\n\n如需强制迁移，请在设置中启用相应选项。".localized
            }
            
            showError(title: "无法迁移".localized, message: message)
            return
        }
        
        guard !validApps.isEmpty else { return }

        // 迁移前统一检查「App 管理」权限与受保护应用（App Store / root 拥有），合并为单个提示避免连弹。
        let needsAppManagement = AppManagementPermission.state() == .denied
        let protectedApps = validApps.filter { protectedMigrationReason(for: $0) != nil }
        if needsAppManagement || !protectedApps.isEmpty {
            pendingProtectedApps = protectedApps
            pendingMigrationAfterWarning = validApps
            protectedAppsRequest = makeProtectedAppsRequest(needsAppManagement: needsAppManagement)
            return
        }

        proceedWithMigration(validApps: validApps, dest: dest)
    }

    /// 校验通过后的迁移收尾：先处理目标存储能力提示，再处理自更新应用确认。
    func proceedWithMigration(
        validApps: [AppItem],
        dest: URL,
        skipStorageLimitationCheck: Bool = false
    ) {
        // 目标盘存不住应用需要的元数据时先说明代价；只提示，不阻断。
        if !skipStorageLimitationCheck,
           storageLimitationRequest == nil,
           let capabilities = StorageCapabilityProbe.probe(destination: dest),
           !capabilities.missing.isEmpty {
            pendingStorageLimitationApps = validApps
            storageLimitationRequest = makeStorageLimitationRequest(capabilities, dest: dest)
            return
        }

        prepareAppTransfers(validApps, destination: dest)
    }

    /// 组装「App Store 应用外部安装」引导弹窗的内容快照。
    func makeMASGuidanceRequest() -> WarningSheetRequest {
        appStoreInstall.makeGuidanceRequest(onOpenAppStore: AppStoreExternalInstallSection.openAppStoreSettings) {
            appStoreInstall.refresh(for: externalDriveURL)
            if appStoreInstall.state == .ready { scanExternalApps() }
            else {
                DispatchQueue.main.async {
                    masGuidanceRequest = makeMASGuidanceRequest()
                }
            }
        }
    }

}
