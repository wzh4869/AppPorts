import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension ContentView {
    @discardableResult
    func openPanelForExternalDrive() -> URL? {
        let openPanel = NSOpenPanel()
        openPanel.prompt = "选择文件夹".localized
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        AppLogger.shared.log("打开外部路径选择面板")
        if openPanel.runModal() == .OK, let url = openPanel.urls.first {
            applyExternalDriveSelection(url)
            return url
        } else {
            AppLogger.shared.log("用户取消选择外部路径", level: "TRACE")
            return nil
        }
    }

    func applyExternalDriveSelection(_ url: URL) {
        self.externalDriveURL = url
        AppLogger.shared.logContext("用户选择外部路径", details: [("path", url.path)])
        // 记录外接硬盘信息
        AppLogger.shared.logExternalDriveInfo(at: url)
        Task.detached(priority: .utility) {
            ExternalDirectoryReadmeService.ensureReadmesForExistingDirectories(in: url)
        }
    }

    func focusOverview(for record: OfflineLaunchRecord) {
        mainTab = .overview
        let drives = ExternalDriveRegistry.shared.drives
        let matched: RegisteredExternalDrive? = {
            if let uuid = record.volumeUUID?.trimmingCharacters(in: .whitespacesAndNewlines), !uuid.isEmpty,
               let byUUID = drives.first(where: { $0.volumeUUID?.caseInsensitiveCompare(uuid) == .orderedSame }) {
                return byUUID
            }
            let targetDrive = record.driveName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !targetDrive.isEmpty,
               let byName = drives.first(where: {
                   $0.displayName.caseInsensitiveCompare(targetDrive) == .orderedSame
                       || $0.url.lastPathComponent.caseInsensitiveCompare(targetDrive) == .orderedSame
               }) {
                return byName
            }
            return nil
        }()
        if let matched, matched.url.standardizedFileURL.path != externalDriveURL?.standardizedFileURL.path {
            applyExternalDriveSelection(matched.url)
        }
    }

    func removeRegisteredExternalDrive(_ drive: RegisteredExternalDrive) {
        let wasActive = externalDriveURL.map { DiskEjectionController.standardizedPath($0.path) == drive.path } ?? false
        ExternalDriveRegistry.shared.remove(id: drive.id)
        AppLogger.shared.logContext(
            "用户从多盘列表移除外置存储记录",
            details: [
                ("path", drive.path),
                ("was_active", wasActive ? "true" : "false")
            ]
        )
        if wasActive {
            let next = ExternalDriveRegistry.shared.drives.first
            externalDriveURL = next?.url
        }
        Task { @MainActor in
            await AppLibraryImageController.shared.removeStaleRecord(matching: drive)
        }
    }

    @MainActor
    func pruneOfflineUnmigratedExternalDrives() {
        let linkedAppTargetPaths: [String] =
            localApps
                .filter { $0.status == AppStatus.linked }
                .compactMap { ($0.bundleURL ?? $0.displayURL).standardizedFileURL.path }
            + externalApps
                .filter { $0.status == AppStatus.linked || $0.status == AppStatus.partialLinked }
                .map { $0.displayURL.standardizedFileURL.path }

        let pruned = ExternalDriveRegistry.shared.pruneOfflineUnmigratedDrives(
            store: .shared,
            customDirConfigs: CustomDirConfigStore.shared.configs,
            legacyImageRecord: AppLibraryImageController.shared.record,
            linkedAppTargetPaths: linkedAppTargetPaths
        )
        if !pruned.isEmpty {
            diskEjection.clearPauses(for: pruned)
            AppLogger.shared.logContext(
                "自动移除未迁移任何内容的离线临时盘",
                details: [("paths", pruned.map(\.path).joined(separator: ", "))]
            )

            let prunedIDs = Set(pruned.map(\.id))
            let prunedPaths = Set(pruned.map(\.path))
            let activeMatchesPruned: Bool = {
                guard let active = externalDriveURL else { return true }
                let standardized = DiskEjectionController.standardizedPath(active.path)
                if prunedPaths.contains(standardized) { return true }
                if let matched = ExternalDriveRegistry.shared.drive(matching: active) {
                    return prunedIDs.contains(matched.id)
                }
                return false
            }()

            if activeMatchesPruned {
                let fallback = ExternalDriveRegistry.shared.onlineDrives {
                    diskEjection.suppressesVolumeAccess(at: $0)
                }.first ?? ExternalDriveRegistry.shared.drives.first
                externalDriveURL = fallback?.url
            }
        }
        diskEjection.clearStaleOfflinePauses(
            registeredDrives: ExternalDriveRegistry.shared.drives,
            store: .shared,
            customDirConfigs: CustomDirConfigStore.shared.configs,
            legacyImageRecord: AppLibraryImageController.shared.record
        )
    }

    // MARK: - 自定义本地扫描目录

    var localAppsSubtitle: String {
        let base = "/Applications"
        if customLocalScanPaths.isEmpty {
            return base
        }
        return base + " + " + "%lld 个目录".localizedFormat(Int64(customLocalScanPaths.count))
    }

    var localScanSourcesMenu: some View {
        Menu {
            Text(verbatim: "/Applications")
                .foregroundColor(.secondary)

            Divider()

            ForEach(customLocalScanPaths, id: \.self) { path in
                Button(role: .destructive) {
                    removeCustomLocalScanPath(path)
                } label: {
                    Label((path as NSString).lastPathComponent, systemImage: "xmark.circle")
                }
                .help(path)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 12, weight: .medium))
                Text("\(customLocalScanPaths.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
            }
            .foregroundColor(.secondary)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Color.primary.opacity(0.045))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(localAppsSubtitle)
    }

    func addCustomLocalScanPath() {
        let panel = NSOpenPanel()
        panel.prompt = "选择文件夹".localized
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "选择要额外扫描的应用目录".localized
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.path
        customLocalScanPaths = UserDefaults.standard.stringArray(forKey: "customLocalScanPaths") ?? []
        guard !customLocalScanPaths.contains(path) else { return }
        customLocalScanPaths.append(path)
        UserDefaults.standard.set(customLocalScanPaths, forKey: "customLocalScanPaths")
        startMonitoringLocal()
        scanBothApps()
    }

    func removeCustomLocalScanPath(_ path: String) {
        customLocalScanPaths = UserDefaults.standard.stringArray(forKey: "customLocalScanPaths") ?? []
        customLocalScanPaths.removeAll { $0 == path }
        UserDefaults.standard.set(customLocalScanPaths, forKey: "customLocalScanPaths")
        startMonitoringLocal()
        scanBothApps()
    }

    func showError(title: String, message: String) {
        AppLogger.shared.logContext(
            "向用户展示错误",
            details: [("title", title), ("message", message)],
            level: "ERROR"
        )
        self.alertTitle = title
        self.alertMessage = message
        self.showAlert = true
    }
    
    func isAppRunning(url: URL) -> Bool {
        AppRunningState.isRunning(
            appURL: url,
            applications: getRunningApplications()
        )
    }

    /// Recompute `isRunning` in place without resetting concurrent size calculations
    /// and without being blocked by an active/paused migration operation.
    @MainActor
    func scheduleRunningAppsRefresh() {
        guard isVisible, !(localApps.isEmpty && externalApps.isEmpty) else { return }
        runningStateGeneration &+= 1
        let generation = runningStateGeneration
        runningStateRefreshTask?.cancel()
        let localSnapshot = localApps
        let externalSnapshot = externalApps
        let runningSnapshot = getRunningApplications()
        runningStateRefreshTask = Task.detached(priority: .userInitiated) {
            let updatedLocal = AppRunningState.applyingRunningState(to: localSnapshot, applications: runningSnapshot)
            guard !Task.isCancelled else { return }
            let updatedExternal = AppRunningState.applyingRunningState(to: externalSnapshot, applications: runningSnapshot)
            guard !Task.isCancelled else { return }
            let localMap = Dictionary(updatedLocal.map { ($0.id, $0.isRunning) }, uniquingKeysWith: { $0 || $1 })
            let externalMap = Dictionary(updatedExternal.map { ($0.id, $0.isRunning) }, uniquingKeysWith: { $0 || $1 })
            await MainActor.run {
                guard self.isVisible, self.runningStateGeneration == generation else { return }
                for index in self.localApps.indices {
                    if let running = localMap[self.localApps[index].id], self.localApps[index].isRunning != running {
                        self.localApps[index].isRunning = running
                    }
                }
                for index in self.externalApps.indices {
                    if let running = externalMap[self.externalApps[index].id], self.externalApps[index].isRunning != running {
                        self.externalApps[index].isRunning = running
                    }
                }
            }
        }
    }

    /// Fresh discovery for the board must not depend on the main pane's scan finishing.
    /// AppScanner and entries(at:) only read; portal maintenance is intentionally absent.
    func searchExclusionSnapshot(root: URL, localDirectories: [URL]) async
        -> (apps: [AppItem], entries: [AppPortalMaintenance.Entry]) {
        let scanner = AppScanner()
        var apps: [AppItem] = []
        var entries: [AppPortalMaintenance.Entry] = []
        for directory in localDirectories {
            apps = mergeExternalApps(apps, with: await scanner.scanExternalApps(
                at: root, localAppsDir: directory, grouping: .filePath
            ))
            let children = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                         options: .skipsHiddenFiles)) ?? []
            entries += children.flatMap { AppPortalMaintenance.entries(at: $0) }
        }
        return (apps, entries)
    }

    @MainActor
    func loadExternalAppSearchStatus() async -> AppSearchExclusionReport {
        guard let root = externalDriveURL else { return AppSearchExclusionReport() }
        let directories = [localAppsURL] + customLocalScanPaths.map { URL(fileURLWithPath: $0) }
        return await Task.detached(priority: .userInitiated) {
            let snapshot = await searchExclusionSnapshot(root: root, localDirectories: directories)
            return AppSearchExclusionService.inspect(apps: snapshot.apps, externalRoot: root, localEntries: snapshot.entries)
        }.value
    }

    @MainActor
    func excludeExternalAppsFromSearch() async -> AppSearchExclusionReport {
        guard let root = externalDriveURL, let token = operationState.begin() else {
            return AppSearchExclusionReport(operationError: "正在执行其他应用操作，请稍后重试。".localized)
        }
        localScanState.invalidate()
        externalScanState.invalidate()
        defer {
            operationState.finish(token)
            startMonitoringExternal(url: root)
            scanBothApps()
        }
        let directories = [localAppsURL] + customLocalScanPaths.map { URL(fileURLWithPath: $0) }
        let task = Task.detached(priority: .userInitiated) {
            let snapshot = await searchExclusionSnapshot(root: root, localDirectories: directories)
            let current = AppSearchExclusionService.inspect(apps: snapshot.apps, externalRoot: root, localEntries: snapshot.entries)
            if current.operationError != nil { return current }
            var report = AppSearchExclusionReport()
            for app in snapshot.apps {
                if Task.isCancelled {
                    report.operationError = "操作已停止，可从当前记录继续。".localized
                    break
                }
                if let observed = current.entries.first(where: { $0.id == app.id }),
                   observed.outcome != .pending && observed.outcome != .dockWarning {
                    report.entries.append(observed)
                    continue
                }
                do {
                    let localURLs = snapshot.entries.filter { $0.externalURL.path == app.path.standardizedFileURL.path }.map(\.localURL)
                    let result = try await AppMigrationService().excludeFromSearch(
                        app: app, externalRoot: root, localEntries: localURLs)
                    let message = result.dockSynchronized
                        ? "应用存储位置已排除索引。".localized
                        : "应用存储位置已排除索引，Dock 快捷方式同步失败。".localized
                    report.entries.append(.init(id: app.id, name: app.displayName, iconURL: result.destination,
                        outcome: result.dockSynchronized ? .completed : .dockWarning, message: message))
                } catch is CancellationError {
                    report.operationError = "操作已停止，可从当前记录继续。".localized
                    break
                } catch {
                    report.entries.append(.init(id: app.id, name: app.displayName, iconURL: app.displayURL,
                                                outcome: .failed, message: error.localizedDescription))
                    AppLogger.shared.logError("排除外盘应用索引失败", error: error, relatedURLs: [("app", app.path)])
                }
            }
            return report
        }
        operationState.registerCancellation(for: token) { task.cancel() }
        return await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
    }

}
