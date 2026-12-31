import Darwin
import Foundation

extension AppScanner {
    /// 为体积计算解析真实目标。
    ///
    /// 支持两类结构：
    /// - `/Applications/Foo.app -> /somewhere/Foo.app`
    /// - 本地空壳 `.app`，其 `Contents`/`MacOS`/`Resources` 指向外部真实 bundle
    nonisolated func resolveSizeCalculationURL(for url: URL) -> URL {
        // Folder Mirror：本地仅存 Stub/符号链接，体积按外部真实套件文件夹计算
        if let externalURL = AppMigrationService.folderMirrorExternalURL(at: url) {
            return externalURL
        }

        if let rootTarget = resolveSymlinkDestination(of: url) {
            return enclosingAppBundleURL(for: rootTarget)
        }

        guard url.pathExtension == "app" else { return url }

        let contentsURL = url.appendingPathComponent("Contents")
        if let contentsTarget = resolveSymlinkDestination(of: contentsURL) {
            return enclosingAppBundleURL(for: contentsTarget)
        }

        let macOSURL = contentsURL.appendingPathComponent("MacOS")
        if let macOSTarget = resolveSymlinkDestination(of: macOSURL) {
            return enclosingAppBundleURL(for: macOSTarget)
        }

        let resourcesURL = contentsURL.appendingPathComponent("Resources")
        if let resourcesTarget = resolveSymlinkDestination(of: resourcesURL) {
            return enclosingAppBundleURL(for: resourcesTarget)
        }

        let frameworksURL = contentsURL.appendingPathComponent("Frameworks")
        if let frameworksTarget = resolveSymlinkDestination(of: frameworksURL) {
            return enclosingAppBundleURL(for: frameworksTarget)
        }

        // Stub Portal：从 real_app_path.txt 或 bash launcher 解析外部 app
        if let externalTarget = resolveExternalRealApp(from: url) {
            return externalTarget
        }

        return url
    }

    nonisolated func resolveSymlinkDestination(of url: URL) -> URL? {
        guard let rawPath = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) else {
            return nil
        }

        let parent = url.deletingLastPathComponent()
        return URL(fileURLWithPath: rawPath, relativeTo: parent).standardizedFileURL
    }

    /// A stored target and an enumerated URL can spell the same location using
    /// different ancestor symlinks (for example /var and /private/var). Compare
    /// their resolved full paths, never just the app or folder name.
    func sameResolvedTarget(_ first: URL, _ second: URL) -> Bool {
        first.resolvingSymlinksInPath().standardizedFileURL.path
            == second.resolvingSymlinksInPath().standardizedFileURL.path
    }

    func isLocalApp(_ localAppURL: URL, linkedTo externalAppURL: URL) -> Bool {
        let standardizedExternalAppURL = externalAppURL.standardizedFileURL

        if let linkDestination = resolveSymlinkDestination(of: localAppURL),
           sameResolvedTarget(linkDestination, standardizedExternalAppURL) {
            return true
        }

        let localContentsURL = localAppURL.appendingPathComponent("Contents")
        if let contentsDestination = resolveSymlinkDestination(of: localContentsURL),
           sameResolvedTarget(contentsDestination, standardizedExternalAppURL.appendingPathComponent("Contents")) {
            return true
        }

        // 旧版混合入口：MacOS/Resources/Frameworks 是符号链接
        let localMacOS = localContentsURL.appendingPathComponent("MacOS")
        if let macOSDestination = resolveSymlinkDestination(of: localMacOS),
           sameResolvedTarget(macOSDestination, standardizedExternalAppURL.appendingPathComponent("Contents/MacOS")) {
            return true
        }
        let localResources = localContentsURL.appendingPathComponent("Resources")
        if let resourcesDestination = resolveSymlinkDestination(of: localResources),
           sameResolvedTarget(resourcesDestination, standardizedExternalAppURL.appendingPathComponent("Contents/Resources")) {
            return true
        }
        let localFrameworks = localContentsURL.appendingPathComponent("Frameworks")
        if let frameworksDestination = resolveSymlinkDestination(of: localFrameworks),
           sameResolvedTarget(frameworksDestination, standardizedExternalAppURL.appendingPathComponent("Contents/Frameworks")) {
            return true
        }

        // Stub Portal：检查 launcher 引用的外部 app 路径
        let launcherPath = localContentsURL.appendingPathComponent("MacOS/launcher")
        if FileManager.default.fileExists(atPath: launcherPath.path) {
            // 原生 launcher：从 real_app_path.txt 读取
            let pathFile = localContentsURL.appendingPathComponent("Resources/real_app_path.txt")
            if let raw = try? String(contentsOf: pathFile, encoding: .utf8) {
                let realPath = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !realPath.isEmpty && sameResolvedTarget(URL(fileURLWithPath: realPath), standardizedExternalAppURL) {
                    return true
                }
            }
            // 旧版 bash launcher：解析并反转义 REAL_APP='...' 后比对真实目标
            if let realPath = Self.parseLegacyBashRealAppPath(at: launcherPath),
               sameResolvedTarget(URL(fileURLWithPath: realPath), standardizedExternalAppURL) {
                return true
            }
        }

        return false
    }

    /// A mirror marker establishes ownership, not completeness. Only surviving
    /// child portals count, so deleting an entry or adding a new external app
    /// leaves explicit relinking available without recreating anything on scan.
    func localFolderLinkStatus(_ localFolderURL: URL, linkedTo externalFolderURL: URL,
                                       externalApps: [URL]) -> String? {
        // Whole-folder symlinks expose every current external child automatically.
        if let linkDestination = resolveSymlinkDestination(of: localFolderURL) {
            return sameResolvedTarget(linkDestination, externalFolderURL) ? AppStatus.linked : nil
        }
        guard let mirrorExternal = AppMigrationService.folderMirrorExternalURL(at: localFolderURL),
              sameResolvedTarget(mirrorExternal, externalFolderURL) else { return nil }
        let linkedCount = externalApps.filter { externalApp in
            let localApp = localFolderURL.appendingPathComponent(externalApp.lastPathComponent)
            return FileManager.default.fileExists(atPath: localApp.path)
                && isLocalApp(localApp, linkedTo: externalApp)
        }.count
        if linkedCount == 0 { return AppStatus.unlinked }
        return linkedCount == externalApps.count ? AppStatus.linked : AppStatus.partialLinked
    }

    func appBundlesInsideFolderPortal(at folderURL: URL) -> [URL] {
        let inspectURL: URL

        if let resourceValues = try? folderURL.resourceValues(forKeys: [.isDirectoryKey]),
           resourceValues.isDirectory == true {
            inspectURL = folderURL
        } else if let linkDestination = resolveSymlinkDestination(of: folderURL),
                  let targetValues = try? linkDestination.resourceValues(forKeys: [.isDirectoryKey]),
                  targetValues.isDirectory == true {
            inspectURL = linkDestination
        } else {
            return []
        }

        let folderContents = (try? FileManager.default.contentsOfDirectory(at: inspectURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folderContents.filter { $0.pathExtension == "app" }
    }

    func externalTargetForLocalApp(at localAppURL: URL) -> URL? {
        if let linkDestination = resolveSymlinkDestination(of: localAppURL) {
            return linkDestination
        }

        let contentsURL = localAppURL.appendingPathComponent("Contents")
        if let contentsDestination = resolveSymlinkDestination(of: contentsURL) {
            return enclosingAppBundleURL(for: contentsDestination)
        }

        let macOSURL = contentsURL.appendingPathComponent("MacOS")
        if let macOSDestination = resolveSymlinkDestination(of: macOSURL) {
            return enclosingAppBundleURL(for: macOSDestination)
        }

        let resourcesURL = contentsURL.appendingPathComponent("Resources")
        if let resourcesDestination = resolveSymlinkDestination(of: resourcesURL) {
            return enclosingAppBundleURL(for: resourcesDestination)
        }

        let frameworksURL = contentsURL.appendingPathComponent("Frameworks")
        if let frameworksDestination = resolveSymlinkDestination(of: frameworksURL) {
            return enclosingAppBundleURL(for: frameworksDestination)
        }

        // Stub Portal：从 real_app_path.txt 或 bash launcher 提取外部路径
        let launcherPath = contentsURL.appendingPathComponent("MacOS/launcher")
        if FileManager.default.fileExists(atPath: launcherPath.path) {
            if let resolved = resolveExternalRealApp(from: localAppURL) {
                return resolved
            }
        }

        return nil
    }

    func makeRunningSnapshot(
        runningAppURLs: Set<URL>,
        runningApplications: [AppRunningState.RunningApplication]
    ) -> AppRunningState.Snapshot {
        let combined = runningApplications + runningAppURLs.map {
            AppRunningState.RunningApplication(bundleURL: $0, bundleIdentifier: nil)
        }
        return AppRunningState.Snapshot(applications: combined)
    }

    func matchesRunningApp(_ url: URL, in snapshot: AppRunningState.Snapshot) -> Bool {
        guard !snapshot.isEmpty else { return false }
        if !AppRunningState.isStubPortalBundle(at: url),
           snapshot.normalizedPaths.contains(url.standardizedFileURL.path)
               || snapshot.normalizedPaths.contains(url.resolvingSymlinksInPath().standardizedFileURL.path) {
            return true
        }
        if let target = externalTargetForLocalApp(at: url),
           snapshot.normalizedPaths.contains(target.standardizedFileURL.path)
               || snapshot.normalizedPaths.contains(target.resolvingSymlinksInPath().standardizedFileURL.path) {
            return true
        }
        return AppRunningState.isRunning(appURL: url, snapshot: snapshot)
    }

    func isDescendantOrSame(_ url: URL, under root: URL) -> Bool {
        let normalizedURL = url.standardizedFileURL.path
        let normalizedRoot = root.standardizedFileURL.path

        if normalizedURL == normalizedRoot {
            return true
        }

        return normalizedURL.hasPrefix(normalizedRoot + "/")
    }

    nonisolated func enclosingAppBundleURL(for url: URL) -> URL {
        var candidate = url.standardizedFileURL

        while true {
            if candidate.pathExtension == "app" {
                return candidate
            }

            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path {
                return url.standardizedFileURL
            }
            candidate = parent
        }
    }

    func isCrossVolumeLink(fromPortalAt portalURL: URL, to destinationURL: URL) -> Bool {
        let sourceValues = try? portalURL.deletingLastPathComponent().resourceValues(forKeys: [.volumeIdentifierKey])
        let destValues = try? destinationURL.resourceValues(forKeys: [.volumeIdentifierKey])

        let sourceVolumeID = sourceValues?.allValues[.volumeIdentifierKey]
        let destVolumeID = destValues?.allValues[.volumeIdentifierKey]

        if let sourceVolumeID, let destVolumeID {
            return String(describing: sourceVolumeID) != String(describing: destVolumeID)
        }

        return destinationURL.standardizedFileURL.path.hasPrefix("/Volumes/")
    }
    
}
