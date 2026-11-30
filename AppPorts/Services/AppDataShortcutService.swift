import CryptoKit
import Darwin
import Foundation

/// Finder 替身记录目标卷身份，挂载位置变化后仍可定位外置数据。
enum AppDataShortcutService {
    private struct Ownership: Codable {
        let fileName: String
        let digest: Data
    }

    struct ShortcutInspection: Equatable, Sendable {
        let itemCount: Int
        let legacyDirectories: [URL]
        let emptyLegacyDirectories: [URL]
    }

    struct ShortcutRelocationReport: Equatable, Sendable {
        let movedCount: Int
        let failedItems: [String]
        let cleanedDirectories: [URL]
        let retainedDirectories: [URL]
    }

    static func update(
        for record: ContainerMountRecord,
        removing: Bool = false,
        defaults: UserDefaults = .standard
    ) {
        do { try updateShortcut(for: record, removing: removing, defaults: defaults) }
        catch {
            AppLogger.shared.logError("更新应用数据快捷方式失败", error: error,
                relatedURLs: [("external_root", URL(fileURLWithPath: record.externalRootPath))])
        }
    }

    static func inspectLegacyShortcuts(
        in externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> ShortcutInspection {
        let root = externalRoot.standardizedFileURL
        guard (try? isDirectory(root)) == true else {
            return ShortcutInspection(itemCount: 0, legacyDirectories: [], emptyLegacyDirectories: [])
        }
        let candidateDirs = ExternalDirectoryNaming.legacyExistingDirectories(
            for: .shortcuts,
            externalRoot: root,
            defaults: defaults,
            fileManager: fileManager
        )

        var itemCount = 0
        var legacyDirectories: [URL] = []
        var emptyLegacyDirectories: [URL] = []

        for dir in candidateDirs {
            let countInDir = countManagedAliases(in: dir, fileManager: fileManager)
            if countInDir > 0 {
                itemCount += countInDir
                legacyDirectories.append(dir)
            } else if isCleanableLegacyShortcutDirectory(dir, fileManager: fileManager) {
                emptyLegacyDirectories.append(dir)
            }
        }
        return ShortcutInspection(
            itemCount: itemCount,
            legacyDirectories: legacyDirectories,
            emptyLegacyDirectories: emptyLegacyDirectories
        )
    }

    private static func isCleanableLegacyShortcutDirectory(
        _ directory: URL,
        fileManager: FileManager
    ) -> Bool {
        guard (try? isDirectory(directory)) == true,
              let children = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return false
        }

        for child in children {
            if child.lastPathComponent == ".DS_Store" {
                guard (try? isRegularFile(child)) == true else { return false }
                continue
            }
            if ExternalDirectoryReadmeService.isManagedReadme(at: child, fileManager: fileManager) {
                continue
            }
            guard (try? isDirectory(child)) == true,
                  let grandChildren = try? fileManager.contentsOfDirectory(at: child, includingPropertiesForKeys: nil) else {
                return false
            }
            for grandChild in grandChildren {
                if grandChild.lastPathComponent == ".DS_Store" {
                    guard (try? isRegularFile(grandChild)) == true else { return false }
                    continue
                }
                if ExternalDirectoryReadmeService.isManagedReadme(at: grandChild, fileManager: fileManager) {
                    continue
                }
                return false
            }
        }
        return true
    }

    static func relocateShortcuts(
        in externalRoot: URL,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> ShortcutRelocationReport {
        let fm = fileManager
        let root = externalRoot.standardizedFileURL
        guard (try? isDirectory(root)) == true else {
            return ShortcutRelocationReport(movedCount: 0, failedItems: [], cleanedDirectories: [], retainedDirectories: [])
        }

        let targetName = ExternalDirectoryNaming.targetDirectoryName(for: .shortcuts, defaults: defaults)
        let targetDir = root.appendingPathComponent(targetName, isDirectory: true)
        let legacyDirs = ExternalDirectoryNaming.legacyExistingDirectories(
            for: .shortcuts,
            externalRoot: root,
            defaults: defaults,
            fileManager: fm
        )

        var movedCount = 0
        var failedItems: [String] = []
        var cleanedDirectories: [URL] = []
        var retainedDirectories: [URL] = []

        for legacyDir in legacyDirs {
            let appDirs = (try? fm.contentsOfDirectory(at: legacyDir, includingPropertiesForKeys: nil)) ?? []
            for appDir in appDirs {
                guard (try? isDirectory(appDir)) == true else { continue }
                let children = (try? fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil)) ?? []
                let owners = children.filter {
                    $0.lastPathComponent.hasPrefix(".appports-alias-") && $0.pathExtension == "plist"
                }

                if !owners.isEmpty {
                    let targetAppDir = targetDir.appendingPathComponent(appFolderName(appDir.lastPathComponent), isDirectory: true)
                    for ownerURL in owners {
                        do {
                            guard try isRegularFile(ownerURL) else {
                                throw CocoaError(.fileReadCorruptFile)
                            }
                            let ownerData = try Data(contentsOf: ownerURL)
                            let owner = try PropertyListDecoder().decode(Ownership.self, from: ownerData)
                            guard owner.fileName == safeName(owner.fileName) else {
                                throw CocoaError(.fileReadCorruptFile)
                            }

                            let aliasURL = appDir.appendingPathComponent(owner.fileName)
                            let hasAlias = try isRegularFile(aliasURL)
                            if hasAlias {
                                let digest = Data(SHA256.hash(data: try Data(contentsOf: aliasURL)))
                                guard digest == owner.digest else {
                                    throw CocoaError(.fileWriteFileExists)
                                }
                            }

                            try ensureDirectory(targetDir, fileManager: fm)
                            ExternalDirectoryReadmeService.ensureReadmeIfNeeded(in: targetDir, kind: .shortcuts, fileManager: fm)
                            try ensureDirectory(targetAppDir, fileManager: fm)

                            let destOwnerURL = targetAppDir.appendingPathComponent(ownerURL.lastPathComponent)
                            let destAliasURL = targetAppDir.appendingPathComponent(owner.fileName)

                            if try isRegularFile(destOwnerURL) {
                                let existingOwnerData = try Data(contentsOf: destOwnerURL)
                                guard existingOwnerData == ownerData else {
                                    throw CocoaError(.fileWriteFileExists)
                                }
                                if hasAlias {
                                    guard try isRegularFile(destAliasURL),
                                          Data(SHA256.hash(data: try Data(contentsOf: destAliasURL))) == owner.digest else {
                                        throw CocoaError(.fileWriteFileExists)
                                    }
                                    try fm.removeItem(at: aliasURL)
                                }
                                try fm.removeItem(at: ownerURL)
                            } else {
                                if hasAlias {
                                    guard try !isRegularFile(destAliasURL), !fm.fileExists(atPath: destAliasURL.path) else {
                                        throw CocoaError(.fileWriteFileExists)
                                    }
                                    try fm.moveItem(at: aliasURL, to: destAliasURL)
                                }
                                try fm.moveItem(at: ownerURL, to: destOwnerURL)
                            }
                            movedCount += 1
                        } catch {
                            failedItems.append("\(appDir.lastPathComponent)/\(ownerURL.lastPathComponent)")
                        }
                    }
                }

                ExternalDirectoryReadmeService.removeDirectoryIfOnlyManagedAuxiliaryFiles(appDir, fileManager: fm)
            }

            if ExternalDirectoryReadmeService.removeDirectoryIfOnlyManagedAuxiliaryFiles(legacyDir, fileManager: fm) {
                cleanedDirectories.append(legacyDir)
            } else {
                retainedDirectories.append(legacyDir)
            }
        }

        return ShortcutRelocationReport(
            movedCount: movedCount,
            failedItems: failedItems,
            cleanedDirectories: cleanedDirectories,
            retainedDirectories: retainedDirectories
        )
    }

    private static func updateShortcut(
        for record: ContainerMountRecord,
        removing: Bool,
        defaults: UserDefaults
    ) throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: record.externalRootPath)
        // 不在外置盘缺席时创建同名本地目录，也不追随目录中的软链。
        guard try isDirectory(root) else { return }

        let targetName = ExternalDirectoryNaming.targetDirectoryName(for: .shortcuts, defaults: defaults)
        let targetDirectory = root.appendingPathComponent(targetName, isDirectory: true)
        let candidateDirs = ExternalDirectoryNaming.existingCandidateDirectories(
            for: .shortcuts,
            externalRoot: root,
            defaults: defaults,
            fileManager: fm
        )
        let legacyDirs = ExternalDirectoryNaming.legacyExistingDirectories(
            for: .shortcuts,
            externalRoot: root,
            defaults: defaults,
            fileManager: fm
        )

        if removing {
            for directory in candidateDirs {
                try removeShortcut(for: record, in: directory, fileManager: fm)
                if directory.lastPathComponent != targetName,
                   !ExternalDirectoryNaming.isSamePhysicalDirectory(directory, targetDirectory) {
                    ExternalDirectoryReadmeService.removeDirectoryIfOnlyManagedAuxiliaryFiles(directory, fileManager: fm)
                }
            }
            return
        }

        guard DiskUtility.isMountPoint(record.mountPointURL),
              DiskUtility.mountedVolumeUUID(at: record.mountPointURL)?.caseInsensitiveCompare(record.volumeUUID) == .orderedSame else {
            return
        }

        // 若该卷已经在旧候选目录下拥有受管替身，则原地保持并刷新，避免在旧目录和新目录同时生成两份。
        for existingDir in legacyDirs {
            if try containsShortcutOwner(for: record, in: existingDir, fileManager: fm) {
                try createOrVerifyShortcut(for: record, in: existingDir, writeReadme: false, fileManager: fm)
                return
            }
        }
        try createOrVerifyShortcut(for: record, in: targetDirectory, writeReadme: true, fileManager: fm)
    }

    private static func containsShortcutOwner(
        for record: ContainerMountRecord,
        in directory: URL,
        fileManager fm: FileManager
    ) throws -> Bool {
        let ownerName = ".appports-alias-\(safeName(record.volumeUUID)).plist"
        let appDirectory = directory.appendingPathComponent(appFolderName(record.appName), isDirectory: true)
        let legacyDirectory = directory.appendingPathComponent(safeName(record.appName), isDirectory: true)
        if try isDirectory(appDirectory),
           try isRegularFile(appDirectory.appendingPathComponent(ownerName)) {
            return true
        }
        if legacyDirectory != appDirectory,
           try isDirectory(legacyDirectory),
           try isRegularFile(legacyDirectory.appendingPathComponent(ownerName)) {
            return true
        }
        return false
    }

    private static func removeShortcut(
        for record: ContainerMountRecord,
        in directory: URL,
        fileManager fm: FileManager
    ) throws {
        let appDirectory = directory.appendingPathComponent(appFolderName(record.appName), isDirectory: true)
        let legacyDirectory = directory.appendingPathComponent(safeName(record.appName), isDirectory: true)
        if try isDirectory(directory), legacyDirectory != appDirectory,
           try !isDirectory(appDirectory), try isDirectory(legacyDirectory) {
            try repairLegacyDirectory(legacyDirectory, destination: appDirectory)
        }
        guard try isDirectory(directory), try isDirectory(appDirectory) else { return }

        let ownerURL = appDirectory.appendingPathComponent(".appports-alias-\(safeName(record.volumeUUID)).plist")
        guard let ownership = try isRegularFile(ownerURL)
            ? try PropertyListDecoder().decode(Ownership.self, from: Data(contentsOf: ownerURL)) : nil else {
            return
        }
        guard ownership.fileName == safeName(ownership.fileName) else { throw CocoaError(.fileReadCorruptFile) }
        let aliasURL = appDirectory.appendingPathComponent(ownership.fileName)
        if try isRegularFile(aliasURL) {
            let digest = Data(SHA256.hash(data: try Data(contentsOf: aliasURL)))
            guard digest == ownership.digest else { throw CocoaError(.fileWriteFileExists) }
            try fm.removeItem(at: aliasURL)
        }
        try fm.removeItem(at: ownerURL)
        ExternalDirectoryReadmeService.removeDirectoryIfOnlyManagedAuxiliaryFiles(appDirectory, fileManager: fm)
    }

    private static func createOrVerifyShortcut(
        for record: ContainerMountRecord,
        in directory: URL,
        writeReadme: Bool,
        fileManager fm: FileManager
    ) throws {
        let appDirectory = directory.appendingPathComponent(appFolderName(record.appName), isDirectory: true)
        let legacyDirectory = directory.appendingPathComponent(safeName(record.appName), isDirectory: true)
        if try isDirectory(directory), legacyDirectory != appDirectory,
           try !isDirectory(appDirectory), try isDirectory(legacyDirectory) {
            try repairLegacyDirectory(legacyDirectory, destination: appDirectory)
        }

        try ensureDirectory(directory, fileManager: fm)
        if writeReadme {
            ExternalDirectoryReadmeService.ensureReadmeIfNeeded(in: directory, kind: .shortcuts, fileManager: fm)
        }
        try ensureDirectory(appDirectory, fileManager: fm)

        let ownerURL = appDirectory.appendingPathComponent(".appports-alias-\(safeName(record.volumeUUID)).plist")
        let ownership = try isRegularFile(ownerURL)
            ? try PropertyListDecoder().decode(Ownership.self, from: Data(contentsOf: ownerURL)) : nil
        if let ownership {
            guard ownership.fileName == safeName(ownership.fileName) else { throw CocoaError(.fileReadCorruptFile) }
            let aliasURL = appDirectory.appendingPathComponent(ownership.fileName)
            if try isRegularFile(aliasURL) {
                let digest = Data(SHA256.hash(data: try Data(contentsOf: aliasURL)))
                // 用户替换过的文件不覆盖、不删除。
                guard digest == ownership.digest else { throw CocoaError(.fileWriteFileExists) }
                return
            }
        }

        let target = record.mountPointURL
        let parent = target.deletingLastPathComponent().lastPathComponent
        let leaf = target.lastPathComponent
        let name = ["msg", "business"].contains(leaf) && parent.hasPrefix("wxid_")
            ? "\(leaf)（\(parent)）" : "\(leaf)（\(record.volumeUUID.prefix(8))）"
        let aliasURL = appDirectory.appendingPathComponent(safeName(name))
        guard !fm.fileExists(atPath: aliasURL.path) else { throw CocoaError(.fileWriteFileExists) }
        let bookmark = try target.bookmarkData(options: .suitableForBookmarkFile,
            includingResourceValuesForKeys: [.volumeUUIDStringKey], relativeTo: nil)
        let temporary = appDirectory.appendingPathComponent(".appports-alias-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temporary) }
        try URL.writeBookmarkData(bookmark, to: temporary)
        let digest = Data(SHA256.hash(data: try Data(contentsOf: temporary)))
        let owner = Ownership(fileName: aliasURL.lastPathComponent, digest: digest)
        try PropertyListEncoder().encode(owner).write(to: ownerURL, options: .atomic)
        try fm.moveItem(at: temporary, to: aliasURL)
    }

    private static func countManagedAliases(in directory: URL, fileManager fm: FileManager) -> Int {
        let appDirs = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var count = 0
        for appDir in appDirs {
            guard (try? isDirectory(appDir)) == true else { continue }
            let children = (try? fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil)) ?? []
            for child in children where child.lastPathComponent.hasPrefix(".appports-alias-") && child.pathExtension == "plist" {
                guard (try? isRegularFile(child)) == true,
                      let data = try? Data(contentsOf: child),
                      let owner = try? PropertyListDecoder().decode(Ownership.self, from: data),
                      owner.fileName == safeName(owner.fileName) else {
                    continue
                }
                count += 1
            }
        }
        return count
    }

    /// 应用显示名可能含 .app，数据文件夹不能因此被 Finder 识别为应用包。
    private static func appFolderName(_ value: String) -> String {
        let name = safeName(value)
        return name.lowercased().hasSuffix(".app") ? safeName(String(name.dropLast(4))) : name
    }

    private static func repairLegacyDirectory(_ source: URL, destination: URL) throws {
        let fm = FileManager.default
        let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        let owners = children.filter {
            $0.lastPathComponent.hasPrefix(".appports-alias-") && $0.pathExtension == "plist"
        }
        guard !owners.isEmpty else { throw CocoaError(.fileWriteFileExists) }
        var managedNames = Set<String>()
        for ownerURL in owners {
            guard try isRegularFile(ownerURL) else { throw CocoaError(.fileReadCorruptFile) }
            let owner = try PropertyListDecoder().decode(Ownership.self, from: Data(contentsOf: ownerURL))
            guard owner.fileName == safeName(owner.fileName) else { throw CocoaError(.fileReadCorruptFile) }
            let alias = source.appendingPathComponent(owner.fileName)
            if try isRegularFile(alias) {
                guard Data(SHA256.hash(data: try Data(contentsOf: alias))) == owner.digest else {
                    throw CocoaError(.fileWriteFileExists)
                }
                managedNames.insert(owner.fileName)
            }
            managedNames.insert(ownerURL.lastPathComponent)
        }
        let nonAuxiliaryNames = Set(children.filter { child in
            let name = child.lastPathComponent
            if name == ".DS_Store" { return false }
            if ExternalDirectoryReadmeService.isManagedReadme(at: child, fileManager: fm) { return false }
            return true
        }.map(\.lastPathComponent))
        guard nonAuxiliaryNames == managedNames else { throw CocoaError(.fileWriteFileExists) }
        try fm.moveItem(at: source, to: destination)
    }

    private static func safeName(_ value: String) -> String {
        let name = value.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return name.isEmpty || name == "." || name == ".." ? "应用" : name
    }

    private static func isRegularFile(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileWriteFileExists) }
        return true
    }

    private static func isDirectory(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileWriteFileExists) }
        return true
    }

    private static func ensureDirectory(_ url: URL, fileManager: FileManager = .default) throws {
        if try !isDirectory(url) { try fileManager.createDirectory(at: url, withIntermediateDirectories: false) }
    }
}
