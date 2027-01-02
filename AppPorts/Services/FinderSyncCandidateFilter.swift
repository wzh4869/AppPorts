import Darwin
import Foundation

enum FinderSyncCandidateFilter {
    private static let folderPortalMarkerName = ".appports-folder-portal.plist"
    private static let hybridPortalMarkerName = ".appports-hybrid-portal.plist"
    private static let legacyHybridRelativePaths = ["Info.plist", "MacOS", "Resources", "Frameworks"]
    private static let maxLegacyBashLauncherBytes: Int64 = 65_536

    private static let protectedTopLevelHomeDirectoryNames: Set<String> = [
        "desktop", "documents", "downloads", "library",
        "movies", "music", "pictures", "public",
        "applications", ".trash"
    ]

    private static let disallowedHomeRelativePrefixes: [String] = [
        "library/mobile documents",
        "library/cloudstorage",
        ".trash"
    ]

    private static let localOnlyAppBundleIDs: Set<String> = [
        "com.shimoko.appports"
    ]

    /// Inside a sandboxed app extension, `FileManager.homeDirectoryForCurrentUser`
    /// points to the container directory rather than `/Users/<user>`.
    static func realUserHomeURL() -> URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            let path = String(cString: dir)
            if path.hasPrefix("/") {
                return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    }

    static func filterCandidates(
        _ rawItems: [URL],
        homeURL: URL = realUserHomeURL(),
        fileManager: FileManager = .default
    ) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()

        for raw in rawItems where raw.isFileURL {
            let url = raw.standardizedFileURL
            let path = normalizedPath(url)
            guard !path.isEmpty else { continue }
            guard isSupportedCandidate(url, homeURL: homeURL, fileManager: fileManager) else { continue }
            if seen.insert(path).inserted {
                result.append(url)
            }
        }
        return result
    }

    static func isSupportedCandidate(
        _ url: URL,
        homeURL: URL = realUserHomeURL(),
        fileManager: FileManager = .default
    ) -> Bool {
        let standardizedURL = url.standardizedFileURL
        let path = normalizedPath(standardizedURL)
        let homePath = normalizedPath(homeURL.standardizedFileURL)

        guard !path.isEmpty,
              path != "/",
              !isSameOrDescendant(path, of: "/Volumes"),
              !isSameOrDescendant(path, of: "/System"),
              !isSameOrDescendant(path, of: homePath + "/.Trash") else {
            return false
        }

        if isSymbolicLink(standardizedURL, fileManager: fileManager) {
            return false
        }

        if let values = try? standardizedURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isVolumeKey]) {
            if values.isSymbolicLink == true || values.isVolume == true {
                return false
            }
        }

        if standardizedURL.pathExtension.lowercased() == "app" {
            // Inside a sandboxed / TCC-restricted Finder Sync extension, metadata probes may fail
            // with EPERM and Finder passes `.app` URLs without a trailing slash (`hasDirectoryPath == false`).
            // Only reject when we can positively confirm the target is not a directory.
            if let isDir = knownDirectoryStatus(standardizedURL, fileManager: fileManager) {
                guard isDir else { return false }
            }
            guard !isMigratedAppPortal(standardizedURL, fileManager: fileManager) else { return false }
            guard !isLocalOnlyApp(standardizedURL) else { return false }
            if fileManager.isReadableFile(atPath: standardizedURL.path),
               !hasValidAppBundleStructure(standardizedURL, fileManager: fileManager) {
                return false
            }
            return true
        }

        // Non-.app directories must match CustomDirValidator.validateLocalDirectory boundaries.
        guard isDirectory(standardizedURL, fileManager: fileManager) else { return false }
        guard isDescendant(path, of: homePath) else { return false }

        let relative = String(path.dropFirst(homePath.count + 1))
        let relativeLower = relative.lowercased()
        if !relative.contains("/"),
           protectedTopLevelHomeDirectoryNames.contains(relativeLower) {
            return false
        }
        if disallowedHomeRelativePrefixes.contains(where: { relativeLower == $0 || relativeLower.hasPrefix($0 + "/") }) {
            return false
        }
        if containsSymbolicLinkInLocalPath(standardizedURL, homePath: homePath, fileManager: fileManager) {
            return false
        }
        if isMountedOnDifferentDevice(path: path, homePath: homePath) {
            return false
        }
        if isDeleteProtectedOnDisk(path) {
            return false
        }
        if isMigratedFolderPortal(standardizedURL, fileManager: fileManager) {
            return false
        }
        return true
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
        if fileManager.fileExists(atPath: launcherURL.path) {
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
        if let plist = readInfoPlist(at: appURL) {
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

    private static func isLocalOnlyApp(_ appURL: URL) -> Bool {
        guard let plist = readInfoPlist(at: appURL),
              let bundleID = plist["CFBundleIdentifier"] as? String else {
            return false
        }
        return localOnlyAppBundleIDs.contains(bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func hasValidAppBundleStructure(_ appURL: URL, fileManager: FileManager) -> Bool {
        let infoPlist = appURL.appendingPathComponent("Contents/Info.plist")
        if fileManager.fileExists(atPath: infoPlist.path) {
            return true
        }
        let wrappedPlist = appURL.appendingPathComponent("WrappedBundle/Info.plist")
        if fileManager.fileExists(atPath: wrappedPlist.path) {
            return true
        }
        let wrapperURL = appURL.appendingPathComponent("Wrapper")
        if let children = try? fileManager.contentsOfDirectory(
            at: wrapperURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        ), children.contains(where: { $0.pathExtension.lowercased() == "app" }) {
            return true
        }
        return false
    }

    private static func readInfoPlist(at appURL: URL) -> [String: Any]? {
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return plist
    }

    private static func knownDirectoryStatus(_ url: URL, fileManager: FileManager) -> Bool? {
        if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
           let type = attrs[.type] as? FileAttributeType {
            return type == .typeDirectory
        }
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
           let isDir = values.isDirectory {
            return isDir
        }
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDir) {
            return isDir.boolValue
        }
        return nil
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        if let known = knownDirectoryStatus(url, fileManager: fileManager) {
            return known
        }
        return url.hasDirectoryPath
    }

    private static func isSymbolicLink(_ url: URL, fileManager: FileManager) -> Bool {
        if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
           let type = attrs[.type] as? FileAttributeType {
            return type == .typeSymbolicLink
        }
        return (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private static func containsSymbolicLinkInLocalPath(
        _ localURL: URL,
        homePath: String,
        fileManager: FileManager
    ) -> Bool {
        var currentPath = normalizedPath(localURL)
        while isSameOrDescendant(currentPath, of: homePath) {
            if isSymbolicLink(at: URL(fileURLWithPath: currentPath), fileManager: fileManager) {
                return true
            }
            if currentPath == homePath {
                break
            }
            let parentPath = stripTrailingSlash(URL(fileURLWithPath: currentPath).deletingLastPathComponent().path)
            guard parentPath != currentPath else { break }
            currentPath = parentPath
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

    private static func isMountedOnDifferentDevice(path: String, homePath: String) -> Bool {
        var homeStat = stat()
        var itemStat = stat()
        guard lstat(homePath, &homeStat) == 0, lstat(path, &itemStat) == 0 else {
            return false
        }
        return itemStat.st_dev != homeStat.st_dev
    }

    private static func isDeleteProtectedOnDisk(_ path: String) -> Bool {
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

    private static func isDescendant(_ candidate: String, of root: String) -> Bool {
        let c = stripTrailingSlash(candidate)
        let r = stripTrailingSlash(root)
        return c != r && (c.hasPrefix(r + "/"))
    }

    private static func isSameOrDescendant(_ candidate: String, of root: String) -> Bool {
        let c = stripTrailingSlash(candidate)
        let r = stripTrailingSlash(root)
        return c == r || c.hasPrefix(r + "/")
    }

    private static func normalizedPath(_ url: URL) -> String {
        stripTrailingSlash(url.standardizedFileURL.path)
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}
