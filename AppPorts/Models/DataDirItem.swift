import Foundation

/// 标识数据目录的来源分类。
///
/// `rawValue` 已写入历史挂载台账、任务记录与链接元数据中，属于持久化键，不可随意改名。
enum DataDirType: String, CaseIterable, Sendable {
    case applicationSupport = "Application Support"
    case preferences = "Preferences"
    case containers = "Containers"
    case groupContainers = "Group Containers"
    case caches = "Caches"
    case webKit = "WebKit"
    case httpStorages = "HTTPStorages"
    case applicationScripts = "Application Scripts"
    case logs = "Logs"
    case savedState = "Saved State"
    case dotFolder = "工具目录"
    case custom = "自定义"

    /// 历史上直接沿用 `rawValue` 拼出的旧版外置目录名。
    ///
    /// `dotFolder` / `custom` 的 `rawValue` 是中文，是持久化记录（`container-mounts.plist`、
    /// `migration-task-history.json`、`ManagedDataLinkRecord.dataDirType`）的稳定标识，
    /// 必须保持不变，同时作为兼容旧版外置目录的兜底候选名。
    var legacyExternalDirectoryName: String { rawValue }

    /// 当前版本默认使用的外置目录名。
    ///
    /// 由 `ExternalDirectoryNaming` 接管的专属目录默认规范化为 `AppPorts_xxx`，
    /// 其余 `~/Library` 类型继续使用其原生英文目录名（等于 `rawValue`）。
    var defaultExternalDirectoryName: String {
        ExternalDirectorySlot.slot(for: self)?.defaultName ?? rawValue
    }

    private var presentation: (icon: String, title: String) {
        switch self {
        case .applicationSupport: ("doc.fill", "Application Support".localized)
        case .preferences:        ("slider.horizontal.3", "Preferences".localized)
        case .containers:         ("shippingbox.fill", "Containers".localized)
        case .groupContainers:    ("square.grid.2x2.fill", "Group Containers".localized)
        case .caches:             ("arrow.2.circlepath", "Caches".localized)
        case .webKit:             ("globe", "WebKit".localized)
        case .httpStorages:       ("network", "HTTPStorages".localized)
        case .applicationScripts: ("scroll.fill", "Application Scripts".localized)
        case .logs:               ("text.justify.left", "Logs".localized)
        case .savedState:         ("clock.arrow.circlepath", "Saved State".localized)
        case .dotFolder:          ("wrench.fill", "工具目录".localized)
        case .custom:             ("folder.badge.plus", "自定义".localized)
        }
    }

    /// 列表行与筛选器展示用 SF Symbol 名称。
    var icon: String { presentation.icon }

    var localizedTitle: String { presentation.title }
}

/// 数据目录迁移建议等级，按重要性从高到低排序。
enum DataDirPriority: String, CaseIterable, Sendable, Comparable {
    case critical = "重要"
    case recommended = "推荐"
    case optional = "可选"

    private var sortRank: Int {
        switch self {
        case .critical: 0
        case .recommended: 1
        case .optional: 2
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    var localizedTitle: String {
        switch self {
        case .critical:
            "重要".localized
        case .recommended:
            "推荐".localized
        case .optional:
            "可选".localized
        }
    }
}

enum DataDirStatus {
    static let local = "本地"
    static let linked = "已链接"
    static let needsNormalization = "待规范"
    static let existingSymlink = "现有软链"
    static let pendingRelink = "待接回"
    static let missing = "未找到"
    static let parentRestricted = "不可迁移"
    static let pendingCompletion = "待完成"
    static let restored = "已还原到本地"
    /// 挂载迁移：外置卷已挂载在原目录上
    static let mounted = "已挂载"
    /// 挂载迁移：外置卷在线但尚未挂载
    static let pendingMount = "待挂载"
    static let mountPaused = "自动挂载已暂停"
    static let waitingForUnlock = "等待解锁"
    /// 挂载迁移：找不到外置卷（外部存储未连接或卷已删除）
    static let volumeMissing = "卷丢失"
    static let processing = "处理中"
    static let queued = "等待中"
    static let taskPaused = "已暂停"

    /// 由挂载迁移管理的三种状态
    static let mountStatuses: Set<String> = [mounted, pendingMount, waitingForUnlock, volumeMissing]

    static func localized(_ status: String) -> String {
        switch status {
        case local:
            return "本地".localized
        case linked:
            return "已链接".localized
        case needsNormalization:
            return "待规范".localized
        case existingSymlink:
            return "现有软链".localized
        case "用户目录入口":
            return "用户目录入口".localized
        case pendingRelink:
            return "待接回".localized
        case missing:
            return "未找到".localized
        case parentRestricted:
            return "不可迁移".localized
        case pendingCompletion:
            return "待完成".localized
        case restored:
            return "已还原到本地".localized
        case mounted:
            return "已挂载".localized
        case waitingForUnlock:
            return "等待解锁".localized
        case mountPaused:
            return "自动挂载已暂停".localized
        case pendingMount:
            return "待挂载".localized
        case volumeMissing:
            // 最常见的原因只是外部存储没接上；「卷丢失」听起来像数据没了，界面上不这么说。
            return "外置盘未连接".localized
        case processing:
            return "处理中".localized
        case queued:
            return "等待中".localized
        case taskPaused:
            return "已暂停".localized
        default:
            return status
        }
    }
}

/// 单个可被扫描、展示或迁移的数据目录节点（涵盖应用 `~/Library` 目录、开发工具目录与自定义目录）。
struct DataDirItem: Identifiable, Equatable, Sendable {
    var name: String
    var path: URL

    /// 以标准化本地路径作为稳定标识，避免重复扫描时列表行身份漂移。
    nonisolated var id: String { path.standardizedFileURL.path }

    var type: DataDirType
    var priority: DataDirPriority
    var description: String
    var associatedAppName: String? = nil
    var associatedBundleIdentifier: String? = nil

    /// 目录当前所处迁移/挂载状态，取值见 `DataDirStatus`。
    var status: String = DataDirStatus.local

    /// User intent is independent from whether the volume is mounted or online.
    var autoMountPaused = false

    /// 已格式化的体积文本；为 `nil` 表示尚未完成测算。
    var size: String? = nil
    var sizeBytes: Int64 = 0
    var allocatedSizeBytes: Int64? = nil

    /// 读取失败时保留已测得的大小，但不能把它当成完整统计或空目录。
    var sizeIsIncomplete: Bool = false

    /// 待计算、读取失败和需要管理的外置目录始终保留在列表中。
    var isEmptyLocalDirectory: Bool {
        status == DataDirStatus.local && size != nil && !sizeIsIncomplete && sizeBytes == 0
    }

    var allocatedSizeSubtitle: String? {
        guard !isUserDirectoryLink, size != nil else { return nil }
        return DirectorySizeDisplay.allocatedSubtitle(logicalBytes: sizeBytes, allocatedBytes: allocatedSizeBytes)
    }

    mutating func applySize(_ result: DirectorySizeResult) {
        sizeBytes = isUserDirectoryLink ? 0 : result.bytes
        allocatedSizeBytes = isUserDirectoryLink ? nil : result.allocatedBytes
        sizeIsIncomplete = !isUserDirectoryLink && !result.isComplete
        size = isUserDirectoryLink ? "—" : result.formattedSize
    }

    /// 策略判定是否允许发起迁移（如 `.config` 等耦合目录仅作只读展示）。
    var isUsageOnlyTool = false
    var isMigratable: Bool = true
    var nonMigratableReason: String? = nil

    var pathPolicy: DataPathPolicy.Decision? = nil
    var hasManagedLinkRecord = false
    var recoveryOperationID: UUID? = nil
    var hasMountTransferRecord = false
    var hasCompletedRestore = false
    var weChatSplitMembers: [DataDirItem] = []
    var weChatExpectedMemberCount: Int = PartialWeChatMigrationPolicy.memberNames.count

    var isWeChatFilesAndVideosSplit: Bool {
        weChatSplitMembers.contains { $0.path.standardizedFileURL.deletingLastPathComponent().lastPathComponent == "msg" }
    }

    var canRestore: Bool {
        hasManagedLinkRecord || DataDirStatus.mountStatuses.contains(status)
            || status == DataDirStatus.linked || status == DataDirStatus.needsNormalization
            || weChatSplitMembers.contains { $0.canRestore || ($0.recoveryOperationID != nil && !$0.hasCompletedRestore) }
    }

    /// 已迁移或需要恢复的目录不能再次迁移，但不属于“不支持迁移”。
    var isMigrationUnsupported: Bool {
        !isMigratable && !canRestore && !hasMountTransferRecord && recoveryOperationID == nil
    }

    /// 工具目录是否处于已迁移状态（已链接、挂载迁移各状态、待规范或待接回）。
    var isToolDirectoryMigrated: Bool {
        status == DataDirStatus.linked
            || DataDirStatus.mountStatuses.contains(status)
            || status == DataDirStatus.needsNormalization
            || status == DataDirStatus.pendingRelink
            || hasManagedLinkRecord
            || hasMountTransferRecord
    }

    func matchesToolDirectoryVisibility(showZeroByteDirectories: Bool, showNonMigratableDirectories: Bool) -> Bool {
        status == DataDirStatus.parentRestricted
            || ((isUsageOnlyTool || showNonMigratableDirectories || !isMigrationUnsupported) && (showZeroByteDirectories || !isEmptyLocalDirectory))
    }

    /// Protected structural paths inside `Data/` that macOS owns as real directories,
    /// never as sandbox home-mirroring convenience symlinks.
    private static let sandboxContainerStructuralPaths: Set<String> = [
        "Documents",
        "Library",
        "Library/Application Scripts",
        "Library/Application Support",
        "Library/Caches",
        "Library/Images",
        "Library/Logs",
        "Library/Preferences",
        "Library/Saved Application State",
        "SystemData",
        "tmp"
    ]

    /// Standard personal folder shortcuts placed directly under `Data/`.
    private static let sandboxPersonalFolderNames: Set<String> = [
        "Desktop", "Downloads", "Movies", "Music", "Pictures"
    ]

    /// Identifies macOS App Sandbox container convenience links under
    /// `<home>/Library/Containers/<containerID>/Data/...` that mirror the matching path
    /// in the same user's home directory (`Data/<PersonalFolder>` -> `<home>/<PersonalFolder>`
    /// or `Data/Library/<subpath>` -> `<home>/Library/<subpath>`).
    static func isSandboxHomeEntryLink(source: URL, target: URL) -> Bool {
        guard let parsed = parseSandboxDataRelativePath(source) else { return false }
        let (home, dataRelative) = parsed
        let relativeJoined = dataRelative.joined(separator: "/")
        guard !sandboxContainerStructuralPaths.contains(relativeJoined) else { return false }

        if dataRelative.count == 1 {
            guard sandboxPersonalFolderNames.contains(dataRelative[0]) else { return false }
        } else {
            guard dataRelative[0] == "Library" else { return false }
        }

        let expectedLexical = dataRelative.reduce(home) { $0.appendingPathComponent($1) }.standardizedFileURL.path
        let expectedResolved = dataRelative.reduce(home.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.standardizedFileURL.path
        let targetLexical = target.standardizedFileURL.path
        let targetResolved = target.resolvingSymlinksInPath().path
        return targetLexical == expectedLexical || targetLexical == expectedResolved
            || targetResolved == expectedLexical || targetResolved == expectedResolved
    }

    /// Identifies only the five top-level personal folder shortcuts (`Data/Desktop`, etc.).
    static func isSandboxPersonalFolderLink(source: URL, target: URL) -> Bool {
        guard let parsed = parseSandboxDataRelativePath(source),
              parsed.dataRelative.count == 1,
              sandboxPersonalFolderNames.contains(parsed.dataRelative[0]) else { return false }
        return isSandboxHomeEntryLink(source: source, target: target)
    }

    private static func parseSandboxDataRelativePath(_ source: URL) -> (home: URL, dataRelative: [String])? {
        let components = source.standardizedFileURL.pathComponents
        guard let containersIndex = components.lastIndex(of: "Containers"),
              containersIndex >= 3,
              components[containersIndex - 1] == "Library",
              containersIndex + 3 < components.count,
              components[containersIndex + 2] == "Data" else { return nil }
        let dataRelative = Array(components[(containersIndex + 3)...])
        guard !dataRelative.isEmpty else { return nil }
        let homePath = NSString.path(withComponents: Array(components[..<(containersIndex - 1)]))
        return (URL(fileURLWithPath: homePath).standardizedFileURL, dataRelative)
    }

    /// Standard container shortcuts are user-folder / system Library entry points, not app-owned data.
    var isUserDirectoryLink: Bool {
        guard type == .containers, status == DataDirStatus.existingSymlink,
              !hasManagedLinkRecord, recoveryOperationID == nil,
              let target = linkedDestination else { return false }
        return Self.isSandboxHomeEntryLink(source: path, target: target)
    }

    /// Top-level personal folder shortcuts (`Data/Desktop`, etc.) kept as hidden non-actionable rows.
    var isPersonalFolderShortcut: Bool {
        guard type == .containers, status == DataDirStatus.existingSymlink,
              !hasManagedLinkRecord, recoveryOperationID == nil,
              let target = linkedDestination else { return false }
        return Self.isSandboxPersonalFolderLink(source: path, target: target)
    }

    var sizeMeasurementURL: URL? {
        isUserDirectoryLink || !weChatSplitMembers.isEmpty ? nil : linkedDestination ?? path
    }

    var displayedStatus: String { isUserDirectoryLink ? "用户目录入口" : status }

    var sizeScopeLabel: String {
        if !weChatSplitMembers.isEmpty {
            return isWeChatFilesAndVideosSplit ? "msg/file + msg/video" : "msg + business"
        }
        if isUserDirectoryLink { return "不计入应用数据".localized }
        return (linkedDestination == nil ? "本卷大小" : "目标大小").localized
    }

    var sizeScopeExplanation: String {
        if !weChatSplitMembers.isEmpty {
            if status == DataDirStatus.local { return sizeScopeLabel }
            return "仅统计已迁移的媒体目录，不包含本地数据库和配置。".localized
        }
        if isUserDirectoryLink {
            return "此链接指向用户个人目录，不是此应用独占的数据；不统计其目标大小，也不提供迁移或还原。".localized
        }
        return "各行独立统计目录中的文件大小，不包含子目录挂载卷和软链目标。父目录不等于所有子行相加；文件大小也不等于实际磁盘占用。".localized
    }

    var needsRecoveryOrAttention: Bool {
        (status != DataDirStatus.local && !isUserDirectoryLink) || sizeIsIncomplete || hasManagedLinkRecord || recoveryOperationID != nil
            || pathPolicy?.reason == .runtimeConflict || pathPolicy?.reason == .readFailure
    }

    /// 单条目录的基础可见性：可操作项、需要处理的行，以及按开关决定的空目录与不可迁移目录。
    ///
    /// “可操作项之上的锁定祖先”不属于单条判断能回答的问题，由 `DataDirTree.visibleItems` 补回；
    /// `showNonMigratableDirectories` 才是把全部不可迁移目录一并放出的开关。
    func matchesVisibility(showZeroByteDirectories: Bool,
                           showNonMigratableDirectories: Bool = true) -> Bool {
        // Explicit problems and ordinary existing links need an inspection entry,
        // even when the directory is not eligible for a new migration.
        if pathPolicy?.reason == .runtimeConflict || pathPolicy?.reason == .readFailure { return true }
        if status == DataDirStatus.existingSymlink && !isUserDirectoryLink { return true }
        if isMigrationUnsupported && !showNonMigratableDirectories { return false }
        if needsRecoveryOrAttention || hasMountTransferRecord { return true }
        if isUserDirectoryLink { return false }
        if !isMigratable { return showNonMigratableDirectories }
        return showZeroByteDirectories || !isEmptyLocalDirectory
    }

    mutating func applyPathPolicy(_ decision: DataPathPolicy.Decision) {
        pathPolicy = decision
        isMigratable = decision.canMigrate
        nonMigratableReason = decision.reason?.localizedDescription
    }

    /// 迁移警告（可迁移但有风险时显示，用户确认后仍可继续）
    var migrationWarning: String? = nil

    /// 沙盒应用的容器数据：内核按解析后的真实路径判定，符号链接指向容器外会被拒绝，
    /// 只能把外置卷挂载到原目录上。为 true 时行内展示「挂载迁移」而不是符号链接迁移。
    var requiresMountMigration: Bool = false

    /// 仅限制「符号链接迁移」的原因（例如目录内包含指向目录外的相对软链，搬走目录会导致相对目标失效）。
    /// 为非 nil 时界面隐藏符号链接入口、仅保留挂载迁移，不复用 `requiresMountMigration`（避免误显示沙盒应用标记）。
    var symlinkMigrationBlockedReason: String? = nil

    /// 当目录处于符号链接或待接回状态时，记录其指向的外置目标路径。
    var linkedDestination: URL? = nil

    /// 子目录节点（用于树形浏览器展开展示）。
    var children: [DataDirItem] = []

    /// 是否由 AppPorts 专属外置槽位（如 `AppPorts_Tools` / `AppPorts_Custom`）管理目录级 `README.md`。
    /// 侧边栏「目录迁移」页由用户自选任意外置基目录的通用自定义迁移设为 `false`。
    var managesExternalSlotDirectory: Bool = true

    var isLeaf: Bool { children.isEmpty }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.status == rhs.status
            && lhs.autoMountPaused == rhs.autoMountPaused
            && lhs.size == rhs.size
            && lhs.sizeBytes == rhs.sizeBytes
            && lhs.allocatedSizeBytes == rhs.allocatedSizeBytes
            && lhs.sizeIsIncomplete == rhs.sizeIsIncomplete
            && lhs.linkedDestination == rhs.linkedDestination
            && lhs.isUsageOnlyTool == rhs.isUsageOnlyTool
            && lhs.isMigratable == rhs.isMigratable
            && lhs.nonMigratableReason == rhs.nonMigratableReason
            && lhs.pathPolicy == rhs.pathPolicy
            && lhs.hasManagedLinkRecord == rhs.hasManagedLinkRecord
            && lhs.recoveryOperationID == rhs.recoveryOperationID
            && lhs.hasMountTransferRecord == rhs.hasMountTransferRecord
            && lhs.hasCompletedRestore == rhs.hasCompletedRestore
            && lhs.weChatSplitMembers == rhs.weChatSplitMembers
            && lhs.weChatExpectedMemberCount == rhs.weChatExpectedMemberCount
            && lhs.children == rhs.children
            && lhs.managesExternalSlotDirectory == rhs.managesExternalSlotDirectory
            && lhs.migrationWarning == rhs.migrationWarning
            && lhs.requiresMountMigration == rhs.requiresMountMigration
            && lhs.symlinkMigrationBlockedReason == rhs.symlinkMigrationBlockedReason
    }
}
