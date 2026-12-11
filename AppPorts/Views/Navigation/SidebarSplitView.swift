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
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .clipShape(shape)
                .padding(.leading, 7)
                .padding(.vertical, 7)

            // 透明调宽热区（告别旧版生硬的贯通竖向分割线）
            Color.clear
                .frame(width: 7)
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
        .background(AppSurfaceColors.canvas)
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
