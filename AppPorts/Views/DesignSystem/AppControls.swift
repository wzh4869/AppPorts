import AppKit
import SwiftUI

// MARK: - 顶栏左置大热区分段视图切换器

struct AppSegmentedPillOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var icon: String? = nil
    var count: Int? = nil
    var help: String? = nil
    var shortcutKey: KeyEquivalent? = nil
    var shortcutLabel: String? = nil

    var id: Value { value }
}

struct AppSegmentedPillPicker<Value: Hashable>: View {
    let options: [AppSegmentedPillOption<Value>]
    @Binding var selection: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: Value?

    private var segmentMinWidth: CGFloat {
        options.count <= 2 ? 88 : 74
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options) { option in
                segmentButton(for: option)
            }
        }
        .padding(3)
        .frame(height: AppMetrics.segmentedPickerHeight)
        .background(AppSurfaceColors.content)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(AppPalette.controlBorder, lineWidth: 1)
        )
        .fixedSize()
    }

    @ViewBuilder
    private func segmentButton(for option: AppSegmentedPillOption<Value>) -> some View {
        let isSelected = selection == option.value
        let isHovered = hoveredID == option.value
        let baseHelp = option.help ?? option.title
        let tooltip = option.shortcutLabel.map { "\(baseHelp) (\($0))" } ?? baseHelp

        let button = Button {
            guard selection != option.value else { return }
            if reduceMotion {
                selection = option.value
            } else {
                withAnimation(AppMotion.interaction) {
                    selection = option.value
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let icon = option.icon {
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                }
                Text(option.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                if let count = option.count {
                    Text(count, format: .number)
                        .font(AppTypography.captionSemibold)
                        .monospacedDigit()
                        .foregroundColor(isSelected ? Color.white.opacity(0.92) : .secondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.white.opacity(0.20) : Color.primary.opacity(0.06))
                        )
                }
            }
            .foregroundColor(isSelected ? .white : (isHovered ? .primary : .secondary))
            .padding(.horizontal, 14)
            .frame(minWidth: segmentMinWidth, minHeight: AppMetrics.segmentedPickerHeight - 6)
            .background(
                Capsule()
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color.primary.opacity(0.055) : Color.clear)
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(AppPressButtonStyle())
        .onHover { hovering in
            hoveredID = hovering ? option.value : (hoveredID == option.value ? nil : hoveredID)
        }
        .help(tooltip)
        .accessibilityAddTraits(isSelected ? .isSelected : [])

        if let key = option.shortcutKey {
            button.keyboardShortcut(key, modifiers: .command)
        } else {
            button
        }
    }
}

// MARK: - 顶栏与嵌入式工具栏统一样式胶囊按钮（34pt / 13pt Medium）

struct AppToolbarCapsuleButtonStyle: ButtonStyle {
    var isAccent = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var foregroundColor: Color {
        guard isEnabled else { return .secondary.opacity(0.48) }
        if isAccent { return .accentColor }
        return isHovered ? .primary : .secondary
    }

    private var fillColor: Color {
        guard isEnabled else { return AppSurfaceColors.content.opacity(0.65) }
        if isAccent && isHovered { return Color.accentColor.opacity(0.08) }
        if isHovered { return Color.primary.opacity(0.045) }
        return AppSurfaceColors.content
    }

    private var borderColor: Color {
        guard isEnabled else { return AppPalette.hairline }
        if isAccent { return isHovered ? Color.accentColor.opacity(0.32) : AppPalette.controlBorder }
        return isHovered ? Color.primary.opacity(0.18) : AppPalette.controlBorder
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppTypography.bodyMedium)
            .foregroundColor(foregroundColor)
            .padding(.horizontal, 13)
            .frame(height: AppMetrics.toolbarControlHeight)
            .background(Capsule().fill(fillColor))
            .overlay(Capsule().strokeBorder(borderColor, lineWidth: 1))
            .opacity(isEnabled && configuration.isPressed ? 0.84 : 1)
            .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.98 : 1)
            .animation(reduceMotion ? nil : AppMotion.interaction, value: configuration.isPressed)
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
    }
}

// MARK: - 列表行内统一操作按钮（消除多色实心胶囊按钮墙）

enum AppRowActionRole {
    /// 首要正向操作（如「迁移 / 挂载迁移」）：克制的主色轻底描边，悬停加深
    case primary
    /// 次级/逆向/管理操作（如「还原 / 卸载 / 挂载 / 整理 / 接回 / 链接详情」）：清爽中性描边
    case secondary
}

struct AppRowActionButton: View {
    let title: String
    var icon: String? = nil
    var role: AppRowActionRole = .secondary
    var compact: Bool = false
    var helpText: String? = nil
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    private var foregroundColor: Color {
        guard isEnabled else { return .secondary.opacity(0.5) }
        switch role {
        case .primary:
            return isHovered ? .white : .accentColor
        case .secondary:
            return .primary
        }
    }

    private var fillColor: Color {
        guard isEnabled else { return AppPalette.subtleFill }
        switch role {
        case .primary:
            return isHovered ? Color.accentColor : Color.accentColor.opacity(0.11)
        case .secondary:
            return isHovered ? Color.primary.opacity(0.07) : Color(nsColor: .controlBackgroundColor)
        }
    }

    private var borderColor: Color {
        guard isEnabled else { return AppPalette.hairline }
        switch role {
        case .primary:
            return isHovered ? Color.accentColor : Color.accentColor.opacity(0.28)
        case .secondary:
            return isHovered ? Color.primary.opacity(0.18) : AppPalette.controlBorder
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let icon {
                    Image(systemName: icon)
                        .font(AppIconMetrics.action)
                }
                if !compact {
                    Text(title)
                        .font(AppTypography.secondaryMedium)
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundColor(foregroundColor)
            .padding(.horizontal, compact ? 7.5 : 9.5)
            .frame(height: AppMetrics.rowActionHeight)
            .background(
                RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                    .fill(fillColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
        }
        .buttonStyle(AppPressButtonStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .help(helpText ?? title)
    }
}

// MARK: - 统一内嵌搜索框（顶栏与面板内共用圆角和高度体系）

struct AppInlineSearchField: View {
    let placeholder: String
    @Binding var text: String
    var trailingSummary: String? = nil

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(AppIconMetrics.toolbar)
                .foregroundColor(.secondary.opacity(0.85))
            TextField(
                placeholder,
                text: $text,
                prompt: Text(placeholder).foregroundColor(.secondary.opacity(0.75))
            )
            .textFieldStyle(.plain)
            .font(AppTypography.body)
            .foregroundColor(.primary)
            .onExitCommand { text = "" }

            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(AppIconMetrics.toolbar)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索".localized)
            }

            if let trailingSummary, !trailingSummary.isEmpty {
                Text(verbatim: trailingSummary)
                    .font(AppTypography.meta)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(AppPalette.subtleFill)
        .clipShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                .strokeBorder(AppPalette.hairline, lineWidth: 1)
        )
    }
}
