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
        HStack(spacing: 0) {
            Spacer(minLength: 0)

            Group {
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
                    .modifier(AppPaneActionTraySurfaceModifier())
                } else {
                    AppLiquidGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            trailing
                        }
                        .font(AppTypography.bodyMedium)
                        .controlSize(.regular)
                        .environment(\.appPaneActionBarExpanded, false)
                    }
                }
            }
            .animation(reduceMotion ? nil : AppMotion.rowSelection, value: animationToken)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }
}

/// 底部展开托盘专用轻透毛玻璃外槽（避免外层 `SDFLayer` 与内部主按钮原生 `.glassEffect` 嵌套干扰）。
private struct AppPaneActionTraySurfaceModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        if reduceTransparency {
            content
                .background(Capsule().fill(AppSurfaceColors.content))
                .overlay(Capsule().strokeBorder(AppPalette.controlBorder, lineWidth: 1))
        } else {
            content
                .background {
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        Capsule().fill(Color.white.opacity(isDark ? 0.055 : 0.36))
                    }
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
                        .allowsHitTesting(false)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.085),
                            lineWidth: 0.65
                        )
                        .allowsHitTesting(false)
                )
                .shadow(color: Color.black.opacity(isDark ? 0.28 : 0.06), radius: 6, x: 0, y: 2)
        }
    }
}

/// 悬浮液态玻璃操作胶囊栏内的动作按钮样式（激活主动作直接复用与顶栏「+ 添加目录迁移」完全同源的原生着色液态玻璃）。
struct AppListPrimaryButtonStyle: ButtonStyle {
    var isSecondary = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appPaneActionBarExpanded) private var isNestedInTray
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let isPrimaryActive = isEnabled && !isSecondary
        let label = configuration.label
            .font(AppTypography.bodyMedium)
            .foregroundColor(
                isEnabled
                    ? (isSecondary ? .primary : .accentColor)
                    : .secondary.opacity(0.58)
            )
            .padding(.horizontal, 16)
            .frame(height: isNestedInTray ? 32 : 36)

        Group {
            if isPrimaryActive {
                label
                    .appLiquidGlassCapsule(
                        tint: .accentColor,
                        interactive: true,
                        isHovered: isHovered,
                        isEnabled: true
                    )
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
}
