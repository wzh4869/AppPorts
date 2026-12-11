//
//  DataDirItem.swift
//  AppPorts
//
//  Created by shimoko.com on 2026/3/4.
//

import Foundation

// MARK: - 数据目录类型

/// 数据目录的来源类型
enum DataDirType: String, CaseIterable, Sendable {
    /// ~/Library/Application Support/ 下的应用数据
    case applicationSupport = "Application Support"
    /// ~/Library/Preferences/ 下的应用偏好与配置
    case preferences = "Preferences"
    /// ~/Library/Containers/ 下的沙盒应用数据
    case containers = "Containers"
    /// ~/Library/Group Containers/ 下的共享数据
    case groupContainers = "Group Containers"
    /// ~/Library/Caches/ 下的应用缓存
    case caches = "Caches"
    /// ~/Library/WebKit/ 下的 WebKit 本地存储
    case webKit = "WebKit"
    /// ~/Library/HTTPStorages/ 下的网络会话数据
    case httpStorages = "HTTPStorages"
    /// ~/Library/Application Scripts/ 下的扩展脚本数据
    case applicationScripts = "Application Scripts"
    /// ~/Library/Logs/ 下的应用日志
    case logs = "Logs"
    /// ~/Library/Saved Application State/ 下的窗口状态
    case savedState = "Saved State"
    /// ~/.xxx 工具直写目录
    case dotFolder = "工具目录"
    /// 用户手动添加的目录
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

    /// 显示用图标（统一使用线性 SF Symbols）
    var icon: String {
        ToolDirectorySymbolCatalog.symbol(for: self)
    }

    var localizedTitle: String {
        switch self {
        case .applicationSupport:
            return "Application Support".localized
        case .preferences:
            return "Preferences".localized
        case .containers:
            return "Containers".localized
        case .groupContainers:
            return "Group Containers".localized
        case .caches:
            return "Caches".localized
        case .webKit:
            return "WebKit".localized
        case .httpStorages:
            return "HTTPStorages".localized
        case .applicationScripts:
            return "Application Scripts".localized
        case .logs:
            return "Logs".localized
        case .savedState:
            return "Saved State".localized
        case .dotFolder:
            return "工具目录".localized
        case .custom:
            return "自定义".localized
        }
    }
}

// MARK: - 迁移优先级

/// 目录迁移的重要程度建议
enum DataDirPriority: String, CaseIterable, Sendable, Comparable {
    /// 重要：迁移后必须正常工作，影响应用核心功能
    case critical    = "重要"
    /// 推荐：占用空间大，迁移收益高
    case recommended = "推荐"
    /// 可选：空间较小或可重建
    case optional    = "可选"

    static func < (lhs: DataDirPriority, rhs: DataDirPriority) -> Bool {
        let order: [DataDirPriority] = [.critical, .recommended, .optional]
        return order.firstIndex(of: lhs)! < order.firstIndex(of: rhs)!
    }

    var color: String {
        switch self {
        case .critical:    return "red"
        case .recommended: return "orange"
        case .optional:    return "blue"
        }
    }

    var localizedTitle: String {
        switch self {
        case .critical:
            return "重要".localized
        case .recommended:
            return "推荐".localized
        case .optional:
            return "可选".localized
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
            return "已迁出".localized
        case needsNormalization:
            return "位置待整理".localized
        case existingSymlink:
            return "已有快捷指向".localized
        case "用户目录入口":
            return "用户目录入口".localized
        case pendingRelink:
            return "待恢复连接".localized
        case missing:
            return "未找到".localized
        case parentRestricted:
            return "不可迁移".localized
        case pendingCompletion:
            return "待完成".localized
        case restored:
            return "已还原到本地".localized
        case mounted:
            return "已迁出".localized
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

// MARK: - 数据目录模型

/// 表示一个可迁移的数据目录项
///
/// 覆盖两类目录：
/// - `~/Library/` 下与 `.app` 关联的标准数据目录
/// - `~/.xxx` 工具直写目录（如 `.npm`、`.m2`、`.ollama`）
///
/// ## 使用示例
/// ```swift
/// let item = DataDirItem(
///     name: "npm 缓存",
///     path: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".npm"),
///     type: .dotFolder,
///     priority: .recommended,
///     description: "Node.js 包管理器缓存",
///     isMigratable: true
/// )
/// ```
struct DataDirItem: Identifiable, Equatable, Sendable {
    // MARK: - 基本属性

    /// 显示名称（如 "npm 缓存", "Application Support"）
    var name: String

    private static let homeDirectoryPath = NSHomeDirectory()

    nonisolated static func abbreviatedDisplayPath(for url: URL) -> String {
        let raw = url.path
        if raw == homeDirectoryPath { return "~" }
        if raw.hasPrefix(homeDirectoryPath + "/") {
            return "~" + raw.dropFirst(homeDirectoryPath.count)
        }
        return raw
    }

    /// 目录实际路径
    var path: URL {
        didSet {
            id = path.standardizedFileURL.path
            displayPath = Self.abbreviatedDisplayPath(for: path)
            refreshSandboxLinkFlags()
        }
    }

    /// 基于路径的稳定 ID，在构造和路径变更时预计算，避免滚动 diff 期间反复标准化 URL。
    private(set) var id: String

    /// 预缩略后的展示路径（将宿主主目录替换为 `~`）。
    private(set) var displayPath: String

    /// 目录类型
    var type: DataDirType {
        didSet { refreshSandboxLinkFlags() }
    }

    /// 迁移优先级建议
    var priority: DataDirPriority

    /// 用途说明（展示给用户）
    var description: String

    /// 关联的应用名称（仅 Library 类型目录有，dotFolder 为 nil）
    var associatedAppName: String? = nil
    var associatedBundleIdentifier: String? = nil

    // MARK: - 状态属性

    /// 当前状态
    /// - "本地"：正常存在于本机
    /// - "已链接"：由 AppPorts 迁移到外部，本地为受管符号链接
    /// - "待规范"：已被 AppPorts 接管，但外部目标仍在非规范路径
    /// - "现有软链"：检测到已有符号链接，但并非 AppPorts 迁移结果
    /// - "待接回"：本地路径缺失，但外部已存在可直接接回的目录
    /// - "未找到"：路径不存在
    /// - "已挂载" / "待挂载" / "卷丢失"：由挂载迁移管理，见 `ContainerVolumeMigrator`
    var status: String = "本地" {
        didSet { refreshSandboxLinkFlags() }
    }

    /// User intent is independent from whether the volume is mounted or online.
    var autoMountPaused = false

    /// 目录大小字符串（nil 表示计算中）
    var size: String? = nil

    /// 目录大小原始字节数
    var sizeBytes: Int64 = 0

    /// 读取失败时保留已测得的大小，但不能把它当成完整统计或空目录。
    var sizeIsIncomplete: Bool = false

    /// 待计算、读取失败和需要管理的外置目录始终保留在列表中。
    var isEmptyLocalDirectory: Bool {
        status == DataDirStatus.local && size != nil && !sizeIsIncomplete && sizeBytes == 0
    }

    mutating func applySize(_ result: DirectorySizeResult) {
        sizeBytes = isUserDirectoryLink ? 0 : result.bytes
        sizeIsIncomplete = !isUserDirectoryLink && !result.isComplete
        size = isUserDirectoryLink ? "—" : result.formattedSize
    }

    // MARK: - 权限控制

    /// 是否允许迁移
    ///
    /// - Note: `.local`、`.config` 等系统级目录设为 false，只读展示
    var isMigratable: Bool = true

    /// 不可迁移时的原因说明
    var nonMigratableReason: String? = nil

    var pathPolicy: DataPathPolicy.Decision? = nil
    var hasManagedLinkRecord = false {
        didSet { refreshSandboxLinkFlags() }
    }
    var recoveryOperationID: UUID? = nil {
        didSet { refreshSandboxLinkFlags() }
    }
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

    func matchesToolDirectoryVisibility(showZeroByteDirectories: Bool, showNonMigratableDirectories: Bool) -> Bool {
        status == DataDirStatus.parentRestricted
            || ((showNonMigratableDirectories || !isMigrationUnsupported) && (showZeroByteDirectories || !isEmptyLocalDirectory))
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
        let targetLexical = target.standardizedFileURL.path
        if targetLexical == expectedLexical { return true }
        let expectedResolved = dataRelative.reduce(home.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.standardizedFileURL.path
        if targetLexical == expectedResolved { return true }
        let targetResolved = target.resolvingSymlinksInPath().path
        return targetResolved == expectedLexical || targetResolved == expectedResolved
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
    /// 预计算存储属性，避免渲染与滚动期在主线程调用 `resolvingSymlinksInPath()`。
    private(set) var isUserDirectoryLink: Bool

    /// Top-level personal folder shortcuts (`Data/Desktop`, etc.) kept as hidden non-actionable rows.
    private(set) var isPersonalFolderShortcut: Bool

    nonisolated private static func computeSandboxLinkFlags(
        path: URL,
        type: DataDirType,
        status: String,
        hasManagedLinkRecord: Bool,
        recoveryOperationID: UUID?,
        linkedDestination: URL?
    ) -> (isUserLink: Bool, isPersonalShortcut: Bool) {
        guard type == .containers, status == DataDirStatus.existingSymlink,
              !hasManagedLinkRecord, recoveryOperationID == nil,
              let target = linkedDestination else {
            return (false, false)
        }
        guard isSandboxHomeEntryLink(source: path, target: target) else {
            return (false, false)
        }
        let isPersonal = isSandboxPersonalFolderLink(source: path, target: target)
        return (true, isPersonal)
    }

    private mutating func refreshSandboxLinkFlags() {
        let flags = Self.computeSandboxLinkFlags(
            path: path,
            type: type,
            status: status,
            hasManagedLinkRecord: hasManagedLinkRecord,
            recoveryOperationID: recoveryOperationID,
            linkedDestination: linkedDestination
        )
        isUserDirectoryLink = flags.isUserLink
        isPersonalFolderShortcut = flags.isPersonalShortcut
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

    // MARK: - 符号链接信息

    /// 如果已链接，链接指向的外部路径
    var linkedDestination: URL? = nil {
        didSet { refreshSandboxLinkFlags() }
    }

    // MARK: - 树形结构

    /// 子目录项（用于 UI 递归渲染）
    var children: [DataDirItem] = []

    /// 是否由 AppPorts 专属外置槽位（如 `AppPorts_Tools` / `AppPorts_Custom`）管理目录级 `README.md`。
    /// 侧边栏「目录迁移」页由用户自选任意外置基目录的通用自定义迁移设为 `false`。
    var managesExternalSlotDirectory: Bool = true

    /// 工具目录是否属于不建议整体迁移的配置或运行环境耦合目录（界面仅在此为 `true` 时显示「不推荐」标签）。
    var isMigrationDiscouraged: Bool = false

    nonisolated init(
        name: String,
        path: URL,
        type: DataDirType,
        priority: DataDirPriority,
        description: String,
        associatedAppName: String? = nil,
        associatedBundleIdentifier: String? = nil,
        status: String = "本地",
        autoMountPaused: Bool = false,
        size: String? = nil,
        sizeBytes: Int64 = 0,
        sizeIsIncomplete: Bool = false,
        isMigratable: Bool = true,
        nonMigratableReason: String? = nil,
        pathPolicy: DataPathPolicy.Decision? = nil,
        hasManagedLinkRecord: Bool = false,
        recoveryOperationID: UUID? = nil,
        hasMountTransferRecord: Bool = false,
        hasCompletedRestore: Bool = false,
        weChatSplitMembers: [DataDirItem] = [],
        weChatExpectedMemberCount: Int = PartialWeChatMigrationPolicy.memberNames.count,
        migrationWarning: String? = nil,
        requiresMountMigration: Bool = false,
        symlinkMigrationBlockedReason: String? = nil,
        linkedDestination: URL? = nil,
        children: [DataDirItem] = [],
        managesExternalSlotDirectory: Bool = true,
        isMigrationDiscouraged: Bool = false
    ) {
        self.name = name
        self.path = path
        self.id = path.standardizedFileURL.path
        self.displayPath = Self.abbreviatedDisplayPath(for: path)
        self.type = type
        self.priority = priority
        self.description = description
        self.associatedAppName = associatedAppName
        self.associatedBundleIdentifier = associatedBundleIdentifier
        self.status = status
        self.autoMountPaused = autoMountPaused
        self.size = size
        self.sizeBytes = sizeBytes
        self.sizeIsIncomplete = sizeIsIncomplete
        self.isMigratable = isMigratable
        self.nonMigratableReason = nonMigratableReason
        self.pathPolicy = pathPolicy
        self.hasManagedLinkRecord = hasManagedLinkRecord
        self.recoveryOperationID = recoveryOperationID
        self.hasMountTransferRecord = hasMountTransferRecord
        self.hasCompletedRestore = hasCompletedRestore
        self.weChatSplitMembers = weChatSplitMembers
        self.weChatExpectedMemberCount = weChatExpectedMemberCount
        self.migrationWarning = migrationWarning
        self.requiresMountMigration = requiresMountMigration
        self.symlinkMigrationBlockedReason = symlinkMigrationBlockedReason
        self.linkedDestination = linkedDestination
        self.children = children
        self.managesExternalSlotDirectory = managesExternalSlotDirectory
        self.isMigrationDiscouraged = isMigrationDiscouraged
        let flags = Self.computeSandboxLinkFlags(
            path: path,
            type: type,
            status: status,
            hasManagedLinkRecord: hasManagedLinkRecord,
            recoveryOperationID: recoveryOperationID,
            linkedDestination: linkedDestination
        )
        self.isUserDirectoryLink = flags.isUserLink
        self.isPersonalFolderShortcut = flags.isPersonalShortcut
    }

    /// 是否为叶子节点（无子目录）
    var isLeaf: Bool { children.isEmpty }

    // MARK: - Equatable
    static func == (lhs: DataDirItem, rhs: DataDirItem) -> Bool {
        lhs.id == rhs.id &&
        lhs.status == rhs.status &&
        lhs.autoMountPaused == rhs.autoMountPaused &&
        lhs.size == rhs.size &&
        lhs.sizeBytes == rhs.sizeBytes &&
        lhs.sizeIsIncomplete == rhs.sizeIsIncomplete &&
        lhs.linkedDestination == rhs.linkedDestination &&
        lhs.isMigratable == rhs.isMigratable &&
        lhs.nonMigratableReason == rhs.nonMigratableReason &&
        lhs.pathPolicy == rhs.pathPolicy &&
        lhs.hasManagedLinkRecord == rhs.hasManagedLinkRecord &&
        lhs.recoveryOperationID == rhs.recoveryOperationID &&
        lhs.hasMountTransferRecord == rhs.hasMountTransferRecord &&
        lhs.hasCompletedRestore == rhs.hasCompletedRestore &&
        lhs.weChatSplitMembers == rhs.weChatSplitMembers &&
        lhs.weChatExpectedMemberCount == rhs.weChatExpectedMemberCount &&
        lhs.children == rhs.children &&
        lhs.managesExternalSlotDirectory == rhs.managesExternalSlotDirectory &&
        lhs.isMigrationDiscouraged == rhs.isMigrationDiscouraged &&
        lhs.migrationWarning == rhs.migrationWarning &&
        lhs.requiresMountMigration == rhs.requiresMountMigration &&
        lhs.symlinkMigrationBlockedReason == rhs.symlinkMigrationBlockedReason
    }
}
