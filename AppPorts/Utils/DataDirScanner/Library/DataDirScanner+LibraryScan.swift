import Darwin
import Foundation

extension DataDirScanner {
    /// 按给定应用查找关联的 `~/Library/` 数据目录（不含体积测算）；若提供外置根目录，同时检查可接回的外部镜像目录。
    func scanLibraryDirs(for app: AppItem, externalRootURL: URL? = nil) -> [DataDirItem] {
        scanLibraryDirsWithDiagnostics(for: app, externalRootURL: externalRootURL).items
    }

    /// Restore checks use the verified original's identifiers. Product-name
    /// matching and the business browser's depth limit cannot prove absence.
    func scanSignatureDependencies(bundleIdentifier: String, applicationGroups: [String]) -> DataDirScanResult {
        readIssues = []
        volumeStateCache.removeAll(keepingCapacity: true)
        let containers = homeDir.appendingPathComponent("Library/Containers")
        let groups = homeDir.appendingPathComponent("Library/Group Containers")
        var roots: [(URL, DataDirType)] = []
        for (identifier, base, type) in [(bundleIdentifier, containers, DataDirType.containers)]
            + applicationGroups.map({ ($0, groups, DataDirType.groupContainers) }) {
            let root = base.appendingPathComponent(identifier).standardizedFileURL
            guard !identifier.isEmpty, identifier != ".", identifier != "..",
                  root.deletingLastPathComponent() == base.standardizedFileURL else {
                recordReadIssue(at: base, error: CocoaError(.fileReadCorruptFile))
                continue
            }
            roots.append((root, type))
        }
        var found: [String: DataDirItem] = [:]
        let policy = DataPathPolicy(homeDirectory: homeDir, partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
                                    weChatContainerIdentifier: weChatContainerIdentifier)
        func inspect(_ url: URL, type: DataDirType) -> Bool {
            let state = inspectItem(at: url, type: type)
            var item = makeAppDataItem(name: url.lastPathComponent, path: url, type: type,
                                      priority: .recommended, description: "容器内部数据目录", appName: bundleIdentifier)
            applyInspectionResult(to: &item, inspection: state, externalRootURL: nil)
            item.applyPathPolicy(policy.evaluate(url))
            found[item.id] = item
            return state.status == DataDirStatus.local && !isSymbolicLinkPath(at: url) && !isMountPoint(url)
        }
        for (root, type) in roots {
            var pending = [root]
            while let url = pending.popLast() {
                if Task.isCancelled {
                    recordReadIssue(at: url, error: CancellationError())
                    break
                }
                do {
                    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard values.isDirectory == true || values.isSymbolicLink == true else { continue }
                    if inspect(url, type: type) {
                        pending.append(contentsOf: directoryEntries(at: url, includeHidden: true))
                    }
                } catch { recordReadIssue(at: url, error: error) }
            }
        }
        do {
            let records = try mountStore.recordsForInspection()
            if let error = records.validationError { throw error }
            func root(for path: String) -> (URL, DataDirType)? {
                let path = URL(fileURLWithPath: path).standardizedFileURL.path
                return roots.first { path == $0.0.path || path.hasPrefix($0.0.path + "/") }
            }
            // Shared groups may be indexed under another application. Match
            // the original path, not the record's bundleIdentifier.
            for link in records.managedLinks {
                guard let (_, type) = root(for: link.originalPath) else { continue }
                let path = URL(fileURLWithPath: link.originalPath).standardizedFileURL
                _ = inspect(path, type: type)
                found[path.standardizedFileURL.path]?.hasManagedLinkRecord = true
            }
            for transfer in records.transfers where !transfer.isDataSwitchComplete {
                guard root(for: transfer.originalPath) != nil else { continue }
                recordReadIssue(at: URL(fileURLWithPath: transfer.originalPath),
                                error: ContainerMountStore.StoreError.conflict("Container transfer has not completed"))
            }
        } catch {
            recordReadIssue(at: homeDir.appendingPathComponent("Library/Application Support/AppPorts/container-mounts.plist"), error: error)
        }
        return DataDirScanResult(items: found.values.sorted { $0.id < $1.id }, readIssues: readIssues)
    }

    func scanLibraryDirsWithDiagnostics(for app: AppItem, externalRootURL: URL? = nil) -> DataDirScanResult {
        readIssues = []
        guard !Task.isCancelled else { return DataDirScanResult(items: [], readIssues: []) }
        guard !app.isFolder else { return DataDirScanResult(items: [], readIssues: []) }
        let scanID = AppLogger.shared.makeOperationID(prefix: "scanner-library-dirs")
        let identity: ResolvedAppIdentity?
        let identityIssue: AppIdentityIssue?
        switch AppIdentityResolver.resolve(at: app.displayURL) {
        case .success(let resolved):
            identity = resolved
            identityIssue = nil
        case .failure(let issue):
            identity = nil
            identityIssue = issue
        }
        let bundleID = identity?.bundleIdentifier
        refreshMountRecords(scope: .application(bundleID: bundleID))
        volumeStateCache.removeAll(keepingCapacity: true)
        let appName = app.displayName.replacingOccurrences(of: ".app", with: "")
        let entitledGroups = applicationGroupsProvider(app.displayURL)
        let matchProfile = buildMatchProfile(bundleID: bundleID, appName: appName, entitledGroups: entitledGroups)
        let appIsSandboxed = isSandboxedApplication(app.displayURL)
        AppLogger.shared.logContext(
            "DataDirScanner 开始扫描应用数据目录",
            details: [
                ("scan_id", scanID),
                ("app_name", appName),
                ("app_path", app.path.path),
                ("bundle_id", bundleID),
                ("identity_source", identity?.source.rawValue),
                ("identity_bundle_path", identity?.identityBundleURL.path),
                ("real_app_path", identity?.realAppURL.path),
                ("identity_error", identityIssue?.reason.rawValue),
                ("external_root", externalRootURL?.path),
                ("sandboxed", appIsSandboxed ? "true" : "false"),
                ("exact_match_count", String(matchProfile.exactLowerNames.count)),
                ("prefix_match_count", String(matchProfile.levelOnePrefixNames.count)),
                ("reverse_dns_prefix_count", String(matchProfile.reverseDNSPrefixes.count)),
                ("entitled_group_count", String(matchProfile.entitledGroupContainers.count))
            ],
            level: "TRACE"
        )

        var resultsByPath: [String: DataDirItem] = [:]

        for config in appDataSearchConfigs() {
            guard !Task.isCancelled else { return DataDirScanResult(items: [], readIssues: []) }
            // Ordinary sandbox containers are keyed by application identity. Product-name
            // similarities are insufficient evidence that another container belongs to this app.
            let localCandidates: [URL]
            switch config.type {
            case .containers:
                localCandidates = findExactAppContainer(in: config.localBaseURL, bundleID: bundleID)
            case .groupContainers:
                localCandidates = findMatchingGroupContainers(
                    in: config.localBaseURL,
                    bundleID: bundleID,
                    entitledGroups: matchProfile.entitledGroupContainers
                )
            default:
                localCandidates = findMatchingDirs(
                    in: config.localBaseURL,
                    type: config.type,
                    matchProfile: matchProfile,
                    isExternalMirror: false
                )
            }

            for candidateURL in localCandidates {
                guard !Task.isCancelled else { return DataDirScanResult(items: [], readIssues: []) }
                let inspection = inspectItem(at: candidateURL, type: config.type)

                if config.type == .containers || config.type == .groupContainers {
                    for nestedItem in scanContainerStructure(
                        in: candidateURL, type: config.type, priority: config.priority,
                        appName: appName, externalRootURL: externalRootURL
                    ) {
                        resultsByPath[nestedItem.id] = nestedItem
                    }
                } else {
                    var item = makeAppDataItem(
                        name: candidateURL.lastPathComponent,
                        path: candidateURL,
                        type: config.type,
                        priority: config.priority,
                        description: config.description,
                        appName: appName
                    )
                    applyInspectionResult(to: &item, inspection: inspection, externalRootURL: externalRootURL)
                    resultsByPath[candidateURL.standardizedFileURL.path] = item
                }
            }

            // Detached container data is recovered from persistent records below, not
            // rediscovered by fuzzy product names in an external mirror.
            if config.type == .containers { continue }
            for externalBaseURL in externalBaseURLs(for: config.localBaseURL, externalRootURL: externalRootURL) {
                guard !Task.isCancelled else { return DataDirScanResult(items: [], readIssues: []) }
                let externalCandidates = findMatchingDirs(
                    in: externalBaseURL,
                    type: config.type,
                    matchProfile: matchProfile,
                    isExternalMirror: true
                )

                for externalCandidate in externalCandidates {
                    guard let localURL = mapExternalCandidate(
                        externalCandidate,
                        from: externalBaseURL,
                        to: config.localBaseURL
                    ) else { continue }

                    // 跳过顶层容器目录（与本地扫描一致）
                    if config.type == .containers || config.type == .groupContainers { continue }

                    let localKey = localURL.standardizedFileURL.path
                    if resultsByPath[localKey] != nil { continue }
                    if fileManager.fileExists(atPath: localURL.path) { continue }

                    var item = makeAppDataItem(
                        name: localURL.lastPathComponent,
                        path: localURL,
                        type: config.type,
                        priority: config.priority,
                        description: config.description,
                        appName: appName
                    )
                    item.status = "待接回"
                    item.linkedDestination = externalCandidate.standardizedFileURL

                    resultsByPath[localKey] = item
                }
            }
        }

        guard !Task.isCancelled else { return DataDirScanResult(items: [], readIssues: []) }
        for item in scanSpecialAssociatedDirs(for: app, bundleID: bundleID, appName: appName, externalRootURL: externalRootURL) {
            resultsByPath[item.path.standardizedFileURL.path] = item
        }

        // Only mount records whose ownership has been verified for this application are backfilled;
        // when bundleID is unavailable, ownedMountRecords is empty.
        for record in ownedMountRecords {
            guard let type = DataDirType(rawValue: record.dataDirType) else { continue }
            let url = record.mountPointURL.standardizedFileURL
            if resultsByPath[url.path] != nil { continue }
            var item = makeAppDataItem(name: url.lastPathComponent, path: url, type: type,
                                      priority: .critical, description: "容器内部数据目录", appName: appName)
            applyInspectionResult(to: &item, inspection: inspectItem(at: url, type: type), externalRootURL: externalRootURL)
            resultsByPath[item.id] = item
        }

        mergeRecoveryRecords(into: &resultsByPath, bundleID: bundleID, appName: appName, externalRootURL: externalRootURL)

        let weChatPolicy = PartialWeChatMigrationPolicy(homeDirectory: homeDir, containerIdentifier: weChatContainerIdentifier)
        var coldAccounts: Set<String> = []
        if preferredWeChatSplitGroup == .filesAndVideos {
            for existing in resultsByPath.values where weChatPolicy.isAccount(existing.path) {
                coldAccounts.insert(existing.path.standardizedFileURL.path)
            }
        }
        for existing in resultsByPath.values {
            if let match = weChatPolicy.memberMatch(for: existing.path), match.group == .filesAndVideos {
                coldAccounts.insert(match.account.standardizedFileURL.path)
            }
        }
        for accountPath in coldAccounts {
            let accountURL = URL(fileURLWithPath: accountPath)
            for candidate in weChatPolicy.existingDirectoryMembers(of: accountURL, group: .filesAndVideos) {
                guard resultsByPath[candidate.path] == nil else { continue }
                var item = makeAppDataItem(
                    name: PartialWeChatMigrationPolicy.displayMemberLabel(for: candidate),
                    path: candidate,
                    type: .containers,
                    priority: .critical,
                    description: "容器内部数据目录",
                    appName: appName
                )
                applyInspectionResult(to: &item, inspection: inspectItem(at: candidate, type: .containers), externalRootURL: externalRootURL)
                resultsByPath[item.id] = item
            }
        }

        let policy = DataPathPolicy(homeDirectory: homeDir, partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
                                    weChatContainerIdentifier: weChatContainerIdentifier)
        for (key, item) in resultsByPath where item.type == .containers || item.type == .groupContainers {
            var updated = item
            if ![DataPathPolicy.Reason.runtimeConflict, .readFailure, .retainedOriginal].contains(where: { $0 == item.pathPolicy?.reason }) {
                updated.applyPathPolicy(policy.evaluate(item.path))
            }
            if recoveryInspection?.validationError != nil {
                updated.applyPathPolicy(.init(role: updated.pathPolicy?.role ?? .businessData, reason: .runtimeConflict,
                                              canMigrate: false, mayDiscoverChildren: false))
            }
            if readIssues.contains(where: { $0.requiresAttention && $0.url.standardizedFileURL == item.path.standardizedFileURL }) {
                updated.applyPathPolicy(.init(role: updated.pathPolicy?.role ?? .businessData, reason: .readFailure,
                                              canMigrate: false, mayDiscoverChildren: false))
                updated.sizeIsIncomplete = true
            }
            if let record = mountRecord(for: item.path),
               let reason = recoveryInspection?.remountInterventions[record.volumeUUID.uppercased()] {
                updated.applyPathPolicy(.init(role: updated.pathPolicy?.role ?? .businessData, reason: .runtimeConflict,
                                              canMigrate: false, mayDiscoverChildren: false))
                updated.nonMigratableReason = reason
            }
            if updated.isUserDirectoryLink,
               updated.pathPolicy?.reason != .runtimeConflict, updated.pathPolicy?.reason != .readFailure {
                updated.isMigratable = false
                updated.nonMigratableReason = updated.sizeScopeExplanation
                updated.applySize(DirectorySizeResult())
            }
            updated.requiresMountMigration = true
            updated.migrationWarning = nil
            resultsByPath[key] = updated
        }

        for key in Array(resultsByPath.keys) {
            resultsByPath[key]?.associatedBundleIdentifier = bundleID
        }

        let sortedResults = Array(resultsByPath.values).sorted {
            if $0.priority != $1.priority {
                return $0.priority < $1.priority
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        AppLogger.shared.logContext(
            "DataDirScanner 完成应用数据目录扫描",
            details: [
                ("scan_id", scanID),
                ("app_name", appName),
                ("result_count", String(sortedResults.count)),
                ("statuses", Dictionary(grouping: sortedResults, by: \.status).map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ", "))
            ],
            level: "TRACE"
        )
        let sizeCachePolicy = AppDataSizeCachePolicy(
            inspection: recoveryInspection,
            pausedMountDirectories: pausedMountDirectories,
            isMountPoint: isMountPoint
        )
        return DataDirScanResult(items: sortedResults, readIssues: readIssues, identityIssue: identityIssue,
                                 pausedMountDirectories: pausedMountDirectories,
                                 sizeCachePolicy: sizeCachePolicy)
    }

    /// 计算单个数据目录项的字节体积。
    ///
    /// 跳过指向用户主目录的系统沙盒快捷入口；对未记录 `linkedDestination` 的符号链接，先解析其真实目标再统计。
    func calculateSize(for item: DataDirItem) -> Int64 {
        guard let measurementURL = item.sizeMeasurementURL else { return 0 }
        let targetURL = resolvedMeasurementTarget(for: item, initialURL: measurementURL)
        guard fileManager.fileExists(atPath: targetURL.path) else { return 0 }

        let totalBytes = fastDirectorySize(at: targetURL, fileManager: fileManager)
        AppLogger.shared.log(
            "[SizeDebug] \(item.name) | path=\(item.path.path) | scan=\(targetURL.path) | linked=\(item.linkedDestination?.path ?? "nil") | size=\(totalBytes) (\(totalBytes / (1024 * 1024)) MB)",
            level: "DEBUG"
        )
        return totalBytes
    }

    private func resolvedMeasurementTarget(for item: DataDirItem, initialURL: URL) -> URL {
        guard item.linkedDestination == nil,
              let values = try? initialURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
              values.isSymbolicLink == true,
              let destination = resolveSymlinkDestination(at: initialURL) else {
            return initialURL
        }
        return destination
    }
}
