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

// MARK: - macOS 27 悬浮液态玻璃底部操作胶囊栏（配合 safeAreaInset 折射滚动内容且绝不遮挡末行）

private struct AppPaneActionBarExpandedKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var appPaneActionBarExpanded: Bool {
        get { self[AppPaneActionBarExpandedKey.self] }
        set { self[AppPaneActionBarExpandedKey.self] = newValue }
    }
}

struct AppPaneActionBar<Leading: View, Trailing: View>: View {
    var animationToken: Int = 0
    var isExpanded: Bool? = nil
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

            HStack(spacing: expanded ? 8 : 0) {
                if expanded {
                    leading
                        .font(AppTypography.secondary)
                        .foregroundColor(.secondary)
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
                .environment(\.appPaneActionBarExpanded, expanded)
            }
            .padding(.horizontal, expanded ? 7 : 0)
            .padding(.vertical, expanded ? 6 : 0)
            .background {
                AppPaneActionTrayBackground()
                    .opacity(expanded ? 1 : 0)
                    .scaleEffect(x: expanded ? 1 : 0.92, y: expanded ? 1 : 0.92, anchor: .trailing)
                    .allowsHitTesting(false)
            }
            .animation(motion, value: expanded)
            .animation(motion, value: animationToken)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }
}

/// 底部展开托盘专用轻透毛玻璃背景（持久挂载随 `expanded` 右锚点弹性展开/收拢，且不与内部主按钮原生 `.glassEffect` 嵌套冲突）。
private struct AppPaneActionTrayBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let isDark = colorScheme == .dark
        if reduceTransparency {
            Capsule()
                .fill(AppSurfaceColors.content)
                .overlay(Capsule().strokeBorder(AppPalette.controlBorder, lineWidth: 1))
        } else {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.white.opacity(isDark ? 0.055 : 0.36))
            }
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .inset(by: 0.5)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.24 : 0.84),
                                Color.white.opacity(isDark ? 0.08 : 0.28),
                                Color.white.opacity(isDark ? 0.14 : 0.50)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.85
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.085),
                        lineWidth: 0.65
                    )
            )
            .shadow(color: Color.black.opacity(isDark ? 0.28 : 0.06), radius: 6, x: 0, y: 2)
        }
    }
}

/// 悬浮液态玻璃操作胶囊栏内的动作按钮样式（单一持久视图链 + 双层液态玻璃平滑交叉溶解，主动作采用更深邃的原生蓝色液态玻璃）。
struct AppListPrimaryButtonStyle: ButtonStyle {
    var isSecondary = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appPaneActionBarExpanded) private var isNestedInTray
    @State private var isHovered = false

    private var activePrimaryForeground: Color {
        colorScheme == .dark
            ? Color(.sRGB, red: 0.44, green: 0.76, blue: 1.0)
            : Color(.sRGB, red: 0.0, green: 0.36, blue: 0.88)
    }

    func makeBody(configuration: Configuration) -> some View {
        let isPrimaryActive = isEnabled && !isSecondary
        let slideMotion = reduceMotion ? nil : AppMotion.liquidSlide
        let pressMotion = reduceMotion ? nil : AppMotion.interaction

        numericTransitionLabel(configuration.label)
            .font(AppTypography.bodyMedium)
            .foregroundColor(
                isEnabled
                    ? (isSecondary ? .primary : activePrimaryForeground)
                    : .secondary.opacity(0.58)
            )
            .padding(.horizontal, 16)
            .frame(height: isNestedInTray ? 32 : 36)
            .background {
                ZStack {
                    Color.clear
                        .appLiquidGlassCapsule(
                            tint: nil,
                            interactive: isEnabled && isSecondary,
                            isHovered: isEnabled && isHovered,
                            isEnabled: isEnabled
                        )
                        .opacity(isPrimaryActive ? 0 : 1)

                    Color.clear
                        .appLiquidGlassCapsule(
                            tint: .accentColor,
                            lightTintOpacity: isHovered ? 0.36 : 0.30,
                            darkTintOpacity: isHovered ? 0.48 : 0.42,
                            interactive: true,
                            isHovered: isHovered,
                            isEnabled: true
                        )
                        .opacity(isPrimaryActive ? 1 : 0)
                }
            }
            .opacity(isEnabled && configuration.isPressed ? 0.85 : 1)
            .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.975 : 1)
            .animation(slideMotion, value: isPrimaryActive)
            .animation(slideMotion, value: isNestedInTray)
            .animation(pressMotion, value: isHovered)
            .animation(pressMotion, value: configuration.isPressed)
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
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
