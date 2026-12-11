//
//  AppIconView.swift
//  AppPorts
//
//  Created by shimoko.com on 2026/2/6.
//

import AppKit
import Darwin
import SwiftUI

/// 应用图标异步加载视图（缓存命中时首帧同步绘制，仅在缓存缺失或失效时异步解码）
struct AppIconView: View {
    let url: URL
    var size: CGFloat = 40

    @State private var loadedIcon: NSImage? = nil
    @State private var iconRevision = 0
    @State private var listenerToken: UUID? = nil

    var body: some View {
        let displayIcon = loadedIcon ?? AppIconLoader.shared.cachedIcon(for: url)
        Group {
            if let displayIcon {
                Image(nsImage: displayIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Color.clear
                    .task(id: IconRequest(url: url, revision: iconRevision)) {
                        let fetched = await AppIconLoader.shared.load(url)
                        guard !Task.isCancelled else { return }
                        loadedIcon = fetched
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .onAppear {
            registerInvalidationListener(for: url)
        }
        .onChange(of: url) { nextURL in
            loadedIcon = AppIconLoader.shared.cachedIcon(for: nextURL)
            registerInvalidationListener(for: nextURL)
        }
        .onDisappear {
            if let token = listenerToken {
                AppIconLoader.shared.unregisterInvalidationListener(token)
                listenerToken = nil
            }
        }
    }

    private func registerInvalidationListener(for targetURL: URL) {
        if let existing = listenerToken {
            AppIconLoader.shared.unregisterInvalidationListener(existing)
        }
        listenerToken = AppIconLoader.shared.registerInvalidationListener(for: targetURL) {
            loadedIcon = nil
            iconRevision &+= 1
        }
    }

    private struct IconRequest: Hashable {
        let url: URL
        let revision: Int
    }
}

/// Thread-safe, bounded memory icon cache with single notification fan-out,
/// 4-lane concurrent decoding, in-flight coalescing, and non-blocking prewarming.
final class AppIconLoader: @unchecked Sendable {
    static let shared = AppIconLoader()

    private let decodeQueue = DispatchQueue(label: "AppPorts.app-icons", qos: .userInitiated, attributes: .concurrent)
    private let prewarmQueue = DispatchQueue(label: "AppPorts.app-icons.prewarm", qos: .utility)
    private let workerSemaphore = DispatchSemaphore(value: 4)
    private let stateLock = NSLock()
    private var inFlightContinuations: [String: [CheckedContinuation<NSImage?, Never>]] = [:]
    private var listenersByKey: [String: [UUID: @MainActor () -> Void]] = [:]
    private var listenerKeysByToken: [UUID: String] = [:]
    private var notificationObserver: NSObjectProtocol?

    private static let thumbnailPixelDimension = 64
    private static let thumbnailPointDimension: CGFloat = 32
    private static let thumbnailByteCost = thumbnailPixelDimension * thumbnailPixelDimension * 4
    private static let defaultPrewarmLimit = 40

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    private init() {
        notificationObserver = NotificationCenter.default.addObserver(
            forName: .appPortalPresentationDidChange,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self, let changedURL = notification.object as? URL else { return }
            self.invalidate(changedURL)
        }
    }

    deinit {
        if let notificationObserver {
            NotificationCenter.default.removeObserver(notificationObserver)
        }
    }

    nonisolated static func cacheKey(for url: URL) -> String {
        let raw = url.path
        if !raw.isEmpty,
           !raw.hasPrefix("~"),
           !raw.contains("//"),
           !raw.contains("/."),
           !(raw.count > 1 && raw.hasSuffix("/")) {
            return raw
        }
        return (raw as NSString).standardizingPath
    }

    func cachedIcon(for url: URL) -> NSImage? {
        cache.object(forKey: Self.cacheKey(for: url) as NSString)
    }

    @MainActor
    func registerInvalidationListener(for url: URL, handler: @escaping @MainActor () -> Void) -> UUID {
        let key = Self.cacheKey(for: url)
        let token = UUID()
        stateLock.lock()
        listenersByKey[key, default: [:]][token] = handler
        listenerKeysByToken[token] = key
        stateLock.unlock()
        return token
    }

    @MainActor
    func unregisterInvalidationListener(_ token: UUID) {
        stateLock.lock()
        if let key = listenerKeysByToken.removeValue(forKey: token) {
            listenersByKey[key]?.removeValue(forKey: token)
            if listenersByKey[key]?.isEmpty == true {
                listenersByKey.removeValue(forKey: key)
            }
        }
        stateLock.unlock()
    }

    func load(_ url: URL) async -> NSImage? {
        let key = Self.cacheKey(for: url)
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }
        return await withCheckedContinuation { continuation in
            stateLock.lock()
            if let hit = cache.object(forKey: key as NSString) {
                stateLock.unlock()
                continuation.resume(returning: hit)
                return
            }
            let shouldStart = inFlightContinuations[key] == nil
            inFlightContinuations[key, default: []].append(continuation)
            stateLock.unlock()

            guard shouldStart else { return }

            decodeQueue.async { [self] in
                workerSemaphore.wait()
                let resolved: NSImage?
                if let cached = cache.object(forKey: key as NSString) {
                    resolved = cached
                } else if let thumbnail = Self.loadIcon(from: url).map(Self.decodedThumbnail) {
                    cache.setObject(thumbnail, forKey: key as NSString, cost: Self.thumbnailByteCost)
                    resolved = thumbnail
                } else {
                    resolved = nil
                }
                workerSemaphore.signal()

                stateLock.lock()
                let waiting = inFlightContinuations.removeValue(forKey: key) ?? []
                stateLock.unlock()
                for pending in waiting {
                    pending.resume(returning: resolved)
                }
            }
        }
    }

    func invalidate(_ url: URL) {
        let key = Self.cacheKey(for: url)
        cache.removeObject(forKey: key as NSString)
        stateLock.lock()
        let handlers = listenersByKey[key].map { Array($0.values) } ?? []
        stateLock.unlock()
        guard !handlers.isEmpty else { return }
        Task { @MainActor in
            for handler in handlers {
                handler()
            }
        }
    }

    func prewarm(_ urls: [URL], limit: Int = defaultPrewarmLimit) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              limit > 0, !urls.isEmpty else { return }
        var seen = Set<String>()
        var pending: [(url: URL, key: String)] = []
        pending.reserveCapacity(min(urls.count, limit))
        for url in urls {
            let key = Self.cacheKey(for: url)
            guard seen.insert(key).inserted, cache.object(forKey: key as NSString) == nil else { continue }
            pending.append((url, key))
            if pending.count >= limit { break }
        }
        guard !pending.isEmpty else { return }

        prewarmQueue.async { [self] in
            let workerCount = min(4, pending.count)
            let indexLock = NSLock()
            var nextIndex = 0

            DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
                while true {
                    indexLock.lock()
                    let current = nextIndex
                    nextIndex += 1
                    indexLock.unlock()
                    guard current < pending.count else { return }

                    let entry = pending[current]
                    if cache.object(forKey: entry.key as NSString) != nil { continue }

                    workerSemaphore.wait()
                    if cache.object(forKey: entry.key as NSString) == nil,
                       let thumbnail = Self.loadIcon(from: entry.url).map(Self.decodedThumbnail) {
                        cache.setObject(thumbnail, forKey: entry.key as NSString, cost: Self.thumbnailByteCost)
                    }
                    workerSemaphore.signal()
                }
            }
        }
    }

    /// Decode and downsample on the worker, so scrolling only draws a small bitmap.
    private static func decodedThumbnail(_ image: NSImage) -> NSImage {
        let px = thumbnailPixelDimension
        var rect = CGRect(x: 0, y: 0, width: px, height: px)
        guard let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let context = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(source, in: rect)
        guard let bitmap = context.makeImage() else { return image }
        return NSImage(cgImage: bitmap, size: NSSize(width: thumbnailPointDimension, height: thumbnailPointDimension))
    }

    private static func loadIcon(from appURL: URL) -> NSImage? {
        let path = appURL.path

        // 方式 1: NSWorkspace
        if Darwin.access(path, F_OK) == 0 {
            if let iosIcon = loadIOSAppIcon(from: appURL) {
                return iosIcon
            }
            return NSWorkspace.shared.icon(forFile: path)
        }

        // 方式 2: 解析符号链接后重试
        let resolved = appURL.resolvingSymlinksInPath()
        if resolved.path != path, Darwin.access(resolved.path, F_OK) == 0 {
            return NSWorkspace.shared.icon(forFile: resolved.path)
        }

        // 方式 3: 从 bundle .icns 直接读取
        for tryPath in [path, resolved.path] {
            guard Darwin.access(tryPath, F_OK) == 0 else { continue }
            guard let plist = NSDictionary(contentsOfFile: tryPath + "/Contents/Info.plist"),
                  let iconFile = plist["CFBundleIconFile"] as? String else { continue }
            let icnsName = iconFile.hasSuffix(".icns") ? iconFile : iconFile + ".icns"
            let icnsPath = tryPath + "/Contents/Resources/" + icnsName
            if let data = try? Data(contentsOf: URL(fileURLWithPath: icnsPath)),
               let img = NSImage(data: data) {
                return img
            }
        }

        // 最终回退
        return NSWorkspace.shared.icon(forFile: path)
    }

    /// 从 iOS app 的 Wrapper/ 目录提取 AppIcon PNG
    private static func loadIOSAppIcon(from appURL: URL) -> NSImage? {
        let basePath = appURL.path
        let wrapperDir: URL
        if Darwin.access(basePath + "/Wrapper", F_OK) == 0 {
            wrapperDir = appURL.appendingPathComponent("Wrapper")
        } else if Darwin.access(basePath + "/WrappedBundle", F_OK) == 0 {
            wrapperDir = appURL.appendingPathComponent("WrappedBundle")
        } else {
            return nil
        }

        let fm = FileManager.default
        // 查找内部 .app
        guard let innerApps = try? fm.contentsOfDirectory(at: wrapperDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles),
              let innerApp = innerApps.first(where: { $0.pathExtension == "app" }) else {
            return nil
        }

        // 查找最大的 AppIcon PNG
        guard let iconFiles = try? fm.contentsOfDirectory(at: innerApp, includingPropertiesForKeys: nil, options: .skipsHiddenFiles),
              let largestIcon = iconFiles
                .filter({ $0.lastPathComponent.hasPrefix("AppIcon") && $0.pathExtension == "png" })
                .max(by: { a, b in
                    (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 <
                    (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0
                }) else {
            return nil
        }

        return NSImage(contentsOf: largestIcon)
    }
}
