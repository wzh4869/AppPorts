//
//  WhatsNewView.swift
//  AppPorts
//
//  可复用的分页式「新版本说明」数据模型、原生操作演示动画舞台、媒体加载器与弹窗视图。
//  一页代表一个新功能：上半区演示「在哪点、怎么用」，下半区配文并可选内嵌实时设置开关。
//

import AppKit
import AVFoundation
import SwiftUI

// MARK: - 数据模型与版本目录

/// 单页新版本功能演示定义（一页代表一个新功能）。
struct WhatsNewPage: Identifiable, Equatable {
    /// 上半区演示舞台形态：
    /// - `.liveDemo`：原生 SwiftUI 高保真循环操作动画（自动跟随全部 22 种语言与深浅模式，零包体积膨胀）。
    /// - `.bundledImage`：打包在 `AppPorts/Resources/WhatsNew/` 中的静态配图（支持语言后缀与符号回退）。
    /// - `.bundledVideo`：打包在 `AppPorts/Resources/WhatsNew/` 中的静音循环录屏视频（支持语言后缀与静态图/符号回退）。
    enum Stage: Equatable {
        case liveDemo(DemoKind)
        case bundledImage(
            baseName: String,
            subdirectory: String = "WhatsNew",
            fallbackSymbol: String,
            color: Color
        )
        case bundledVideo(
            baseName: String,
            subdirectory: String = "WhatsNew",
            fallbackSymbol: String,
            color: Color
        )
    }

    enum DemoKind: Equatable {
        case appIconShowcase
        case volumeMountDropdown
        case processOccupationGuard
        case migrationNotification
        case diagnosticRedaction
        case toolDirsCatalog
    }

    /// 可选的当页实时设置控件，让用户在浏览新功能的同时直接完成开关或偏好选择。
    enum Control: Equatable {
        case none
        case appIconPicker
        case migrationNotificationToggle
    }

    let id: String
    let title: String
    let detail: String
    let stage: Stage
    let control: Control
}

/// 单个版本的「新版本说明」定义。
///
/// 未来发布新版本时：
/// 1. 递增 `revision`（例如 `1` → `2`），更新 `version` 与 `pages`；
/// 2. 每页对应一个新功能：可使用 `.liveDemo(...)`、`.bundledVideo(baseName:...)` 或 `.bundledImage(baseName:...)`，
///    并按需在 `control` 中挂载真实设置项；
/// 3. 升级老用户下次首次打开会自动分页看到全部新功能，新用户走完完整欢迎引导后不会重复弹出。
struct WhatsNewRelease: Equatable {
    let revision: Int
    let version: String
    let pages: [WhatsNewPage]
}

enum WhatsNewCatalog {
    /// 当前版本的分页新功能引导。以计算属性返回，确保语言切换后立即重算本地化文案，并接受 `LocalizationAuditTests` 静态审计。
    static var current: WhatsNewRelease {
        WhatsNewRelease(
            revision: 1,
            version: "2.6.0",
            pages: [
                WhatsNewPage(
                    id: "app-icon-switcher",
                    title: "应用图标焕新，四款风格随时切换".localized,
                    detail: "默认应用图标升级为原生液态玻璃风格，并支持在液态玻璃、湛蓝、素白、经典四款之间随时切换；之后也可在「设置」中更改。".localized,
                    stage: .liveDemo(.appIconShowcase),
                    control: .appIconPicker
                ),
                WhatsNewPage(
                    id: "directory-volume-mount",
                    title: "自定义与工具目录支持无缝迁移与还原".localized,
                    detail: "外置存储为 APFS 时，开发工具与普通数据目录默认提供「标准无缝模式」，点「迁移到外部」即可按物理盘创建 APFS 卷接管；点右侧下拉箭头也可切换「快捷方式模式」，需要时点「还原」即可卸载回迁。".localized,
                    stage: .liveDemo(.volumeMountDropdown),
                    control: .none
                ),
                WhatsNewPage(
                    id: "process-occupation-guard",
                    title: "数据与目录迁移/还原前自动拦截进程占用".localized,
                    detail: "仅用于应用数据、开发工具与自选目录的迁移与还原。开始前自动检测仍在读写目录的进程，可在弹窗中多选结束，降低中途失败与数据不一致风险。".localized,
                    stage: .liveDemo(.processOccupationGuard),
                    control: .none
                ),
                WhatsNewPage(
                    id: "migration-system-notifications",
                    title: "迁移结果 macOS 系统通知".localized,
                    detail: "迁移任务完成或遇到异常需要处理时，通过 macOS 系统通知横幅及时提醒，点击通知可直达对应任务详情。你可以在下方直接决定是否开启：".localized,
                    stage: .liveDemo(.migrationNotification),
                    control: .migrationNotificationToggle
                ),
                WhatsNewPage(
                    id: "diagnostic-package-redaction",
                    title: "诊断包默认脱敏，日志隐私保护进阶".localized,
                    detail: "导出的诊断包默认隐藏用户名、外置盘名、个人目录与文件名、社交账号、网络共享与主机名，只保留应用名与扩展名等排障线索；同一份包内使用一致代号，跨次导出无法关联。".localized,
                    stage: .liveDemo(.diagnosticRedaction),
                    control: .none
                ),
                WhatsNewPage(
                    id: "dev-tool-dirs-catalog",
                    title: "工具目录扩充至 53 项，细分 ~/.local 可搬目录".localized,
                    detail: "内置工具目录清单由 33 项扩充至 53 项，新增 Rust、Go、uv、Hugging Face、ModelScope、fnm 以及 Antigravity、WorkBuddy 等常见大体积目录；原整体受限的 ~/.local 也已拆分为可安全迁移的子目录，仅保留耦合的 ~/.local/lib 不可迁移。".localized,
                    stage: .liveDemo(.toolDirsCatalog),
                    control: .none
                )
            ]
        )
    }
}

// MARK: - 媒体资源解析器（预留未来版本的实机视频与配图槽位）

enum WhatsNewImageLoader {
    private static let supportedImageExtensions = ["png", "webp", "jpg", "jpeg"]
    private static let supportedVideoExtensions = ["mp4", "mov", "m4v"]

    /// 按语言优先级查找新版本说明配图：完整语言码 → 基础语言码 → 通用图。
    static func resourceURL(
        baseName: String,
        subdirectory: String = "WhatsNew",
        language: String,
        bundle: Bundle = .main
    ) -> URL? {
        resolveURL(
            baseName: baseName,
            extensions: supportedImageExtensions,
            subdirectory: subdirectory,
            language: language,
            bundle: bundle
        )
    }

    /// 按语言优先级查找新版本说明录屏视频：完整语言码 → 基础语言码 → 通用视频。
    static func videoURL(
        baseName: String,
        subdirectory: String = "WhatsNew",
        language: String,
        bundle: Bundle = .main
    ) -> URL? {
        resolveURL(
            baseName: baseName,
            extensions: supportedVideoExtensions,
            subdirectory: subdirectory,
            language: language,
            bundle: bundle
        )
    }

    static func image(
        baseName: String,
        subdirectory: String = "WhatsNew",
        language: String,
        bundle: Bundle = .main
    ) -> NSImage? {
        guard let url = resourceURL(
            baseName: baseName,
            subdirectory: subdirectory,
            language: language,
            bundle: bundle
        ) else {
            return nil
        }
        return NSImage(contentsOf: url)
    }

    static func candidateResourceNames(baseName: String, language: String) -> [String] {
        let normalized = language.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates: [String] = []

        if !normalized.isEmpty && normalized != "system" {
            candidates.append("\(baseName)_\(normalized)")
            if let primaryCode = normalized.split(whereSeparator: { $0 == "-" || $0 == "_" }).first,
               String(primaryCode) != normalized {
                candidates.append("\(baseName)_\(primaryCode)")
            }
        }
        candidates.append(baseName)
        return candidates
    }

    private static func resolveURL(
        baseName: String,
        extensions: [String],
        subdirectory: String,
        language: String,
        bundle: Bundle
    ) -> URL? {
        for candidate in candidateResourceNames(baseName: baseName, language: language) {
            for ext in extensions {
                if let url = bundle.url(forResource: candidate, withExtension: ext, subdirectory: subdirectory) {
                    return url
                }
                if let url = bundle.url(forResource: candidate, withExtension: ext) {
                    return url
                }
            }
        }
        return nil
    }
}

