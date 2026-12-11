import AppKit
import SwiftUI

enum AppSurfaceColors {
    static let canvas = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 24 / 255, green: 25 / 255, blue: 28 / 255, alpha: 1)
            : NSColor(srgbRed: 244 / 255, green: 245 / 255, blue: 248 / 255, alpha: 1)
    })

    static let content = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 35 / 255, green: 37 / 255, blue: 39 / 255, alpha: 1)
            : .white
    })

    static let opaqueSidebar = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.15, alpha: 1)
            : NSColor(white: 0.95, alpha: 1)
    })

    static func sidebarTint(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(.sRGB, red: 0.08, green: 0.09, blue: 0.11, opacity: 0.42)
            : Color.white.opacity(0.46)
    }
}

// MARK: - macOS 27 Liquid Glass 共享表层与折射高光体系

/// 包装同一工具栏或控件组内的多个液态玻璃元素，在 macOS 26+ 启用原生批量合成通道。
struct AppLiquidGlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content

    init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

/// 顶栏胶囊与悬浮控件的统一液态玻璃表面（macOS 26+ 原生 `glassEffect` + 弯月面边缘高光，旧系统自动降级）。
struct AppLiquidGlassCapsuleModifier: ViewModifier {
    var tint: Color? = nil
    var interactive: Bool = true
    var isHovered: Bool = false
    var isEnabled: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var rimGradient: LinearGradient {
        let topOpacity: Double = colorScheme == .dark
            ? (isHovered ? 0.34 : 0.24)
            : (isHovered ? 0.95 : 0.82)
        let midOpacity: Double = colorScheme == .dark ? 0.08 : 0.28
        let bottomOpacity: Double = colorScheme == .dark
            ? (isHovered ? 0.20 : 0.13)
            : (isHovered ? 0.62 : 0.48)
        return LinearGradient(
            colors: [
                Color.white.opacity(topOpacity),
                Color.white.opacity(midOpacity),
                Color.white.opacity(bottomOpacity)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var outerContourColor: Color {
        if let tint {
            return tint.opacity(colorScheme == .dark ? 0.42 : 0.28)
        }
        return colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.18 : 0.11)
            : Color.black.opacity(isHovered ? 0.13 : 0.085)
    }

    private var shadowColor: Color {
        colorScheme == .dark
            ? Color.black.opacity(0.28)
            : Color.black.opacity(isHovered ? 0.075 : 0.05)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Capsule()
                        .fill(tint.map { $0.opacity(0.14) } ?? AppSurfaceColors.content)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            tint.map { $0.opacity(0.32) } ?? AppPalette.controlBorder,
                            lineWidth: 1
                        )
                )
        } else if #available(macOS 26.0, *) {
            let baseGlass: Glass = tint.map { Glass.regular.tint($0.opacity(colorScheme == .dark ? 0.26 : 0.16)) } ?? .regular
            let glass = (interactive && isEnabled) ? baseGlass.interactive() : baseGlass
            content
                .glassEffect(glass, in: Capsule())
                .overlay(
                    Capsule()
                        .inset(by: 0.5)
                        .strokeBorder(rimGradient, lineWidth: 0.8)
                        .allowsHitTesting(false)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(outerContourColor, lineWidth: 0.65)
                        .allowsHitTesting(false)
                )
                .shadow(color: shadowColor, radius: 4, x: 0, y: 1.5)
        } else {
            content
                .background {
                    ZStack {
                        Capsule()
                            .fill(.ultraThinMaterial)
                        Capsule()
                            .fill(
                                colorScheme == .dark
                                    ? Color.white.opacity(isHovered ? 0.09 : 0.055)
                                    : Color.white.opacity(isHovered ? 0.78 : 0.66)
                            )
                        if let tint {
                            Capsule()
                                .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.11))
                        }
                    }
                }
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .inset(by: 0.5)
                        .strokeBorder(rimGradient, lineWidth: 0.9)
                        .allowsHitTesting(false)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(outerContourColor, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .shadow(color: shadowColor, radius: 4, x: 0, y: 1.5)
        }
    }
}

/// 圆角矩形卡片的液态玻璃修饰器（用于侧边栏「目标存储」卡片、设置分组卡片与提示横幅等内嵌玻璃层）。
struct AppLiquidGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 11
    var tint: Color? = nil
    var isHovered: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(shape.fill(tint.map { $0.opacity(0.12) } ?? AppSurfaceColors.content))
                .overlay(shape.strokeBorder(tint.map { $0.opacity(0.32) } ?? AppPalette.controlBorder, lineWidth: 1))
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(
                            colorScheme == .dark
                                ? Color.white.opacity(isHovered ? 0.095 : 0.068)
                                : Color.white.opacity(isHovered ? 0.74 : 0.62)
                        )
                        if let tint {
                            shape.fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.085))
                        }
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.085 : 0.46),
                                    Color.white.opacity(0.0)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
                .overlay(
                    shape
                        .inset(by: 0.5)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.25 : 0.88),
                                    Color.white.opacity(colorScheme == .dark ? 0.06 : 0.26),
                                    (tint ?? Color.white).opacity(colorScheme == .dark ? 0.18 : 0.50)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.85
                        )
                        .allowsHitTesting(false)
                )
                .overlay(
                    shape
                        .strokeBorder(
                            tint.map { $0.opacity(colorScheme == .dark ? 0.34 : 0.22) }
                                ?? (colorScheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.065)),
                            lineWidth: 0.6
                        )
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.04),
                    radius: 5,
                    x: 0,
                    y: 2
                )
        }
    }
}

/// 分段切换器与侧边栏共用的滑动液态玻璃水滴滑块（静止时为高对比柔雾胶囊，滑动中浮现图 2 弯月面透镜折射光圈）。
struct AppLiquidGlassSlidingThumb: View {
    enum SurfaceStyle {
        /// 位于高亮液态玻璃胶囊轨道内部（如图 3 `[list | ✨]`）：浅色静止态采用微冷灰雾化内胆保证白底对比度，滑动时转为清透折射水滴。
        case segmentedTrack
        /// 位于半透明侧边栏毛玻璃底板上（如图 4 左侧导航）：浅色与深色均采用浮起的高光液态玻璃胶囊。
        case sidebarNavigation
    }

    var style: SurfaceStyle = .segmentedTrack
    var cornerRadius: CGFloat? = nil
    /// `0` 为落定静止态，`1` 为滑动/拖拽中的液态水滴透镜激活态。
    var dropletEnergy: CGFloat = 0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if let cornerRadius {
            thumbBody(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            thumbBody(in: Capsule())
        }
    }

    @ViewBuilder
    private func thumbBody<S: InsettableShape>(in shape: S) -> some View {
        if reduceTransparency {
            shape
                .fill(
                    colorScheme == .dark
                        ? Color.white.opacity(0.16)
                        : (style == .segmentedTrack ? Color.primary.opacity(0.10) : AppSurfaceColors.content)
                )
                .overlay(shape.strokeBorder(AppPalette.controlBorder, lineWidth: 1))
        } else {
            let energy = min(max(dropletEnergy, 0), 1)
            ZStack {
                if colorScheme == .dark {
                    shape.fill(Color.white.opacity(0.165 - 0.045 * Double(energy)))
                } else if style == .segmentedTrack {
                    // 静止时贴合图 3 的微灰雾化内胶囊，滑动时底色退让并浮起清透水滴高光（图 2）
                    shape.fill(Color.black.opacity(0.078 * (1.0 - 0.62 * Double(energy))))
                    shape.fill(Color.white.opacity(0.18 + 0.36 * Double(energy)))
                } else {
                    shape.fill(Color.white.opacity(0.74 - 0.16 * Double(energy)))
                }

                // 顶部与底部弯月面内反射光带（Meniscus Refraction Band）
                shape.fill(
                    LinearGradient(
                        stops: [
                            .init(
                                color: Color.white.opacity(
                                    (colorScheme == .dark ? 0.34 : (style == .segmentedTrack ? 0.68 : 0.90))
                                        * (0.45 + 0.55 * Double(energy))
                                ),
                                location: 0.0
                            ),
                            .init(
                                color: Color.white.opacity(
                                    (colorScheme == .dark ? 0.05 : 0.14) * (1.0 - 0.35 * Double(energy))
                                ),
                                location: 0.28
                            ),
                            .init(color: Color.clear, location: 0.55),
                            .init(
                                color: Color.white.opacity(
                                    (colorScheme == .dark ? 0.18 : 0.58) * (0.25 + 0.75 * Double(energy))
                                ),
                                location: 1.0
                            )
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .overlay(
                // 内缘高光折射圈
                shape
                    .inset(by: 0.55)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(
                                    colorScheme == .dark
                                        ? (0.38 + 0.28 * Double(energy))
                                        : (style == .segmentedTrack ? (0.55 + 0.43 * Double(energy)) : 0.95)
                                ),
                                Color.white.opacity(colorScheme == .dark ? 0.10 : (0.20 + 0.28 * Double(energy))),
                                Color.white.opacity(
                                    colorScheme == .dark
                                        ? (0.24 + 0.24 * Double(energy))
                                        : (0.42 + 0.44 * Double(energy))
                                )
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.85 + 0.45 * energy
                    )
            )
            .overlay(
                // 外缘透镜轮廓细线
                shape
                    .strokeBorder(
                        colorScheme == .dark
                            ? Color.white.opacity(0.16 + 0.18 * Double(energy))
                            : Color.black.opacity((style == .segmentedTrack ? 0.065 : 0.055) + 0.085 * Double(energy)),
                        lineWidth: 0.65
                    )
            )
            .shadow(
                color: Color.black.opacity(
                    colorScheme == .dark
                        ? (0.24 + 0.18 * Double(energy))
                        : ((style == .segmentedTrack ? 0.045 : 0.06) + 0.10 * Double(energy))
                ),
                radius: (style == .segmentedTrack ? 1.5 : 3.0) + 5.0 * energy,
                x: 0,
                y: 0.8 + 1.6 * energy
            )
        }
    }
}

/// 纯矢量 macOS 27 清透玻璃列表行选中与悬停胶囊（零 `CABackdropLayer` 与离屏阴影，守住 120Hz 滚动热路径预算）。
struct AppRowSelectionBackground: View {
    let isSelected: Bool
    let isHovered: Bool
    var cornerRadius: CGFloat = 11
    var horizontalInset: CGFloat = 4
    var verticalInset: CGFloat = 1.5

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if isSelected {
                if reduceTransparency {
                    shape.fill(AppSurfaceColors.content)
                    shape.fill(Color.accentColor.opacity(0.14))
                    shape.strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1.2)
                } else if colorScheme == .dark {
                    shape.fill(Color.white.opacity(0.085))
                    shape.fill(Color.accentColor.opacity(isHovered ? 0.20 : 0.16))
                    shape.inset(by: 0.5).strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.28), Color.accentColor.opacity(0.36)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
                } else {
                    shape.fill(Color.white.opacity(isHovered ? 0.92 : 0.86))
                    shape.fill(Color.accentColor.opacity(isHovered ? 0.115 : 0.09))
                    shape.inset(by: 0.5).strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.96), Color.accentColor.opacity(0.24)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.95
                    )
                    shape.strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 0.65)
                }
            } else if isHovered {
                shape.fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.56))
                shape.strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045),
                    lineWidth: 0.6
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, verticalInset)
        .animation(reduceMotion ? nil : AppMotion.rowSelection, value: isSelected)
        .allowsHitTesting(false)
    }
}

extension View {
    func appLiquidGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = true,
        isHovered: Bool = false,
        isEnabled: Bool = true
    ) -> some View {
        modifier(
            AppLiquidGlassCapsuleModifier(
                tint: tint,
                interactive: interactive,
                isHovered: isHovered,
                isEnabled: isEnabled
            )
        )
    }

    func appLiquidGlassCard(cornerRadius: CGFloat = 11, tint: Color? = nil, isHovered: Bool = false) -> some View {
        modifier(AppLiquidGlassCardModifier(cornerRadius: cornerRadius, tint: tint, isHovered: isHovered))
    }
}
