import SwiftUI

// MARK: - 统一工作区无界头部（macOS 27 画布直铺）

struct AppPaneHeader: View {
    let title: String
    var subtitle: String = ""
    var icon: String? = nil
    var countText: String? = nil
    var sizeSummary: String? = nil
    var addHelp: String? = nil
    var onAdd: (() -> Void)? = nil
    var onRefresh: (() -> Void)? = nil
    var isRefreshing: Bool = false
    var accessory: AnyView? = nil

    var body: some View {
        HStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppTypography.paneTitle)
                    .foregroundColor(.primary)
                    .lineLimit(1)

                if !subtitle.isEmpty || countText != nil || (sizeSummary?.isEmpty == false) {
                    HStack(spacing: 6) {
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(subtitle)
                        }
                        if let countText, !countText.isEmpty {
                            if !subtitle.isEmpty {
                                Text(verbatim: "·").foregroundColor(.secondary.opacity(0.5))
                            }
                            Text(countText)
                                .monospacedDigit()
                                .fixedSize()
                        }
                        if let sizeSummary, !sizeSummary.isEmpty {
                            if !subtitle.isEmpty || (countText?.isEmpty == false) {
                                Text(verbatim: "·").foregroundColor(.secondary.opacity(0.5))
                            }
                            Text(sizeSummary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(sizeSummary)
                        }
                    }
                    .font(AppTypography.caption)
                    .foregroundColor(.secondary)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if let onAdd {
                    ContentView.ToolbarIconButton(
                        help: addHelp ?? "选择文件夹".localized,
                        accessibilityLabel: addHelp ?? "选择文件夹".localized,
                        isDisabled: false,
                        usesLiquidGlass: true,
                        action: onAdd
                    ) {
                        Image(systemName: "plus")
                            .font(AppIconMetrics.toolbar)
                    }
                }

                if let accessory {
                    accessory
                }

                if let onRefresh {
                    ContentView.ToolbarIconButton(
                        help: isRefreshing ? "正在扫描...".localized : "刷新列表".localized,
                        accessibilityLabel: isRefreshing ? "正在扫描...".localized : "刷新列表".localized,
                        isDisabled: isRefreshing,
                        usesLiquidGlass: true,
                        action: onRefresh
                    ) {
                        if isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(AppIconMetrics.toolbar)
                        }
                    }
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .padding(.bottom, 3)
        .frame(minHeight: 36)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 统一列表列头条（消除各工作区重复表头修饰代码）

struct AppTableColumnHeaderBar<Content: View>: View {
    var leadingInset: CGFloat = 12
    var trailingInset: CGFloat = 12
    var horizontalMargin: CGFloat = 4
    var topPadding: CGFloat = 2
    @ViewBuilder let content: Content

    init(
        leadingInset: CGFloat = 12,
        trailingInset: CGFloat = 12,
        horizontalMargin: CGFloat = 4,
        topPadding: CGFloat = 2,
        @ViewBuilder content: () -> Content
    ) {
        self.leadingInset = leadingInset
        self.trailingInset = trailingInset
        self.horizontalMargin = horizontalMargin
        self.topPadding = topPadding
        self.content = content()
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appMeasuredTableColumnInsets) private var measuredColumnInsets

    private var resolvedLeadingInset: CGFloat {
        guard let insets = measuredColumnInsets else { return leadingInset }
        return min(64, max(0, insets.leading - horizontalMargin))
    }

    private var resolvedTrailingInset: CGFloat {
        guard let insets = measuredColumnInsets else { return trailingInset }
        return min(64, max(0, insets.trailing - horizontalMargin))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        content
            .font(AppTypography.captionMedium)
            .foregroundColor(.secondary)
            .padding(.leading, resolvedLeadingInset)
            .padding(.trailing, resolvedTrailingInset)
            .frame(height: AppMetrics.tableHeaderHeight)
            .background {
                if reduceTransparency {
                    shape.fill(Color.primary.opacity(0.04))
                } else {
                    ZStack {
                        shape.fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.56))
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.06 : 0.36),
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
                shape.inset(by: 0.4).strokeBorder(
                    Color.white.opacity(reduceTransparency ? 0 : (colorScheme == .dark ? 0.14 : 0.72)),
                    lineWidth: 0.7
                )
            )
            .overlay(shape.strokeBorder(AppPalette.hairline, lineWidth: 0.6))
            .padding(.horizontal, horizontalMargin)
            .padding(.top, topPadding)
            .padding(.bottom, 2)
    }
}

// MARK: - macOS 27 悬浮液态玻璃底部操作胶囊栏（原生 GlassEffectContainer 同级胶囊融合，零人工描边与毛玻璃套壳）

struct AppPaneActionBar<Leading: View, Trailing: View>: View {
    var animationToken: Int = 0
    var isExpanded: Bool? = nil
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glassNamespace

    init(
        animationToken: Int = 0,
        isExpanded: Bool? = nil,
        @ViewBuilder leading: () -> Leading = { EmptyView() },
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.animationToken = animationToken
        self.isExpanded = isExpanded
        self.leading = leading()
        self.trailing = trailing()
    }

    private var expanded: Bool {
        isExpanded ?? (animationToken > 0)
    }

    var body: some View {
        let motion = reduceMotion ? nil : AppMotion.liquidSlide
        HStack(spacing: 0) {
            Spacer(minLength: 0)

            AppLiquidGlassGroup(spacing: 10) {
                HStack(spacing: expanded ? 8 : 0) {
                    if expanded {
                        leading
                            .font(AppTypography.secondary)
                            .foregroundColor(.secondary)
                            .appGlassEffectID("selection-chip", in: glassNamespace)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity
                                            .combined(with: .scale(scale: 0.88, anchor: .trailing))
                                            .combined(with: .move(edge: .trailing)),
                                        removal: .opacity
                                            .combined(with: .scale(scale: 0.90, anchor: .trailing))
                                    )
                            )
                    }

                    HStack(spacing: 8) {
                        trailing
                    }
                    .font(AppTypography.bodyMedium)
                    .controlSize(.regular)
                }
            }
            .animation(motion, value: expanded)
            .animation(motion, value: animationToken)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }
}

/// 悬浮液态玻璃底部操作栏按钮样式（直接绑定 macOS 26+ 原生 `.glassEffect`，零人工描边，保留原生交互光晕）。
struct AppListPrimaryButtonStyle: ButtonStyle {
    var isSecondary = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let isPrimaryActive = isEnabled && !isSecondary
        let slideMotion = reduceMotion ? nil : AppMotion.liquidSlide
        let pressMotion = reduceMotion ? nil : AppMotion.interaction

        styledSurface(
            numericTransitionLabel(configuration.label)
                .font(AppTypography.bodyMedium)
                .foregroundColor(
                    isEnabled
                        ? (isSecondary ? .primary : glassTheme.primaryCTAForeground(for: colorScheme, visualStyle: visualStyle))
                        : .secondary.opacity(0.58)
                )
                .padding(.horizontal, 16)
                .frame(height: 36),
            isPrimaryActive: isPrimaryActive
        )
        .opacity(isEnabled && configuration.isPressed ? 0.88 : 1)
        .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.975 : 1)
        .animation(slideMotion, value: isPrimaryActive)
        .animation(pressMotion, value: isHovered)
        .animation(pressMotion, value: configuration.isPressed)
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private func styledSurface<Content: View>(_ content: Content, isPrimaryActive: Bool) -> some View {
        if visualStyle == .classic || reduceTransparency {
            let fillColor: Color = {
                if isPrimaryActive {
                    return glassTheme.classicPrimaryButtonFill(for: colorScheme, isHovered: isHovered)
                }
                if !isEnabled {
                    return Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045)
                }
                return colorScheme == .dark
                    ? Color.white.opacity(isHovered ? 0.14 : 0.09)
                    : Color.white.opacity(isHovered ? 0.96 : 0.88)
            }()
            let borderColor: Color = {
                if isPrimaryActive {
                    return colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06)
                }
                return Color.primary.opacity(!isEnabled ? 0.07 : (isHovered ? 0.16 : 0.12))
            }()
            let shadowColor: Color = {
                guard isEnabled, !reduceTransparency else { return .clear }
                if isPrimaryActive {
                    return Color.black.opacity(colorScheme == .dark ? 0.24 : 0.085)
                }
                return Color.black.opacity(colorScheme == .dark ? 0.18 : 0.045)
            }()
            content
                .background(Capsule().fill(fillColor))
                .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.75).allowsHitTesting(false))
                .shadow(color: shadowColor, radius: isPrimaryActive ? 3 : 2.5, x: 0, y: 1)
        } else {
            content
                .appLiquidGlassCapsule(
                    tint: isPrimaryActive ? glassTheme.primaryCTAGlassTint(for: colorScheme) : nil,
                    lightTintOpacity: isPrimaryActive ? glassTheme.primaryCTAOpacity(for: .light, isHovered: isHovered) : nil,
                    darkTintOpacity: isPrimaryActive ? glassTheme.primaryCTAOpacity(for: .dark, isHovered: isHovered) : nil,
                    usesClearGlass: isPrimaryActive,
                    interactive: isEnabled,
                    isHovered: isEnabled && isHovered,
                    isEnabled: isEnabled
                )
        }
    }

    @ViewBuilder
    private func numericTransitionLabel(_ label: Configuration.Label) -> some View {
        if #available(macOS 13.0, *) {
            label.contentTransition(.numericText())
        } else {
            label
        }
    }
}
