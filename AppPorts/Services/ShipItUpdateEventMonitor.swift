import CoreServices
import Foundation

/// Watch the cache parent so a ShipIt directory can be created or replaced after startup.
final class ShipItUpdateEventMonitor: @unchecked Sendable {
    private let caches: URL
    private let latency: TimeInterval
    private let onChange: @Sendable () -> Void
    private let watchedFiles: Set<String>
    private let queue = DispatchQueue(label: "com.shimoko.AppPorts.shipitEvents")
    private var stream: FSEventStreamRef?
    private var activeRoots: Set<String> = []
    private var directories: Set<String> = []
    private var watchedAppPaths: Set<String> = []
    private var homebrewCaskPaths: Set<String> = []
    private var homebrewRecordsDirectory: String?

    init(caches: URL, latency: TimeInterval = 1, watchedFiles: [URL] = [], onChange: @escaping @Sendable () -> Void) {
        self.caches = URL(fileURLWithPath: Self.canonicalFilePath(for: caches))
        self.latency = latency; self.onChange = onChange
        self.watchedFiles = Set(watchedFiles.map { Self.canonicalFilePath(for: $0) })
    }

    private static func canonicalFilePath(for url: URL) -> String {
        let standardized = url.standardizedFileURL
        if let resolved = DiskUtility.resolvedPath(standardized.path) {
            return resolved
        }
        var current = standardized
        var trailingComponents: [String] = []
        while current.path != "/" {
            let name = current.lastPathComponent
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path else { break }
            trailingComponents.append(name)
            current = parent
            if let resolvedAncestor = DiskUtility.resolvedPath(current.path) {
                var rebuilt = URL(fileURLWithPath: resolvedAncestor)
                for component in trailingComponents.reversed() {
                    rebuilt.appendPathComponent(component)
                }
                return rebuilt.standardizedFileURL.path
            }
        }
        return standardized.resolvingSymlinksInPath().standardizedFileURL.path
    }

    @discardableResult
    func start(
        identifiers: Set<String>,
        watchedAppPaths: Set<String> = [],
        homebrewCaskPaths: Set<String> = [],
        homebrewRecordsDirectory: String? = nil
    ) -> Bool {
        queue.sync {
            directories = Set(identifiers.map { $0 + ".ShipIt" })
            self.watchedAppPaths = Set(watchedAppPaths.map { Self.canonicalFilePath(for: URL(fileURLWithPath: $0)) })
            self.homebrewCaskPaths = Set(homebrewCaskPaths.map { Self.canonicalFilePath(for: URL(fileURLWithPath: $0)) })
            self.homebrewRecordsDirectory = homebrewRecordsDirectory.map { Self.canonicalFilePath(for: URL(fileURLWithPath: $0)) }

            let fm = FileManager.default
            var desiredRoots = Set([caches.path] + watchedFiles.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path })
            for appPath in self.watchedAppPaths {
                let parent = URL(fileURLWithPath: appPath).deletingLastPathComponent().path
                if fm.fileExists(atPath: parent) { desiredRoots.insert(parent) }
            }
            for caskPath in self.homebrewCaskPaths {
                let parent = URL(fileURLWithPath: caskPath).deletingLastPathComponent().path
                if fm.fileExists(atPath: parent) { desiredRoots.insert(parent) }
            }
            if let hbDir = self.homebrewRecordsDirectory, fm.fileExists(atPath: hbDir) {
                desiredRoots.insert(hbDir)
            }

            if stream != nil && activeRoots == desiredRoots { return true }
            if let existing = stream {
                FSEventStreamStop(existing)
                FSEventStreamInvalidate(existing)
                FSEventStreamRelease(existing)
                stream = nil
                activeRoots = []
            }

            var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil, release: nil, copyDescription: nil)
            guard let created = FSEventStreamCreate(kCFAllocatorDefault, { _, context, count, paths, flags, _ in
                guard let context else { return }
                let monitor = Unmanaged<ShipItUpdateEventMonitor>.fromOpaque(context).takeUnretainedValue()
                let values = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
                if (0..<count).contains(where: { monitor.accepts(path: values[$0], flags: flags[$0]) }) {
                    monitor.onChange()
                }
            }, &context, Array(desiredRoots).sorted() as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                latency, UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagWatchRoot)) else { return false }
            FSEventStreamSetDispatchQueue(created, queue)
            guard FSEventStreamStart(created) else {
                FSEventStreamInvalidate(created); FSEventStreamRelease(created)
                return false
            }
            stream = created
            activeRoots = desiredRoots
            return true
        }
    }

    func stop() {
        queue.sync {
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
            self.activeRoots = []
        }
    }

    private func accepts(path: String, flags: FSEventStreamEventFlags) -> Bool {
        if watchedFiles.contains(path) { return true }
        // Coalesced/dropped events require checking current state, never trusting event details.
        let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagRootChanged)
        if flags & rescan != 0 { return true }

        // 1. ShipIt cache directory & state/log events.
        let prefix = caches.path + "/"
        if path.hasPrefix(prefix) {
            let parts = path.dropFirst(prefix.count).split(separator: "/")
            guard let first = parts.first, directories.contains(String(first)) else { return false }
            if parts.count == 1 {
                let replacement = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated
                    | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
                return flags & replacement != 0
            }
            return parts.count == 2 && ["ShipItState.plist", "ShipIt_stderr.log"].contains(String(parts[1]))
        }

        // 2. Managed local app paths (detect real app overwriting a portal or portal Info.plist changes).
        if watchedAppPaths.contains(path) { return true }
        if path.hasSuffix("/Contents/Info.plist") {
            let bundlePath = String(path.dropLast("/Contents/Info.plist".count))
            if watchedAppPaths.contains(bundlePath) { return true }
        }

        // 3. Registered Homebrew Caskroom events (cask root or commit metadata only).
        if let hbDir = homebrewRecordsDirectory,
           path.hasPrefix(hbDir + "/"),
           path.hasSuffix(".json") {
            return true
        }
        if !homebrewCaskPaths.isEmpty {
            if homebrewCaskPaths.contains(path) { return true }
            for suffix in ["/.metadata/INSTALL_RECEIPT.json", "/.metadata/config.json"] where path.hasSuffix(suffix) {
                let caskPath = String(path.dropLast(suffix.count))
                if homebrewCaskPaths.contains(caskPath) { return true }
            }
        }

        return false
    }

    deinit { stop() }
}
