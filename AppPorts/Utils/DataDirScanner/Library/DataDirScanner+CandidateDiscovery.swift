import Darwin
import Foundation

extension DataDirScanner {
    func externalBaseURLs(for localBaseURL: URL, externalRootURL: URL?) -> [URL] {
        guard let externalRootURL,
              let mirroredSubpath = mirroredExternalSubpath(for: localBaseURL) else { return [] }

        var candidates: [URL] = []
        let rootCandidates = deduplicate(urls: externalSearchRoots(from: externalRootURL) + siblingExternalRoots(for: mirroredSubpath, externalRootURL: externalRootURL))

        for rootURL in rootCandidates {
            candidates.append(rootURL.appendingPathComponent(mirroredSubpath))

            if mirroredSubpath.hasPrefix("Library/") {
                let legacySubpath = String(mirroredSubpath.dropFirst("Library/".count))
                candidates.append(rootURL.appendingPathComponent(legacySubpath))
            }
        }

        return deduplicate(urls: candidates)
    }

    func externalSearchRoots(from externalRootURL: URL) -> [URL] {
        let standardizedRoot = externalRootURL.standardizedFileURL
        var candidates = [standardizedRoot]

        guard let volumeRoot = mountedVolumeRoot(for: standardizedRoot) else {
            return deduplicate(urls: candidates)
        }

        var cursor = standardizedRoot
        while cursor.path != volumeRoot.path {
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            guard parent.path.hasPrefix(volumeRoot.path) else { break }
            candidates.append(parent)
            cursor = parent
        }

        candidates.append(volumeRoot)
        return deduplicate(urls: candidates)
    }

    func siblingExternalRoots(for mirroredSubpath: String, externalRootURL: URL) -> [URL] {
        guard let volumeRoot = mountedVolumeRoot(for: externalRootURL) else { return [] }

        let legacySubpath = mirroredSubpath.hasPrefix("Library/")
            ? String(mirroredSubpath.dropFirst("Library/".count))
            : nil

        return directoryEntries(at: volumeRoot).filter { candidateRoot in
            let standardizedCandidateRoot = candidateRoot.standardizedFileURL

            if standardizedCandidateRoot.path == externalRootURL.standardizedFileURL.path {
                return false
            }

            if fileManager.fileExists(atPath: standardizedCandidateRoot.appendingPathComponent(mirroredSubpath).path) {
                return true
            }

            if let legacySubpath,
               fileManager.fileExists(atPath: standardizedCandidateRoot.appendingPathComponent(legacySubpath).path) {
                return true
            }

            return false
        }
    }

    func mountedVolumeRoot(for url: URL) -> URL? {
        let pathComponents = url.standardizedFileURL.pathComponents
        guard pathComponents.count >= 3,
              pathComponents[1] == "Volumes" else { return nil }

        return URL(fileURLWithPath: "/Volumes/\(pathComponents[2])").standardizedFileURL
    }

    func mirroredExternalSubpath(for localBaseURL: URL) -> String? {
        let standardizedLocalBase = localBaseURL.standardizedFileURL
        let homeLibraryRoot = homeDir.appendingPathComponent("Library").standardizedFileURL.path

        guard standardizedLocalBase.path.hasPrefix(homeLibraryRoot + "/") else { return nil }

        let libraryRelativePath = String(standardizedLocalBase.path.dropFirst(homeLibraryRoot.count + 1))
        return "Library/" + libraryRelativePath
    }

    func mapExternalCandidate(_ externalURL: URL, from externalBaseURL: URL, to localBaseURL: URL) -> URL? {
        let standardizedExternal = externalURL.standardizedFileURL.path
        let standardizedBase = externalBaseURL.standardizedFileURL.path

        guard standardizedExternal.hasPrefix(standardizedBase + "/") else { return nil }

        let relativePath = String(standardizedExternal.dropFirst(standardizedBase.count + 1))
        return localBaseURL.appendingPathComponent(relativePath).standardizedFileURL
    }

    /// 补充少数“入口 app 与真实安装根目录分离”的应用目录。
    ///
    /// 当前主要覆盖 Conda 发行版：
    /// `/Applications/Anaconda-Navigator.app -> /opt/anaconda3/Anaconda-Navigator.app`
    func scanSpecialAssociatedDirs(for app: AppItem, bundleID: String?, appName: String, externalRootURL: URL?) -> [DataDirItem] {
        guard isCondaDistribution(bundleID: bundleID, appName: appName) else { return [] }

        var results: [DataDirItem] = []
        let installRootCandidates = condaInstallRootCandidates(for: app)

        for candidateURL in installRootCandidates {
            guard fileManager.fileExists(atPath: candidateURL.path) else { continue }

            let inspection = inspectItem(at: candidateURL, type: .custom)

            var item = DataDirItem(
                name: String(format: "Conda 安装目录：%@".localized, candidateURL.lastPathComponent),
                path: candidateURL,
                type: .custom,
                priority: .critical,
                description: "Conda Python 发行版根目录（包含解释器、包、环境和 Navigator 相关文件）".localized,
                isMigratable: true
            )
            item.associatedAppName = appName
            applyInspectionResult(to: &item, inspection: inspection, externalRootURL: externalRootURL)

            results.append(item)
        }

        return deduplicate(items: results)
    }

    func isCondaDistribution(bundleID: String?, appName: String) -> Bool {
        let normalizedBundleID = (bundleID ?? "").lowercased()
        let normalizedName = appName.lowercased()

        return normalizedBundleID.contains("anaconda")
            || normalizedBundleID.contains("conda")
            || normalizedName.contains("anaconda")
            || normalizedName.contains("miniconda")
            || normalizedName.contains("conda")
    }

    func condaInstallRootCandidates(for app: AppItem) -> [URL] {
        var candidates: [URL] = []

        if let resolvedBundleURL = resolveRealAppBundleURL(for: app.path) {
            let installRoot = resolvedBundleURL.deletingLastPathComponent()
            if installRoot.path != app.path.deletingLastPathComponent().path {
                candidates.append(installRoot)
            }
        }

        let staticCandidatePaths = [
            "/opt/anaconda3",
            "/opt/miniconda3",
            "/usr/local/anaconda3",
            "/usr/local/miniconda3",
            homeDir.appendingPathComponent("anaconda3").path,
            homeDir.appendingPathComponent("miniconda3").path
        ]

        for path in staticCandidatePaths {
            candidates.append(URL(fileURLWithPath: path))
        }

        return deduplicate(urls: candidates)
    }

    func resolveRealAppBundleURL(for appURL: URL) -> URL? {
        guard let values = try? appURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
              values.isSymbolicLink == true,
              let rawPath = try? fileManager.destinationOfSymbolicLink(atPath: appURL.path) else {
            return nil
        }

        let resolvedURL = URL(fileURLWithPath: rawPath, relativeTo: appURL.deletingLastPathComponent()).standardizedFileURL
        return resolvedURL.pathExtension == "app" ? resolvedURL : nil
    }

    func deduplicate(items: [DataDirItem]) -> [DataDirItem] {
        var seen = Set<String>()
        var deduplicated: [DataDirItem] = []

        for item in items {
            let key = item.path.standardizedFileURL.path
            if seen.insert(key).inserted {
                deduplicated.append(item)
            }
        }

        return deduplicated
    }

    func deduplicate(urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var deduplicated: [URL] = []

        for url in urls {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                deduplicated.append(url.standardizedFileURL)
            }
        }

        return deduplicated
    }

    /// Ordinary container discovery requires the resolved application identity.
    func findExactAppContainer(in baseURL: URL, bundleID: String?) -> [URL] {
        guard let bundleID else { return [] }
        let candidate = baseURL.appendingPathComponent(bundleID).standardizedFileURL
        guard candidate.deletingLastPathComponent() == baseURL.standardizedFileURL else { return [] }
        do {
            let values = try candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values.isDirectory == true || values.isSymbolicLink == true ? [candidate] : []
        } catch {
            recordReadIssue(at: candidate, error: error)
            return []
        }
    }

    /// Discover at most two levels without letting a recursive enumerator open deeper nodes.
    func findMatchingDirs(
        in baseURL: URL,
        type: DataDirType,
        matchProfile: AppMatchProfile,
        isExternalMirror: Bool = false
    ) -> [URL] {
        guard !Task.isCancelled, fileManager.fileExists(atPath: baseURL.path) else { return [] }
        var matched: [URL] = []

        func recordRelatedReadIssue(at url: URL, error: Error, depth: Int, parentName: String?) {
            let path = url.standardizedFileURL.path
            if path == baseURL.standardizedFileURL.path
                || matched.contains(where: { path == $0.path || path.hasPrefix($0.path + "/") })
                || (depth > 0 && matchesCandidateDirectory(
                    name: url.lastPathComponent,
                    depth: depth,
                    parentName: parentName,
                    profile: matchProfile
                )) {
                recordReadIssue(at: url, error: error)
            }
        }

        func entries(in directory: URL, depth: Int, parentName: String?) -> [URL] {
            guard !Task.isCancelled else { return [] }
            do {
                // Do not prefetch metadata for unrelated files, sockets or named pipes.
                return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles])
            } catch {
                // Preserve diagnostics for the search root and matching app directories only.
                recordRelatedReadIssue(at: directory, error: error, depth: depth, parentName: parentName)
                return []
            }
        }

        func inspect(
            _ url: URL,
            depth: Int,
            parentName: String?,
            parentMatched: Bool
        ) -> (shouldDescend: Bool, matched: Bool) {
            guard !Task.isCancelled else { return (false, false) }
            // Read the entry itself without opening special files or following links.
            var metadata = stat()
            guard lstat(url.path, &metadata) == 0 else {
                let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                recordRelatedReadIssue(at: url, error: error, depth: depth, parentName: parentName)
                return (false, false)
            }
            let kind = metadata.st_mode & mode_t(S_IFMT)
            guard kind == mode_t(S_IFDIR) || kind == mode_t(S_IFLNK) else { return (false, false) }
            if kind == mode_t(S_IFLNK), isRuntimeMetadataSymlink(at: url) { return (false, false) }
            if !isExternalMirror,
               depth == 2,
               kind == mode_t(S_IFLNK),
               parentMatched,
               isManagedLegacySymlink(at: url, type: type) {
                matched.append(url)
                return (false, true)
            }
            let isMatch = matchesCandidateDirectory(
                name: url.lastPathComponent,
                depth: depth,
                parentName: parentName,
                profile: matchProfile
            )
            if isMatch {
                matched.append(url)
            }
            return (kind == mode_t(S_IFDIR), isMatch)
        }

        for firstLevelURL in entries(in: baseURL, depth: 0, parentName: nil) {
            guard !Task.isCancelled else { return [] }
            let first = inspect(firstLevelURL, depth: 1, parentName: nil, parentMatched: false)
            guard first.shouldDescend else { continue }
            let parentName = firstLevelURL.lastPathComponent
            guard shouldDescendIntoSecondLevel(firstLevelName: parentName) else { continue }
            for secondLevelURL in entries(in: firstLevelURL, depth: 1, parentName: nil) {
                guard !Task.isCancelled else { return [] }
                _ = inspect(secondLevelURL, depth: 2, parentName: parentName, parentMatched: first.matched)
            }
        }
        return deduplicate(urls: matched)
    }

    func findMatchingGroupContainers(
        in baseURL: URL,
        bundleID: String?,
        entitledGroups: Set<String>
    ) -> [URL] {
        guard !Task.isCancelled, fileManager.fileExists(atPath: baseURL.path) else { return [] }
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: baseURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        } catch {
            recordReadIssue(at: baseURL, error: error)
            return []
        }

        var matched: [URL] = []
        for entryURL in entries {
            guard !Task.isCancelled else { return [] }
            let name = entryURL.lastPathComponent
            let isCandidate = matchesGroupContainer(folderName: name, bundleID: bundleID, entitledGroups: entitledGroups)
            var metadata = stat()
            guard lstat(entryURL.path, &metadata) == 0 else {
                if isCandidate {
                    recordReadIssue(at: entryURL, error: NSError(domain: NSPOSIXErrorDomain, code: Int(errno)))
                }
                continue
            }
            let kind = metadata.st_mode & mode_t(S_IFMT)
            guard kind == mode_t(S_IFDIR) || kind == mode_t(S_IFLNK) else { continue }
            if kind == mode_t(S_IFLNK), isRuntimeMetadataSymlink(at: entryURL) { continue }
            if isCandidate {
                matched.append(entryURL)
            }
        }
        return deduplicate(urls: matched)
    }

    /// Chromium / Electron 系应用使用符号链接原子性存储运行版本号、实例锁与套接字路径，
    /// 并非可迁移的用户数据目录（例如 `RunningChromeVersion -> 157.0.4341.60:1`）。
    func isRuntimeMetadataSymlink(at url: URL) -> Bool {
        guard let rawTarget = try? fileManager.destinationOfSymbolicLink(atPath: url.path) else {
            return false
        }
        let standardizedPath = url.standardizedFileURL.path
        let hasRecordedLink = recoveryInspection?.managedLinks.contains {
            URL(fileURLWithPath: $0.originalPath).standardizedFileURL.path == standardizedPath
        } ?? false
        if hasRecordedLink { return false }
        if Self.ignoredRuntimeMetadataSymlinkNames.contains(url.lastPathComponent) {
            return true
        }
        // 纯单段字符串且不包含路径分隔符的悬空软链（如进程锁 `hostname-pid` 或版本号标记）
        // 并非指向外置盘或其它目录的数据迁移链接；指向 `/Volumes/...` 或 `../...` 的离线外置软链仍保留。
        guard !rawTarget.contains("/") else { return false }
        let resolved = URL(fileURLWithPath: rawTarget, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
        var targetStat = stat()
        return lstat(resolved.path, &targetStat) != 0
    }

    func directoryEntries(at baseURL: URL, includeHidden: Bool = false) -> [URL] {
        guard !Task.isCancelled else { return [] }
        let contents: [URL]
        do {
            contents = try fileManager.contentsOfDirectory(
                at: baseURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: includeHidden ? [] : .skipsHiddenFiles
            )
        } catch {
            recordReadIssue(at: baseURL, error: error)
            return []
        }

        // Foundation can enumerate /var through its /private/var alias. Keep
        // the inspected entry's spelling so diagnostics and stored links share
        // one key, without resolving the entry's own symbolic link.
        let entries = includeHidden ? contents.map {
            baseURL.appendingPathComponent($0.lastPathComponent, isDirectory: false).standardizedFileURL
        } : contents
        return entries.filter { itemURL in
            guard !Task.isCancelled else { return false }
            do {
                let values = try itemURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values.isDirectory == true || values.isSymbolicLink == true
            } catch {
                recordReadIssue(at: itemURL, error: error)
                return false
            }
        }
    }

    func recordReadIssue(at url: URL, error: Error) {
        // 不存在的可选目录很常见；只有实际的读取失败影响统计完整性。
        guard !DataDirReadIssue.isMissingFile(error) else { return }
        let issue = DataDirReadIssue(url: url, error: error, pausedMountDirectories: pausedMountDirectories,
                                     isMountPoint: isMountPoint)
        if let existing = readIssues.firstIndex(where: { $0.url == issue.url }) {
            guard issue.requiresAttention, !readIssues[existing].requiresAttention else { return }
            readIssues[existing] = issue
        } else {
            readIssues.append(issue)
        }
        guard issue.requiresAttention else { return }
        AppLogger.shared.logError(
            "应用数据目录读取失败，空间统计不完整",
            error: error,
            errorCode: "DATA-DIR-SCAN-READ-FAILED",
            relatedURLs: [("path", url)]
        )
    }

}
