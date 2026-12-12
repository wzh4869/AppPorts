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

/// 随全局液态玻璃主题微调色温的工作区主画布（中性洁净基底 + 约 3% 极淡主题氛围层）。
struct AppThemedCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            colorScheme == .dark
                ? Color(.sRGB, red: 24 / 255, green: 25 / 255, blue: 28 / 255)
                : Color(.sRGB, white: 0.968)
            glassTheme.canvasTintOverlay(for: colorScheme, visualStyle: visualStyle)
        }
        .animation(reduceMotion ? nil : AppMotion.interaction, value: glassTheme)
    }
}

// MARK: - macOS 27 Liquid Glass 共享表层与折射高光体系

/// 包装同一工具栏或控件组内的多个液态玻璃元素，在 macOS 26+ 启用原生批量合成通道。
struct AppLiquidGlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content
    @Environment(\.appVisualStyle) private var visualStyle

    init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if visualStyle.usesNativeLiquidGlass, #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

/// 顶栏胶囊、列表选中行与悬浮控件的统一原生液态玻璃表面（macOS 26+ 纯净原生 `glassEffect`，旧系统自动降级）。
struct AppLiquidGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var lightTintOpacity: Double? = nil
    var darkTintOpacity: Double? = nil
    var usesClearGlass: Bool = false
    var interactive: Bool = true
    var isHovered: Bool = false
    var isEnabled: Bool = true
    var showsShadow: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    private var isThemeAccentTint: Bool {
        tint == .accentColor && lightTintOpacity == nil && darkTintOpacity == nil
    }

    private var resolvedTintColor: Color? {
        guard let tint else { return nil }
        return isThemeAccentTint ? glassTheme.surfaceGlassTint(for: colorScheme, visualStyle: visualStyle) : tint
    }

    private var resolvedTintOpacity: Double {
        if isThemeAccentTint {
            return glassTheme.surfaceGlassOpacity(for: colorScheme, isHovered: isHovered)
        }
        return colorScheme == .dark ? (darkTintOpacity ?? 0.26) : (lightTintOpacity ?? 0.16)
    }

    private var isProminentTint: Bool { tint != nil && resolvedTintOpacity >= 0.5 }

    private var rimGradient: LinearGradient {
        let isDark = colorScheme == .dark
        let topOpacity: Double = isProminentTint
            ? (isDark ? (isHovered ? 0.44 : 0.36) : (isHovered ? 0.58 : 0.50))
            : (isDark ? (isHovered ? 0.34 : 0.24) : (isHovered ? 0.95 : 0.82))
        let midOpacity: Double = isProminentTint ? (isDark ? 0.10 : 0.14) : (isDark ? 0.08 : 0.28)
        let bottomOpacity: Double = isProminentTint
            ? (isDark ? (isHovered ? 0.26 : 0.20) : (isHovered ? 0.32 : 0.26))
            : (isDark ? (isHovered ? 0.20 : 0.13) : (isHovered ? 0.62 : 0.48))
        return LinearGradient(
            colors: [Color.white.opacity(topOpacity), Color.white.opacity(midOpacity), Color.white.opacity(bottomOpacity)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var outerContourColor: Color {
        if let resolvedTintColor {
            return resolvedTintColor.opacity(isProminentTint ? (colorScheme == .dark ? 0.55 : 0.46) : (colorScheme == .dark ? 0.42 : 0.28))
        }
        return colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.18 : 0.11)
            : Color.black.opacity(isHovered ? 0.13 : 0.085)
    }

    private var shadowColor: Color {
        guard showsShadow else { return .clear }
        if isProminentTint, let resolvedTintColor {
            return resolvedTintColor.opacity(colorScheme == .dark ? 0.28 : 0.20)
        }
        return colorScheme == .dark
            ? Color.black.opacity(0.28)
            : Color.black.opacity(isHovered ? 0.075 : 0.05)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            let reducedOpacity = isProminentTint ? 1.0 : ((colorScheme == .dark ? darkTintOpacity : lightTintOpacity) ?? 0.14)
            content
                .background(shape.fill(resolvedTintColor.map { $0.opacity(reducedOpacity) } ?? AppSurfaceColors.content))
                .overlay(shape.strokeBorder(resolvedTintColor.map { $0.opacity(isProminentTint ? 0.55 : 0.32) } ?? AppPalette.controlBorder, lineWidth: 1))
        } else if visualStyle.usesNativeLiquidGlass, #available(macOS 26.0, *) {
            let styleBase: Glass = usesClearGlass ? .clear : .regular
            let baseGlass: Glass = resolvedTintColor.map { styleBase.tint($0.opacity(resolvedTintOpacity)) } ?? styleBase
            let glass = (interactive && isEnabled) ? baseGlass.interactive() : baseGlass
            content
                .glassEffect(glass, in: shape)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if !isProminentTint {
                            shape.fill(colorScheme == .dark ? Color.white.opacity(isHovered ? 0.09 : 0.055) : Color.white.opacity(isHovered ? 0.78 : 0.66))
                        }
                        if let resolvedTintColor {
                            let fallbackOpacity = (isProminentTint || isThemeAccentTint) ? resolvedTintOpacity : (colorScheme == .dark ? (darkTintOpacity ?? 0.24) : (lightTintOpacity ?? 0.19))
                            shape.fill(resolvedTintColor.opacity(fallbackOpacity))
                        }
                    }
                }
                .clipShape(shape)
                .overlay(shape.inset(by: 0.5).strokeBorder(rimGradient, lineWidth: 0.9).allowsHitTesting(false))
                .overlay(shape.strokeBorder(outerContourColor, lineWidth: 0.75).allowsHitTesting(false))
                .shadow(color: shadowColor, radius: showsShadow ? 4 : 0, x: 0, y: showsShadow ? 1.5 : 0)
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
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isThemeTint = tint == .accentColor
        let resolvedTint = isThemeTint ? glassTheme.surfaceGlassTint(for: colorScheme, visualStyle: visualStyle) : tint
        if reduceTransparency {
            content
                .background(shape.fill(resolvedTint.map { $0.opacity(0.12) } ?? AppSurfaceColors.content))
                .overlay(shape.strokeBorder(resolvedTint.map { $0.opacity(0.32) } ?? AppPalette.controlBorder, lineWidth: 1))
        } else if visualStyle.usesNativeLiquidGlass, #available(macOS 26.0, *) {
            let glass: Glass = {
                guard let resolvedTint else { return .regular }
                let opacity = isThemeTint
                    ? glassTheme.surfaceGlassOpacity(for: colorScheme, isHovered: isHovered)
                    : (colorScheme == .dark ? 0.22 : 0.12)
                return Glass.regular.tint(resolvedTint.opacity(opacity))
            }()
            content.glassEffect(glass, in: shape)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(colorScheme == .dark ? Color.white.opacity(isHovered ? 0.095 : 0.068) : Color.white.opacity(isHovered ? 0.74 : 0.62))
                        if let resolvedTint {
                            shape.fill(resolvedTint.opacity(colorScheme == .dark ? 0.14 : 0.085))
                        }
                        shape.fill(LinearGradient(colors: [Color.white.opacity(colorScheme == .dark ? 0.085 : 0.46), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .overlay(shape.inset(by: 0.5).strokeBorder(LinearGradient(colors: [Color.white.opacity(colorScheme == .dark ? 0.25 : 0.88), Color.white.opacity(colorScheme == .dark ? 0.06 : 0.26), (resolvedTint ?? Color.white).opacity(colorScheme == .dark ? 0.18 : 0.50)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.85).allowsHitTesting(false))
                .overlay(shape.strokeBorder(resolvedTint.map { $0.opacity(colorScheme == .dark ? 0.34 : 0.22) } ?? (colorScheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.065)), lineWidth: 0.6).allowsHitTesting(false))
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.04), radius: 5, x: 0, y: 2)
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
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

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
        } else if visualStyle.usesNativeLiquidGlass, #available(macOS 26.0, *), style == .sidebarNavigation {
            let isSliding = dropletEnergy > 0.15
            let tintColor = glassTheme.surfaceGlassTint(for: colorScheme)
            let baseOpacity = glassTheme.surfaceGlassOpacity(for: colorScheme)
            let glass: Glass = (isSliding ? Glass.clear : Glass.regular).tint(tintColor.opacity(isSliding ? baseOpacity * 0.72 : baseOpacity))
            Color.clear.glassEffect(glass, in: shape)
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

/// 列表行选中与悬停背景：仅选中行按与顶栏「+ 添加目录迁移」同源的原生 `.glassEffect` 渲染，未选中行零 `CABackdropLayer`。
struct AppRowSelectionBackground: View {
    let isSelected: Bool
    let isHovered: Bool
    var cornerRadius: CGFloat = 11
    var horizontalInset: CGFloat = 4
    var verticalInset: CGFloat = 1.5

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if isSelected {
                Color.clear
                    .modifier(
                        AppLiquidGlassShapeModifier(
                            shape: shape,
                            tint: .accentColor,
                            interactive: false,
                            isHovered: isHovered,
                            isEnabled: true,
                            showsShadow: false
                        )
                    )
            } else if isHovered {
                shape.fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.032))
            } else {
                Color.clear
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
        lightTintOpacity: Double? = nil,
        darkTintOpacity: Double? = nil,
        usesClearGlass: Bool = false,
        interactive: Bool = true,
        isHovered: Bool = false,
        isEnabled: Bool = true
    ) -> some View {
        modifier(
            AppLiquidGlassShapeModifier(
                shape: Capsule(),
                tint: tint,
                lightTintOpacity: lightTintOpacity,
                darkTintOpacity: darkTintOpacity,
                usesClearGlass: usesClearGlass,
                interactive: interactive,
                isHovered: isHovered,
                isEnabled: isEnabled
            )
        )
    }

    func appLiquidGlassCard(cornerRadius: CGFloat = 11, tint: Color? = nil, isHovered: Bool = false) -> some View {
        modifier(AppLiquidGlassCardModifier(cornerRadius: cornerRadius, tint: tint, isHovered: isHovered))
    }

    func appGlassEffectID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        modifier(AppGlassEffectIDModifier(id: id, namespace: namespace))
    }
}

private struct AppGlassEffectIDModifier<ID: Hashable & Sendable>: ViewModifier {
    let id: ID
    let namespace: Namespace.ID
    @Environment(\.appVisualStyle) private var visualStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        if visualStyle.usesNativeLiquidGlass, #available(macOS 26.0, *) {
            content.glassEffectID(id, in: namespace)
        } else {
            content
        }
    }
}
