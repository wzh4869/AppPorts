import SwiftUI

struct PermissionAttentionDot: View {
    let level: LaunchReadinessChecker.Item.Level?

    var body: some View {
        if level == .failed || level == .warning {
            Circle()
                .fill(AppPalette.danger)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
    }
}

struct PermissionSettingsButton: View {
    let level: LaunchReadinessChecker.Item.Level?
    let attentionText: String
    var isSelected = false
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    var body: some View {
        Button {
            if reduceMotion {
                action()
            } else {
                withAnimation(AppMotion.liquidSlide) {
                    action()
                }
            }
        } label: {
            Label("设置".localized, systemImage: "gearshape")
                .labelStyle(.iconOnly)
                .font(AppIconMetrics.sidebar)
                .foregroundColor(isSelected ? glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle) : (isHovered ? .primary : .secondary))
                .frame(width: 32, height: 30)
                .background {
                    if isSelected {
                        AppLiquidGlassSlidingThumb(style: .sidebarNavigation, cornerRadius: 8, dropletEnergy: 0)
                    } else if isHovered {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    PermissionAttentionDot(level: level).padding(4)
                }
        }
        .buttonStyle(AppPressButtonStyle())
        .onHover { isHovered = $0 }
        .keyboardShortcut(",", modifiers: .command)
        .accessibilityValue(attentionText)
        .help(helpText)
    }

    private var helpText: String {
        let title = "设置".localized + " (⌘,)"
        return attentionText.isEmpty ? title : title + " · " + attentionText
    }
}

struct SidebarAppearanceButton: View {
    @Binding var appAppearance: String
    let appearanceTitle: String

    @State private var isHovered = false

    private var symbolName: String {
        switch appAppearance {
        case "dark": return "moon"
        case "light": return "sun.max"
        default: return "circle.lefthalf.filled"
        }
    }

    var body: some View {
        Button {
            switch appAppearance {
            case "system": appAppearance = "light"
            case "light": appAppearance = "dark"
            default: appAppearance = "system"
            }
        } label: {
            Image(systemName: symbolName)
                .font(AppIconMetrics.sidebar)
                .foregroundColor(isHovered ? .primary : .secondary)
                .frame(width: 32, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.055) : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("外观".localized + " · " + appearanceTitle)
        .accessibilityLabel("外观".localized)
        .accessibilityValue(appearanceTitle)
    }
}

/// 侧栏底部快捷液态玻璃主题切换菜单（与设置页共享 `@AppStorage` 状态）。
struct SidebarGlassThemeButton: View {
    @AppStorage(AppGlassTheme.defaultsKey) private var selectedThemeRaw = AppGlassTheme.blue.rawValue
    @AppStorage(AppVisualStyle.defaultsKey) private var visualStyleRaw = AppVisualStyle.defaultStyle.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appVisualStyle) private var visualStyle
    @State private var isHovered = false

    private var currentTheme: AppGlassTheme {
        AppGlassTheme(rawValue: selectedThemeRaw) ?? .blue
    }

    private var currentVisualStyle: AppVisualStyle {
        (AppVisualStyle(rawValue: visualStyleRaw) ?? AppVisualStyle.defaultStyle).effective
    }

    var body: some View {
        Menu {
            ForEach(AppGlassTheme.allCases) { theme in
                Button {
                    if reduceMotion {
                        selectedThemeRaw = theme.rawValue
                    } else {
                        withAnimation(AppMotion.interaction) {
                            selectedThemeRaw = theme.rawValue
                        }
                    }
                } label: {
                    if theme == currentTheme {
                        Label(theme.localizedTitle, systemImage: "checkmark")
                    } else {
                        Text(theme.localizedTitle)
                    }
                }
            }
            Divider()
            ForEach(AppVisualStyle.allCases) { style in
                let isDisabled = style == .liquidGlass && !AppVisualStyle.supportsLiquidGlass
                Button {
                    guard !isDisabled else { return }
                    if reduceMotion {
                        visualStyleRaw = style.rawValue
                    } else {
                        withAnimation(AppMotion.interaction) {
                            visualStyleRaw = style.rawValue
                        }
                    }
                } label: {
                    if style == currentVisualStyle {
                        Label(style.localizedTitle, systemImage: "checkmark")
                    } else {
                        Text(style.localizedTitle)
                    }
                }
                .disabled(isDisabled)
            }
            if !AppVisualStyle.supportsLiquidGlass {
                Text("仅支持 macOS 26 及以上系统。".localized)
            }
        } label: {
            ZStack {
                Circle()
                    .fill(
                        currentTheme == .clear
                            ? (colorScheme == .dark ? Color.white.opacity(0.28) : Color.white.opacity(0.92))
                            : currentTheme.swatchColor(for: visualStyle)
                    )
                    .frame(width: 13, height: 13)
                Circle()
                    .strokeBorder(
                        currentTheme == .clear
                            ? Color.primary.opacity(colorScheme == .dark ? 0.45 : 0.28)
                            : Color.primary.opacity(0.14),
                        lineWidth: 1
                    )
                    .frame(width: 13, height: 13)
            }
            .frame(width: 32, height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.055) : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help("液态玻璃主题".localized + " · " + currentTheme.localizedTitle)
        .accessibilityLabel("液态玻璃主题".localized)
        .accessibilityValue(currentTheme.localizedTitle)
    }
}

struct PermissionCheckButton: View {
    let level: LaunchReadinessChecker.Item.Level?
    let attentionText: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            PermissionAttentionDot(level: level)
            Button("检查".localized, action: action)
                .accessibilityValue(attentionText)
        }
        .help(attentionText)
    }
}
