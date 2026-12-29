import Foundation

enum FinderSyncCandidateFilter {
    private static let folderPortalMarkerName = ".appports-folder-portal.plist"
    private static let hybridPortalMarkerName = ".appports-hybrid-portal.plist"
    private static let legacyHybridRelativePaths = ["Info.plist", "MacOS", "Resources", "Frameworks"]
    private static let maxLegacyBashLauncherBytes: Int64 = 65_536

    static func filterCandidates(
        _ rawItems: [URL],
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> [URL] {
        let homePath = homeURL.standardizedFileURL.path
        var result: [URL] = []
        var seen = Set<String>()

        for raw in rawItems where raw.isFileURL {
            let url = raw.standardizedFileURL
            let path = url.path
            guard !path.isEmpty,
                  path != "/",
                  path != "/Applications",
                  path != homePath + "/Applications",
                  !path.hasPrefix("/Volumes/"), path != "/Volumes",
                  !path.hasPrefix("/System/"), path != "/System",
                  path != homePath else {
                continue
            }
            let components = url.pathComponents
            if components.count == 3 && components[1] == "Users" {
                continue
            }
            guard isSupportedCandidate(url, fileManager: fileManager) else { continue }
            if seen.insert(path).inserted {
                result.append(url)
            }
        }
        return result
    }

    static func isSupportedCandidate(_ url: URL, fileManager: FileManager = .default) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isVolumeKey]) {
            if values.isSymbolicLink == true || values.isVolume == true {
                return false
            }
            if url.pathExtension.lowercased() == "app" {
                guard values.isDirectory ?? true else { return false }
                return !isMigratedAppPortal(url, fileManager: fileManager)
            }
            if let isDirectory = values.isDirectory {
                guard isDirectory else { return false }
                return !isMigratedFolderPortal(url, fileManager: fileManager)
            }
        }
        if url.pathExtension.lowercased() == "app" {
            return !isMigratedAppPortal(url, fileManager: fileManager)
        }
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDir) {
            guard isDir.boolValue else { return false }
            return !isMigratedFolderPortal(url, fileManager: fileManager)
        }
        return url.hasDirectoryPath
    }

    static func isMigratedAppPortal(_ appURL: URL, fileManager: FileManager = .default) -> Bool {
        if isSymbolicLink(appURL, fileManager: fileManager) {
            return true
        }

        let contentsURL = appURL.appendingPathComponent("Contents")
        if isSymbolicLink(contentsURL, fileManager: fileManager) {
            return true
        }

        // Transparent hybrid portal
        if fileManager.fileExists(atPath: contentsURL.appendingPathComponent(hybridPortalMarkerName).path) {
            return true
        }

        // Legacy hybrid portal (Info.plist / MacOS / Resources / Frameworks symlinked)
        for relativePath in legacyHybridRelativePaths {
            if isSymbolicLink(contentsURL.appendingPathComponent(relativePath), fileManager: fileManager) {
                return true
            }
        }

        // Native stub portal: launcher + real_app_path.txt
        let launcherURL = contentsURL.appendingPathComponent("MacOS/launcher")
        let hasLauncher = fileManager.fileExists(atPath: launcherURL.path)
        if hasLauncher {
            let realPathFile = contentsURL.appendingPathComponent("Resources/real_app_path.txt")
            if fileManager.fileExists(atPath: realPathFile.path) {
                return true
            }
            // Legacy bash stub portal (bounded read <= 64 KB so binaries are never loaded)
            if let attrs = try? fileManager.attributesOfItem(atPath: launcherURL.path),
               let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
               fileSize > 0, fileSize <= maxLegacyBashLauncherBytes,
               let script = try? String(contentsOf: launcherURL, encoding: .utf8),
               script.contains("REAL_APP=") {
                return true
            }
        }

        // Stub portal metadata in Info.plist (covers both modern AppPortsPortalFormatVersion and *.appports.stub)
        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoPlistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if plist["AppPortsPortalFormatVersion"] != nil {
                return true
            }
            if let bundleID = plist["CFBundleIdentifier"] as? String,
               bundleID.lowercased().hasSuffix(".appports.stub") {
                return true
            }
        }

        return false
    }

    static func isMigratedFolderPortal(_ folderURL: URL, fileManager: FileManager = .default) -> Bool {
        if isSymbolicLink(folderURL, fileManager: fileManager) {
            return true
        }
        return fileManager.fileExists(atPath: folderURL.appendingPathComponent(folderPortalMarkerName).path)
    }

    private static func isSymbolicLink(_ url: URL, fileManager: FileManager) -> Bool {
        if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
           let type = attrs[.type] as? FileAttributeType {
            return type == .typeSymbolicLink
        }
        return (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }
}
