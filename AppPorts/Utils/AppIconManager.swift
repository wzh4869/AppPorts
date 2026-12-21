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
        switch self {
        case .liquidGlass:
            return "液态玻璃".localized
        case .azure:
            return "湛蓝".localized
        case .frost:
            return "素白".localized
        case .classic:
            return "经典".localized
        }
    }

    /// 非默认方案用于覆盖应用图标的资源名；默认 `.liquidGlass` 返回 `nil` 表示使用原生 `Assets.car`。
    var resourceName: String? {
        switch self {
        case .liquidGlass:
            return nil
        case .azure:
            return "app_icon_azure"
        case .frost:
            return "app_icon_frost"
        case .classic:
            return "app_icon_classic"
        }
    }

    /// 应用内预览与品牌图标组件固定读取的内嵌位图资源名，避免 `.app` 写入 `Icon\r` 后污染默认项预览。
    var previewResourceName: String {
        switch self {
        case .liquidGlass:
            return "app_icon_liquid_glass"
        case .azure:
            return "app_icon_azure"
        case .frost:
            return "app_icon_frost"
        case .classic:
            return "app_icon_classic"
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
    @Published private(set) var currentIconImage: NSImage
    @Published private(set) var bundleIconPersistenceDegraded = false

    private let defaults: UserDefaults
    private let bundle: Bundle
    private let appliesToApplication: Bool
    private let defaultIconProvider: () -> NSImage
    private let restoredRuntimeDefaultIconProvider: () -> NSImage?
    private let applyImage: (NSImage?) -> Void
    private let persistBundleIcon: (NSImage?, URL) -> Bool
    private let notifyDockPlugin: (AppIconChoice, Bool) -> Void
    private var imageCache: [AppIconChoice: NSImage] = [:]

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
        self.selectedChoice = initialChoice
        if let bundled = Self.bundledPreviewImageIfPresent(for: initialChoice, in: bundle) {
            self.imageCache[initialChoice] = bundled
            self.currentIconImage = bundled
        } else {
            self.currentIconImage = resolvedDefaultProvider()
        }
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

    static func bundledPreviewImageIfPresent(for choice: AppIconChoice, in bundle: Bundle) -> NSImage? {
        guard let url = previewResourceURL(for: choice, in: bundle) else { return nil }
        return NSImage(contentsOf: url)
    }

    static func bundledPreviewImage(
        for choice: AppIconChoice,
        in bundle: Bundle,
        fallback: () -> NSImage
    ) -> NSImage {
        bundledPreviewImageIfPresent(for: choice, in: bundle) ?? fallback()
    }

    private static let highResolutionWorkspaceIconSize = NSSize(width: 512, height: 512)

    static func nativeBundleIcon(for bundle: Bundle) -> NSImage {
        if let url = previewResourceURL(for: .liquidGlass, in: bundle),
           let image = NSImage(contentsOf: url) {
            return image
        }
        if bundle.bundleURL.pathExtension.lowercased() == "app" {
            return highResolutionWorkspaceIcon(forFile: bundle.bundlePath)
        }
        return NSImage(named: NSImage.applicationIconName) ?? NSApplication.shared.applicationIconImage
    }

    static func liveRestoredDefaultIcon(for bundle: Bundle) -> NSImage? {
        guard isAppBundle(bundle.bundleURL), !hasCustomFinderIcon(at: bundle.bundleURL) else {
            return nil
        }
        return highResolutionWorkspaceIcon(forFile: bundle.bundlePath)
    }

    private static func highResolutionWorkspaceIcon(forFile path: String) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: path)
        // `NSWorkspace.shared.icon(forFile:)` defaults to 32×32 pt; assigning it directly to
        // `NSApplication.applicationIconImage` causes AppKit to rasterize a single 64×64 px bitmap
        // and discard higher-resolution representations, leaving the Dock/Cmd+Tab icon blurry.
        icon.size = highResolutionWorkspaceIconSize
        return icon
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
        var userInfo: [AnyHashable: Any] = ["choice": choice.rawValue]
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
        if let cached = imageCache[choice] {
            return cached
        }
        if let bundled = Self.bundledPreviewImageIfPresent(for: choice, in: bundle) {
            imageCache[choice] = bundled
            return bundled
        }
        return defaultIconProvider()
    }

    func applyStoredIconIfNeeded() {
        let choice = AppIconChoice.resolved(from: defaults.string(forKey: Self.defaultsKey))
        selectedChoice = choice
        currentIconImage = previewImage(for: choice)
        guard appliesToApplication else { return }
        let overrideImage = applicationIconOverride(for: choice)
        // Must sync/clear `.app/Icon\r` before setting `applicationIconImage = nil`,
        // otherwise AppKit reloads the stale custom `Icon\r` from disk onto the Dock tile.
        syncPersistentBundleIcon(for: choice, overrideImage: overrideImage, force: false)
        applyImage(overrideImage)
        notifyDockPlugin(choice, false)
    }

    func select(_ choice: AppIconChoice) {
        let previousChoice = selectedChoice
        defaults.set(choice.rawValue, forKey: Self.defaultsKey)
        selectedChoice = choice
        currentIconImage = previewImage(for: choice)

        if appliesToApplication {
            let overrideImage = applicationIconOverride(for: choice)
            let hadCustomBundleIcon = Self.hasCustomFinderIcon(at: bundle.bundleURL)
            // Clear/write `.app/Icon\r` and refresh LaunchServices before updating `NSApplication.applicationIconImage`.
            // When actively switching back from a custom icon to `.liquidGlass`, apply the freshly restored
            // system-rendered workspace icon for both the running session and a transient DockTilePlugin cover
            // so the first quit does not flash Dock.app's stale static bundle cache; the next cold launch calls
            // `applyStoredIconIfNeeded()` with `transientRestore = false` to relinquish control back to native dynamic glass.
            syncPersistentBundleIcon(for: choice, overrideImage: overrideImage, force: true)
            let restoredDefaultFromCustom = choice == .liquidGlass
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
                ("persisted", String(!bundleIconPersistenceDegraded))
            ])
        }
    }

    private func syncPersistentBundleIcon(for choice: AppIconChoice, overrideImage: NSImage?, force: Bool) {
        let targetURL = bundle.bundleURL
        guard Self.isAppBundle(targetURL) else {
            bundleIconPersistenceDegraded = false
            return
        }

        let customIconExists = Self.hasCustomFinderIcon(at: targetURL)
        let recordedMarker = defaults.string(forKey: Self.persistedBundleMarkerKey)

        if choice == .liquidGlass {
            // Avoid touching .app on ordinary default launches or wiping user-pasted Finder icons.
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
        let expectedMarker = "\(identity):\(choice.rawValue)"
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
                ("bundle", targetURL.path)
            ], level: "WARN")
        }
    }

    private func applicationIconOverride(for choice: AppIconChoice) -> NSImage? {
        guard choice != .liquidGlass else { return nil }
        if let cached = imageCache[choice] {
            return cached
        }
        guard let image = Self.bundledImage(for: choice, in: bundle) else {
            AppLogger.shared.log("应用图标资源缺失，回退为默认图标: \(choice.rawValue)", level: "WARN")
            return nil
        }
        imageCache[choice] = image
        return image
    }
}
