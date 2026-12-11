import SwiftUI

struct PermissionAttentionDot: View {
    let level: LaunchReadinessChecker.Item.Level?

    var body: some View {
        if level == .failed || level == .warning {
            Circle()
                .fill(level == .failed ? Color.red : Color.orange)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                .foregroundColor(isSelected ? .accentColor : (isHovered ? .primary : .secondary))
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
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.05) : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("外观".localized + " · " + appearanceTitle)
        .accessibilityLabel("外观".localized)
        .accessibilityValue(appearanceTitle)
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
