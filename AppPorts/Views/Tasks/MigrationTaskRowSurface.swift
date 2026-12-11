import SwiftUI

/// 任务中心卡片的克制语义样式：卡片统一无色清透液态玻璃，仅异常状态小面积标红、进行中进度条用主色蓝。
enum MigrationTaskGlassTone: Equatable, Sendable {
    case neutral
    case danger

    static func resolve(for status: MigrationJob.Status) -> MigrationTaskGlassTone {
        status == .attention ? .danger : .neutral
    }

    var statusForeground: Color {
        self == .danger ? AppPalette.danger : .secondary
    }

    static func progressTint(for status: MigrationJob.Status) -> Color {
        status.isFinished ? Color.secondary.opacity(0.28) : .accentColor
    }
}

/// 任务中心卡片专用无色清透液态玻璃修饰器（macOS 26+ 原生 `glassEffect` + 弯月面折射高光，旧系统自动降级）。
struct MigrationTaskLiquidGlassCardModifier: ViewModifier {
    let tone: MigrationTaskGlassTone
    let isSelected: Bool
    let isHovered: Bool
    var cornerRadius: CGFloat = 12

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var verticalMeniscusSheen: LinearGradient {
        let topOpacity: Double = colorScheme == .dark
            ? (isHovered ? 0.14 : 0.09)
            : (isHovered ? 0.54 : 0.42)
        let bottomOpacity: Double = colorScheme == .dark
            ? (isHovered ? 0.07 : 0.04)
            : (isHovered ? 0.26 : 0.18)
        return LinearGradient(
            stops: [
                .init(color: Color.white.opacity(topOpacity), location: 0.0),
                .init(color: Color.white.opacity(colorScheme == .dark ? 0.02 : 0.08), location: 0.36),
                .init(color: Color.clear, location: 0.62),
                .init(color: Color.white.opacity(bottomOpacity), location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var innerRimGradient: LinearGradient {
        let topOpacity: Double = colorScheme == .dark
            ? (isHovered ? 0.36 : 0.26)
            : (isHovered ? 0.96 : 0.88)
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
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var outerContourColor: Color {
        if isSelected {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.42 : 0.30)
        }
        return colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.17 : 0.11)
            : Color.black.opacity(isHovered ? 0.11 : 0.075)
    }

    private var elevationShadowColor: Color {
        Color.black.opacity(colorScheme == .dark ? 0.24 : (isHovered ? 0.07 : 0.045))
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(shape.fill(AppSurfaceColors.content))
                .overlay(
                    shape.strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.42) : AppPalette.controlBorder,
                        lineWidth: 1
                    )
                )
        } else if #available(macOS 26.0, *) {
            content
                .background {
                    shape.fill(verticalMeniscusSheen)
                        .allowsHitTesting(false)
                }
                .glassEffect(Glass.regular.interactive(), in: shape)
                .overlay(
                    shape.inset(by: 0.5)
                        .strokeBorder(innerRimGradient, lineWidth: 0.85)
                        .allowsHitTesting(false)
                )
                .overlay(
                    shape.strokeBorder(outerContourColor, lineWidth: isSelected ? 1.05 : 0.7)
                        .allowsHitTesting(false)
                )
                .shadow(color: elevationShadowColor, radius: isHovered ? 6 : 4, x: 0, y: 1.5)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(
                            colorScheme == .dark
                                ? Color.white.opacity(isHovered ? 0.09 : 0.055)
                                : Color.white.opacity(isHovered ? 0.76 : 0.64)
                        )
                        shape.fill(verticalMeniscusSheen)
                    }
                }
                .clipShape(shape)
                .overlay(
                    shape.inset(by: 0.5)
                        .strokeBorder(innerRimGradient, lineWidth: 0.9)
                        .allowsHitTesting(false)
                )
                .overlay(
                    shape.strokeBorder(outerContourColor, lineWidth: isSelected ? 1.05 : 0.7)
                        .allowsHitTesting(false)
                )
                .shadow(color: elevationShadowColor, radius: isHovered ? 6 : 4, x: 0, y: 1.5)
        }
    }
}

extension View {
    func migrationTaskLiquidGlassCard(
        tone: MigrationTaskGlassTone,
        isSelected: Bool,
        isHovered: Bool,
        cornerRadius: CGFloat = 12
    ) -> some View {
        modifier(
            MigrationTaskLiquidGlassCardModifier(
                tone: tone,
                isSelected: isSelected,
                isHovered: isHovered,
                cornerRadius: cornerRadius
            )
        )
    }
}
