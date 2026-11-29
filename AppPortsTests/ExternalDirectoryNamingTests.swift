import Foundation
import Testing
@testable import AppPorts

/// `ExternalDirectoryNaming` 的行为约束。
///
/// 最重要的不变量（用户明确要求）：
/// **自定义目录名不可以影响现存的迁移关系。**
/// 这里用真实临时目录验证「存在性回退」：旧名字的目录存在时，
/// 即使配置了新名字，解析结果仍然回到旧名字，扫描器因此不会把
/// 既有目录误判成丢失。
@Suite(.serialized)
struct ExternalDirectoryNamingTests {

    private func makeTempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPortsNamingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func cleanUp(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    @Test("默认值与 rawValue 一致，保证历史目录仍能对上")
    func defaultMatchesRawValue() {
        for type in DataDirType.allCases {
            #expect(type.defaultExternalDirectoryName == type.rawValue)
        }
    }

    @Test("未配置时解析结果就是默认名")
    func fallsBackToDefault() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        for type in DataDirType.allCases {
            #expect(ExternalDirectoryNaming.directoryName(for: type, externalRoot: root)
                    == type.defaultExternalDirectoryName)
        }
    }

    @Test("配置生效后新目录使用新名字")
    func usesConfiguredName() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        #expect(ExternalDirectoryNaming.setDirectoryName("ToolDirectories", for: .dotFolder))
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "ToolDirectories")
        #expect(ExternalDirectoryNaming.isCustomized(.dotFolder))
    }

    @Test("旧名字目录仍在使用时回退到旧名字，不打断现存迁移关系")
    func fallsBackWhileLegacyDirectoryExists() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        // 模拟「已经迁移过的用户」：外置盘上存在旧名字目录
        let legacyName = DataDirType.dotFolder.defaultExternalDirectoryName
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(legacyName), withIntermediateDirectories: true
        )

        #expect(ExternalDirectoryNaming.setDirectoryName("ToolDirectories", for: .dotFolder))
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == legacyName)
    }

    @Test("新名字目录已就位后改用新名字")
    func switchesOnceConfiguredDirectoryExists() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        let legacyName = DataDirType.dotFolder.defaultExternalDirectoryName
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(legacyName), withIntermediateDirectories: true
        )
        #expect(ExternalDirectoryNaming.setDirectoryName("ToolDirectories", for: .dotFolder))

        // 旧目录被搬走/改名后，解析应改用配置名
        try FileManager.default.removeItem(at: root.appendingPathComponent(legacyName))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("ToolDirectories"), withIntermediateDirectories: true
        )
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "ToolDirectories")
    }

    @Test("非法名称被拒绝，不会写入")
    func rejectsInvalidNames() {
        clearAllState()
        defer { clearAllState() }

        // 注意：空串与全空白不在此列——它们表示“清除自定义、回到默认”，是合法操作。
        for invalid in ["a/b", "a:b", ".", "..", ".hidden", " trailing", "trailing ", "line\nbreak"] {
            #expect(!ExternalDirectoryNaming.isValidName(invalid), "不该接受: \(invalid.debugDescription)")
            #expect(!ExternalDirectoryNaming.setDirectoryName(invalid, for: .dotFolder),
                    "不该写入: \(invalid.debugDescription)")
            #expect(ExternalDirectoryNaming.configuredName(for: .dotFolder) == nil)
        }
    }

    @Test("空串与全空白表示清除自定义")
    func blankClearsOverride() {
        clearAllState()
        defer { clearAllState() }

        #expect(ExternalDirectoryNaming.setDirectoryName("Custom", for: .custom))
        #expect(ExternalDirectoryNaming.isCustomized(.custom))

        #expect(ExternalDirectoryNaming.setDirectoryName("", for: .custom))
        #expect(!ExternalDirectoryNaming.isCustomized(.custom))

        #expect(ExternalDirectoryNaming.setDirectoryName("Custom", for: .custom))
        #expect(ExternalDirectoryNaming.setDirectoryName("   ", for: .custom))
        #expect(!ExternalDirectoryNaming.isCustomized(.custom))
    }

    @Test("合法名称被接受，包括中英文与空格")
    func acceptsValidNames() {
        clearAllState()
        defer { clearAllState() }

        for valid in ["ToolDirectories", "tool-directories", "Tool Dir", "工具数据", "A1_b-c"] {
            #expect(ExternalDirectoryNaming.isValidName(valid), "应当接受: \(valid)")
        }
    }

    @Test("清除自定义后回到默认名")
    func resetRestoresDefault() {
        clearAllState()
        defer { clearAllState() }

        #expect(ExternalDirectoryNaming.setDirectoryName("Custom", for: .custom))
        #expect(ExternalDirectoryNaming.isCustomized(.custom))
        ExternalDirectoryNaming.reset(.custom)
        #expect(!ExternalDirectoryNaming.isCustomized(.custom))
        #expect(ExternalDirectoryNaming.displayName(for: .custom) == DataDirType.custom.defaultExternalDirectoryName)
    }

    @Test("设置成默认值等同于未配置，避免留下无意义覆盖")
    func settingDefaultClearsOverride() {
        clearAllState()
        defer { clearAllState() }

        let legacy = DataDirType.dotFolder.defaultExternalDirectoryName
        #expect(ExternalDirectoryNaming.setDirectoryName(legacy, for: .dotFolder))
        #expect(ExternalDirectoryNaming.configuredName(for: .dotFolder) == nil)
    }

    @Test("各类型互不影响")
    func typesAreIndependent() {
        clearAllState()
        defer { clearAllState() }

        #expect(ExternalDirectoryNaming.setDirectoryName("ToolDirectories", for: .dotFolder))
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder) == "ToolDirectories")
        #expect(ExternalDirectoryNaming.directoryName(for: .custom) == DataDirType.custom.defaultExternalDirectoryName)
        #expect(ExternalDirectoryNaming.directoryName(for: .containers) == DataDirType.containers.defaultExternalDirectoryName)
    }

    // MARK: - 改名后仍能找到既有目录（本次修复的核心场景）

    @Test("改名两次后仍解析到实际在用的旧目录")
    func renamingTwiceKeepsExistingDirectory() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        // 第一次改名 tools，并按这个名字迁移（盘上出现 tools/）
        #expect(ExternalDirectoryNaming.setDirectoryName("tools", for: .dotFolder))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("tools"), withIntermediateDirectories: true
        )
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "tools")

        // 第二次改名 tools222：盘上仍是 tools/，解析必须回到 tools
        #expect(ExternalDirectoryNaming.setDirectoryName("tools222", for: .dotFolder))
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "tools")
    }

    @Test("改名会把旧名字记进历史")
    func renameRecordsHistory() {
        clearAllState()
        defer { clearAllState() }

        let fallback = DataDirType.dotFolder.defaultExternalDirectoryName
        #expect(ExternalDirectoryNaming.setDirectoryName("tools", for: .dotFolder))
        #expect(ExternalDirectoryNaming.setDirectoryName("tools222", for: .dotFolder))
        #expect(ExternalDirectoryNaming.history(for: .dotFolder) == ["tools", fallback])
    }

    @Test("历史按新到旧排列且去重")
    func historyIsOrderedAndDeduplicated() {
        clearAllState()
        defer { clearAllState() }

        // 依次 a1 → a2 → a3 → a2：每次记录的是“被替换掉的那个名字”，
        // 所以第 4 次改名记录的是 a3，a2 已存在则不重复插入。
        for name in ["a1", "a2", "a3", "a2"] {
            #expect(ExternalDirectoryNaming.setDirectoryName(name, for: .dotFolder))
        }
        let history = ExternalDirectoryNaming.history(for: .dotFolder)
        #expect(history.first == "a3")
        #expect(history.filter { $0 == "a2" }.count == 1, "a2 不应重复记录")
        #expect(Set(history).count == history.count)
    }

    @Test("历史长度有上限")
    func historyIsBounded() {
        clearAllState()
        defer { clearAllState() }

        for index in 0..<(ExternalDirectoryNaming.maximumHistoryCount + 5) {
            #expect(ExternalDirectoryNaming.setDirectoryName("n\(index)", for: .dotFolder))
        }
        #expect(ExternalDirectoryNaming.history(for: .dotFolder).count
                <= ExternalDirectoryNaming.maximumHistoryCount)
    }

    @Test("新名字目录就位后，优先用新名字而不是历史")
    func configuredWinsWhenDirectoryExists() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        #expect(ExternalDirectoryNaming.setDirectoryName("tools", for: .dotFolder))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("tools"), withIntermediateDirectories: true
        )
        #expect(ExternalDirectoryNaming.setDirectoryName("tools222", for: .dotFolder))

        // 把数据搬到新名字下：两条目录都存在时，配置名优先
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("tools222"), withIntermediateDirectories: true
        )
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "tools222")
    }

    @Test("恢复默认时也走历史回退，不会让既有目录失联")
    func resetFallsBackThroughHistory() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        #expect(ExternalDirectoryNaming.setDirectoryName("tools", for: .dotFolder))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("tools"), withIntermediateDirectories: true
        )

        // 清掉自定义：默认名目录不存在，但历史里的 tools 存在 → 仍用 tools
        ExternalDirectoryNaming.reset(.dotFolder)
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "tools")
    }

    // MARK: - 从真实软链目标自愈（旧版本升级 / 历史为空）

    @Test("历史为空时，能从真实迁移目标学到目录名")
    func learnsFromExistingDestination() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        let destination = root.appendingPathComponent("tools").appendingPathComponent(".gradle")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        #expect(ExternalDirectoryNaming.history(for: .dotFolder).isEmpty)
        let learned = ExternalDirectoryNaming.learnDirectoryName(
            from: destination, externalRoot: root, for: .dotFolder
        )
        #expect(learned == "tools")
        #expect(ExternalDirectoryNaming.history(for: .dotFolder) == ["tools"])

        // 学到之后，解析就能回退到真实目录，而不是默认名
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "tools")
    }

    @Test("学习不会把 externalRoot 之外的路径记进历史")
    func doesNotLearnOutsideRoot() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        let other = try makeTempRoot()
        defer { cleanUp(root); cleanUp(other) }

        let outside = other.appendingPathComponent("elsewhere").appendingPathComponent(".gradle")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        #expect(ExternalDirectoryNaming.learnDirectoryName(
            from: outside, externalRoot: root, for: .dotFolder
        ) == nil)
        #expect(ExternalDirectoryNaming.history(for: .dotFolder).isEmpty)
    }

    @Test("重复学习同一个名字不会产生重复历史")
    func learningIsIdempotent() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        let destination = root.appendingPathComponent("tools").appendingPathComponent(".gradle")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        for _ in 0..<3 {
            ExternalDirectoryNaming.learnDirectoryName(
                from: destination, externalRoot: root, for: .dotFolder
            )
        }
        #expect(ExternalDirectoryNaming.history(for: .dotFolder) == ["tools"])
    }

    // MARK: - 评审反馈回归守卫

    @Test("分类目录是逃出 externalRoot 的软链时不被采纳")
    func rejectsSymlinkEscapingRoot() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        let outside = try makeTempRoot()
        defer { cleanUp(root); cleanUp(outside) }

        // 历史里有 tools，当前配置改成 tools222（盘上不存在）
        ExternalDirectoryNaming.rememberName("tools", for: .dotFolder)
        #expect(ExternalDirectoryNaming.setDirectoryName("tools222", for: .dotFolder))

        // root/tools 指向根外目录：解析软链后逃出 externalRoot，必须跳过
        try FileManager.default.createDirectory(
            at: outside.appendingPathComponent("escaped"), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("tools"),
            withDestinationURL: outside.appendingPathComponent("escaped")
        )

        // 跳过后没有可用候选，回落配置名；若未做边界校验则会被 tools 抢先命中
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "tools222")
    }

    @Test("指向根内的软链目录仍然被采纳")
    func acceptsSymlinkInsideRoot() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        ExternalDirectoryNaming.rememberName("tools", for: .dotFolder)
        #expect(ExternalDirectoryNaming.setDirectoryName("tools222", for: .dotFolder))

        // root/tools 指向根内的真实目录：解析后仍在 externalRoot 之内，应当命中
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("real-tools"), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("tools"),
            withDestinationURL: root.appendingPathComponent("real-tools")
        )

        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "tools")
    }

    @Test("全局恢复默认会先把当前名字记进历史")
    func resetAllRecordsHistory() throws {
        clearAllState()
        defer { clearAllState() }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        #expect(ExternalDirectoryNaming.setDirectoryName("tools", for: .dotFolder))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("tools"), withIntermediateDirectories: true
        )

        ExternalDirectoryNaming.resetAll()

        // 配置已清空，但历史里保留了 tools，解析仍能找到既有目录
        #expect(ExternalDirectoryNaming.configuredName(for: .dotFolder) == nil)
        #expect(ExternalDirectoryNaming.history(for: .dotFolder).contains("tools"))
        #expect(ExternalDirectoryNaming.directoryName(for: .dotFolder, externalRoot: root) == "tools")
    }

    @Test("只有 dotFolder 与 custom 支持自定义目录名")
    func onlyDotFolderAndCustomAreCustomizable() {
        #expect(ExternalDirectoryNaming.customizableTypes == [.dotFolder, .custom])
        #expect(ExternalDirectoryNaming.supportsCustomName(.dotFolder))
        #expect(ExternalDirectoryNaming.supportsCustomName(.custom))
        // 其余类型路径由 ~/Library 相对结构决定，不应暴露为可配置
        for type in DataDirType.allCases where type != .dotFolder && type != .custom {
            #expect(!ExternalDirectoryNaming.supportsCustomName(type), "不应支持: \(type.rawValue)")
        }
    }

    private func clearAllState() {
        ExternalDirectoryNaming.resetAll()
        ExternalDirectoryNaming.resetHistory()
    }
}
