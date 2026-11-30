//
//  ExternalDirectoryNaming.swift
//  AppPorts
//

import Darwin
import Foundation

/// 外置存储上支持统一规范与自定义的 AppPorts 专属目录槽位。
///
/// 其余 `~/Library` 对应目录（`Application Support`、`Caches` 等）保持 macOS 原生英文路径，
/// `AppPorts.noindex` 保持隐藏聚焦搜索的固定名称。
enum ExternalDirectorySlot: String, CaseIterable, Identifiable, Hashable, Sendable {
    case tools
    case shortcuts
    case custom

    var id: String { rawValue }

    /// 持久化在 `UserDefaults` 中的稳定键名。
    ///
    /// `.tools` / `.custom` 继续沿用 `DataDirType.rawValue`，避免历史记录与配置错位；
    /// `.shortcuts` 使用历史目录名 `"应用数据目录"` 作为稳定键名。
    var storageKey: String {
        switch self {
        case .tools: return DataDirType.dotFolder.rawValue
        case .shortcuts: return "应用数据目录"
        case .custom: return DataDirType.custom.rawValue
        }
    }

    /// 新版本默认使用的规范目录名。
    var defaultName: String {
        switch self {
        case .tools: return "AppPorts_Tools"
        case .shortcuts: return "AppPorts_Shortcuts"
        case .custom: return "AppPorts_Custom"
        }
    }

    /// 旧版本写死的中文目录名，用于兼容识别既有的外置数据。
    var legacyDefaultName: String {
        switch self {
        case .tools: return "工具目录"
        case .shortcuts: return "应用数据目录"
        case .custom: return "自定义"
        }
    }

    var readmeKind: ExternalDirectoryReadmeService.DirectoryKind {
        switch self {
        case .tools: return .tools
        case .shortcuts: return .shortcuts
        case .custom: return .custom
        }
    }

    var localizedTitle: String {
        switch self {
        case .tools: return "工具目录".localized
        case .shortcuts: return "应用数据快捷方式".localized
        case .custom: return "其他应用数据".localized
        }
    }

    var localizedDescription: String {
        switch self {
        case .tools:
            return "用于存放 ~/.npm、~/.gradle 等点开头的命令行工具目录。".localized
        case .shortcuts:
            return "用于存放微信、QQ 等容器数据卷的 Finder 替身快捷方式。".localized
        case .custom:
            return "用于存放 Conda 等不在 ~/Library 下的特殊应用数据，不影响侧边栏「目录迁移」。".localized
        }
    }

    static func slot(for type: DataDirType) -> ExternalDirectorySlot? {
        switch type {
        case .dotFolder: return .tools
        case .custom: return .custom
        default: return nil
        }
    }

    static func slot(forStorageKey key: String) -> ExternalDirectorySlot? {
        allCases.first { $0.storageKey == key }
    }
}

/// 外置存储专属目录的命名配置、读写分离解析与历史兼容层。
///
/// ## 核心原则：写入目标与旧数据识别分离
///
/// 1. **写入目标（`targetDirectoryName`）**：始终返回当前配置名（未自定义时返回 `AppPorts_xxx`），
///    **绝不回退到旧目录**，保证用户改名后下一次新迁移或整理操作立刻落入新目录。
/// 2. **旧数据识别（`candidateDirectoryNames` / `matchesAnyCandidateDestination` / `findExistingItemPath`）**：
///    按 `当前配置名 → 历史名（新→旧）→ 旧版中文默认名 → 新版默认名` 组成候选链，
///    且候选目录解析软链后必须仍位于 `externalRoot` 之内，使老版本数据原地保持「已链接」，
///    本地软链缺失时也能从旧目录找回为「待接回」。
enum ExternalDirectoryNaming {

    private static let overridesKey = "externalDirectoryNameOverrides"
    private static let historyKey = "externalDirectoryNameHistory"

    static let maximumHistoryCount = 8
    static let maximumNameLength = 40

    private static let reservedLowercasedNames: Set<String> = {
        var names: Set<String> = [
            "appports.noindex",
            "applications",
            "library",
        ]
        for type in DataDirType.allCases where ExternalDirectorySlot.slot(for: type) == nil {
            names.insert(type.rawValue.lowercased())
        }
        return names
    }()

    // MARK: - 读取

    static func overrides(defaults: UserDefaults = .standard) -> [String: String] {
        (defaults.dictionary(forKey: overridesKey) as? [String: String]) ?? [:]
    }

    static func histories(defaults: UserDefaults = .standard) -> [String: [String]] {
        (defaults.dictionary(forKey: historyKey) as? [String: [String]]) ?? [:]
    }

    static func history(for slot: ExternalDirectorySlot, defaults: UserDefaults = .standard) -> [String] {
        histories(defaults: defaults)[slot.storageKey] ?? []
    }

    static func history(for type: DataDirType, defaults: UserDefaults = .standard) -> [String] {
        guard let slot = ExternalDirectorySlot.slot(for: type) else {
            return histories(defaults: defaults)[type.rawValue] ?? []
        }
        return history(for: slot, defaults: defaults)
    }

    static func configuredName(for slot: ExternalDirectorySlot, defaults: UserDefaults = .standard) -> String? {
        guard let value = overrides(defaults: defaults)[slot.storageKey] else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidName(trimmed), !isReservedName(trimmed) else { return nil }
        return trimmed
    }

    static func configuredName(for type: DataDirType, defaults: UserDefaults = .standard) -> String? {
        guard let slot = ExternalDirectorySlot.slot(for: type) else { return nil }
        return configuredName(for: slot, defaults: defaults)
    }

    /// 展示用与写入用的目标目录名（绝不回退旧目录）。
    static func targetDirectoryName(for slot: ExternalDirectorySlot, defaults: UserDefaults = .standard) -> String {
        configuredName(for: slot, defaults: defaults) ?? slot.defaultName
    }

    static func targetDirectoryName(for type: DataDirType, defaults: UserDefaults = .standard) -> String {
        guard let slot = ExternalDirectorySlot.slot(for: type) else {
            return type.defaultExternalDirectoryName
        }
        return targetDirectoryName(for: slot, defaults: defaults)
    }

    static func displayName(for slot: ExternalDirectorySlot, defaults: UserDefaults = .standard) -> String {
        targetDirectoryName(for: slot, defaults: defaults)
    }

    static func displayName(for type: DataDirType, defaults: UserDefaults = .standard) -> String {
        targetDirectoryName(for: type, defaults: defaults)
    }

    static func isCustomized(_ slot: ExternalDirectorySlot, defaults: UserDefaults = .standard) -> Bool {
        configuredName(for: slot, defaults: defaults) != nil
    }

    static func isCustomized(_ type: DataDirType, defaults: UserDefaults = .standard) -> Bool {
        configuredName(for: type, defaults: defaults) != nil
    }

    // MARK: - 候选解析与防逃逸校验

    /// 返回用于识别既有目录的候选目录名列表（有序去重）：
    /// `当前目标名 → 历史名（新→旧）→ 旧中文默认名 → 新默认名`。
    /// 过滤掉与其它槽位当前目标名、默认名或旧中文默认名冲突的异常历史项。
    static func candidateDirectoryNames(
        for slot: ExternalDirectorySlot,
        defaults: UserDefaults = .standard
    ) -> [String] {
        var blockedOtherSlotNames: Set<String> = []
        for other in ExternalDirectorySlot.allCases where other != slot {
            blockedOtherSlotNames.insert(targetDirectoryName(for: other, defaults: defaults).lowercased())
            blockedOtherSlotNames.insert(other.defaultName.lowercased())
            blockedOtherSlotNames.insert(other.legacyDefaultName.lowercased())
        }

        var result: [String] = [targetDirectoryName(for: slot, defaults: defaults)]
        for name in history(for: slot, defaults: defaults) where !result.contains(name) {
            if !blockedOtherSlotNames.contains(name.lowercased()) {
                result.append(name)
            }
        }
        for fallback in [slot.legacyDefaultName, slot.defaultName] where !result.contains(fallback) {
            result.append(fallback)
        }
        return result
    }

    private struct DirectoryIdentity: Hashable {
        let device: dev_t
        let inode: ino_t

        static func capture(at url: URL) -> DirectoryIdentity? {
            var info = stat()
            guard stat(url.standardizedFileURL.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR else {
                return nil
            }
            return DirectoryIdentity(device: info.st_dev, inode: info.st_ino)
        }
    }

    /// 判断两个路径是否指向磁盘上同一个物理目录（用于兼容不区分大小写卷下的大小写别名）。
    static func isSamePhysicalDirectory(_ lhs: URL, _ rhs: URL) -> Bool {
        if lhs.standardizedFileURL.path == rhs.standardizedFileURL.path {
            return true
        }
        guard let left = DirectoryIdentity.capture(at: lhs),
              let right = DirectoryIdentity.capture(at: rhs) else {
            return false
        }
        return left == right
    }

    /// 返回当前外置根目录下真实存在且未通过软链逃逸出根目录的候选分类目录 URL（按物理目录身份去重）。
    static func existingCandidateDirectories(
        for slot: ExternalDirectorySlot,
        externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> [URL] {
        let standardizedRoot = externalRoot.standardizedFileURL
        let resolvedRoot = standardizedRoot.resolvingSymlinksInPath()
        var seenIdentities: Set<DirectoryIdentity> = []
        var seenPaths: Set<String> = []
        var results: [URL] = []

        for name in candidateDirectoryNames(for: slot, defaults: defaults) {
            let dir = standardizedRoot.appendingPathComponent(name)
            guard directoryExists(at: dir, within: resolvedRoot, fileManager: fileManager) else {
                continue
            }
            if let identity = DirectoryIdentity.capture(at: dir) {
                guard seenIdentities.insert(identity).inserted else { continue }
            } else {
                guard seenPaths.insert(dir.standardizedFileURL.path).inserted else { continue }
            }
            results.append(dir)
        }
        return results
    }

    /// 返回当前外置根目录下真正属于“非当前目标名”的旧候选目录（剔除与当前目标目录同物理身份的大小写别名）。
    static func legacyExistingDirectories(
        for slot: ExternalDirectorySlot,
        externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> [URL] {
        let standardizedRoot = externalRoot.standardizedFileURL
        let targetName = targetDirectoryName(for: slot, defaults: defaults)
        let targetDir = standardizedRoot.appendingPathComponent(targetName)

        return existingCandidateDirectories(
            for: slot,
            externalRoot: standardizedRoot,
            defaults: defaults,
            fileManager: fileManager
        ).filter { dir in
            dir.lastPathComponent != targetName && !isSamePhysicalDirectory(dir, targetDir)
        }
    }

    /// 判断当前软链目标是否落在任一合法候选分类目录下（用于避免改名或升级后误判「待规范」）。
    static func matchesAnyCandidateDestination(
        _ destination: URL,
        itemName: String,
        for slot: ExternalDirectorySlot,
        externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> Bool {
        let standardizedRoot = externalRoot.standardizedFileURL
        let resolvedRoot = standardizedRoot.resolvingSymlinksInPath()
        let standardizedDestinationPath = destination.standardizedFileURL.path

        for name in candidateDirectoryNames(for: slot, defaults: defaults) {
            let categoryDir = standardizedRoot.appendingPathComponent(name)
            guard directoryExists(at: categoryDir, within: resolvedRoot, fileManager: fileManager) else {
                continue
            }
            let expectedPath = categoryDir.appendingPathComponent(itemName).standardizedFileURL.path
            if standardizedDestinationPath == expectedPath
                || DataPathTopology.relationship(standardizedDestinationPath, expectedPath) == .same {
                return true
            }
        }
        return false
    }

    /// 按候选链顺序探测外置盘上具体存在的子目录（`<externalRoot>/<候选名>/<itemName>`），
    /// 用于在本地软链缺失时仍能发现旧目录下的「待接回」副本。
    static func findExistingItemPath(
        itemName: String,
        for slot: ExternalDirectorySlot,
        externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> URL? {
        let standardizedRoot = externalRoot.standardizedFileURL
        let resolvedRoot = standardizedRoot.resolvingSymlinksInPath()

        for name in candidateDirectoryNames(for: slot, defaults: defaults) {
            let categoryDir = standardizedRoot.appendingPathComponent(name)
            guard directoryExists(at: categoryDir, within: resolvedRoot, fileManager: fileManager) else {
                continue
            }
            let itemURL = categoryDir.appendingPathComponent(itemName).standardizedFileURL
            if realDirectoryExists(at: itemURL, fileManager: fileManager) {
                return itemURL
            }
        }
        return nil
    }

    // MARK: - 写入

    @discardableResult
    static func setDirectoryName(
        _ name: String?,
        for slot: ExternalDirectorySlot,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let candidate = name ?? ""
        var values = overrides(defaults: defaults)
        let previousName = targetDirectoryName(for: slot, defaults: defaults)

        let isBlank = candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let removing = isBlank || candidate == slot.defaultName
        let nextName = removing ? slot.defaultName : candidate

        if !removing {
            guard isValidName(candidate), !isReservedName(candidate) else {
                return false
            }
        }

        // 防止不同槽位指向同一目录，并保持各槽位的候选兜底链严格互不相交。
        if removing {
            for other in ExternalDirectorySlot.allCases where other != slot {
                if targetDirectoryName(for: other, defaults: defaults).caseInsensitiveCompare(nextName) == .orderedSame {
                    return false
                }
            }
        } else {
            let blocked = otherSlotClaimedNames(excluding: slot, plannedNames: nil, defaults: defaults)
            if blocked.contains(nextName.lowercased()) {
                return false
            }
        }

        if removing {
            values.removeValue(forKey: slot.storageKey)
        } else {
            values[slot.storageKey] = candidate
        }

        if values.isEmpty {
            defaults.removeObject(forKey: overridesKey)
        } else {
            defaults.set(values, forKey: overridesKey)
        }

        if previousName != nextName, isValidName(previousName) {
            rememberName(previousName, for: slot, defaults: defaults)
        }
        return true
    }

    /// 批量更新多个槽位的目录名，保证目标名与各槽位候选兜底链严格互不相交。
    @discardableResult
    static func setDirectoryNames(
        _ updates: [ExternalDirectorySlot: String?],
        defaults: UserDefaults = .standard
    ) -> Bool {
        var resolved: [ExternalDirectorySlot: (next: String, removing: Bool)] = [:]
        var effectiveNames: [ExternalDirectorySlot: String] = [:]

        for slot in ExternalDirectorySlot.allCases {
            if let raw = updates[slot] {
                let candidate = raw ?? ""
                let isBlank = candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let removing = isBlank || candidate == slot.defaultName
                let nextName = removing ? slot.defaultName : candidate
                if !removing {
                    guard isValidName(candidate), !isReservedName(candidate) else {
                        return false
                    }
                }
                resolved[slot] = (nextName, removing)
                effectiveNames[slot] = nextName
            } else {
                effectiveNames[slot] = targetDirectoryName(for: slot, defaults: defaults)
            }
        }

        let lowercased = effectiveNames.values.map { $0.lowercased() }
        guard Set(lowercased).count == effectiveNames.count else {
            return false
        }

        for slot in ExternalDirectorySlot.allCases {
            guard let nextName = effectiveNames[slot] else { return false }
            let blocked = otherSlotClaimedNames(excluding: slot, plannedNames: effectiveNames, defaults: defaults)
            if blocked.contains(nextName.lowercased()) {
                return false
            }
        }

        var values = overrides(defaults: defaults)
        for (slot, entry) in resolved {
            let previousName = targetDirectoryName(for: slot, defaults: defaults)
            if entry.removing {
                values.removeValue(forKey: slot.storageKey)
            } else {
                values[slot.storageKey] = entry.next
            }
            if previousName != entry.next, isValidName(previousName) {
                rememberName(previousName, for: slot, defaults: defaults)
            }
        }

        if values.isEmpty {
            defaults.removeObject(forKey: overridesKey)
        } else {
            defaults.set(values, forKey: overridesKey)
        }
        return true
    }

    @discardableResult
    static func setDirectoryName(
        _ name: String?,
        for type: DataDirType,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard let slot = ExternalDirectorySlot.slot(for: type) else {
            return false
        }
        return setDirectoryName(name, for: slot, defaults: defaults)
    }

    static func rememberName(
        _ name: String,
        for slot: ExternalDirectorySlot,
        defaults: UserDefaults = .standard
    ) {
        guard isValidName(name), !isReservedName(name) else { return }
        let blocked = otherSlotClaimedNames(excluding: slot, plannedNames: nil, defaults: defaults)
        guard !blocked.contains(name.lowercased()) else { return }
        var all = histories(defaults: defaults)
        var names = all[slot.storageKey] ?? []
        names.removeAll { $0 == name }
        names.insert(name, at: 0)
        if names.count > maximumHistoryCount {
            names = Array(names.prefix(maximumHistoryCount))
        }
        all[slot.storageKey] = names
        defaults.set(all, forKey: historyKey)
    }

    static func rememberName(
        _ name: String,
        for type: DataDirType,
        defaults: UserDefaults = .standard
    ) {
        guard let slot = ExternalDirectorySlot.slot(for: type) else { return }
        rememberName(name, for: slot, defaults: defaults)
    }

    /// 从真实软链目标学习实际在用的目录名（补全历史以防升级或手动重置后失联）。
    @discardableResult
    static func learnDirectoryName(
        from destination: URL,
        externalRoot: URL,
        for slot: ExternalDirectorySlot,
        defaults: UserDefaults = .standard
    ) -> String? {
        let rootPath = externalRoot.standardizedFileURL.path
        let targetPath = destination.standardizedFileURL.path
        guard targetPath.hasPrefix(rootPath + "/") else { return nil }

        let relative = String(targetPath.dropFirst(rootPath.count + 1))
        guard let name = relative.split(separator: "/").first.map(String.init),
              isValidName(name),
              !isReservedName(name),
              !otherSlotClaimedNames(excluding: slot, plannedNames: nil, defaults: defaults).contains(name.lowercased()) else {
            return nil
        }

        if !history(for: slot, defaults: defaults).contains(name) {
            rememberName(name, for: slot, defaults: defaults)
        }
        return name
    }

    @discardableResult
    static func learnDirectoryName(
        from destination: URL,
        externalRoot: URL,
        for type: DataDirType,
        defaults: UserDefaults = .standard
    ) -> String? {
        guard let slot = ExternalDirectorySlot.slot(for: type) else { return nil }
        return learnDirectoryName(from: destination, externalRoot: externalRoot, for: slot, defaults: defaults)
    }

    static func reset(_ slot: ExternalDirectorySlot, defaults: UserDefaults = .standard) {
        setDirectoryName(nil, for: slot, defaults: defaults)
    }

    static func reset(_ type: DataDirType, defaults: UserDefaults = .standard) {
        guard let slot = ExternalDirectorySlot.slot(for: type) else { return }
        reset(slot, defaults: defaults)
    }

    static func resetAll(defaults: UserDefaults = .standard) {
        for (rawKey, name) in overrides(defaults: defaults) {
            guard let slot = ExternalDirectorySlot.slot(forStorageKey: rawKey) else { continue }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != slot.defaultName, isValidName(trimmed), !isReservedName(trimmed) {
                rememberName(trimmed, for: slot, defaults: defaults)
            }
        }
        defaults.removeObject(forKey: overridesKey)
    }

    static func resetHistory(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: historyKey)
    }

    // MARK: - 校验

    static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= maximumNameLength else { return false }
        guard name != ".", name != "..", !name.hasPrefix(".") else { return false }
        guard !name.contains("/"), !name.contains(":") else { return false }
        guard name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        guard !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return false
        }
        return true
    }

    static func isReservedName(_ name: String) -> Bool {
        reservedLowercasedNames.contains(name.lowercased())
    }

    static func validationMessage(
        for name: String,
        slot: ExternalDirectorySlot? = nil,
        plannedNames: [ExternalDirectorySlot: String]? = nil,
        defaults: UserDefaults = .standard
    ) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName: String
        if trimmed.isEmpty {
            guard let slot else { return nil }
            effectiveName = slot.defaultName
        } else {
            guard isValidName(name) else {
                return "名称不合法".localized
            }
            if isReservedName(name) {
                return "不能使用系统或 AppPorts 保留目录名。".localized
            }
            effectiveName = name
        }

        if let slot {
            for other in ExternalDirectorySlot.allCases where other != slot {
                let otherDraft = plannedNames?[other]
                let otherEffective: String
                if let otherDraft {
                    otherEffective = otherDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? other.defaultName
                        : otherDraft
                } else {
                    otherEffective = targetDirectoryName(for: other, defaults: defaults)
                }
                if effectiveName.caseInsensitiveCompare(otherEffective) == .orderedSame {
                    return "不能与其他外置目录使用相同的名称。".localized
                }
            }
            if otherSlotClaimedNames(excluding: slot, plannedNames: nil, defaults: defaults).contains(effectiveName.lowercased()) {
                return "不能与其他外置目录的默认或历史名称重复。".localized
            }
        }
        return nil
    }

    // MARK: - 写入目标根目录防逃逸校验

    /// 验证外置分类目录（或其待创建的路径前缀）解析软链后是否严格留在 `externalRoot` 之内，
    /// 拒绝已存在的根外软链、指向根目录自身的软链、悬空软链与同名普通文件。
    static func isValidCategoryDestination(
        _ categoryDirectory: URL,
        under externalRoot: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let standardizedRoot = externalRoot.standardizedFileURL
        let standardizedCategory = categoryDirectory.standardizedFileURL
        let standardizedRootPrefix = standardizedRoot.path == "/" ? "/" : standardizedRoot.path + "/"
        guard standardizedCategory.path.hasPrefix(standardizedRootPrefix) else {
            return false
        }

        let resolvedRoot = standardizedRoot.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = resolvedRoot.path.count > 1 && resolvedRoot.path.hasSuffix("/")
            ? String(resolvedRoot.path.dropLast())
            : resolvedRoot.path
        let rootPrefix = rootPath == "/" ? "/" : rootPath + "/"

        let relativePath = String(standardizedCategory.path.dropFirst(standardizedRootPrefix.count))
        let components = relativePath.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return false }

        var cursor = standardizedRoot
        for component in components {
            cursor.appendPathComponent(component, isDirectory: true)
            var linkInfo = stat()
            if lstat(cursor.path, &linkInfo) != 0 {
                return errno == ENOENT
            }

            let entryType = linkInfo.st_mode & S_IFMT
            if entryType == S_IFDIR {
                let resolvedPath = cursor.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolvedPath.hasPrefix(rootPrefix) else {
                    return false
                }
            } else if entryType == S_IFLNK {
                var targetInfo = stat()
                guard stat(cursor.path, &targetInfo) == 0,
                      (targetInfo.st_mode & S_IFMT) == S_IFDIR else {
                    return false
                }
                let resolvedPath = cursor.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolvedPath.hasPrefix(rootPrefix) else {
                    return false
                }
            } else {
                return false
            }
        }
        return true
    }

    static func validatedTargetDirectory(
        for slot: ExternalDirectorySlot,
        under externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> URL? {
        let dir = externalRoot.standardizedFileURL.appendingPathComponent(
            targetDirectoryName(for: slot, defaults: defaults),
            isDirectory: true
        )
        return isValidCategoryDestination(dir, under: externalRoot, fileManager: fileManager) ? dir : nil
    }

    static func validatedTargetDirectory(
        for type: DataDirType,
        under externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> URL? {
        let dir = externalRoot.standardizedFileURL.appendingPathComponent(
            targetDirectoryName(for: type, defaults: defaults),
            isDirectory: true
        )
        return isValidCategoryDestination(dir, under: externalRoot, fileManager: fileManager) ? dir : nil
    }

    // MARK: - 兼容性支持范围

    static let customizableTypes: [DataDirType] = [.dotFolder, .custom]

    static func supportsCustomName(_ type: DataDirType) -> Bool {
        ExternalDirectorySlot.slot(for: type) != nil
    }

    // MARK: - 私有

    private static func otherSlotHistoryOrDefaultNames(
        excluding slot: ExternalDirectorySlot,
        defaults: UserDefaults
    ) -> Set<String> {
        var names: Set<String> = []
        for other in ExternalDirectorySlot.allCases where other != slot {
            names.insert(other.defaultName.lowercased())
            names.insert(other.legacyDefaultName.lowercased())
            for item in history(for: other, defaults: defaults) {
                names.insert(item.lowercased())
            }
        }
        return names
    }

    private static func otherSlotClaimedNames(
        excluding slot: ExternalDirectorySlot,
        plannedNames: [ExternalDirectorySlot: String]?,
        defaults: UserDefaults
    ) -> Set<String> {
        var names = otherSlotHistoryOrDefaultNames(excluding: slot, defaults: defaults)
        for other in ExternalDirectorySlot.allCases where other != slot {
            names.insert(targetDirectoryName(for: other, defaults: defaults).lowercased())
            if let planned = plannedNames?[other] {
                names.insert(planned.lowercased())
            }
        }
        return names
    }

    private static func directoryExists(
        at url: URL,
        within root: URL,
        fileManager: FileManager
    ) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let isCandidate = exists
            ? isDirectory.boolValue
            : (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
        guard isCandidate else { return false }

        let resolvedPath = url.resolvingSymlinksInPath().path
        let rootPath = root.path.hasSuffix("/") ? String(root.path.dropLast()) : root.path
        return resolvedPath == rootPath || resolvedPath.hasPrefix(rootPath + "/")
    }

    private static func realDirectoryExists(at url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        return (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) == nil
    }
}
