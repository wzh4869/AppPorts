import Darwin
import Foundation

extension AppScanner {
    /// 扫描本地应用目录
    ///
    /// 扫描指定目录（通常是 /Applications），识别所有 .app 包并检测其状态。
    ///
    /// - Parameters:
    ///   - dir: 要扫描的目录 URL
    ///   - runningAppURLs: 当前正在运行的应用 URL 集合
    ///
    /// - Returns: 应用列表，按链接状态和名称排序
    ///
    /// - Note: 检测逻辑包括：
    ///   - 符号链接检测（标准 symlink 和深层 symlink）
    ///   - 系统应用识别（路径以 /System 开头）
    ///   - 运行状态检测
    ///   - App Store 应用和 iOS 应用检测
    func scanLocalApps(
        at dir: URL,
        runningAppURLs: Set<URL>,
        externalAppsDir: URL? = nil,
        runningApplications: [AppRunningState.RunningApplication] = [],
        onProgress: (([String: AppItem]) -> Void)? = nil
    ) -> [AppItem] {
        let scanID = AppLogger.shared.makeOperationID(prefix: "app-scanner-local")
        AppLogger.shared.logContext(
            "AppScanner 开始扫描本地应用",
            details: [
                ("scan_id", scanID),
                ("directory", dir.path),
                ("external_directory", externalAppsDir?.path),
                ("running_app_count", String(max(runningAppURLs.count, runningApplications.count)))
            ],
            level: "TRACE"
        )
        guard !Task.isCancelled else { return [] }
        infoPlistCache.removeAll()
        cachedFactInventory = nil
        shouldCacheFactInventory = true
        defer {
            shouldCacheFactInventory = false
            cachedFactInventory = nil
        }
        let fileManager = FileManager.default
        var candidates = ScanCandidates(grouping: .applicationIdentity, onProgress: onProgress)
        let externalComparisonIndex = makeExternalComparisonIndex(for: externalAppsDir)
        let runningSnapshot = makeRunningSnapshot(runningAppURLs: runningAppURLs, runningApplications: runningApplications)

        // 性能优化：预先获取需要的资源键
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
        let items = (try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []

        for itemURL in items {
            guard !Task.isCancelled else { return [] }
            // 只处理 .app 扩展名的项目
            if itemURL.pathExtension == "app" {
                let appName = itemURL.lastPathComponent
                let baseStatus = detectLocalAppStatus(at: itemURL)
                let status = statusForLocalApp(
                    baseStatus: baseStatus,
                    localBundleURL: itemURL,
                    fallbackName: appName,
                    externalComparisonIndex: externalComparisonIndex
                )
                let isSystem = itemURL.path.hasPrefix("/System")
                let isRunning = matchesRunningApp(itemURL, in: runningSnapshot)
                let version = readBundleVersion(from: itemURL)
                
                // 检测是否为 App Store 应用和 iOS 应用
                let (isAppStore, isIOS) = detectAppStoreAndIOSApp(at: itemURL)
                let signing = checkSigningStatus(bundleURL: itemURL)
                let app = AppItem(
                    name: appName,
                    path: itemURL,
                    bundleURL: itemURL,
                    status: status,
                    isSystemApp: isSystem,
                    isRunning: isRunning,
                    isAppStoreApp: isAppStore,
                    isIOSApp: isIOS,
                    isResigned: signing.isResigned,
                    signatureReplaced: signing.signatureReplaced,
                    signatureCheckUnavailable: signing.signatureCheckUnavailable,
                    version: version,
                    containerKind: .standaloneApp
                )
                candidates.append(makeCandidate(for: app, bundleURL: itemURL, priority: 10, checkFrameworks: true))
            }
            // 处理包含 .app 的文件夹（包括迁移后的“文件夹 symlink -> 外部单应用容器”）
            else {
                let appsInFolder = appBundlesInsideFolderPortal(at: itemURL)

                if !appsInFolder.isEmpty {
                    let folderName = itemURL.lastPathComponent
                    let appCount = appsInFolder.count
                    let baseStatus = detectLocalFolderStatus(at: itemURL)

                    let hasRunning = appsInFolder.contains { bundleURL in
                        matchesRunningApp(bundleURL, in: runningSnapshot)
                            || matchesRunningApp(itemURL.appendingPathComponent(bundleURL.lastPathComponent), in: runningSnapshot)
                    }

                    if appCount == 1, let bundleURL = appsInFolder.first {
                        let status = statusForLocalApp(
                            baseStatus: baseStatus,
                            localBundleURL: bundleURL,
                            fallbackName: bundleURL.lastPathComponent,
                            externalComparisonIndex: externalComparisonIndex
                        )
                        let (isAppStore, isIOS) = detectAppStoreAndIOSApp(at: bundleURL)
                        let signing = checkSigningStatus(bundleURL: bundleURL)
                        let version = readBundleVersion(from: bundleURL)
                        let app = AppItem(
                            name: folderName,
                            path: itemURL,
                            bundleURL: bundleURL,
                            status: status,
                            isSystemApp: false,
                            isRunning: hasRunning,
                            isAppStoreApp: isAppStore,
                            isIOSApp: isIOS,
                            isResigned: signing.isResigned,
                            signatureReplaced: signing.signatureReplaced,
                            signatureCheckUnavailable: signing.signatureCheckUnavailable,
                            version: version,
                            containerKind: .singleAppContainer,
                            appCount: 1
                        )
                        candidates.append(makeCandidate(for: app, bundleURL: bundleURL, priority: 30))
                    } else {
                        let app = AppItem(
                            name: folderName,
                            path: itemURL,
                            status: baseStatus,
                            isSystemApp: false,
                            isRunning: hasRunning,
                            bodyMigrationPolicy: appsInFolder.contains(where: AppMigrationService.isAppPortsBundle) ? .localOnly : .standard,
                            isFolder: true,
                            containerKind: .appSuiteFolder,
                            appCount: appCount
                        )
                        candidates.append(makeCandidate(for: app, bundleURL: itemURL, priority: 20))
                    }
                }
            }
        }
        let sortedApps = sortApps(candidates.finish())
        AppLogger.shared.logContext(
            "AppScanner 完成本地应用扫描",
            details: [
                ("scan_id", scanID),
                ("count", String(sortedApps.count)),
                ("statuses", Dictionary(grouping: sortedApps, by: \.status).map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ", ")),
                ("running_count", String(sortedApps.filter(\.isRunning).count))
            ],
            level: "TRACE"
        )
        AppLogger.shared.updateAppInventorySnapshot(
            scope: "local",
            entries: sortedApps.map { app in
                AppLogger.AppInventoryEntry(
                    scope: "local",
                    name: app.name,
                    status: app.status,
                    version: app.version,
                    containerKind: String(describing: app.containerKind),
                    isSystemApp: app.isSystemApp,
                    isAppStoreApp: app.isAppStoreApp,
                    isRunning: app.isRunning
                )
            }
        )
        return sortedApps
    }

    /// Inspects a single local `.app` bundle or app-container folder directly
    /// without enumerating sibling apps in the parent directory.
    func inspectSingleLocalApp(
        at rawURL: URL,
        runningAppURLs: Set<URL>,
        externalAppsDir: URL? = nil,
        runningApplications: [AppRunningState.RunningApplication] = []
    ) -> AppItem? {
        guard !Task.isCancelled else { return nil }
        infoPlistCache.removeAll()
        cachedFactInventory = nil
        shouldCacheFactInventory = true
        defer {
            shouldCacheFactInventory = false
            cachedFactInventory = nil
        }

        let itemURL = rawURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: itemURL.path) else { return nil }
        let externalComparisonIndex = makeExternalComparisonIndex(for: externalAppsDir)
        let runningSnapshot = makeRunningSnapshot(runningAppURLs: runningAppURLs, runningApplications: runningApplications)

        if itemURL.pathExtension.lowercased() == "app" {
            let appName = itemURL.lastPathComponent
            let baseStatus = detectLocalAppStatus(at: itemURL)
            let status = statusForLocalApp(
                baseStatus: baseStatus,
                localBundleURL: itemURL,
                fallbackName: appName,
                externalComparisonIndex: externalComparisonIndex
            )
            let isSystem = itemURL.path.hasPrefix("/System")
            let isRunning = matchesRunningApp(itemURL, in: runningSnapshot)
            let version = readBundleVersion(from: itemURL)
            let (isAppStore, isIOS) = detectAppStoreAndIOSApp(at: itemURL)
            let signing = checkSigningStatus(bundleURL: itemURL)
            let app = AppItem(
                name: appName,
                path: itemURL,
                bundleURL: itemURL,
                status: status,
                isSystemApp: isSystem,
                isRunning: isRunning,
                isAppStoreApp: isAppStore,
                isIOSApp: isIOS,
                isResigned: signing.isResigned,
                signatureReplaced: signing.signatureReplaced,
                signatureCheckUnavailable: signing.signatureCheckUnavailable,
                version: version,
                containerKind: .standaloneApp
            )
            var candidates = ScanCandidates(grouping: .applicationIdentity, onProgress: nil)
            candidates.append(makeCandidate(for: app, bundleURL: itemURL, priority: 10, checkFrameworks: true))
            return candidates.finish().first
        }

        let appsInFolder = appBundlesInsideFolderPortal(at: itemURL)
        guard !appsInFolder.isEmpty else { return nil }
        let folderName = itemURL.lastPathComponent
        let baseStatus = detectLocalFolderStatus(at: itemURL)
        let hasRunning = appsInFolder.contains { bundleURL in
            matchesRunningApp(bundleURL, in: runningSnapshot)
                || matchesRunningApp(itemURL.appendingPathComponent(bundleURL.lastPathComponent), in: runningSnapshot)
        }
        if appsInFolder.count == 1, let bundleURL = appsInFolder.first {
            let status = statusForLocalApp(
                baseStatus: baseStatus,
                localBundleURL: bundleURL,
                fallbackName: bundleURL.lastPathComponent,
                externalComparisonIndex: externalComparisonIndex
            )
            let (isAppStore, isIOS) = detectAppStoreAndIOSApp(at: bundleURL)
            let signing = checkSigningStatus(bundleURL: bundleURL)
            let version = readBundleVersion(from: bundleURL)
            let app = AppItem(
                name: folderName,
                path: itemURL,
                bundleURL: bundleURL,
                status: status,
                isSystemApp: false,
                isRunning: hasRunning,
                isAppStoreApp: isAppStore,
                isIOSApp: isIOS,
                isResigned: signing.isResigned,
                signatureReplaced: signing.signatureReplaced,
                signatureCheckUnavailable: signing.signatureCheckUnavailable,
                version: version,
                containerKind: .singleAppContainer,
                appCount: 1
            )
            var candidates = ScanCandidates(grouping: .applicationIdentity, onProgress: nil)
            candidates.append(makeCandidate(for: app, bundleURL: bundleURL, priority: 30))
            return candidates.finish().first
        }

        let app = AppItem(
            name: folderName,
            path: itemURL,
            status: baseStatus,
            isSystemApp: false,
            isRunning: hasRunning,
            bodyMigrationPolicy: appsInFolder.contains(where: AppMigrationService.isAppPortsBundle) ? .localOnly : .standard,
            isFolder: true,
            containerKind: .appSuiteFolder,
            appCount: appsInFolder.count
        )
        var candidates = ScanCandidates(grouping: .applicationIdentity, onProgress: nil)
        candidates.append(makeCandidate(for: app, bundleURL: itemURL, priority: 20))
        return candidates.finish().first
    }
    
    // MARK: - 私有辅助方法

    /// 检测本地 `.app` 的显示状态。
    ///
    /// 规则：
    /// - AppPorts 创建的跨卷链接：显示为“已链接”
    /// - 安装器自带的同卷入口 symlink（如 `/Applications` -> `/opt/anaconda3/...`）：仍视为“本地”
    func detectLocalAppStatus(at appURL: URL) -> String {
        let fm = FileManager.default

        // wholeAppSymlink：整个 .app 是符号链接
        if let linkDest = resolveSymlinkDestination(of: appURL) {
            if isCrossVolumeLink(fromPortalAt: appURL, to: linkDest) {
                return fm.fileExists(atPath: linkDest.path) ? AppStatus.linked : AppStatus.orphanedLink
            }
            return AppStatus.local
        }

        let contentsURL = appURL.appendingPathComponent("Contents")

        // deepContentsWrapper：Contents/ 是符号链接
        if let linkDest = resolveSymlinkDestination(of: contentsURL) {
            if isCrossVolumeLink(fromPortalAt: appURL, to: linkDest) {
                return fm.fileExists(atPath: linkDest.path) ? AppStatus.linked : AppStatus.orphanedLink
            }
            return AppStatus.local
        }

        // 旧版混合入口：MacOS/Resources/Frameworks 是符号链接
        let macOSURL = contentsURL.appendingPathComponent("MacOS")
        if let linkDest = resolveSymlinkDestination(of: macOSURL) {
            if isCrossVolumeLink(fromPortalAt: appURL, to: linkDest) {
                return fm.fileExists(atPath: linkDest.path) ? AppStatus.linked : AppStatus.orphanedLink
            }
            return AppStatus.local
        }
        let resourcesURL = contentsURL.appendingPathComponent("Resources")
        if let linkDest = resolveSymlinkDestination(of: resourcesURL) {
            if isCrossVolumeLink(fromPortalAt: appURL, to: linkDest) {
                return fm.fileExists(atPath: linkDest.path) ? AppStatus.linked : AppStatus.orphanedLink
            }
            return AppStatus.local
        }
        let frameworksURL = contentsURL.appendingPathComponent("Frameworks")
        if let linkDest = resolveSymlinkDestination(of: frameworksURL) {
            if isCrossVolumeLink(fromPortalAt: appURL, to: linkDest) {
                return fm.fileExists(atPath: linkDest.path) ? AppStatus.linked : AppStatus.orphanedLink
            }
            return AppStatus.local
        }

        // Stub Portal：检查 launcher 引用的外部 app 是否存在
        let launcherPath = contentsURL.appendingPathComponent("MacOS/launcher")
        if fm.fileExists(atPath: launcherPath.path) {
            // 原生 launcher：从 real_app_path.txt 读取
            let pathFile = contentsURL.appendingPathComponent("Resources/real_app_path.txt")
            if let raw = try? String(contentsOf: pathFile, encoding: .utf8) {
                let realPath = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !realPath.isEmpty {
                    return fm.fileExists(atPath: realPath) ? AppStatus.linked : AppStatus.orphanedLink
                }
            }
            // 旧版 bash launcher：提取并反转义 REAL_APP='...'
            if let realAppPath = Self.parseLegacyBashRealAppPath(at: launcherPath) {
                return fm.fileExists(atPath: realAppPath) ? AppStatus.linked : AppStatus.orphanedLink
            }
        }

        return AppStatus.local
    }

    func detectLocalFolderStatus(at folderURL: URL) -> String {
        // Folder Mirror：真实文件夹 + 标记文件，按外部真实文件夹是否在线判定
        if let externalURL = AppMigrationService.folderMirrorExternalURL(at: folderURL) {
            return FileManager.default.fileExists(atPath: externalURL.path) ? AppStatus.linked : AppStatus.orphanedLink
        }

        // 旧版整体符号链接文件夹（遵循既有测试与迁移契约：整体目录软链即识别为已链接/孤立链接）
        if let linkDest = resolveSymlinkDestination(of: folderURL) {
            return FileManager.default.fileExists(atPath: linkDest.path) ? AppStatus.linked : AppStatus.orphanedLink
        }

        return AppStatus.local
    }

}
