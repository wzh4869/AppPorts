import AppKit
import SwiftUI

/// 全应用统一的状态与属性标签组件（纯矢量微玻璃光泽表层，保持首帧对比度与零滚动离屏开销）。
struct AppTagBadge: View {
    var icon: String? = nil
    var prefix: String? = nil
    let text: String
    var tone: AppSemanticTone = .neutral
    var showsDot: Bool = false
    var isEmphasized: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    private var themeAccent: Color { glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle) }

    private var foregroundColor: Color {
        if isEmphasized { return .white }
        return tone == .accent ? themeAccent : tone.foreground
    }

    private var backgroundColor: Color {
        if isEmphasized { return Color.white.opacity(0.16) }
        return tone == .accent ? themeAccent.opacity(0.11) : tone.fill
    }

    private var borderColor: Color {
        if isEmphasized { return Color.white.opacity(0.28) }
        return tone == .accent ? themeAccent.opacity(0.22) : tone.border
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppMetrics.badgeCornerRadius, style: .continuous)
        HStack(spacing: 4) {
            if showsDot {
                Circle()
                    .fill(foregroundColor)
                    .frame(width: 5, height: 5)
            } else if let icon, !icon.isEmpty {
                Image(systemName: icon)
                    .font(AppIconMetrics.badge)
            }

            if let prefix, !prefix.isEmpty {
                Text(prefix)
                    .font(AppTypography.captionMedium)
                    .lineLimit(1)
                Rectangle()
                    .fill(foregroundColor.opacity(0.32))
                    .frame(width: 0.75, height: 9)
            }

            Text(text)
                .font(AppTypography.captionMedium)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .foregroundColor(foregroundColor)
        .background {
            ZStack {
                if !reduceTransparency && !isEmphasized {
                    shape.fill(Color.white.opacity(colorScheme == .dark ? 0.035 : 0.42))
                }
                shape.fill(backgroundColor)
                if !reduceTransparency {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.10 : 0.34),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
        }
        .overlay(
            shape.strokeBorder(borderColor, lineWidth: 0.6)
        )
    }
}

// MARK: - 统一扁平进度条（侧边栏磁盘用量、任务中心与迁移进度弹窗共用）

struct AppLiquidGlassProgressBar: View {
    /// `0...1` 为确定进度；`nil` 为不确定等待态。
    var fraction: Double?
    var height: CGFloat = 6
    var tint: Color = .accentColor

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    private var resolvedTint: Color {
        tint == .accentColor ? glassTheme.progressTint(for: colorScheme, visualStyle: visualStyle) : tint
    }

    private var clampedFraction: CGFloat {
        guard let fraction, fraction.isFinite else { return 0.38 }
        return CGFloat(min(max(fraction, 0), 1))
    }

    var body: some View {
        GeometryReader { geometry in
            let totalWidth = max(geometry.size.width, 0)
            let rawFillWidth = totalWidth * clampedFraction
            let fillWidth = clampedFraction <= 0.001
                ? 0
                : min(totalWidth, max(height, rawFillWidth))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.085))
                if fillWidth > 0 {
                    Capsule()
                        .fill(resolvedTint)
                        .frame(width: fillWidth)
                        .offset(x: fraction == nil ? max(0, (totalWidth - fillWidth) * 0.25) : 0)
                }
            }
            .clipShape(Capsule())
            .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: clampedFraction)
        }
        .frame(height: height)
    }
}

// MARK: - 列表行与密集筛选器专用纯矢量液态玻璃（零离屏材质，守住 120Hz 滚动帧率）

struct AppVectorGlassCapsuleModifier: ViewModifier {
    var tint: Color? = nil
    var isProminent: Bool = false
    var isHovered: Bool = false
    var isEnabled: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    private var resolvedTint: Color? {
        guard let tint else { return nil }
        return tint == .accentColor ? glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle) : tint
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let tint = resolvedTint
        if reduceTransparency {
            content
                .background(
                    Capsule().fill(
                        !isEnabled
                            ? AppPalette.subtleFill
                            : (isProminent && tint != nil
                                ? (self.tint == .accentColor
                                    ? glassTheme.classicPrimaryButtonFill(for: colorScheme, isHovered: isHovered)
                                    : (tint ?? .accentColor))
                                : (tint.map { $0.opacity(0.14) } ?? AppSurfaceColors.content))
                    )
                )
                .overlay(
                    Capsule().strokeBorder(
                        !isEnabled
                            ? AppPalette.hairline
                            : (tint.map { $0.opacity(0.36) } ?? AppPalette.controlBorder),
                        lineWidth: 1
                    )
                )
        } else if visualStyle == .classic {
            if isProminent, let tint, isEnabled {
                let fill = self.tint == .accentColor
                    ? glassTheme.classicPrimaryButtonFill(for: colorScheme, isHovered: isHovered)
                    : tint
                content
                    .background(Capsule().fill(fill))
                    .overlay(
                        Capsule().strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                            lineWidth: 0.75
                        )
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.08),
                        radius: 2,
                        x: 0,
                        y: 0.75
                    )
            } else {
                content
                    .background {
                        ZStack {
                            Capsule().fill(
                                colorScheme == .dark
                                    ? Color.white.opacity(!isEnabled ? 0.04 : (isHovered ? 0.14 : 0.08))
                                    : (!isEnabled
                                        ? Color.primary.opacity(0.04)
                                        : (isHovered ? Color(.sRGB, white: 0.955) : Color.white))
                            )
                            if let tint, isEnabled {
                                Capsule().fill(
                                    tint.opacity(
                                        colorScheme == .dark
                                            ? (isHovered ? 0.22 : 0.14)
                                            : (isHovered ? 0.14 : 0.09)
                                    )
                                )
                            }
                        }
                    }
                    .overlay(
                        Capsule().strokeBorder(
                            (isEnabled ? tint : nil).map { $0.opacity(colorScheme == .dark ? 0.38 : 0.30) }
                                ?? Color.primary.opacity(!isEnabled ? 0.07 : (isHovered ? 0.18 : 0.13)),
                            lineWidth: 0.75
                        )
                    )
            }
        } else if isProminent, let tint, isEnabled {
            content
                .background {
                    ZStack {
                        Capsule().fill(tint)
                        Capsule().fill(
                            LinearGradient(
                                stops: [
                                    .init(color: Color.white.opacity(0.36), location: 0.0),
                                    .init(color: Color.white.opacity(0.06), location: 0.48),
                                    .init(color: Color.white.opacity(0.18), location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
                .overlay(
                    Capsule()
                        .inset(by: 0.45)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.55), Color.white.opacity(0.20)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                )
                .overlay(Capsule().strokeBorder(tint.opacity(0.55), lineWidth: 0.6))
        } else {
            content
                .background {
                    ZStack {
                        Capsule().fill(
                            colorScheme == .dark
                                ? Color.white.opacity(!isEnabled ? 0.04 : (isHovered ? 0.12 : 0.075))
                                : Color.white.opacity(!isEnabled ? 0.46 : (isHovered ? 0.90 : 0.74))
                        )
                        if let tint, isEnabled {
                            Capsule().fill(
                                tint.opacity(
                                    colorScheme == .dark
                                        ? (isHovered ? 0.24 : 0.16)
                                        : (isHovered ? 0.16 : 0.105)
                                )
                            )
                        }
                        Capsule().fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.12 : 0.56),
                                    Color.clear,
                                    Color.white.opacity(colorScheme == .dark ? 0.05 : 0.22)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
                .overlay(
                    Capsule()
                        .inset(by: 0.45)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.28 : 0.92),
                                    Color.white.opacity(colorScheme == .dark ? 0.08 : 0.34),
                                    Color.white.opacity(colorScheme == .dark ? 0.18 : 0.62)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                )
                .overlay(
                    Capsule().strokeBorder(
                        tint.map { $0.opacity(colorScheme == .dark ? 0.40 : 0.26) }
                            ?? (colorScheme == .dark
                                ? Color.white.opacity(isHovered ? 0.18 : 0.11)
                                : Color.black.opacity(isHovered ? 0.13 : 0.085)),
                        lineWidth: 0.65
                    )
                )
        }
    }
}

/// 列表行首统一纯矢量玻璃图标容器。
struct AppGlassIconTile: View {
    let systemName: String
    var size: CGFloat = 32
    var cornerRadius: CGFloat = 8
    var iconFont: Font = AppIconMetrics.row
    var foreground: Color = .secondary

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(
                reduceTransparency
                    ? AppPalette.subtleFill
                    : (colorScheme == .dark ? Color.white.opacity(0.068) : Color.white.opacity(0.70))
            )
            .frame(width: size, height: size)
            .overlay {
                if !reduceTransparency {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.10 : 0.48),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay {
                Image(systemName: systemName)
                    .font(iconFont)
                    .foregroundColor(foreground)
            }
            .overlay(
                shape.inset(by: 0.4).strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.22 : 0.86),
                            Color.white.opacity(colorScheme == .dark ? 0.06 : 0.28)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: reduceTransparency ? 0 : 0.75
                )
            )
            .overlay(
                shape.strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065),
                    lineWidth: 0.6
                )
            )
    }
}

extension View {
    func appVectorGlassCapsule(
        tint: Color? = nil,
        isProminent: Bool = false,
        isHovered: Bool = false,
        isEnabled: Bool = true
    ) -> some View {
        modifier(
            AppVectorGlassCapsuleModifier(
                tint: tint,
                isProminent: isProminent,
                isHovered: isHovered,
                isEnabled: isEnabled
            )
        )
    }
}
