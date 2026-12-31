//
//  OverviewAppIconCache.swift
//  AppPorts
//
//  Local icon cache for the Overview dashboard.
//
//  Offline rows must never call `NSWorkspace.icon(forFile:)` on a `/Volumes/...`
//  path: a detached disk would wake the drive (and an SMB share would stall the
//  main thread) just to draw a generic document icon. Icons are therefore
//  captured into the local caches directory while the drive is still online and
//  replayed from there afterwards.
//

import AppKit
import CryptoKit
import Foundation
import UniformTypeIdentifiers

final class OverviewAppIconCache {
    @MainActor static let shared = OverviewAppIconCache()

    private static let maxCachedFiles = 120
    private static let iconSide = 64
    private static let externalVolumePrefix = "/Volumes/"

    private let cacheDirectory: URL

    init(cacheDirectory: URL = OverviewAppIconCache.defaultCacheDirectory()) {
        self.cacheDirectory = cacheDirectory
    }

    static func defaultCacheDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AppPorts/OverviewIcons", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("AppPorts/OverviewIcons", isDirectory: true)
    }

    // MARK: - Online capture

    /// Only call while the external drive is online. Capturing is sequential and
    /// best-effort: a missing icon never fails the caller.
    func cacheOnlineIcons(for apps: [AppItem]) {
        let paths = apps.map { $0.displayURL.standardizedFileURL.path }
        guard !paths.isEmpty else { return }
        let directory = cacheDirectory
        Task.detached(priority: .utility) {
            Self.captureIcons(atPaths: paths, into: directory)
        }
    }

    private nonisolated static func captureIcons(atPaths paths: [String], into directory: URL) {
        let fileManager = FileManager.default
        for path in paths {
            let destination = directory.appendingPathComponent(Self.fileName(for: path))
            if fileManager.fileExists(atPath: destination.path) { continue }
            guard fileManager.fileExists(atPath: path) else { continue }
            guard let data = Self.pngData(forIconAt: path) else { continue }
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
            } catch {
                AppLogger.shared.logError(
                    "写入总览图标缓存失败",
                    error: error,
                    errorCode: "OVERVIEW-ICON-CACHE-WRITE-FAILED"
                )
            }
        }
        Self.prune(directory: directory, keeping: Self.maxCachedFiles, fileManager: fileManager)
    }

    private nonisolated static func pngData(forIconAt path: String) -> Data? {
        let icon = NSWorkspace.shared.icon(forFile: path)
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Self.iconSide,
            pixelsHigh: Self.iconSide,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        let side = CGFloat(Self.iconSide)
        representation.size = NSSize(width: side, height: side)
        guard let context = NSGraphicsContext(bitmapImageRep: representation) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        icon.draw(
            in: NSRect(x: 0, y: 0, width: side, height: side),
            from: .zero,
            operation: .copy,
            fraction: 1
        )
        context.flushGraphics()
        return representation.representation(using: .png, properties: [:])
    }

    private nonisolated static func prune(directory: URL, keeping limit: Int, fileManager: FileManager) {
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), files.count > limit else { return }
        let sorted = files.sorted { lhs, rhs in
            Self.modificationDate(of: lhs) > Self.modificationDate(of: rhs)
        }
        for url in sorted.dropFirst(limit) {
            try? fileManager.removeItem(at: url)
        }
    }

    private nonisolated static func modificationDate(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private nonisolated static func fileName(for path: String) -> String {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".png"
    }

    // MARK: - Offline-safe accessors

    @MainActor
    func icon(forRunningApp app: OverviewDashboardModel.ActiveExternalApp) -> NSImage {
        if app.isBackgroundProcess {
            return NSWorkspace.shared.icon(for: .unixExecutable)
        }
        let running = NSRunningApplication(processIdentifier: app.pid)
        let isExtensionProcess = running?.bundleURL?.pathExtension.lowercased() == "appex"
        if isExtensionProcess, let hostPath = app.bundlePath, hostPath.hasSuffix(".app") {
            if let cached = cachedIcon(forKey: hostPath) {
                return cached
            }
            if FileManager.default.fileExists(atPath: hostPath) {
                return NSWorkspace.shared.icon(forFile: hostPath)
            }
        }
        if let icon = running?.icon {
            return icon
        }
        if let identifier = app.bundleIdentifier, !identifier.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
           Self.isLocalURL(url) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if let bundlePath = app.bundlePath, let cached = cachedIcon(forKey: bundlePath) {
            return cached
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    @MainActor
    func offlineIcon(for app: OverviewDashboardModel.OfflineAppEntry) -> NSImage {
        if let identifier = app.bundleIdentifier, !identifier.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
           Self.isLocalURL(url) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if let cached = cachedIcon(forKey: app.appPath) {
            return cached
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    @MainActor
    func icon(forVolume volume: OverviewDashboardModel.OfflineVolumeEntry) -> NSImage {
        if let identifier = volume.bundleIdentifier, !identifier.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
           Self.isLocalURL(url) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        let bundleName = volume.appName.hasSuffix(".app") ? volume.appName : volume.appName + ".app"
        let localApp = URL(fileURLWithPath: "/Applications").appendingPathComponent(bundleName)
        if FileManager.default.fileExists(atPath: localApp.path) {
            return NSWorkspace.shared.icon(forFile: localApp.path)
        }
        return NSWorkspace.shared.icon(for: .folder)
    }

    @MainActor
    func icon(forDetailItem item: OverviewDashboardModel.DetailItem) -> NSImage {
        if let identifier = item.bundleIdentifier, !identifier.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
           Self.isLocalURL(url) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if let iconPath = item.iconPath, !iconPath.isEmpty {
            if let cached = cachedIcon(forKey: iconPath) {
                return cached
            }
            if Self.isLocalURL(URL(fileURLWithPath: iconPath)),
               FileManager.default.fileExists(atPath: iconPath) {
                return NSWorkspace.shared.icon(forFile: iconPath)
            }
        }
        switch item.iconKind {
        case .app:
            let appName = item.title.hasSuffix(".app") ? item.title : item.title + ".app"
            let localApp = URL(fileURLWithPath: "/Applications").appendingPathComponent(appName)
            if FileManager.default.fileExists(atPath: localApp.path) {
                return NSWorkspace.shared.icon(forFile: localApp.path)
            }
            return NSWorkspace.shared.icon(for: .applicationBundle)
        case .volume:
            let owner = item.title.components(separatedBy: " · ").first ?? item.title
            let bundleName = owner.hasSuffix(".app") ? owner : owner + ".app"
            let localApp = URL(fileURLWithPath: "/Applications").appendingPathComponent(bundleName)
            if FileManager.default.fileExists(atPath: localApp.path) {
                return NSWorkspace.shared.icon(forFile: localApp.path)
            }
            return NSWorkspace.shared.icon(for: .folder)
        case .symlink, .retainedBackup:
            return NSWorkspace.shared.icon(for: .folder)
        }
    }

    // MARK: - Local cache

    @MainActor
    private func cachedIcon(forKey key: String) -> NSImage? {
        let url = cacheDirectory.appendingPathComponent(Self.fileName(for: key))
        guard let data = try? Data(contentsOf: url) else { return nil }
        return NSImage(data: data)
    }

    private nonisolated static func isLocalURL(_ url: URL) -> Bool {
        !url.standardizedFileURL.path.hasPrefix(Self.externalVolumePrefix)
    }
}
