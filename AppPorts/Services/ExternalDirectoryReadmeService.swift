//
//  ExternalDirectoryReadmeService.swift
//  AppPorts
//

import CryptoKit
import Darwin
import Foundation

/// 为 AppPorts 在外置存储上创建或使用的第一级专属与数据目录按需生成中英双语 `README.md`，
/// 并提供受管辅助文件识别与空旧目录安全清理能力。
enum ExternalDirectoryReadmeService {
    enum DirectoryKind: Equatable, Hashable, Sendable {
        case tools
        case shortcuts
        case custom
        case searchExcludedApps
        case libraryData(DataDirType)

        static var allStandardKinds: [DirectoryKind] {
            var kinds: [DirectoryKind] = [.tools, .shortcuts, .custom, .searchExcludedApps]
            for type in DataDirType.allCases where ExternalDirectorySlot.slot(for: type) == nil {
                kinds.append(.libraryData(type))
            }
            return kinds
        }
    }

    static let fileName = "README.md"
    private static let maximumManagedFileSize: off_t = 65_536

    private static let finderHiddenTipCN =
        "提示：部分数据目录或 AppPorts 内部元数据文件以英文句点（`.`）开头，在访达（Finder）中默认隐藏；如需查看，请按 `Command + Shift + .` 显示隐藏文件。"
    private static let finderHiddenTipEN =
        "Tip: Folders or AppPorts metadata files starting with a dot (`.`) are hidden by default in Finder. Press `Command + Shift + .` to show hidden items."

    private static func libraryFolderName(for type: DataDirType) -> String {
        switch type {
        case .savedState:
            return "Saved Application State"
        default:
            return type.rawValue
        }
    }

    private static func libraryType(forFolderName folderName: String) -> DataDirType? {
        if folderName == "Saved Application State" {
            return .savedState
        }
        guard let type = DataDirType(rawValue: folderName),
              ExternalDirectorySlot.slot(for: type) == nil else {
            return nil
        }
        return type
    }

    /// 上一版（不含访达隐藏项提示）的受管模板，按目录类型隔离以防跨类型互相覆盖升级。
    private static let legacyV1ContentsByKind: [DirectoryKind: [String]] = [
        .tools: [
            """
            # AppPorts 工具目录 / AppPorts Tool Directories

            这个目录由 **AppPorts** 自动创建和管理，用于存放从本机主目录迁移到外置存储的命令行与开发工具目录（例如 `.npm`、`~/.gradle`、`.cargo` 等）。

            - 请勿直接在 Finder 中手动删除、重命名或移动本目录中的子文件夹，否则本机主目录中的软链接会失效。
            - 如需将目录迁回本地，或修改此外置目录的名称，请在 **AppPorts** 应用内操作。

            ---

            This folder is created and managed by **AppPorts** to store developer and CLI tool directories (such as `.npm`, `.gradle`, `.cargo`) migrated from your local home folder to external storage.

            - Do not manually delete, rename, or move subfolders here in Finder, or the symbolic links in your home directory will break.
            - To restore directories back to local storage or change this folder name, please use **AppPorts**.
            """,
        ],
        .shortcuts: [
            """
            # AppPorts 应用数据快捷方式 / AppPorts App Data Shortcuts

            这个目录由 **AppPorts** 自动创建和管理，用于存放沙盒应用（如微信、QQ 等）外置 APFS 数据卷的 Finder 替身快捷方式。

            - 真实应用数据存储在独立的外置 APFS 卷中，这里仅保存便于在 Finder 中直达对应数据位置的替身入口。
            - 请勿手动删除、重命名或覆盖其中的替身与内部元数据文件；如需还原或修改目录名称，请在 **AppPorts** 应用内操作。

            ---

            This folder is created and managed by **AppPorts** to hold Finder alias shortcuts pointing to external APFS data volumes for sandboxed apps (such as WeChat and QQ).

            - Your actual app data lives inside dedicated external APFS volumes; this folder only provides convenient Finder entry points.
            - Do not manually delete, rename, or overwrite aliases or hidden metadata files here. Use **AppPorts** to restore data or change this folder name.
            """,
        ],
        .custom: [
            """
            # AppPorts 其他应用数据 / AppPorts Other App Data

            这个目录由 **AppPorts** 自动创建和管理，用于存放不位于 `~/Library` 标准路径下的特殊应用数据（例如部分 Conda 发行版根目录）。

            - 请勿直接在 Finder 中手动删除、重命名或移动本目录中的子文件夹，以免本机软链接失效。
            - 如需将目录迁回本地，或修改此外置目录的名称，请在 **AppPorts** 应用内操作。

            ---

            This folder is created and managed by **AppPorts** to store application data directories that live outside `~/Library` (such as certain Conda installation roots).

            - Do not manually delete, rename, or move subfolders here in Finder, or the local symbolic links will break.
            - To restore directories back to local storage or change this folder name, please use **AppPorts**.
            """,
        ],
        .searchExcludedApps: [
            """
            # AppPorts 应用库（已排除聚焦索引） / AppPorts App Library (Spotlight Excluded)

            这个目录由 **AppPorts** 自动创建和管理，用于存放已迁移到外置存储的 `.app` 应用程序本体。

            - 目录名中的 `.noindex` 后缀用于阻止 macOS 聚焦搜索（Spotlight）重复索引外置应用副本。
            - 请勿手动重命名本目录，也不要直接删除或移动其中的应用包；如需恢复或卸载应用，请在 **AppPorts** 内操作。

            ---

            This folder is created and managed by **AppPorts** to store migrated `.app` application bundles on external storage.

            - The `.noindex` suffix prevents macOS Spotlight from indexing duplicate external application copies.
            - Do not manually rename this folder or delete/move `.app` bundles inside it. Use **AppPorts** to restore or manage migrated apps.
            """,
        ],
        .libraryData(.savedState): [
            """
            # AppPorts 应用数据目录（Saved State） / AppPorts App Data (Saved State)

            这个目录由 **AppPorts** 创建并维护，对应本机 `~/Library/Saved State` 下迁移到外置存储的应用数据。

            - \(finderHiddenTipCN)
            - 请勿直接在 Finder 中手动删除、重命名或移动本目录及其内部文件，否则对应应用将无法正常读取配置或缓存。
            - 如需迁回本地，请在 **AppPorts** 的「应用数据」页内操作。

            ---

            This folder is created and maintained by **AppPorts** to store application data migrated from `~/Library/Saved State`.

            - \(finderHiddenTipEN)
            - Do not manually delete, rename, or move items inside this folder in Finder, or the corresponding apps will fail to read their data.
            - To restore data back to local storage, please use the App Data section in **AppPorts**.
            """,
        ],
    ]

    private static let managedContentDigests: Set<Data> = {
        var digests = Set(
            DirectoryKind.allStandardKinds.map { kind in
                Data(SHA256.hash(data: Data(content(for: kind).utf8)))
            }
        )
        for templates in legacyV1ContentsByKind.values {
            for legacy in templates {
                digests.insert(Data(SHA256.hash(data: Data(legacy.utf8))))
            }
        }
        return digests
    }()

    private static func upgradeableDigests(for kind: DirectoryKind) -> Set<Data> {
        let legacyTemplates = legacyV1ContentsByKind[kind] ?? []
        return Set(legacyTemplates.map { Data(SHA256.hash(data: Data($0.utf8))) })
    }

    /// 供文档生成与测试使用的受管双语模板内容。
    static func content(for kind: DirectoryKind) -> String {
        switch kind {
        case .tools:
            return """
            # AppPorts 工具目录 / AppPorts Tool Directories

            这个目录由 **AppPorts** 自动创建和管理，用于存放从本机主目录迁移到外置存储的命令行与开发工具目录（例如 `.npm`、`.gradle`、`.cargo` 等）。

            - \(finderHiddenTipCN) 如果刚打开这里看似只有 `README.md`，实际迁移的 `.gradle` 等目录就隐藏在其中。
            - 请勿直接在 Finder 中手动删除、重命名或移动本目录中的子文件夹，否则本机主目录中的软链接会失效。
            - 如需将目录迁回本地，或修改此外置目录的名称，请在 **AppPorts** 应用内操作。

            ---

            This folder is created and managed by **AppPorts** to store developer and CLI tool directories (such as `.npm`, `.gradle`, `.cargo`) migrated from your local home folder to external storage.

            - \(finderHiddenTipEN) If this folder appears to contain only `README.md`, your dot-prefixed folders (such as `.gradle`) are simply hidden inside.
            - Do not manually delete, rename, or move subfolders here in Finder, or the symbolic links in your home directory will break.
            - To restore directories back to local storage or change this folder name, please use **AppPorts**.
            """
        case .shortcuts:
            return """
            # AppPorts 应用数据快捷方式 / AppPorts App Data Shortcuts

            这个目录由 **AppPorts** 自动创建和管理，用于存放沙盒应用（如微信、QQ 等）外置 APFS 数据卷的 Finder 替身快捷方式。

            - 真实应用数据存储在独立的外置 APFS 卷中，这里仅保存便于在 Finder 中直达对应数据位置的替身入口。
            - \(finderHiddenTipCN)
            - 请勿手动删除、重命名或覆盖其中的替身与内部元数据文件；如需还原或修改目录名称，请在 **AppPorts** 应用内操作。

            ---

            This folder is created and managed by **AppPorts** to hold Finder alias shortcuts pointing to external APFS data volumes for sandboxed apps (such as WeChat and QQ).

            - Your actual app data lives inside dedicated external APFS volumes; this folder only provides convenient Finder entry points.
            - \(finderHiddenTipEN)
            - Do not manually delete, rename, or overwrite aliases or hidden metadata files here. Use **AppPorts** to restore data or change this folder name.
            """
        case .custom:
            return """
            # AppPorts 其他应用数据 / AppPorts Other App Data

            这个目录由 **AppPorts** 自动创建和管理，用于存放不位于 `~/Library` 标准路径下的特殊应用数据（例如部分 Conda 发行版根目录）。

            - \(finderHiddenTipCN)
            - 请勿直接在 Finder 中手动删除、重命名或移动本目录中的子文件夹，以免本机软链接失效。
            - 如需将目录迁回本地，或修改此外置目录的名称，请在 **AppPorts** 应用内操作。

            ---

            This folder is created and managed by **AppPorts** to store application data directories that live outside `~/Library` (such as certain Conda installation roots).

            - \(finderHiddenTipEN)
            - Do not manually delete, rename, or move subfolders here in Finder, or the local symbolic links will break.
            - To restore directories back to local storage or change this folder name, please use **AppPorts**.
            """
        case .searchExcludedApps:
            return """
            # AppPorts 应用库（已排除聚焦索引） / AppPorts App Library (Spotlight Excluded)

            这个目录由 **AppPorts** 自动创建和管理，用于存放已迁移到外置存储的 `.app` 应用程序本体。

            - 目录名中的 `.noindex` 后缀用于阻止 macOS 聚焦搜索（Spotlight）重复索引外置应用副本。
            - \(finderHiddenTipCN)
            - 请勿手动重命名本目录，也不要直接删除或移动其中的应用包；如需恢复或卸载应用，请在 **AppPorts** 内操作。

            ---

            This folder is created and managed by **AppPorts** to store migrated `.app` application bundles on external storage.

            - The `.noindex` suffix prevents macOS Spotlight from indexing duplicate external application copies.
            - \(finderHiddenTipEN)
            - Do not manually rename this folder or delete/move `.app` bundles inside it. Use **AppPorts** to restore or manage migrated apps.
            """
        case .libraryData(let type):
            let folderName = libraryFolderName(for: type)
            return """
            # AppPorts 应用数据目录（\(folderName)） / AppPorts App Data (\(folderName))

            这个目录由 **AppPorts** 创建并维护，对应本机 `~/Library/\(folderName)` 下迁移到外置存储的应用数据。

            - \(finderHiddenTipCN)
            - 请勿直接在 Finder 中手动删除、重命名或移动本目录及其内部文件，否则对应应用将无法正常读取配置或缓存。
            - 如需迁回本地，请在 **AppPorts** 的「应用数据」页内操作。

            ---

            This folder is created and maintained by **AppPorts** to store application data migrated from `~/Library/\(folderName)`.

            - \(finderHiddenTipEN)
            - Do not manually delete, rename, or move items inside this folder in Finder, or the corresponding apps will fail to read their data.
            - To restore data back to local storage, please use the App Data section in **AppPorts**.
            """
        }
    }

    /// 当目标目录存在且为真实目录时，按需写入或升级双语 `README.md`。
    /// - 新目录缺失 `README.md` 时原子写入；
    /// - 若已存在旧版未修改的受管 `README.md` 且与当前模板不同，则平滑升级为最新版；
    /// - 若用户修改过文件内容或目标为符号链接，绝不覆盖。
    static func ensureReadmeIfNeeded(
        in directory: URL,
        kind: DirectoryKind,
        fileManager: FileManager = .default
    ) {
        let dirPath = directory.standardizedFileURL.path
        var dirStat = stat()
        guard lstat(dirPath, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            return
        }

        let targetText = content(for: kind)
        let targetData = Data(targetText.utf8)
        let readmeURL = directory.standardizedFileURL.appendingPathComponent(fileName)
        var fileStat = stat()
        if lstat(readmeURL.path, &fileStat) == 0 {
            guard (fileStat.st_mode & S_IFMT) == S_IFREG,
                  fileStat.st_size >= 0,
                  fileStat.st_size <= maximumManagedFileSize,
                  let existingData = try? Data(contentsOf: readmeURL) else {
                return
            }
            let existingDigest = Data(SHA256.hash(data: existingData))
            let targetDigest = Data(SHA256.hash(data: targetData))
            guard existingDigest != targetDigest,
                  upgradeableDigests(for: kind).contains(existingDigest) else {
                return
            }
            do {
                try targetData.write(to: readmeURL, options: .atomic)
            } catch {
                AppLogger.shared.logError(
                    "升级外置目录说明文档失败",
                    error: error,
                    relatedURLs: [("directory", directory)]
                )
            }
            return
        }
        guard errno == ENOENT else {
            return
        }

        do {
            try targetData.write(to: readmeURL, options: .atomic)
        } catch {
            AppLogger.shared.logError(
                "写入外置目录说明文档失败",
                error: error,
                relatedURLs: [("directory", directory)]
            )
        }
    }

    /// 解析某个迁移目标所属的「外置存储第一级目录」及其 `DirectoryKind`（绝不落在子目录内）。
    ///
    /// 当 `managesSlotDirectory == false`（如侧边栏「目录迁移」页用户自选任意外部基目录）时，
    /// 不把目标父目录识别为 AppPorts 专属槽位（避免误生成 Conda 等专属说明文档）。
    static func firstLevelTarget(
        for type: DataDirType,
        destination: URL,
        localPath: URL? = nil,
        managesSlotDirectory: Bool = true
    ) -> (directory: URL, kind: DirectoryKind)? {
        let standardizedDest = destination.standardizedFileURL

        if let slot = ExternalDirectorySlot.slot(for: type) {
            guard managesSlotDirectory else { return nil }
            return (standardizedDest.deletingLastPathComponent(), slot.readmeKind)
        }

        if let localPath {
            let localComponents = localPath.standardizedFileURL.pathComponents
            if let libraryIndex = localComponents.firstIndex(of: "Library"),
               libraryIndex + 1 < localComponents.count {
                let firstFolderName = localComponents[libraryIndex + 1]
                let trailingLevels = localComponents.count - (libraryIndex + 2)
                if trailingLevels >= 1,
                   let topType = libraryType(forFolderName: firstFolderName) {
                    let expectedFolderName = libraryFolderName(for: topType)
                    var cursor = standardizedDest
                    for _ in 0..<trailingLevels {
                        cursor.deleteLastPathComponent()
                    }
                    if cursor.lastPathComponent == expectedFolderName {
                        return (cursor, .libraryData(topType))
                    }
                }
            }
        }

        let targetFolderName = libraryFolderName(for: type)
        var cursor = standardizedDest.deletingLastPathComponent()
        while cursor.path != "/" && !cursor.path.isEmpty {
            if cursor.lastPathComponent == targetFolderName {
                return (cursor, .libraryData(type))
            }
            cursor.deleteLastPathComponent()
        }
        return nil
    }

    /// 为指定外置根目录下**已经真实存在**的全部 AppPorts 相关第一级目录补齐或升级 `README.md`；
    /// 绝不创建不存在的目录，也不深入任何二级子目录。
    static func ensureReadmesForExistingDirectories(
        in externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) {
        let root = externalRoot.standardizedFileURL
        var rootStat = stat()
        guard lstat(root.path, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return
        }

        // 1. 取消聚焦索引的应用库：AppPorts.noindex
        let libraryDir = AppSearchExclusionService.library(in: root)
        if libraryDir.deletingLastPathComponent().path == root.path {
            ensureReadmeIfNeeded(in: libraryDir, kind: .searchExcludedApps, fileManager: fileManager)
        }

        // 2. 三个专属外置目录槽位：先处理当前目标目录并记录认领关系，再处理不冲突的旧候选目录
        var activeTargetDirs: [(slot: ExternalDirectorySlot, url: URL)] = []
        for slot in ExternalDirectorySlot.allCases {
            let targetDir = root.appendingPathComponent(
                ExternalDirectoryNaming.targetDirectoryName(for: slot, defaults: defaults),
                isDirectory: true
            )
            ensureReadmeIfNeeded(in: targetDir, kind: slot.readmeKind, fileManager: fileManager)
            activeTargetDirs.append((slot, targetDir))
        }

        for slot in ExternalDirectorySlot.allCases {
            for candidateDir in ExternalDirectoryNaming.existingCandidateDirectories(
                for: slot,
                externalRoot: root,
                defaults: defaults,
                fileManager: fileManager
            ) {
                let claimedByOtherActiveTarget = activeTargetDirs.contains { active in
                    active.slot != slot && ExternalDirectoryNaming.isSamePhysicalDirectory(active.url, candidateDir)
                }
                guard !claimedByOtherActiveTarget else { continue }
                ensureReadmeIfNeeded(in: candidateDir, kind: slot.readmeKind, fileManager: fileManager)
            }
        }

        // 3. ~/Library 对应的 10 个原生英文第一级目录（仅已存在的）
        for type in DataDirType.allCases where ExternalDirectorySlot.slot(for: type) == nil {
            let dir = root.appendingPathComponent(libraryFolderName(for: type), isDirectory: true)
            ensureReadmeIfNeeded(in: dir, kind: .libraryData(type), fileManager: fileManager)
        }
    }

    /// 判断路径是否为未修改过的 AppPorts 受管 `README.md`（含新版与旧版受管模板）。
    static func isManagedReadme(at url: URL, fileManager: FileManager = .default) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= maximumManagedFileSize,
              let data = try? Data(contentsOf: url) else {
            return false
        }
        let digest = Data(SHA256.hash(data: data))
        return managedContentDigests.contains(digest)
    }

    /// 仅当目录为空，或仅包含未修改的受管 `README.md` 与 `.DS_Store` 时，安全移除该目录。
    /// 若目录内存在任何其他文件、软链或子目录，保留目录并返回 `false`。
    @discardableResult
    static func removeDirectoryIfOnlyManagedAuxiliaryFiles(
        _ directory: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let standardized = directory.standardizedFileURL
        var dirInfo = stat()
        guard lstat(standardized.path, &dirInfo) == 0,
              (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
            return false
        }

        guard let children = try? fileManager.contentsOfDirectory(
            at: standardized,
            includingPropertiesForKeys: nil
        ) else {
            return false
        }

        for child in children {
            if child.lastPathComponent == ".DS_Store" {
                var childInfo = stat()
                guard lstat(child.path, &childInfo) == 0,
                      (childInfo.st_mode & S_IFMT) == S_IFREG else {
                    return false
                }
                continue
            }
            if isManagedReadme(at: child, fileManager: fileManager) {
                continue
            }
            return false
        }

        for child in children {
            do {
                try fileManager.removeItem(at: child)
            } catch {
                return false
            }
        }

        return Darwin.rmdir(standardized.path) == 0
    }
}
