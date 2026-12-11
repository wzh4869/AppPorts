import SwiftUI

// MARK: - 统一工作区无界头部（macOS 27 画布直铺）

struct AppPaneHeader: View {
    let title: String
    var subtitle: String = ""
    let icon: String
    var countText: String? = nil
    var sizeSummary: String? = nil
    var addHelp: String? = nil
    var onAdd: (() -> Void)? = nil
    var onRefresh: (() -> Void)? = nil
    var isRefreshing: Bool = false
    var accessory: AnyView? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 11) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14),
                            Color.accentColor.opacity(colorScheme == .dark ? 0.12 : 0.07)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 32, height: 32)
                .overlay {
                    Image(systemName: icon)
                        .font(AppIconMetrics.paneHeader)
                        .foregroundColor(.accentColor)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.22 : 0.72),
                                    Color.accentColor.opacity(0.22)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.85
                        )
                )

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

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        content
            .font(AppTypography.captionMedium)
            .foregroundColor(.secondary)
            .padding(.leading, leadingInset)
            .padding(.trailing, trailingInset)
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
            .overlay(
                shape.strokeBorder(AppPalette.hairline, lineWidth: 0.6)
            )
            .padding(.horizontal, horizontalMargin)
            .padding(.top, topPadding)
            .padding(.bottom, 4)
    }
}

// MARK: - 悬浮底栏已选计数与一键取消选中芯片

struct AppPaneSelectionChip: View {
    let text: String
    let onClear: () -> Void

    @State private var isClearHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            numericSummaryText
                .font(AppTypography.secondaryMedium)
                .foregroundColor(.primary)
                .monospacedDigit()
                .padding(.leading, 6)

            Button {
                if reduceMotion {
                    onClear()
                } else {
                    withAnimation(AppMotion.rowSelection) {
                        onClear()
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                    Text("取消".localized)
                        .font(AppTypography.captionMedium)
                }
                .foregroundColor(isClearHovered ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(isClearHovered ? 0.11 : 0.065))
                )
                .contentShape(Capsule())
            }
            .buttonStyle(AppPressButtonStyle())
            .onHover { isClearHovered = $0 }
            .accessibilityLabel("取消".localized)

            Rectangle()
                .fill(AppPalette.hairline)
                .frame(width: 1, height: 16)
                .padding(.horizontal, 2)
                .accessibilityHidden(true)
        }
        .transition(
            reduceMotion
                ? .opacity
                : .asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)),
                    removal: .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing))
                )
        )
    }

    @ViewBuilder
    private var numericSummaryText: some View {
        if #available(macOS 13.0, *) {
            Text(text).contentTransition(.numericText())
        } else {
            Text(text)
        }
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
            .padding(.horizontal, 16)
            .frame(height: isNestedInTray ? 32 : 36)

        Group {
            if isPrimaryActive {
                label
                    .background {
                        ZStack {
                            Capsule().fill(Color.accentColor)
                            Capsule().fill(
                                LinearGradient(
                                    stops: [
                                        .init(color: Color.white.opacity(isHovered ? 0.36 : 0.28), location: 0.0),
                                        .init(color: Color.white.opacity(0.05), location: 0.48),
                                        .init(color: Color.white.opacity(0.16), location: 1.0)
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
                                    colors: [Color.white.opacity(0.52), Color.white.opacity(0.20)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.85
                            )
                    )
                    .shadow(
                        color: isNestedInTray ? .clear : Color.accentColor.opacity(colorScheme == .dark ? 0.36 : 0.24),
                        radius: 6,
                        x: 0,
                        y: 2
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
