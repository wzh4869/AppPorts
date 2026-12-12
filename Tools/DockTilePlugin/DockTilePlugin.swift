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
    private static let themeDefaultsKey = "appGlassTheme" as CFString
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

        applyChoice(Self.readStoredChoice(), theme: Self.readStoredTheme(), transientRestore: false, to: dockTile)

        notificationObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.iconDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, let tile = self.currentDockTile else { return }
            let rawChoice = (notification.userInfo?["choice"] as? String) ?? Self.readStoredChoice()
            let rawTheme = (notification.userInfo?["theme"] as? String) ?? Self.readStoredTheme()
            let transientRestore = (notification.userInfo?[Self.transientRestoreKey] as? NSNumber)?.boolValue ?? false
            self.applyChoice(rawChoice, theme: rawTheme, transientRestore: transientRestore, to: tile)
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

    static func readStoredTheme() -> String? {
        _ = CFPreferencesAppSynchronize(appDomain)
        return CFPreferencesCopyAppValue(themeDefaultsKey, appDomain) as? String
    }

    static func customResourceName(for rawChoice: String?, theme rawTheme: String? = nil) -> String? {
        let isNonBlueTheme = rawTheme != nil && rawTheme != "blue"
        switch rawChoice {
        case "azure":
            return "app_icon_azure"
        case "frost":
            return "app_icon_frost"
        case "classic":
            return "app_icon_classic"
        case "liquidGlass", nil:
            return isNonBlueTheme ? "app_icon_liquid_glass" : nil
        default:
            return isNonBlueTheme ? "app_icon_liquid_glass" : nil
        }
    }

    static func resolveIconImage(for rawChoice: String?, theme rawTheme: String? = nil, pluginBundleURL: URL) -> NSImage? {
        guard let resourceName = customResourceName(for: rawChoice, theme: rawTheme),
              let image = resolveBundledPNG(named: resourceName, pluginBundleURL: pluginBundleURL) else {
            return nil
        }
        return rawChoice == "classic" ? image : tintedImage(image, theme: rawTheme)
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

    private struct IconRGB {
        let r: Double, g: Double, b: Double
        static func lerp(_ a: IconRGB, _ b: IconRGB, _ t: Double) -> IconRGB {
            let u = min(1.0, max(0.0, t))
            return IconRGB(r: a.r + (b.r - a.r) * u, g: a.g + (b.g - a.g) * u, b: a.b + (b.b - a.b) * u)
        }
    }

    private static func tintedImage(_ source: NSImage, theme rawTheme: String?) -> NSImage {
        let stops: (IconRGB, IconRGB, IconRGB, IconRGB)
        switch rawTheme {
        case "pink":
            stops = (IconRGB(r: 0.46, g: 0.04, b: 0.27), IconRGB(r: 0.95, g: 0.18, b: 0.50),
                     IconRGB(r: 1.00, g: 0.46, b: 0.72), IconRGB(r: 1.00, g: 0.88, b: 0.95))
        case "green":
            stops = (IconRGB(r: 0.02, g: 0.28, b: 0.16), IconRGB(r: 0.05, g: 0.67, b: 0.35),
                     IconRGB(r: 0.20, g: 0.86, b: 0.50), IconRGB(r: 0.78, g: 0.99, b: 0.89))
        case "purple":
            stops = (IconRGB(r: 0.20, g: 0.06, b: 0.46), IconRGB(r: 0.48, g: 0.23, b: 0.94),
                     IconRGB(r: 0.66, g: 0.46, b: 1.00), IconRGB(r: 0.91, g: 0.85, b: 1.00))
        case "clear":
            stops = (IconRGB(r: 0.29, g: 0.32, b: 0.37), IconRGB(r: 0.65, g: 0.68, b: 0.74),
                     IconRGB(r: 0.84, g: 0.86, b: 0.90), IconRGB(r: 0.97, g: 0.98, b: 0.99))
        default:
            return source
        }
        guard let cgImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return source }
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

    private func applyChoice(_ rawChoice: String?, theme rawTheme: String?, transientRestore: Bool, to dockTile: NSDockTile) {
        let pluginURL = Bundle(for: Self.self).bundleURL
        let image: NSImage?
        if let customImage = Self.resolveIconImage(for: rawChoice, theme: rawTheme, pluginBundleURL: pluginURL) {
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
