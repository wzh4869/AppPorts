import Foundation
import Testing
@testable import AppPorts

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

    private func makeDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "org.appports.tests.naming.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func cleanDefaults(_ suiteName: String) {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    @Test("三个专属槽位的默认名规范为 AppPorts_xxx，且 DataDirType.rawValue 保持不变")
    func defaultNamesAndRawValues() {
        #expect(ExternalDirectorySlot.tools.defaultName == "AppPorts_Tools")
        #expect(ExternalDirectorySlot.shortcuts.defaultName == "AppPorts_Shortcuts")
        #expect(ExternalDirectorySlot.custom.defaultName == "AppPorts_Custom")

        #expect(DataDirType.dotFolder.rawValue == "工具目录")
        #expect(DataDirType.custom.rawValue == "自定义")
        #expect(DataDirType.dotFolder.legacyExternalDirectoryName == "工具目录")
        #expect(DataDirType.custom.legacyExternalDirectoryName == "自定义")
        #expect(DataDirType.dotFolder.defaultExternalDirectoryName == "AppPorts_Tools")
        #expect(DataDirType.custom.defaultExternalDirectoryName == "AppPorts_Custom")
        #expect(DataDirType.applicationSupport.defaultExternalDirectoryName == "Application Support")
    }

    @Test("外置盘已有旧中文目录时，改名后写入目标仍使用新配置名（读写分离回归）")
    func targetNameDoesNotFallBackWhenLegacyExists() throws {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        // 模拟老用户盘上已有「工具目录/.gradle」
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("工具目录/.gradle"),
            withIntermediateDirectories: true
        )

        #expect(ExternalDirectoryNaming.setDirectoryName("AppPorts_tools", for: .tools, defaults: defaults))
        // 写入目标绝不能再被旧的「工具目录」拉回去
        #expect(ExternalDirectoryNaming.targetDirectoryName(for: .tools, defaults: defaults) == "AppPorts_tools")
        #expect(ExternalDirectoryNaming.targetDirectoryName(for: .dotFolder, defaults: defaults) == "AppPorts_tools")
    }

    @Test("既有的旧中文名与历史名目录在判定已链接时全部兼容，不误报待规范")
    func matchesAnyCandidateDestinationAcceptsLegacyAndHistory() throws {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        let legacyItem = root.appendingPathComponent("工具目录/.gradle")
        let historyItem = root.appendingPathComponent("tools_v1/.npm")
        let targetItem = root.appendingPathComponent("tools_v2/.cargo")
        try FileManager.default.createDirectory(at: legacyItem, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: historyItem, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetItem, withIntermediateDirectories: true)

        #expect(ExternalDirectoryNaming.setDirectoryName("tools_v1", for: .tools, defaults: defaults))
        #expect(ExternalDirectoryNaming.setDirectoryName("tools_v2", for: .tools, defaults: defaults))

        #expect(ExternalDirectoryNaming.matchesAnyCandidateDestination(
            legacyItem, itemName: ".gradle", for: .tools, externalRoot: root, defaults: defaults
        ))
        #expect(ExternalDirectoryNaming.matchesAnyCandidateDestination(
            historyItem, itemName: ".npm", for: .tools, externalRoot: root, defaults: defaults
        ))
        #expect(ExternalDirectoryNaming.matchesAnyCandidateDestination(
            targetItem, itemName: ".cargo", for: .tools, externalRoot: root, defaults: defaults
        ))
        // 落在外置根目录之外的目录不能误算成受管候选
        let outsideItem = root.appendingPathComponent("unrelated/.gradle")
        try FileManager.default.createDirectory(at: outsideItem, withIntermediateDirectories: true)
        #expect(!ExternalDirectoryNaming.matchesAnyCandidateDestination(
            outsideItem, itemName: ".gradle", for: .tools, externalRoot: root, defaults: defaults
        ))
    }

    @Test("新旧父目录并存时，待接回扫描仍能找到旧目录里的具体副本")
    func findExistingItemPathChecksAcrossNewAndLegacyFolders() throws {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        let newFolder = root.appendingPathComponent("AppPorts_tools")
        let legacyGradle = root.appendingPathComponent("工具目录/.gradle")
        try FileManager.default.createDirectory(at: newFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacyGradle, withIntermediateDirectories: true)

        #expect(ExternalDirectoryNaming.setDirectoryName("AppPorts_tools", for: .tools, defaults: defaults))

        let found = ExternalDirectoryNaming.findExistingItemPath(
            itemName: ".gradle",
            for: .tools,
            externalRoot: root,
            defaults: defaults
        )
        #expect(found?.standardizedFileURL.path == legacyGradle.standardizedFileURL.path)
    }

    @Test("逃出 externalRoot 的软链分类目录不被识别为合法候选")
    func rejectsSymlinkEscapingRoot() throws {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let root = try makeTempRoot()
        let outside = try makeTempRoot()
        defer { cleanUp(root); cleanUp(outside) }

        ExternalDirectoryNaming.rememberName("tools", for: .tools, defaults: defaults)
        #expect(ExternalDirectoryNaming.setDirectoryName("tools222", for: .tools, defaults: defaults))

        let escapedTarget = outside.appendingPathComponent("escaped")
        try FileManager.default.createDirectory(at: escapedTarget.appendingPathComponent(".gradle"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("tools"),
            withDestinationURL: escapedTarget
        )

        #expect(ExternalDirectoryNaming.existingCandidateDirectories(for: .tools, externalRoot: root, defaults: defaults).isEmpty)
        #expect(!ExternalDirectoryNaming.matchesAnyCandidateDestination(
            root.appendingPathComponent("tools/.gradle"),
            itemName: ".gradle",
            for: .tools,
            externalRoot: root,
            defaults: defaults
        ))
        #expect(ExternalDirectoryNaming.findExistingItemPath(
            itemName: ".gradle", for: .tools, externalRoot: root, defaults: defaults
        ) == nil)
    }

    @Test("指向根内的软链分类目录仍然被接受")
    func acceptsSymlinkInsideRoot() throws {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        ExternalDirectoryNaming.rememberName("tools", for: .tools, defaults: defaults)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("real-tools/.gradle"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("tools"),
            withDestinationURL: root.appendingPathComponent("real-tools")
        )

        #expect(ExternalDirectoryNaming.matchesAnyCandidateDestination(
            root.appendingPathComponent("tools/.gradle"),
            itemName: ".gradle",
            for: .tools,
            externalRoot: root,
            defaults: defaults
        ))
    }

    @Test("禁止非法字符、系统保留目录名与跨槽位重名")
    func rejectsInvalidReservedAndDuplicateNames() {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        for invalid in ["a/b", "a:b", ".", "..", ".hidden", " lead", "trail ", "line\nbreak"] {
            #expect(!ExternalDirectoryNaming.isValidName(invalid))
            #expect(!ExternalDirectoryNaming.setDirectoryName(invalid, for: .tools, defaults: defaults))
        }

        for reserved in ["AppPorts.noindex", "appports.noindex", "Application Support", "Caches", "Containers", "Library", "Applications"] {
            #expect(ExternalDirectoryNaming.isReservedName(reserved))
            #expect(!ExternalDirectoryNaming.setDirectoryName(reserved, for: .tools, defaults: defaults))
            #expect(ExternalDirectoryNaming.validationMessage(for: reserved, slot: .tools, defaults: defaults) != nil)
        }

        #expect(ExternalDirectoryNaming.setDirectoryName("SharedFolder", for: .tools, defaults: defaults))
        #expect(!ExternalDirectoryNaming.setDirectoryName("sharedfolder", for: .shortcuts, defaults: defaults))
        #expect(ExternalDirectoryNaming.validationMessage(
            for: "SharedFolder",
            slot: .shortcuts,
            plannedNames: [.tools: "SharedFolder", .shortcuts: "SharedFolder", .custom: "AppPorts_Custom"],
            defaults: defaults
        ) != nil)
    }

    @Test("批量更新支持互不相交改名，并禁止跨槽位占用默认名、历史名或直接互换")
    func batchUpdateAllowsDisjointRenamesAndRejectsCrossSlotOverlap() {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        #expect(ExternalDirectoryNaming.setDirectoryNames([
            .tools: "FolderA",
            .shortcuts: "FolderB",
            .custom: "FolderC",
        ], defaults: defaults))

        #expect(ExternalDirectoryNaming.targetDirectoryName(for: .tools, defaults: defaults) == "FolderA")
        #expect(ExternalDirectoryNaming.targetDirectoryName(for: .shortcuts, defaults: defaults) == "FolderB")
        #expect(ExternalDirectoryNaming.targetDirectoryName(for: ExternalDirectorySlot.custom, defaults: defaults) == "FolderC")

        // 把 shortcuts 改离 AppPorts_Shortcuts 后，tools 不得再占用 AppPorts_Shortcuts 或「应用数据目录」
        #expect(!ExternalDirectoryNaming.setDirectoryName("AppPorts_Shortcuts", for: .tools, defaults: defaults))
        #expect(!ExternalDirectoryNaming.setDirectoryName("appports_shortcuts", for: .tools, defaults: defaults))
        #expect(!ExternalDirectoryNaming.setDirectoryName("应用数据目录", for: .tools, defaults: defaults))
        #expect(ExternalDirectoryNaming.validationMessage(for: "AppPorts_Shortcuts", slot: .tools, defaults: defaults) != nil)
        #expect(ExternalDirectoryNaming.validationMessage(for: "应用数据目录", slot: .tools, defaults: defaults) != nil)

        // tools 曾用过的历史名/当前名不能分配给 shortcuts（包括批量直接互换）
        #expect(!ExternalDirectoryNaming.setDirectoryName("FolderA", for: .shortcuts, defaults: defaults))
        #expect(!ExternalDirectoryNaming.setDirectoryNames([
            .tools: "FolderB",
            .shortcuts: "FolderA",
        ], defaults: defaults))
        #expect(ExternalDirectoryNaming.setDirectoryName("FolderA_Next", for: .tools, defaults: defaults))
        #expect(!ExternalDirectoryNaming.setDirectoryName("FolderA", for: .shortcuts, defaults: defaults))
        #expect(ExternalDirectoryNaming.validationMessage(for: "FolderA", slot: .shortcuts, defaults: defaults) != nil)

        // 同一槽位切回自己的默认名或自己的历史名仍然允许
        #expect(ExternalDirectoryNaming.setDirectoryName("FolderA", for: .tools, defaults: defaults))
        #expect(ExternalDirectoryNaming.setDirectoryName(nil, for: .tools, defaults: defaults))
        #expect(ExternalDirectoryNaming.targetDirectoryName(for: .tools, defaults: defaults) == "AppPorts_Tools")
    }

    @Test("历史记录按新到旧去重且有长度上限，resetAll 保留生效名")
    func historyAndResetAll() {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        for index in 0..<(ExternalDirectoryNaming.maximumHistoryCount + 4) {
            #expect(ExternalDirectoryNaming.setDirectoryName("t\(index)", for: .tools, defaults: defaults))
        }
        #expect(ExternalDirectoryNaming.history(for: .tools, defaults: defaults).count <= ExternalDirectoryNaming.maximumHistoryCount)

        #expect(ExternalDirectoryNaming.setDirectoryName("tools_active", for: .tools, defaults: defaults))
        #expect(ExternalDirectoryNaming.setDirectoryName("shortcuts_active", for: .shortcuts, defaults: defaults))
        ExternalDirectoryNaming.resetAll(defaults: defaults)

        #expect(ExternalDirectoryNaming.configuredName(for: .tools, defaults: defaults) == nil)
        #expect(ExternalDirectoryNaming.configuredName(for: .shortcuts, defaults: defaults) == nil)
        #expect(ExternalDirectoryNaming.history(for: .tools, defaults: defaults).contains("tools_active"))
        #expect(ExternalDirectoryNaming.history(for: .shortcuts, defaults: defaults).contains("shortcuts_active"))
    }

    @Test("learnDirectoryName 仅学习根内有效目录并保持幂等")
    func learningBehavior() throws {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let root = try makeTempRoot()
        let other = try makeTempRoot()
        defer { cleanUp(root); cleanUp(other) }

        let validDest = root.appendingPathComponent("custom_tools/.gradle")
        try FileManager.default.createDirectory(at: validDest, withIntermediateDirectories: true)

        #expect(ExternalDirectoryNaming.learnDirectoryName(from: validDest, externalRoot: root, for: .tools, defaults: defaults) == "custom_tools")
        #expect(ExternalDirectoryNaming.learnDirectoryName(from: validDest, externalRoot: root, for: .tools, defaults: defaults) == "custom_tools")
        #expect(ExternalDirectoryNaming.history(for: .tools, defaults: defaults) == ["custom_tools"])

        let outsideDest = other.appendingPathComponent("elsewhere/.gradle")
        #expect(ExternalDirectoryNaming.learnDirectoryName(from: outsideDest, externalRoot: root, for: .tools, defaults: defaults) == nil)
    }

    @Test("customizableTypes 维持仅包含 dotFolder 与 custom")
    func customizableTypesCompatibility() {
        #expect(ExternalDirectoryNaming.customizableTypes == [.dotFolder, .custom])
        #expect(ExternalDirectoryNaming.supportsCustomName(.dotFolder))
        #expect(ExternalDirectoryNaming.supportsCustomName(.custom))
        for type in DataDirType.allCases where type != .dotFolder && type != .custom {
            #expect(!ExternalDirectoryNaming.supportsCustomName(type))
        }
    }

    @Test("不区分大小写卷下仅大小写不同的别名按物理目录身份去重，不重复列为旧目录")
    func deduplicatesCaseOnlyAliasByPhysicalDirectoryIdentity() throws {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let root = try makeTempRoot()
        defer { cleanUp(root) }

        #expect(ExternalDirectoryNaming.setDirectoryName("AppPorts_tools", for: .tools, defaults: defaults))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("AppPorts_tools/.gradle"),
            withIntermediateDirectories: true
        )

        // 恢复默认 AppPorts_Tools（与 AppPorts_tools 仅大小写不同）
        ExternalDirectoryNaming.reset(.tools, defaults: defaults)

        let isCaseSensitive = (try? root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? false
        let candidates = ExternalDirectoryNaming.existingCandidateDirectories(for: .tools, externalRoot: root, defaults: defaults)
        let legacy = ExternalDirectoryNaming.legacyExistingDirectories(for: .tools, externalRoot: root, defaults: defaults)

        if isCaseSensitive {
            #expect(candidates.count == 1)
            #expect(legacy.count == 1)
        } else {
            #expect(candidates.count == 1)
            #expect(legacy.isEmpty)

            // 清空历史后仍能通过拓扑兼容识别 AppPorts_tools/.gradle，不误报待规范
            ExternalDirectoryNaming.resetHistory(defaults: defaults)
            #expect(ExternalDirectoryNaming.matchesAnyCandidateDestination(
                root.appendingPathComponent("AppPorts_tools/.gradle"),
                itemName: ".gradle",
                for: .tools,
                externalRoot: root,
                defaults: defaults
            ))
        }
    }

    @Test("写入目标根目录防逃逸校验：允许新建、真实目录和根内软链，拒绝根外软链/悬空软链/指向根自身/普通文件")
    func validatesCategoryDestinationWithinSelectedRoot() throws {
        let root = try makeTempRoot()
        let outside = try makeTempRoot()
        defer { cleanUp(root); cleanUp(outside) }
        let fm = FileManager.default

        // 不存在的目录（首次迁移待创建）允许
        #expect(ExternalDirectoryNaming.isValidCategoryDestination(
            root.appendingPathComponent("AppPorts_Tools", isDirectory: true),
            under: root,
            fileManager: fm
        ))

        // 真实目录与根内多层目录允许
        let realTools = root.appendingPathComponent("real-tools", isDirectory: true)
        try fm.createDirectory(at: realTools, withIntermediateDirectories: true)
        #expect(ExternalDirectoryNaming.isValidCategoryDestination(realTools, under: root, fileManager: fm))

        // 指向根内的软链允许
        let insideSymlink = root.appendingPathComponent("inside-link", isDirectory: true)
        try fm.createSymbolicLink(at: insideSymlink, withDestinationURL: realTools)
        #expect(ExternalDirectoryNaming.isValidCategoryDestination(insideSymlink, under: root, fileManager: fm))

        // 逃出根目录的软链拒绝
        let outsideDir = outside.appendingPathComponent("internal-target", isDirectory: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let escapingSymlink = root.appendingPathComponent("AppPorts_Tools", isDirectory: true)
        try fm.createSymbolicLink(at: escapingSymlink, withDestinationURL: outsideDir)
        #expect(!ExternalDirectoryNaming.isValidCategoryDestination(escapingSymlink, under: root, fileManager: fm))

        // 指向根目录本身的软链拒绝
        let selfSymlink = root.appendingPathComponent("self-link", isDirectory: true)
        try fm.createSymbolicLink(at: selfSymlink, withDestinationURL: root)
        #expect(!ExternalDirectoryNaming.isValidCategoryDestination(selfSymlink, under: root, fileManager: fm))

        // 悬空软链拒绝
        let danglingSymlink = root.appendingPathComponent("dangling-link", isDirectory: true)
        try fm.createSymbolicLink(at: danglingSymlink, withDestinationURL: outside.appendingPathComponent("missing"))
        #expect(!ExternalDirectoryNaming.isValidCategoryDestination(danglingSymlink, under: root, fileManager: fm))

        // 同名普通文件拒绝
        let fileEntry = root.appendingPathComponent("not-a-dir")
        try Data("x".utf8).write(to: fileEntry)
        #expect(!ExternalDirectoryNaming.isValidCategoryDestination(fileEntry, under: root, fileManager: fm))
    }
}
