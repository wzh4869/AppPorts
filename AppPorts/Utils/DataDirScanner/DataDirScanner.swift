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

    // MARK: - 内置已知 dotFolder 列表

    /// 供测试校验清单约束（例如外部目录名不得重复），不参与运行时行为。
    static var knownDotFolderRelativePaths: [String] {
        knownDotFolders.map(\.relativePath)
    }


    // MARK: - 公共 API

    /// 扫描所有内置已知 dotFolder
    /// 本轮扫描判定为「挂载暂停」的目录（卷未挂载或用户手动卸载）。
    ///
    /// 工具目录页据此跳过大小统计，并为只读占位生成可忽略的读问题；
    /// 容器数据页走 `AppDataBatchPlan` 自带的同名集合。
    func pausedMountDirectoriesSnapshot() -> Set<URL> {
        pausedMountDirectories
    }

    /// 扫描所有内置已知 dotFolder
    ///
    /// 过滤掉不存在的目录，检测每个目录的链接状态。
    ///
    /// - Returns: 存在于磁盘上的已知 dotFolder 列表（未计算大小）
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
        var results: [DataDirItem] = []

        for known in Self.knownDotFolders {
            let fullPath = homeDir.appendingPathComponent(known.relativePath)

            var item = DataDirItem(
                name: known.name.localized,
                path: fullPath,
                type: .dotFolder,
                priority: known.priority,
                description: known.description.localized,
                isMigratable: known.isMigratable,
                nonMigratableReason: known.nonMigratableReason?.localized,
                isMigrationDiscouraged: known.isMigrationDiscouraged
            )

            let entryExists = directoryExistsOrIsSymlink(at: fullPath)
            if entryExists || mountRecord(for: fullPath) != nil {
                let inspection = inspectItem(at: fullPath, type: .dotFolder)
                applyInspectionResult(to: &item, inspection: inspection, externalRootURL: externalRootURL)
                if item.canRestore {
                    results.append(item)
                    continue
                }
            }

            if let parent = DataOperationSafety.redirectedAncestor(of: fullPath, below: homeDir, isMountPoint: isMountPoint) {
                // An indexed copy can still require recovery when the local entry is missing.
                let indexedLink = recoveryInspection.flatMap { inspection in
                    inspection.validationError == nil ? inspection.managedLinks.first { $0.originalPath == item.id } : nil
                }
                if entryExists || indexedLink != nil {
                    item.status = DataDirStatus.parentRestricted
                    item.isMigratable = false
                    item.nonMigratableReason = parent.localizedReason(relativeTo: homeDir)
                    item.hasManagedLinkRecord = indexedLink != nil
                    item.linkedDestination = indexedLink.map { URL(fileURLWithPath: $0.destinationPath) }
                    results.append(item)
                }
                continue
            }

            if entryExists {
                if known.checksEscapingRelativeSymlinks,
                   item.isMigratable,
                   item.status == DataDirStatus.local,
                   Self.hasEscapingRelativeSymlink(in: fullPath) {
                    item.symlinkMigrationBlockedReason = "该目录包含指向相邻目录的相对链接，仅支持挂载迁移".localized
                }
                results.append(item)
                continue
            }

            if fileManager.fileExists(atPath: fullPath.path) {
                continue
            }

            if let externalRootURL {
                if let externalPath = ExternalDirectoryNaming.findExistingItemPath(
                    itemName: item.path.lastPathComponent,
                    for: .tools,
                    externalRoot: externalRootURL
                ) {
                    item.status = "待接回"
                    item.linkedDestination = externalPath
                    results.append(item)
                }
            }
        }

        let sortedResults = results.sorted { $0.priority < $1.priority }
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
