//
//  AppIconManager.swift
//  AppPorts
//

import AppKit
import Combine
import Foundation

/// 应用内可选图标方案。
///
/// 默认方案（`.liquidGlass`）保留应用包内编译后的原生 Icon Composer 资产，
/// 其余方案通过运行期 `NSApplication.applicationIconImage` 切换，避免修改 `.app` 包破坏签名。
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

    static func resolved(from rawValue: String?) -> AppIconChoice {
        guard let rawValue, let choice = AppIconChoice(rawValue: rawValue) else {
            return .liquidGlass
        }
        return choice
    }
}

/// 管理应用运行期图标偏好，并驱动应用内图标展示实时同步。
@MainActor
final class AppIconManager: ObservableObject {
    static let defaultsKey = "appIconChoice"
    static let shared = AppIconManager()

    @Published private(set) var selectedChoice: AppIconChoice
    @Published private(set) var currentIconImage: NSImage

    private let defaults: UserDefaults
    private let bundle: Bundle
    private let appliesToApplication: Bool
    private let defaultIconProvider: () -> NSImage
    private let applyImage: (NSImage?) -> Void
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
        applyImage: ((NSImage?) -> Void)? = nil
    ) {
        let resolvedDefaultProvider = defaultIconProvider ?? { Self.nativeBundleIcon(for: bundle) }
        self.defaults = defaults
        self.bundle = bundle
        self.appliesToApplication = appliesInTests || !Self.isRunningTests
        self.defaultIconProvider = resolvedDefaultProvider
        self.applyImage = applyImage ?? { NSApplication.shared.applicationIconImage = $0 }

        let initialChoice = AppIconChoice.resolved(from: defaults.string(forKey: Self.defaultsKey))
        self.selectedChoice = initialChoice
        if let customImage = Self.bundledImage(for: initialChoice, in: bundle) {
            self.imageCache[initialChoice] = customImage
            self.currentIconImage = customImage
        } else {
            let nativeIcon = resolvedDefaultProvider()
            self.imageCache[.liquidGlass] = nativeIcon
            self.currentIconImage = nativeIcon
        }
    }

    static func resourceURL(for choice: AppIconChoice, in bundle: Bundle) -> URL? {
        guard let resourceName = choice.resourceName else { return nil }
        return bundle.url(forResource: resourceName, withExtension: "png", subdirectory: "AppIcons")
            ?? bundle.url(forResource: resourceName, withExtension: "png")
    }

    static func bundledImage(for choice: AppIconChoice, in bundle: Bundle) -> NSImage? {
        guard let url = resourceURL(for: choice, in: bundle) else { return nil }
        return NSImage(contentsOf: url)
    }

    static func nativeBundleIcon(for bundle: Bundle) -> NSImage {
        if bundle.bundleURL.pathExtension.lowercased() == "app" {
            return NSWorkspace.shared.icon(forFile: bundle.bundlePath)
        }
        return NSImage(named: NSImage.applicationIconName) ?? NSApplication.shared.applicationIconImage
    }

    func previewImage(for choice: AppIconChoice) -> NSImage {
        if let cached = imageCache[choice] {
            return cached
        }
        let image: NSImage
        if let customImage = Self.bundledImage(for: choice, in: bundle) {
            image = customImage
        } else {
            image = defaultIconProvider()
        }
        imageCache[choice] = image
        return image
    }

    func applyStoredIconIfNeeded() {
        let choice = AppIconChoice.resolved(from: defaults.string(forKey: Self.defaultsKey))
        selectedChoice = choice
        currentIconImage = previewImage(for: choice)
        guard appliesToApplication else { return }
        applyImage(applicationIconOverride(for: choice))
    }

    func select(_ choice: AppIconChoice) {
        let previousChoice = selectedChoice
        defaults.set(choice.rawValue, forKey: Self.defaultsKey)
        selectedChoice = choice
        currentIconImage = previewImage(for: choice)

        if appliesToApplication {
            applyImage(applicationIconOverride(for: choice))
        }

        if previousChoice != choice {
            AppLogger.shared.logContext("切换应用图标", details: [
                ("from", previousChoice.rawValue),
                ("to", choice.rawValue)
            ])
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
