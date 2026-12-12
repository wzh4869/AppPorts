//
//  LanguageManager.swift
//  AppPorts
//
//  Created by shimoko.com on 2025/11/19.
//

import SwiftUI
import Combine

// MARK: - 语言管理器

/// 全局语言切换管理器
///
/// 管理应用的多语言设置，支持系统语言跟随和手动语言选择。
/// 使用 `@Published` 属性自动触发 UI 更新。
/// 具体支持的语言列表由 `AppLanguageCatalog` 统一维护。
///
/// ## 使用示例
/// ```swift
/// // 在 App 中注入
/// @StateObject private var languageManager = LanguageManager.shared
/// 
/// // 切换语言
/// LanguageManager.shared.language = "zh-Hans"
/// 
/// // 字符串本地化
/// "Hello".localized // 返回当前语言的翻译
/// ```
///
/// - Note: 语言设置自动保存到 UserDefaults，应用重启后保持
class LanguageManager: ObservableObject {
    /// 单例实例
    static let shared = LanguageManager()
    
    /// 当前选择的语言代码
    ///
    /// 可能的值：
    /// - "system": 跟随系统语言
    /// - "en": 英语
    /// - "zh-Hans": 简体中文
    /// - "zh-Hant": 繁体中文
    /// - ...以及其他支持的语言代码
    ///
    /// - Note: 变更时自动保存到 UserDefaults 并触发 UI 更新
    @Published var language: String {
        didSet {
            Self.mainBundleCache.setCurrentLanguage(language)
            // 保存到用户偏好设置
            UserDefaults.standard.set(language, forKey: "selectedLanguage")
        }
    }

    nonisolated private static let mainBundleCache = MainBundleLocalizationCache()

    // MARK: - 初始化

    /// 私有初始化（单例模式）
    ///
    /// 从 UserDefaults 加载上次保存的语言设置，默认为 "system"
    private init() {
        let initial = UserDefaults.standard.string(forKey: "selectedLanguage") ?? "system"
        Self.mainBundleCache.setCurrentLanguage(initial)
        self.language = initial
    }

    nonisolated static var currentLanguageSnapshot: String {
        mainBundleCache.getCurrentLanguage()
    }
    
    // MARK: - 计算属性
    
    /// 当前语言的 Locale 对象
    ///
    /// 用于 SwiftUI 的 `.environment(\.locale, ...)` 修饰符
    ///
    /// - Returns: 
    ///   - 如果设置为 "system"，返回 `Locale.current`
    ///   - 否则返回对应语言代码的 Locale
    var locale: Locale {
        if language == "system" {
            return Locale.current
        } else {
            return Locale(identifier: language)
        }
    }

    /// 供字节数、数字、日期与复数规则使用的 Locale。
    ///
    /// 盲文沿用 `br` 语言代码，但 ISO 639-1 中 `br` 代表布列塔尼语；
    /// 若直接交给 Foundation 格式化会输出 `okted` / `Go`，因此回退为英语。
    var formattingLocale: Locale {
        Self.formattingLocale(for: language)
    }

    /// 当前界面应使用的排版方向（供 `.environment(\.layoutDirection, ...)` 注入）。
    var layoutDirection: LayoutDirection {
        Self.layoutDirection(for: language)
    }

    static func formattingLocale(for language: String, bundle: Bundle = .main) -> Locale {
        if bundle === Bundle.main {
            if language == "system" { return Locale.current }
            return mainBundleCache.formattingLocale(for: language)
        }
        return uncachedFormattingLocale(for: language, bundle: bundle)
    }

    private static func uncachedFormattingLocale(for language: String, bundle: Bundle) -> Locale {
        let effective = effectiveLanguageCode(for: language, bundle: bundle)
        if effective == "br" {
            return Locale(identifier: "en")
        }
        if effective == "zh-martian" {
            return Locale(identifier: "zh-Hans")
        }
        if language == "system" {
            return Locale.current
        }
        return Locale(identifier: language)
    }

    /// 与实际加载的 `.lproj` 对齐的复数规则 Locale。
    static func pluralLocale(for language: String, bundle: Bundle = .main) -> Locale {
        if bundle === Bundle.main {
            return mainBundleCache.pluralLocale(for: language)
        }
        return uncachedPluralLocale(for: language, bundle: bundle)
    }

    private static func uncachedPluralLocale(for language: String, bundle: Bundle) -> Locale {
        let effective = effectiveLanguageCode(for: language, bundle: bundle)
        if effective == "br" {
            return Locale(identifier: "en")
        }
        if effective == "zh-martian" {
            return Locale(identifier: "zh-Hans")
        }
        return Locale(identifier: effective)
    }

    static func layoutDirection(for language: String, bundle: Bundle = .main) -> LayoutDirection {
        let effective = effectiveLanguageCode(for: language, bundle: bundle)
        let directionIdentifier: String
        if effective == "br" {
            directionIdentifier = "en"
        } else if effective == "zh-martian" {
            directionIdentifier = "zh-Hans"
        } else {
            directionIdentifier = effective
        }
        return Locale.characterDirection(forLanguage: directionIdentifier) == .rightToLeft
            ? .rightToLeft
            : .leftToRight
    }

    static func effectiveLanguageCode(for language: String, bundle: Bundle = .main) -> String {
        if bundle === Bundle.main {
            return mainBundleCache.effectiveLanguageCode(for: language)
        }
        if language == "system" {
            return bundle.preferredLocalizations.first ?? Locale.current.identifier
        }
        if bundle.path(forResource: language, ofType: "lproj") != nil {
            return language
        }
        let preferred = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: [language])
        return preferred.first ?? language
    }

    nonisolated static func cachedLocalizedString(forKey key: String, language: String? = nil) -> String {
        mainBundleCache.localizedString(forKey: key, language: language ?? currentLanguageSnapshot)
    }
}

private final class MainBundleLocalizationCache: @unchecked Sendable {
    private let lock = NSLock()
    private var currentLanguage = "system"
    private var effectiveCodes: [String: String] = [:]
    private var formattingLocales: [String: Locale] = [:]
    private var pluralLocales: [String: Locale] = [:]
    private var lprojBundles: [String: Bundle?] = [:]
    private var stringsByLanguage: [String: [String: String]] = [:]

    func setCurrentLanguage(_ language: String) {
        lock.lock()
        currentLanguage = language
        lock.unlock()
    }

    func getCurrentLanguage() -> String {
        lock.lock()
        let value = currentLanguage
        lock.unlock()
        return value
    }

    func effectiveLanguageCode(for language: String) -> String {
        lock.lock()
        if let cached = effectiveCodes[language] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved: String
        if language == "system" {
            resolved = Bundle.main.preferredLocalizations.first ?? Locale.current.identifier
        } else if Bundle.main.path(forResource: language, ofType: "lproj") != nil {
            resolved = language
        } else {
            let preferred = Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: [language])
            resolved = preferred.first ?? language
        }

        lock.lock()
        effectiveCodes[language] = resolved
        lock.unlock()
        return resolved
    }

    func formattingLocale(for language: String) -> Locale {
        lock.lock()
        if let cached = formattingLocales[language] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let effective = effectiveLanguageCode(for: language)
        let locale: Locale
        if effective == "br" {
            locale = Locale(identifier: "en")
        } else if effective == "zh-martian" {
            locale = Locale(identifier: "zh-Hans")
        } else {
            locale = Locale(identifier: language)
        }

        lock.lock()
        formattingLocales[language] = locale
        lock.unlock()
        return locale
    }

    func pluralLocale(for language: String) -> Locale {
        lock.lock()
        if let cached = pluralLocales[language] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let effective = effectiveLanguageCode(for: language)
        let locale: Locale
        if effective == "br" {
            locale = Locale(identifier: "en")
        } else if effective == "zh-martian" {
            locale = Locale(identifier: "zh-Hans")
        } else {
            locale = Locale(identifier: effective)
        }

        lock.lock()
        pluralLocales[language] = locale
        lock.unlock()
        return locale
    }

    private func resolvedBundle(for language: String) -> Bundle? {
        lock.lock()
        if let cached = lprojBundles[language] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let bundle: Bundle?
        if let path = Bundle.main.path(forResource: language, ofType: "lproj"),
           let exact = Bundle(path: path) {
            bundle = exact
        } else {
            let preferred = Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: [language])
            if let best = preferred.first,
               best != language,
               let path = Bundle.main.path(forResource: best, ofType: "lproj"),
               let fallback = Bundle(path: path) {
                bundle = fallback
            } else {
                bundle = nil
            }
        }

        lock.lock()
        lprojBundles[language] = bundle
        lock.unlock()
        return bundle
    }

    func localizedString(forKey key: String, language: String) -> String {
        lock.lock()
        if let cached = stringsByLanguage[language]?[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved: String
        if language == "system" {
            resolved = NSLocalizedString(key, comment: "")
        } else if let bundle = resolvedBundle(for: language),
                  let translated = key.localizedValue(in: bundle) {
            resolved = translated
        } else {
            resolved = NSLocalizedString(key, comment: "")
        }

        lock.lock()
        if (stringsByLanguage[language]?.count ?? 0) >= 4096 {
            stringsByLanguage[language]?.removeAll(keepingCapacity: true)
        }
        stringsByLanguage[language, default: [:]][key] = resolved
        lock.unlock()
        return resolved
    }
}

// MARK: - String 扩展

/// String 的本地化扩展
extension String {
    /// 按当前应用语言解析并格式化（支持 `.stringsdict` 复数规则）。
    func localizedFormat(_ arguments: CVarArg...) -> String {
        localizedFormat(arguments: arguments)
    }

    func localizedFormat(
        arguments: [CVarArg],
        language: String = LanguageManager.shared.language,
        bundle: Bundle = .main
    ) -> String {
        let format = localizedTemplate(language: language, bundle: bundle)
        let locale = LanguageManager.pluralLocale(for: language, bundle: bundle)
        return String(format: format, locale: locale, arguments: arguments)
    }

    private func localizedTemplate(language: String, bundle: Bundle) -> String {
        if bundle === Bundle.main {
            return LanguageManager.cachedLocalizedString(forKey: self, language: language)
        }
        if language == "system" {
            return bundle.localizedString(forKey: self, value: nil, table: nil)
        }
        if let path = bundle.path(forResource: language, ofType: "lproj"),
           let localizationBundle = Bundle(path: path),
           let result = localizedValue(in: localizationBundle) {
            return result
        }
        let preferred = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: [language])
        if let best = preferred.first,
           best != language,
           let path = bundle.path(forResource: best, ofType: "lproj"),
           let localizationBundle = Bundle(path: path),
           let result = localizedValue(in: localizationBundle) {
            return result
        }
        return bundle.localizedString(forKey: self, value: nil, table: nil)
    }
    /// 获取字符串的本地化版本
    ///
    /// 根据 LanguageManager 的当前语言设置返回对应的翻译文本。
    ///
    /// ## 工作原理
    /// 1. 如果设置为 "system"：使用系统默认的本地化
    /// 2. 如果设置为特定语言：从对应的 .lproj 文件中加载翻译
    ///
    /// - Returns: 本地化后的字符串，如果找不到翻译则返回原字符串
    ///
    /// - Example:
    ///   ```swift
    ///   "Welcome".localized  // 返回 "欢迎"（如果当前语言是中文）
    ///   ```
    var localized: String {
        LanguageManager.cachedLocalizedString(forKey: self)
    }

    /// Deferred translations use the requested fallback, independently of the system language.
    func localized(fallbackLanguage: String, supportedLanguages: [String]? = nil,
                   language: String = LanguageManager.shared.language,
                   bundle: Bundle = .main) -> String {
        let preferences = language == "system" ? Locale.preferredLanguages : [language]
        let selected = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: preferences).first
        for code in [selected, fallbackLanguage].compactMap({ $0 }) {
            // Xcode emits source text for some deferred entries; skip locales without approved translations.
            guard supportedLanguages?.contains(code) ?? true else { continue }
            if let path = bundle.path(forResource: code, ofType: "lproj"),
               let localization = Bundle(path: path), let value = localizedValue(in: localization) {
                return value
            }
        }
        return self
    }

    /// A valid translation can equal its key, especially in the source language.
    /// Use an explicit missing value instead of treating that equality as a miss.
    func localizedValue(in bundle: Bundle) -> String? {
        let missing = "\u{0}AppPorts.MissingLocalization"
        let result = bundle.localizedString(forKey: self, value: missing, table: nil)
        return result == missing ? nil : result
    }
}

extension Sequence where Element == String {
    /// 按当前应用语言连接列表项（如中文「、」、西文「, 」、阿语「، 」）。
    var localizedListJoined: String {
        joined(separator: "list.separator".localized)
    }
}
