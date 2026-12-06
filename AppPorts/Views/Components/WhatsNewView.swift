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
                    title: "自定义与工具目录支持卷挂载迁移与还原".localized,
                    detail: "外置存储为 APFS 时，开发工具与普通数据目录默认直接提供「挂载迁移」，一键即可按物理盘创建 APFS 卷挂载；点右侧下拉箭头仍可改用「符号链接迁移」，需要时点「还原」即可卸载回迁。".localized,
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

// MARK: - 单页共享视图

/// 单页新功能演示视图：上半区舞台 + 下半区配文 + 可选实时设置控件。
@MainActor
struct WhatsNewPageView: View {
    let page: WhatsNewPage
    var bundle: Bundle = .main

    @ObservedObject private var languageManager = LanguageManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var effectiveLanguage: String {
        if languageManager.language != "system" {
            return languageManager.language
        }
        return Locale.preferredLanguages.first ?? "zh-Hans"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            stageContainer

            VStack(alignment: .leading, spacing: 6) {
                Text(page.title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(page.detail)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            controlSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var stageContainer: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(BoundaryConsensusStyle.quoteSurface)

            stageContent
        }
        .frame(maxWidth: .infinity)
        .frame(height: stageHeight)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
        )
    }

    private var stageHeight: CGFloat {
        switch page.control {
        case .appIconPicker:
            return 160
        case .migrationNotificationToggle:
            return 214
        case .none:
            return 260
        }
    }

    @ViewBuilder
    private var stageContent: some View {
        switch page.stage {
        case .liveDemo(let kind):
            switch kind {
            case .appIconShowcase:
                AppIconShowcaseStage()
            case .volumeMountDropdown:
                VolumeMountDropdownStage()
            case .processOccupationGuard:
                ProcessOccupationGuardStage()
            case .migrationNotification:
                MigrationNotificationStage()
            case .diagnosticRedaction:
                DiagnosticRedactionStage()
            case .toolDirsCatalog:
                ToolDirsCatalogStage()
            }

        case let .bundledImage(baseName, subdirectory, fallbackSymbol, color):
            if let image = WhatsNewImageLoader.image(
                baseName: baseName,
                subdirectory: subdirectory,
                language: effectiveLanguage,
                bundle: bundle
            ) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(12)
                    .accessibilityHidden(true)
            } else {
                fallbackStageBadge(symbol: fallbackSymbol, color: color)
            }

        case let .bundledVideo(baseName, subdirectory, fallbackSymbol, color):
            if !reduceMotion,
               let url = WhatsNewImageLoader.videoURL(
                   baseName: baseName,
                   subdirectory: subdirectory,
                   language: effectiveLanguage,
                   bundle: bundle
               ) {
                LoopingVideoStageView(url: url)
                    .padding(8)
                    .accessibilityHidden(true)
            } else if let image = WhatsNewImageLoader.image(
                baseName: baseName,
                subdirectory: subdirectory,
                language: effectiveLanguage,
                bundle: bundle
            ) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(12)
                    .accessibilityHidden(true)
            } else {
                fallbackStageBadge(symbol: fallbackSymbol, color: color)
            }
        }
    }

    @ViewBuilder
    private var controlSection: some View {
        switch page.control {
        case .none:
            EmptyView()
        case .appIconPicker:
            AppIconPickerView()
                .editorialCardStyle(padding: 14)
        case .migrationNotificationToggle:
            WhatsNewNotificationToggleCard()
        }
    }

    private func fallbackStageBadge(symbol: String, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(color.opacity(0.12))
            .frame(width: 64, height: 64)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(color)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - 当页实时设置控件：迁移结果系统通知

@MainActor
private struct WhatsNewNotificationToggleCard: View {
    @AppStorage(MigrationNotificationService.enabledDefaultsKey) private var migrationNotificationsEnabled = true
    @ObservedObject private var notifications = MigrationNotificationService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("迁移结果系统通知".localized)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Text("迁移完成或遇到异常需要处理时，通过 macOS 系统通知提醒你。".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle("迁移结果系统通知".localized, isOn: $migrationNotificationsEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .fixedSize()
            }

            if migrationNotificationsEnabled, notifications.authorizationStatus == .denied {
                Divider()
                HStack(alignment: .center, spacing: 10) {
                    Text("系统通知权限未开启，请前往系统设置允许 AppPorts 发送通知。".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button("打开系统通知设置".localized) {
                        MigrationNotificationService.openSystemNotificationSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
        .editorialCardStyle(padding: 14)
        .onAppear {
            notifications.refreshAuthorizationStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            notifications.refreshAuthorizationStatus()
        }
        .onChange(of: migrationNotificationsEnabled) { enabled in
            guard enabled else { return }
            Task { _ = await notifications.requestAuthorizationIfNeeded() }
        }
    }
}

// MARK: - 舞台 1：实时图标与程序坞预览

@MainActor
private struct AppIconShowcaseStage: View {
    @ObservedObject private var appIconManager = AppIconManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseScale: CGFloat = 1.0
    @State private var pulseTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 12) {
            AppPortsBrandIconView()
                .frame(width: 68, height: 68)
                .scaleEffect(pulseScale)
                .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 5)

            // 模拟程序坞条：直观展示图标在运行期程序坞里的实际效果。
            HStack(spacing: 10) {
                dockPlaceholder(symbol: "folder")
                dockPlaceholder(symbol: "safari")

                VStack(spacing: 3) {
                    AppPortsBrandIconView()
                        .frame(width: 30, height: 30)
                        .scaleEffect(pulseScale)
                        .shadow(color: .black.opacity(0.16), radius: 3, x: 0, y: 1.5)
                    Circle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: 3.5, height: 3.5)
                }

                dockPlaceholder(symbol: "terminal")
                dockPlaceholder(symbol: "gearshape")
            }
            .padding(.horizontal, 14)
            .padding(.top, 7)
            .padding(.bottom, 5)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
            )
        }
        .accessibilityHidden(true)
        .onChange(of: appIconManager.selectedChoice) { _ in
            guard !reduceMotion else { return }
            pulseTask?.cancel()
            pulseTask = Task { @MainActor in
                withAnimation(.spring(response: 0.24, dampingFraction: 0.62)) {
                    pulseScale = 1.09
                }
                try? await Task.sleep(nanoseconds: 160_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                    pulseScale = 1.0
                }
            }
        }
        .onDisappear {
            pulseTask?.cancel()
            pulseTask = nil
        }
    }

    private func dockPlaceholder(symbol: String) -> some View {
        VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(width: 28, height: 28)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.65))
                }
            Color.clear.frame(width: 3.5, height: 3.5)
        }
    }
}

// MARK: - 舞台 2：按外置盘格式智能切换主按钮（「挂载迁移」↔「迁移」）动画

@MainActor
private struct VolumeMountDropdownStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAPFS = true
    @State private var isMounted = false
    @State private var isMenuOpen = false
    @State private var pointerTarget = "primary-btn"
    @State private var tapPulse = false

    private var effectiveAPFS: Bool {
        reduceMotion ? true : isAPFS
    }

    private var effectiveMounted: Bool {
        reduceMotion ? false : isMounted
    }

    private var effectiveMenuOpen: Bool {
        reduceMotion ? true : isMenuOpen
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            // 顶部外置盘格式指示条：直观展示按钮随盘格式自动切换
            HStack(spacing: 6) {
                driveBadge(name: "SSD", format: "APFS", active: effectiveAPFS)
                    .demoPointerTarget("apfs-badge")
                driveBadge(name: "USB", format: "ExFAT", active: !effectiveAPFS)
                    .demoPointerTarget("exfat-badge")
                Spacer(minLength: 0)
            }

            // 模拟开发工具 / 普通数据目录列表行
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(BoundaryConsensusStyle.mutedSlateBlue.opacity(0.12))
                    .frame(width: 34, height: 34)
                    .overlay {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(BoundaryConsensusStyle.mutedSlateBlue)
                    }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: "Homebrew")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        statusPill
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(verbatim: "~/Library/Caches/Homebrew · 12.4 GB")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                if effectiveMounted {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "eject.fill")
                                .font(.system(size: 10.5))
                            Text("卸载".localized).lineLimit(1)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.gray))

                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .font(.system(size: 11))
                            Text("还原".localized).lineLimit(1)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(Color.orange)
                        )
                        .overlay(
                            Capsule()
                                .fill(pointerTarget == "restore-btn" && tapPulse ? Color.white.opacity(0.22) : Color.clear)
                        )
                        .demoPointerTarget("restore-btn")
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    // 1:1 复刻自适应两段式按钮：APFS 盘主按钮「挂载迁移」，ExFAT 盘自动回退「迁移」
                    HStack(spacing: 0) {
                        HStack(spacing: 5) {
                            Image(systemName: effectiveAPFS ? "externaldrive.fill.badge.plus" : "arrow.right.circle.fill")
                            Text(effectiveAPFS ? "挂载迁移".localized : "迁移".localized).lineLimit(1)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.leading, 10)
                        .padding(.trailing, 6)
                        .padding(.vertical, 6)
                        .background(pointerTarget == "primary-btn" && tapPulse ? Color.white.opacity(0.22) : Color.clear)
                        .demoPointerTarget("primary-btn")

                        Rectangle()
                            .fill(Color.white.opacity(0.4))
                            .frame(width: 1, height: 14)

                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                            .frame(width: 22, height: 26)
                            .background(effectiveMenuOpen ? Color.white.opacity(0.20) : Color.clear)
                            .demoPointerTarget("chevron-btn")
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(BoundaryConsensusStyle.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
            )

            // 1:1 复刻自适应下拉备选面板
            if effectiveMenuOpen {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: effectiveAPFS ? "link" : "externaldrive.fill.badge.plus")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 20, height: 20)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(effectiveAPFS ? "符号链接迁移".localized : "挂载迁移".localized)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)

                        Text(
                            effectiveAPFS
                                ? "不新建 APFS 卷，以符号链接指向外置存储；适合需与外盘项目同卷硬链接等场景".localized
                                : "在外置存储上创建 APFS 卷并挂载到此目录，路径保持唯一".localized
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(minWidth: 280, maxWidth: 340, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.10))
                )
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: 5)
                .transition(.opacity.combined(with: .offset(y: -4)))
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.78, y: 74) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                isAPFS = true
                isMounted = false
                isMenuOpen = false
                pointerTarget = "primary-btn"
                tapPulse = false

                try? await Task.sleep(nanoseconds: 720_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.34)) { isMounted = true }
                try? await Task.sleep(nanoseconds: 1_250_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.38)) { pointerTarget = "restore-btn" }
                try? await Task.sleep(nanoseconds: 380_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.34)) { isMounted = false }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.32)) { pointerTarget = "chevron-btn" }
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.3)) { isMenuOpen = true }
                try? await Task.sleep(nanoseconds: 1_450_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.22)) { isMenuOpen = false }
                withAnimation(.easeInOut(duration: 0.42)) { pointerTarget = "exfat-badge" }
                try? await Task.sleep(nanoseconds: 360_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.32)) { isAPFS = false }
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.42)) { pointerTarget = "chevron-btn" }
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.3)) { isMenuOpen = true }
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.22)) { isMenuOpen = false }
                withAnimation(.easeInOut(duration: 0.42)) { pointerTarget = "apfs-badge" }
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.3)) { isAPFS = true }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
    }

    private func driveBadge(name: String, format: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "externaldrive.fill")
                .font(.system(size: 10.5))
            Text(verbatim: "\(name) · \(format)")
                .font(.system(size: 11, weight: active ? .semibold : .medium))
        }
        .foregroundStyle(active ? Color.accentColor : Color.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(active ? Color.accentColor.opacity(0.12) : BoundaryConsensusStyle.cardFill)
        )
        .overlay(
            Capsule()
                .strokeBorder(active ? Color.accentColor.opacity(0.45) : BoundaryConsensusStyle.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusPill: some View {
        if effectiveMounted {
            HStack(spacing: 4) {
                Image(systemName: "externaldrive.fill.badge.checkmark")
                    .font(.system(size: 9))
                Text("已挂载".localized)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(.purple)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.purple.opacity(0.12)))
        } else {
            HStack(spacing: 4) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 9))
                Text("本地".localized)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
    }
}

// MARK: - 舞台 3：数据迁移/还原前进程占用拦截弹窗动画

@MainActor
private struct ProcessOccupationGuardStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0: 弹出占用列表（默认勾选），1: 光标移至「结束所选并继续」并点击，2: 正在结束…，3: 复检通过清空
    @State private var phase = 0
    @State private var pointerTarget = "process-list"
    @State private var tapPulse = false

    private var effectivePhase: Int {
        reduceMotion ? 0 : phase
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Image(systemName: effectivePhase == 3 ? "checkmark.circle.fill" : "hand.raised.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(effectivePhase == 3 ? BoundaryConsensusStyle.mutedTeal : BoundaryConsensusStyle.mutedAmber)

                    Text(effectivePhase == 3 ? "当前没有进程占用这个目录。".localized : "以下进程正在使用这个目录".localized)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)

                    Spacer(minLength: 0)
                }

                Text(verbatim: "~/Library/Caches/dev-workspace")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Group {
                if effectivePhase == 3 {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(BoundaryConsensusStyle.mutedTeal)
                        Text("继续迁移".localized)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(BoundaryConsensusStyle.mutedTeal.opacity(0.08))
                    )
                    .transition(.opacity)
                } else {
                    VStack(spacing: 0) {
                        demoProcessRow(name: "Code Helper (4812)", path: "workspace.db-wal")
                        Divider().opacity(0.55)
                        demoProcessRow(name: "node (5104)", path: "cache/index.pack")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.03))
                    )
                    .demoPointerTarget("process-list")
                    .transition(.opacity)
                }
            }
            .frame(height: 82)

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Text("取消".localized)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .opacity(effectivePhase == 3 ? 0 : 1)

                HStack(spacing: 5) {
                    if effectivePhase == 2 {
                        ProgressView()
                            .controlSize(.mini)
                            .environment(\.colorScheme, .dark)
                    } else if effectivePhase == 3 {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                    }
                    Text(primaryButtonTitle)
                        .lineLimit(1)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(effectivePhase == 3 ? BoundaryConsensusStyle.mutedTeal : Color.accentColor)
                )
                .demoPointerTarget("terminate-btn")
            }
        }
        .padding(16)
        .frame(maxWidth: 440)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(BoundaryConsensusStyle.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 10, x: 0, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.54, y: size.height * 0.50) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.35)) {
                    phase = 0
                    pointerTarget = "process-list"
                    tapPulse = false
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.45)) {
                    phase = 1
                    pointerTarget = "terminate-btn"
                }
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { break }

                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.25)) { phase = 2 }
                try? await Task.sleep(nanoseconds: 950_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.35)) { phase = 3 }
                try? await Task.sleep(nanoseconds: 1_750_000_000)
            }
        }
    }

    private var primaryButtonTitle: String {
        switch effectivePhase {
        case 2:
            return "正在结束…".localized
        case 3:
            return "继续迁移".localized
        default:
            return "结束所选并继续".localized
        }
    }

    private func demoProcessRow(name: String, path: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.square.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Text(verbatim: path)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
    }
}

// MARK: - 舞台 4：迁移结果 macOS 系统通知横幅动画

@MainActor
private struct MigrationNotificationStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0.35
    @State private var isCompleted = false
    @State private var showBanner = false
    @State private var isDetailFocused = false
    @State private var pointerTarget = "idle"
    @State private var tapPulse = false

    private var effectiveProgress: CGFloat {
        reduceMotion ? 1.0 : progress
    }

    private var effectiveCompleted: Bool {
        reduceMotion ? true : isCompleted
    }

    private var effectiveShowBanner: Bool {
        reduceMotion ? true : showBanner
    }

    private var effectiveDetailFocused: Bool {
        reduceMotion ? false : isDetailFocused
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 底部：任务中心进度卡片
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(effectiveDetailFocused ? Color.accentColor : .secondary)
                    Text("任务中心".localized)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(effectiveDetailFocused ? Color.accentColor : .secondary)
                    Spacer(minLength: 0)
                    if effectiveCompleted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(BoundaryConsensusStyle.mutedTeal)
                    }
                }

                Text(verbatim: "Xcode · 14.2 GB")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(effectiveCompleted ? BoundaryConsensusStyle.mutedTeal : Color.accentColor)
                            .frame(width: proxy.size.width * effectiveProgress)
                    }
                }
                .frame(height: 6)

                HStack(spacing: 6) {
                    Text("已完成".localized)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(BoundaryConsensusStyle.mutedTeal)
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        Text("查看任务详情".localized)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
                .opacity(effectiveDetailFocused ? 1 : 0)
            }
            .padding(12)
            .frame(width: 266)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(effectiveDetailFocused ? Color.accentColor.opacity(0.06) : BoundaryConsensusStyle.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        effectiveDetailFocused ? Color.accentColor : BoundaryConsensusStyle.cardBorder,
                        lineWidth: effectiveDetailFocused ? 1.5 : 1
                    )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 24)
            .padding(.bottom, 16)

            // 右上角：macOS 系统通知横幅
            if effectiveShowBanner {
                HStack(alignment: .center, spacing: 10) {
                    AppPortsBrandIconView()
                        .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("迁移任务已完成".localized)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.88)

                            Spacer(minLength: 4)

                            Text(verbatim: "10:15")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }

                        Text(verbatim: "Xcode · 14.2 GB")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(width: 288)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 5)
                .opacity(effectiveDetailFocused ? 0.88 : 1.0)
                .demoPointerTarget("notification-banner")
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 14)
                .padding(.trailing, 18)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: max(size.width * 0.54, 120), y: size.height * 0.46) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                progress = 0.35
                isCompleted = false
                showBanner = false
                isDetailFocused = false
                pointerTarget = "idle"
                tapPulse = false

                withAnimation(.easeInOut(duration: 0.75)) {
                    progress = 1.0
                }
                try? await Task.sleep(nanoseconds: 780_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.25)) {
                    isCompleted = true
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                    showBanner = true
                }
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.4)) {
                    pointerTarget = "notification-banner"
                }
                try? await Task.sleep(nanoseconds: 420_000_000)
                guard !Task.isCancelled else { break }

                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.28)) {
                    isDetailFocused = true
                }
                try? await Task.sleep(nanoseconds: 1_750_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.25)) {
                    showBanner = false
                    isDetailFocused = false
                    pointerTarget = "idle"
                }
                try? await Task.sleep(nanoseconds: 320_000_000)
            }
        }
    }
}

// MARK: - 舞台 5：诊断包隐私字段一键全灭

@MainActor
private struct DiagnosticRedactionStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// 0: 日志逐行出现，1: 荧光笔逐个划上隐私值，2: 敏感值突然全部换成代号
    @State private var phase = 0
    @State private var revealedLines = 0
    @State private var markedCount = 0
    @State private var killFlash = false

    private enum Fragment {
        case plain(String)
        case sensitive(plain: String, redacted: String, order: Int)
    }

    private struct LogLine: Identifiable {
        let id: Int
        let time: String
        let level: String
        let fragments: [Fragment]
    }

    /// 七行真实日志覆盖脱敏引擎当前能隐藏的十类隐私字段，仅高亮真正被替换的隐私片段；`order` 是荧光笔的划过顺序。
    private static let lines: [LogLine] = [
        LogLine(id: 0, time: "10:15:02", level: "INFO", fragments: [
            .plain("mounted /Volumes/"),
            .sensitive(plain: "WorkDrive", redacted: "<redacted-volume>", order: 0),
            .plain(" (AppPorts-"),
            .sensitive(plain: "ClientDocs", redacted: "<item_7b3e>", order: 1),
            .plain("-3f9a2c)")
        ]),
        LogLine(id: 1, time: "10:15:03", level: "INFO", fragments: [
            .plain("target /Users/"),
            .sensitive(plain: "alex", redacted: "<redacted-user>", order: 2),
            .plain("/Library/Containers/com.tencent.xinWeChat")
        ]),
        LogLine(id: 2, time: "10:15:04", level: "WARN", fragments: [
            .plain("blocked ~/Documents/"),
            .sensitive(plain: "2026-review", redacted: "<item_9c12>", order: 3),
            .plain(".xlsx item_name="),
            .sensitive(plain: "ClientContracts", redacted: "<item_6e08>", order: 4)
        ]),
        LogLine(id: 3, time: "10:15:05", level: "DIAG", fragments: [
            .plain("account dir xwechat_files/"),
            .sensitive(plain: "wxid_8f2k3m9x1q", redacted: "<account_4f7a>", order: 5)
        ]),
        LogLine(id: 4, time: "10:15:06", level: "DIAG", fragments: [
            .plain("share smb://"),
            .sensitive(plain: "192.168.1.8/share", redacted: "<redacted-share>", order: 6),
            .plain(" from "),
            .sensitive(plain: "MacBook-Pro.local", redacted: "<redacted-host>", order: 7)
        ]),
        LogLine(id: 5, time: "10:15:07", level: "ERROR", fragments: [
            .plain("open file:///Users/"),
            .sensitive(plain: "alex", redacted: "<redacted-user>", order: 8),
            .plain("/"),
            .sensitive(plain: "tax", redacted: "<item_c41d>", order: 8),
            .plain(".pdf")
        ]),
        LogLine(id: 6, time: "10:15:08", level: "INFO", fragments: [
            .plain("output {\"src\":\"\\/Users\\/"),
            .sensitive(plain: "alex", redacted: "<redacted-user>", order: 9),
            .plain("\\/"),
            .sensitive(plain: "Photos", redacted: "<item_2a9f>", order: 9),
            .plain("\"}")
        ])
    ]

    private static let sensitiveCount = 10

    private var effectivePhase: Int {
        reduceMotion ? 2 : phase
    }

    private var isRedacted: Bool {
        effectivePhase >= 2
    }

    private var visibleLines: Int {
        reduceMotion ? Self.lines.count : revealedLines
    }

    private var effectiveMarkedCount: Int {
        reduceMotion ? Self.sensitiveCount : markedCount
    }

    var body: some View {
        GeometryReader { geo in
            let isCompact = geo.size.width < 535
            let logFontSize: CGFloat = isCompact ? 9 : 10
            let horizontalInset: CGFloat = isCompact ? 12 : 18

            VStack(spacing: 0) {
                titleBar(horizontalInset: horizontalInset)
                Divider().opacity(0.7)

                Spacer(minLength: 0)
                logLines(fontSize: logFontSize)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, horizontalInset)
                Spacer(minLength: 0)

                statusBar(horizontalInset: horizontalInset)
            }
        }
        .overlay(BoundaryConsensusStyle.mutedTeal.opacity(killFlash ? 0.14 : 0))
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                phase = 0
                revealedLines = 0
                markedCount = 0
                killFlash = false
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard !Task.isCancelled else { break }

                for index in 1...Self.lines.count {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        revealedLines = index
                    }
                    try? await Task.sleep(nanoseconds: 110_000_000)
                    guard !Task.isCancelled else { return }
                }
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.2)) { phase = 1 }
                for index in 1...Self.sensitiveCount {
                    withAnimation(.easeOut(duration: 0.16)) { markedCount = index }
                    try? await Task.sleep(nanoseconds: 70_000_000)
                    guard !Task.isCancelled else { return }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.12)) {
                    killFlash = true
                    phase = 2
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { break }
                withAnimation(.easeOut(duration: 0.3)) { killFlash = false }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { break }

                // 先保持脱敏态淡出，彻底不可见后再静默重置回初始态，避免重循环前闪回明文。
                withAnimation(.easeInOut(duration: 0.28)) {
                    revealedLines = 0
                }
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled else { break }
            }
        }
    }

    private func titleBar(horizontalInset: CGFloat) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.text")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(verbatim: "AppPorts_Log.txt")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, horizontalInset)
        .frame(height: 26)
    }

    private func logLines(fontSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.lines) { line in
                lineRow(line, fontSize: fontSize)
                    .opacity(line.id < visibleLines ? 1 : 0)
                    .offset(y: line.id < visibleLines ? 0 : 4)
            }
        }
    }

    private func lineRow(_ line: LogLine, fontSize: CGFloat) -> some View {
        let paddedLevel = line.level.padding(toLength: 5, withPad: " ", startingAt: 0)
        return HStack(spacing: 0) {
            Text(verbatim: line.time)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: true, vertical: false)
            Text(verbatim: " \(paddedLevel) ")
                .foregroundStyle(levelColor(line.level))
                .fixedSize(horizontal: true, vertical: false)

            ForEach(Array(line.fragments.enumerated()), id: \.offset) { _, fragment in
                fragmentView(fragment)
            }

            Spacer(minLength: 0)
        }
        .font(.system(size: fontSize, design: .monospaced))
        .lineLimit(1)
    }

    @ViewBuilder
    private func fragmentView(_ fragment: Fragment) -> some View {
        switch fragment {
        case .plain(let text):
            Text(verbatim: text)
                .foregroundStyle(.primary)
        case .sensitive(let plain, let redacted, let order):
            let marked = effectiveMarkedCount > order
            let highlightOpacity = colorScheme == .dark ? 0.28 : 0.36
            Text(verbatim: isRedacted ? redacted : plain)
                .foregroundStyle(isRedacted ? BoundaryConsensusStyle.mutedTeal : Color.primary)
                .padding(.horizontal, 3)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(
                            isRedacted
                                ? BoundaryConsensusStyle.mutedTeal.opacity(0.15)
                                : Color(nsColor: .systemYellow).opacity(highlightOpacity)
                        )
                        .scaleEffect(x: marked ? 1 : 0, y: 1, anchor: .leading)
                )
                .scaleEffect(isRedacted && killFlash ? 1.04 : 1.0)
        }
    }

    private func levelColor(_ level: String) -> Color {
        switch level {
        case "WARN":
            return BoundaryConsensusStyle.mutedAmber
        case "ERROR":
            return Color(nsColor: .systemRed)
        default:
            return .secondary
        }
    }

    private func statusBar(horizontalInset: CGFloat) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: "1.2 MB · 7 lines · 20261205-101508-3f8a")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, horizontalInset)
        .padding(.bottom, 10)
    }
}

// MARK: - 舞台 6：工具目录扩充至 53 项与 ~/.local 细分

@MainActor
private struct ToolDirsCatalogStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 是否已完成 `~/.local` 从整体不可迁移拆分为细分目录。
    @State private var isLocalSplit = false
    /// 拆分后当前已插入展示的目录行数（从 4 逐条快速插入到 20，对应顶部计数 37 → 53）。
    @State private var insertedCount = 0
    @State private var contentVisible = true

    private static let rowHeight: CGFloat = 44
    private static let rowSpacing: CGFloat = 6
    private static let rowStride: CGFloat = rowHeight + rowSpacing
    private static let visibleWindowRows = 4
    private static let viewportHeight: CGFloat =
        CGFloat(visibleWindowRows) * rowHeight + CGFloat(visibleWindowRows - 1) * rowSpacing

    private enum BadgeKind {
        case none
        case recommended
        case optional
    }

    private enum StatusKind {
        case nonMigratable
        case mountAction
        case local
    }

    private struct DemoToolRow: Identifiable {
        let id: String
        let name: String
        let path: String
        let size: String
        let badge: BadgeKind
        let status: StatusKind
        let iconColor: Color
    }

    private static var legacyLocalRow: DemoToolRow {
        DemoToolRow(
            id: "legacy-local",
            name: "~/.local",
            path: "~/.local",
            size: "26.8 GB",
            badge: .none,
            status: .nonMigratable,
            iconColor: .secondary
        )
    }

    /// `~/.local` 拆分后的 4 行起始条目，随后快速边滚边插入的 16 条新增开发/AI 工具目录（共 20 行，对应 33 → 53）。
    private static var expandedStreamRows: [DemoToolRow] {
        [
            // 第 1 组：~/.local 精细拆分（4 行，对应 33 → 37）
            DemoToolRow(
                id: "opencode-storage",
                name: "OpenCode 会话数据".localized,
                path: "~/.local/share/opencode/storage",
                size: "20.1 GB",
                badge: .recommended,
                status: .mountAction,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "fnm-node",
                name: "fnm Node 版本".localized,
                path: "~/.local/share/fnm",
                size: "4.9 GB",
                badge: .recommended,
                status: .mountAction,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "local-bin",
                name: "用户命令行工具".localized,
                path: "~/.local/bin",
                size: "792 MB",
                badge: .recommended,
                status: .mountAction,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "local-lib",
                name: ".local（其余）".localized,
                path: "~/.local/lib",
                size: "1.8 GB",
                badge: .optional,
                status: .nonMigratable,
                iconColor: .secondary
            ),
            // 第 2 组：快速边滚边插入的新增开发与 AI 工具目录（16 行，计数 38 → 53）
            DemoToolRow(
                id: "cargo-registry",
                name: "Rust Cargo 缓存".localized,
                path: "~/.cargo/registry",
                size: "2.8 GB",
                badge: .recommended,
                status: .local,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "go-mod",
                name: "Go 模块缓存".localized,
                path: "~/go/pkg/mod",
                size: "6.4 GB",
                badge: .recommended,
                status: .local,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "uv-cache",
                name: "uv 包缓存".localized,
                path: "~/.cache/uv",
                size: "3.9 GB",
                badge: .recommended,
                status: .local,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "pip-cache",
                name: "pip 下载缓存".localized,
                path: "~/Library/Caches/pip",
                size: "1.6 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "homebrew-cache",
                name: "Homebrew 下载缓存".localized,
                path: "~/Library/Caches/Homebrew",
                size: "4.2 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "yarn-cache",
                name: "Yarn 缓存".localized,
                path: "~/Library/Caches/Yarn",
                size: "2.1 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "puppeteer",
                name: "Puppeteer 浏览器".localized,
                path: "~/.cache/puppeteer",
                size: "860 MB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "modelscope",
                name: "ModelScope 模型".localized,
                path: "~/.cache/modelscope",
                size: "9.4 GB",
                badge: .recommended,
                status: .local,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "lmstudio",
                name: "LM Studio 模型".localized,
                path: "~/.lmstudio/models",
                size: "14.1 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "pipx",
                name: "pipx 环境".localized,
                path: "~/.local/pipx",
                size: "520 MB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "opencode-snapshot",
                name: "OpenCode 快照".localized,
                path: "~/.local/share/opencode/snapshot",
                size: "3.4 GB",
                badge: .recommended,
                status: .local,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "antigravity-ide",
                name: "Antigravity IDE 数据".localized,
                path: "~/.gemini/antigravity-ide",
                size: "1.9 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            // 最终停驻展示的 4 条代表性大体积目录
            DemoToolRow(
                id: "rustup",
                name: "Rust 工具链".localized,
                path: "~/.rustup",
                size: "11.2 GB",
                badge: .recommended,
                status: .local,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "huggingface",
                name: "Hugging Face 模型".localized,
                path: "~/.cache/huggingface",
                size: "18.6 GB",
                badge: .recommended,
                status: .local,
                iconColor: .orange
            ),
            DemoToolRow(
                id: "antigravity",
                name: "Antigravity 数据".localized,
                path: "~/.gemini/antigravity",
                size: "3.2 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "workbuddy-binaries",
                name: "WorkBuddy 运行时".localized,
                path: "~/.workbuddy/binaries",
                size: "1.4 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            )
        ]
    }

    private var catalogCount: Int {
        if reduceMotion { return 53 }
        guard isLocalSplit else { return 33 }
        return min(53, 33 + insertedCount)
    }

    private var currentRows: [DemoToolRow] {
        if reduceMotion {
            return [
                DemoToolRow(
                    id: "rm-rustup",
                    name: "Rust 工具链".localized,
                    path: "~/.rustup",
                    size: "11.2 GB",
                    badge: .recommended,
                    status: .local,
                    iconColor: .orange
                ),
                DemoToolRow(
                    id: "rm-huggingface",
                    name: "Hugging Face 模型".localized,
                    path: "~/.cache/huggingface",
                    size: "18.6 GB",
                    badge: .recommended,
                    status: .local,
                    iconColor: .orange
                ),
                DemoToolRow(
                    id: "rm-opencode",
                    name: "OpenCode 会话数据".localized,
                    path: "~/.local/share/opencode/storage",
                    size: "20.1 GB",
                    badge: .recommended,
                    status: .mountAction,
                    iconColor: .orange
                ),
                DemoToolRow(
                    id: "rm-local-lib",
                    name: ".local（其余）".localized,
                    path: "~/.local/lib",
                    size: "1.8 GB",
                    badge: .optional,
                    status: .nonMigratable,
                    iconColor: .secondary
                )
            ]
        }
        guard isLocalSplit else { return [Self.legacyLocalRow] }
        let stream = Self.expandedStreamRows
        return Array(stream.prefix(min(insertedCount, stream.count)))
    }

    private var scrollOffset: CGFloat {
        guard !reduceMotion else { return 0 }
        let overflow = max(0, currentRows.count - Self.visibleWindowRows)
        return CGFloat(overflow) * Self.rowStride
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider().opacity(0.7)

            Spacer(minLength: 0)

            ZStack(alignment: .top) {
                VStack(spacing: Self.rowSpacing) {
                    ForEach(currentRows) { row in
                        toolRowView(row)
                            .frame(height: Self.rowHeight)
                            .transition(
                                .asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity),
                                    removal: .opacity
                                )
                            )
                    }
                }
                .offset(y: -scrollOffset)
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.viewportHeight, alignment: .top)
            .clipped()
            .padding(.horizontal, 18)
            .opacity(reduceMotion ? 1 : (contentVisible ? 1 : 0))

            Spacer(minLength: 0)
        }
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            let totalRows = Self.expandedStreamRows.count
            while !Task.isCancelled {
                isLocalSplit = false
                insertedCount = 0
                contentVisible = true
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard !Task.isCancelled else { break }

                // 第 1 步：~/.local 拆分为 4 行细分目录（33 → 37）
                withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                    isLocalSplit = true
                    insertedCount = 4
                }
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { break }

                // 第 2 步：快速边往下滚动边逐条插入其余 16 项新增工具目录（38 → 53）
                for count in 5...totalRows {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        insertedCount = count
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    guard !Task.isCancelled else { return }
                }

                // 抵达 53 项后短暂定格，再柔和淡出复位循环
                try? await Task.sleep(nanoseconds: 1_450_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.22)) {
                    contentVisible = false
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { break }
            }
        }
    }

    private var titleBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)

            Text("工具目录".localized)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 0)

            Text(verbatim: "\(catalogCount)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(catalogCount == 53 ? Color.accentColor : Color.secondary)
                .monospacedDigit()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: catalogCount)
        }
        .padding(.horizontal, 18)
        .frame(height: 28)
    }

    private func toolRowView(_ row: DemoToolRow) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(row.iconColor.opacity(0.12))
                .frame(width: 28, height: 28)
                .overlay {
                    Image(systemName: row.status == .nonMigratable ? "lock.fill" : "folder.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(row.iconColor)
                }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(row.status == .nonMigratable ? .secondary : .primary)
                        .lineLimit(1)
                        .layoutPriority(1)

                    priorityPill(row.badge)
                }

                Text(verbatim: row.path)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Text(verbatim: row.size)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)

                statusBadge(row.status)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(BoundaryConsensusStyle.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func priorityPill(_ badge: BadgeKind) -> some View {
        switch badge {
        case .none:
            EmptyView()
        case .recommended:
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 5, height: 5)
                Text("推荐".localized)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.orange.opacity(0.11)))
            .fixedSize(horizontal: true, vertical: false)
        case .optional:
            HStack(spacing: 4) {
                Circle()
                    .fill(BoundaryConsensusStyle.mutedSlateBlue)
                    .frame(width: 5, height: 5)
                Text("可选".localized)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(BoundaryConsensusStyle.mutedSlateBlue)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(BoundaryConsensusStyle.mutedSlateBlue.opacity(0.11)))
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: StatusKind) -> some View {
        switch status {
        case .nonMigratable:
            HStack(spacing: 4) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8.5))
                Text("不可迁移".localized)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        case .mountAction:
            HStack(spacing: 4) {
                Image(systemName: "externaldrive.fill.badge.plus")
                    .font(.system(size: 9.5))
                Text("挂载迁移".localized)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor))
        case .local:
            HStack(spacing: 4) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 8.5))
                Text("本地".localized)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
    }
}

// MARK: - 通用演示光标与静音循环视频宿主

/// 收集舞台内可交互目标控件的几何锚点，使演示光标自动适配 22 种语言与任意窗口宽度。
private struct DemoPointerTargetBoundsKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private extension View {
    func demoPointerTarget(_ id: String) -> some View {
        anchorPreference(key: DemoPointerTargetBoundsKey.self, value: .bounds) { [id: $0] }
    }

    func demoPointerOverlay(
        enabled: Bool,
        targetID: String,
        isTapping: Bool,
        fallbackPoint: @escaping (CGSize) -> CGPoint
    ) -> some View {
        overlayPreferenceValue(DemoPointerTargetBoundsKey.self) { anchors in
            if enabled {
                GeometryReader { proxy in
                    let point: CGPoint = {
                        if targetID != "idle", let anchor = anchors[targetID] {
                            let rect = proxy[anchor]
                            return CGPoint(x: rect.midX, y: rect.midY)
                        }
                        return fallbackPoint(proxy.size)
                    }()

                    ZStack(alignment: .topLeading) {
                        DemoPointerView(isTapping: isTapping)
                            .offset(x: point.x, y: point.y)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

@MainActor
private func performDemoTap(_ tapPulse: Binding<Bool>) async {
    withAnimation(.easeOut(duration: 0.13)) { tapPulse.wrappedValue = true }
    try? await Task.sleep(nanoseconds: 190_000_000)
    guard !Task.isCancelled else { return }
    withAnimation(.easeOut(duration: 0.18)) { tapPulse.wrappedValue = false }
}

/// 轻量矢量演示光标，配合点击波纹指示「在哪点」。
private struct DemoPointerView: View {
    let isTapping: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .stroke(Color.accentColor.opacity(isTapping ? 0.65 : 0), lineWidth: 2)
                .frame(width: isTapping ? 26 : 10, height: isTapping ? 26 : 10)
                .offset(x: isTapping ? -11 : -3, y: isTapping ? -11 : -3)

            Image(systemName: "cursorarrow")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1)
                .scaleEffect(isTapping ? 0.9 : 1.0)
        }
    }
}

/// 静音无控制条的循环视频视图，供未来版本挂载 `.mp4`/`.mov` 实机操作录屏使用。
private struct LoopingVideoStageView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PlayerHostView {
        let view = PlayerHostView()
        view.configure(url: url)
        return view
    }

    func updateNSView(_ nsView: PlayerHostView, context: Context) {
        nsView.configure(url: url)
    }

    final class PlayerHostView: NSView {
        private var queuePlayer: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var playerLayer: AVPlayerLayer?
        private var currentURL: URL?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }

        func configure(url: URL) {
            guard currentURL != url else { return }
            currentURL = url
            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer(playerItem: item)
            player.isMuted = true
            let looper = AVPlayerLooper(player: player, templateItem: item)
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            layer.frame = bounds
            layer.cornerRadius = 10
            layer.masksToBounds = true
            self.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            self.layer?.addSublayer(layer)
            self.queuePlayer = player
            self.looper = looper
            self.playerLayer = layer
            player.play()
        }

        override func layout() {
            super.layout()
            playerLayer?.frame = bounds
        }

        deinit {
            queuePlayer?.pause()
        }
    }
}

// MARK: - 设置页重看弹窗（分页式）

/// 设置页「更新说明」按钮弹出的分页演示面板，可随时回顾当前版本的新内容并调整相关设置。
@MainActor
struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var languageManager = LanguageManager.shared
    @State private var pageIndex = 0

    var body: some View {
        let release = WhatsNewCatalog.current
        let pages = release.pages
        let safeIndex = pages.indices.contains(pageIndex) ? pageIndex : 0

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                AppPortsBrandIconView()
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)

                Text(String(format: "AppPorts %@ 更新内容".localized, release.version))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                Button(action: { dismiss() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("关闭".localized)
                .accessibilityLabel("关闭".localized)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 12)

            ScrollView(.vertical) {
                if !pages.isEmpty {
                    WhatsNewPageView(page: pages[safeIndex])
                        .id(pages[safeIndex].id)
                        .padding(.horizontal, 24)
                        .padding(.top, 6)
                        .padding(.bottom, 18)
                }
            }

            HStack(spacing: 10) {
                if pages.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(0..<pages.count, id: \.self) { index in
                            Button {
                                setPage(index)
                            } label: {
                                Capsule()
                                    .fill(index == safeIndex ? Color.accentColor : Color.primary.opacity(0.16))
                                    .frame(width: index == safeIndex ? 18 : 6, height: 6)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(pages[index].title)
                            .accessibilityLabel(String(format: "%lld / %lld".localized, index + 1, pages.count))
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: safeIndex)
                }

                Spacer(minLength: 0)

                if safeIndex > 0 {
                    Button("上一步".localized) {
                        setPage(safeIndex - 1)
                    }
                    .buttonStyle(.bordered)
                }

                if safeIndex < pages.count - 1 {
                    Button("继续".localized) {
                        setPage(safeIndex + 1)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("关闭".localized) {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 18)
            .background(AppSurfaceColors.content)
        }
        .background(AppSurfaceColors.content)
        .background {
            HStack(spacing: 0) {
                if safeIndex > 0 {
                    Button { setPage(safeIndex - 1) } label: { EmptyView() }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                }
                if safeIndex < pages.count - 1 {
                    Button { setPage(safeIndex + 1) } label: { EmptyView() }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(width: 640, height: 632)
    }

    private func setPage(_ target: Int) {
        if reduceMotion {
            pageIndex = target
        } else {
            withAnimation(.easeInOut(duration: 0.24)) {
                pageIndex = target
            }
        }
    }
}
