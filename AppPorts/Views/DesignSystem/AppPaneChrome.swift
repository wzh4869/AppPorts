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
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(minHeight: 48)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 统一列表列头条（消除各工作区重复表头修饰代码）

struct AppTableColumnHeaderBar<Content: View>: View {
    var leadingInset: CGFloat = 12
    var trailingInset: CGFloat = 12
    var horizontalMargin: CGFloat = 8
    var topPadding: CGFloat = 4
    @ViewBuilder let content: Content

    init(
        leadingInset: CGFloat = 12,
        trailingInset: CGFloat = 12,
        horizontalMargin: CGFloat = 8,
        topPadding: CGFloat = 4,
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
            .padding(.bottom, 4)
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
        HStack(spacing: 0) {
            Spacer(minLength: 0)

            AppLiquidGlassGroup(spacing: 8) {
                if expanded {
                    HStack(spacing: 8) {
                        leading
                            .font(AppTypography.secondary)
                            .foregroundColor(.secondary)

                        HStack(spacing: 8) {
                            trailing
                        }
                        .font(AppTypography.bodyMedium)
                        .controlSize(.regular)
                    }
                    .environment(\.appPaneActionBarExpanded, true)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .appLiquidGlassCapsule(interactive: false)
                } else {
                    HStack(spacing: 8) {
                        trailing
                    }
                    .font(AppTypography.bodyMedium)
                    .controlSize(.regular)
                    .environment(\.appPaneActionBarExpanded, false)
                }
            }
            .animation(reduceMotion ? nil : AppMotion.rowSelection, value: animationToken)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }
}

/// 悬浮液态玻璃操作胶囊栏内的动作按钮样式（收起时独立呈现单层液态玻璃胶囊，展开时与外层玻璃托盘同心嵌套）。
struct AppListPrimaryButtonStyle: ButtonStyle {
    var isSecondary = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appPaneActionBarExpanded) private var isNestedInTray
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let isPrimaryActive = isEnabled && !isSecondary
        let label = configuration.label
            .font(AppTypography.bodyMedium)
            .foregroundColor(
                isEnabled
                    ? (isSecondary ? .primary : .white)
                    : .secondary.opacity(0.58)
            )
            .shadow(
                color: isPrimaryActive && !reduceTransparency ? Color.black.opacity(0.16) : .clear,
                radius: 1,
                x: 0,
                y: 0.5
            )
            .padding(.horizontal, 16)
            .frame(height: isNestedInTray ? 32 : 36)

        Group {
            if isPrimaryActive {
                primaryGlassButton(label: label)
            } else if isNestedInTray {
                label
                    .appVectorGlassCapsule(
                        isHovered: isEnabled && isHovered,
                        isEnabled: isEnabled
                    )
            } else {
                label
                    .appLiquidGlassCapsule(
                        interactive: isEnabled,
                        isHovered: isEnabled && isHovered,
                        isEnabled: isEnabled
                    )
            }
        }
        .opacity(isEnabled && configuration.isPressed ? 0.85 : 1)
        .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.975 : 1)
        .animation(reduceMotion ? nil : AppMotion.interaction, value: configuration.isPressed)
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private func primaryGlassButton<Label: View>(label: Label) -> some View {
        if reduceTransparency {
            label
                .background(Capsule().fill(Color.accentColor))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))
        } else if !isNestedInTray {
            if #available(macOS 26.0, *) {
                let glass = Glass.regular
                    .tint(Color.accentColor.opacity(colorScheme == .dark ? (isHovered ? 0.56 : 0.50) : (isHovered ? 0.50 : 0.44)))
                    .interactive()
                label
                    .glassEffect(glass, in: Capsule())
                    .overlay(primaryGlassSpecularOverlay.allowsHitTesting(false))
                    .overlay(primaryGlassInnerRim.allowsHitTesting(false))
                    .overlay(primaryGlassOuterContour.allowsHitTesting(false))
                    .shadow(
                        color: Color.accentColor.opacity(colorScheme == .dark ? 0.34 : 0.22),
                        radius: 7,
                        x: 0,
                        y: 2
                    )
            } else {
                label
                    .background {
                        ZStack {
                            Capsule().fill(.ultraThinMaterial)
                            primaryGlassCoreFill
                            primaryGlassSpecularOverlay
                        }
                    }
                    .clipShape(Capsule())
                    .overlay(primaryGlassInnerRim.allowsHitTesting(false))
                    .overlay(primaryGlassOuterContour.allowsHitTesting(false))
                    .shadow(
                        color: Color.accentColor.opacity(colorScheme == .dark ? 0.34 : 0.22),
                        radius: 7,
                        x: 0,
                        y: 2
                    )
            }
        } else {
            // 位于外层液态玻璃托盘内：采用半透明透光蓝宝石水滴层，让外层托盘折射的列表背景自然透出
            label
                .background {
                    ZStack {
                        primaryGlassCoreFill
                        primaryGlassSpecularOverlay
                    }
                }
                .clipShape(Capsule())
                .overlay(primaryGlassInnerRim.allowsHitTesting(false))
                .overlay(primaryGlassOuterContour.allowsHitTesting(false))
        }
    }

    private var primaryGlassCoreFill: some View {
        let isDark = colorScheme == .dark
        return Capsule().fill(
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(isDark ? (isHovered ? 0.64 : 0.56) : (isHovered ? 0.66 : 0.58)),
                    Color.accentColor.opacity(isDark ? (isHovered ? 0.74 : 0.66) : (isHovered ? 0.76 : 0.68))
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var primaryGlassSpecularOverlay: some View {
        Capsule().fill(
            LinearGradient(
                stops: [
                    .init(color: Color.white.opacity(isHovered ? 0.64 : 0.52), location: 0.0),
                    .init(color: Color.white.opacity(0.06), location: 0.20),
                    .init(color: Color.clear, location: 0.26),
                    .init(color: Color.clear, location: 0.74),
                    .init(color: Color.cyan.opacity(0.22), location: 0.88),
                    .init(color: Color.white.opacity(isHovered ? 0.38 : 0.28), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var primaryGlassInnerRim: some View {
        Capsule()
            .inset(by: 0.45)
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.88),
                        Color.white.opacity(0.18),
                        Color.white.opacity(0.58)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.9
            )
    }

    private var primaryGlassOuterContour: some View {
        Capsule().strokeBorder(
            Color.accentColor.opacity(colorScheme == .dark ? 0.55 : 0.42),
            lineWidth: 0.65
        )
    }
}
