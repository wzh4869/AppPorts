import AppKit
import SwiftUI

/// Own the sidebar width explicitly so its initial size does not depend on
/// HSplitView's distribution of flexible space, while presenting the sidebar as
/// a macOS 27 floating Liquid Glass panel over the window canvas.
struct SidebarSplitView<Sidebar: View, Content: View>: View {
    private let sidebar: Sidebar
    private let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle
    @State private var sidebarWidth: CGFloat = 212
    @State private var dragStartWidth: CGFloat?

    private let panelCornerRadius: CGFloat = 14

    init(@ViewBuilder sidebar: () -> Sidebar, @ViewBuilder content: () -> Content) {
        self.sidebar = sidebar()
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: panelCornerRadius, style: .continuous)

        HStack(spacing: 0) {
            sidebar
                .frame(width: sidebarWidth)
                .background {
                    if reduceTransparency {
                        shape
                            .fill(AppSurfaceColors.opaqueSidebar)
                            .overlay(shape.strokeBorder(AppPalette.controlBorder, lineWidth: 1))
                    } else if visualStyle.usesNativeLiquidGlass, #available(macOS 26.0, *) {
                        ZStack {
                            SidebarGlassMaterial()
                                .overlay(
                                    colorScheme == .dark
                                        ? Color.black.opacity(0.10)
                                        : Color.white.opacity(0.12)
                                )
                                .overlay(glassTheme.sidebarAmbientTint(for: colorScheme))
                                .clipShape(shape)
                            Color.clear
                                .glassEffect(.clear, in: shape)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    } else {
                        ZStack {
                            SidebarGlassMaterial()
                                .overlay(AppSurfaceColors.sidebarTint(for: colorScheme))
                                .clipShape(shape)

                            // 顶部至底部的柔和玻璃漫射光泽
                            shape.fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.07 : 0.36),
                                        Color.clear,
                                        Color.white.opacity(colorScheme == .dark ? 0.03 : 0.14)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        }
                        .overlay(
                            // 内缘弯月面高光折射边
                            shape
                                .inset(by: 0.5)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(colorScheme == .dark ? 0.26 : 0.90),
                                            Color.white.opacity(colorScheme == .dark ? 0.07 : 0.32),
                                            Color.white.opacity(colorScheme == .dark ? 0.16 : 0.58)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 0.9
                                )
                        )
                        .overlay(
                            // 外缘微轮廓细线
                            shape.strokeBorder(
                                colorScheme == .dark
                                    ? Color.black.opacity(0.42)
                                    : Color.black.opacity(0.075),
                                lineWidth: 0.65
                            )
                        )
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.065),
                            radius: 10,
                            x: 0,
                            y: 3
                        )
                        .clipShape(shape)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 7)
                .padding(.vertical, 7)

            // 透明调宽热区（告别旧版生硬的贯通竖向分割线）
            Color.clear
                .frame(width: 5)
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering { NSCursor.resizeLeftRight.set() }
                    else { NSCursor.arrow.set() }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("sidebarSplit"))
                        .onChanged { value in
                            let start = dragStartWidth ?? sidebarWidth
                            dragStartWidth = start
                            sidebarWidth = min(280, max(155, start + value.translation.width))
                        }
                        .onEnded { _ in dragStartWidth = nil }
                )
                .accessibilityElement()
                .accessibilityLabel("侧边栏宽度".localized)
                .accessibilityValue(Text(verbatim: String(Int(sidebarWidth))))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: sidebarWidth = min(280, sidebarWidth + 10)
                    case .decrement: sidebarWidth = max(155, sidebarWidth - 10)
                    @unknown default: break
                    }
                }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppThemedCanvasBackground())
        .coordinateSpace(name: "sidebarSplit")
    }
}

private struct SidebarGlassMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// 将主窗口系统红绿灯内缩至悬浮侧边栏圆角卡片内部（`7pt` 卡片外边距 + `13pt` / `12pt` 内部留白），
/// 同时与右侧 `52pt` 顶栏控件保持 `26pt` 垂直中线对齐。
enum MainWindowTrafficLightLayout {
    static let leadingInset: CGFloat = 20
    static let topInset: CGFloat = 19
    static let buttonStride: CGFloat = 20
    static let containerHeight: CGFloat = 40

    @MainActor
    final class Observer {
        private weak var observedWindow: NSWindow?
        private weak var observedTitlebarView: NSView?
        private weak var observedCloseButton: NSButton?
        private var tokens: [NSObjectProtocol] = []
        private var isApplying = false

        deinit {
            let center = NotificationCenter.default
            for token in tokens {
                center.removeObserver(token)
            }
        }

        func attach(to window: NSWindow) {
            let closeButton = window.standardWindowButton(.closeButton)
            let titlebarView = closeButton?.superview
            if observedWindow !== window || observedTitlebarView !== titlebarView || observedCloseButton !== closeButton {
                removeObservers()
                observedWindow = window
                observedTitlebarView = titlebarView
                observedCloseButton = closeButton
                installObservers(for: window, titlebarView: titlebarView, closeButton: closeButton)
            }
            applyIfNeeded(to: window)
        }

        func applyIfNeeded(to window: NSWindow) {
            guard !isApplying else { return }
            isApplying = true
            defer { isApplying = false }
            MainWindowTrafficLightLayout.apply(to: window)
        }

        private func removeObservers() {
            let center = NotificationCenter.default
            for token in tokens {
                center.removeObserver(token)
            }
            tokens.removeAll()
        }

        private func installObservers(for window: NSWindow, titlebarView: NSView?, closeButton: NSButton?) {
            let center = NotificationCenter.default
            let windowNotifications: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didDeminiaturizeNotification
            ]
            for name in windowNotifications {
                tokens.append(
                    center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                        Task { @MainActor in
                            guard let self, let window else { return }
                            self.applyIfNeeded(to: window)
                        }
                    }
                )
            }
            for view in [titlebarView, closeButton].compactMap({ $0 }) {
                view.postsFrameChangedNotifications = true
                tokens.append(
                    center.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self, weak window] _ in
                        Task { @MainActor in
                            guard let self, let window else { return }
                            self.applyIfNeeded(to: window)
                        }
                    }
                )
            }
        }
    }

    @MainActor
    static func apply(to window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        guard let closeButton = window.standardWindowButton(.closeButton),
              let titlebarView = closeButton.superview else { return }

        if let containerView = titlebarView.superview,
           let themeFrame = containerView.superview,
           containerView !== window.contentView?.superview {
            let targetContainerFrame = themeFrame.isFlipped
                ? NSRect(x: 0, y: 0, width: themeFrame.bounds.width, height: containerHeight)
                : NSRect(
                    x: 0,
                    y: themeFrame.bounds.height - containerHeight,
                    width: themeFrame.bounds.width,
                    height: containerHeight
                )
            if !framesNearlyEqual(containerView.frame, targetContainerFrame) {
                containerView.frame = targetContainerFrame
            }
            if !framesNearlyEqual(titlebarView.frame, containerView.bounds) {
                titlebarView.frame = containerView.bounds
            }
        }

        let buttons: [NSButton] = [
            closeButton,
            window.standardWindowButton(.miniaturizeButton),
            window.standardWindowButton(.zoomButton)
        ].compactMap { $0 }

        let isRTL = window.windowTitlebarLayoutDirection == .rightToLeft
        var didMoveButton = false
        for (index, button) in buttons.enumerated() {
            let targetX = isRTL
                ? (titlebarView.bounds.width - leadingInset - button.frame.width - CGFloat(index) * buttonStride)
                : (leadingInset + CGFloat(index) * buttonStride)
            let targetY = titlebarView.isFlipped
                ? topInset
                : (titlebarView.bounds.height - topInset - button.frame.height)
            if abs(button.frame.origin.x - targetX) > 0.5 || abs(button.frame.origin.y - targetY) > 0.5 {
                button.setFrameOrigin(NSPoint(x: targetX, y: targetY))
                didMoveButton = true
            }
        }

        if didMoveButton {
            titlebarView.updateTrackingAreas()
            titlebarView.needsDisplay = true
        }
    }

    private static func framesNearlyEqual(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= 0.5
            && abs(lhs.origin.y - rhs.origin.y) <= 0.5
            && abs(lhs.size.width - rhs.size.width) <= 0.5
            && abs(lhs.size.height - rhs.size.height) <= 0.5
    }
}
