import Darwin
import Foundation

extension DataDirScanner {
    struct AppDataMeasurementTarget: Sendable {
        let item: DataDirItem
        let isMigrated: Bool
        let measurementKey: String
    }

    struct AppDataBatchPlan: Sendable {
        let targetsByAppID: [String: [AppDataMeasurementTarget]]
        let uniqueTargets: [String: DataDirItem]
        let readIssueAppIDs: Set<String>
        let pausedMountDirectories: Set<URL>
        let sizeCachePolicy: AppDataSizeCachePolicy
    }

    struct IndexedDirectoryEntry {
        let url: URL
        let name: String
        let depth: Int
        let parentPath: String?
        let parentName: String?
        let isSymlink: Bool
    }

    struct IndexedExternalRoot {
        let baseURL: URL
        let entries: [IndexedDirectoryEntry]
    }

    /// 单遍索引 `~/Library` 候选目录与外置镜像，为左侧应用列表批量汇总展示大小。
    func buildAppDataBatchPlan(for apps: [AppItem], externalRootURL: URL?) -> AppDataBatchPlan {
        guard !Task.isCancelled else {
            return AppDataBatchPlan(
                targetsByAppID: [:],
                uniqueTargets: [:],
                readIssueAppIDs: [],
                pausedMountDirectories: [],
                sizeCachePolicy: .empty
            )
        }
        readIssues = []
        mountRecordsByPath = [:]
        pausedMountDirectories = []
        recoveryInspection = nil
        volumeStateCache.removeAll(keepingCapacity: true)

        var hasGlobalStoreError = false
        var inspection: ContainerMountStore.Inspection?
        do {
            let loaded = try mountStore.recordsForInspection()
            inspection = loaded
            recoveryInspection = loaded
            if loaded.validationError != nil {
                hasGlobalStoreError = true
            }
        } catch {
            hasGlobalStoreError = true
        }

        let containerBases = ["Library/Containers", "Library/Group Containers"].map {
            homeDir.appendingPathComponent($0).standardizedFileURL
        }
        var mountsByBundleID: [String: [ContainerMountRecord]] = [:]
        var legacyMounts: [ContainerMountRecord] = []
        if let inspection {
            for record in inspection.mounts {
                let url = record.mountPointURL.standardizedFileURL
                let canonical = url.resolvingSymlinksInPath().path
                let insideContainerBase = containerBases.contains { base in
                    let baseCanonical = base.resolvingSymlinksInPath().path
                    return url.path.hasPrefix(base.path + "/") || canonical.hasPrefix(baseCanonical + "/")
                }
                // 路径索引与离线保护不区分目录类型：挂载账本按路径生效，
                // 应用数据页现在也能卷挂载 Application Support 这类非容器目录，
                // 跳过它们会让这些目录失去挂载状态与离线保护。
                mountRecordsByPath[url.path] = record
                mountRecordsByPath[canonical] = record
                if inspection.validationError == nil,
                   !isMountPoint(url) || (try? mountStore.isManuallyUnmounted(record)) == true {
                    pausedMountDirectories.insert(url)
                    pausedMountDirectories.insert(
                        url.deletingLastPathComponent().resolvingSymlinksInPath()
                            .appendingPathComponent(url.lastPathComponent).standardizedFileURL
                    )
                }
                if let bundleID = record.bundleIdentifier, !bundleID.isEmpty {
                    mountsByBundleID[bundleID, default: []].append(record)
                } else if insideContainerBase {
                    // 无归属信息的旧记录仍按容器路径匹配，非容器路径无从归属，跳过。
                    legacyMounts.append(record)
                }
            }
        }

        var linksByBundleID: [String: [ManagedDataLinkRecord]] = [:]
        var legacyLinks: [ManagedDataLinkRecord] = []
        if let inspection {
            for link in inspection.managedLinks {
                if let bundleID = link.bundleIdentifier, !bundleID.isEmpty {
                    linksByBundleID[bundleID, default: []].append(link)
                } else {
                    legacyLinks.append(link)
                }
            }
        }

        let configs = appDataSearchConfigs()
        var containerExactMap: [String: URL] = [:]
        var containerLowerMap: [String: URL] = [:]
        var indexedLocalByType: [DataDirType: [IndexedDirectoryEntry]] = [:]
        var indexedExternalByType: [DataDirType: [IndexedExternalRoot]] = [:]
        var hasRootReadIssue = false

        for config in configs {
            guard !Task.isCancelled else {
                return AppDataBatchPlan(
                    targetsByAppID: [:],
                    uniqueTargets: [:],
                    readIssueAppIDs: [],
                    pausedMountDirectories: pausedMountDirectories,
                    sizeCachePolicy: .empty
                )
            }
            if config.type == .containers {
                let levelOne = indexOneLevelContainers(in: config.localBaseURL, trackRootFailure: &hasRootReadIssue)
                containerExactMap = levelOne.exact
                containerLowerMap = levelOne.lower
                continue
            }
            var configRootFailed = false
            if config.type == .groupContainers {
                indexedLocalByType[config.type] = indexOneLevelDirectories(in: config.localBaseURL, trackRootFailure: &configRootFailed)
            } else {
                indexedLocalByType[config.type] = indexTwoLevels(in: config.localBaseURL, trackRootFailure: &configRootFailed)
            }
            if configRootFailed { hasRootReadIssue = true }
            if config.type != .groupContainers {
                let externalRoots = externalBaseURLs(for: config.localBaseURL, externalRootURL: externalRootURL)
                var externalIndexed: [IndexedExternalRoot] = []
                for extBase in externalRoots {
                    guard !Task.isCancelled else { break }
                    var ignoredFailure = false
                    let entries = indexTwoLevels(in: extBase, trackRootFailure: &ignoredFailure)
                    if !entries.isEmpty {
                        externalIndexed.append(IndexedExternalRoot(baseURL: extBase, entries: entries))
                    }
                }
                indexedExternalByType[config.type] = externalIndexed
            }
        }

        var inspectionCache: [String: (status: String, linkedDestination: URL?)] = [:]
        func cachedInspectItem(at url: URL, type: DataDirType) -> (status: String, linkedDestination: URL?) {
            let key = "\(type.rawValue)|\(url.standardizedFileURL.path)"
            if let cached = inspectionCache[key] { return cached }
            let result = inspectItem(at: url, type: type)
            inspectionCache[key] = result
            return result
        }

        var targetsByAppID: [String: [AppDataMeasurementTarget]] = [:]
        var uniqueTargets: [String: DataDirItem] = [:]
        var readIssueAppIDs: Set<String> = []
        let homePath = homeDir.path
        let canonicalHomePath = homeDir.resolvingSymlinksInPath().path
        let hasGroupContainers = !(indexedLocalByType[.groupContainers] ?? []).isEmpty

        func belongsToHome(_ source: URL, bundleID: String?, recordedBundle: String?) -> Bool {
            let lexical = source.standardizedFileURL.path
            let canonical = source.resolvingSymlinksInPath().path
            guard lexical.hasPrefix(homePath + "/") || canonical.hasPrefix(canonicalHomePath + "/") else { return false }
            if let bundleID, recordedBundle == bundleID { return true }
            guard recordedBundle == nil, let bundleID else { return false }
            let root = homeDir.appendingPathComponent("Library/Containers/" + bundleID).standardizedFileURL.path
            let canonicalRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
            return lexical == root || lexical.hasPrefix(root + "/")
                || canonical == canonicalRoot || canonical.hasPrefix(canonicalRoot + "/")
        }

        for app in apps where !app.isFolder {
            guard !Task.isCancelled else { break }
            let bundleID: String?
            var appHasReadIssue = hasGlobalStoreError || hasRootReadIssue
            switch AppIdentityResolver.resolve(at: app.displayURL) {
            case .success(let resolved):
                bundleID = resolved.bundleIdentifier
            case .failure:
                bundleID = nil
                appHasReadIssue = true
            }

            let appName = app.displayName.replacingOccurrences(of: ".app", with: "")
            let entitledGroups = hasGroupContainers ? applicationGroupsProvider(app.displayURL) : []
            let matchProfile = buildMatchProfile(bundleID: bundleID, appName: appName, entitledGroups: entitledGroups)
            var resultsByPath: [String: DataDirItem] = [:]

            for config in configs {
                guard !Task.isCancelled else { break }
                if config.type == .containers {
                    if let bundleID,
                       let containerURL = containerExactMap[bundleID] ?? containerLowerMap[bundleID.lowercased()] {
                        let itemInspection = cachedInspectItem(at: containerURL, type: .containers)
                        var item = makeAppDataItem(
                            name: containerURL.lastPathComponent,
                            path: containerURL,
                            type: .containers,
                            priority: config.priority,
                            description: config.description,
                            appName: appName
                        )
                        applyInspectionResult(to: &item, inspection: itemInspection, externalRootURL: externalRootURL)
                        resultsByPath[item.id] = item
                    }
                    continue
                }

                if config.type == .groupContainers {
                    if let entries = indexedLocalByType[.groupContainers] {
                        for entry in entries where matchesGroupContainer(
                            folderName: entry.name,
                            bundleID: bundleID,
                            entitledGroups: matchProfile.entitledGroupContainers
                        ) {
                            let itemInspection = cachedInspectItem(at: entry.url, type: .groupContainers)
                            var item = makeAppDataItem(
                                name: entry.name,
                                path: entry.url,
                                type: .groupContainers,
                                priority: config.priority,
                                description: config.description,
                                appName: appName
                            )
                            applyInspectionResult(to: &item, inspection: itemInspection, externalRootURL: externalRootURL)
                            resultsByPath[item.id] = item
                        }
                    }
                    continue
                }

                if let entries = indexedLocalByType[config.type] {
                    var matchedParents = Set<String>()
                    for entry in entries {
                        let isMatch: Bool
                        if entry.depth == 1 {
                            isMatch = matchesCandidateDirectory(
                                name: entry.name,
                                depth: entry.depth,
                                parentName: entry.parentName,
                                profile: matchProfile
                            )
                            if isMatch {
                                matchedParents.insert(entry.url.path)
                            }
                        } else if entry.isSymlink,
                                  let parentPath = entry.parentPath,
                                  matchedParents.contains(parentPath),
                                  isManagedLegacySymlink(at: entry.url, type: config.type) {
                            isMatch = true
                        } else {
                            isMatch = matchesCandidateDirectory(
                                name: entry.name,
                                depth: entry.depth,
                                parentName: entry.parentName,
                                profile: matchProfile
                            )
                        }
                        guard isMatch else { continue }
                        let itemInspection = cachedInspectItem(at: entry.url, type: config.type)
                        var item = makeAppDataItem(
                            name: entry.name,
                            path: entry.url,
                            type: config.type,
                            priority: config.priority,
                            description: config.description,
                            appName: appName
                        )
                        applyInspectionResult(to: &item, inspection: itemInspection, externalRootURL: externalRootURL)
                        resultsByPath[item.id] = item
                    }
                }

                if let externalRoots = indexedExternalByType[config.type] {
                    for extRoot in externalRoots {
                        for entry in extRoot.entries where matchesCandidateDirectory(
                            name: entry.name,
                            depth: entry.depth,
                            parentName: entry.parentName,
                            profile: matchProfile
                        ) {
                            guard let localURL = mapExternalCandidate(entry.url, from: extRoot.baseURL, to: config.localBaseURL) else {
                                continue
                            }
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
                            item.status = DataDirStatus.pendingRelink
                            item.linkedDestination = entry.url.standardizedFileURL
                            resultsByPath[localKey] = item
                        }
                    }
                }
            }

            for specialItem in scanSpecialAssociatedDirs(for: app, bundleID: bundleID, appName: appName, externalRootURL: externalRootURL) {
                resultsByPath[specialItem.id] = specialItem
            }

            if let bundleID {
                let candidateMounts = (mountsByBundleID[bundleID] ?? []) + legacyMounts
                for record in candidateMounts {
                    let url = record.mountPointURL.standardizedFileURL
                    guard belongsToHome(url, bundleID: bundleID, recordedBundle: record.bundleIdentifier),
                          let type = DataDirType(rawValue: record.dataDirType) else { continue }
                    let itemInspection = cachedInspectItem(at: url, type: type)
                    var item = resultsByPath[url.path] ?? makeAppDataItem(
                        name: url.lastPathComponent,
                        path: url,
                        type: type,
                        priority: .critical,
                        description: "容器内部数据目录",
                        appName: appName
                    )
                    applyInspectionResult(to: &item, inspection: itemInspection, externalRootURL: externalRootURL)
                    resultsByPath[item.id] = item
                }

                let candidateLinks = (linksByBundleID[bundleID] ?? []) + legacyLinks
                for link in candidateLinks {
                    let source = URL(fileURLWithPath: link.originalPath).standardizedFileURL
                    guard belongsToHome(source, bundleID: bundleID, recordedBundle: link.bundleIdentifier),
                          let type = DataDirType(rawValue: link.dataDirType) else { continue }
                    let destination = URL(fileURLWithPath: link.destinationPath).standardizedFileURL
                    let itemInspection = cachedInspectItem(at: source, type: type)
                    var item = resultsByPath[source.path] ?? makeAppDataItem(
                        name: source.lastPathComponent,
                        path: source,
                        type: type,
                        priority: .critical,
                        description: "容器内部数据目录",
                        appName: appName
                    )
                    item.hasManagedLinkRecord = true
                    item.linkedDestination = destination
                    if itemInspection.linkedDestination?.standardizedFileURL == destination {
                        applyInspectionResult(to: &item, inspection: (DataDirStatus.linked, destination), externalRootURL: externalRootURL)
                    } else {
                        item.status = itemInspection.status
                    }
                    resultsByPath[item.id] = item
                }
            }

            let roots = deduplicateMeasurementRoots(Array(resultsByPath.values))
            var appTargets: [AppDataMeasurementTarget] = []
            appTargets.reserveCapacity(roots.count)
            for root in roots {
                guard let measurementURL = root.sizeMeasurementURL else { continue }
                let key = "\(measurementURL.standardizedFileURL.path)|\(isMountPoint(measurementURL) ? "mount" : "plain")"
                let isMigrated = DataDirDisplaySizeSummary.isMigratedItem(root)
                appTargets.append(AppDataMeasurementTarget(item: root, isMigrated: isMigrated, measurementKey: key))
                if uniqueTargets[key] == nil {
                    uniqueTargets[key] = root
                } else if DataDirStatus.mountStatuses.contains(root.status), root.status != DataDirStatus.mounted {
                    // 优先保留离线/待解锁挂载状态，避免同键被本地占位覆写。
                    uniqueTargets[key] = root
                }
            }
            targetsByAppID[app.id] = appTargets
            if appHasReadIssue {
                readIssueAppIDs.insert(app.id)
            }
        }

        let sizeCachePolicy = AppDataSizeCachePolicy(
            inspection: inspection,
            pausedMountDirectories: pausedMountDirectories,
            isMountPoint: isMountPoint
        )

        return AppDataBatchPlan(
            targetsByAppID: targetsByAppID,
            uniqueTargets: uniqueTargets,
            readIssueAppIDs: readIssueAppIDs,
            pausedMountDirectories: pausedMountDirectories,
            sizeCachePolicy: sizeCachePolicy
        )
    }

}
