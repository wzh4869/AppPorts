import SwiftUI
import AppKit

extension ContentView {
    func prepareAppTransfers(_ apps: [AppItem], destination: URL, wholeSymlink: Bool = false) {
        func proceed(_ selected: [AppItem], _ accepted: Set<URL>) {
            confirmUpdateProtection(for: selected) { lockExternal in
                confirmUnrecognizedAppReplacements(apps: selected, destination: destination) { choices in
                    for (index, app) in selected.enumerated() {
                        enqueueAppTransfer(app, destination: AppSearchExclusionService.destination(for: app, in: destination),
                            wholeSymlink: wholeSymlink, lockExternal: lockExternal, acceptedRiskBundles: accepted,
                            replacementChoice: choices[app.id], presentDetails: index == 0)
                    }
                    if !wholeSymlink { selectedLocalApps.removeAll() }
                }
            }
        }
        func afterRisk(_ selected: [AppItem], _ accepted: Set<URL>) {
            guard !selected.isEmpty else { return }
            if let notice = Self.moveBackUpdateNoticeRequest(for: selected, service: AppMigrationService(), onChoice: { confirmed in
                DispatchQueue.main.async { proceed(confirmed, accepted) }
            }) {
                appMigrationRiskRequest = notice
            } else {
                proceed(selected, accepted)
            }
        }
        if let request = Self.migrationRiskRequest(for: apps, service: AppMigrationService(), onChoice: { selected, accepted in
            DispatchQueue.main.async { afterRisk(selected, accepted) }
        }) {
            appMigrationRiskRequest = request
        } else {
            afterRisk(apps, [])
        }
    }

    static func migrationRiskRequest(for apps: [AppItem], service: AppMigrationService,
                                     onChoice: @escaping ([AppItem], Set<URL>) -> Void) -> WarningSheetRequest? {
        var restricted: [URL] = []
        var ordinary: [AppItem] = []
        for app in apps {
            let bundles = service.migrationRiskBundles(for: app)
            if bundles.isEmpty { ordinary.append(app) }
            else { restricted.append(contentsOf: bundles) }
        }
        guard !restricted.isEmpty else { return nil }
        let names = restricted.map(\.lastPathComponent).sorted().joined(separator: "\n")
        var actions = [WarningAction("无视风险迁移".localized) { onChoice(apps, Set(restricted)) }]
        if !ordinary.isEmpty {
            actions.append(WarningAction("仅迁移其他应用".localized, style: .preferred, isDefault: true) {
                onChoice(ordinary, [])
            })
        }
        return WarningSheetRequest(title: "应用本体迁移需要确认".localized, tint: .orange,
            intro: String(format: "以下应用默认保留在本机。迁出后，应用或依赖它的工具可能无法正常工作。\n\n%@".localized, names),
            actions: actions)
    }

    static func moveBackUpdateNoticeRequest(for apps: [AppItem], service: AppMigrationService,
                                            onChoice: @escaping ([AppItem]) -> Void) -> WarningSheetRequest? {
        var affected: [AppItem] = []
        var ordinary: [AppItem] = []
        for app in apps {
            if service.moveBackUpdateNoticeBundles(for: app).isEmpty {
                ordinary.append(app)
            } else {
                affected.append(app)
            }
        }
        guard !affected.isEmpty else { return nil }
        let names = affected.map(\.displayName).localizedListJoined
        var actions: [WarningAction] = []
        if !ordinary.isEmpty {
            actions.append(WarningAction("仅迁移其他应用".localized) { onChoice(ordinary) })
        }
        actions.append(WarningAction("继续迁移".localized, style: .preferred, isDefault: true) { onChoice(apps) })
        return WarningSheetRequest(
            title: "需迁回本机才能更新".localized,
            icon: "arrow.triangle.2.circlepath",
            tint: .orange,
            intro: String(
                format: "以下应用迁移到外部存储后，应用内更新会要求先移回“应用程序”文件夹：\n\n%@\n\n迁移后仍可正常启动和使用；后续需要更新时，请先通过 AppPorts 迁回本机完成更新，再重新迁出。".localized,
                names
            ),
            actions: actions
        )
    }

    func performLinkIn() {
        // 获取所有选中且可链接的应用
        let validApps = selectedExternalApps.compactMap { id in
            externalApps.first { $0.id == id }
        }.filter { ($0.status == AppStatus.unlinked || $0.status == AppStatus.external || $0.status == AppStatus.partialLinked) && activeJob(for: $0) == nil }

        guard !validApps.isEmpty else { return }

        confirmUpdateProtection(for: validApps) { lockExternal in
            executeBatchLinkIn(apps: validApps, lockExternal: lockExternal)
        }
    }

    func executeBatchLinkIn(apps: [AppItem], lockExternal: Bool) {
        for (index, app) in apps.enumerated() {
            let destination = localAppsURL.appendingPathComponent(app.path.lastPathComponent)
            MigrationTaskCenter.shared.submit(title: "链接回本地".localized + " · " + app.displayName,
                category: .apps,
                resources: MigrationResources.application(paths: [app.path, app.displayURL, destination], appURL: app.displayURL),
                presentDetails: index == 0, operation: { progress in
                    progress.setDirectory(app.path)
                    try await MigrationExecution.control?.checkpointAsync()
                    let service = AppMigrationService()
                    try await service.linkAppWhenReady(appToLink: app, destinationURL: destination)
                    if lockExternal && service.needsUpdateProtection(app) { service.lockExternalApp(at: app.path) }
                    await MainActor.run { recordCompletedTransfer(.linkedIn(app, localDestination: destination)) }
                    return nil
                }, completion: { scanBothApps() })
        }
        selectedExternalApps.removeAll()
    }
    
    @MainActor
    func requestAppDisposal(_ app: AppItem, fromLocalPane: Bool) {
        let additional = customLocalScanPaths.map { URL(fileURLWithPath: $0) }
        let localURL = localAppsURL
        let currentExternalApps = externalApps
        let cachedExternalApps = externalAppsCacheByPath.values.flatMap { $0 }
        let activeDrive = externalDriveURL
        let registeredDrives = ExternalDriveRegistry.shared.drives.map(\.url)
        let state = AppOperationState.shared
        guard let token = state.begin() else {
            showError(title: "操作失败".localized, message: "其他操作正在进行，请稍后重试。".localized)
            return
        }
        progressTitle = "正在扫描应用与本机残留…".localized
        progressAppName = app.displayName
        progressCurrent = 1
        progressTotal = 1
        showProgress = true

        state.startTask(for: token) {
            defer {
                showProgress = false
                state.finish(token, publishRecordsChange: false)
            }
            var preflightReason: String?
            var resolvedTargetURL: URL?
            var resolvedLibraryForLog: URL?
            do {
                guard isVisible && mainTab == .apps && activeJob(for: app) == nil else {
                    preflightReason = "view_or_job_unavailable"
                    throw ExternalDisposalError.unsafeTarget
                }

                let plan: ExternalAppDisposalPlan
                let resolvedLibrary: URL?

                if fromLocalPane && (app.status == AppStatus.local || app.status == AppStatus.pendingMoveOut) {
                    resolvedLibrary = nil
                    plan = try await Task.detached(priority: .utility) {
                        try await ExternalAppDisposal.prepareLocalWithRemnants(
                            app,
                            localApps: localURL,
                            additionalLocalApps: additional,
                            externalLibraryRoot: activeDrive,
                            externalApps: currentExternalApps
                        )
                    }.value
                } else if app.status == AppStatus.linked {
                    let targetApp: AppItem
                    if fromLocalPane {
                        let knownExternal = currentExternalApps + cachedExternalApps
                        let service = AppMigrationService()
                        if let resolved = try? service.resolveMoveBackTarget(for: app, in: knownExternal),
                           resolved.path.standardizedFileURL.path != app.path.standardizedFileURL.path {
                            targetApp = resolved
                        } else if let externalURL = service.resolveLinkedExternalURL(for: app) {
                            var synthetic = app
                            synthetic.path = externalURL
                            synthetic.name = externalURL.lastPathComponent
                            synthetic.bundleURL = app.usesFolderOperation ? nil : externalURL
                            targetApp = synthetic
                        } else {
                            preflightReason = "unresolved_linked_target"
                            throw ExternalDisposalError.unsafeTarget
                        }
                    } else {
                        targetApp = app
                    }
                    resolvedTargetURL = targetApp.path
                    guard let library = ExternalAppDisposal.resolveOwningLibrary(
                        for: targetApp,
                        activeDrive: activeDrive,
                        registeredDrives: registeredDrives
                    ) else {
                        preflightReason = "no_owning_library"
                        throw ExternalDisposalError.unsafeTarget
                    }
                    resolvedLibraryForLog = library
                    guard !diskEjection.suppressesVolumeAccess(at: library) else {
                        preflightReason = "volume_access_suppressed"
                        throw ExternalDisposalError.unsafeTarget
                    }
                    resolvedLibrary = library
                    plan = try await Task.detached(priority: .utility) {
                        try await ExternalAppDisposal.prepareLinkedWithRemnants(
                            targetApp,
                            library: library,
                            localApps: localURL,
                            additionalLocalApps: additional,
                            externalApps: currentExternalApps
                        )
                    }.value
                } else if !fromLocalPane && app.status == AppStatus.unlinked {
                    guard let library = activeDrive else {
                        preflightReason = "no_active_drive"
                        throw ExternalDisposalError.unsafeTarget
                    }
                    resolvedLibraryForLog = library
                    guard !diskEjection.suppressesVolumeAccess(at: library) else {
                        preflightReason = "volume_access_suppressed"
                        throw ExternalDisposalError.unsafeTarget
                    }
                    resolvedLibrary = library
                    plan = try await Task.detached(priority: .utility) {
                        try await ExternalAppDisposal.prepareWithRemnants(
                            app,
                            library: library,
                            localApps: localURL,
                            additionalLocalApps: additional,
                            externalApps: currentExternalApps
                        )
                    }.value
                } else {
                    preflightReason = "unsupported_status_or_pane"
                    throw ExternalDisposalError.unsafeTarget
                }

                guard !Task.isCancelled, isVisible && mainTab == .apps && activeJob(for: app) == nil else { return }
                if let resolvedLibrary, diskEjection.suppressesVolumeAccess(at: resolvedLibrary) { return }
                let portalIDs = Set(plan.localPortalURLs.map { $0.standardizedFileURL.path })
                externalAppDisposalSession = ExternalAppDisposalSheetSession(
                    plan: plan,
                    perform: { selectedIDs, onProgress in
                        try await self.performExternalAppDisposal(
                            plan: plan,
                            library: resolvedLibrary,
                            expectedAdditional: additional,
                            selectedIDs: selectedIDs,
                            onProgress: onProgress
                        )
                    },
                    onDismiss: {
                        selectedExternalApps.remove(app.id)
                        selectedExternalApps.remove(plan.app.id)
                        selectedLocalApps.remove(app.id)
                        selectedLocalApps.remove(plan.app.id)
                        selectedLocalApps.subtract(portalIDs)
                    }
                )
            } catch {
                var relatedURLs: [(String, URL)] = [("app", app.path)]
                if let resolvedTargetURL { relatedURLs.append(("resolved_target", resolvedTargetURL)) }
                if let resolvedLibraryForLog { relatedURLs.append(("resolved_library", resolvedLibraryForLog)) }
                if let activeDrive { relatedURLs.append(("active_drive", activeDrive)) }
                AppLogger.shared.logError(
                    "应用清理预检失败",
                    error: error,
                    context: [
                        ("status", app.status),
                        ("from_local_pane", fromLocalPane ? "true" : "false"),
                        ("reason", preflightReason)
                    ],
                    relatedURLs: relatedURLs
                )
                showError(title: "操作失败".localized, message: error.localizedDescription)
            }
        }
    }

    @MainActor
    func performExternalAppDisposal(
        plan: ExternalAppDisposalPlan,
        library: URL?,
        expectedAdditional: [URL],
        selectedIDs: Set<String>,
        onProgress: @escaping @MainActor (ExternalAppDisposalProgress) -> Void
    ) async throws -> ExternalAppDisposalReport {
        let state = AppOperationState.shared
        guard let token = state.begin() else {
            throw NSError(
                domain: "AppPorts.ExternalDisposal",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "其他操作正在进行，请稍后重试。".localized]
            )
        }
        let currentExternalApps = externalApps
        defer { state.finish(token, publishRecordsChange: true) }
        if let library, diskEjection.suppressesVolumeAccess(at: library) {
            throw ExternalDisposalError.unsafeTarget
        }
        guard isVisible && mainTab == .apps && activeJob(for: plan.app) == nil
                && customLocalScanPaths.map({ URL(fileURLWithPath: $0) }) == expectedAdditional else {
            throw ExternalDisposalError.unsafeTarget
        }
        let report = try await Task.detached(priority: .userInitiated) {
            try await plan.externalDisposal.execute(
                selectedCandidateIDs: selectedIDs,
                plan: plan,
                additionalLocalApps: expectedAdditional,
                externalApps: currentExternalApps,
                onProgress: { update in
                    Task { @MainActor in
                        onProgress(update)
                    }
                }
            )
        }.value
        AppLogger.shared.logContext("应用清理完成", details: [
            ("path", plan.app.path.path),
            ("trashed_portals", String(report.trashedLocalPortalPaths.count)),
            ("failed_portals", String(report.failedLocalPortals.count)),
            ("trashed_remnants", String(report.trashedRemnantPaths.count)),
            ("failed_remnants", String(report.failedRemnants.count)),
            ("removed_managed_links", String(report.removedManagedLinks)),
            ("cleaned_homebrew_cask", report.cleanedHomebrewCask ? "true" : "false")
        ])
        let portalIDs = Set(plan.localPortalURLs.map { $0.standardizedFileURL.path })
        selectedExternalApps.remove(plan.app.id)
        selectedLocalApps.remove(plan.app.id)
        selectedLocalApps.subtract(portalIDs)
        return report
    }

    func performDeleteLink(app: AppItem) {
        if let job = activeJob(for: app) { migrationTasks.openJobDetail(job); return }
        guard let activityToken = operationState.begin() else { return }
        defer { operationState.finish(activityToken) }
        AppLogger.shared.logContext(
            "用户请求删除本地入口",
            details: [("app_name", app.displayName), ("path", app.path.path), ("status", app.status)]
        )
        do {
            try deleteLink(app: app)
            scanBothApps()
        } catch {
            AppLogger.shared.logError(
                "删除本地入口失败",
                error: error,
                context: [("app_name", app.displayName)],
                relatedURLs: [("path", app.path)]
            )
            showError(title: "错误".localized, message: error.localizedDescription)
        }
    }

    func performRepairDockShortcuts(app: AppItem) {
        guard let activityToken = operationState.begin() else { return }
        progressTitle = "修复 Dock 图标".localized
        progressAppName = app.displayName
        progressCurrent = 1
        progressTotal = 1
        showProgress = true

        operationState.startTask(for: activityToken) { @MainActor in
            defer {
                showProgress = false
                operationState.finish(activityToken)
            }
            do {
                let repair = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try AppMigrationService().repairDockShortcuts(for: app)
                }
                let updatedCount = try await withTaskCancellationHandler(operation: { try await repair.value },
                    onCancel: { repair.cancel() })
                AppLogger.shared.logContext(
                    "用户修复 Dock 固定项完成",
                    details: [("app_name", app.displayName), ("updated_count", String(updatedCount))]
                )
                alertTitle = updatedCount > 0 ? "Dock 图标已修复".localized : "Dock 图标无需修复".localized
                alertMessage = updatedCount > 0
                    ? "已更新现有 Dock 固定项，位置保持不变。Dock 将短暂刷新；从 Dock 打开此应用需要连接外部存储。".localized
                    : "没有需要更新的 Dock 固定项。如果还未固定此应用，请打开应用后选择“在程序坞中保留”。".localized
                showAlert = true
            } catch is CancellationError {
                // The service checks cancellation before changing Dock items.
            } catch {
                AppLogger.shared.logError(
                    "修复 Dock 固定项失败", error: error, errorCode: "APP-DOCK-REPAIR-FAILED",
                    context: [("app_name", app.displayName)], relatedURLs: [("local", app.path)]
                )
                showError(
                    title: "Dock 图标修复失败".localized,
                    message: "无法更新 Dock 固定项。请确认外部存储已连接后重试；也可以移除旧图标，再将运行中的应用保留在程序坞中。".localized
                )
            }
        }
    }

    func localDestinationForMoveBack(app: AppItem) -> URL {
        AppMigrationService().localDestinationForRestore(
            of: app,
            defaultDirectory: localAppsURL,
            additionalDirectories: customLocalScanPaths.map { URL(fileURLWithPath: $0) }
        )
    }

    func performMoveBack(app: AppItem) {
        if let job = activeJob(for: app) { migrationTasks.openJobDetail(job); return }
        // 已链接的应用：传进来的可能是本地入口记录，不是本体。直接用它会变成「入口还原到入口自己」，
        // 入口检查认不出，于是报「本地已存在同名真实文件，无法覆盖」。先换成外部本体记录，
        // 多盘切换或外置盘未扫描完时也直接从入口解析真实外置路径。
        let service = AppMigrationService()
        let knownExternalApps = externalApps + externalAppsCacheByPath.values.flatMap { $0 }
        let target: AppItem
        do {
            target = try service.resolveMoveBackTarget(for: app, in: knownExternalApps)
        } catch {
            showError(title: "错误".localized, message: error.localizedDescription)
            return
        }
        if let job = activeJob(for: target) { migrationTasks.openJobDetail(job); return }
        // 还原读取的是外部副本。如果那块盘本来就存不住 ACL/硬链接/资源叉/权限位，
        // 这份副本在迁出时就已经缺了这些信息，还原补不回来。先说明再动手。
        if degradedRestoreRequest == nil,
           let capabilities = StorageCapabilityProbe.probe(destination: target.path),
           capabilities.mayHoldDegradedBundle {
            pendingDegradedRestoreApps = [target]
            degradedRestoreRequest = makeDegradedRestoreRequest(apps: [target], source: target.path,
                                                                capabilities: capabilities)
            return
        }
        executeMoveBack(app: target)
    }

    func executeMoveBack(app target: AppItem) {
        enqueueAppTransfer(target, destination: localDestinationForMoveBack(app: target), restoring: true)
    }

    /// 批量迁移回本地
    func performBatchMoveBack() {
        // 获取所有选中的外部应用
        let selected = selectedExternalApps.compactMap { id in
            externalApps.first { $0.id == id }
        }
        let validApps = selected.filter { !$0.isRunning && activeJob(for: $0) == nil }
        if validApps.isEmpty {
            if let job = selected.compactMap({ activeJob(for: $0) }).first {
                migrationTasks.openJobDetail(job)
            }
            return
        }
        // 还原读取的是外部副本；外部盘存不住的能力，在迁出时就已丢失。
        // 只要其中任意一个来自降级的卷，先统一说明一次再动手。
        var degradedTarget: (app: AppItem, capabilities: StorageCapabilities)?
        if degradedRestoreRequest == nil {
            for app in validApps {
                if let capabilities = StorageCapabilityProbe.probe(destination: app.path),
                   capabilities.mayHoldDegradedBundle {
                    degradedTarget = (app, capabilities)
                    break
                }
            }
        }
        if let degraded = degradedTarget {
            pendingDegradedRestoreApps = validApps
            degradedRestoreRequest = makeDegradedRestoreRequest(apps: validApps, source: degraded.app.path,
                                                                capabilities: degraded.capabilities)
            return
        }
        executeBatchMoveBack(validApps: validApps)
    }

    func executeBatchMoveBack(validApps: [AppItem]) {
        for (index, app) in validApps.enumerated() {
            enqueueAppTransfer(app, destination: localDestinationForMoveBack(app: app),
                               restoring: true, presentDetails: index == 0)
        }
        selectedExternalApps.removeAll()
    }

    func getMoveBackButtonTitle() -> String {
        let selected = selectedExternalApps.compactMap { id in
            externalApps.first { $0.id == id }
        }
        let validCount = selected.filter { !$0.isRunning && activeJob(for: $0) == nil }.count
        if !selected.isEmpty && validCount == 0 {
            if selected.contains(where: { activeJob(for: $0) != nil }) { return "查看进度".localized }
            if selected.contains(where: { $0.isRunning }) { return "含运行中应用".localized }
        }
        if validCount <= 1 {
            return "迁移回本地".localized
        }
        return "迁移 %lld 个应用".localizedFormat(Int64(validCount))
    }
    
    // MARK: - 独立签名与官方修复

    func performSingleResign(
        app: AppItem,
        approvedTarget: DataMigrationWorkflow.SigningTarget? = nil
    ) {
        if let job = activeJob(for: app) { migrationTasks.openJobDetail(job); return }
        guard !isAppRunning(url: app.displayURL) else {
            showError(title: "签名失败".localized, message: AppMoverError.appIsRunning.localizedDescription)
            return
        }
        guard let activityToken = operationState.begin() else { return }
        progressTitle = approvedTarget == nil ? "正在检查应用…".localized : "重签名此应用".localized
        progressAppName = app.displayName
        progressCurrent = 1
        progressTotal = 1
        showProgress = true
        let task = Task { @MainActor in
            defer {
                showProgress = false
                operationState.finish(activityToken)
            }
            do {
                let target: DataMigrationWorkflow.SigningTarget
                if let approvedTarget {
                    target = approvedTarget
                } else {
                    let inspection = Task.detached(priority: .userInitiated) {
                        try DataMigrationWorkflow.signingTarget(at: app.displayURL)
                    }
                    target = try await withTaskCancellationHandler(operation: { try await inspection.value },
                        onCancel: { inspection.cancel() })
                }
                try Task.checkCancellation()
                guard approvedTarget != nil else {
                    pendingManualResignApp = app
                    pendingManualResignTarget = target
                    manualResignRequest = WarningSheetRequest(
                        title: "手动重签名".localized,
                        intro: manualResignConfirmMessage,
                        onCancel: {
                            pendingManualResignApp = nil
                            pendingManualResignTarget = nil
                        },
                        actions: [WarningAction("重签名".localized, style: .destructive) { confirmManualResign() }]
                    )
                    return
                }
                guard try resolveRealAppURL(for: app) == target.url else {
                    throw CodeSigner.SigningError.applicationChanged
                }
                // The service checks the selected object and content again under
                // its operation lock before it creates or commits a candidate.
                try await performResign(target: target, allowSandboxed: target.isSandboxed)
            } catch is CancellationError {
                // A committed result is returned by the service, not reported as cancellation.
            } catch {
                AppLogger.shared.logOperationFailure(category: "manual_sign",
                    operationID: AppLogger.shared.makeOperationID(prefix: "manual-sign"), error: error,
                    details: [("application_path", app.displayURL.path)], relatedURLs: [("target_app", app.displayURL)])
                showError(title: "签名失败".localized, message: error.localizedDescription)
            }
        }
        operationState.registerCancellation(for: activityToken) { task.cancel() }
    }

}
