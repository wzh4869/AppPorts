import AppKit
import SwiftUI

/// 全应用统一的状态与属性标签组件（纯色克制语义底色与细边，无任何渐变色）。
struct AppTagBadge: View {
    var icon: String? = nil
    var prefix: String? = nil
    let text: String
    var tone: AppSemanticTone = .neutral
    var showsDot: Bool = false
    var isEmphasized: Bool = false

    private var foregroundColor: Color {
        isEmphasized ? .white : tone.foreground
    }

    private var backgroundColor: Color {
        isEmphasized ? Color.white.opacity(0.16) : tone.fill
    }

    private var borderColor: Color {
        isEmphasized ? Color.white.opacity(0.28) : tone.border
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
        .background(shape.fill(backgroundColor))
        .overlay(shape.strokeBorder(borderColor, lineWidth: 0.5))
    }
}

// MARK: - 液态玻璃进度条（纯净半透明玻璃槽 + 纯色通透填充柱，无渐变杂色）

struct AppLiquidGlassProgressBar: View {
    /// `0...1` 为确定进度；`nil` 为不确定等待态。
    var fraction: Double?
    var height: CGFloat = 6
    var tint: Color = .accentColor

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var clampedFraction: CGFloat {
        guard let fraction, fraction.isFinite else { return 0.35 }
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
                glassTrack
                if fillWidth > 0 {
                    glassFill
                        .frame(width: fillWidth)
                        .offset(x: fraction == nil ? max(0, (totalWidth - fillWidth) * 0.25) : 0)
                }
            }
            .clipShape(Capsule())
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: clampedFraction)
        }
        .frame(height: height)
    }

    @ViewBuilder
    private var glassTrack: some View {
        if reduceTransparency {
            Capsule()
                .fill(Color.secondary.opacity(0.18))
                .overlay(Capsule().strokeBorder(AppPalette.controlBorder, lineWidth: 0.75))
        } else {
            Capsule()
                .fill(
                    colorScheme == .dark
                        ? Color.white.opacity(0.10)
                        : Color.black.opacity(0.065)
                )
                .overlay(
                    Capsule()
                        .inset(by: 0.35)
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(0.12)
                                : Color.white.opacity(0.68),
                            lineWidth: 0.6
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(0.08)
                                : Color.black.opacity(0.055),
                            lineWidth: 0.5
                        )
                )
        }
    }

    @ViewBuilder
    private var glassFill: some View {
        if reduceTransparency {
            Capsule().fill(tint)
        } else {
            Capsule()
                .fill(tint)
                .overlay(
                    Capsule()
                        .inset(by: 0.35)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.55)
                )
        }
    }
}

// MARK: - 列表行与密集筛选器专用纯色半透明玻璃胶囊（无渐变，守住 120Hz 滚动帧率）

struct AppVectorGlassCapsuleModifier: ViewModifier {
    var tint: Color? = nil
    var isProminent: Bool = false
    var isHovered: Bool = false
    var isEnabled: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Capsule().fill(
                        !isEnabled
                            ? AppPalette.subtleFill
                            : (isProminent && tint != nil
                                ? (tint ?? .accentColor)
                                : (tint.map { $0.opacity(0.12) } ?? AppSurfaceColors.content))
                    )
                )
                .overlay(
                    Capsule().strokeBorder(
                        !isEnabled
                            ? AppPalette.hairline
                            : (tint.map { $0.opacity(0.32) } ?? AppPalette.controlBorder),
                        lineWidth: 1
                    )
                )
        } else if isProminent, let tint, isEnabled {
            content
                .background(Capsule().fill(tint))
                .overlay(
                    Capsule()
                        .inset(by: 0.4)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7)
                )
        } else {
            content
                .background {
                    ZStack {
                        Capsule().fill(
                            colorScheme == .dark
                                ? Color.white.opacity(!isEnabled ? 0.04 : (isHovered ? 0.11 : 0.07))
                                : Color.white.opacity(!isEnabled ? 0.48 : (isHovered ? 0.90 : 0.76))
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
                    Capsule()
                        .inset(by: 0.45)
                        .strokeBorder(
                            Color.white.opacity(colorScheme == .dark ? 0.15 : 0.78),
                            lineWidth: 0.7
                        )
                )
                .overlay(
                    Capsule().strokeBorder(
                        tint.map { $0.opacity(colorScheme == .dark ? 0.34 : 0.24) }
                            ?? (colorScheme == .dark
                                ? Color.white.opacity(isHovered ? 0.16 : 0.10)
                                : Color.black.opacity(isHovered ? 0.12 : 0.08)),
                        lineWidth: 0.6
                    )
                )
        }
    }
}

/// 列表行首统一纯净玻璃图标容器（纯色半透明，无渐变）。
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
                    : (colorScheme == .dark ? Color.white.opacity(0.068) : Color.white.opacity(0.76))
            )
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: systemName)
                    .font(iconFont)
                    .foregroundColor(foreground)
            }
            .overlay(
                shape.inset(by: 0.4).strokeBorder(
                    Color.white.opacity(reduceTransparency ? 0 : (colorScheme == .dark ? 0.14 : 0.78)),
                    lineWidth: 0.7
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
