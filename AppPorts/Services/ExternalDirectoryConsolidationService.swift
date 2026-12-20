//
//  ExternalDirectoryConsolidationService.swift
//  AppPorts
//

import AppKit
import Foundation

/// 预检并逐项安全归并外置存储上的旧专属目录（工具目录、快捷方式目录、其他应用数据目录）
/// 到当前在设置中配置的目标目录名称。
struct ExternalDirectoryConsolidationService: Sendable {
    struct InspectionToken: Equatable, Sendable {
        let generation: Int
        let externalRootPath: String
        let targetNames: [ExternalDirectorySlot: String]

        static func capture(
            generation: Int,
            externalRootPath: String,
            defaults: UserDefaults = .standard
        ) -> InspectionToken {
            var targets: [ExternalDirectorySlot: String] = [:]
            for slot in ExternalDirectorySlot.allCases {
                targets[slot] = ExternalDirectoryNaming.targetDirectoryName(for: slot, defaults: defaults)
            }
            return InspectionToken(
                generation: generation,
                externalRootPath: externalRootPath,
                targetNames: targets
            )
        }

        func isCurrent(
            generation: Int,
            externalRootPath: String,
            defaults: UserDefaults = .standard
        ) -> Bool {
            guard self.generation == generation,
                  self.externalRootPath == externalRootPath else {
                return false
            }
            return self == InspectionToken.capture(
                generation: generation,
                externalRootPath: externalRootPath,
                defaults: defaults
            )
        }
    }

    struct LinkCandidate: Identifiable, Equatable, Sendable {
        let id: String
        let displayName: String
        let slot: ExternalDirectorySlot
        let type: DataDirType
        let localPath: URL
        let currentExternalPath: URL
        let targetExternalPath: URL
        let associatedAppName: String?
        let bundleIdentifier: String?
        let runningAppName: String?
    }

    struct ConsolidationPlan: Equatable, Sendable {
        let externalRoot: URL
        let readyLinks: [LinkCandidate]
        let runningLinks: [LinkCandidate]
        let shortcutItemCount: Int
        let legacyDirectories: [URL]
        let emptyLegacyDirectories: [URL]

        var hasWork: Bool {
            !readyLinks.isEmpty || !runningLinks.isEmpty || shortcutItemCount > 0 || !emptyLegacyDirectories.isEmpty
        }

        var allLinks: [LinkCandidate] {
            readyLinks + runningLinks
        }
    }

    struct ConsolidationReport: Equatable, Sendable {
        let movedLinksCount: Int
        let movedShortcutsCount: Int
        let skippedRunning: [LinkCandidate]
        let failedItems: [String]
        let cleanedOldDirectories: [URL]
        let retainedOldDirectories: [URL]

        var summaryMessage: String {
            var parts: [String] = []
            if movedLinksCount > 0 {
                parts.append("已整理 %lld 个数据目录".localizedFormat(Int64(movedLinksCount)))
            }
            if movedShortcutsCount > 0 {
                parts.append("已迁移 %lld 个快捷方式".localizedFormat(Int64(movedShortcutsCount)))
            }
            if !cleanedOldDirectories.isEmpty {
                parts.append("已清理 %lld 个空旧目录".localizedFormat(Int64(cleanedOldDirectories.count)))
            }
            if !skippedRunning.isEmpty {
                let names = skippedRunning.map { $0.runningAppName ?? $0.displayName }.joined(separator: "、")
                parts.append(String(format: "已跳过 %lld 个正在运行的关联应用（%@），关闭后可再次整理。".localized, Int64(skippedRunning.count), names))
            }
            if !failedItems.isEmpty {
                parts.append("有 %lld 项未能整理，已保留原样。".localizedFormat(Int64(failedItems.count)))
            }
            if parts.isEmpty {
                return "没有需要整理的旧目录。".localized
            }
            return parts.joined(separator: "\n")
        }
    }

    let homeDir: URL
    let mountStore: ContainerMountStore
    let mover: DataDirMover
    let runningApplicationsProvider: @Sendable () -> [AppRunningState.RunningApplication]
    let customDirConfigsProvider: (@Sendable () -> [CustomDirConfig])?

    init(
        homeDir: URL = URL(fileURLWithPath: NSHomeDirectory()),
        mountStore: ContainerMountStore = .shared,
        mover: DataDirMover? = nil,
        runningApplicationsProvider: (@Sendable () -> [AppRunningState.RunningApplication])? = nil,
        customDirConfigsProvider: (@Sendable () -> [CustomDirConfig])? = nil
    ) {
        self.homeDir = homeDir.standardizedFileURL
        self.mountStore = mountStore
        self.mover = mover ?? DataDirMover(homeDir: self.homeDir, store: mountStore)
        self.runningApplicationsProvider = runningApplicationsProvider ?? {
            NSWorkspace.shared.runningApplications.map {
                AppRunningState.RunningApplication(bundleURL: $0.bundleURL, bundleIdentifier: $0.bundleIdentifier)
            }
        }
        self.customDirConfigsProvider = customDirConfigsProvider
    }

    /// 扫描指定外置根目录下需要归并的旧目录与具体受管条目（只读，不改写任何文件）。
    func inspect(
        externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) async -> ConsolidationPlan {
        let root = externalRoot.standardizedFileURL
        var isDir = ObjCBool(false)
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            return ConsolidationPlan(
                externalRoot: root,
                readyLinks: [],
                runningLinks: [],
                shortcutItemCount: 0,
                legacyDirectories: [],
                emptyLegacyDirectories: []
            )
        }

        let runningSnapshot = AppRunningState.Snapshot(applications: runningApplicationsProvider())
        let customConfigs = customDirConfigsProvider?() ?? CustomDirConfig.loadSavedConfigs(defaults: defaults)
        let shortcutInspection = AppDataShortcutService.inspectLegacyShortcuts(
            in: root,
            defaults: defaults,
            fileManager: fileManager
        )

        var legacyDirsSet = Set(shortcutInspection.legacyDirectories.map(\.standardizedFileURL))
        var emptyLegacyDirsSet = Set(shortcutInspection.emptyLegacyDirectories.map(\.standardizedFileURL))
        var candidatesByLocalPath: [String: LinkCandidate] = [:]

        // 1. 从受管软链持久化记录收集（覆盖 .dotFolder 与 .custom）。
        let managedLinks = (try? mountStore.managedLinks()) ?? []
        for record in managedLinks {
            guard let type = DataDirType(rawValue: record.dataDirType),
                  let slot = ExternalDirectorySlot.slot(for: type) else {
                continue
            }
            let localURL = URL(fileURLWithPath: record.originalPath).standardizedFileURL
            let targetDirName = ExternalDirectoryNaming.targetDirectoryName(for: slot, defaults: defaults)
            guard let resolvedCurrent = resolveLocalSymlinkTarget(at: localURL, fileManager: fileManager) else {
                continue
            }
            // 侧边栏「目录迁移」页记录借用了 .custom 类型，但其外部基目录由 CustomDirConfig 单独维护；
            // 不得将其作为 AppPorts_Custom 槽位旧目录搬走，否则会使 CustomDirScanner 报目标冲突。
            if slot == .custom,
               CustomDirConfig.matchesSavedConfig(
                   localPath: localURL,
                   destinationPath: resolvedCurrent,
                   configs: customConfigs
               ) || CustomDirConfig.matchesSavedConfig(
                   localPath: localURL,
                   destinationPath: URL(fileURLWithPath: record.destinationPath),
                   configs: customConfigs
               ) {
                continue
            }
            guard isInsideLegacySlotDirectory(
                      destination: resolvedCurrent,
                      slot: slot,
                      targetName: targetDirName,
                      externalRoot: root,
                      defaults: defaults,
                      fileManager: fileManager
                  ) else {
                continue
            }

            let targetExternalPath = root
                .appendingPathComponent(targetDirName)
                .appendingPathComponent(localURL.lastPathComponent)
                .standardizedFileURL
            let runningName = matchingRunningName(
                localPath: localURL,
                bundleIdentifier: record.bundleIdentifier,
                appName: record.appName,
                snapshot: runningSnapshot
            )
            candidatesByLocalPath[localURL.path] = LinkCandidate(
                id: localURL.path,
                displayName: record.appName.isEmpty ? localURL.lastPathComponent : record.appName,
                slot: slot,
                type: type,
                localPath: localURL,
                currentExternalPath: resolvedCurrent,
                targetExternalPath: targetExternalPath,
                associatedAppName: record.appName,
                bundleIdentifier: record.bundleIdentifier,
                runningAppName: runningName
            )
            legacyDirsSet.insert(resolvedCurrent.deletingLastPathComponent().standardizedFileURL)
        }

        // 2. 从工具目录扫描收集（兼容没有 ManagedDataLinkRecord 的早期受管软链）。
        let scanner = DataDirScanner(homeDir: homeDir, mountStore: mountStore)
        let dotItems = await scanner.scanKnownDotFolders(externalRootURL: root)
        let toolsTargetName = ExternalDirectoryNaming.targetDirectoryName(for: .tools, defaults: defaults)
        for item in dotItems where item.status == DataDirStatus.linked {
            let localURL = item.path.standardizedFileURL
            if candidatesByLocalPath[localURL.path] != nil { continue }
            guard let linkedDest = item.linkedDestination?.standardizedFileURL,
                  isInsideLegacySlotDirectory(
                      destination: linkedDest,
                      slot: .tools,
                      targetName: toolsTargetName,
                      externalRoot: root,
                      defaults: defaults,
                      fileManager: fileManager
                  ) else {
                continue
            }

            let targetExternalPath = root
                .appendingPathComponent(toolsTargetName)
                .appendingPathComponent(localURL.lastPathComponent)
                .standardizedFileURL
            let runningName = matchingRunningName(
                localPath: localURL,
                bundleIdentifier: item.associatedBundleIdentifier,
                appName: item.associatedAppName,
                snapshot: runningSnapshot
            )
            candidatesByLocalPath[localURL.path] = LinkCandidate(
                id: localURL.path,
                displayName: item.name,
                slot: .tools,
                type: .dotFolder,
                localPath: localURL,
                currentExternalPath: linkedDest,
                targetExternalPath: targetExternalPath,
                associatedAppName: item.associatedAppName,
                bundleIdentifier: item.associatedBundleIdentifier,
                runningAppName: runningName
            )
            legacyDirsSet.insert(linkedDest.deletingLastPathComponent().standardizedFileURL)
        }

        // 3. 检查非目标的旧 tools/custom 目录中是否有已经搬空但尚未清理的空壳目录。
        for slot in [ExternalDirectorySlot.tools, .custom] {
            let legacyCandidates = ExternalDirectoryNaming.legacyExistingDirectories(
                for: slot,
                externalRoot: root,
                defaults: defaults,
                fileManager: fileManager
            )

            for legacyDir in legacyCandidates {
                let standardized = legacyDir.standardizedFileURL
                let referencedByCustomDirConfig = slot == .custom && customConfigs.contains { config in
                    config.externalBaseURL.path == standardized.path
                        || ExternalDirectoryNaming.isSamePhysicalDirectory(config.externalBaseURL, standardized)
                }
                guard !referencedByCustomDirConfig else { continue }
                if !legacyDirsSet.contains(standardized),
                   isOnlyAuxiliaryFilesOrEmpty(standardized, fileManager: fileManager) {
                    emptyLegacyDirsSet.insert(standardized)
                }
            }
        }

        let sortedCandidates = candidatesByLocalPath.values.sorted { $0.displayName < $1.displayName }
        let readyLinks = sortedCandidates.filter { $0.runningAppName == nil }
        let runningLinks = sortedCandidates.filter { $0.runningAppName != nil }

        return ConsolidationPlan(
            externalRoot: root,
            readyLinks: readyLinks,
            runningLinks: runningLinks,
            shortcutItemCount: shortcutInspection.itemCount,
            legacyDirectories: legacyDirsSet.sorted { $0.path < $1.path },
            emptyLegacyDirectories: emptyLegacyDirsSet.sorted { $0.path < $1.path }
        )
    }

    /// 按预检计划逐项执行安全归并。
    func consolidate(
        plan: ConsolidationPlan,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        progressHandler: FileCopier.ProgressHandler? = nil
    ) async -> ConsolidationReport {
        var movedLinksCount = 0
        var movedShortcutsCount = 0
        var skippedRunning: [LinkCandidate] = plan.runningLinks
        var failedItems: [String] = []
        var cleanedOldDirectories: [URL] = []
        var retainedOldDirectories: [URL] = []

        let legacyShortcutDirs = ExternalDirectoryNaming.legacyExistingDirectories(
            for: .shortcuts,
            externalRoot: plan.externalRoot,
            defaults: defaults,
            fileManager: fileManager
        )
        let hasEmptyLegacyShortcutsDir = plan.emptyLegacyDirectories.contains { dir in
            legacyShortcutDirs.contains { ExternalDirectoryNaming.isSamePhysicalDirectory($0, dir) }
        }

        if plan.shortcutItemCount > 0 || hasEmptyLegacyShortcutsDir {
            let shortcutReport = AppDataShortcutService.relocateShortcuts(
                in: plan.externalRoot,
                defaults: defaults,
                fileManager: fileManager
            )
            movedShortcutsCount = shortcutReport.movedCount
            failedItems.append(contentsOf: shortcutReport.failedItems)
            cleanedOldDirectories.append(contentsOf: shortcutReport.cleanedDirectories)
            retainedOldDirectories.append(contentsOf: shortcutReport.retainedDirectories)
        }

        for candidate in plan.readyLinks {
            if Task.isCancelled { break }
            let latestSnapshot = AppRunningState.Snapshot(applications: runningApplicationsProvider())
            if let runningName = matchingRunningName(
                localPath: candidate.localPath,
                bundleIdentifier: candidate.bundleIdentifier,
                appName: candidate.associatedAppName,
                snapshot: latestSnapshot
            ) {
                let updatedCandidate = LinkCandidate(
                    id: candidate.id,
                    displayName: candidate.displayName,
                    slot: candidate.slot,
                    type: candidate.type,
                    localPath: candidate.localPath,
                    currentExternalPath: candidate.currentExternalPath,
                    targetExternalPath: candidate.targetExternalPath,
                    associatedAppName: candidate.associatedAppName,
                    bundleIdentifier: candidate.bundleIdentifier,
                    runningAppName: runningName
                )
                skippedRunning.append(updatedCandidate)
                continue
            }

            do {
                _ = try await mover.normalizeManagedLinkAndComplete(
                    localPath: candidate.localPath,
                    currentExternalPath: candidate.currentExternalPath,
                    normalizedExternalPath: candidate.targetExternalPath,
                    expectedRoot: plan.externalRoot,
                    sourceType: candidate.type,
                    progressHandler: progressHandler
                )
                movedLinksCount += 1
            } catch let error as DataOperationSafety.Failure {
                switch error {
                case .occupied, .writers:
                    skippedRunning.append(candidate)
                default:
                    failedItems.append("\(candidate.displayName): \(error.localizedDescription)")
                }
            } catch {
                failedItems.append("\(candidate.displayName): \(error.localizedDescription)")
            }
        }

        // 清理已搬空的 tools / custom 旧目录与原本就是空壳的旧目录（shortcuts 已在 relocateShortcuts 处理）。
        let candidateCleanupDirs = Set(plan.legacyDirectories + plan.emptyLegacyDirectories)
            .subtracting(Set(cleanedOldDirectories + retainedOldDirectories))
            .sorted { $0.path < $1.path }

        for dir in candidateCleanupDirs {
            let slotForDir = ExternalDirectorySlot.allCases.first { slot in
                let targetDir = plan.externalRoot.appendingPathComponent(
                    ExternalDirectoryNaming.targetDirectoryName(for: slot, defaults: defaults)
                )
                return !ExternalDirectoryNaming.isSamePhysicalDirectory(dir, targetDir)
                    && ExternalDirectoryNaming.legacyExistingDirectories(
                        for: slot,
                        externalRoot: plan.externalRoot,
                        defaults: defaults,
                        fileManager: fileManager
                    ).contains { ExternalDirectoryNaming.isSamePhysicalDirectory($0, dir) }
            }
            guard slotForDir != nil else { continue }

            if ExternalDirectoryReadmeService.removeDirectoryIfOnlyManagedAuxiliaryFiles(dir, fileManager: fileManager) {
                cleanedOldDirectories.append(dir)
            } else {
                retainedOldDirectories.append(dir)
            }
        }

        return ConsolidationReport(
            movedLinksCount: movedLinksCount,
            movedShortcutsCount: movedShortcutsCount,
            skippedRunning: skippedRunning,
            failedItems: failedItems,
            cleanedOldDirectories: cleanedOldDirectories,
            retainedOldDirectories: retainedOldDirectories
        )
    }

    // MARK: - 私有

    private func resolveLocalSymlinkTarget(at localURL: URL, fileManager: FileManager) -> URL? {
        guard let rawTarget = try? fileManager.destinationOfSymbolicLink(atPath: localURL.path) else {
            return nil
        }
        return URL(fileURLWithPath: rawTarget, relativeTo: localURL.deletingLastPathComponent()).standardizedFileURL
    }

    private func isInsideLegacySlotDirectory(
        destination: URL,
        slot: ExternalDirectorySlot,
        targetName: String,
        externalRoot: URL,
        defaults: UserDefaults,
        fileManager: FileManager
    ) -> Bool {
        let parentDir = destination.deletingLastPathComponent().standardizedFileURL
        let targetDir = externalRoot.standardizedFileURL.appendingPathComponent(targetName)
        guard parentDir.lastPathComponent != targetName,
              !ExternalDirectoryNaming.isSamePhysicalDirectory(parentDir, targetDir) else {
            return false
        }

        let validLegacyParents = ExternalDirectoryNaming.legacyExistingDirectories(
            for: slot,
            externalRoot: externalRoot,
            defaults: defaults,
            fileManager: fileManager
        )

        return validLegacyParents.contains { ExternalDirectoryNaming.isSamePhysicalDirectory($0, parentDir) }
    }

    private func matchingRunningName(
        localPath: URL,
        bundleIdentifier: String?,
        appName: String?,
        snapshot: AppRunningState.Snapshot
    ) -> String? {
        if let bundleIdentifier,
           !bundleIdentifier.isEmpty,
           snapshot.identifiers.contains(bundleIdentifier) {
            return appName?.isEmpty == false ? appName : bundleIdentifier
        }
        let standardized = localPath.standardizedFileURL.path
        if let entry = DataDirScanner.allKnownDotFoldersForMetadata.first(where: {
            homeDir.appendingPathComponent($0.relativePath).standardizedFileURL.path == standardized
        }) {
            for (index, id) in entry.associatedAppBundleIdentifiers.enumerated() where snapshot.identifiers.contains(id) {
                if index < entry.associatedAppNames.count, !entry.associatedAppNames[index].isEmpty {
                    return entry.associatedAppNames[index]
                }
                return entry.associatedAppNames.first ?? appName ?? id
            }
        }
        return nil
    }

    private func isOnlyAuxiliaryFilesOrEmpty(_ directory: URL, fileManager: FileManager) -> Bool {
        guard let children = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return false
        }
        return children.allSatisfy { child in
            child.lastPathComponent == ".DS_Store"
                || ExternalDirectoryReadmeService.isManagedReadme(at: child, fileManager: fileManager)
        }
    }
}
