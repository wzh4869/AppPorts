import Foundation

/// Shared metadata and pending-launch store for standalone Stub Portals and AppPorts.
/// Keep this file Foundation-only so `script/build_stub_launcher.sh` can compile it
/// into `StubLauncherBinary` without AppKit, SwiftUI, or app logging dependencies.
enum OfflineLaunchStorageKind: String, Codable, Equatable, Sendable {
    case externalDisk
    case networkShare
    case appLibraryImage
}

struct OfflineLaunchRecord: Codable, Equatable, Sendable {
    let portalPath: String
    let realAppPath: String
    let appName: String
    let bundleIdentifier: String
    let driveName: String
    let volumeUUID: String?
    let storageKind: OfflineLaunchStorageKind
    let failedAt: Date
    var openAppPortsRequested: Bool

    init(
        portalPath: String,
        realAppPath: String,
        appName: String,
        bundleIdentifier: String,
        driveName: String,
        volumeUUID: String? = nil,
        storageKind: OfflineLaunchStorageKind = .externalDisk,
        failedAt: Date = Date(),
        openAppPortsRequested: Bool = false
    ) {
        self.portalPath = portalPath
        self.realAppPath = realAppPath
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.driveName = driveName
        self.volumeUUID = volumeUUID
        self.storageKind = storageKind
        self.failedAt = failedAt
        self.openAppPortsRequested = openAppPortsRequested
    }
}

final class OfflineLaunchStore: @unchecked Sendable {
    static let shared = OfflineLaunchStore()
    static let reconnectTTL: TimeInterval = 60
    static let openRequestTTL: TimeInterval = 30
    static let openAppPortsNotificationName = Notification.Name("com.shimoko.AppPorts.openOfflineDrive")
    static let appPortsBundleIdentifier = "com.shimoko.AppPorts"
    static let targetDriveNameInfoKey = "AppPortsTargetDriveName"
    static let targetStorageKindInfoKey = "AppPortsTargetStorageKind"

    let fileURL: URL
    private let lock = NSLock()
    private let fileManager = FileManager.default

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport
                .appendingPathComponent("AppPorts", isDirectory: true)
                .appendingPathComponent("pending-offline-launches.json", isDirectory: false)
        }
    }

    static func fallbackDriveName(fromRealAppPath path: String) -> String? {
        let components = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        if components.count >= 3, components[1] == "Volumes" {
            let name = components[2].trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
        return nil
    }

    func record(_ entry: OfflineLaunchRecord, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var records = loadAllUnlocked().filter { isValid($0, now: now, ttl: Self.reconnectTTL) }
        records.removeAll { standardizedPath($0.portalPath) == standardizedPath(entry.portalPath) }
        records.append(entry)
        saveUnlocked(records)
    }

    func loadValid(now: Date = Date()) -> [OfflineLaunchRecord] {
        lock.lock()
        defer { lock.unlock() }
        let all = loadAllUnlocked()
        let valid = all.filter { isValid($0, now: now, ttl: Self.reconnectTTL) }
        if valid.count != all.count {
            saveUnlocked(valid)
        }
        return valid
    }

    func consume(portalPaths: Set<String>, now: Date = Date()) {
        guard !portalPaths.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let normalized = Set(portalPaths.map(standardizedPath))
        let all = loadAllUnlocked()
        let remaining = all.filter { record in
            guard isValid(record, now: now, ttl: Self.reconnectTTL) else { return false }
            return !normalized.contains(standardizedPath(record.portalPath))
        }
        if remaining.count != all.count {
            saveUnlocked(remaining)
        }
    }

    @discardableResult
    func consumeLatestOpenRequest(now: Date = Date()) -> OfflineLaunchRecord? {
        lock.lock()
        defer { lock.unlock() }
        var records = loadAllUnlocked().filter { isValid($0, now: now, ttl: Self.reconnectTTL) }
        guard let bestIndex = records.indices
            .filter({ records[$0].openAppPortsRequested && isValid(records[$0], now: now, ttl: Self.openRequestTTL) })
            .max(by: { records[$0].failedAt < records[$1].failedAt }) else {
            return nil
        }
        let selected = records[bestIndex]
        records[bestIndex].openAppPortsRequested = false
        saveUnlocked(records)
        return selected
    }

    private func isValid(_ record: OfflineLaunchRecord, now: Date, ttl: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(record.failedAt)
        return age >= 0 && age <= ttl
    }

    private func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private func loadAllUnlocked() -> [OfflineLaunchRecord] {
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([OfflineLaunchRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveUnlocked(_ records: [OfflineLaunchRecord]) {
        if records.isEmpty {
            try? fileManager.removeItem(at: fileURL)
            return
        }
        let parent = fileURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(records)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Standalone launcher must fail silently if recording is unavailable.
        }
    }
}
