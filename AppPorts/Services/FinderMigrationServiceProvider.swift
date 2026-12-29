import AppKit
import Combine
import Foundation

extension Notification.Name {
    static let appPortsIncomingFinderMigration = Notification.Name("AppPorts.incomingFinderMigration")
}

/// Pure drive-readiness resolver for incoming Finder migrations so cold starts
/// and non-Overview tabs never depend on `OverviewDashboardModel.drive`.
enum FinderMigrationCoordinator {
    enum ExternalDriveReadiness: Equatable, Sendable {
        case ready(URL)
        case readySwitched(URL)
        case noDriveConfigured
        case driveOfflineOrEjecting
    }

    static func resolveReadyExternalDrive(
        activeDriveURL: URL?,
        registeredDrives: [RegisteredExternalDrive],
        isSuppressed: (URL) -> Bool,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> ExternalDriveReadiness {
        if let activeDriveURL,
           !isSuppressed(activeDriveURL),
           fileExists(activeDriveURL.path) {
            return .ready(activeDriveURL)
        }
        for drive in registeredDrives {
            let candidateURL = drive.url
            if !isSuppressed(candidateURL), fileExists(drive.path) {
                return .readySwitched(candidateURL)
            }
        }
        if activeDriveURL == nil && registeredDrives.isEmpty {
            return .noDriveConfigured
        }
        return .driveOfflineOrEjecting
    }
}

/// Holds file URLs received from the Finder right-click service until the
/// host window is ready to classify and hand off to existing confirmation sheets.
@MainActor
final class PendingFinderMigrationStore: ObservableObject {
    struct PendingFolderPrompt: Equatable {
        let folders: [URL]
        let rejectedNotice: String?
    }

    static let shared = PendingFinderMigrationStore()
    private(set) var pendingURLs: [URL] = []
    private var pendingFolderPrompt: PendingFolderPrompt?
    @Published private(set) var folderPromptRevision: UInt64 = 0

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

    func enqueueFolderPrompt(folders: [URL], rejectedNotice: String?) {
        guard !folders.isEmpty else { return }
        pendingFolderPrompt = PendingFolderPrompt(folders: folders, rejectedNotice: rejectedNotice)
        folderPromptRevision &+= 1
    }

    func consumeFolderPrompt() -> PendingFolderPrompt? {
        let prompt = pendingFolderPrompt
        pendingFolderPrompt = nil
        return prompt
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

    static func makeMigrationURL(for fileURLs: [URL]) -> URL? {
        var seen = Set<String>()
        var items: [URLQueryItem] = []
        for raw in fileURLs where raw.isFileURL {
            let standardized = raw.standardizedFileURL
            let path = DiskEjectionController.standardizedPath(standardized.path)
            guard path.hasPrefix("/"), seen.insert(path).inserted else { continue }
            items.append(URLQueryItem(name: "path", value: path))
        }
        guard !items.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "appports"
        components.host = "migrate"
        components.queryItems = items
        return components.url
    }

    static func extractFileURLs(fromAppPortsURL url: URL) -> [URL] {
        guard url.scheme?.lowercased() == "appports",
              url.host?.lowercased() == "migrate",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let queryItems = components.queryItems else {
            return []
        }
        var collected: [URL] = []
        var seen = Set<String>()
        for item in queryItems where item.name == "path" {
            guard let rawPath = item.value, rawPath.hasPrefix("/") else { continue }
            let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL
            let path = DiskEjectionController.standardizedPath(standardized.path)
            guard path.hasPrefix("/"), seen.insert(path).inserted else { continue }
            collected.append(standardized)
        }
        return collected
    }

    @MainActor
    static func enqueueIncomingFileURLs(_ urls: [URL], source: String) {
        guard !urls.isEmpty else { return }
        AppLogger.shared.logContext(
            "收到访达右键迁移请求",
            details: [
                ("source", source),
                ("item_count", String(urls.count)),
                ("items", urls.map(\.lastPathComponent).joined(separator: ", "))
            ]
        )
        PendingFinderMigrationStore.shared.enqueue(urls)
        NSApp.activate(ignoringOtherApps: true)
        AppDelegate.bringMainWindowToFront()
        NotificationCenter.default.post(name: .appPortsIncomingFinderMigration, object: nil)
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
        Task { @MainActor in
            Self.enqueueIncomingFileURLs(urls, source: "nsservices")
        }
    }
}
