import CryptoKit
import Foundation
import Testing
@testable import AppPorts

@Suite(.serialized)
struct ExternalDirectoryConsolidationTests {

    private func makeWorkspace() throws -> (root: URL, home: URL, external: URL, store: ContainerMountStore) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPortsConsolidationTests-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let external = root.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("container-mounts.plist"))
        return (root, home, external, store)
    }

    private func cleanUp(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func makeDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "org.appports.tests.consolidation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func cleanDefaults(_ suiteName: String) {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    @Test("双语 README 按需生成，绝不覆盖用户修改，且仅受管辅助文件时可安全删除旧目录")
    func readmeGenerationAndSafeRemoval() throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let fm = FileManager.default

        let toolsDir = ws.external.appendingPathComponent("AppPorts_Tools", isDirectory: true)
        try fm.createDirectory(at: toolsDir, withIntermediateDirectories: true)

        ExternalDirectoryReadmeService.ensureReadmeIfNeeded(in: toolsDir, kind: .tools, fileManager: fm)
        let readmeURL = toolsDir.appendingPathComponent(ExternalDirectoryReadmeService.fileName)
        let content = try String(contentsOf: readmeURL, encoding: .utf8)
        #expect(content.contains("AppPorts"))
        #expect(content.contains("This folder is created and managed by"))
        #expect(ExternalDirectoryReadmeService.isManagedReadme(at: readmeURL, fileManager: fm))

        // 仅含受管 README 时可安全删除空旧目录
        #expect(ExternalDirectoryReadmeService.removeDirectoryIfOnlyManagedAuxiliaryFiles(toolsDir, fileManager: fm))
        #expect(!fm.fileExists(atPath: toolsDir.path))

        // 用户改写 README 后，既不覆盖也不自动删除
        try fm.createDirectory(at: toolsDir, withIntermediateDirectories: true)
        try "My own notes".write(to: readmeURL, atomically: true, encoding: .utf8)
        ExternalDirectoryReadmeService.ensureReadmeIfNeeded(in: toolsDir, kind: .tools, fileManager: fm)
        #expect(try String(contentsOf: readmeURL, encoding: .utf8) == "My own notes")
        #expect(!ExternalDirectoryReadmeService.isManagedReadme(at: readmeURL, fileManager: fm))
        #expect(!ExternalDirectoryReadmeService.removeDirectoryIfOnlyManagedAuxiliaryFiles(toolsDir, fileManager: fm))
        #expect(fm.fileExists(atPath: toolsDir.path))
    }

    @Test("AppPorts.noindex 准备时会按需写入双语说明，不破坏搜索排除逻辑")
    func noindexLibraryGetsReadme() throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }

        let library = AppSearchExclusionService.library(in: ws.external)
        try AppSearchExclusionService.prepareLibrary(library)

        let readmeURL = library.appendingPathComponent(ExternalDirectoryReadmeService.fileName)
        #expect(ExternalDirectoryReadmeService.isManagedReadme(at: readmeURL))
        let items = AppSearchExclusionService.applicationItems(in: ws.external)
        #expect(!items.contains(where: { $0.lastPathComponent == "README.md" }))
    }

    @Test("全第一级外置目录（含已存在 Library 一级目录与旧版 README 升级）均包含隐藏项提示且不写进子目录")
    func readmesCoverAllFirstLevelDirectoriesUpgradeV1AndSkipMissingOnes() throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }
        let fm = FileManager.default

        // 1. 全部 5 类模板均包含中英文与 Command + Shift + . 提示
        for kind in ExternalDirectoryReadmeService.DirectoryKind.allStandardKinds {
            let text = ExternalDirectoryReadmeService.content(for: kind)
            #expect(text.contains("Command + Shift + ."))
            #expect(text.contains("AppPorts"))
        }

        // 2. firstLevelTarget 对深层 Containers 子路径只定位到第一级 Containers 目录
        let localNested = ws.home.appendingPathComponent("Library/Containers/com.example.app/Data/Library/Foxmail")
        let destNested = ws.external.appendingPathComponent("Containers/com.example.app/Data/Library/Foxmail")
        let target = ExternalDirectoryReadmeService.firstLevelTarget(
            for: .containers,
            destination: destNested,
            localPath: localNested
        )
        #expect(target?.directory.standardizedFileURL.path == ws.external.appendingPathComponent("Containers").standardizedFileURL.path)
        #expect(target?.kind == .libraryData(.containers))

        // 3. 准备部分已存在的第一级目录（包括一份旧版 v1 README 和一份用户自改 README）
        let toolsDir = ws.external.appendingPathComponent("AppPorts_Tools", isDirectory: true)
        let noindexDir = ws.external.appendingPathComponent("AppPorts.noindex", isDirectory: true)
        let appSupportDir = ws.external.appendingPathComponent("Application Support", isDirectory: true)
        let containerSubDir = ws.external.appendingPathComponent("Containers/com.example.app", isDirectory: true)
        try fm.createDirectory(at: toolsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: noindexDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: containerSubDir, withIntermediateDirectories: true)

        let legacyV1Tools = """
        # AppPorts 工具目录 / AppPorts Tool Directories

        这个目录由 **AppPorts** 自动创建和管理，用于存放从本机主目录迁移到外置存储的命令行与开发工具目录（例如 `.npm`、`~/.gradle`、`.cargo` 等）。

        - 请勿直接在 Finder 中手动删除、重命名或移动本目录中的子文件夹，否则本机主目录中的软链接会失效。
        - 如需将目录迁回本地，或修改此外置目录的名称，请在 **AppPorts** 应用内操作。

        ---

        This folder is created and managed by **AppPorts** to store developer and CLI tool directories (such as `.npm`, `.gradle`, `.cargo`) migrated from your local home folder to external storage.

        - Do not manually delete, rename, or move subfolders here in Finder, or the symbolic links in your home directory will break.
        - To restore directories back to local storage or change this folder name, please use **AppPorts**.
        """
        try legacyV1Tools.write(to: toolsDir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "Custom user note".write(to: appSupportDir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        ExternalDirectoryReadmeService.ensureReadmesForExistingDirectories(in: ws.external, defaults: defaults, fileManager: fm)

        // 旧版受管 README 已升级包含隐藏项提示
        let upgradedTools = try String(contentsOf: toolsDir.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(upgradedTools.contains("Command + Shift + ."))
        // 用户改写的 README 保持原样
        #expect(try String(contentsOf: appSupportDir.appendingPathComponent("README.md"), encoding: .utf8) == "Custom user note")
        // AppPorts.noindex 与 Containers 一级目录均补齐，且不会写进二级子目录，也不会新建不存在的 Caches
        #expect(ExternalDirectoryReadmeService.isManagedReadme(at: noindexDir.appendingPathComponent("README.md"), fileManager: fm))
        #expect(ExternalDirectoryReadmeService.isManagedReadme(at: ws.external.appendingPathComponent("Containers/README.md"), fileManager: fm))
        #expect(!fm.fileExists(atPath: containerSubDir.appendingPathComponent("README.md").path))
        #expect(!fm.fileExists(atPath: ws.external.appendingPathComponent("Caches").path))
    }

    @Test("快捷方式归并迁移受管替身，保留用户自建文件并清理空旧目录")
    func relocateShortcutsMovesManagedEntriesAndPreservesUserFiles() throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let fm = FileManager.default
        let legacyRoot = ws.external.appendingPathComponent("应用数据目录", isDirectory: true)
        let wechatAppDir = legacyRoot.appendingPathComponent("WeChat", isDirectory: true)
        let userAppDir = legacyRoot.appendingPathComponent("UserNotes", isDirectory: true)
        try fm.createDirectory(at: wechatAppDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: userAppDir, withIntermediateDirectories: true)
        ExternalDirectoryReadmeService.ensureReadmeIfNeeded(in: legacyRoot, kind: .shortcuts, fileManager: fm)

        let aliasFile = wechatAppDir.appendingPathComponent("msg（wxid_1）")
        let aliasData = Data("alias-payload".utf8)
        try aliasData.write(to: aliasFile)
        let digest = Data(SHA256.hash(data: aliasData))
        let ownerPlist = wechatAppDir.appendingPathComponent(".appports-alias-VOL1.plist")
        let ownerDict: [String: Any] = ["fileName": aliasFile.lastPathComponent, "digest": digest]
        let plistData = try PropertyListSerialization.data(fromPropertyList: ownerDict, format: .xml, options: 0)
        try plistData.write(to: ownerPlist)

        let userFile = userAppDir.appendingPathComponent("keep.txt")
        try "keep".write(to: userFile, atomically: true, encoding: .utf8)

        #expect(ExternalDirectoryNaming.setDirectoryName("AppPorts_MyShortcuts", for: .shortcuts, defaults: defaults))

        let inspection = AppDataShortcutService.inspectLegacyShortcuts(in: ws.external, defaults: defaults, fileManager: fm)
        #expect(inspection.itemCount == 1)

        let report = AppDataShortcutService.relocateShortcuts(in: ws.external, defaults: defaults, fileManager: fm)
        #expect(report.movedCount == 1)
        #expect(report.failedItems.isEmpty)

        let targetRoot = ws.external.appendingPathComponent("AppPorts_MyShortcuts", isDirectory: true)
        #expect(fm.fileExists(atPath: targetRoot.appendingPathComponent("WeChat/msg（wxid_1）").path))
        #expect(fm.fileExists(atPath: targetRoot.appendingPathComponent("WeChat/.appports-alias-VOL1.plist").path))
        #expect(ExternalDirectoryReadmeService.isManagedReadme(at: targetRoot.appendingPathComponent("README.md"), fileManager: fm))
        // 用户自建文件仍在旧目录中保留
        #expect(fm.fileExists(atPath: userFile.path))
        #expect(!fm.fileExists(atPath: wechatAppDir.path))

        // 仅剩用户文件时不再反复提示「可清理的空旧目录」
        let reInspection = AppDataShortcutService.inspectLegacyShortcuts(in: ws.external, defaults: defaults, fileManager: fm)
        #expect(reInspection.itemCount == 0)
        #expect(reInspection.emptyLegacyDirectories.isEmpty)
    }

    @Test("旧快捷方式目录仅剩空壳应用子文件夹与 .DS_Store 时，单次整理即可彻底清理")
    func consolidateCleansEmptyLegacyAppSubfolder() async throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let fm = FileManager.default
        let legacyRoot = ws.external.appendingPathComponent("应用数据目录", isDirectory: true)
        let emptyAppDir = legacyRoot.appendingPathComponent("BaiduNetdisk", isDirectory: true)
        try fm.createDirectory(at: emptyAppDir, withIntermediateDirectories: true)
        try Data("ds".utf8).write(to: legacyRoot.appendingPathComponent(".DS_Store"))

        let service = ExternalDirectoryConsolidationService(
            homeDir: ws.home,
            mountStore: ws.store,
            runningApplicationsProvider: { [] }
        )

        let plan = await service.inspect(externalRoot: ws.external, defaults: defaults, fileManager: fm)
        #expect(plan.hasWork)
        #expect(plan.emptyLegacyDirectories.contains { $0.standardizedFileURL.path == legacyRoot.standardizedFileURL.path })

        let report = await service.consolidate(plan: plan, defaults: defaults, fileManager: fm)
        #expect(report.failedItems.isEmpty)
        #expect(!fm.fileExists(atPath: emptyAppDir.path))
        #expect(!fm.fileExists(atPath: legacyRoot.path))

        let afterPlan = await service.inspect(externalRoot: ws.external, defaults: defaults, fileManager: fm)
        #expect(!afterPlan.hasWork)
    }

    @Test("一键整理端到端：将旧中文目录数据安全迁移到新自定义目录，并跳过正在运行的应用")
    func consolidateEndToEndAndSkipsRunningApps() async throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let fm = FileManager.default
        let mover = DataDirMover(homeDir: ws.home, store: ws.store)

        // 先用旧名字「工具目录」迁移 .gradle（非运行）和 .npm（模拟关联应用正在运行）
        let gradleLocal = ws.home.appendingPathComponent(".gradle")
        let npmLocal = ws.home.appendingPathComponent(".npm")
        try fm.createDirectory(at: gradleLocal, withIntermediateDirectories: true)
        try fm.createDirectory(at: npmLocal, withIntermediateDirectories: true)
        try Data("gradle".utf8).write(to: gradleLocal.appendingPathComponent("init.gradle"))
        try Data("npm".utf8).write(to: npmLocal.appendingPathComponent("cache.dat"))

        let legacyToolsBase = ws.external.appendingPathComponent("工具目录", isDirectory: true)
        try fm.createDirectory(at: legacyToolsBase, withIntermediateDirectories: true)

        let gradleItem = DataDirItem(
            name: "Gradle", path: gradleLocal, type: .dotFolder,
            priority: .recommended, description: "Gradle"
        )
        _ = try await mover.migrateAndComplete(item: gradleItem, to: legacyToolsBase, progressHandler: nil)

        // 给 .npm 写入带 bundleIdentifier 的受管记录，模拟对应 GUI 应用正在运行
        let npmExternal = legacyToolsBase.appendingPathComponent(".npm")
        try fm.moveItem(at: npmLocal, to: npmExternal)
        try fm.createSymbolicLink(at: npmLocal, withDestinationURL: npmExternal)
        let npmRecord = ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: npmLocal.path,
            destinationPath: npmExternal.path,
            destinationIdentity: try DataPathIdentity.capture(npmExternal),
            appName: "MockToolApp",
            bundleIdentifier: "com.example.mocktool",
            dataDirType: DataDirType.dotFolder.rawValue
        )
        try ws.store.upsertManagedLink(npmRecord)

        // 用户改名为 AppPorts_MyTools
        #expect(ExternalDirectoryNaming.setDirectoryName("AppPorts_MyTools", for: .tools, defaults: defaults))

        let service = ExternalDirectoryConsolidationService(
            homeDir: ws.home,
            mountStore: ws.store,
            mover: mover,
            runningApplicationsProvider: {
                [AppRunningState.RunningApplication(bundleURL: nil, bundleIdentifier: "com.example.mocktool")]
            }
        )

        let plan = await service.inspect(externalRoot: ws.external, defaults: defaults, fileManager: fm)
        #expect(plan.readyLinks.count == 1)
        #expect(plan.readyLinks.first?.localPath.lastPathComponent == ".gradle")
        #expect(plan.runningLinks.count == 1)
        #expect(plan.runningLinks.first?.localPath.lastPathComponent == ".npm")

        let report = await service.consolidate(plan: plan, defaults: defaults, fileManager: fm)
        #expect(report.movedLinksCount == 1)
        #expect(report.skippedRunning.count == 1)
        #expect(report.failedItems.isEmpty)

        // .gradle 已切到 AppPorts_MyTools/.gradle 并生成 README.md
        let newGradleExternal = ws.external.appendingPathComponent("AppPorts_MyTools/.gradle")
        #expect(fm.fileExists(atPath: newGradleExternal.appendingPathComponent("init.gradle").path))
        #expect(try fm.destinationOfSymbolicLink(atPath: gradleLocal.path) == newGradleExternal.path)
        #expect(ExternalDirectoryReadmeService.isManagedReadme(
            at: ws.external.appendingPathComponent("AppPorts_MyTools/README.md"),
            fileManager: fm
        ))

        // 运行中的 .npm 原封不动留在旧目录，旧目录也未被误删
        #expect(try fm.destinationOfSymbolicLink(atPath: npmLocal.path) == npmExternal.path)
        #expect(fm.fileExists(atPath: npmExternal.appendingPathComponent("cache.dat").path))
        #expect(report.retainedOldDirectories.contains(where: { $0.standardizedFileURL.path == legacyToolsBase.standardizedFileURL.path }))
    }

    @Test("不区分大小写卷上仅大小写不同（如 AppPorts_tools 与默认 AppPorts_Tools）不再死循环提示待整理")
    func inspectIgnoresCaseAliasOfTargetDirectoryOnCaseInsensitiveVolume() async throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let fm = FileManager.default
        let isCaseSensitive = (try? ws.external.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? false
        guard !isCaseSensitive else { return }

        let mover = DataDirMover(homeDir: ws.home, store: ws.store)
        let gradleLocal = ws.home.appendingPathComponent(".gradle")
        try fm.createDirectory(at: gradleLocal, withIntermediateDirectories: true)
        try Data("gradle".utf8).write(to: gradleLocal.appendingPathComponent("init.gradle"))

        let lowercaseToolsBase = ws.external.appendingPathComponent("AppPorts_tools", isDirectory: true)
        try fm.createDirectory(at: lowercaseToolsBase, withIntermediateDirectories: true)
        let gradleItem = DataDirItem(
            name: "Gradle", path: gradleLocal, type: .dotFolder,
            priority: .recommended, description: "Gradle"
        )
        _ = try await mover.migrateAndComplete(item: gradleItem, to: lowercaseToolsBase, progressHandler: nil)

        // 先设成 AppPorts_tools，再恢复默认 AppPorts_Tools
        #expect(ExternalDirectoryNaming.setDirectoryName("AppPorts_tools", for: .tools, defaults: defaults))
        ExternalDirectoryNaming.resetAll(defaults: defaults)

        let service = ExternalDirectoryConsolidationService(
            homeDir: ws.home,
            mountStore: ws.store,
            mover: mover,
            runningApplicationsProvider: { [] }
        )
        let plan = await service.inspect(externalRoot: ws.external, defaults: defaults, fileManager: fm)
        #expect(!plan.hasWork)
        #expect(plan.readyLinks.isEmpty)
        #expect(plan.emptyLegacyDirectories.isEmpty)
    }

    @Test("目标分类目录是指向根外的软链时，迁移与归并全部拒绝且不写任何根外文件")
    func blocksMigrationAndConsolidationWhenCategorySymlinkEscapesRoot() async throws {
        let ws = try makeWorkspace()
        let outside = ws.root.appendingPathComponent("outside-internal", isDirectory: true)
        defer { cleanUp(ws.root) }
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let fm = FileManager.default
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)

        // 1. 新迁移目标 AppPorts_Tools 为逃出外置根目录的软链
        let escapingToolsDir = ws.external.appendingPathComponent("AppPorts_Tools", isDirectory: true)
        try fm.createSymbolicLink(at: escapingToolsDir, withDestinationURL: outside)

        let gradleLocal = ws.home.appendingPathComponent(".gradle")
        try fm.createDirectory(at: gradleLocal, withIntermediateDirectories: true)
        try Data("gradle".utf8).write(to: gradleLocal.appendingPathComponent("init.gradle"))
        let gradleItem = DataDirItem(
            name: "Gradle", path: gradleLocal, type: .dotFolder,
            priority: .recommended, description: "Gradle"
        )

        let mover = DataDirMover(homeDir: ws.home, store: ws.store)
        var blockedMigrateError: Error?
        do {
            _ = try await mover.migrateAndComplete(
                item: gradleItem,
                to: escapingToolsDir,
                expectedRoot: ws.external,
                progressHandler: nil
            )
        } catch {
            blockedMigrateError = error
        }
        #expect(blockedMigrateError != nil)
        #expect(!fm.fileExists(atPath: outside.appendingPathComponent(".gradle").path))
        #expect(fm.fileExists(atPath: gradleLocal.appendingPathComponent("init.gradle").path))

        // 2. 旧目录「工具目录」已有合法迁移的 .npm，归并目标 AppPorts_Tools 同样指向根外，归并必须报错保留原状
        let npmLocal = ws.home.appendingPathComponent(".npm")
        try fm.createDirectory(at: npmLocal, withIntermediateDirectories: true)
        try Data("npm".utf8).write(to: npmLocal.appendingPathComponent("cache.dat"))
        let legacyToolsBase = ws.external.appendingPathComponent("工具目录", isDirectory: true)
        try fm.createDirectory(at: legacyToolsBase, withIntermediateDirectories: true)
        let npmItem = DataDirItem(
            name: "npm", path: npmLocal, type: .dotFolder,
            priority: .recommended, description: "npm"
        )
        _ = try await mover.migrateAndComplete(
            item: npmItem,
            to: legacyToolsBase,
            expectedRoot: ws.external,
            progressHandler: nil
        )

        let service = ExternalDirectoryConsolidationService(
            homeDir: ws.home,
            mountStore: ws.store,
            mover: mover,
            runningApplicationsProvider: { [] }
        )
        let plan = await service.inspect(externalRoot: ws.external, defaults: defaults, fileManager: fm)
        #expect(plan.readyLinks.count == 1)

        let report = await service.consolidate(plan: plan, defaults: defaults, fileManager: fm)
        #expect(report.movedLinksCount == 0)
        #expect(!report.failedItems.isEmpty)
        #expect(!fm.fileExists(atPath: outside.appendingPathComponent(".npm").path))
        #expect(fm.fileExists(atPath: legacyToolsBase.appendingPathComponent(".npm/cache.dat").path))
    }

    @Test("README 升级严格按目录类型隔离，不用 shortcuts 模板覆盖 tools README")
    func readmeUpgradeIsScopedByDirectoryKind() throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let fm = FileManager.default

        let toolsDir = ws.external.appendingPathComponent("AppPorts_Tools", isDirectory: true)
        try fm.createDirectory(at: toolsDir, withIntermediateDirectories: true)
        ExternalDirectoryReadmeService.ensureReadmeIfNeeded(in: toolsDir, kind: .tools, fileManager: fm)

        let readmeURL = toolsDir.appendingPathComponent(ExternalDirectoryReadmeService.fileName)
        let before = try String(contentsOf: readmeURL, encoding: .utf8)

        // 使用 .shortcuts 尝试写入或升级 .tools 目录中的 README，不应跨类型覆盖
        ExternalDirectoryReadmeService.ensureReadmeIfNeeded(in: toolsDir, kind: .shortcuts, fileManager: fm)
        let after = try String(contentsOf: readmeURL, encoding: .utf8)
        #expect(after == before)
        #expect(after.contains("Tool Directories"))
        #expect(!after.contains("App Data Shortcuts"))
    }

    @Test("InspectionToken 在代际变更、路径变更或槽位目标变更后失效")
    func inspectionTokenRejectsStaleGenerationsAndSettings() {
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let token = ExternalDirectoryConsolidationService.InspectionToken.capture(
            generation: 1,
            externalRootPath: "/Volumes/DiskA",
            defaults: defaults
        )
        #expect(token.isCurrent(generation: 1, externalRootPath: "/Volumes/DiskA", defaults: defaults))
        #expect(!token.isCurrent(generation: 2, externalRootPath: "/Volumes/DiskA", defaults: defaults))
        #expect(!token.isCurrent(generation: 1, externalRootPath: "/Volumes/DiskB", defaults: defaults))

        #expect(ExternalDirectoryNaming.setDirectoryName("Tools_Renamed", for: .tools, defaults: defaults))
        #expect(!token.isCurrent(generation: 1, externalRootPath: "/Volumes/DiskA", defaults: defaults))
    }

    @Test("「目录迁移」页自定义记录不写入槽位 README，且从槽位归并中排除以避免目标冲突")
    func excludesUserCustomDirsFromSlotConsolidationAndReadme() async throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }

        let fm = FileManager.default
        let mover = DataDirMover(homeDir: ws.home, store: ws.store)

        // 1. 「目录迁移」页迁到普通自选外部基目录，不得生成 Conda/AppPorts_Custom README
        let userBase = ws.external.appendingPathComponent("UserBackups", isDirectory: true)
        let photosLocal = ws.home.appendingPathComponent("PhotosBackup", isDirectory: true)
        try fm.createDirectory(at: userBase, withIntermediateDirectories: true)
        try fm.createDirectory(at: photosLocal, withIntermediateDirectories: true)
        try Data("photo".utf8).write(to: photosLocal.appendingPathComponent("img.dat"))

        let photosConfig = CustomDirConfig(localPath: photosLocal.path, externalBasePath: userBase.path)
        let photosItem = CustomDirPair.pendingMigration(for: photosConfig).local.dataDirItem
        #expect(!photosItem.managesExternalSlotDirectory)
        #expect(ExternalDirectoryReadmeService.firstLevelTarget(
            for: .custom,
            destination: photosConfig.externalDestinationURL,
            localPath: photosLocal,
            managesSlotDirectory: photosItem.managesExternalSlotDirectory
        ) == nil)
        _ = try await mover.migrateAndComplete(item: photosItem, to: userBase, progressHandler: nil)
        #expect(!fm.fileExists(atPath: userBase.appendingPathComponent("README.md").path))

        // 2. 「目录迁移」页若恰好迁到 `<externalRoot>/自定义` 下，槽位归并必须跳过且不破坏 CustomDirScanner 判定
        let legacyCustomRoot = ws.external.appendingPathComponent("自定义", isDirectory: true)
        let projectLocal = ws.home.appendingPathComponent("MyProject", isDirectory: true)
        try fm.createDirectory(at: legacyCustomRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: projectLocal, withIntermediateDirectories: true)
        try Data("proj".utf8).write(to: projectLocal.appendingPathComponent("main.swift"))

        let projectConfig = CustomDirConfig(localPath: projectLocal.path, externalBasePath: legacyCustomRoot.path)
        let encodedConfigs = try JSONEncoder().encode([photosConfig, projectConfig])
        defaults.set(encodedConfigs, forKey: CustomDirConfig.userDefaultsKey)

        let projectItem = CustomDirPair.pendingMigration(for: projectConfig).local.dataDirItem
        _ = try await mover.migrateAndComplete(item: projectItem, to: legacyCustomRoot, progressHandler: nil)
        #expect(!fm.fileExists(atPath: legacyCustomRoot.appendingPathComponent("README.md").path))

        // 同时在 `<externalRoot>/自定义` 下放一个真正的「应用数据」.custom 槽位目录（模拟 Conda）
        let condaLocal = ws.home.appendingPathComponent("anaconda3", isDirectory: true)
        try fm.createDirectory(at: condaLocal, withIntermediateDirectories: true)
        try Data("conda".utf8).write(to: condaLocal.appendingPathComponent("conda-meta.txt"))
        let condaItem = DataDirItem(
            name: "Conda", path: condaLocal, type: .custom,
            priority: .critical, description: "Conda"
        )
        #expect(condaItem.managesExternalSlotDirectory)
        _ = try await mover.migrateAndComplete(item: condaItem, to: legacyCustomRoot, progressHandler: nil)

        let service = ExternalDirectoryConsolidationService(
            homeDir: ws.home,
            mountStore: ws.store,
            mover: mover,
            runningApplicationsProvider: { [] }
        )
        let plan = await service.inspect(externalRoot: ws.external, defaults: defaults, fileManager: fm)
        #expect(plan.readyLinks.count == 1)
        #expect(plan.readyLinks.first?.localPath.lastPathComponent == "anaconda3")

        let report = await service.consolidate(plan: plan, defaults: defaults, fileManager: fm)
        #expect(report.movedLinksCount == 1)
        #expect(report.failedItems.isEmpty)

        // Conda 已整理进 AppPorts_Custom，而用户「目录迁移」条目原封不动且 CustomDirScanner 仍判「已链接」
        #expect(fm.fileExists(atPath: ws.external.appendingPathComponent("AppPorts_Custom/anaconda3/conda-meta.txt").path))
        #expect(fm.fileExists(atPath: legacyCustomRoot.appendingPathComponent("MyProject/main.swift").path))
        let scannedPairs = await CustomDirScanner(fileManager: fm).scan(configs: [projectConfig])
        #expect(scannedPairs.first?.local.status == CustomDirStatus.linked)
    }

    @Test("Saved Application State 说明文档定位、生成与旧版 Saved State 模板升级保持正确")
    func savedApplicationStateReadmeMappingAndLegacyUpgrade() throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }
        let fm = FileManager.default

        let localSaved = ws.home.appendingPathComponent("Library/Saved Application State/com.example.app.savedState")
        let destSaved = ws.external.appendingPathComponent("Saved Application State/com.example.app.savedState")
        let target = ExternalDirectoryReadmeService.firstLevelTarget(
            for: .savedState,
            destination: destSaved,
            localPath: localSaved
        )
        #expect(target?.directory.standardizedFileURL.path == ws.external.appendingPathComponent("Saved Application State").standardizedFileURL.path)
        #expect(target?.kind == .libraryData(.savedState))

        let savedDir = ws.external.appendingPathComponent("Saved Application State", isDirectory: true)
        try fm.createDirectory(at: savedDir, withIntermediateDirectories: true)
        ExternalDirectoryReadmeService.ensureReadmesForExistingDirectories(in: ws.external, defaults: defaults, fileManager: fm)
        let readmeURL = savedDir.appendingPathComponent("README.md")
        let generated = try String(contentsOf: readmeURL, encoding: .utf8)
        #expect(generated.contains("~/Library/Saved Application State"))
        #expect(ExternalDirectoryReadmeService.isManagedReadme(at: readmeURL, fileManager: fm))
    }

    @Test("无持久化记录的早期 IDE 工具目录软链也能在归并预检时按关联应用运行状态跳过")
    func consolidateSkipsRunningAssociatedIdeToolFolderEvenWithoutManagedRecord() async throws {
        let ws = try makeWorkspace()
        defer { cleanUp(ws.root) }
        let (defaults, suite) = makeDefaults()
        defer { cleanDefaults(suite) }
        let fm = FileManager.default

        // 模拟早期迁移的 `.trae-aicc`（含受管标记文件但无 ManagedDataLinkRecord，
        // 且关联应用为多 Bundle ID 中的非首项 `cn.trae.app`）
        let legacyTools = ws.external.appendingPathComponent("工具目录", isDirectory: true)
        let traeExternal = legacyTools.appendingPathComponent(".trae-aicc", isDirectory: true)
        let traeLocal = ws.home.appendingPathComponent(".trae-aicc")
        try fm.createDirectory(at: traeLocal, withIntermediateDirectories: true)
        try Data("state".utf8).write(to: traeLocal.appendingPathComponent("session.json"))
        try fm.createDirectory(at: legacyTools, withIntermediateDirectories: true)
        let mover = DataDirMover(homeDir: ws.home, store: ws.store)
        let initialItem = DataDirItem(
            name: "Trae AICC", path: traeLocal, type: .dotFolder,
            priority: .optional, description: "Trae AICC"
        )
        _ = try await mover.migrateAndComplete(item: initialItem, to: legacyTools, progressHandler: nil)
        // 使用一份全新的空 ContainerMountStore（无持久化 ManagedDataLinkRecord，
        // 仅靠外置目录内受管标记文件识别），精确验证步骤 2 扫描路径
        let emptyStore = ContainerMountStore(fileURL: ws.root.appendingPathComponent("empty-mounts.plist"))
        #expect(fm.fileExists(atPath: traeExternal.appendingPathComponent("session.json").path))

        // 先验证 DataDirScanner 透传了首个关联应用信息
        let scanner = DataDirScanner(homeDir: ws.home, mountStore: emptyStore)
        let scanned = await scanner.scanKnownDotFolders(externalRootURL: ws.external)
        let traeItem = try #require(scanned.first { $0.path.standardizedFileURL.path == traeLocal.standardizedFileURL.path })
        #expect(traeItem.associatedBundleIdentifier == "com.trae.aicc")
        #expect(traeItem.associatedAppName == "Trae AICC.app")

        // 当 `cn.trae.app` 正在运行时，归并预检必须归类到 runningLinks 而非 readyLinks
        let service = ExternalDirectoryConsolidationService(
            homeDir: ws.home,
            mountStore: emptyStore,
            runningApplicationsProvider: {
                [AppRunningState.RunningApplication(bundleURL: nil, bundleIdentifier: "cn.trae.app")]
            }
        )
        let plan = await service.inspect(externalRoot: ws.external, defaults: defaults, fileManager: fm)
        #expect(plan.readyLinks.isEmpty)
        #expect(plan.runningLinks.count == 1)
        #expect(plan.runningLinks.first?.localPath.lastPathComponent == ".trae-aicc")
        #expect(plan.runningLinks.first?.runningAppName == "Trae CN.app")
    }
}
