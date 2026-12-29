import Cocoa
import FinderSync

@objc(AppPortsFinderSync)
final class AppPortsFinderSync: FIFinderSync {
    private static let menuTitleKey = "使用 AppPorts 迁往外置盘…"

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems else { return nil }
        guard !candidateURLs().isEmpty else { return nil }

        let menu = NSMenu(title: "")
        let title = NSLocalizedString(
            Self.menuTitleKey,
            bundle: Bundle(for: AppPortsFinderSync.self),
            value: Self.menuTitleKey,
            comment: ""
        )
        let item = NSMenuItem(title: title, action: #selector(migrateSelectedItems(_:)), keyEquivalent: "")
        item.target = self
        item.image = menuIcon()
        menu.addItem(item)
        return menu
    }

    @objc private func migrateSelectedItems(_ sender: AnyObject?) {
        let urls = candidateURLs()
        guard !urls.isEmpty else { return }
        var components = URLComponents()
        components.scheme = "appports"
        components.host = "migrate"
        components.queryItems = urls.map { URLQueryItem(name: "path", value: $0.standardizedFileURL.path) }
        guard let targetURL = components.url else { return }
        NSWorkspace.shared.open(targetURL)
    }

    private func candidateURLs() -> [URL] {
        let controller = FIFinderSyncController.default()
        let rawItems: [URL]
        if let selected = controller.selectedItemURLs(), !selected.isEmpty {
            rawItems = selected
        } else if let targeted = controller.targetedURL() {
            rawItems = [targeted]
        } else {
            return []
        }

        var result: [URL] = []
        var seen = Set<String>()
        for raw in rawItems where raw.isFileURL {
            let url = raw.standardizedFileURL
            let path = url.path
            let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
            guard !path.isEmpty, path != "/",
                  path != "/Applications",
                  path != homePath + "/Applications",
                  !path.hasPrefix("/Volumes/"), path != "/Volumes",
                  !path.hasPrefix("/System/"), path != "/System" else {
                continue
            }
            let components = url.pathComponents
            if components.count == 3 && components[1] == "Users" {
                continue
            }
            if path == homePath {
                continue
            }
            guard isSupportedCandidate(url) else { continue }
            if seen.insert(path).inserted {
                result.append(url)
            }
        }
        return result
    }

    private func isSupportedCandidate(_ url: URL) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            if values.isSymbolicLink == true {
                return false
            }
            if url.pathExtension.lowercased() == "app" {
                return values.isDirectory ?? true
            }
            if let isDirectory = values.isDirectory {
                return isDirectory
            }
        }
        if url.pathExtension.lowercased() == "app" {
            return true
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            return isDir.boolValue
        }
        return url.hasDirectoryPath
    }

    private func menuIcon() -> NSImage? {
        let extensionBundleURL = Bundle(for: AppPortsFinderSync.self).bundleURL
        let hostAppURL = extensionBundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: hostAppURL.path) else { return nil }
        guard let copy = NSWorkspace.shared.icon(forFile: hostAppURL.path).copy() as? NSImage else {
            return nil
        }
        copy.size = NSSize(width: 16, height: 16)
        copy.isTemplate = false
        return copy
    }
}
