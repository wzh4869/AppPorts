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
        case overviewDashboard
        case multiDriveSwitching
        case overviewDragDrop
        case dualEngineSparseBundle
        case plugUnplugLifecycle
    }

    /// 可选的当页实时设置控件，让用户在浏览新功能的同时直接完成开关或偏好选择。
    enum Control: Equatable {
        case none
        case defaultLaunchPagePicker
        case remountNotificationToggle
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
/// 1. 递增 `revision`（例如 `2` → `3`），更新 `version` 与 `pages`；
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
            revision: 2,
            version: "2.7.0",
            pages: [
                WhatsNewPage(
                    id: "overview-dashboard",
                    title: "全新「总览」看板，一目了然掌控外置存储".localized,
                    detail: "外置盘状态、分段空间分布、按需测速、已迁移内容与待处理事项汇于一屏，并已设为默认首页。你也可以在下方随时更改启动默认页：".localized,
                    stage: .liveDemo(.overviewDashboard),
                    control: .defaultLaunchPagePicker
                ),
                WhatsNewPage(
                    id: "multi-drive-switching",
                    title: "多块外置盘并排切换，迁出按盘确认".localized,
                    detail: "现在可在总览与侧边栏直接添加并切换多块外置盘，总览、应用迁移、应用数据与自定义目录四页同步联动；多盘同时在线迁出时会自动弹出目标盘选择，单盘使用保持零打扰。".localized,
                    stage: .liveDemo(.multiDriveSwitching),
                    control: .none
                ),
                WhatsNewPage(
                    id: "overview-drag-drop",
                    title: "拖进总览，一步迁出应用与文件夹".localized,
                    detail: "在访达看到想迁出的应用或用户目录文件夹，直接拖入「总览」窗口即可一步发起迁移，完整沿用既有安全校验、进程占用检测与回滚保护。".localized,
                    stage: .liveDemo(.overviewDragDrop),
                    control: .none
                ),
                WhatsNewPage(
                    id: "dual-engine-sparsebundle",
                    title: "非 APFS 盘与 NAS 免格盘自动迁移".localized,
                    detail: "无需手动格盘或配策略：APFS 盘继续直建 APFS 卷，exFAT、HFS+、NTFS 与 SMB 网络共享自动采用 64 MiB 稀疏磁盘映像免格盘挂载，支持单应用按需加密、空闲自动扩容及总览手动回收空间。".localized,
                    stage: .liveDemo(.dualEngineSparseBundle),
                    control: .none
                ),
                WhatsNewPage(
                    id: "plug-unplug-lifecycle",
                    title: "安全拔盘与插盘自动接回通知".localized,
                    detail: "总览实时感知占用外置盘的应用与后台进程，点击「安全拔盘」可先优雅退出再卸载弹出；重新插盘自动接回数据卷与稀疏映像，并通过系统通知告知进度（未开主程序时后台代理也能提醒）。你可以在下方决定是否开启：".localized,
                    stage: .liveDemo(.plugUnplugLifecycle),
                    control: .remountNotificationToggle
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
        dragFolderName: String? = nil,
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
                        DemoPointerView(isTapping: isTapping, dragFolderName: dragFolderName)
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

/// 轻量矢量演示光标，配合点击波纹与可选拖放文件夹徽标指示「在哪点、怎么拖」。
private struct DemoPointerView: View {
    let isTapping: Bool
    var dragFolderName: String? = nil

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let dragFolderName {
                HStack(spacing: 5) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.accentColor)
                    Text(verbatim: dragFolderName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.18), radius: 8, x: 0, y: 4)
                .offset(x: 12, y: 12)
            }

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
        case .defaultLaunchPagePicker, .remountNotificationToggle:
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
            case .overviewDashboard:
                OverviewDashboardStage()
            case .multiDriveSwitching:
                MultiDriveSwitchingStage()
            case .overviewDragDrop:
                OverviewDragDropStage()
            case .dualEngineSparseBundle:
                DualEngineSparseBundleStage()
            case .plugUnplugLifecycle:
                PlugUnplugLifecycleStage()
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
        case .defaultLaunchPagePicker:
            WhatsNewLaunchPagePickerCard()
        case .remountNotificationToggle:
            WhatsNewRemountNotificationToggleCard()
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

// MARK: - 当页实时设置控件：启动时默认页面

@MainActor
private struct WhatsNewLaunchPagePickerCard: View {
    @AppStorage(MigrationPreferences.defaultLaunchPageKey)
    private var defaultLaunchPageRaw = MigrationPreferences.LaunchPagePreference.overview.rawValue

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("启动时默认页面".localized)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)

                Text("每次打开 AppPorts 时自动进入的页面".localized)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Picker(
                "启动时默认页面".localized,
                selection: Binding(
                    get: { MigrationPreferences.LaunchPagePreference(rawValue: defaultLaunchPageRaw) ?? .overview },
                    set: { defaultLaunchPageRaw = $0.rawValue }
                )
            ) {
                ForEach(MigrationPreferences.LaunchPagePreference.allCases) { page in
                    Text(page.localizedTitle).tag(page)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 168)
        }
        .editorialCardStyle(padding: 14)
    }
}

// MARK: - 当页实时设置控件：数据卷接回系统通知

@MainActor
private struct WhatsNewRemountNotificationToggleCard: View {
    @AppStorage(RemountNotificationService.enabledDefaultsKey) private var remountNotificationsEnabled = true
    @ObservedObject private var notifications = MigrationNotificationService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("数据卷接回系统通知".localized)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Text("插入外置盘开始接回 APFS 数据卷、稀疏映像或应用库映像，以及接回完成或遇到问题时，通过 macOS 系统通知提醒你（未打开主程序时也可由后台代理发送）。".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle("数据卷接回系统通知".localized, isOn: $remountNotificationsEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .fixedSize()
            }

            if remountNotificationsEnabled, notifications.authorizationStatus == .denied {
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
        .onChange(of: remountNotificationsEnabled) { enabled in
            guard enabled else { return }
            Task { _ = await notifications.requestAuthorizationIfNeeded() }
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

/// 为叠加在真实总览切片上的真实 macOS 弹窗提供按舞台高度自动等比缩放的容器，确保完整展示零裁切。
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

// MARK: - 完全隔离的合成演示沙箱（绝不触碰 UserDefaults.standard 与真实磁盘）

@MainActor
private final class WhatsNewDemoSandbox: ObservableObject {
    let suiteName: String
    let defaults: UserDefaults
    let storeDirectory: URL
    let registry: ExternalDriveRegistry
    let ejection: DiskEjectionController
    let model: OverviewDashboardModel

    static let gib: Int64 = 1_073_741_824
    static let workURL = URL(fileURLWithPath: "/Volumes/WorkSSD")
    static let mediaURL = URL(fileURLWithPath: "/Volumes/MediaSSD")
    static let officeURL = URL(fileURLWithPath: "/Volumes/OfficeSSD")
    static let nasURL = URL(fileURLWithPath: "/Volumes/HomeNAS")

    let workDrive: RegisteredExternalDrive
    let mediaDrive: RegisteredExternalDrive
    let officeDrive: RegisteredExternalDrive
    let nasDrive: RegisteredExternalDrive
    let liveStatuses: [String: ExternalDriveLiveStatus]
    let multiDriveOptions: [MigrationTargetDriveOption]

    init(multiDrive: Bool = false, includeNAS: Bool = false) {
        let id = UUID().uuidString
        let suite = "com.shimoko.AppPorts.WhatsNewDemo.\(id)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhatsNewDemo-\(id)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let store = ContainerMountStore(fileURL: tempDir.appendingPathComponent("mounts.plist"))
        let ejectionService = DiskEjectionService(store: store)
        let ejection = DiskEjectionController(
            service: ejectionService,
            operationState: AppOperationState(notificationCenter: NotificationCenter())
        )
        let registry = ExternalDriveRegistry(defaults: defaults)
        let model = OverviewDashboardModel(
            store: store,
            defaults: defaults,
            isMountPoint: { _ in true },
            agentReadyProvider: { true },
            remountActiveProvider: { false }
        )

        let work = registry.register(
            url: Self.workURL,
            displayName: "WorkSSD",
            volumeUUID: "WORK-UUID-01",
            formatHint: "APFS",
            probeVolume: false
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
        let nas = RegisteredExternalDrive(
            id: "NAS-UUID-04",
            path: Self.nasURL.path,
            displayName: "HomeNAS",
            volumeUUID: "NAS-UUID-04",
            formatHint: "SMB",
            isNetworkShare: true
        )

        if multiDrive {
            _ = registry.register(
                url: Self.mediaURL,
                displayName: "MediaSSD",
                volumeUUID: "MEDIA-UUID-02",
                formatHint: "exFAT",
                probeVolume: false
            )
            if includeNAS {
                _ = registry.register(
                    url: Self.nasURL,
                    displayName: "HomeNAS",
                    volumeUUID: "NAS-UUID-04",
                    formatHint: "SMB",
                    isNetworkShare: true,
                    probeVolume: false
                )
            } else {
                _ = registry.register(
                    url: Self.officeURL,
                    displayName: "OfficeSSD",
                    volumeUUID: "OFFICE-UUID-03",
                    formatHint: "APFS",
                    probeVolume: false
                )
            }
        }

        let statuses: [String: ExternalDriveLiveStatus] = [
            work.id: ExternalDriveLiveStatus(
                drive: work,
                isOnline: true,
                formatLabel: "APFS",
                availableBytes: 1_190 * Self.gib,
                totalBytes: 2_000 * Self.gib,
                isEncrypted: false
            ),
            media.id: ExternalDriveLiveStatus(
                drive: media,
                isOnline: true,
                formatLabel: "exFAT",
                availableBytes: 2_150 * Self.gib,
                totalBytes: 4_000 * Self.gib,
                isEncrypted: false
            ),
            office.id: ExternalDriveLiveStatus(
                drive: office,
                isOnline: false,
                formatLabel: "APFS",
                availableBytes: nil,
                totalBytes: nil,
                isEncrypted: false
            ),
            nas.id: ExternalDriveLiveStatus(
                drive: nas,
                isOnline: true,
                formatLabel: "SMB",
                availableBytes: 3_400 * Self.gib,
                totalBytes: 8_000 * Self.gib,
                isEncrypted: false
            )
        ]

        let options: [MigrationTargetDriveOption] = [
            MigrationTargetDriveOption(
                drive: work,
                isOnline: true,
                formatLabel: "APFS",
                availableBytes: 1_190 * Self.gib,
                isEncrypted: false,
                isCurrentActive: true
            ),
            MigrationTargetDriveOption(
                drive: media,
                isOnline: true,
                formatLabel: "exFAT",
                availableBytes: 2_150 * Self.gib,
                isEncrypted: false,
                isCurrentActive: false
            ),
            MigrationTargetDriveOption(
                drive: office,
                isOnline: false,
                formatLabel: "APFS",
                availableBytes: nil,
                isEncrypted: false,
                isCurrentActive: false
            )
        ]

        self.suiteName = suite
        self.defaults = defaults
        self.storeDirectory = tempDir
        self.registry = registry
        self.ejection = ejection
        self.model = model
        self.workDrive = work
        self.mediaDrive = media
        self.officeDrive = office
        self.nasDrive = nas
        self.liveStatuses = statuses
        self.multiDriveOptions = options
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: storeDirectory)
    }

    func applyWorkAPFSSnapshot(
        isBenchmarking: Bool = false,
        benchmarkResult: ExternalDriveSpeedBenchmark.Result? = nil,
        activeApps: [OverviewDashboardModel.ActiveExternalApp] = [],
        reconnectProgress: OverviewDashboardModel.ReconnectProgress? = nil,
        reconnectNotice: OverviewDashboardModel.ReconnectNotice? = nil,
        otherDrivesAssetCount: Int = 0,
        otherDriveAttentionIDs: Set<String> = [],
        apfsCategoryOnly: Bool = false
    ) {
        let space = StorageSpaceSnapshot(total: 2_000 * Self.gib, available: 1_190 * Self.gib)
        let localSpace = StorageSpaceSnapshot(total: 512 * Self.gib, available: 148 * Self.gib)
        let drive = OverviewDashboardModel.DriveSnapshot(
            displayPath: Self.workURL.path,
            formatBadge: "APFS",
            isOnline: true,
            statusText: reconnectProgress != nil ? "已连接 · 正在接回数据卷".localized : "正常在线".localized,
            fileSystem: .apfs,
            space: space,
            localSpace: localSpace,
            legacyImageRecord: nil,
            isNetworkShare: false
        )
        let breakdown = OverviewDashboardModel.makeStorageBreakdown(
            space: space,
            appMigrationBytes: 96 * Self.gib,
            apfsVolumeDataBytes: 142 * Self.gib,
            sparseImageDataBytes: 0,
            symlinkDataBytes: 24 * Self.gib,
            appCount: 14
        )
        let apfsCategory = OverviewDashboardModel.CategorySummary(
            kind: .apfsVolumes,
            title: "直连数据卷".localized,
            badge: "物理 APFS".localized,
            detail: String(format: "%@ 等 · 性能无损".localized, "Xcode"),
            count: 6,
            countText: String(format: "%d 项".localized, 6),
            sizeText: "142.0 GB",
            compactTarget: nil,
            revealURL: nil,
            items: []
        )
        let categories: [OverviewDashboardModel.CategorySummary] = apfsCategoryOnly ? [apfsCategory] : [
            OverviewDashboardModel.CategorySummary(
                kind: .apps,
                title: "外置应用".localized,
                badge: nil,
                detail: "已从本机迁往外置存储，桌面启动无感".localized,
                count: 14,
                countText: String(format: "%d 个".localized, 14),
                sizeText: "96.4 GB",
                compactTarget: nil,
                revealURL: Self.workURL,
                items: []
            ),
            apfsCategory
        ]

        let benchmarks: [String: ExternalDriveSpeedBenchmark.Result] = benchmarkResult.map {
            [Self.workURL.standardizedFileURL.path: $0]
        } ?? [:]

        model.applySyntheticSnapshot(
            drive: drive,
            categories: categories,
            totalAppsCount: 14,
            totalDataItemsCount: 8,
            attentionItems: [],
            activeExternalApps: activeApps,
            storageBreakdown: breakdown,
            otherDrivesAssetCount: otherDrivesAssetCount,
            otherDriveAttentionIDs: otherDriveAttentionIDs,
            driveStatusesByID: liveStatuses,
            isBenchmarking: isBenchmarking,
            benchmarkResultsByTarget: benchmarks,
            reconnectProgress: reconnectProgress,
            reconnectNotice: reconnectNotice
        )
    }

    func applySparseDriveSnapshot(isNetworkShare: Bool, sparseCategoryOnly: Bool = false) {
        let driveURL = isNetworkShare ? Self.nasURL : Self.mediaURL
        let space = StorageSpaceSnapshot(total: 4_000 * Self.gib, available: 2_150 * Self.gib)
        let localSpace = StorageSpaceSnapshot(total: 512 * Self.gib, available: 148 * Self.gib)
        let drive = OverviewDashboardModel.DriveSnapshot(
            displayPath: driveURL.path,
            formatBadge: isNetworkShare ? "SMB" : "exFAT",
            isOnline: true,
            statusText: "正常在线".localized,
            fileSystem: isNetworkShare ? .network("SMB") : .exFAT,
            space: space,
            localSpace: localSpace,
            legacyImageRecord: nil,
            isNetworkShare: isNetworkShare
        )
        let breakdown = OverviewDashboardModel.makeStorageBreakdown(
            space: space,
            appMigrationBytes: 128 * Self.gib,
            apfsVolumeDataBytes: 0,
            sparseImageDataBytes: 186 * Self.gib,
            symlinkDataBytes: 0,
            appCount: 7
        )
        let imagePath = "\(driveURL.path)/AppPorts Volumes/AppPortsPool-1.sparsebundle"
        let sparseItem = OverviewDashboardModel.SparseImageActionItem(
            id: "managed:\(imagePath)",
            displayName: "AppPortsPool-1.sparsebundle",
            imagePath: imagePath,
            bandsBytes: 186 * Self.gib,
            virtualCapacityBytes: 256 * Self.gib,
            usedBytesForCeiling: 186 * Self.gib,
            isNearCapacityCeiling: false,
            recommendedExpandedGiB: 512,
            memberCount: 3,
            isEncrypted: true,
            compactTarget: .managedDataImage(imagePath: imagePath, poolID: UUID(), volumeUUIDs: ["V1"], isEncrypted: true),
            revealURL: URL(fileURLWithPath: imagePath)
        )
        let sparseCategory = OverviewDashboardModel.CategorySummary(
            kind: .sparseImages,
            title: "稀疏磁盘映像".localized,
            badge: "稀疏映像".localized,
            detail: String(format: "%@ · 已用约 %@ / 上限 %@，建议扩大上限以免写入失败".localized, "AppPortsPool-1.sparsebundle", "186 GB", "256 GB"),
            count: 3,
            countText: String(format: "%d 项".localized, 3),
            sizeText: "186.0 GB",
            compactTarget: sparseItem.compactTarget,
            sparseImages: [sparseItem],
            revealURL: sparseItem.revealURL,
            items: []
        )
        let categories: [OverviewDashboardModel.CategorySummary] = sparseCategoryOnly ? [sparseCategory] : [
            OverviewDashboardModel.CategorySummary(
                kind: .apps,
                title: "外置应用".localized,
                badge: nil,
                detail: "已从本机迁往外置存储，桌面启动无感".localized,
                count: 7,
                countText: String(format: "%d 个".localized, 7),
                sizeText: "128.0 GB",
                compactTarget: nil,
                revealURL: driveURL,
                items: []
            ),
            sparseCategory
        ]

        model.applySyntheticSnapshot(
            drive: drive,
            categories: categories,
            totalAppsCount: 7,
            totalDataItemsCount: 3,
            attentionItems: [],
            storageBreakdown: breakdown,
            otherDrivesAssetCount: 14,
            otherDriveAttentionIDs: [],
            driveStatusesByID: liveStatuses,
            benchmarkResultsByTarget: [:]
        )
    }

    static func sampleActiveApps() -> [OverviewDashboardModel.ActiveExternalApp] {
        [
            OverviewDashboardModel.ActiveExternalApp(
                pid: 2001,
                name: "Safari",
                bundleIdentifier: "com.apple.Safari",
                bundlePath: "/Applications/Safari.app",
                detail: "正在从外置存储运行".localized
            ),
            OverviewDashboardModel.ActiveExternalApp(
                pid: 2002,
                name: "Terminal",
                bundleIdentifier: "com.apple.Terminal",
                bundlePath: "/System/Applications/Utilities/Terminal.app",
                detail: String(format: "正在使用外置数据目录「%@」".localized, "Homebrew")
            )
        ]
    }

    static func sampleReconnectVolumes(mountedCount: Int) -> [OverviewDashboardModel.OfflineVolumeEntry] {
        [
            OverviewDashboardModel.OfflineVolumeEntry(
                id: "v1",
                appName: "Xcode",
                bundleIdentifier: "com.apple.dt.Xcode",
                directoryName: "Developer",
                mountPointPath: "~/Library/Developer",
                engineLabel: "物理 APFS".localized,
                isMounted: mountedCount >= 1
            ),
            OverviewDashboardModel.OfflineVolumeEntry(
                id: "v2",
                appName: "WeChat",
                bundleIdentifier: "com.tencent.xinWeChat",
                directoryName: "Data",
                mountPointPath: "~/Library/Containers/com.tencent.xinWeChat",
                engineLabel: "物理 APFS".localized,
                isMounted: mountedCount >= 2
            ),
            OverviewDashboardModel.OfflineVolumeEntry(
                id: "v3",
                appName: "Docker",
                bundleIdentifier: "com.docker.docker",
                directoryName: "vms",
                mountPointPath: "~/Library/Containers/com.docker.docker",
                engineLabel: "稀疏映像".localized,
                isMounted: mountedCount >= 3
            )
        ]
    }
}

// MARK: - 舞台 1：全新「总览」外置存储卡片（真实组件 + 鼠标点击测速 + 焦点微缩放）

@MainActor
private struct OverviewDashboardStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sandbox = WhatsNewDemoSandbox()
    @State private var focusZoom: CGFloat = 1.0
    @State private var focusAnchor: UnitPoint = .center
    @State private var pointerTarget = "idle"
    @State private var tapPulse = false

    private static let sampleBenchmark = ExternalDriveSpeedBenchmark.Result(
        writeBytesPerSecond: 1_840_000_000,
        readBytesPerSecond: 2_120_000_000,
        sampleBytes: ExternalDriveSpeedBenchmark.localSampleBytes,
        measuredAt: Date()
    )

    var body: some View {
        WhatsNewRealCardStage(
            virtualWidth: 620,
            focusZoom: reduceMotion ? 1.0 : focusZoom,
            focusAnchor: focusAnchor
        ) {
            OverviewDashboardView(
                externalDriveURL: WhatsNewDemoSandbox.workURL,
                externalApps: [],
                onSelectExternalDrive: {},
                onOpenAppsTab: {},
                onOpenSettingsTab: {},
                onRemountLibraryImage: {},
                onRefreshAll: {},
                model: sandbox.model,
                diskEjection: sandbox.ejection,
                driveRegistry: sandbox.registry,
                skipAutoRefresh: true,
                hidePermissionReminder: true,
                demoSlice: .externalStorage(showCapacity: true, showSpeed: true)
            )
        }
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.28, y: size.height * 0.56) }
        )
        .accessibilityHidden(true)
        .onAppear {
            sandbox.applyWorkAPFSSnapshot(
                benchmarkResult: reduceMotion ? Self.sampleBenchmark : nil
            )
        }
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                sandbox.applyWorkAPFSSnapshot(isBenchmarking: false, benchmarkResult: nil)
                tapPulse = false
                withAnimation(WhatsNewStageMotion.focus) {
                    pointerTarget = "idle"
                    focusZoom = 1.0
                    focusAnchor = .center
                }
                try? await Task.sleep(nanoseconds: 850_000_000)
                guard !Task.isCancelled else { break }

                // 鼠标滑向真实「测速」按钮并微放大聚焦右下测速区
                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "overview-speed-btn"
                    focusZoom = 1.18
                    focusAnchor = .bottomTrailing
                }
                try? await Task.sleep(nanoseconds: 580_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                pointerTarget = "overview-speed-row"
                sandbox.applyWorkAPFSSnapshot(isBenchmarking: true, benchmarkResult: nil)
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { break }

                sandbox.applyWorkAPFSSnapshot(isBenchmarking: false, benchmarkResult: Self.sampleBenchmark)
                pointerTarget = "overview-speed-btn"
                try? await Task.sleep(nanoseconds: 550_000_000)
                guard !Task.isCancelled else { break }

                // 退回全景展示分段容量条与测速结果
                withAnimation(WhatsNewStageMotion.focus) {
                    pointerTarget = "idle"
                    focusZoom = 1.0
                    focusAnchor = .center
                }
                try? await Task.sleep(nanoseconds: 1_350_000_000)
            }
        }
    }
}

// MARK: - 舞台 2：多块外置盘并排切换 + 真实目标盘选择弹窗（带鼠标点击联动）

@MainActor
private struct MultiDriveSwitchingStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sandbox = WhatsNewDemoSandbox(multiDrive: true)
    @State private var activeURL: URL = WhatsNewDemoSandbox.workURL
    @State private var showPicker = false
    @State private var pickerChoiceID: String?
    @State private var focusZoom: CGFloat = 1.0
    @State private var focusAnchor: UnitPoint = .center
    @State private var pointerTarget = "overview-drive-WorkSSD"
    @State private var tapPulse = false

    private var effectiveActiveURL: URL {
        reduceMotion ? WhatsNewDemoSandbox.mediaURL : activeURL
    }

    private var effectiveShowPicker: Bool {
        reduceMotion ? true : showPicker
    }

    private var effectivePickerChoiceID: String {
        reduceMotion ? sandbox.mediaDrive.id : (pickerChoiceID ?? sandbox.workDrive.id)
    }

    var body: some View {
        ZStack {
            WhatsNewRealCardStage(
                virtualWidth: 620,
                focusZoom: reduceMotion ? 1.0 : focusZoom,
                focusAnchor: focusAnchor
            ) {
                OverviewDashboardView(
                    externalDriveURL: effectiveActiveURL,
                    externalApps: [],
                    onSelectExternalDrive: {},
                    onOpenAppsTab: {},
                    onOpenSettingsTab: {},
                    onRemountLibraryImage: {},
                    onRefreshAll: {},
                    model: sandbox.model,
                    diskEjection: sandbox.ejection,
                    driveRegistry: sandbox.registry,
                    skipAutoRefresh: true,
                    hidePermissionReminder: true,
                    demoSlice: .externalStorage(showCapacity: true, showSpeed: false)
                )
            }
            .scaleEffect(effectiveShowPicker ? 0.94 : 1.0)
            .opacity(effectiveShowPicker ? 0.24 : 1.0)

            if effectiveShowPicker {
                WhatsNewModalBackdropCard {
                    MigrationTargetDrivePickerSheet(
                        title: "选择迁移目标盘".localized,
                        subtitle: String(format: "当前有多块外置盘在线，请选择「%@」要迁往的外置存储，确认后将进入安全迁移校验：".localized, "Final Cut Pro"),
                        activeDriveURL: effectiveActiveURL,
                        requireNonEncryptedForVolume: false,
                        confirmTitle: "下一步 · 检查并迁移".localized,
                        preloadedOptions: sandbox.multiDriveOptions,
                        forcedSelectedDriveID: effectivePickerChoiceID,
                        onCancel: {},
                        onConfirm: { _ in }
                    )
                }
                .transition(.scale(scale: 0.93).combined(with: .opacity))
            }
        }
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.25, y: size.height * 0.28) }
        )
        .accessibilityHidden(true)
        .onAppear {
            if reduceMotion {
                sandbox.applySparseDriveSnapshot(isNetworkShare: false)
            } else {
                sandbox.applyWorkAPFSSnapshot(
                    otherDrivesAssetCount: 10,
                    otherDriveAttentionIDs: [sandbox.mediaDrive.id]
                )
            }
        }
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                activeURL = WhatsNewDemoSandbox.workURL
                pickerChoiceID = sandbox.workDrive.id
                sandbox.applyWorkAPFSSnapshot(
                    otherDrivesAssetCount: 10,
                    otherDriveAttentionIDs: [sandbox.mediaDrive.id]
                )
                withAnimation(WhatsNewStageMotion.focus) {
                    showPicker = false
                    focusZoom = 1.0
                    focusAnchor = .center
                    pointerTarget = "overview-drive-WorkSSD"
                }
                tapPulse = false
                try? await Task.sleep(nanoseconds: 750_000_000)
                guard !Task.isCancelled else { break }

                // 鼠标滑向真实 MediaSSD 标签并放大聚焦多盘切换条
                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "overview-drive-MediaSSD"
                    focusZoom = 1.16
                    focusAnchor = .topLeading
                }
                try? await Task.sleep(nanoseconds: 560_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.28)) {
                    activeURL = WhatsNewDemoSandbox.mediaURL
                    sandbox.applySparseDriveSnapshot(isNetworkShare: false)
                }
                try? await Task.sleep(nanoseconds: 950_000_000)
                guard !Task.isCancelled else { break }

                // 退回全景并弹出真实 MigrationTargetDrivePickerSheet
                withAnimation(WhatsNewStageMotion.focus) {
                    focusZoom = 1.0
                    focusAnchor = .center
                    showPicker = true
                }
                try? await Task.sleep(nanoseconds: 420_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "picker-drive-MediaSSD"
                }
                try? await Task.sleep(nanoseconds: 520_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.22)) {
                    pickerChoiceID = sandbox.mediaDrive.id
                }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "picker-confirm-btn"
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }
                try? await Task.sleep(nanoseconds: 750_000_000)
            }
        }
    }
}

// MARK: - 舞台 3：拖进总览，鼠标拖拽文件夹触发真实虚线磨砂覆层与确认弹窗

@MainActor
private struct OverviewDragDropStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sandbox = WhatsNewDemoSandbox()
    @State private var isDropHovered = false
    @State private var showDropSheet = false
    @State private var isDraggingFolder = true
    @State private var focusZoom: CGFloat = 1.0
    @State private var pointerTarget = "drag-start"
    @State private var tapPulse = false

    private var effectiveDropHovered: Bool {
        reduceMotion ? false : isDropHovered
    }

    private var effectiveShowSheet: Bool {
        reduceMotion ? true : showDropSheet
    }

    var body: some View {
        ZStack {
            WhatsNewRealCardStage(
                virtualWidth: 620,
                fixedVirtualHeight: 280,
                focusZoom: reduceMotion ? 1.0 : focusZoom,
                focusAnchor: .center
            ) {
                OverviewDashboardView(
                    externalDriveURL: WhatsNewDemoSandbox.workURL,
                    externalApps: [],
                    onSelectExternalDrive: {},
                    onOpenAppsTab: {},
                    onOpenSettingsTab: {},
                    onRemountLibraryImage: {},
                    onRefreshAll: {},
                    model: sandbox.model,
                    diskEjection: sandbox.ejection,
                    driveRegistry: sandbox.registry,
                    skipAutoRefresh: true,
                    hidePermissionReminder: true,
                    forcedDropTargeted: effectiveDropHovered,
                    demoSlice: .dropCanvas
                )
            }
            .scaleEffect(effectiveShowSheet ? 0.94 : 1.0)
            .opacity(effectiveShowSheet ? 0.24 : 1.0)

            // 拖入起点与落点锚点
            Color.clear
                .frame(width: 1, height: 1)
                .demoPointerTarget("drag-start")
                .offset(x: -185, y: -88)

            Color.clear
                .frame(width: 1, height: 1)
                .demoPointerTarget("drag-center")

            if effectiveShowSheet {
                WhatsNewModalBackdropCard {
                    OverviewDropFolderConfirmationSheet(
                        folders: [URL(fileURLWithPath: NSHomeDirectory() + "/Movies/Models")],
                        rejectedNotice: nil,
                        activeDriveURL: WhatsNewDemoSandbox.workURL,
                        preloadedOptions: Array(sandbox.multiDriveOptions.prefix(2)),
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
            dragFolderName: isDraggingFolder ? "Models" : nil,
            fallbackPoint: { size in CGPoint(x: size.width * 0.2, y: size.height * 0.22) }
        )
        .accessibilityHidden(true)
        .onAppear {
            sandbox.applyWorkAPFSSnapshot()
        }
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                isDraggingFolder = true
                pointerTarget = "drag-start"
                tapPulse = false
                withAnimation(WhatsNewStageMotion.focus) {
                    isDropHovered = false
                    showDropSheet = false
                    focusZoom = 1.0
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled else { break }

                // 鼠标携文件夹拖入真实总览区域，触发真实虚线磨砂覆层
                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "drag-center"
                    isDropHovered = true
                    focusZoom = 1.05
                }
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                // 松开拖放：隐藏文件夹徽标并弹出真实 OverviewDropFolderConfirmationSheet
                isDraggingFolder = false
                withAnimation(WhatsNewStageMotion.focus) {
                    isDropHovered = false
                    showDropSheet = true
                    focusZoom = 1.0
                }
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "drop-confirm-btn"
                }
                try? await Task.sleep(nanoseconds: 520_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }
                try? await Task.sleep(nanoseconds: 1_050_000_000)
            }
        }
    }
}

// MARK: - 舞台 4：APFS 卷与稀疏磁盘映像双引擎切换（真实切换条 + 真实分类行展开）

@MainActor
private struct DualEngineSparseBundleStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sandbox = WhatsNewDemoSandbox(multiDrive: true, includeNAS: true)
    @State private var activeURL: URL = WhatsNewDemoSandbox.workURL
    @State private var expandsSparse = false
    @State private var focusZoom: CGFloat = 1.0
    @State private var focusAnchor: UnitPoint = .center
    @State private var pointerTarget = "overview-drive-WorkSSD"
    @State private var tapPulse = false

    private var effectiveURL: URL {
        reduceMotion ? WhatsNewDemoSandbox.mediaURL : activeURL
    }

    private var effectiveExpanded: Set<OverviewDashboardModel.CategoryKind> {
        (reduceMotion || expandsSparse) ? [.sparseImages] : []
    }

    var body: some View {
        WhatsNewRealCardStage(
            virtualWidth: 640,
            focusZoom: reduceMotion ? 1.0 : focusZoom,
            focusAnchor: focusAnchor
        ) {
            OverviewDashboardView(
                externalDriveURL: effectiveURL,
                externalApps: [],
                onSelectExternalDrive: {},
                onOpenAppsTab: {},
                onOpenSettingsTab: {},
                onRemountLibraryImage: {},
                onRefreshAll: {},
                model: sandbox.model,
                diskEjection: sandbox.ejection,
                driveRegistry: sandbox.registry,
                skipAutoRefresh: true,
                hidePermissionReminder: true,
                forcedExpandedCategories: effectiveExpanded,
                demoSlice: .dualEngine
            )
        }
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.25, y: size.height * 0.24) }
        )
        .accessibilityHidden(true)
        .onAppear {
            if reduceMotion {
                sandbox.applySparseDriveSnapshot(isNetworkShare: false, sparseCategoryOnly: true)
            } else {
                sandbox.applyWorkAPFSSnapshot(apfsCategoryOnly: true)
            }
        }
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                // 状态 1：APFS 盘 → 下方展示真实「直连数据卷 · 物理 APFS」
                activeURL = WhatsNewDemoSandbox.workURL
                expandsSparse = false
                sandbox.applyWorkAPFSSnapshot(apfsCategoryOnly: true)
                withAnimation(WhatsNewStageMotion.focus) {
                    focusZoom = 1.0
                    focusAnchor = .center
                    pointerTarget = "overview-drive-WorkSSD"
                }
                tapPulse = false
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { break }

                // 鼠标点击 MediaSSD (exFAT) → 自动切换为真实「稀疏磁盘映像」
                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "overview-drive-MediaSSD"
                }
                try? await Task.sleep(nanoseconds: 520_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.25)) {
                    activeURL = WhatsNewDemoSandbox.mediaURL
                    sandbox.applySparseDriveSnapshot(isNetworkShare: false, sparseCategoryOnly: true)
                }
                try? await Task.sleep(nanoseconds: 750_000_000)
                guard !Task.isCancelled else { break }

                // 鼠标滑向真实「稀疏磁盘映像」行点击展开（显示 64 MiB 加密池与回收空间/扩容按钮）并聚焦
                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "overview-category-sparseImages"
                    focusZoom = 1.12
                    focusAnchor = UnitPoint(x: 0.5, y: 0.78)
                }
                try? await Task.sleep(nanoseconds: 520_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.28)) {
                    expandsSparse = true
                }
                try? await Task.sleep(nanoseconds: 1_250_000_000)
                guard !Task.isCancelled else { break }

                // 退回全景，鼠标滑向真实 HomeNAS (SMB) 标签点击切换
                withAnimation(WhatsNewStageMotion.focus) {
                    focusZoom = 1.0
                    focusAnchor = .center
                    pointerTarget = "overview-drive-HomeNAS"
                }
                try? await Task.sleep(nanoseconds: 560_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.25)) {
                    activeURL = WhatsNewDemoSandbox.nasURL
                    expandsSparse = false
                    sandbox.applySparseDriveSnapshot(isNetworkShare: true, sparseCategoryOnly: true)
                }
                try? await Task.sleep(nanoseconds: 1_100_000_000)
            }
        }
    }
}

// MARK: - 舞台 5：真实使用中/安全拔盘弹窗/接回中状态条 + 外层未裁切系统通知横幅

@MainActor
private struct PlugUnplugLifecycleStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sandbox = WhatsNewDemoSandbox()
    /// 0: 在线使用中；1: 点击安全拔盘弹出真实优雅退出确认 Sheet；2: 重插盘接回中 + 通知；3: 接回完成
    @State private var phase = 0
    @State private var focusZoom: CGFloat = 1.0
    @State private var focusAnchor: UnitPoint = .center
    @State private var pointerTarget = "idle"
    @State private var tapPulse = false

    private var effectivePhase: Int {
        reduceMotion ? 3 : phase
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            WhatsNewRealCardStage(
                virtualWidth: 620,
                focusZoom: reduceMotion ? 1.0 : focusZoom,
                focusAnchor: focusAnchor,
                offsetY: effectivePhase >= 2 ? 22 : 0
            ) {
                OverviewDashboardView(
                    externalDriveURL: WhatsNewDemoSandbox.workURL,
                    externalApps: [],
                    onSelectExternalDrive: {},
                    onOpenAppsTab: {},
                    onOpenSettingsTab: {},
                    onRemountLibraryImage: {},
                    onRefreshAll: {},
                    model: sandbox.model,
                    diskEjection: sandbox.ejection,
                    driveRegistry: sandbox.registry,
                    skipAutoRefresh: true,
                    hidePermissionReminder: true,
                    demoSlice: .externalStorage(showCapacity: false, showSpeed: false)
                )
            }
            .scaleEffect(effectivePhase == 1 ? 0.94 : 1.0)
            .opacity(effectivePhase == 1 ? 0.24 : 1.0)

            if effectivePhase == 1 {
                WhatsNewModalBackdropCard {
                    EjectGracefulQuitConfirmationSheet(
                        apps: WhatsNewDemoSandbox.sampleActiveApps(),
                        isSubmitting: false,
                        onCancel: {},
                        onConfirm: {}
                    )
                }
                .transition(.scale(scale: 0.93).combined(with: .opacity))
            }

            if effectivePhase >= 2 {
                HStack(spacing: 9) {
                    AppPortsBrandIconView()
                        .frame(width: 28, height: 28)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(effectivePhase == 2 ? "正在接回外置数据".localized : "外置数据已接回".localized)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(verbatim: "WorkSSD · 3/3")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Spacer(minLength: 0)

                    if effectivePhase == 3 {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(BoundaryConsensusStyle.mutedTeal)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(width: 242)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 4)
                .padding(.top, 10)
                .padding(.trailing, 12)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .demoPointerOverlay(
            enabled: !reduceMotion && effectivePhase <= 1,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.30, y: size.height * 0.62) }
        )
        .accessibilityHidden(true)
        .onAppear {
            if reduceMotion {
                sandbox.applyWorkAPFSSnapshot(
                    reconnectNotice: OverviewDashboardModel.ReconnectNotice(
                        text: String(format: "已全部接回（共 %d 项）".localized, 3),
                        isPartial: false
                    )
                )
            } else {
                sandbox.applyWorkAPFSSnapshot(
                    activeApps: WhatsNewDemoSandbox.sampleActiveApps()
                )
            }
        }
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                // Phase 0：真实「使用中」叠加应用图标簇，鼠标滑向「安全拔盘」并微放大聚焦
                sandbox.applyWorkAPFSSnapshot(activeApps: WhatsNewDemoSandbox.sampleActiveApps())
                pointerTarget = "idle"
                tapPulse = false
                withAnimation(WhatsNewStageMotion.focus) {
                    phase = 0
                    focusZoom = 1.0
                    focusAnchor = .center
                }
                try? await Task.sleep(nanoseconds: 850_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "overview-eject-btn"
                    focusZoom = 1.14
                    focusAnchor = .topTrailing
                }
                try? await Task.sleep(nanoseconds: 560_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                // Phase 1：弹出真实 EjectGracefulQuitConfirmationSheet，鼠标滑向「退出应用并拔盘」
                withAnimation(WhatsNewStageMotion.focus) {
                    phase = 1
                    focusZoom = 1.0
                    focusAnchor = .center
                }
                try? await Task.sleep(nanoseconds: 420_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(WhatsNewStageMotion.glide) {
                    pointerTarget = "eject-confirm-btn"
                }
                try? await Task.sleep(nanoseconds: 540_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                // Phase 2：重插盘进入真实「接回中」黄色呼吸状态条 + 外层未裁切系统通知横幅
                sandbox.applyWorkAPFSSnapshot(
                    reconnectProgress: OverviewDashboardModel.ReconnectProgress(
                        mountedCount: 1,
                        totalCount: 3,
                        volumes: WhatsNewDemoSandbox.sampleReconnectVolumes(mountedCount: 1),
                        currentMountingName: "WeChat"
                    )
                )
                withAnimation(WhatsNewStageMotion.focus) {
                    phase = 2
                    focusZoom = 1.0
                    focusAnchor = .center
                }
                try? await Task.sleep(nanoseconds: 750_000_000)
                guard !Task.isCancelled else { break }

                sandbox.applyWorkAPFSSnapshot(
                    reconnectProgress: OverviewDashboardModel.ReconnectProgress(
                        mountedCount: 3,
                        totalCount: 3,
                        volumes: WhatsNewDemoSandbox.sampleReconnectVolumes(mountedCount: 3),
                        currentMountingName: nil
                    )
                )
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard !Task.isCancelled else { break }

                // Phase 3：全部接回，展示真实「正常在线」与完成通知横幅
                sandbox.applyWorkAPFSSnapshot()
                withAnimation(WhatsNewStageMotion.focus) {
                    phase = 3
                }
                try? await Task.sleep(nanoseconds: 1_550_000_000)
            }
        }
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
