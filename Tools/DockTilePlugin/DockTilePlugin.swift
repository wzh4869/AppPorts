//
//  DockTilePlugin.swift
//  AppPortsDockTilePlugin
//

import AppKit
import CoreFoundation
import Foundation

/// 程序坞常驻图标插件（`NSDockTilePlugIn`）。
///
/// 由 `Dock.app` 在应用运行期及退出后加载，确保用户选择的非默认图标在退出 AppPorts 后
/// 仍在程序坞保持显示；当选择默认「液态玻璃」时，仅在当次从自定义图标主动切回后短暂用
/// 内嵌 PNG 覆盖 `Dock.app` 过期的静态缓存，下次冷启动即置回 `nil` 交还原生动态材质。
@objc(AppPortsDockTilePlugin)
public final class AppPortsDockTilePlugin: NSObject, NSDockTilePlugIn {
    private static let appDomain = "com.shimoko.AppPorts" as CFString
    private static let defaultsKey = "appIconChoice" as CFString
    private static let iconDidChangeNotification = Notification.Name("com.shimoko.AppPorts.iconDidChange")
    private static let transientRestoreKey = "transientRestore"

    private var currentDockTile: NSDockTile?
    private var notificationObserver: NSObjectProtocol?

    public func setDockTile(_ dockTile: NSDockTile?) {
        currentDockTile = dockTile

        if let notificationObserver {
            DistributedNotificationCenter.default().removeObserver(notificationObserver)
            self.notificationObserver = nil
        }

        guard let dockTile else { return }

        applyChoice(Self.readStoredChoice(), transientRestore: false, to: dockTile)

        notificationObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.iconDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, let tile = self.currentDockTile else { return }
            let rawChoice = (notification.userInfo?["choice"] as? String) ?? Self.readStoredChoice()
            let transientRestore = (notification.userInfo?[Self.transientRestoreKey] as? NSNumber)?.boolValue ?? false
            self.applyChoice(rawChoice, transientRestore: transientRestore, to: tile)
        }
    }

    deinit {
        if let notificationObserver {
            DistributedNotificationCenter.default().removeObserver(notificationObserver)
        }
    }

    static func readStoredChoice() -> String? {
        _ = CFPreferencesAppSynchronize(appDomain)
        return CFPreferencesCopyAppValue(defaultsKey, appDomain) as? String
    }

    static func customResourceName(for rawChoice: String?) -> String? {
        switch rawChoice {
        case "azure":
            return "app_icon_azure"
        case "frost":
            return "app_icon_frost"
        case "classic":
            return "app_icon_classic"
        default:
            return nil
        }
    }

    static func resolveIconImage(for rawChoice: String?, pluginBundleURL: URL) -> NSImage? {
        guard let resourceName = customResourceName(for: rawChoice) else {
            return nil
        }
        return resolveBundledPNG(named: resourceName, pluginBundleURL: pluginBundleURL)
    }

    static func resolveTransientDefaultIcon(pluginBundleURL: URL) -> NSImage? {
        resolveBundledPNG(named: "app_icon_liquid_glass", pluginBundleURL: pluginBundleURL)
    }

    private static func resolveBundledPNG(named resourceName: String, pluginBundleURL: URL) -> NSImage? {
        // DockTilePlugin.plugin 位于 AppPorts.app/Contents/PlugIns/DockTilePlugin.plugin
        let contentsDirectory = pluginBundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [
            contentsDirectory.appendingPathComponent("Resources/AppIcons/\(resourceName).png"),
            contentsDirectory.appendingPathComponent("Resources/\(resourceName).png")
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let image = NSImage(contentsOf: url) {
                return image
            }
        }
        return nil
    }

    private func applyChoice(_ rawChoice: String?, transientRestore: Bool, to dockTile: NSDockTile) {
        let pluginURL = Bundle(for: Self.self).bundleURL
        let image: NSImage?
        if let customImage = Self.resolveIconImage(for: rawChoice, pluginBundleURL: pluginURL) {
            image = customImage
        } else if transientRestore, (rawChoice == nil || rawChoice == "liquidGlass") {
            image = Self.resolveTransientDefaultIcon(pluginBundleURL: pluginURL)
        } else {
            image = nil
        }

        guard let image else {
            dockTile.contentView = nil
            dockTile.display()
            return
        }

        let size = dockTile.size.width > 0 ? dockTile.size : NSSize(width: 128, height: 128)
        let imageView = NSImageView(frame: NSRect(origin: .zero, size: size))
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.image = image
        dockTile.contentView = imageView
        dockTile.display()
    }
}
