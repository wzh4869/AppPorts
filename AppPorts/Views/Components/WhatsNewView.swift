//
//  WhatsNewView.swift
//  AppPorts
//
//  可复用的分页式「新版本说明」数据模型、真实组件提取与鼠标引导聚焦舞台、媒体加载器与弹窗视图。
//  一页代表一个新功能：上半区提取真实界面组件，配合锚定真实控件的鼠标光标动画与有目的的焦点微缩放演示「在哪点、怎么用」，
//  下半区配文并可选内嵌实时设置开关。
//

import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 数据模型与版本目录

/// 单页新版本功能演示定义（一页代表一个新功能）。
struct WhatsNewPage: Identifiable, Equatable {
    /// 上半区演示舞台形态：
    /// - `.liveDemo`：直接复用真实 AppPorts SwiftUI 组件，结合真实锚定光标与焦点缩放（自动跟随全部 22 种语言与深浅模式，零包体积膨胀）。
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
        case finderContextMenu
        case fullAppDisposal
        case crossDriveTransfer
        case detachedCacheCleanup
    }

    /// 可选的当页实时设置控件，让用户在浏览新功能的同时直接完成开关或偏好选择。
    enum Control: Equatable {
        case none
        case finderSyncExtensionToggle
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
/// 1. 递增 `revision`（例如 `3` → `4`），更新 `version` 与 `pages`；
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
            revision: 3,
            version: "2.8.0",
            pages: [
                WhatsNewPage(
                    id: "finder-context-menu",
                    title: "访达右键一级菜单，一键迁往外置盘".localized,
                    detail: "在访达中右键本地应用或文件夹，即可通过带图标的一级菜单直接发起迁往外置盘，完整复用总览校验、目标盘选择与安全确认流程；自动隐藏已迁移入口、受保护主目录与 AppPorts 本体。你也可以在下方直接启用：".localized,
                    stage: .liveDemo(.finderContextMenu),
                    control: .finderSyncExtensionToggle
                ),
                WhatsNewPage(
                    id: "full-app-disposal",
                    title: "应用彻底卸载与本机残留联动清理".localized,
                    detail: "在应用页左栏与右栏右键均可彻底卸载纯本地、已链接或未链接外部应用：自动扫描本机缓存、配置与受管入口并分类展示（同名独立 CLI 目录默认不勾选但可见），全程经废纸篓可恢复，执行过程实时展示两阶段进度。".localized,
                    stage: .liveDemo(.fullAppDisposal),
                    control: .none
                ),
                WhatsNewPage(
                    id: "cross-drive-transfer",
                    title: "多块外置盘间跨盘直迁（Beta）".localized,
                    detail: "同时连接多块外置盘时，在总览、应用、应用数据、工具目录与目录迁移中右键选择「迁往另一块外置盘…」，即可直接把已迁移应用、软链、APFS 卷或稀疏映像从盘 A 拷往盘 B 并切换本机入口，全程不占用本机剩余空间。".localized,
                    stage: .liveDemo(.crossDriveTransfer),
                    control: .none
                ),
                WhatsNewPage(
                    id: "detached-cache-cleanup",
                    title: "总览「废弃外置缓存」识别与一键清理".localized,
                    detail: "当清理工具或应用自更新删除或重建了本机缓存入口，总览会自动发现外置盘上已脱钩的废弃缓存（仅限 Caches、HTTPStorages、Logs 与 Saved State 四类可重建缓存，绝不触碰核心用户数据），确认后一键移入废纸篓。".localized,
                    stage: .liveDemo(.detachedCacheCleanup),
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

// MARK: - 通用演示光标锚点（直接绑定在真实按钮与选项行上）

/// 收集舞台内真实交互控件的几何锚点，使演示光标自动适配 22 种语言、缩放倍率与任意窗口宽度。
struct DemoPointerTargetBoundsKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    func demoPointerTarget(_ id: String) -> some View {
        transformAnchorPreference(key: DemoPointerTargetBoundsKey.self, value: .bounds) { value, anchor in
            value[id] = anchor
        }
    }

    fileprivate func demoPointerOverlay(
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
                            .animation(WhatsNewStageMotion.glide, value: point)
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

/// 轻量矢量演示光标，配合点击波纹指示「在哪点、怎么操作」。
private struct DemoPointerView: View {
    let isTapping: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .stroke(Color.accentColor.opacity(isTapping ? 0.70 : 0), lineWidth: 2)
                .frame(width: isTapping ? 26 : 10, height: isTapping ? 26 : 10)
                .offset(x: isTapping ? -11 : -3, y: isTapping ? -11 : -3)

            Image(systemName: "cursorarrow")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .shadow(color: .black.opacity(0.28), radius: 2, x: 0, y: 1)
                .scaleEffect(isTapping ? 0.88 : 1.0)
        }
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
        case .finderSyncExtensionToggle:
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
            case .finderContextMenu:
                FinderContextMenuStage()
            case .fullAppDisposal:
                FullAppDisposalStage()
            case .crossDriveTransfer:
                CrossDriveTransferStage()
            case .detachedCacheCleanup:
                DetachedCacheCleanupStage()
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
        case .finderSyncExtensionToggle:
            WhatsNewFinderSyncToggleCard()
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

// MARK: - 当页实时设置控件：访达右键一级菜单开关

@MainActor
private struct WhatsNewFinderSyncToggleCard: View {
    @ObservedObject private var finderExtension = FinderSyncExtensionController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("在访达右键一级菜单显示「迁往外置盘」".localized)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Text("开启后，在访达右键本地应用或文件夹时直接显示带图标的快捷入口，一键进入 AppPorts 总览校验并确认迁移。".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle(
                    "在访达右键一级菜单显示「迁往外置盘」".localized,
                    isOn: Binding(
                        get: { finderExtension.isEnabled },
                        set: { finderExtension.setEnabled($0) }
                    )
                )
                .toggleStyle(.switch)
                .labelsHidden()
                .fixedSize()
                .disabled(finderExtension.isUpdating)
            }

            if finderExtension.needsManualApproval {
                Divider()
                HStack(alignment: .center, spacing: 10) {
                    Text("系统未自动启用访达扩展，请在「系统设置 → 通用 → 登录项与扩展 → 访达扩展」中勾选 AppPorts。".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button("打开系统扩展设置".localized) {
                        FinderSyncExtensionController.openSystemExtensionsSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
            } else if let message = finderExtension.statusMessage, !message.isEmpty {
                Divider()
                Text(verbatim: message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .editorialCardStyle(padding: 14)
        .onAppear {
            Task { await finderExtension.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await finderExtension.refresh() }
        }
    }
}

// MARK: - 真实组件切片容器与自适应弹窗宿主

private enum WhatsNewStageMotion {
    static let focus = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.62)
    static let glide = Animation.timingCurve(0.45, 0.0, 0.20, 1.0, duration: 0.56)
}

/// 将真实提取出来的 SwiftUI 界面切片按舞台尺寸清晰完整地自适应展示，并在光标操作目标时配合克制的非线性焦点微缩放。
@MainActor
private struct WhatsNewRealCardStage<Content: View>: View {
    let virtualWidth: CGFloat
    var fixedVirtualHeight: CGFloat? = nil
    var focusZoom: CGFloat = 1.0
    var focusAnchor: UnitPoint = .center
    var offsetY: CGFloat = 0
    @ViewBuilder let content: () -> Content
    @State private var measuredHeight: CGFloat = 240

    var body: some View {
        GeometryReader { proxy in
            let naturalH = fixedVirtualHeight ?? measuredHeight
            let fitScale = min(
                proxy.size.width / max(virtualWidth, 1),
                proxy.size.height / max(naturalH, 1),
                0.94
            )

            Group {
                if let fixedVirtualHeight {
                    content()
                        .frame(width: virtualWidth, height: fixedVirtualHeight)
                } else {
                    content()
                        .frame(width: virtualWidth)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(
                            GeometryReader { inner in
                                Color.clear
                                    .onAppear { measuredHeight = inner.size.height }
                                    .onChange(of: inner.size.height) { measuredHeight = $0 }
                            }
                        )
                }
            }
            .allowsHitTesting(false)
            .scaleEffect(fitScale, anchor: .center)
            .scaleEffect(focusZoom, anchor: focusAnchor)
            .offset(y: offsetY)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
        }
        .background(AppSurfaceColors.canvas)
        .clipped()
    }
}

/// 为叠加在背景切片上的真实 macOS 弹窗提供按舞台高度自动等比缩放的容器，确保完整展示零裁切。
@MainActor
private struct WhatsNewModalBackdropCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var measuredSize = CGSize(width: 460, height: 340)

    var body: some View {
        GeometryReader { proxy in
            let maxW = max(proxy.size.width - 28, 120)
            let maxH = max(proxy.size.height - 18, 100)
            let fitScale = min(
                maxW / max(measuredSize.width, 1),
                maxH / max(measuredSize.height, 1),
                0.88
            )

            content()
                .fixedSize()
                .allowsHitTesting(false)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 6)
                .background(
                    GeometryReader { inner in
                        Color.clear
                            .onAppear { measuredSize = inner.size }
                            .onChange(of: inner.size) { measuredSize = $0 }
                    }
                )
                .scaleEffect(fitScale, anchor: .center)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
        }
    }
}

/// 缓存真实的 macOS 系统 Retina 图标，供舞台中 1:1 呈现访达文件夹与应用图标。
private enum WhatsNewSystemIcons {
    static let folder: NSImage = NSWorkspace.shared.icon(for: .folder)
    static let appBundle: NSImage = NSWorkspace.shared.icon(for: .applicationBundle)
    static let hardDisk: NSImage = {
        if let type = UTType("com.apple.volume") {
            return NSWorkspace.shared.icon(for: type)
        }
        return NSWorkspace.shared.icon(forFile: "/")
    }()

    static func localizedSystemFolderName(relativeToHome subPath: String, fallback: String) -> String {
        let fullPath = (NSHomeDirectory() as NSString).appendingPathComponent(subPath)
        let name = FileManager.default.displayName(atPath: fullPath)
        return name.isEmpty ? fallback : name
    }

    static func localizedApplicationsName() -> String {
        let name = FileManager.default.displayName(atPath: "/Applications")
        return name.isEmpty ? "Applications" : name
    }
}

/// 复刻 macOS 原生毛玻璃右键上下文菜单容器，用于演示访达与应用页菜单操作。
@MainActor
private struct WhatsNewContextMenuPanel<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 1.5) {
            content()
        }
        .padding(5)
        .background(.regularMaterial)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.68))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.24), radius: 16, x: 0, y: 8)
        .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)
    }
}

// MARK: - 完全隔离的合成演示沙箱（绝不触碰 UserDefaults.standard 与真实磁盘）

@MainActor
private final class WhatsNewDemoSandbox: ObservableObject {
    static let gib: Int64 = 1_073_741_824
    static let workURL = URL(fileURLWithPath: "/Volumes/WorkSSD")
    static let mediaURL = URL(fileURLWithPath: "/Volumes/MediaSSD")
    static let officeURL = URL(fileURLWithPath: "/Volumes/OfficeSSD")

    let workDrive: RegisteredExternalDrive
    let mediaDrive: RegisteredExternalDrive
    let officeDrive: RegisteredExternalDrive
    let multiDriveOptions: [MigrationTargetDriveOption]
    let crossDriveTargetOptions: [MigrationTargetDriveOption]

    init() {
        let work = RegisteredExternalDrive(
            id: "WORK-UUID-01",
            path: Self.workURL.path,
            displayName: "WorkSSD",
            volumeUUID: "WORK-UUID-01",
            formatHint: "APFS",
            isNetworkShare: false
        )
        let media = RegisteredExternalDrive(
            id: "MEDIA-UUID-02",
            path: Self.mediaURL.path,
            displayName: "MediaSSD",
            volumeUUID: "MEDIA-UUID-02",
            formatHint: "exFAT",
            isNetworkShare: false
        )
        let office = RegisteredExternalDrive(
            id: "OFFICE-UUID-03",
            path: Self.officeURL.path,
            displayName: "OfficeSSD",
            volumeUUID: "OFFICE-UUID-03",
            formatHint: "APFS",
            isNetworkShare: false
        )

        let workOption = MigrationTargetDriveOption(
            drive: work,
            isOnline: true,
            formatLabel: "APFS",
            availableBytes: 1_190 * Self.gib,
            isEncrypted: false,
            isCurrentActive: true
        )
        let mediaOption = MigrationTargetDriveOption(
            drive: media,
            isOnline: true,
            formatLabel: "exFAT",
            availableBytes: 2_150 * Self.gib,
            isEncrypted: false,
            isCurrentActive: false
        )
        let officeOption = MigrationTargetDriveOption(
            drive: office,
            isOnline: true,
            formatLabel: "APFS",
            availableBytes: 640 * Self.gib,
            isEncrypted: false,
            isCurrentActive: false
        )

        self.workDrive = work
        self.mediaDrive = media
        self.officeDrive = office
        self.multiDriveOptions = [workOption, mediaOption]
        self.crossDriveTargetOptions = [mediaOption, officeOption]
    }
}

// MARK: - 舞台 1：访达右键一级菜单，一键迁往外置盘

@MainActor
private struct FinderContextMenuStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sandbox = WhatsNewDemoSandbox()
    @State private var showContextMenu = false
    @State private var highlightMigrateItem = false
    @State private var showDropSheet = false
    @State private var focusZoom: CGFloat = 1.0
    @State private var focusAnchor: UnitPoint = .center
    @State private var pointerTarget = "finder-row-models"
    @State private var tapPulse = false

    private static let tagColors: [Color] = [
        Color(red: 0.99, green: 0.36, blue: 0.33),
        Color(red: 0.99, green: 0.62, blue: 0.18),
        Color(red: 0.98, green: 0.82, blue: 0.22),
        Color(red: 0.30, green: 0.82, blue: 0.37),
        Color(red: 0.22, green: 0.56, blue: 0.99),
        Color(red: 0.72, green: 0.44, blue: 0.93),
        Color(red: 0.60, green: 0.60, blue: 0.63)
    ]

    private var effectiveShowMenu: Bool {
        reduceMotion ? true : showContextMenu
    }

    private var effectiveHighlightMenu: Bool {
        reduceMotion ? true : highlightMigrateItem
    }

    private var effectiveShowSheet: Bool {
        reduceMotion ? false : showDropSheet
    }

    private var moviesFolderTitle: String {
        WhatsNewSystemIcons.localizedSystemFolderName(relativeToHome: "Movies", fallback: "Movies")
    }

    var body: some View {
        ZStack {
            WhatsNewRealCardStage(
                virtualWidth: 620,
                fixedVirtualHeight: 266,
                focusZoom: reduceMotion ? 1.0 : focusZoom,
                focusAnchor: focusAnchor
            ) {
                ZStack(alignment: .topLeading) {
                    finderWindowMock

                    if effectiveShowMenu {
                        WhatsNewContextMenuPanel {
                            finderMenuRow(symbol: "arrow.up.forward.square", title: "打开".localized)
                            finderMenuRow(symbol: "trash", title: "移到废纸篓".localized)
                            Divider().padding(.vertical, 2.5)
                            finderMenuRow(symbol: "doc.on.doc", title: "复制".localized)
                            Divider().padding(.vertical, 2.5)
                            HStack(spacing: 8) {
                                ForEach(Array(Self.tagColors.enumerated()), id: \.offset) { _, dotColor in
                                    Circle()
                                        .fill(dotColor)
                                        .frame(width: 10, height: 10)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            Divider().padding(.vertical, 2.5)
                            HStack(spacing: 7) {
                                AppPortsBrandIconView()
                                    .frame(width: 15, height: 15)
                                Text("使用 AppPorts 迁往外置盘…".localized)
                                    .font(.system(size: 12, weight: effectiveHighlightMenu ? .semibold : .medium))
                                    .foregroundStyle(effectiveHighlightMenu ? Color.white : Color.primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    .fill(effectiveHighlightMenu ? Color.accentColor : Color.clear)
                            )
                            .demoPointerTarget("finder-menu-migrate")
                        }
                        .frame(width: 248)
                        .offset(x: 298, y: 74)
                        .transition(.scale(scale: 0.94, anchor: .topLeading).combined(with: .opacity))
                    }
                }
                .padding(14)
            }
            .scaleEffect(effectiveShowSheet ? 0.94 : 1.0)
            .opacity(effectiveShowSheet ? 0.24 : 1.0)

            if effectiveShowSheet {
                WhatsNewModalBackdropCard {
                    OverviewDropFolderConfirmationSheet(
                        folders: [URL(fileURLWithPath: NSHomeDirectory() + "/Movies/Models")],
                        rejectedNotice: nil,
                        activeDriveURL: WhatsNewDemoSandbox.workURL,
                        preloadedOptions: sandbox.multiDriveOptions,
                        onCancel: {},
                        onConfirm: { _, _ in }
                    )
                }
                .transition(.scale(scale: 0.93).combined(with: .opacity))
            }
        }
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.44, y: size.height * 0.48) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                tapPulse = false
                withAnimation(WhatsNewStageMotion.focus) {
                    showContextMenu = false
                    highlightMigrateItem = false
                    showDropSheet = false
                    focusZoom = 1.0
                    focusAnchor = .center
                    pointerTarget = "finder-row-models"
                }
                try? await Task.sleep(nanoseconds: 720_000_000)
                guard !Task.isCancelled else { break }

                // 右键选中目录并弹出带 AppPorts 图标的一级菜单
                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.22)) {
                    showContextMenu = true
                }
                try? await Task.sleep(nanoseconds: 420_000_000)
                guard !Task.isCancelled else { break }

                // 光标滑向一级菜单项并轻微聚焦放大
                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "finder-menu-migrate"
                    highlightMigrateItem = true
                    focusZoom = 1.15
                    focusAnchor = .bottomTrailing
                }
                try? await Task.sleep(nanoseconds: 580_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                // 无缝切入真实总览迁移确认弹窗
                withAnimation(WhatsNewStageMotion.focus) {
                    focusZoom = 1.0
                    focusAnchor = .center
                    showDropSheet = true
                    pointerTarget = "idle"
                }
                try? await Task.sleep(nanoseconds: 1_550_000_000)
            }
        }
    }

    private var finderWindowMock: some View {
        HStack(spacing: 0) {
            // 左侧真实访达半透明侧边栏
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 10.5, height: 10.5)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 10.5, height: 10.5)
                    Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 10.5, height: 10.5)
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)
                .padding(.bottom, 6)

                VStack(alignment: .leading, spacing: 2) {
                    finderSidebarItem(
                        symbol: "app.badge",
                        tint: .accentColor,
                        title: WhatsNewSystemIcons.localizedApplicationsName(),
                        selected: false
                    )
                    finderSidebarItem(
                        symbol: "menubar.dock.rectangle",
                        tint: .accentColor,
                        title: WhatsNewSystemIcons.localizedSystemFolderName(relativeToHome: "Desktop", fallback: "Desktop"),
                        selected: false
                    )
                    finderSidebarItem(
                        symbol: "doc",
                        tint: .accentColor,
                        title: WhatsNewSystemIcons.localizedSystemFolderName(relativeToHome: "Documents", fallback: "Documents"),
                        selected: false
                    )
                    finderSidebarItem(
                        symbol: "arrow.down.circle",
                        tint: .accentColor,
                        title: WhatsNewSystemIcons.localizedSystemFolderName(relativeToHome: "Downloads", fallback: "Downloads"),
                        selected: false
                    )
                    finderSidebarItem(
                        symbol: "film",
                        tint: .accentColor,
                        title: moviesFolderTitle,
                        selected: true
                    )
                }

                Divider()
                    .padding(.vertical, 3)

                VStack(alignment: .leading, spacing: 2) {
                    finderSidebarItem(symbol: "internaldrive", tint: .secondary, title: "Macintosh HD", selected: false)
                    finderSidebarItem(symbol: "externaldrive.fill", tint: .orange, title: "WorkSSD", selected: false)
                }

                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 132)
            .background(Color.primary.opacity(0.045))

            Divider()

            // 右侧访达列表主视图 + 底部路径栏
            VStack(alignment: .leading, spacing: 0) {
                // 顶部工具栏
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.quaternary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05), in: Capsule())

                    Text(verbatim: moviesFolderTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 0)

                    HStack(spacing: 8) {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary)
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05), in: Capsule())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.02))

                Divider()

                // 列表列头
                HStack(spacing: 8) {
                    Text("名称".localized)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text("大小".localized)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4.5)

                Divider()

                // 真实系统蓝文件夹图标列表行
                VStack(spacing: 1) {
                    finderRow(name: "Clips", size: "18.2 GB", selected: false, striped: false)
                    finderRow(name: "Models", size: "38.4 GB", selected: true, striped: false)
                        .demoPointerTarget("finder-row-models")
                    finderRow(name: "Exports", size: "12.1 GB", selected: false, striped: false)
                    finderRow(name: "Renders", size: "9.6 GB", selected: false, striped: true)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)

                Spacer(minLength: 0)

                Divider()

                // 真实访达底部路径栏
                HStack(spacing: 5) {
                    Image(nsImage: WhatsNewSystemIcons.hardDisk)
                        .resizable()
                        .frame(width: 12, height: 12)
                    Text(verbatim: "Macintosh HD")
                    Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.tertiary)
                    Image(nsImage: WhatsNewSystemIcons.folder)
                        .resizable()
                        .frame(width: 12, height: 12)
                    Text(verbatim: moviesFolderTitle)
                    Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.tertiary)
                    Image(nsImage: WhatsNewSystemIcons.folder)
                        .resizable()
                        .frame(width: 12, height: 12)
                    Text(verbatim: "Models")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5.5)
                .background(Color.primary.opacity(0.02))
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 5)
    }

    private func finderSidebarItem(symbol: String, tint: Color, title: String, selected: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 15)
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: selected ? .medium : .regular))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? Color.primary.opacity(0.10) : Color.clear)
        )
    }

    private func finderRow(name: String, size: String, selected: Bool, striped: Bool) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: WhatsNewSystemIcons.folder)
                .resizable()
                .frame(width: 18, height: 18)
            Text(verbatim: name)
                .font(.system(size: 12, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? Color.white : Color.primary)
            Spacer(minLength: 8)
            Text(verbatim: size)
                .font(.system(size: 11.5))
                .foregroundStyle(selected ? Color.white.opacity(0.86) : Color.secondary)
                .monospacedDigit()
                .frame(width: 68, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? Color.accentColor : (striped ? Color.primary.opacity(0.03) : Color.clear))
        )
    }

    private func finderMenuRow(symbol: String, title: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 15)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 舞台 2：应用彻底卸载与本机残留联动清理

@MainActor
private struct FullAppDisposalStage: View {
    private enum Phase {
        case contextMenu
        case reviewSheet
        case executing
        case completed
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Phase = .contextMenu
    @State private var highlightDeleteMenu = false
    @State private var progressFraction: Double = 0.0
    @State private var focusZoom: CGFloat = 1.0
    @State private var focusAnchor: UnitPoint = .center
    @State private var pointerTarget = "disposal-menu-delete"
    @State private var tapPulse = false

    private var effectivePhase: Phase {
        reduceMotion ? .reviewSheet : phase
    }

    var body: some View {
        ZStack {
            WhatsNewRealCardStage(
                virtualWidth: 580,
                fixedVirtualHeight: 264,
                focusZoom: reduceMotion ? 1.0 : focusZoom,
                focusAnchor: focusAnchor
            ) {
                appRowBackdrop
                    .padding(16)
            }
            .scaleEffect(effectivePhase == .contextMenu ? 1.0 : 0.94)
            .opacity(effectivePhase == .contextMenu ? 1.0 : 0.22)

            if effectivePhase != .contextMenu {
                WhatsNewModalBackdropCard {
                    disposalSheetCard
                }
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.56, y: size.height * 0.56) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                tapPulse = false
                progressFraction = 0.0
                highlightDeleteMenu = false
                withAnimation(WhatsNewStageMotion.focus) {
                    phase = .contextMenu
                    focusZoom = 1.0
                    focusAnchor = .center
                    pointerTarget = "disposal-menu-delete"
                }
                try? await Task.sleep(nanoseconds: 520_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    highlightDeleteMenu = true
                    focusZoom = 1.12
                    focusAnchor = .trailing
                }
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                // 打开全范围删除确认卡片（缓存默认勾选，同名独立 CLI 默认不勾选可见）
                withAnimation(WhatsNewStageMotion.focus) {
                    focusZoom = 1.0
                    focusAnchor = .center
                    phase = .reviewSheet
                    pointerTarget = "idle"
                }
                try? await Task.sleep(nanoseconds: 820_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "disposal-confirm-btn"
                }
                try? await Task.sleep(nanoseconds: 520_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                // 两阶段进度执行
                withAnimation(.easeInOut(duration: 0.24)) {
                    phase = .executing
                    pointerTarget = "idle"
                }
                withAnimation(.easeInOut(duration: 0.85)) {
                    progressFraction = 1.0
                }
                try? await Task.sleep(nanoseconds: 920_000_000)
                guard !Task.isCancelled else { break }

                // 手动关闭的完成结果态
                withAnimation(.easeInOut(duration: 0.25)) {
                    phase = .completed
                }
                try? await Task.sleep(nanoseconds: 1_550_000_000)
            }
        }
    }

    private var appRowBackdrop: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: WhatsNewSystemIcons.appBundle)
                        .resizable()
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "OpenCode.app")
                            .font(.system(size: 13, weight: .semibold))
                        Text(verbatim: "/Volumes/WorkSSD/AppPorts/OpenCode.app")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text("已链接".localized)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Color.green.opacity(0.12), in: Capsule())
                    Text(verbatim: "1.42 GB")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.accentColor.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
            )

            WhatsNewContextMenuPanel {
                Text("在 Finder 中显示".localized)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                Text("查看此应用数据…".localized)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                Divider().padding(.vertical, 2)
                Text("删除应用及入口…".localized)
                    .font(.system(size: 12, weight: highlightDeleteMenu ? .semibold : .medium))
                    .foregroundStyle(highlightDeleteMenu ? Color.white : Color.red)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(highlightDeleteMenu ? Color.red : Color.clear)
                    )
                    .demoPointerTarget("disposal-menu-delete")
            }
            .frame(width: 210)
            .offset(x: 278, y: 54)
        }
    }

    private var disposalSheetCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        (effectivePhase == .completed ? Color.green : BoundaryConsensusStyle.mutedSlateBlue)
                            .opacity(0.14)
                    )
                    .frame(width: 34, height: 34)
                    .overlay {
                        Image(systemName: effectivePhase == .completed ? "checkmark.circle.fill" : "trash")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(effectivePhase == .completed ? Color.green : BoundaryConsensusStyle.mutedSlateBlue)
                    }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(sheetHeaderTitle)
                            .font(.system(size: 14, weight: .semibold))
                        if effectivePhase == .reviewSheet {
                            Text("已链接".localized)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.green.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(verbatim: "/Volumes/WorkSSD/AppPorts/OpenCode.app")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            Divider()

            if effectivePhase == .reviewSheet {
                VStack(alignment: .leading, spacing: 8) {
                    Text("缓存与自有数据（默认勾选）".localized)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    remnantRow(checked: true, path: "~/Library/Caches/ai.opencode.desktop", note: nil, size: "380 MB")
                    remnantRow(checked: true, path: "~/Library/Application Support/ai.opencode", note: nil, size: "124 MB")

                    Text("个人数据与工具目录（默认保留，按需勾选）".localized)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)

                    remnantRow(
                        checked: false,
                        path: "~/.opencode",
                        note: "可能与同名终端 CLI 共用，按需手动勾选".localized,
                        size: "42 MB"
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if effectivePhase == .executing {
                        ProgressView(value: progressFraction, total: 1.0)
                            .progressViewStyle(.linear)
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.green)
                            Text(String(format: "已将 %lld 项移入废纸篓（约 %@）".localized, Int64(4), "1.92 GB"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    VStack(spacing: 6) {
                        executionProgressRow(title: "OpenCode.app", size: "1.42 GB", done: effectivePhase == .completed || progressFraction > 0.35)
                        executionProgressRow(title: "~/Library/Caches/ai.opencode.desktop", size: "380 MB", done: effectivePhase == .completed || progressFraction > 0.65)
                        executionProgressRow(title: "~/Library/Application Support/ai.opencode", size: "124 MB", done: effectivePhase == .completed || progressFraction > 0.90)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            Divider()

            HStack {
                Spacer(minLength: 0)
                if effectivePhase == .reviewSheet {
                    Text(String(format: "移入废纸篓（共 %lld 项，约 %@）".localized, Int64(4), "1.92 GB"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .demoPointerTarget("disposal-confirm-btn")
                } else if effectivePhase == .completed {
                    Text("完成".localized)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5.5)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else {
                    Text("正在删除应用及入口…".localized)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
        .frame(width: 496)
    }

    private var sheetHeaderTitle: String {
        switch effectivePhase {
        case .contextMenu, .reviewSheet:
            return "删除应用及入口".localized
        case .executing:
            return "正在删除应用及入口…".localized
        case .completed:
            return "已移入废纸篓".localized
        }
    }

    private func remnantRow(checked: Bool, path: String, note: String?, size: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: 13))
                .foregroundStyle(checked ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(verbatim: path)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let note {
                    Text(note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(verbatim: size)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func executionProgressRow(title: String, size: String, done: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 12.5))
                .foregroundStyle(done ? Color.green : Color.secondary)
            Text(verbatim: title)
                .font(.system(size: 11.5))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: size)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

// MARK: - 舞台 3：多块外置盘间跨盘直迁（Beta）

@MainActor
private struct CrossDriveTransferStage: View {
    private enum Phase {
        case contextMenu
        case targetPicker
        case relocated
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sandbox = WhatsNewDemoSandbox()
    @State private var phase: Phase = .contextMenu
    @State private var highlightMenu = false
    @State private var pickerChoiceID: String?
    @State private var focusZoom: CGFloat = 1.0
    @State private var focusAnchor: UnitPoint = .center
    @State private var pointerTarget = "cross-drive-menu-btn"
    @State private var tapPulse = false

    private var effectivePhase: Phase {
        reduceMotion ? .targetPicker : phase
    }

    private var effectivePickerChoiceID: String {
        reduceMotion ? sandbox.mediaDrive.id : (pickerChoiceID ?? sandbox.officeDrive.id)
    }

    var body: some View {
        ZStack {
            WhatsNewRealCardStage(
                virtualWidth: 580,
                fixedVirtualHeight: 264,
                focusZoom: reduceMotion ? 1.0 : focusZoom,
                focusAnchor: focusAnchor
            ) {
                sourceItemBackdrop
                    .padding(16)
            }
            .scaleEffect(effectivePhase == .contextMenu ? 1.0 : 0.94)
            .opacity(effectivePhase == .contextMenu ? 1.0 : 0.22)

            if effectivePhase == .targetPicker {
                WhatsNewModalBackdropCard {
                    MigrationTargetDrivePickerSheet(
                        title: "迁往另一块外置盘…".localized,
                        badge: "BETA",
                        subtitle: "Final Cut Pro.app · WorkSSD\n"
                            + "直接复制到新盘。校验并切换入口后，清理旧盘副本。".localized,
                        activeDriveURL: nil,
                        requireNonEncryptedForVolume: false,
                        confirmTitle: "迁移".localized,
                        preloadedOptions: sandbox.crossDriveTargetOptions,
                        forcedSelectedDriveID: effectivePickerChoiceID,
                        onCancel: {},
                        onConfirm: { _ in }
                    )
                }
                .transition(.scale(scale: 0.93).combined(with: .opacity))
            } else if effectivePhase == .relocated {
                WhatsNewModalBackdropCard {
                    relocatedSummaryCard
                }
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.54, y: size.height * 0.52) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                tapPulse = false
                highlightMenu = false
                pickerChoiceID = sandbox.officeDrive.id
                withAnimation(WhatsNewStageMotion.focus) {
                    phase = .contextMenu
                    focusZoom = 1.0
                    focusAnchor = .center
                    pointerTarget = "cross-drive-menu-btn"
                }
                try? await Task.sleep(nanoseconds: 520_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    highlightMenu = true
                    focusZoom = 1.12
                    focusAnchor = .trailing
                }
                try? await Task.sleep(nanoseconds: 460_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                // 打开真实跨盘目标选择弹窗（含 BETA 徽章）
                withAnimation(WhatsNewStageMotion.focus) {
                    focusZoom = 1.0
                    focusAnchor = .center
                    phase = .targetPicker
                    pointerTarget = "picker-drive-MediaSSD"
                }
                try? await Task.sleep(nanoseconds: 560_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.22)) {
                    pickerChoiceID = sandbox.mediaDrive.id
                }
                try? await Task.sleep(nanoseconds: 340_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "picker-confirm-btn"
                }
                try? await Task.sleep(nanoseconds: 480_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                // 展示盘 A → 盘 B 直迁切换完成状态
                withAnimation(WhatsNewStageMotion.focus) {
                    phase = .relocated
                    pointerTarget = "idle"
                }
                try? await Task.sleep(nanoseconds: 1_550_000_000)
            }
        }
    }

    private var sourceItemBackdrop: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: WhatsNewSystemIcons.appBundle)
                        .resizable()
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Final Cut Pro.app")
                            .font(.system(size: 13, weight: .semibold))
                        Text(verbatim: "WorkSSD · APFS")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text("已链接".localized)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Color.green.opacity(0.12), in: Capsule())
                    Text(verbatim: "6.8 GB")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
            )

            WhatsNewContextMenuPanel {
                Text("打开应用".localized)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                Text("迁往另一块外置盘…".localized + " (Beta)")
                    .font(.system(size: 12, weight: highlightMenu ? .semibold : .medium))
                    .foregroundStyle(highlightMenu ? Color.white : Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(highlightMenu ? Color.accentColor : Color.clear)
                    )
                    .demoPointerTarget("cross-drive-menu-btn")
                Divider().padding(.vertical, 2)
                Text("在 Finder 中显示".localized)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .frame(width: 244)
            .offset(x: 244, y: 54)
        }
    }

    private var relocatedSummaryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.green)
                Text(verbatim: "Final Cut Pro.app")
                    .font(.system(size: 14.5, weight: .semibold))
                AppInlineBadge(text: "BETA")
                Spacer(minLength: 0)
                Text("已链接".localized)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Color.green.opacity(0.12), in: Capsule())
            }

            HStack(spacing: 12) {
                driveChip(name: "WorkSSD", format: "APFS", active: false)
                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                driveChip(name: "MediaSSD", format: "exFAT", active: true)
            }

            Text("直接复制到新盘。校验并切换入口后，清理旧盘副本。".localized)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(width: 440)
    }

    private func driveChip(name: String, format: String, active: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "externaldrive.fill")
                .font(.system(size: 13))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                Text(verbatim: format)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(active ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(active ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

// MARK: - 舞台 4：总览「废弃外置缓存」识别与一键清理

@MainActor
private struct DetachedCacheCleanupStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isCleaned = false
    @State private var focusZoom: CGFloat = 1.0
    @State private var focusAnchor: UnitPoint = .center
    @State private var pointerTarget = "idle"
    @State private var tapPulse = false

    private var effectiveCleaned: Bool {
        reduceMotion ? false : isCleaned
    }

    var body: some View {
        WhatsNewRealCardStage(
            virtualWidth: 590,
            focusZoom: reduceMotion ? 1.0 : focusZoom,
            focusAnchor: focusAnchor
        ) {
            AppSettingsGroup(title: "废弃外置缓存".localized) {
                HStack(spacing: 10) {
                    if !effectiveCleaned {
                        Text(verbatim: "3 · 2.48 GB")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()

                        Text("移到废纸篓".localized)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .demoPointerTarget("detached-trash-btn")
                    }
                }
            } content: {
                VStack(alignment: .leading, spacing: 0) {
                    if !effectiveCleaned {
                        Text("本地入口已被清理或重建，可安全移到废纸篓释放空间。".localized)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                            .padding(.vertical, 9)

                        Divider()
                        detachedCacheRow(
                            name: "com.microsoft.VSCode",
                            typeTitle: DataDirType.caches.localizedTitle,
                            drive: "WorkSSD",
                            size: "1.32 GB"
                        )
                        Divider()
                        detachedCacheRow(
                            name: "com.google.Chrome",
                            typeTitle: DataDirType.caches.localizedTitle,
                            drive: "WorkSSD",
                            size: "860 MB"
                        )
                        Divider()
                        detachedCacheRow(
                            name: "com.tencent.xinWeChat",
                            typeTitle: DataDirType.logs.localizedTitle,
                            drive: "WorkSSD",
                            size: "300 MB"
                        )
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.green)
                            Text(String(format: "已将 %lld 项移入废纸篓（约 %@）".localized, Int64(3), "2.48 GB"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                        .padding(.vertical, 14)
                    }
                }
            }
            .padding(16)
        }
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.36, y: size.height * 0.56) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                tapPulse = false
                withAnimation(WhatsNewStageMotion.focus) {
                    isCleaned = false
                    focusZoom = 1.0
                    focusAnchor = .center
                    pointerTarget = "idle"
                }
                try? await Task.sleep(nanoseconds: 850_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "detached-trash-btn"
                    focusZoom = 1.15
                    focusAnchor = .topTrailing
                }
                try? await Task.sleep(nanoseconds: 580_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.focus) {
                    isCleaned = true
                    focusZoom = 1.0
                    focusAnchor = .center
                    pointerTarget = "idle"
                }
                try? await Task.sleep(nanoseconds: 1_650_000_000)
            }
        }
    }

    private func detachedCacheRow(name: String, typeTitle: String, drive: String, size: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "checkmark.square.fill")
                .font(.system(size: 13.5))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    Text(typeTitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Text(verbatim: drive)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Text(verbatim: size)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 8)
    }
}

// MARK: - 静音循环视频宿主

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
