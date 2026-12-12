import AppKit
import SwiftUI

// MARK: - 顶栏左置大热区液态玻璃分段视图切换器（带连续滑动水滴透镜动画）

struct AppSegmentedPillOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var icon: String? = nil
    var count: Int? = nil
    var attentionLevel: LaunchReadinessChecker.Item.Level? = nil
    var help: String? = nil
    var shortcutKey: KeyEquivalent? = nil
    var shortcutLabel: String? = nil
    var isDisabled: Bool = false

    var id: Value { value }
}

private struct AppSegmentFramesKey<Value: Hashable>: PreferenceKey {
    static var defaultValue: [Value: CGRect] { [:] }

    static func reduce(value: inout [Value: CGRect], nextValue: () -> [Value: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct AppSegmentedPillPicker<Value: Hashable>: View {
    let options: [AppSegmentedPillOption<Value>]
    @Binding var selection: Value
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle
    @State private var hoveredID: Value?
    @State private var segmentFrames: [Value: CGRect] = [:]
    @State private var dropletEnergy: CGFloat = 0
    @State private var isDragging = false
    @State private var settleTask: Task<Void, Never>?
    @State private var coordinateSpaceName = "AppSegmentedPillTrack-\(UUID().uuidString)"

    private var segmentMinWidth: CGFloat {
        options.count <= 2 ? 88 : 78
    }

    var body: some View {
        let activeFrame = segmentFrames[selection]

        HStack(spacing: 3) {
            ForEach(options) { option in
                segmentButton(for: option, hasMeasuredActiveFrame: activeFrame != nil)
            }
        }
        .padding(3)
        .frame(height: AppMetrics.segmentedPickerHeight)
        .background(alignment: .topLeading) {
            if let rect = activeFrame {
                let energy = reduceMotion ? 0 : dropletEnergy
                AppLiquidGlassSlidingThumb(style: .segmentedTrack, dropletEnergy: energy)
                    .frame(width: rect.width, height: rect.height)
                    .scaleEffect(
                        x: 1.0 + 0.028 * energy,
                        y: 1.0 + 0.13 * energy
                    )
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: coordinateSpaceName)
        .onPreferenceChange(AppSegmentFramesKey<Value>.self) { frames in
            segmentFrames = frames
        }
        .appLiquidGlassCapsule(interactive: false)
        .simultaneousGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named(coordinateSpaceName))
                .onChanged { gesture in
                    handleDragChanged(at: gesture.location)
                }
                .onEnded { _ in
                    handleDragEnded()
                }
        )
        .onChange(of: selection) { _ in
            guard !isDragging else { return }
            triggerDropletGlidePulse()
        }
        .onDisappear {
            settleTask?.cancel()
            settleTask = nil
        }
        .fixedSize()
    }

    @ViewBuilder
    private func segmentButton(
        for option: AppSegmentedPillOption<Value>,
        hasMeasuredActiveFrame: Bool
    ) -> some View {
        let isDisabled = option.isDisabled
        let isSelected = selection == option.value
        let isHovered = !isDisabled && hoveredID == option.value
        let baseHelp = option.help ?? option.title
        let tooltip = option.shortcutLabel.map { "\(baseHelp) (\($0))" } ?? baseHelp

        let button = Button {
            guard !isDisabled else { return }
            selectOption(option.value)
        } label: {
            HStack(spacing: 6) {
                if let icon = option.icon {
                    Image(systemName: icon)
                        .font(isSelected ? AppIconMetrics.toolbarSemibold : AppIconMetrics.toolbar)
                        .foregroundColor(
                            isDisabled
                                ? .secondary.opacity(0.42)
                                : (isSelected ? glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle) : (isHovered ? .primary : .secondary))
                        )
                }
                Text(option.title)
                    .font(isSelected ? AppTypography.cardTitle : AppTypography.rowTitle)
                    .foregroundColor(
                        isDisabled
                            ? .secondary.opacity(0.42)
                            : (isSelected ? .primary : (isHovered ? .primary.opacity(0.88) : .secondary))
                    )
                    .lineLimit(1)
                if let attentionLevel = option.attentionLevel, !isSelected {
                    PermissionAttentionDot(level: attentionLevel)
                }
                if let count = option.count {
                    Text(count, format: .number)
                        .font(AppTypography.captionSemibold)
                        .monospacedDigit()
                        .foregroundColor(isDisabled ? .secondary.opacity(0.42) : (isSelected ? .primary.opacity(0.86) : .secondary))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(
                                    isSelected
                                        ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08)
                                        : Color.primary.opacity(0.05)
                                )
                        )
                }
            }
            .padding(.horizontal, 14)
            .frame(minWidth: segmentMinWidth, minHeight: AppMetrics.segmentedPickerHeight - 6)
            .background {
                if !hasMeasuredActiveFrame && isSelected {
                    AppLiquidGlassSlidingThumb(style: .segmentedTrack, dropletEnergy: 0)
                } else if !isDisabled && !isSelected && isHovered {
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.035))
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: AppSegmentFramesKey<Value>.self,
                        value: [option.value: proxy.frame(in: .named(coordinateSpaceName))]
                    )
                }
            )
            .contentShape(Capsule())
        }
        .buttonStyle(AppPressButtonStyle())
        .disabled(isDisabled)
        .onHover { hovering in
            guard !isDisabled else {
                if hoveredID == option.value { hoveredID = nil }
                return
            }
            hoveredID = hovering ? option.value : (hoveredID == option.value ? nil : hoveredID)
        }
        .help(tooltip)
        .accessibilityAddTraits(isSelected ? .isSelected : [])

        if !isDisabled, let key = option.shortcutKey {
            button.keyboardShortcut(key, modifiers: .command)
        } else {
            button
        }
    }

    private func selectOption(_ target: Value) {
        guard selection != target else { return }
        if reduceMotion {
            selection = target
        } else {
            withAnimation(AppMotion.liquidSlide) {
                selection = target
            }
        }
    }

    private func triggerDropletGlidePulse() {
        guard !reduceMotion else {
            dropletEnergy = 0
            return
        }
        settleTask?.cancel()
        withAnimation(AppMotion.liquidDroplet) {
            dropletEnergy = 1
        }
        settleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 185_000_000)
            guard !Task.isCancelled, !isDragging else { return }
            withAnimation(AppMotion.liquidSlide) {
                dropletEnergy = 0
            }
        }
    }

    private func handleDragChanged(at location: CGPoint) {
        let enabledOptions = options.filter { !$0.isDisabled }
        guard enabledOptions.count > 1 else { return }
        if !isDragging {
            isDragging = true
            settleTask?.cancel()
            if !reduceMotion {
                withAnimation(AppMotion.liquidDroplet) {
                    dropletEnergy = 1
                }
            }
        }
        guard !segmentFrames.isEmpty else { return }
        let hitOption = enabledOptions.min { lhs, rhs in
            let lhsMid = segmentFrames[lhs.value]?.midX ?? .greatestFiniteMagnitude
            let rhsMid = segmentFrames[rhs.value]?.midX ?? .greatestFiniteMagnitude
            return abs(lhsMid - location.x) < abs(rhsMid - location.x)
        }
        if let target = hitOption?.value, target != selection {
            selectOption(target)
        }
    }

    private func handleDragEnded() {
        isDragging = false
        guard !reduceMotion else {
            dropletEnergy = 0
            return
        }
        withAnimation(AppMotion.liquidSlide) {
            dropletEnergy = 0
        }
    }
}

// MARK: - 顶栏与嵌入式工具栏统一液态玻璃胶囊按钮（34pt / 13pt Medium）

struct AppToolbarCapsuleButtonStyle: ButtonStyle {
    var isAccent = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle
    @State private var isHovered = false

    private var usesClassicSolidAccent: Bool {
        visualStyle == .classic && isAccent && isEnabled
    }

    private var foregroundColor: Color {
        guard isEnabled else { return .secondary.opacity(0.48) }
        if usesClassicSolidAccent { return glassTheme.primaryCTAForeground(for: colorScheme, visualStyle: .classic) }
        if isAccent { return glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle) }
        return isHovered ? .primary : .secondary
    }

    func makeBody(configuration: Configuration) -> some View {
        styledSurface(
            configuration.label
                .font(AppTypography.bodyMedium)
                .foregroundColor(foregroundColor)
                .padding(.horizontal, 13)
                .frame(height: AppMetrics.toolbarControlHeight)
        )
        .opacity(isEnabled && configuration.isPressed ? 0.86 : 1)
        .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.975 : 1)
        .animation(reduceMotion ? nil : AppMotion.interaction, value: configuration.isPressed)
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private func styledSurface<Content: View>(_ content: Content) -> some View {
        if usesClassicSolidAccent {
            content
                .background(Capsule().fill(glassTheme.classicPrimaryButtonFill(for: colorScheme, isHovered: isHovered)))
                .overlay(
                    Capsule()
                        .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06), lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.08), radius: 2.5, x: 0, y: 1)
        } else {
            content
                .appLiquidGlassCapsule(
                    tint: isAccent ? .accentColor : nil,
                    interactive: true,
                    isHovered: isHovered,
                    isEnabled: isEnabled
                )
        }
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    private var isClassicSolidPrimary: Bool {
        visualStyle == .classic && role == .primary && isEnabled
    }

    private var foregroundColor: Color {
        guard isEnabled else { return .secondary.opacity(0.5) }
        switch role {
        case .primary:
            if isClassicSolidPrimary {
                return glassTheme.primaryCTAForeground(for: colorScheme, visualStyle: .classic)
            }
            return isHovered
                ? glassTheme.solidAccentForeground(for: colorScheme)
                : glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle)
        case .secondary:
            return .primary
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
            .padding(.horizontal, compact ? 8.5 : 11)
            .frame(height: AppMetrics.rowActionHeight)
            .appVectorGlassCapsule(
                tint: role == .primary ? .accentColor : nil,
                isProminent: isClassicSolidPrimary || (role == .primary && isHovered && isEnabled),
                isHovered: isHovered,
                isEnabled: isEnabled
            )
            .contentShape(Capsule())
        }
        .buttonStyle(AppPressButtonStyle())
        .onScrollAwareHover { if isHovered != $0 { isHovered = $0 } }
        .accessibilityLabel(title)
        .help(helpText ?? title)
    }
}

// MARK: - 统一内嵌液态玻璃搜索框（顶栏与面板内共用胶囊规格）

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
        .padding(.horizontal, 12)
        .frame(height: 32)
        .appLiquidGlassCapsule(interactive: false)
    }
}
