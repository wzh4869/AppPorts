import Foundation

extension DataDirScanner {
    func refreshMountRecords(scope: MountRecordScope) {
        mountRecordsByPath = [:]
        ownedMountRecords = []
        pausedMountDirectories = []
        recoveryInspection = nil
        let records: [ContainerMountRecord]
        do {
            let inspection = try mountStore.recordsForInspection()
            recoveryInspection = inspection
            records = inspection.mounts
            if let error = inspection.validationError {
                recordReadIssue(at: homeDir.appendingPathComponent("Library/Application Support/AppPorts/container-mounts.plist"), error: error)
            }
        }
        catch {
            recordReadIssue(at: homeDir.appendingPathComponent("Library/Application Support/AppPorts/container-mounts.plist"), error: error)
            return
        }
        let containerBases = ["Library/Containers", "Library/Group Containers"].map {
            homeDir.appendingPathComponent($0).standardizedFileURL
        }
        for record in records {
            let url = record.mountPointURL.standardizedFileURL
            let path = url.resolvingSymlinksInPath().path

            switch scope {
            case .allPaths, .application(bundleID: nil):
                // 挂载账本按路径生效：工具目录扫描以及身份解析失败时的名称回退目录
                // 都需要按路径识别挂载态与离线保护，但应用身份未知时绝不把记录归为 ownedMountRecords。
                mountRecordsByPath[url.path] = record
                mountRecordsByPath[path] = record
                if recoveryInspection?.validationError == nil,
                   !isMountPoint(url) || (try? mountStore.isManuallyUnmounted(record)) == true {
                    pausedMountDirectories.insert(url)
                    pausedMountDirectories.insert(url.deletingLastPathComponent().resolvingSymlinksInPath()
                        .appendingPathComponent(url.lastPathComponent).standardizedFileURL)
                }
            case .application(bundleID: let bundleID?):
                let insideContainerBase = containerBases.contains { base in
                    let canonical = base.resolvingSymlinksInPath().path
                    let source = url.resolvingSymlinksInPath().path
                    return url.path.hasPrefix(base.path + "/") || source.hasPrefix(canonical + "/")
                }
                if insideContainerBase {
                    let root = homeDir.appendingPathComponent("Library/Containers/" + bundleID).standardizedFileURL.path
                    let canonicalRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
                    let legacyIdentityMatches = record.bundleIdentifier == nil
                        && (url.path == root || url.path.hasPrefix(root + "/")
                            || path == canonicalRoot || path.hasPrefix(canonicalRoot + "/"))
                    guard record.bundleIdentifier == bundleID || legacyIdentityMatches else { continue }
                } else {
                    // 非容器挂载（Application Support、Caches 等）按归属信息校验：
                    // 没有归属信息的旧记录一律不归到具体应用，避免串目录。
                    guard record.bundleIdentifier == bundleID else { continue }
                }
                mountRecordsByPath[url.path] = record
                mountRecordsByPath[path] = record
                ownedMountRecords.append(record)
                // Offline guards hide external data even when automatic mounting is not paused.
                if recoveryInspection?.validationError == nil,
                   !isMountPoint(url) || (try? mountStore.isManuallyUnmounted(record)) == true {
                    pausedMountDirectories.insert(url)
                    // Foundation may report the /private/var spelling for a /var fixture.
                    // Resolve only the parent so the leaf cannot become a symlink exemption.
                    pausedMountDirectories.insert(url.deletingLastPathComponent().resolvingSymlinksInPath()
                        .appendingPathComponent(url.lastPathComponent).standardizedFileURL)
                    if let issue = DataDirReadIssue.pausedMountIssue(at: url, pausedMountDirectories: pausedMountDirectories,
                                                                   isMountPoint: isMountPoint) {
                        readIssues.append(issue)
                    }
                }
            }
        }
    }

    /// Indexes, unlike directory enumeration, survive missing paths and business-tree depth limits.
    func mergeRecoveryRecords(into items: inout [String: DataDirItem], bundleID: String?, appName: String, externalRootURL: URL?) {
        guard let bundleID, let inspection = recoveryInspection else { return }
        func belongs(_ recordedBundle: String?, _ source: URL) -> Bool {
            let lexical = source.standardizedFileURL.path
            let canonical = source.resolvingSymlinksInPath().path
            let home = homeDir.resolvingSymlinksInPath().path
            guard lexical.hasPrefix(homeDir.path + "/") || canonical.hasPrefix(home + "/") else { return false }
            if recordedBundle == bundleID { return true }
            guard recordedBundle == nil else { return false }
            let root = homeDir.appendingPathComponent("Library/Containers/" + bundleID).path
            return lexical == root || lexical.hasPrefix(root + "/")
        }
        func conflict(_ item: inout DataDirItem) {
            let role = DataPathPolicy(homeDirectory: homeDir, partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
                                    weChatContainerIdentifier: weChatContainerIdentifier).evaluate(item.path).role
            item.applyPathPolicy(.init(role: role, reason: .runtimeConflict, canMigrate: false, mayDiscoverChildren: false))
        }
        // A successful restore is usable local data. Its old copies can be
        // finished by the next migration workflow without reserving the row.
        // Only the exact restored entry qualifies; failed or replaced entries
        // still need their recovery records inspected.
        var completedRestores: [String: DataTransferRecord] = [:]
        if inspection.validationError == nil {
            let histories = Dictionary(grouping: inspection.transfers) {
                URL(fileURLWithPath: $0.originalPath).standardizedFileURL.path
            }
            for (path, history) in histories {
                guard history.allSatisfy({ $0.isDataSwitchComplete }),
                      !inspection.managedLinks.contains(where: { $0.originalPath == path }),
                      !inspection.mounts.contains(where: { $0.mountPointPath == path }) else { continue }
                let terminals = history.filter { candidate in
                    !history.contains { $0.priorOperationID == candidate.operationID }
                }
                guard terminals.count == 1, let restored = terminals.first, restored.direction == .restore,
                      restored.activePath == path, restored.destinationPath == path,
                      let expected = restored.destinationIdentity,
                      let current = try? DataPathIdentity.capture(URL(fileURLWithPath: path)),
                      expected.matchesFilesystemObject(current),
                      !DiskUtility.isMountPoint(URL(fileURLWithPath: path)),
                      (try? fileManager.destinationOfSymbolicLink(atPath: path)) == nil else { continue }
                completedRestores[path] = restored
            }
        }
        for link in inspection.managedLinks {
            let source = URL(fileURLWithPath: link.originalPath).standardizedFileURL
            guard belongs(link.bundleIdentifier, source), let type = DataDirType(rawValue: link.dataDirType) else { continue }
            let destination = URL(fileURLWithPath: link.destinationPath).standardizedFileURL
            let inspection = inspectItem(at: source, type: type)
            var item = items[source.path] ?? makeAppDataItem(name: source.lastPathComponent, path: source, type: type,
                priority: .critical, description: "容器内部数据目录", appName: appName)
            item.hasManagedLinkRecord = true
            item.linkedDestination = destination
            if inspection.linkedDestination?.standardizedFileURL == destination {
                applyInspectionResult(to: &item, inspection: (DataDirStatus.linked, destination), externalRootURL: externalRootURL)
            } else {
                item.status = inspection.status
                if inspection.status != DataDirStatus.missing { conflict(&item) }
            }
            // A same-name replacement never inherits the old migration's identity.
            if let identity = try? DataPathIdentity.capture(destination), !identity.matchesFilesystemObject(link.destinationIdentity) { conflict(&item) }
            items[item.id] = item
        }
        for transfer in inspection.transfers {
            let source = URL(fileURLWithPath: transfer.originalPath).standardizedFileURL
            guard belongs(transfer.bundleIdentifier, source), let type = DataDirType(rawValue: transfer.dataDirType) else { continue }
            var item = items[source.path] ?? makeAppDataItem(name: source.lastPathComponent, path: source, type: type,
                priority: .critical, description: "容器内部数据目录", appName: appName)
            if items[source.path] == nil {
                applyInspectionResult(to: &item, inspection: inspectItem(at: source, type: type), externalRootURL: externalRootURL)
            }
            item.recoveryOperationID = completedRestores[source.path]?.operationID ?? transfer.operationID
            item.hasMountTransferRecord = item.hasMountTransferRecord || transfer.mode == .mount
            item.hasCompletedRestore = completedRestores[source.path] != nil
            // Retention is a separate housekeeping task after a completed
            // restore. The execution workflow verifies and finishes its lineage
            // before reusing an old destination.
            if transfer.isDataSwitchComplete,
               item.pathPolicy?.reason != .runtimeConflict, item.pathPolicy?.reason != .readFailure {
                let policy = DataPathPolicy(homeDirectory: homeDir, partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
                                    weChatContainerIdentifier: weChatContainerIdentifier).evaluate(item.path)
                let canContinue = item.hasCompletedRestore && item.status == DataDirStatus.local
                item.applyPathPolicy(.init(role: policy.role, reason: .retainedOriginal,
                                           canMigrate: canContinue && policy.canMigrate, mayDiscoverChildren: false))
            } else {
                conflict(&item)
            }
            items[item.id] = item
        }
    }

    func mountRecord(for url: URL) -> ContainerMountRecord? {
        mountRecordsByPath[url.standardizedFileURL.path]
            ?? mountRecordsByPath[url.resolvingSymlinksInPath().path]
    }

    func appDataSearchConfigs() -> [AppDataSearchConfig] {
        let libraryRoot = homeDir.appendingPathComponent("Library")

        return [
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("Application Support"),
                type: .applicationSupport,
                priority: .critical,
                description: "应用核心数据（设置、数据库等）"
            ),
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("Preferences"),
                type: .preferences,
                priority: .critical,
                description: "应用偏好设置与工作区配置"
            ),
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("Containers"),
                type: .containers,
                priority: .critical,
                description: "沙盒容器数据（App Store 应用）"
            ),
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("Group Containers"),
                type: .groupContainers,
                priority: .recommended,
                description: "应用组共享数据"
            ),
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("Application Scripts"),
                type: .applicationScripts,
                priority: .recommended,
                description: "扩展脚本与共享扩展数据"
            ),
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("WebKit"),
                type: .webKit,
                priority: .recommended,
                description: "WebKit 本地存储与网页登录状态"
            ),
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("Caches"),
                type: .caches,
                priority: .optional,
                description: "应用缓存（可重建）"
            ),
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("HTTPStorages"),
                type: .httpStorages,
                priority: .optional,
                description: "网络会话与 Cookie 存储"
            ),
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("Logs"),
                type: .logs,
                priority: .optional,
                description: "应用日志与诊断数据"
            ),
            AppDataSearchConfig(
                localBaseURL: libraryRoot.appendingPathComponent("Saved Application State"),
                type: .savedState,
                priority: .optional,
                description: "窗口状态恢复数据"
            )
        ]
    }

    /// Enumerate structure, not entire business trees. A protected node is a display item;
    /// its lock never propagates to ordinary business descendants.
    func scanContainerStructure(
        in rootURL: URL,
        type: DataDirType,
        priority: DataDirPriority,
        appName: String,
        externalRootURL: URL?
    ) -> [DataDirItem] {
        let policy = DataPathPolicy(homeDirectory: homeDir, partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
                                    weChatContainerIdentifier: weChatContainerIdentifier)
        var results: [DataDirItem] = []

        func visit(_ url: URL, depth: Int) {
            guard !Task.isCancelled else { return }
            let inspection = inspectItem(at: url, type: type)
            let decision = policy.evaluate(url)
            var item = makeAppDataItem(name: containerRelativeSuffix(of: url, in: rootURL), path: url,
                                      type: type, priority: priority, description: "容器内部数据目录", appName: appName)
            applyInspectionResult(to: &item, inspection: inspection, externalRootURL: externalRootURL)
            item.applyPathPolicy(decision)
            // Ordinary sandbox convenience links point at user folders and are not app data.
            // Top-level personal folder shortcuts stay as hidden non-actionable rows, while
            // Data/Library/* sandbox links are omitted at scan time even under WeChat's locked
            // compatibility policy. Protected/managed links remain visible for diagnosis and recovery.
            if inspection.status == DataDirStatus.existingSymlink, !item.isPersonalFolderShortcut,
               let target = inspection.linkedDestination,
               item.isUserDirectoryLink
                   || (decision.canMigrate && !shouldSurfaceNestedContainerLink(from: url, to: target, externalRootURL: externalRootURL)) {
                return
            }
            results.append(item)
            guard inspection.status == DataDirStatus.local,
                  !isSymbolicLinkPath(at: url), !isMountPoint(url),
                  decision.mayDiscoverChildren, depth < 5 else { return }
            let entries = directoryEntries(at: url)
            for child in entries {
                if isSymbolicLinkPath(at: child), isRuntimeMetadataSymlink(at: child) { continue }
                if PartialWeChatMigrationPolicy(homeDirectory: homeDir, containerIdentifier: weChatContainerIdentifier).isAccount(url),
                   !PartialWeChatMigrationPolicy.memberNames.contains(child.lastPathComponent) { continue }
                // Container metadata is not a data candidate. The Data root is deliberately visible.
                if depth == 0 && type == .containers && child.lastPathComponent != "Data" { continue }
                visit(child, depth: depth + 1)
            }
        }

        visit(rootURL, depth: 0)
        return deduplicate(items: results)
    }

    func containerRelativeSuffix(of url: URL, in containerURL: URL) -> String {
        let containerPath = containerURL.standardizedFileURL.path
        let fullPath = url.standardizedFileURL.path
        guard fullPath.hasPrefix(containerPath + "/") else { return url.lastPathComponent }
        return String(fullPath.dropFirst(containerPath.count + 1))
    }

    func shouldSurfaceNestedContainerLink(from sourceURL: URL, to targetURL: URL, externalRootURL: URL?) -> Bool {
        let standardizedTargetPath = targetURL.standardizedFileURL.path
        let standardizedHomePath = homeDir.standardizedFileURL.path

        if standardizedTargetPath.hasPrefix(standardizedHomePath + "/") {
            return false
        }

        let allowedRoot: URL
        if let externalRootURL,
           let mountedVolumeRoot = mountedVolumeRoot(for: externalRootURL) {
            allowedRoot = mountedVolumeRoot
        } else if let externalRootURL {
            allowedRoot = externalRootURL.standardizedFileURL
        } else {
            allowedRoot = URL(fileURLWithPath: "/Volumes")
        }

        let rootPath = allowedRoot.standardizedFileURL.path
        return standardizedTargetPath == rootPath || standardizedTargetPath.hasPrefix(rootPath + "/")
    }

    func makeAppDataItem(
        name: String,
        path: URL,
        type: DataDirType,
        priority: DataDirPriority,
        description: String,
        appName: String
    ) -> DataDirItem {
        var item = DataDirItem(
            name: "\(type.localizedTitle): \(name)",
            path: path,
            type: type,
            priority: priority,
            description: description.localized,
            isMigratable: true
        )
        item.associatedAppName = appName
        return item
    }

}
