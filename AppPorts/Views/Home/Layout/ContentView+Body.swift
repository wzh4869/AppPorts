import SwiftUI
import AppKit

extension ContentView {
    @ViewBuilder
    var body: some View {
        let updateContext = updateRecommendationContext
        mainContent
        .background(PortableAssetObserver())
        .background(DetachedCacheObserver())
        .modifier(ExternalTransferSheetHost(onMoved: applyExternalDriveSelection))
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 930, minHeight: 620)
        .onAppear {
            // A unit-test host must not scan apps, refresh agents, or observe real volumes.
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            if isVisible {
                consumePendingFinderMigration()
                return
            }
            permissionReadiness.refresh()
            if !hasEvaluatedLegacyPermissionReset {
                hasEvaluatedLegacyPermissionReset = true
                Task {
                    if let prompt = await LegacyPermissionResetter.shared.evaluateAndResetOnLaunchIfNeeded() {
                        await MainActor.run {
                            permissionReadiness.refresh()
                            legacyPermissionResetRequest = makeLegacyPermissionResetRequest(for: prompt)
                        }
                    }
                }
            }
            isVisible = true
            if !hasRestoredSizeCache {
                let snapshot = AppSizeCacheStore.shared.load()
                sizeCache = snapshot.entries
                hasRestoredSizeCache = true
            }
            let previousDrive = externalDriveURL
            // Restore persistence
            if let savedPath = UserDefaults.standard.string(forKey: "ExternalDrivePath") {
                let url = URL(fileURLWithPath: savedPath)
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: savedPath, isDirectory: &isDir), isDir.boolValue {
                    self.externalDriveURL = url
                    AppLogger.shared.logContext(
                        "恢复已保存的外部路径",
                        details: [("path", savedPath), ("is_directory", isDir.boolValue ? "true" : "false")]
                    )
                    AppLogger.shared.logExternalDriveInfo(at: url)
                    Task.detached(priority: .utility) {
                        ExternalDirectoryReadmeService.ensureReadmesForExistingDirectories(in: url)
                    }
                } else {
                    AppLogger.shared.logContext(
                        "已保存的外部路径无效，忽略",
                        details: [("path", savedPath)],
                        level: "WARN"
                    )
                }
            }
            
            AppLogger.shared.log("主界面已出现，开始初始化扫描与监控")
            ExternalDriveRegistry.shared.seedFromExistingState(
                currentURL: externalDriveURL,
                store: .shared,
                customDirConfigs: CustomDirConfigStore.shared.configs,
                legacyImageRecord: AppLibraryImageController.shared.record
            )
            pruneOfflineUnmigratedExternalDrives()
            if externalDriveURL == nil {
                let fallback = ExternalDriveRegistry.shared.onlineDrives {
                    diskEjection.suppressesVolumeAccess(at: $0)
                }.first ?? ExternalDriveRegistry.shared.drives.first
                if let fallback {
                    externalDriveURL = fallback.url
                }
            }
            refreshMASGuidance()
            if let pendingOffline = PendingOfflineDriveFocusStore.shared.consume() {
                focusOverview(for: pendingOffline)
            }
            // Restoring a different drive already schedules the initial scan in onChange.
            if previousDrive == externalDriveURL {
                scanBothApps()
            } else {
                prepareAppListSources(local: true, external: true)
            }
            consumePendingFinderMigration()

            // 「签名已被替换」提醒只需要签名备份目录和每个应用的签名状态，
            // 不依赖体积扫描，所以单独查一次：首次完整扫描可能要十几分钟，不能把提醒压在它后面。
            checkSignatureReplacedAppsOnLaunch()

            // Start local monitoring
            startMonitoringLocal()

            // 重新挂载在线的容器卷（挂载迁移），插盘时同样触发
            remountContainerVolumes(trigger: "launch")
            startObservingVolumeMounts()
            
            // Check for updates
            Task {
                if let update = await UpdateChecker.shared.checkForUpdates() {
                    AppLogger.shared.logContext(
                        "检测到新版本",
                        details: [
                            ("version", update.version),
                            ("source", update.source.rawValue),
                            ("github_url", update.githubURL?.absoluteString),
                            ("china_download_url", update.chinaDownloadURL.absoluteString)
                        ]
                    )
                    await MainActor.run {
                        self.availableUpdate = update
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            permissionReadiness.refresh()
            refreshMASGuidance()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .appPortsOpenAppsTab)
                .receive(on: RunLoop.main)
        ) { _ in
            mainTab = .apps
            scanBothApps()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .appPortsOpenOverviewForDrive)
                .receive(on: RunLoop.main)
        ) { _ in
            mainTab = .overview
            if let pendingOffline = PendingOfflineDriveFocusStore.shared.consume() {
                focusOverview(for: pendingOffline)
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .appPortsIncomingFinderMigration)
                .receive(on: RunLoop.main)
        ) { _ in
            consumePendingFinderMigration()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .receive(on: RunLoop.main)
        ) { _ in
            let latest = UserDefaults.standard.stringArray(forKey: "customLocalScanPaths") ?? []
            guard isVisible, latest != customLocalScanPaths else { return }
            customLocalScanPaths = latest
            startMonitoringLocal()
            scanBothApps()
        }
        .onDisappear {
            monitorRescanDebouncer.cancel()
            isVisible = false
            runningStateRefreshTask?.cancel()
            runningStateRefreshTask = nil
            localAppScanTask?.cancel()
            localAppScanTask = nil
            externalAppScanTask?.cancel()
            externalAppScanTask = nil
            unmountGraceTask?.cancel()
            unmountGraceTask = nil
            unmountingVolumePaths.removeAll()
            localScanState.invalidate()
            externalScanState.invalidate()
            localMonitor?.stopMonitoring()
            customLocalMonitors.forEach { $0.stopMonitoring() }
            stopMonitoringExternal()
            stopObservingVolumeMounts()
        }
        .onReceive(
            NSWorkspace.shared.publisher(for: \.runningApplications)
                .receive(on: RunLoop.main)
        ) { _ in
            scheduleRunningAppsRefresh()
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
                .receive(on: RunLoop.main)
        ) { _ in
            scheduleRunningAppsRefresh()
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
                .receive(on: RunLoop.main)
        ) { _ in
            scheduleRunningAppsRefresh()
            remountContainerVolumes(trigger: "application-exited")
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { break }
                remountContainerVolumes(trigger: "retry")
            }
        }
        .onChange(of: migrationTasks.showsList) { showsList in
            if showsList {
                mainTab = .tasks
                migrationTasks.showsList = false
            }
        }
        .onChange(of: migrationTasks.recoveryJobID) { id in
            guard let id, let job = migrationTasks.jobs.first(where: { $0.id == id }) else { return }
            migrationTasks.detailID = nil
            migrationTasks.showsList = false
            migrationTasks.recoveryJobID = nil
            switch job.category {
            case .apps: mainTab = .apps
            case .appData: selectedDataDirsTab = .appDirs; mainTab = .dataDirs
            case .tools: selectedDataDirsTab = .toolDirs; mainTab = .dataDirs
            case .directories: mainTab = .customDirs
            }
            Task { @MainActor in
                await Task.yield()
                job.recoveryAction?()
            }
        }
        .onChange(of: updateContext) { context in
            // 守护可能在目录发现结束后才就绪，缓存应反映此时用户看到的徽章。
            guard isVisible else { return }
            if !localApps.isEmpty, let source = localScanState.source {
                AppListCacheStore.shared.save(localApps, pane: .local, source: source, context: context)
            }
            if !externalApps.isEmpty, let source = externalScanState.source {
                AppListCacheStore.shared.save(externalApps, pane: .external, source: source, context: context)
            }
        }
        .onChange(of: diskEjection.yieldRevision) { _ in
            guard isExternalAccessSuppressed(for: externalDriveURL) else { return }
            yieldExternalVolumeAccess(reason: "disk-ejection")
        }
        .onChange(of: diskEjection.pauses) { _ in
            resumeExternalMonitoringAfterEjectionIfNeeded()
        }
        .onChange(of: diskEjection.imagePauses) { _ in
            resumeExternalMonitoringAfterEjectionIfNeeded()
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)
                .receive(on: RunLoop.main)
        ) { notification in
            handleWorkspaceWillUnmount(notification)
        }
        .onChange(of: operationState.recordsRevision) { _ in
            externalAppsCacheByPath.removeAll()
            AppLibraryAgentSync.shared.selectionDidChange()
            guard isVisible else { return }
            scanBothApps()
        }
        .onChange(of: mainTab) { newTab in
            if (newTab == .apps || newTab == .dataDirs),
               (needsAppRescan || localApps.isEmpty),
               !operationState.isBusy,
               !isExternalVolumeSuppressedAndMounted(externalDriveURL) {
                scanLocalApps()
                needsAppRescan = false
            }
        }
        .onChange(of: appConnectionFilter) { _ in
            pruneHiddenAppSelections()
        }
        .onChange(of: searchText) { _ in
            pruneHiddenAppSelections()
        }
        .onChange(of: localAppFilter) { _ in
            pruneHiddenAppSelections()
        }
        .onChange(of: operationState.isBusy) { isBusy in
            if isBusy {
                operationTab = mainTab
                operationDataTab = mainTab == .dataDirs ? selectedDataDirsTab : nil
            } else {
                operationTab = nil
                operationDataTab = nil
            }
            // 补上操作期间延后的监控刷新，也初始化操作期间新打开的窗口。
            if !isBusy,
               !isExternalVolumeSuppressedAndMounted(externalDriveURL),
               needsAppRescan || localScanState.request == nil || externalScanState.request == nil {
                scanBothApps()
            }
        }
        .onChange(of: externalDriveURL) { newValue in
            AppLogger.shared.logContext(
                "外部路径变更",
                details: [
                    ("old_path", previousExternalDriveURL?.path),
                    ("new_path", newValue?.path)
                ]
            )
            previousExternalDriveURL = newValue
            // Persistence (register without synchronous disk probe; fill missing metadata off-main)
            if let url = newValue {
                UserDefaults.standard.set(url.path, forKey: "ExternalDrivePath")
                ExternalDriveRegistry.shared.register(url: url, probeVolume: false)
                ExternalDriveRegistry.shared.probeMissingMetadataInBackground(
                    for: url,
                    suppressed: diskEjection.suppressesVolumeAccess(at: url)
                )
                startMonitoringExternal(url: url)
            } else {
                UserDefaults.standard.removeObject(forKey: "ExternalDrivePath")
                stopMonitoringExternal()
            }
            AppLibraryAgentSync.shared.selectionDidChange()
            if mainTab == .apps || mainTab == .dataDirs {
                scanBothApps()
            } else {
                localAppScanTask?.cancel()
                localAppScanTask = nil
                localScanState.cancelInFlight()
                scanExternalApps()
                needsAppRescan = true
            }

            refreshMASGuidance()
        }
        
        .alert(Text(verbatim: alertTitle), isPresented: $showAlert) {
            Button("好的".localized, role: .cancel) { }
        } message: {
            Text(verbatim: alertMessage)
        }
        .warningSheet($signatureRepairReminderRequest)
        .warningSheet($signatureRestoreSourceRequest)
        .warningSheet($manualResignRequest)
        .sheet(item: $signatureRepairApp) { app in
            signatureRepairSheet(for: app)
        }
        .modifier(AppUpdatePresentation(update: $availableUpdate))
        // 受保护应用（App Store / root）迁移预警
        .warningSheet($protectedAppsRequest)
        .warningSheet($appMigrationRiskRequest)
        .sheet(item: $externalAppDisposalSession) { session in
            ExternalAppDisposalSheet(
                plan: session.plan,
                onCancel: { externalAppDisposalSession = nil },
                perform: session.perform,
                onDismissAfterCompletion: {
                    externalAppDisposalSession = nil
                    session.onDismiss()
                }
            )
        }
        // 目标存储无法保存部分应用信息
        .warningSheet($storageLimitationRequest)
        // 要还原的外部副本可能已经降级
        .warningSheet($degradedRestoreRequest)
        // 自更新应用迁移确认弹窗
        .sheet(item: $updateProtectionSelection) { selection in
            UpdateProtectionDialog(selection: selection) { updateProtectionSelection = nil }
        }
        // 多盘同时在线时的应用迁移目标盘选择弹窗
        .sheet(item: $appTargetDrivePickerRequest) { request in
            MigrationTargetDrivePickerSheet(
                title: request.title,
                subtitle: request.subtitle,
                activeDriveURL: externalDriveURL,
                requireNonEncryptedForVolume: false,
                confirmTitle: "下一步 · 检查并迁移".localized,
                onCancel: { appTargetDrivePickerRequest = nil },
                onConfirm: { chosen in
                    appTargetDrivePickerRequest = nil
                    applyExternalDriveSelection(chosen.url)
                    DispatchQueue.main.async {
                        if request.wholeSymlink, let first = request.apps.first {
                            prepareAppTransfers([first], destination: chosen.url, wholeSymlink: true)
                        } else {
                            performMoveOut(selectedApps: request.apps, destinationOverride: chosen.url)
                        }
                    }
                }
            )
        }
        .warningSheet($appReplacementRequest)
        // App Store 外部安装引导弹窗
        .warningSheet($masGuidanceRequest)
        // 证书更新后旧权限记录清理与重新授权引导弹窗
        .warningSheet($legacyPermissionResetRequest)
        .sheet(isPresented: $showLegacyReadinessSheet) {
            ReadinessCheckSheet()
        }
        // App Store 设置页面
        .sheet(isPresented: $showSearchExclusion) {
            AppSearchExclusionView(load: loadExternalAppSearchStatus, process: excludeExternalAppsFromSearch)
        }
        .overlay {
            if let job = migrationTasks.detail {
                ZStack {
                    Color.black.opacity(0.25)
                        .ignoresSafeArea()
                        .onTapGesture {
                            migrationTasks.detailID = nil
                        }
                    MigrationTaskDetail(job: job)
                }
                .zIndex(10)
            }
        }
        // 进度覆盖层
        .overlay {
            if showProgress {
                ZStack {
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()

                    ProgressOverlay(
                        title: progressTitle,
                        current: progressCurrent,
                        total: progressTotal,
                        appName: progressAppName,
                        copiedBytes: 0,
                        totalBytes: 0,
                        currentFile: ""
                    )
                }
            }
        }
        .environment(\.updateRecommendation, updateContext)
    }

    var updateRecommendationContext: UpdateRecommendationContext {
        UpdateRecommendationContext(enabled: guardianEnabled, ready: guardianSync.guardianReady, store: appStoreInstall)
    }
    
}
