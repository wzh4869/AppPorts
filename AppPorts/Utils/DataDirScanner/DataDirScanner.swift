import Darwin
import Foundation

// MARK: - 数据目录扫描器

actor DataDirScanner {

    static let ignoredRuntimeMetadataSymlinkNames: Set<String> = [
        "RunningChromeVersion",
        "SingletonLock",
        "SingletonCookie",
        "SingletonSocket"
    ]

    let fileManager = FileManager.default
    let homeDir: URL
    let managedLinkMarkerFileName = ".appports-link-metadata.plist"
    let managedLinkMetadataSidecarSuffix = ".appports-link-metadata.plist"
    let managedLinkIdentifier = "com.shimoko.AppPorts"
    let managedLinkSchemaVersion = 1
    let mountStore: ContainerMountStore
    let isMountPoint: @Sendable (URL) -> Bool
    let isVolumeOnlineOverride: (@Sendable (String) -> Bool)?
    let isVolumeLockedOverride: (@Sendable (String) -> Bool)?
    let isSandboxedApplication: @Sendable (URL) -> Bool
    let applicationGroupsProvider: @Sendable (URL) -> [String]
    enum MountRecordScope {
        case allPaths
        case application(bundleID: String?)
    }

    /// 本轮扫描开始时读取一次的挂载记录，避免逐路径重复读文件。
    var mountRecordsByPath: [String: ContainerMountRecord] = [:]
    /// 仅当前应用已核验归属的挂载记录（`bundleID == nil` 时为空，避免离线应用串入其他应用的挂载目录）。
    var ownedMountRecords: [ContainerMountRecord] = []
    var volumeStateCache: [String: DiskUtility.VolumePresenceAndLockState] = [:]
    var recoveryInspection: ContainerMountStore.Inspection?
    var readIssues: [DataDirReadIssue] = []
    var pausedMountDirectories: Set<URL> = []
    let partialWeChatMigrationEnabled: Bool
    let preferredWeChatSplitGroup: PartialWeChatMigrationPolicy.SplitGroup?
    let weChatContainerIdentifier: String

    struct ManagedLinkMetadata: Codable, Sendable {
        let schemaVersion: Int
        let managedBy: String
        let sourcePath: String
        let destinationPath: String
        let dataDirType: String
    }

    init(
        homeDir: URL = URL(fileURLWithPath: NSHomeDirectory()),
        mountStore: ContainerMountStore = .shared,
        partialWeChatMigrationEnabled: Bool = false,
        preferredWeChatSplitGroup: PartialWeChatMigrationPolicy.SplitGroup? = nil,
        weChatContainerIdentifier: String = PartialWeChatMigrationPolicy.bundleIdentifier,
        isMountPoint: @escaping @Sendable (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        isVolumeOnline: (@Sendable (String) -> Bool)? = nil,
        isVolumeLocked: (@Sendable (String) -> Bool)? = nil,
        isSandboxedApplication: @escaping @Sendable (URL) -> Bool = { DataDirScanner.isSandboxedRealApplication($0) },
        applicationGroups: @escaping @Sendable (URL) -> [String] = { DataDirScanner.readApplicationGroups(at: $0) }
    ) {
        self.homeDir = homeDir.standardizedFileURL
        self.mountStore = mountStore
        self.partialWeChatMigrationEnabled = partialWeChatMigrationEnabled
        self.preferredWeChatSplitGroup = preferredWeChatSplitGroup
        self.weChatContainerIdentifier = weChatContainerIdentifier
        self.isMountPoint = isMountPoint
        self.isVolumeOnlineOverride = isVolumeOnline
        self.isVolumeLockedOverride = isVolumeLocked
        self.isSandboxedApplication = isSandboxedApplication
        self.applicationGroupsProvider = applicationGroups
    }

    /// 读取真实应用签名的 `com.apple.security.application-groups` 授权列表。
    static func readApplicationGroups(at appURL: URL) -> [String] {
        guard let realURL = try? CodeSigner.resolveAppURL(at: appURL),
              let inspection = try? SignatureInspector.inspect(at: realURL) else {
            return []
        }
        return inspection.applicationGroups
    }

    /// 解析入口到真实应用后读取 entitlements；找不到真实应用时按非沙盒处理，
    /// 后续的重签名与挂载入口会各自再做校验。
    static func isSandboxedRealApplication(_ appURL: URL) -> Bool {
        guard let realURL = try? CodeSigner.resolveAppURL(at: appURL) else { return false }
        return CodeSigner.isSandboxed(at: realURL)
    }

    /// 关联应用是否为沙盒应用。沙盒应用迁移数据后不能重签名。
    /// 容器目录本身是否需要挂载迁移不看这个值：见 `scanLibraryDirs` 中的统一规则。
    func isSandboxed(_ app: AppItem) -> Bool {
        guard !app.isFolder else { return false }
        return isSandboxedApplication(app.displayURL)
    }

    /// 供测试校验清单约束（例如外部目录名不得重复），不参与运行时行为。
    static var knownDotFolderRelativePaths: [String] {
        knownDotFolders.map(\.relativePath)
    }

    /// 本轮扫描判定为「挂载暂停」的目录（卷未挂载或用户手动卸载）。
    ///
    /// 工具目录页据此跳过大小统计，并为只读占位生成可忽略的读问题；
    /// 容器数据页走 `AppDataBatchPlan` 自带的同名集合。
    func pausedMountDirectoriesSnapshot() -> Set<URL> {
        pausedMountDirectories
    }

    /// 遍历内置工具目录清单，返回本机存在或外置槽位可接回的目录状态列表（不含体积测算）。
    func scanKnownDotFolders(externalRootURL: URL? = nil) -> [DataDirItem] {
        let scanID = AppLogger.shared.makeOperationID(prefix: "scanner-dot-folders")
        AppLogger.shared.logContext(
            "DataDirScanner 开始扫描工具目录",
            details: [
                ("scan_id", scanID),
                ("known_count", String(Self.knownDotFolders.count)),
                ("external_root", externalRootURL?.path)
            ],
            level: "TRACE"
        )
        refreshMountRecords(scope: .allPaths)
        volumeStateCache.removeAll(keepingCapacity: true)

        let migratedLegacyItems = Self.legacyMigratedDotFolders
            .compactMap { evaluateKnownDotFolder($0, externalRootURL: externalRootURL) }
            .filter { item in
                guard item.status != DataDirStatus.parentRestricted else { return false }
                return item.status != DataDirStatus.local
                    || item.hasManagedLinkRecord
                    || item.hasMountTransferRecord
                    || item.recoveryOperationID != nil
            }
        let migratedLegacyPaths = migratedLegacyItems.map { $0.path.standardizedFileURL.path }

        let activeItems = Self.knownDotFolders
            .compactMap { evaluateKnownDotFolder($0, externalRootURL: externalRootURL) }
            .map { item -> DataDirItem in
                guard item.status == DataDirStatus.local else { return item }
                let parentPath = item.path.standardizedFileURL.path
                let hasMigratedLegacyChild = migratedLegacyPaths.contains { legacyPath in
                    DataPathTopology.relationship(parentPath, legacyPath) == .ancestor
                }
                guard hasMigratedLegacyChild else { return item }
                var blocked = item
                blocked.isMigratable = false
                blocked.nonMigratableReason = "该目录下存在已迁移的子目录，请先还原后再迁移根目录".localized
                blocked.symlinkMigrationBlockedReason = nil
                return blocked
            }

        let sortedResults = (activeItems + migratedLegacyItems)
            .sorted { $0.priority < $1.priority }

        AppLogger.shared.logContext(
            "DataDirScanner 完成工具目录扫描",
            details: [
                ("scan_id", scanID),
                ("result_count", String(sortedResults.count)),
                ("statuses", Dictionary(grouping: sortedResults, by: \.status).map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ", "))
            ],
            level: "TRACE"
        )
        return sortedResults
    }

    private func evaluateKnownDotFolder(_ entry: KnownDotFolder, externalRootURL: URL?) -> DataDirItem? {
        let targetURL = homeDir.appendingPathComponent(entry.relativePath)
        var item = DataDirItem(
            name: entry.name.localized,
            path: targetURL,
            type: .dotFolder,
            priority: entry.priority,
            description: entry.description.localized,
            associatedAppName: entry.associatedAppNames.first,
            associatedBundleIdentifier: entry.associatedAppBundleIdentifiers.first,
            isMigratable: entry.isMigratable,
            nonMigratableReason: entry.nonMigratableReason?.localized
        )

        if Self.usageOnlyToolFolders.contains(where: { $0.relativePath == entry.relativePath }) {
            // Never inspect an existing link as an invitation to adopt or restore it.
            var info = stat()
            guard DataOperationSafety.redirectedAncestor(of: targetURL, below: homeDir, isMountPoint: isMountPoint) == nil,
                  lstat(targetURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  !isMountPoint(targetURL), mountRecord(for: targetURL) == nil else { return nil }
            item.isUsageOnlyTool = true
            return item
        }

        let entryExists = directoryExistsOrIsSymlink(at: targetURL)
        if entryExists || mountRecord(for: targetURL) != nil {
            let inspection = inspectItem(at: targetURL, type: .dotFolder)
            applyInspectionResult(to: &item, inspection: inspection, externalRootURL: externalRootURL)
            if item.canRestore {
                return item
            }
        }

        if let parent = DataOperationSafety.redirectedAncestor(of: targetURL, below: homeDir, isMountPoint: isMountPoint) {
            // An indexed copy can still require recovery when the local entry is missing.
            let indexedLink = recoveryInspection.flatMap { inspection in
                inspection.validationError == nil ? inspection.managedLinks.first { $0.originalPath == item.id } : nil
            }
            guard entryExists || indexedLink != nil else { return nil }
            item.status = DataDirStatus.parentRestricted
            item.isMigratable = false
            item.nonMigratableReason = parent.localizedReason(relativeTo: homeDir)
            item.hasManagedLinkRecord = indexedLink != nil
            item.linkedDestination = indexedLink.map { URL(fileURLWithPath: $0.destinationPath) }
            return item
        }

        if entryExists {
            if item.isMigratable, item.status == DataDirStatus.local {
                if let blockedReason = entry.symlinkMigrationBlockedReason {
                    item.symlinkMigrationBlockedReason = blockedReason.localized
                } else if entry.checksEscapingRelativeSymlinks,
                          Self.hasEscapingRelativeSymlink(in: targetURL) {
                    item.symlinkMigrationBlockedReason = "该目录包含指向相邻目录的相对链接，仅支持挂载迁移".localized
                }
            }
            return item
        }

        if fileManager.fileExists(atPath: targetURL.path) {
            return nil
        }

        if entry.isMigratable,
           entry.symlinkMigrationBlockedReason == nil,
           let externalRootURL,
           let externalPath = ExternalDirectoryNaming.findExistingItemPath(
               itemName: item.path.lastPathComponent,
               for: .tools,
               externalRoot: externalRootURL
           ) {
            item.status = DataDirStatus.pendingRelink
            item.linkedDestination = externalPath
            return item
        }

        return nil
    }

    /// 检查目录内是否存在指向目录外部的相对符号链接（例如 `.local/bin/tool -> ../share/...`）。
    ///
    /// 这类目录若通过「符号链接迁移」搬到外置槽位，相对路径会在迁移前后指向不同目标而被 `TreeCopySession` 拦截；
    /// 保留原路径的「挂载迁移」不受影响。只检查实际目录、不跟随符号链接深入子目录。
    static func hasEscapingRelativeSymlink(in root: URL) -> Bool {
        let canonicalRootURL = root.deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .appendingPathComponent(root.lastPathComponent)
            .standardizedFileURL
        let canonicalRootPath = canonicalRootURL.path

        var rootStat = stat()
        guard lstat(canonicalRootPath, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return false
        }

        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: canonicalRootURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return false
        }

        for case let entryURL as URL in enumerator {
            let entryStandardized = entryURL.standardizedFileURL
            if entryStandardized.deletingLastPathComponent().path == canonicalRootPath,
               entryStandardized.lastPathComponent == ".appports-link-metadata.plist" {
                continue
            }

            var entryStat = stat()
            guard lstat(entryStandardized.path, &entryStat) == 0,
                  (entryStat.st_mode & S_IFMT) == S_IFLNK else {
                continue
            }
            enumerator.skipDescendants()

            guard let rawTarget = try? fm.destinationOfSymbolicLink(atPath: entryStandardized.path),
                  !rawTarget.isEmpty,
                  !rawTarget.hasPrefix("/") else {
                continue
            }

            let resolvedTarget = URL(
                fileURLWithPath: rawTarget,
                relativeTo: entryStandardized.deletingLastPathComponent()
            ).standardizedFileURL.path

            if resolvedTarget != canonicalRootPath && !resolvedTarget.hasPrefix(canonicalRootPath + "/") {
                return true
            }
        }

        return false
    }

}
