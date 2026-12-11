import AppKit
import AVFoundation
import AVKit
import SwiftUI

// MARK: - 通用演示光标与静音循环视频宿主

/// 收集舞台内可交互目标控件的几何锚点，使演示光标自动适配 22 种语言与任意窗口宽度。
struct DemoPointerTargetBoundsKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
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
func performDemoTap(_ tapPulse: Binding<Bool>) async {
    withAnimation(.easeOut(duration: 0.13)) { tapPulse.wrappedValue = true }
    try? await Task.sleep(nanoseconds: 190_000_000)
    guard !Task.isCancelled else { return }
    withAnimation(.easeOut(duration: 0.18)) { tapPulse.wrappedValue = false }
}

/// 轻量矢量演示光标，配合点击波纹指示「在哪点」。
struct DemoPointerView: View {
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
struct LoopingVideoStageView: NSViewRepresentable {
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
