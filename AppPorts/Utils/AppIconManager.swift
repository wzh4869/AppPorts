//
//  AppIconManager.swift
//  AppPorts
//

import AppKit
import Combine
import CoreServices
import Darwin
import Foundation

/// 应用内可选图标方案。
///
/// 默认方案（`.liquidGlass`）恢复应用包内原生 Icon Composer 资产并清除 `.app` 自定义 `Icon\r`；
/// 其余方案同时更新运行期 `NSApplication.applicationIconImage`、写入 `.app` 根目录 `Icon\r`
/// 并通知 `DockTilePlugin`，使访达与程序坞在退出后也持续保留所选图标。
enum AppIconChoice: String, CaseIterable, Identifiable {
    case liquidGlass
    case azure
    case frost
    case classic

    var id: String { rawValue }

    var localizedTitle: String {
        localizedTitle(for: .blue)
    }

    func localizedTitle(for theme: AppGlassTheme) -> String {
        switch self {
        case .liquidGlass:
            return "液态玻璃".localized
        case .azure:
            switch theme {
            case .blue: return "湛蓝".localized
            case .clear: return "雾银".localized
            case .pink: return "樱粉".localized
            case .green: return "翠绿".localized
            case .purple: return "星紫".localized
            }
        case .frost:
            return "素白".localized
        case .classic:
            return "经典".localized
        }
    }

    /// 非默认方案用于覆盖应用图标的资源名；默认 `.liquidGlass` 返回 `nil` 表示使用原生 `Assets.car`。
    var resourceName: String? {
        switch self {
        case .liquidGlass: return nil
        case .azure: return "app_icon_azure"
        case .frost: return "app_icon_frost"
        case .classic: return "app_icon_classic"
        }
    }

    /// 应用内预览与品牌图标组件固定读取的内嵌位图资源名，避免 `.app` 写入 `Icon\r` 后污染默认项预览。
    var previewResourceName: String {
        switch self {
        case .liquidGlass: return "app_icon_liquid_glass"
        case .azure: return "app_icon_azure"
        case .frost: return "app_icon_frost"
        case .classic: return "app_icon_classic"
        }
    }

    static func resolved(from rawValue: String?) -> AppIconChoice {
        guard let rawValue, let choice = AppIconChoice(rawValue: rawValue) else {
            return .liquidGlass
        }
        return choice
    }
}

/// 管理应用全局图标偏好，驱动运行期、访达 `.app` 包图标与 `DockTilePlugin` 同步。
@MainActor
final class AppIconManager: ObservableObject {
    static let defaultsKey = "appIconChoice"
    static let persistedBundleMarkerKey = "appIconPersistedBundleMarker"
    static let appBundleIdentifier = "com.shimoko.AppPorts"
    static let dockIconDidChangeNotification = Notification.Name("com.shimoko.AppPorts.iconDidChange")
    static let dockTransientRestoreUserInfoKey = "transientRestore"
    static let shared = AppIconManager()

    @Published private(set) var selectedChoice: AppIconChoice
    @Published private(set) var selectedTheme: AppGlassTheme
    @Published private(set) var currentIconImage: NSImage
    @Published private(set) var bundleIconPersistenceDegraded = false

    private struct CacheKey: Hashable {
        let choice: AppIconChoice
        let theme: AppGlassTheme
    }

    private let defaults: UserDefaults
    private let bundle: Bundle
    private let appliesToApplication: Bool
    private let defaultIconProvider: () -> NSImage
    private let restoredRuntimeDefaultIconProvider: () -> NSImage?
    private let applyImage: (NSImage?) -> Void
    private let persistBundleIcon: (NSImage?, URL) -> Bool
    private let notifyDockPlugin: (AppIconChoice, Bool) -> Void
    private var baseImageCache: [AppIconChoice: NSImage] = [:]
    private var themedImageCache: [CacheKey: NSImage] = [:]

    static var isRunningTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
            || NSClassFromString("XCTest.XCTestCase") != nil
    }

    init(
        defaults: UserDefaults = .standard,
        bundle: Bundle = .main,
        appliesInTests: Bool = false,
        defaultIconProvider: (() -> NSImage)? = nil,
        restoredRuntimeDefaultIconProvider: (() -> NSImage?)? = nil,
        applyImage: ((NSImage?) -> Void)? = nil,
        persistBundleIcon: ((NSImage?, URL) -> Bool)? = nil,
        notifyDockPlugin: ((AppIconChoice, Bool) -> Void)? = nil
    ) {
        let resolvedDefaultProvider = defaultIconProvider ?? { Self.nativeBundleIcon(for: bundle) }
        self.defaults = defaults
        self.bundle = bundle
        self.appliesToApplication = appliesInTests || !Self.isRunningTests
        self.defaultIconProvider = resolvedDefaultProvider
        self.restoredRuntimeDefaultIconProvider = restoredRuntimeDefaultIconProvider ?? {
            Self.liveRestoredDefaultIcon(for: bundle)
        }
        self.applyImage = applyImage ?? { image in
            NSApplication.shared.applicationIconImage = image
            NSApplication.shared.dockTile.display()
        }
        if let persistBundleIcon {
            self.persistBundleIcon = persistBundleIcon
        } else if Self.isRunningTests {
            self.persistBundleIcon = { _, _ in true }
        } else {
            self.persistBundleIcon = Self.applyWorkspaceBundleIcon
        }
        if let notifyDockPlugin {
            self.notifyDockPlugin = notifyDockPlugin
        } else if Self.isRunningTests {
            self.notifyDockPlugin = { _, _ in }
        } else {
            self.notifyDockPlugin = Self.postDockIconDidChangeNotification
        }

        let initialChoice = AppIconChoice.resolved(from: defaults.string(forKey: Self.defaultsKey))
        let initialTheme = AppGlassTheme(rawValue: defaults.string(forKey: AppGlassTheme.defaultsKey) ?? "") ?? .blue
        self.selectedChoice = initialChoice
        self.selectedTheme = initialTheme
        let basePreview = Self.bundledPreviewImage(for: initialChoice, in: bundle, fallback: resolvedDefaultProvider)
        let preview = Self.themedImage(basePreview, for: initialChoice, theme: initialTheme)
        self.baseImageCache[initialChoice] = basePreview
        self.themedImageCache[CacheKey(choice: initialChoice, theme: initialTheme)] = preview
        self.currentIconImage = preview
    }

    static func resourceURL(for choice: AppIconChoice, in bundle: Bundle) -> URL? {
        guard let resourceName = choice.resourceName else { return nil }
        return resourceURL(named: resourceName, in: bundle)
    }

    static func previewResourceURL(for choice: AppIconChoice, in bundle: Bundle) -> URL? {
        resourceURL(named: choice.previewResourceName, in: bundle)
    }

    private static func resourceURL(named resourceName: String, in bundle: Bundle) -> URL? {
        bundle.url(forResource: resourceName, withExtension: "png", subdirectory: "AppIcons")
            ?? bundle.url(forResource: resourceName, withExtension: "png")
    }

    static func bundledImage(for choice: AppIconChoice, in bundle: Bundle) -> NSImage? {
        guard let url = resourceURL(for: choice, in: bundle) else { return nil }
        return NSImage(contentsOf: url)
    }

    static func bundledPreviewImage(
        for choice: AppIconChoice,
        in bundle: Bundle,
        fallback: () -> NSImage
    ) -> NSImage {
        if let url = previewResourceURL(for: choice, in: bundle),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return fallback()
    }

    static func nativeBundleIcon(for bundle: Bundle) -> NSImage {
        if let url = previewResourceURL(for: .liquidGlass, in: bundle),
           let image = NSImage(contentsOf: url) {
            return image
        }
        if bundle.bundleURL.pathExtension.lowercased() == "app" {
            return NSWorkspace.shared.icon(forFile: bundle.bundlePath)
        }
        return NSImage(named: NSImage.applicationIconName) ?? NSApplication.shared.applicationIconImage
    }

    static func liveRestoredDefaultIcon(for bundle: Bundle) -> NSImage? {
        guard isAppBundle(bundle.bundleURL), !hasCustomFinderIcon(at: bundle.bundleURL) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: bundle.bundlePath)
    }

    static func hasCustomFinderIcon(at bundleURL: URL) -> Bool {
        let iconFile = bundleURL.appendingPathComponent("Icon\r")
        var info = stat()
        return lstat(iconFile.path, &info) == 0
    }

    static func applyWorkspaceBundleIcon(_ image: NSImage?, to bundleURL: URL) -> Bool {
        guard isAppBundle(bundleURL) else { return true }
        let applied = NSWorkspace.shared.setIcon(image, forFile: bundleURL.path, options: [])
        if applied {
            // Update outer .app bundle mtime (outside Contents/ code-seal) and re-register with LaunchServices
            // so Dock/IconServices invalidate cached static bundle icons when Icon\r is written or removed.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: bundleURL.path)
            NSWorkspace.shared.noteFileSystemChanged(bundleURL.path)
            _ = LSRegisterURL(bundleURL as CFURL, true)
        }
        return applied
    }

    private static func postDockIconDidChangeNotification(_ choice: AppIconChoice, transientRestore: Bool) {
        let themeRaw = UserDefaults.standard.string(forKey: AppGlassTheme.defaultsKey) ?? AppGlassTheme.blue.rawValue
        var userInfo: [AnyHashable: Any] = ["choice": choice.rawValue, "theme": themeRaw]
        if transientRestore {
            userInfo[dockTransientRestoreUserInfoKey] = true
        }
        DistributedNotificationCenter.default().postNotificationName(
            dockIconDidChangeNotification,
            object: appBundleIdentifier,
            userInfo: userInfo,
            deliverImmediately: true
        )
    }

    private static func isAppBundle(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == "app"
    }

    private static func bundleFileIdentity(at url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }

    func previewImage(for choice: AppIconChoice) -> NSImage {
        previewImage(for: choice, theme: selectedTheme)
    }

    func previewImage(for choice: AppIconChoice, theme: AppGlassTheme) -> NSImage {
        let key = CacheKey(choice: choice, theme: theme)
        if let cached = themedImageCache[key] {
            return cached
        }
        let base: NSImage
        if let cachedBase = baseImageCache[choice] {
            base = cachedBase
        } else {
            base = Self.bundledPreviewImage(for: choice, in: bundle, fallback: defaultIconProvider)
            baseImageCache[choice] = base
        }
        let rendered = Self.themedImage(base, for: choice, theme: theme)
        themedImageCache[key] = rendered
        return rendered
    }

    func applyStoredIconIfNeeded() {
        let choice = AppIconChoice.resolved(from: defaults.string(forKey: Self.defaultsKey))
        let theme = AppGlassTheme(rawValue: defaults.string(forKey: AppGlassTheme.defaultsKey) ?? "") ?? .blue
        selectedChoice = choice
        selectedTheme = theme
        currentIconImage = previewImage(for: choice, theme: theme)
        guard appliesToApplication else { return }
        let overrideImage = applicationIconOverride(for: choice, theme: theme)
        // Must sync/clear `.app/Icon\r` before setting `applicationIconImage = nil`,
        // otherwise AppKit reloads the stale custom `Icon\r` from disk onto the Dock tile.
        syncPersistentBundleIcon(for: choice, theme: theme, overrideImage: overrideImage, force: false)
        applyImage(overrideImage)
        notifyDockPlugin(choice, false)
    }

    func applyGlassTheme(_ theme: AppGlassTheme) {
        guard theme != selectedTheme else { return }
        let previousTheme = selectedTheme
        selectedTheme = theme
        currentIconImage = previewImage(for: selectedChoice, theme: theme)
        guard appliesToApplication, selectedChoice != .classic else { return }
        let overrideImage = applicationIconOverride(for: selectedChoice, theme: theme)
        let hadCustomBundleIcon = Self.hasCustomFinderIcon(at: bundle.bundleURL)
        syncPersistentBundleIcon(for: selectedChoice, theme: theme, overrideImage: overrideImage, force: true)
        let restoredDefaultFromCustom = selectedChoice == .liquidGlass
            && theme == .blue
            && (previousTheme != .blue || hadCustomBundleIcon)
            && !bundleIconPersistenceDegraded
            && !Self.hasCustomFinderIcon(at: bundle.bundleURL)
        let runtimeImage: NSImage? = if restoredDefaultFromCustom {
            restoredRuntimeDefaultIconProvider()
        } else {
            overrideImage
        }
        applyImage(runtimeImage)
        _ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        notifyDockPlugin(selectedChoice, restoredDefaultFromCustom)
    }

    func select(_ choice: AppIconChoice) {
        let previousChoice = selectedChoice
        let theme = AppGlassTheme(rawValue: defaults.string(forKey: AppGlassTheme.defaultsKey) ?? "") ?? selectedTheme
        defaults.set(choice.rawValue, forKey: Self.defaultsKey)
        selectedChoice = choice
        selectedTheme = theme
        currentIconImage = previewImage(for: choice, theme: theme)

        if appliesToApplication {
            let overrideImage = applicationIconOverride(for: choice, theme: theme)
            let hadCustomBundleIcon = Self.hasCustomFinderIcon(at: bundle.bundleURL)
            // Clear/write `.app/Icon\r` and refresh LaunchServices before updating `NSApplication.applicationIconImage`.
            // When actively switching back from a custom icon to `.liquidGlass`, apply the freshly restored
            // system-rendered workspace icon for both the running session and a transient DockTilePlugin cover
            // so the first quit does not flash Dock.app's stale static bundle cache; the next cold launch calls
            // `applyStoredIconIfNeeded()` with `transientRestore = false` to relinquish control back to native dynamic glass.
            syncPersistentBundleIcon(for: choice, theme: theme, overrideImage: overrideImage, force: true)
            let restoredDefaultFromCustom = choice == .liquidGlass
                && theme == .blue
                && (previousChoice != .liquidGlass || hadCustomBundleIcon)
                && !bundleIconPersistenceDegraded
                && !Self.hasCustomFinderIcon(at: bundle.bundleURL)
            let runtimeImage: NSImage? = if restoredDefaultFromCustom {
                restoredRuntimeDefaultIconProvider()
            } else {
                overrideImage
            }
            applyImage(runtimeImage)
            _ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            notifyDockPlugin(choice, restoredDefaultFromCustom)
        }

        if previousChoice != choice {
            AppLogger.shared.logContext("切换应用图标", details: [
                ("from", previousChoice.rawValue),
                ("to", choice.rawValue),
                ("theme", theme.rawValue),
                ("persisted", String(!bundleIconPersistenceDegraded))
            ])
        }
    }

    private func syncPersistentBundleIcon(
        for choice: AppIconChoice,
        theme: AppGlassTheme,
        overrideImage: NSImage?,
        force: Bool
    ) {
        let targetURL = bundle.bundleURL
        guard Self.isAppBundle(targetURL) else {
            bundleIconPersistenceDegraded = false
            return
        }

        let customIconExists = Self.hasCustomFinderIcon(at: targetURL)
        let recordedMarker = defaults.string(forKey: Self.persistedBundleMarkerKey)

        if choice == .liquidGlass && theme == .blue {
            guard customIconExists, force || recordedMarker != nil else {
                if !customIconExists, recordedMarker != nil {
                    defaults.removeObject(forKey: Self.persistedBundleMarkerKey)
                }
                bundleIconPersistenceDegraded = false
                return
            }
            if persistBundleIcon(nil, targetURL) {
                defaults.removeObject(forKey: Self.persistedBundleMarkerKey)
                bundleIconPersistenceDegraded = false
            } else {
                bundleIconPersistenceDegraded = true
                AppLogger.shared.logContext("清除应用包自定义图标失败，保留运行期默认图标", details: [
                    ("bundle", targetURL.path)
                ], level: "WARN")
            }
            return
        }

        guard let overrideImage else { return }
        let identity = Self.bundleFileIdentity(at: targetURL) ?? targetURL.standardizedFileURL.path
        let themeSuffix = choice == .classic ? "classic" : theme.rawValue
        let expectedMarker = "\(identity):\(choice.rawValue):\(themeSuffix)"
        guard force || !customIconExists || recordedMarker != expectedMarker else {
            bundleIconPersistenceDegraded = false
            return
        }

        if persistBundleIcon(overrideImage, targetURL) {
            defaults.set(expectedMarker, forKey: Self.persistedBundleMarkerKey)
            bundleIconPersistenceDegraded = false
        } else {
            bundleIconPersistenceDegraded = true
            AppLogger.shared.logContext("写入应用包全局图标失败，降级为运行期图标", details: [
                ("choice", choice.rawValue),
                ("theme", theme.rawValue),
                ("bundle", targetURL.path)
            ], level: "WARN")
        }
    }

    private func applicationIconOverride(for choice: AppIconChoice, theme: AppGlassTheme) -> NSImage? {
        if choice == .liquidGlass && theme == .blue { return nil }
        let key = CacheKey(choice: choice, theme: theme)
        if let cached = themedImageCache[key] { return cached }
        let base: NSImage?
        if let cachedBase = baseImageCache[choice] {
            base = cachedBase
        } else if choice == .liquidGlass {
            base = Self.previewResourceURL(for: .liquidGlass, in: bundle).flatMap { NSImage(contentsOf: $0) }
        } else {
            base = Self.bundledImage(for: choice, in: bundle)
        }
        guard let base else {
            AppLogger.shared.log("应用图标资源缺失，回退为默认图标: \(choice.rawValue)", level: "WARN")
            return nil
        }
        baseImageCache[choice] = base
        let rendered = Self.themedImage(base, for: choice, theme: theme)
        themedImageCache[key] = rendered
        return rendered
    }

    private struct IconRGB {
        let r: Double, g: Double, b: Double
        static func lerp(_ a: IconRGB, _ b: IconRGB, _ t: Double) -> IconRGB {
            let u = min(1.0, max(0.0, t))
            return IconRGB(r: a.r + (b.r - a.r) * u, g: a.g + (b.g - a.g) * u, b: a.b + (b.b - a.b) * u)
        }
    }

    private static func themeRampStops(for theme: AppGlassTheme) -> (IconRGB, IconRGB, IconRGB, IconRGB)? {
        switch theme {
        case .pink:
            return (IconRGB(r: 0.46, g: 0.04, b: 0.27), IconRGB(r: 0.95, g: 0.18, b: 0.50),
                    IconRGB(r: 1.00, g: 0.46, b: 0.72), IconRGB(r: 1.00, g: 0.88, b: 0.95))
        case .green:
            return (IconRGB(r: 0.02, g: 0.28, b: 0.16), IconRGB(r: 0.05, g: 0.67, b: 0.35),
                    IconRGB(r: 0.20, g: 0.86, b: 0.50), IconRGB(r: 0.78, g: 0.99, b: 0.89))
        case .purple:
            return (IconRGB(r: 0.20, g: 0.06, b: 0.46), IconRGB(r: 0.48, g: 0.23, b: 0.94),
                    IconRGB(r: 0.66, g: 0.46, b: 1.00), IconRGB(r: 0.91, g: 0.85, b: 1.00))
        case .clear:
            return (IconRGB(r: 0.29, g: 0.32, b: 0.37), IconRGB(r: 0.65, g: 0.68, b: 0.74),
                    IconRGB(r: 0.84, g: 0.86, b: 0.90), IconRGB(r: 0.97, g: 0.98, b: 0.99))
        case .blue:
            return nil
        }
    }

    /// 按四段式手工校准色带对蓝白系图标做感知亮度重映射，消除色相旋转带来的偏暗与蓝边溢色；经典图标保持原样。
    static func themedImage(_ source: NSImage, for choice: AppIconChoice, theme: AppGlassTheme) -> NSImage {
        guard choice != .classic, let stops = themeRampStops(for: theme),
              let cgImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return source }
        let width = cgImage.width, height = cgImage.height, bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return source }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let (s0, s1, s2, s3) = stops
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let aByte = pixels[i + 3]
            if aByte == 0 { continue }
            let a = Double(aByte) / 255.0
            let r = min(1.0, (Double(pixels[i]) / 255.0) / a)
            let g = min(1.0, (Double(pixels[i + 1]) / 255.0) / a)
            let b = min(1.0, (Double(pixels[i + 2]) / 255.0) / a)
            let maxC = max(r, max(g, b)), minC = min(r, min(g, b)), chroma = maxC - minC
            guard chroma > 0.004, b >= r else { continue }

            let gray = 0.26 * r + 0.54 * g + 0.20 * b
            let tone = min(1.0, max(0.0, (0.22 * r + 0.52 * g + 0.26 * b - 0.05) / 0.82))
            let sampled: IconRGB = tone < 0.36
                ? IconRGB.lerp(s0, s1, tone / 0.36)
                : (tone < 0.66 ? IconRGB.lerp(s1, s2, (tone - 0.36) / 0.30) : IconRGB.lerp(s2, s3, (tone - 0.66) / 0.34))
            let strength = min(1.0, max(0.0, (chroma / max(0.001, maxC) - 0.16) / 0.22))
            let whiteMix = min(1.0, max(0.0, (minC - 0.64) / 0.32))
            let outR = (gray * (1.0 - strength) + sampled.r * strength) * (1.0 - whiteMix) + maxC * whiteMix
            let outG = (gray * (1.0 - strength) + sampled.g * strength) * (1.0 - whiteMix) + maxC * whiteMix
            let outB = (gray * (1.0 - strength) + sampled.b * strength) * (1.0 - whiteMix) + maxC * whiteMix
            pixels[i]     = UInt8(min(255.0, max(0.0, round(outR * a * 255.0))))
            pixels[i + 1] = UInt8(min(255.0, max(0.0, round(outG * a * 255.0))))
            pixels[i + 2] = UInt8(min(255.0, max(0.0, round(outB * a * 255.0))))
        }
        guard let outCG = ctx.makeImage() else { return source }
        return NSImage(cgImage: outCG, size: source.size)
    }
}
