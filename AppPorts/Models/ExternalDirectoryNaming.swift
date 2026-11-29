//
//  ExternalDirectoryNaming.swift
//  AppPorts
//

import Foundation

/// 外置存储上「按类型分类」的目录名，可由用户自定义。
///
/// ## 为什么需要它
///
/// `DataDirType.rawValue` 历史上被直接当作外置分类目录名使用，其中
/// `dotFolder`（`工具目录`）与 `custom`（`自定义`）是中文，于是外置路径出现
/// `.../工具目录/bun` 这种中文目录；界面切成英文也改不了，因为路径走的是
/// `rawValue` 而不是本地化后的显示名。
///
/// 与其把名字硬编码成另一种语言，不如交给用户配置：已经有中文目录的用户可以
/// 保持默认，新用户可以直接用 ASCII 名字。
///
/// ## 关键约束：不影响现存的迁移关系
///
/// 1. **不改 `rawValue`**。`rawValue` 是记录里的持久化标识
///    （`container-mounts.plist`、`migration-task-history.json`、
///    `ManagedDataLinkRecord.dataDirType`），改它会让旧记录解不出来。
/// 2. **只影响「新建」路径**。已有迁移的绝对路径存在各自记录里
///    （`destinationPath` / `mountPointPath`），本设置的解析结果不会被回写。
/// 3. **存在性回退**。改了名字以后，如果新名字的目录还不存在、而旧名字的目录
///    已经在用，解析结果会**回退到旧名字**。这样扫描器仍然能找到既有目录，
///    既有的「待接回 / 已链接」状态不会因为一次改名而误判成丢失。
///
/// TODO: 后续可以增加一个「批量把现存外置目录改名到新自定义名」的异步迁移任务。
/// 那需要逐条读回迁移记录、校验卷与软链、在同一个异步任务里改名并回写记录，
/// 失败可回滚；在当前实现里，改名只对新迁移生效，旧目录仍按旧名使用。
enum ExternalDirectoryNaming {

    /// 只保存与默认值不同的项：`[DataDirType.rawValue: 用户指定的目录名]`。
    private static let overridesKey = "externalDirectoryNameOverrides"

    /// 每个类型历史上用过的目录名（新的在前），用于改名后仍能找到既有目录：
    /// `[DataDirType.rawValue: [目录名]]`。
    ///
    /// 只靠「配置名 → 默认名」两级回退是不够的：用户把 `工具目录` 设成 `tools`、
    /// 迁移完成后再改成 `tools222`，此时配置名和默认名在盘上都不存在，回退失败，
    /// 既有软链就会被判成「待规范」。把用过的名字记下来，解析时按新→旧依次探测，
    /// 才能真正做到“改名不影响已有迁移”。
    private static let historyKey = "externalDirectoryNameHistory"

    /// 历史最多保留条数，避免无限增长。
    static let maximumHistoryCount = 8

    /// 目录名长度上限，避免拼出过长路径。
    static let maximumNameLength = 40

    // MARK: - 读取

    /// 所有用户自定义项（键为 `DataDirType.rawValue`）。
    static func overrides() -> [String: String] {
        (UserDefaults.standard.dictionary(forKey: overridesKey) as? [String: String]) ?? [:]
    }

    /// 所有历史名（键为 `DataDirType.rawValue`，值为新的在前的名字数组）。
    static func histories() -> [String: [String]] {
        (UserDefaults.standard.dictionary(forKey: historyKey) as? [String: [String]]) ?? [:]
    }

    /// 某类型历史上用过的名字，新的在前。
    static func history(for type: DataDirType) -> [String] {
        histories()[type.rawValue] ?? []
    }

    /// 用户为某类型显式设置的名字；没有设置或设置非法时返回 `nil`。
    static func configuredName(for type: DataDirType) -> String? {
        guard let value = overrides()[type.rawValue] else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidName(trimmed) ? trimmed : nil
    }

    /// 解析某类型该用的外置目录名。
    ///
    /// 传入 `externalRoot` 时按「配置名 → 历史名（新→旧）→ 默认名」顺序探测磁盘上
    /// 已存在的目录，返回第一个命中的名字；一个都不存在时返回配置名（用于新建）。
    /// 这样无论用户改过几次名字，只要旧目录还在，既有迁移关系就不会被打断。
    ///
    /// 候选目录必须**解析软链后仍位于 `externalRoot` 之内**：分类目录若被换成指向
    /// 内置盘或另一卷的软链，跟随它会让新迁移写到用户所选存储之外。
    ///
    /// 传 `nil` 时只返回配置值（用于设置界面展示，不做磁盘探测）。
    static func directoryName(for type: DataDirType, externalRoot: URL? = nil) -> String {
        let configured = configuredName(for: type) ?? type.defaultExternalDirectoryName
        guard let externalRoot else { return configured }

        let fileManager = FileManager.default
        let resolvedRoot = externalRoot.resolvingSymlinksInPath()
        for candidate in candidateNames(for: type, configured: configured)
        where directoryExists(
            at: externalRoot.appendingPathComponent(candidate),
            within: resolvedRoot,
            fileManager: fileManager
        ) {
            return candidate
        }
        return configured
    }

    /// 解析候选链：配置名 → 历史名（新→旧，去重）→ 默认名。
    private static func candidateNames(for type: DataDirType, configured: String) -> [String] {
        var result: [String] = [configured]
        for name in history(for: type) where !result.contains(name) {
            result.append(name)
        }
        let fallback = type.defaultExternalDirectoryName
        if !result.contains(fallback) {
            result.append(fallback)
        }
        return result
    }

    /// 展示用：该类型当前生效的名字（不回退，仅反映配置）。
    static func displayName(for type: DataDirType) -> String {
        configuredName(for: type) ?? type.defaultExternalDirectoryName
    }

    static func isCustomized(_ type: DataDirType) -> Bool {
        configuredName(for: type) != nil
    }

    // MARK: - 写入

    /// 设置某类型的目录名。
    ///
    /// 约定：
    /// - `nil`、空串、全空白 → **清除**自定义，回到默认名（返回 `true`）；
    /// - 与默认名相同 → 清除；
    /// - 其余必须通过 `isValidName`，**不做静默 trim**：首尾带空白的输入直接拒绝，
    ///   否则设置界面提示的“首尾不能有空白”会和实际行为不一致。
    ///
    /// 每次真正改名时，会把**改之前那个名字**记进历史，供解析时回退探测。
    /// 这是“改名不影响已有迁移”的关键：旧目录还在原名字下时，解析会继续用它。
    @discardableResult
    static func setDirectoryName(_ name: String?, for type: DataDirType) -> Bool {
        let candidate = name ?? ""
        var values = overrides()
        let previousName = configuredName(for: type) ?? type.defaultExternalDirectoryName

        let isBlank = candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let removing = isBlank || candidate == type.defaultExternalDirectoryName
        if !removing, !isValidName(candidate) {
            return false
        }

        if removing {
            values.removeValue(forKey: type.rawValue)
        } else {
            values[type.rawValue] = candidate
        }

        if values.isEmpty {
            UserDefaults.standard.removeObject(forKey: overridesKey)
        } else {
            UserDefaults.standard.set(values, forKey: overridesKey)
        }

        // 旧名字与最终生效的名字不同，说明发生过改名：留下历史备查。
        let nextName = removing ? type.defaultExternalDirectoryName : candidate
        if previousName != nextName, isValidName(previousName) {
            rememberName(previousName, for: type)
        }
        return true
    }

    /// 把某个名字追加进历史（新的在前，去重，限长）。
    static func rememberName(_ name: String, for type: DataDirType) {
        guard isValidName(name) else { return }
        var all = histories()
        var names = all[type.rawValue] ?? []
        names.removeAll { $0 == name }
        names.insert(name, at: 0)
        if names.count > maximumHistoryCount {
            names = Array(names.prefix(maximumHistoryCount))
        }
        all[type.rawValue] = names
        UserDefaults.standard.set(all, forKey: historyKey)
    }

    /// 从一条真实的迁移目标里学习该类型实际使用的目录名。
    ///
    /// 迁移目标形如 `<externalRoot>/<分类目录>/<数据目录>`，第一段就是分类目录名。
    /// 学到以后，即使配置被清空/改名、或用户从旧版本升级上来（历史为空），
    /// 解析也能回退到这个真实在用的名字，不会把既有迁移判成「待规范」。
    ///
    /// - Returns: 学到（或已在历史中）的目录名；目标不在 `externalRoot` 之下时返回 `nil`。
    @discardableResult
    static func learnDirectoryName(from destination: URL, externalRoot: URL, for type: DataDirType) -> String? {
        let rootPath = externalRoot.standardizedFileURL.path
        let targetPath = destination.standardizedFileURL.path
        guard targetPath.hasPrefix(rootPath + "/") else { return nil }

        let relative = String(targetPath.dropFirst(rootPath.count + 1))
        guard let name = relative.split(separator: "/").first.map(String.init),
              isValidName(name) else { return nil }

        // 已经在候选链里就不必重复写盘。
        if !history(for: type).contains(name) {
            rememberName(name, for: type)
        }
        return name
    }

    /// 恢复某类型的默认目录名。
    static func reset(_ type: DataDirType) {
        setDirectoryName(nil, for: type)
    }

    /// 恢复全部类型的默认目录名。
    ///
    /// 与 `reset(_:)` 一致：清空自定义之前先把当前生效的名字记进历史。
    /// 否则已按旧名字迁移、但本地软链暂时缺失的目录会失去回退候选，
    /// 下次扫描不再探测 `externalRoot/<旧名>`，该副本就再也不会被识别为「待接回」。
    static func resetAll() {
        for (rawValue, name) in overrides() {
            guard let type = DataDirType(rawValue: rawValue) else { continue }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != type.defaultExternalDirectoryName, isValidName(trimmed) {
                rememberName(trimmed, for: type)
            }
        }
        UserDefaults.standard.removeObject(forKey: overridesKey)
    }

    /// 清空历史（测试与“彻底重置”用）。
    static func resetHistory() {
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    // MARK: - 校验

    /// 目录名是否可以安全地当作单个路径分量。
    ///
    /// 拒绝：空、含 `/` 或 `:`（路径分隔与 APFS 保留）、首尾空白、`.`/`..`、
    /// 以 `.` 开头（会被当作隐藏目录，且与 `~/.xxx` 混淆）、超长。
    static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= maximumNameLength else { return false }
        guard name != ".", name != "..", !name.hasPrefix(".") else { return false }
        guard !name.contains("/"), !name.contains(":") else { return false }
        guard name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        // 控制字符与换行会破坏 shell、日志与文件系统表示。
        guard !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return false
        }
        return true
    }

    /// 校验失败原因，供设置界面提示。
    ///
    /// 只用一条通用文案：具体规则（不能含 `/`、`:`，不能以点开头等）在设置界面
    /// 作为固定说明展示，避免把多种错误分别做成多条待翻译字符串。
    static func validationMessage(for name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // 空值表示“清除自定义、回到默认”，是合法输入，不报错。
        if trimmed.isEmpty { return nil }
        return isValidName(name) ? nil : "名称不合法".localized
    }

    // MARK: - 私有

    /// 候选目录是否存在，且解析软链后仍位于 `root` 之内。
    ///
    /// `fileExists` 会跟随软链。若分类目录被换成指向内置盘或另一卷的软链，
    /// 仅凭存在性判断就会选中它，后续新迁移会被写到用户所选存储之外。
    /// 因此这里对候选路径做一次软链解析，并与已解析的根目录比较。
    private static func directoryExists(
        at url: URL,
        within root: URL,
        fileManager: FileManager
    ) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
        // 外置目录可能是挂载点或软链，`fileExists` 在少数情况下会落空，再看一次软链。
        let isCandidate = exists
            ? isDirectory.boolValue
            : (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
        guard isCandidate else { return false }

        let resolvedPath = url.resolvingSymlinksInPath().path
        let rootPath = root.path.hasSuffix("/") ? String(root.path.dropLast()) : root.path
        return resolvedPath == rootPath || resolvedPath.hasPrefix(rootPath + "/")
    }

    /// 真正支持自定义目录名的类型。
    ///
    /// 只有 `dotFolder` 与 `custom` 的外置路径由本层决定：它们的分类目录就是
    /// `<externalRoot>/<目录名>/…`。其余类型的路径在 `~/Library` 之下，迁移后按
    /// `Library` 相对结构平铺到 `<externalRoot>/<相对路径>`，分类目录名由该结构
    /// 本身决定，自定义名字不会生效也不应生效——改了会让既有迁移整体错位。
    static let customizableTypes: [DataDirType] = [.dotFolder, .custom]

    static func supportsCustomName(_ type: DataDirType) -> Bool {
        customizableTypes.contains(type)
    }
}
