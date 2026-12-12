//
//  CustomDirModels.swift
//  AppPorts
//
//  Created by Codex on 2026/6/26.
//

import Darwin
import Foundation

/// 目录迁移的承载方式：符号链接，或在外置盘上建卷并挂载到原路径。
/// 一目录一卷：卷挂载保证同一份数据只有一条合法路径。
enum DirectoryCarrier: String, Codable, Sendable {
    case link
    case volume
}

enum CustomDirStatus {
    static let local = "本地"
    static let linked = "已链接"
    static let orphanedLink = "孤立链接"
    static let pendingRelink = "待接回"
    static let missing = "未找到"
    static let external = "外部"
    static let destinationConflict = "目标冲突"
    static let retainedCopy = "保留副本"
    /// 卷挂载：目录本身就是外置卷的挂载点，与容器数据共用同一份挂载账本。
    static let mounted = DataDirStatus.mounted
    static let pendingMount = DataDirStatus.pendingMount
    static let volumeMissing = DataDirStatus.volumeMissing
    /// 加密卷在线但未解锁。与 `isVolumeBacked` 使用的 `DataDirStatus.mountStatuses`
    /// 保持一致，否则这类条目会掉进本地列且没有任何解锁入口。
    static let waitingForUnlock = DataDirStatus.waitingForUnlock

    /// 由挂载账本管理的状态：本地项显示挂载/卸载，不再提供符号链接迁移。
    static let mountStatuses: Set<String> = [mounted, pendingMount, volumeMissing, waitingForUnlock]

    static func localized(_ status: String) -> String {
        switch status {
        case local:
            return "本地".localized
        case linked:
            return "已迁出".localized
        case orphanedLink:
            return "找不到外盘文件".localized
        case pendingRelink:
            return "待恢复连接".localized
        case missing:
            return "未找到".localized
        case external:
            return "外部".localized
        case destinationConflict:
            return "目标冲突".localized
        case retainedCopy:
            return "保留副本".localized
        case mounted:
            return "已迁出".localized
        case pendingMount:
            return "待挂载".localized
        case waitingForUnlock:
            return "等待解锁".localized
        case volumeMissing:
            return DataDirStatus.localized(volumeMissing)
        case "处理中":
            return "处理中".localized
        case "等待中":
            return "等待中".localized
        case "已暂停":
            return "已暂停".localized
        default:
            return status
        }
    }
}

struct CustomDirConfig: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var localPath: String
    var externalBasePath: String
    var createdAt: Date
    /// 承载方式。旧配置没有这个字段，解码为 nil，按符号链接处理。
    var carrier: DirectoryCarrier?

    init(
        id: UUID = UUID(),
        localPath: String,
        externalBasePath: String,
        createdAt: Date = Date(),
        carrier: DirectoryCarrier? = nil
    ) {
        self.id = id
        self.localPath = localPath
        self.externalBasePath = externalBasePath
        self.createdAt = createdAt
        self.carrier = carrier
    }

    /// 卷挂载没有外部文件夹：卷建在外置盘的 APFS 容器里，挂载点就是原路径。
    /// `externalBasePath` 此时只记录「数据在哪块盘上」，不参与配对。
    nonisolated var isVolumeCarrier: Bool { carrier == .volume }

    nonisolated var localURL: URL {
        URL(fileURLWithPath: localPath).standardizedFileURL
    }

    nonisolated var externalBaseURL: URL {
        URL(fileURLWithPath: externalBasePath).standardizedFileURL
    }

    nonisolated var externalDestinationURL: URL {
        externalBaseURL.appendingPathComponent(localURL.lastPathComponent).standardizedFileURL
    }

    nonisolated var displayName: String {
        localURL.lastPathComponent
    }

    nonisolated static let userDefaultsKey = "customDirConfigs"

    nonisolated static func loadSavedConfigs(defaults: UserDefaults = .standard) -> [CustomDirConfig] {
        guard let data = defaults.data(forKey: userDefaultsKey),
              let configs = try? JSONDecoder().decode([CustomDirConfig].self, from: data) else {
            return []
        }
        return configs
    }

    nonisolated static func matchesSavedConfig(
        localPath: URL,
        destinationPath: URL? = nil,
        configs: [CustomDirConfig]? = nil,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let entries = configs ?? loadSavedConfigs(defaults: defaults)
        let standardizedLocal = localPath.standardizedFileURL.path
        let standardizedDest = destinationPath?.standardizedFileURL.path
        return entries.contains { config in
            if DataPathTopology.relationship(config.localURL.path, standardizedLocal) == .same {
                return true
            }
            if let standardizedDest,
               DataPathTopology.relationship(config.externalDestinationURL.path, standardizedDest) == .same {
                return true
            }
            return false
        }
    }
}

enum CustomDirValidationError: LocalizedError, Equatable {
    case localNotDirectory
    case externalNotDirectory
    case localOutsideHome
    case localIsHome
    case localProtectedBySystem
    case localIsSymlink
    case localOverlapsManagedDirectory
    case externalInsideLocal
    case localInsideExternal
    case externalInsideHome
    case externalOverlapsManagedDirectory

    var errorDescription: String? {
        switch self {
        case .localNotDirectory:
            return "本地目录不存在或不是文件夹".localized
        case .externalNotDirectory:
            return "外部目标不是文件夹".localized
        case .externalInsideLocal:
            return "外部目标不能位于本地目录内部".localized
        case .localInsideExternal:
            return "本地目录不能位于外部目标内部".localized
        case .localOutsideHome:
            return "本地目录必须位于当前用户目录下".localized
        case .localIsHome:
            return "不能迁移整个用户目录".localized
        case .localProtectedBySystem:
            return "此目录受 macOS 系统保护（禁止删除或改名），不能直接迁移整个目录；可以选择它内部的普通子文件夹。".localized
        case .localIsSymlink:
            return "不能迁移软链接目录，请选择真实文件夹".localized
        case .localOverlapsManagedDirectory:
            return "该目录与已管理目录存在包含关系".localized
        case .externalInsideHome:
            return "外部目标不能位于当前用户目录内".localized
        case .externalOverlapsManagedDirectory:
            return "外部目标与已管理目录存在包含关系".localized
        }
    }
}

enum CustomDirValidator {
    /// macOS 主目录下默认带 `everyone deny delete` 系统保护锁的标准一级文件夹。
    /// 这些文件夹本身无法被改名或替换，迁移会在最终切换阶段必然报权限拒绝；
    /// 但它们内部的普通子文件夹仍可正常迁移。
    static let systemProtectedHomeDirectoryNames: Set<String> = [
        "desktop", "documents", "downloads", "library",
        "movies", "music", "pictures", "public"
    ]

    static func validateLocalDirectory(
        _ localURL: URL,
        existingConfigs: [CustomDirConfig],
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws {
        let homeURL = homeURL.standardizedFileURL
        let localPath = normalizedPath(localURL)
        let homePath = normalizedPath(homeURL)

        if containsSymbolicLinkInLocalPath(localURL, homeURL: homeURL, fileManager: fileManager) {
            throw CustomDirValidationError.localIsSymlink
        }

        var isLocalDir: ObjCBool = false
        guard fileManager.fileExists(atPath: localPath, isDirectory: &isLocalDir), isLocalDir.boolValue else {
            throw CustomDirValidationError.localNotDirectory
        }

        if localPath == homePath {
            throw CustomDirValidationError.localIsHome
        }

        guard isDescendant(localPath, of: homePath) else {
            throw CustomDirValidationError.localOutsideHome
        }

        if isSystemProtectedDirectory(localURL, homeURL: homeURL) {
            throw CustomDirValidationError.localProtectedBySystem
        }

        for config in existingConfigs {
            if pathsOverlap(localPath, normalizedPath(config.localURL))
                || pathsOverlap(localPath, normalizedPath(config.externalDestinationURL)) {
                throw CustomDirValidationError.localOverlapsManagedDirectory
            }
        }
    }

    static func validate(
        localURL: URL,
        externalBaseURL: URL,
        existingConfigs: [CustomDirConfig],
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws {
        try validateLocalDirectory(
            localURL,
            existingConfigs: existingConfigs,
            homeURL: homeURL,
            fileManager: fileManager
        )
        try validateExternalBaseDirectory(
            externalBaseURL,
            homeURL: homeURL,
            fileManager: fileManager
        )

        let localPath = normalizedPath(localURL)
        let resolvedLocalPath = normalizedPath(localURL.resolvingSymlinksInPath())
        let externalBasePath = normalizedPath(externalBaseURL)
        let resolvedExternalBasePath = normalizedPath(externalBaseURL.resolvingSymlinksInPath())
        let finalURL = externalBaseURL.appendingPathComponent(localURL.lastPathComponent)
        let finalPath = normalizedPath(finalURL)
        let resolvedFinalPath = normalizedPath(
            fileManager.fileExists(atPath: finalURL.path)
                ? finalURL.resolvingSymlinksInPath()
                : externalBaseURL.resolvingSymlinksInPath().appendingPathComponent(localURL.lastPathComponent)
        )

        if isDescendant(finalPath, of: localPath) || isDescendant(resolvedFinalPath, of: resolvedLocalPath) {
            throw CustomDirValidationError.externalInsideLocal
        }

        if isDescendant(localPath, of: finalPath) || localPath == externalBasePath
            || isDescendant(resolvedLocalPath, of: resolvedFinalPath) || resolvedLocalPath == resolvedExternalBasePath {
            throw CustomDirValidationError.localInsideExternal
        }

        for config in existingConfigs {
            let existingLocal = normalizedPath(config.localURL)
            let resolvedExistingLocal = normalizedPath(config.localURL.resolvingSymlinksInPath())
            let existingExternal = normalizedPath(config.externalDestinationURL)
            let resolvedExistingExternal = normalizedPath(config.externalDestinationURL.resolvingSymlinksInPath())
            if pathsOverlap(finalPath, existingLocal)
                || pathsOverlap(finalPath, existingExternal)
                || pathsOverlap(resolvedFinalPath, resolvedExistingLocal)
                || pathsOverlap(resolvedFinalPath, resolvedExistingExternal) {
                throw CustomDirValidationError.externalOverlapsManagedDirectory
            }
        }
    }

    static func validateExternalBaseDirectory(
        _ externalBaseURL: URL,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws {
        let externalBasePath = normalizedPath(externalBaseURL)
        let resolvedExternalBasePath = normalizedPath(externalBaseURL.resolvingSymlinksInPath())
        let homePath = normalizedPath(homeURL)
        let resolvedHomePath = normalizedPath(homeURL.resolvingSymlinksInPath())

        var isExternalDir: ObjCBool = false
        guard fileManager.fileExists(atPath: externalBasePath, isDirectory: &isExternalDir),
              isExternalDir.boolValue else {
            throw CustomDirValidationError.externalNotDirectory
        }

        if isSameOrDescendant(externalBasePath, of: homePath)
            || isSameOrDescendant(resolvedExternalBasePath, of: resolvedHomePath) {
            throw CustomDirValidationError.externalInsideHome
        }
    }

    /// 判定目录本身是否禁止删除/改名：既覆盖 macOS 标准一级主目录，
    /// 也实时检查磁盘上的不可变标记（`uchg`/`schg`）和扩展 ACL 的 `deny delete`。
    static func isSystemProtectedDirectory(
        _ localURL: URL,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let localPath = normalizedPath(localURL)
        let homePath = normalizedPath(homeURL)
        if isDescendant(localPath, of: homePath) {
            let suffix = String(localPath.dropFirst(homePath.count + 1))
            if !suffix.contains("/"),
               systemProtectedHomeDirectoryNames.contains(suffix.lowercased()) {
                return true
            }
        }
        return isDeleteProtectedOnDisk(localPath)
    }

    static func isDeleteProtectedOnDisk(_ path: String) -> Bool {
        var st = stat()
        if lstat(path, &st) == 0 {
            let immutableMask = UInt32(UF_IMMUTABLE) | UInt32(SF_IMMUTABLE)
            if (st.st_flags & immutableMask) != 0 {
                return true
            }
        }
        guard let acl = acl_get_file(path, ACL_TYPE_EXTENDED) else {
            return false
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }

        var entry: acl_entry_t?
        var status = acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry)
        while status == 0, let current = entry {
            var tag = ACL_UNDEFINED_TAG
            if acl_get_tag_type(current, &tag) == 0, tag == ACL_EXTENDED_DENY {
                var permset: acl_permset_t?
                if acl_get_permset(current, &permset) == 0, let permset,
                   acl_get_perm_np(permset, ACL_DELETE) == 1 {
                    return true
                }
            }
            status = acl_get_entry(acl, ACL_NEXT_ENTRY.rawValue, &entry)
        }
        return false
    }

    private static func isSymbolicLink(at url: URL, fileManager: FileManager) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let fileType = attributes[.type] as? FileAttributeType else {
            return false
        }
        return fileType == .typeSymbolicLink
    }

    static func containsSymbolicLinkInLocalPath(
        _ localURL: URL,
        homeURL: URL,
        fileManager: FileManager
    ) -> Bool {
        let localPath = normalizedPath(localURL)
        let homePath = normalizedPath(homeURL)

        guard isSameOrDescendant(localPath, of: homePath) else {
            return isSymbolicLink(at: localURL, fileManager: fileManager)
        }

        var currentPath = localPath
        while isSameOrDescendant(currentPath, of: homePath) {
            if isSymbolicLink(at: URL(fileURLWithPath: currentPath), fileManager: fileManager) {
                return true
            }

            if currentPath == homePath {
                break
            }

            let parentPath = stripTrailingSlash(URL(fileURLWithPath: currentPath).deletingLastPathComponent().path)
            guard parentPath != currentPath else {
                break
            }
            currentPath = parentPath
        }

        return false
    }

    private static func pathsOverlap(_ lhs: String, _ rhs: String) -> Bool {
        isSameOrDescendant(lhs, of: rhs) || isSameOrDescendant(rhs, of: lhs)
    }

    private static func isDescendant(_ candidate: String, of root: String) -> Bool {
        candidate != root && isSameOrDescendant(candidate, of: root)
    }

    private static func isSameOrDescendant(_ candidate: String, of root: String) -> Bool {
        let candidate = stripTrailingSlash(candidate)
        let root = stripTrailingSlash(root)
        return candidate == root || candidate.hasPrefix(root + "/")
    }

    private static func normalizedPath(_ url: URL) -> String {
        stripTrailingSlash(url.standardizedFileURL.path)
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        guard path.count > 1 else { return path }
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

struct CustomDirLocalOpenPanelGuard {
    private let homeURL: URL
    private let existingConfigs: [CustomDirConfig]
    private let fileManager: FileManager

    init(
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        existingConfigs: [CustomDirConfig],
        fileManager: FileManager = .default
    ) {
        self.homeURL = homeURL
        self.existingConfigs = existingConfigs
        self.fileManager = fileManager
    }

    func shouldEnable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }

        return !CustomDirValidator.containsSymbolicLinkInLocalPath(
            url,
            homeURL: homeURL,
            fileManager: fileManager
        )
    }

    func validationError(for url: URL) -> Error? {
        do {
            try CustomDirValidator.validateLocalDirectory(
                url,
                existingConfigs: existingConfigs,
                homeURL: homeURL,
                fileManager: fileManager
            )
            return nil
        } catch {
            return error
        }
    }
}

enum CustomDirEntryKind: String, Sendable {
    case local
    case external
}

struct CustomDirEntry: Identifiable, Equatable, Sendable {
    var config: CustomDirConfig
    var kind: CustomDirEntryKind
    var url: URL
    var status: String
    var size: String? = nil
    var sizeBytes: Int64 = 0
    var linkedDestination: URL? = nil
    let id: String
    let name: String

    nonisolated init(
        config: CustomDirConfig,
        kind: CustomDirEntryKind,
        url: URL,
        status: String,
        size: String? = nil,
        sizeBytes: Int64 = 0,
        linkedDestination: URL? = nil
    ) {
        self.config = config
        self.kind = kind
        self.url = url
        self.status = status
        self.size = size
        self.sizeBytes = sizeBytes
        self.linkedDestination = linkedDestination
        self.id = "\(config.id.uuidString)-\(kind.rawValue)"
        self.name = config.displayName
    }

    nonisolated var counterpartURL: URL {
        switch kind {
        case .local:
            return config.externalDestinationURL
        case .external:
            return config.localURL
        }
    }

    nonisolated var dataDirItem: DataDirItem {
        var item = DataDirItem(
            name: name,
            path: url,
            type: .custom,
            priority: .recommended,
            description: "目录迁移".localized,
            status: status,
            size: size,
            sizeBytes: sizeBytes,
            isMigratable: status == CustomDirStatus.local,
            linkedDestination: linkedDestination
        )
        // 「目录迁移」允许用户自选任意外部文件夹，不属于 AppPorts_Custom 专属槽位。
        item.managesExternalSlotDirectory = false
        return item
    }
}

struct CustomDirPair: Identifiable, Equatable, Sendable {
    var config: CustomDirConfig
    var local: CustomDirEntry
    var external: CustomDirEntry

    nonisolated var id: UUID {
        config.id
    }

    nonisolated static func pendingMigration(for config: CustomDirConfig) -> CustomDirPair {
        CustomDirPair(
            config: config,
            local: CustomDirEntry(
                config: config,
                kind: .local,
                url: config.localURL,
                status: CustomDirStatus.local
            ),
            external: CustomDirEntry(
                config: config,
                kind: .external,
                url: config.externalDestinationURL,
                status: CustomDirStatus.missing
            )
        )
    }
}
