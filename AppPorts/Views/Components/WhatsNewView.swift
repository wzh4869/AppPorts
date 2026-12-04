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
                    title: "全新液态玻璃图标与四款图标切换".localized,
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
            return 172
        case .migrationNotificationToggle:
            return 214
        case .none:
            return 252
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

    var body: some View {
        VStack(spacing: 14) {
            AppPortsBrandIconView()
                .frame(width: 72, height: 72)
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
                    .fill(BoundaryConsensusStyle.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
            )
        }
        .accessibilityHidden(true)
        .onChange(of: appIconManager.selectedChoice) { _ in
            guard !reduceMotion else { return }
            withAnimation(.spring(response: 0.24, dampingFraction: 0.62)) {
                pulseScale = 1.09
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                    pulseScale = 1.0
                }
            }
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
    /// 0: APFS 盘下光标点击一键「挂载迁移」主按钮
    /// 1: 切换为「已挂载 + 还原」态
    /// 2: APFS 盘下展开右侧下拉展示备选「符号链接迁移」
    /// 3: 切换为 ExFAT 盘，主按钮自动变为「迁移」且下拉保留「挂载迁移」
    @State private var phase = 0
    @State private var tapPulse = false

    private var effectivePhase: Int {
        reduceMotion ? 2 : phase
    }

    private var isAPFSDrive: Bool {
        effectivePhase != 3
    }

    private var isMounted: Bool {
        effectivePhase == 1
    }

    private var isMenuOpen: Bool {
        effectivePhase == 2 || effectivePhase == 3
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                VStack(alignment: .trailing, spacing: 8) {
                    // 顶部外置盘格式指示条：直观展示按钮随盘格式自动切换
                    HStack(spacing: 6) {
                        driveBadge(name: "SSD", format: "APFS", active: isAPFSDrive)
                        driveBadge(name: "USB", format: "ExFAT", active: !isAPFSDrive)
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

                                statusPill
                            }

                            Text(verbatim: "~/Library/Caches/Homebrew · 12.4 GB")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        if isMounted {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.uturn.backward.circle.fill")
                                Text("还原".localized).lineLimit(1)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.07))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        } else {
                            // 1:1 复刻自适应两段式按钮：APFS 盘主按钮「挂载迁移」，ExFAT 盘自动回退「迁移」
                            HStack(spacing: 0) {
                                HStack(spacing: 5) {
                                    Image(systemName: isAPFSDrive ? "externaldrive.fill.badge.plus" : "arrow.right.circle.fill")
                                    Text(isAPFSDrive ? "挂载迁移".localized : "迁移".localized).lineLimit(1)
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.leading, 10)
                                .padding(.trailing, 6)
                                .padding(.vertical, 6)
                                .background(effectivePhase == 0 ? Color.white.opacity(0.16) : Color.clear)

                                Rectangle()
                                    .fill(Color.white.opacity(0.4))
                                    .frame(width: 1, height: 14)

                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .frame(width: 22, height: 26)
                                    .background(isMenuOpen ? Color.white.opacity(0.20) : Color.clear)
                            }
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
                    if isMenuOpen {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: isAPFSDrive ? "link" : "externaldrive.fill.badge.plus")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 20, height: 20)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(isAPFSDrive ? "符号链接迁移".localized : "挂载迁移".localized)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.primary)

                                Text(
                                    isAPFSDrive
                                        ? "不新建 APFS 卷，以符号链接指向外置存储；适合需与外盘项目同卷硬链接等场景".localized
                                        : "在外置存储上创建 APFS 卷并挂载到此目录，路径保持唯一".localized
                                )
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(width: 296, alignment: .leading)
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
                .padding(.top, 18)
                .padding(.bottom, 14)

                if !reduceMotion {
                    DemoPointerView(isTapping: tapPulse)
                        .offset(x: pointerOffset(in: geo.size).x, y: pointerOffset(in: geo.size).y)
                }
            }
        }
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.4)) { phase = 0 }
                try? await Task.sleep(nanoseconds: 1_050_000_000)
                guard !Task.isCancelled else { break }

                triggerTap()
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.35)) { phase = 1 }
                try? await Task.sleep(nanoseconds: 1_650_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.32)) { phase = 2 }
                try? await Task.sleep(nanoseconds: 1_550_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.38)) { phase = 3 }
                try? await Task.sleep(nanoseconds: 1_750_000_000)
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
        if isMounted {
            Text("挂载迁移".localized)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.purple)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.purple.opacity(0.12)))
        } else {
            Text("本地".localized)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
    }

    private func pointerOffset(in size: CGSize) -> CGPoint {
        switch phase {
        case 0:
            return CGPoint(x: max(size.width - 104, 80), y: 80)
        case 1:
            return CGPoint(x: max(size.width - 74, 80), y: 80)
        case 2:
            return CGPoint(x: max(size.width - 52, 80), y: 80)
        default:
            return CGPoint(x: 132, y: 34)
        }
    }

    private func triggerTap() {
        withAnimation(.easeOut(duration: 0.14)) { tapPulse = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            withAnimation(.easeOut(duration: 0.2)) { tapPulse = false }
        }
    }
}

// MARK: - 舞台 3：数据迁移/还原前进程占用拦截弹窗动画

@MainActor
private struct ProcessOccupationGuardStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0: 弹出占用列表（默认勾选），1: 光标点击「结束所选并继续」，2: 正在结束…，3: 复检通过清空
    @State private var phase = 0
    @State private var tapPulse = false

    private var effectivePhase: Int {
        reduceMotion ? 0 : phase
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: effectivePhase == 3 ? "checkmark.circle.fill" : "hand.raised.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(effectivePhase == 3 ? BoundaryConsensusStyle.mutedTeal : BoundaryConsensusStyle.mutedAmber)

                    Text(effectivePhase == 3 ? "当前没有进程占用这个目录。".localized : "以下进程正在使用这个目录".localized)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }

                if effectivePhase == 3 {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.accentColor)
                        Text(verbatim: "~/Library/Caches/dev-workspace")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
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
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.03))
                    )
                    .transition(.opacity)
                }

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

                    HStack(spacing: 5) {
                        if effectivePhase == 2 {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        }
                        Text(effectivePhase == 2 ? "正在结束…".localized : "结束所选并继续".localized)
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

            if !reduceMotion {
                DemoPointerView(isTapping: tapPulse)
                    .offset(x: pointerOffset(in: geo.size).x, y: pointerOffset(in: geo.size).y)
            }
        }
        }
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.35)) { phase = 0 }
                try? await Task.sleep(nanoseconds: 1_050_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.45)) { phase = 1 }
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { break }

                triggerTap()
                withAnimation(.easeOut(duration: 0.25)) { phase = 2 }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.35)) { phase = 3 }
                try? await Task.sleep(nanoseconds: 1_750_000_000)
            }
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

    private func pointerOffset(in size: CGSize) -> CGPoint {
        let cardWidth = min(size.width - 32, 440)
        let cardRight = (size.width + cardWidth) / 2
        switch phase {
        case 0:
            return CGPoint(x: size.width * 0.56, y: size.height * 0.50)
        default:
            return CGPoint(x: cardRight - 64, y: size.height * 0.72)
        }
    }

    private func triggerTap() {
        withAnimation(.easeOut(duration: 0.14)) { tapPulse = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            withAnimation(.easeOut(duration: 0.2)) { tapPulse = false }
        }
    }
}

// MARK: - 舞台 4：迁移结果 macOS 系统通知横幅动画

@MainActor
private struct MigrationNotificationStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0: 迁移进度走满，1: 右上角滑出 macOS 通知横幅，2: 光标点击通知打开任务中心详情
    @State private var phase = 0
    @State private var tapPulse = false

    private var effectivePhase: Int {
        reduceMotion ? 1 : phase
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // 底部：任务中心进度卡片
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("任务中心".localized)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if effectivePhase >= 1 {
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
                            .fill(effectivePhase >= 1 ? BoundaryConsensusStyle.mutedTeal : Color.accentColor)
                            .frame(width: proxy.size.width * (effectivePhase == 0 ? 0.68 : 1.0))
                    }
                }
                .frame(height: 6)
            }
            .padding(14)
            .frame(width: 258)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(BoundaryConsensusStyle.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        effectivePhase == 2 ? Color.accentColor : BoundaryConsensusStyle.cardBorder,
                        lineWidth: effectivePhase == 2 ? 1.5 : 1
                    )
            )
            .offset(x: 28, y: 100)

            // 右上角：macOS 系统通知横幅
            if effectivePhase >= 1 {
                HStack(alignment: .center, spacing: 10) {
                    AppPortsBrandIconView()
                        .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("迁移任务已完成".localized)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(verbatim: "Xcode · 14.2 GB")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(width: 266)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 5)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 18)
                .padding(.trailing, 22)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if !reduceMotion {
                DemoPointerView(isTapping: tapPulse)
                    .offset(x: pointerOffset(in: geo.size).x, y: pointerOffset(in: geo.size).y)
            }
        }
        }
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.4)) { phase = 0 }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { phase = 1 }
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                guard !Task.isCancelled else { break }

                triggerTap()
                withAnimation(.easeInOut(duration: 0.3)) { phase = 2 }
                try? await Task.sleep(nanoseconds: 1_850_000_000)
            }
        }
    }

    private func pointerOffset(in size: CGSize) -> CGPoint {
        switch phase {
        case 0:
            return CGPoint(x: max(size.width * 0.58, 120), y: size.height * 0.48)
        default:
            return CGPoint(x: max(size.width - 135, 140), y: 46)
        }
    }

    private func triggerTap() {
        withAnimation(.easeOut(duration: 0.14)) { tapPulse = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            withAnimation(.easeOut(duration: 0.2)) { tapPulse = false }
        }
    }
}

// MARK: - 通用演示光标与静音循环视频宿主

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
                            Capsule()
                                .fill(index == safeIndex ? Color.accentColor : Color.primary.opacity(0.16))
                                .frame(width: index == safeIndex ? 18 : 6, height: 6)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: safeIndex)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(format: "%lld / %lld".localized, safeIndex + 1, pages.count))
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
        .frame(width: 640, height: 590)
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
