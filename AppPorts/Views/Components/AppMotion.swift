import SwiftUI

/// Shared motion for navigation and small control feedback; list layout stays unanimated.
enum AppMotion {
    static let interaction = Animation.spring(response: 0.28, dampingFraction: 0.82)
    /// Liquid Glass indicator glide across segments and sidebar items.
    static let liquidSlide = Animation.spring(response: 0.34, dampingFraction: 0.78, blendDuration: 0.12)
    /// Transient droplet meniscus swell and settle when a Liquid Glass indicator starts/ends sliding.
    static let liquidDroplet = Animation.spring(response: 0.24, dampingFraction: 0.70)
}

private struct IsPageActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var isPageActive: Bool {
        get { self[IsPageActiveKey.self] }
        set { self[IsPageActiveKey.self] = newValue }
    }
}

struct AppPageVisibility: ViewModifier {
    static let hiddenTooltipIsolationOffset: CGFloat = 100_000

    let isActive: Bool
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transaction { $0.animation = nil }
            .opacity(isActive ? 1 : 0)
            // Keep hidden pages mounted to preserve scroll position and state,
            // while shifting their AppKit platform views (such as List cells'
            // DynamicTooltipManager tracking areas) outside the window bounds so
            // .help(...) tooltips cannot bleed through onto the active page.
            .offset(
                x: isActive ? 0 : Self.hiddenTooltipIsolationOffset,
                y: isActive ? 0 : Self.hiddenTooltipIsolationOffset
            )
            .clipped()
            .zIndex(isActive ? 1 : -1)
            .allowsHitTesting(isActive)
            .accessibilityHidden(!isActive)
            .environment(\.isPageActive, isActive)
    }
}

struct AppPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled && configuration.isPressed ? 0.8 : 1)
            .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.97 : 1)
            .animation(reduceMotion ? nil : AppMotion.interaction, value: configuration.isPressed)
    }
}
