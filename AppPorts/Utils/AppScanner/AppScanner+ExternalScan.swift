import Darwin
import Foundation

extension AppScanner {
    /// 扫描外部存储目录
    ///
    /// 扫描外部存储设备上的应用目录，并检测这些应用是否已链接回本地。
    ///
    /// - Parameters:
    ///   - dir: 外部存储目录 URL
    ///   - localAppsDir: 本地应用目录 URL（通常是 /Applications）
    ///   - grouping: 按应用身份或实际存储路径合并重复发现的候选项
    ///
    /// - Returns: 应用列表，按链接状态和名称排序
    ///
    /// - Note: 通过检查本地是否存在同名符号链接来判断应用是否已链接
    func scanExternalApps(
        at dir: URL,
        localAppsDir: URL,
        grouping: ExternalGrouping = .applicationIdentity,
        runningAppURLs: Set<URL> = [],
        runningApplications: [AppRunningState.RunningApplication] = [],
        onProgress: (([String: AppItem]) -> Void)? = nil
    ) -> [AppItem] {
        let scanID = AppLogger.shared.makeOperationID(prefix: "app-scanner-external")
        AppLogger.shared.logContext(
            "AppScanner 开始扫描外部应用",
            details: [
                ("scan_id", scanID),
                ("directory", dir.path),
                ("local_apps_directory", localAppsDir.path)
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
        var candidates = ScanCandidates(grouping: grouping, onProgress: onProgress)
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
        let items = AppSearchExclusionService.applicationItems(in: dir)
        let runningSnapshot = makeRunningSnapshot(runningAppURLs: runningAppURLs, runningApplications: runningApplications)
        let masDirPath: String? = AppMigrationService.isMASExternalInstallSupported
            ? AppMigrationService.masApplicationsURL(for: dir).resolvingSymlinksInPath().standardizedFileURL.path
            : nil
        func isUnderMASExternalDirectory(_ appURL: URL) -> Bool {
            guard let masDirPath else { return false }
            let parentPath = appURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            return parentPath == masDirPath
        }

        for itemURL in items {
            guard !Task.isCancelled else { return [] }
            if itemURL.pathExtension == "app" {
                let appName = itemURL.lastPathComponent
                var status = AppStatus.unlinked
                
                // 检查本地是否存在符号链接
                let localAppURL = localAppsDir.appendingPathComponent(appName)
                if fileManager.fileExists(atPath: localAppURL.path),
                   isLocalApp(localAppURL, linkedTo: itemURL) {
                    status = AppStatus.linked
                }
                let (isAppStore, isIOS) = detectAppStoreAndIOSApp(at: itemURL)
                let signing = checkSigningStatus(bundleURL: itemURL)
                let app = AppItem(
                    name: appName,
                    path: itemURL,
                    bundleURL: itemURL,
                    status: status,
                    isSystemApp: false,
                    isRunning: matchesRunningApp(itemURL, in: runningSnapshot),
                    isAppStoreApp: isAppStore,
                    isMASExternal: isUnderMASExternalDirectory(itemURL),
                    isIOSApp: isIOS,
                    isResigned: signing.isResigned,
                    signatureReplaced: signing.signatureReplaced,
                    signatureCheckUnavailable: signing.signatureCheckUnavailable,
                    containerKind: .standaloneApp
                )
                candidates.append(makeCandidate(for: app, bundleURL: itemURL, priority: 10, localEntry: localAppURL, checkFrameworks: true))
            }
            // 2. 处理包含 .app 的文件夹（如 Microsoft Office、Adobe Creative Cloud 等套件）
            else {
                let appsInFolder = appBundlesInsideFolderPortal(at: itemURL)

                if !appsInFolder.isEmpty {
                    let folderName = itemURL.lastPathComponent
                    let appCount = appsInFolder.count
                    let localFolderURL = localAppsDir.appendingPathComponent(folderName)

                    if appCount == 1, let bundleURL = appsInFolder.first {
                        var status = AppStatus.unlinked
                        if let folderStatus = localFolderLinkStatus(localFolderURL, linkedTo: itemURL, externalApps: appsInFolder) {
                            status = folderStatus
                        } else {
                            let localAppURL = localAppsDir.appendingPathComponent(bundleURL.lastPathComponent)
                            if fileManager.fileExists(atPath: localAppURL.path),
                               isLocalApp(localAppURL, linkedTo: bundleURL) {
                                status = AppStatus.linked
                            }
                        }

                        let (isAppStore, isIOS) = detectAppStoreAndIOSApp(at: bundleURL)
                        let signing = checkSigningStatus(bundleURL: bundleURL)
                        let app = AppItem(
                            name: folderName,
                            path: itemURL,
                            bundleURL: bundleURL,
                            status: status,
                            isSystemApp: false,
                            isRunning: matchesRunningApp(bundleURL, in: runningSnapshot),
                            isAppStoreApp: isAppStore,
                            isIOSApp: isIOS,
                            isResigned: signing.isResigned,
                            signatureReplaced: signing.signatureReplaced,
                            signatureCheckUnavailable: signing.signatureCheckUnavailable,
                            containerKind: .singleAppContainer,
                            appCount: 1
                        )
                        candidates.append(makeCandidate(for: app, bundleURL: bundleURL, priority: 30, localEntry: localFolderURL.appendingPathComponent(bundleURL.lastPathComponent)))
                    } else {
                        let status: String
                        if let folderStatus = localFolderLinkStatus(localFolderURL, linkedTo: itemURL, externalApps: appsInFolder) {
                            status = folderStatus
                        } else {
                            var linkedCount = 0
                            for appURL in appsInFolder {
                                let appName = appURL.lastPathComponent
                                let localAppURL = localAppsDir.appendingPathComponent(appName)
                                if fileManager.fileExists(atPath: localAppURL.path),
                                   isLocalApp(localAppURL, linkedTo: appURL) {
                                    linkedCount += 1
                                }
                            }

                            status = linkedCount == 0 ? AppStatus.unlinked : AppStatus.partialLinked
                        }

                        let app = AppItem(
                            name: folderName,
                            path: itemURL,
                            status: status,
                            isSystemApp: false,
                            isRunning: appsInFolder.contains { matchesRunningApp($0, in: runningSnapshot) },
                            isFolder: true,
                            containerKind: .appSuiteFolder,
                            appCount: appCount
                        )
                        candidates.append(makeCandidate(for: app, bundleURL: itemURL, priority: 20))
                    }
                }
            }
        }

        let localItems = (try? fileManager.contentsOfDirectory(at: localAppsDir, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        for localItemURL in localItems {
            if localItemURL.pathExtension == "app" {
                guard let externalTargetURL = externalTargetForLocalApp(at: localItemURL),
                      isDescendantOrSame(externalTargetURL, under: dir),
                      fileManager.fileExists(atPath: externalTargetURL.path) else {
                    continue
                }

                let (isAppStore, isIOS) = detectAppStoreAndIOSApp(at: externalTargetURL)
                let signing = checkSigningStatus(bundleURL: externalTargetURL)
                let app = AppItem(
                    name: externalTargetURL.lastPathComponent,
                    path: externalTargetURL,
                    bundleURL: externalTargetURL,
                    status: AppStatus.linked,
                    isSystemApp: false,
                    isRunning: matchesRunningApp(externalTargetURL, in: runningSnapshot) || matchesRunningApp(localItemURL, in: runningSnapshot),
                    isAppStoreApp: isAppStore,
                    isMASExternal: isUnderMASExternalDirectory(externalTargetURL),
                    isIOSApp: isIOS,
                    isResigned: signing.isResigned,
                    signatureReplaced: signing.signatureReplaced,
                    signatureCheckUnavailable: signing.signatureCheckUnavailable,
                    containerKind: .standaloneApp
                )
                candidates.append(makeCandidate(for: app, bundleURL: externalTargetURL, priority: 40, localEntry: localItemURL, checkFrameworks: true))
                continue
            }

            guard let externalTargetURL = resolveSymlinkDestination(of: localItemURL),
                  isDescendantOrSame(externalTargetURL, under: dir) else {
                continue
            }

            let appsInFolder = appBundlesInsideFolderPortal(at: externalTargetURL)
            guard !appsInFolder.isEmpty else {
                continue
            }

            if appsInFolder.count == 1, let bundleURL = appsInFolder.first {
                let (isAppStore, isIOS) = detectAppStoreAndIOSApp(at: bundleURL)
                let signing = checkSigningStatus(bundleURL: bundleURL)
                let app = AppItem(
                    name: externalTargetURL.lastPathComponent,
                    path: externalTargetURL,
                    bundleURL: bundleURL,
                    status: AppStatus.linked,
                    isSystemApp: false,
                    isRunning: matchesRunningApp(bundleURL, in: runningSnapshot),
                    isAppStoreApp: isAppStore,
                    isIOSApp: isIOS,
                    isResigned: signing.isResigned,
                    signatureReplaced: signing.signatureReplaced,
                    signatureCheckUnavailable: signing.signatureCheckUnavailable,
                    containerKind: .singleAppContainer,
                    appCount: 1
                )
                candidates.append(makeCandidate(for: app, bundleURL: bundleURL, priority: 40, localEntry: localItemURL.appendingPathComponent(bundleURL.lastPathComponent)))
            } else {
                let app = AppItem(
                    name: externalTargetURL.lastPathComponent,
                    path: externalTargetURL,
                    status: AppStatus.linked,
                    isSystemApp: false,
                    isRunning: appsInFolder.contains { matchesRunningApp($0, in: runningSnapshot) },
                    isFolder: true,
                    containerKind: .appSuiteFolder,
                    appCount: appsInFolder.count
                )
                candidates.append(makeCandidate(for: app, bundleURL: externalTargetURL, priority: 40, localEntry: localItemURL))
            }
        }

        // macOS >= 15.1: 扫描外部磁盘根目录的 Applications 文件夹
        if AppMigrationService.isMASExternalInstallSupported {
            let masDir = AppMigrationService.masApplicationsURL(for: dir)
            let masItems = (try? fileManager.contentsOfDirectory(at: masDir, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
            for itemURL in masItems where itemURL.pathExtension == "app" {
                let appName = itemURL.lastPathComponent
                var status = AppStatus.unlinked
                let localAppURL = localAppsDir.appendingPathComponent(appName)
                if fileManager.fileExists(atPath: localAppURL.path),
                   isLocalApp(localAppURL, linkedTo: itemURL) {
                    status = AppStatus.linked
                }
                let (isAppStore, isIOS) = detectAppStoreAndIOSApp(at: itemURL)
                let signing = checkSigningStatus(bundleURL: itemURL)
                let app = AppItem(
                    name: appName,
                    path: itemURL,
                    bundleURL: itemURL,
                    status: status,
                    isSystemApp: false,
                    isRunning: matchesRunningApp(itemURL, in: runningSnapshot),
                    isAppStoreApp: isAppStore,
                    isMASExternal: true,
                    isIOSApp: isIOS,
                    isResigned: signing.isResigned,
                    signatureReplaced: signing.signatureReplaced,
                    signatureCheckUnavailable: signing.signatureCheckUnavailable,
                    containerKind: .standaloneApp
                )
                candidates.append(makeCandidate(for: app, bundleURL: itemURL, priority: 15, localEntry: localAppURL, checkFrameworks: true))
            }
        }

        let sortedApps = sortApps(candidates.finish())
        AppLogger.shared.logContext(
            "AppScanner 完成外部应用扫描",
            details: [
                ("scan_id", scanID),
                ("count", String(sortedApps.count)),
                ("statuses", Dictionary(grouping: sortedApps, by: \.status).map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ", "))
            ],
            level: "TRACE"
        )
        AppLogger.shared.updateAppInventorySnapshot(
            scope: "external",
            entries: sortedApps.map { app in
                AppLogger.AppInventoryEntry(
                    scope: "external",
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
    
}
