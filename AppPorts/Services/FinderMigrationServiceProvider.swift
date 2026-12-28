import AppKit
import Foundation

extension Notification.Name {
    static let appPortsIncomingFinderMigration = Notification.Name("AppPorts.incomingFinderMigration")
}

/// Holds file URLs received from the Finder right-click service until the
/// Overview dashboard is mounted and ready to run `OverviewDropClassifier`.
@MainActor
final class PendingFinderMigrationStore {
    static let shared = PendingFinderMigrationStore()
    private(set) var pendingURLs: [URL] = []

    func enqueue(_ urls: [URL]) {
        var seen = Set(pendingURLs.map { DiskEjectionController.standardizedPath($0.path) })
        for raw in urls where raw.isFileURL {
            let standardized = raw.standardizedFileURL
            let path = DiskEjectionController.standardizedPath(standardized.path)
            if !path.isEmpty, seen.insert(path).inserted {
                pendingURLs.append(standardized)
            }
        }
    }

    func consume() -> [URL] {
        let items = pendingURLs
        pendingURLs.removeAll()
        return items
    }
}

/// macOS `NSServices` receiver for "使用 AppPorts 迁往外置盘…".
/// Delegates all validation and user confirmation to the existing Overview drop flow.
final class FinderMigrationServiceProvider: NSObject {
    static let shared = FinderMigrationServiceProvider()
    static let legacyFilenamesPasteboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    static func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        var collected: [URL] = []
        var seen = Set<String>()

        func appendIfNew(_ url: URL) {
            guard url.isFileURL else { return }
            let standardized = url.standardizedFileURL
            let path = DiskEjectionController.standardizedPath(standardized.path)
            guard !path.isEmpty, seen.insert(path).inserted else { return }
            collected.append(standardized)
        }

        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            for url in urls {
                appendIfNew(url)
            }
        }

        if let paths = pasteboard.propertyList(forType: legacyFilenamesPasteboardType) as? [String] {
            for path in paths where path.hasPrefix("/") {
                appendIfNew(URL(fileURLWithPath: path))
            }
        }

        return collected
    }

    @objc func migrateItemsFromFinderService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = Self.extractFileURLs(from: pboard)
        guard !urls.isEmpty else {
            error.pointee = "未检测到可迁移的应用或文件夹。".localized as NSString
            return
        }
        AppLogger.shared.logContext(
            "收到访达右键迁移请求",
            details: [("item_count", String(urls.count))]
        )
        Task { @MainActor in
            PendingFinderMigrationStore.shared.enqueue(urls)
            NSApp.activate(ignoringOtherApps: true)
            AppDelegate.bringMainWindowToFront()
            NotificationCenter.default.post(name: .appPortsIncomingFinderMigration, object: nil)
        }
    }
}
