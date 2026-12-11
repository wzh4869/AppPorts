import SwiftUI

/// Shared motion for navigation and small control feedback; list layout stays unanimated.
enum AppMotion {
    static let interaction = Animation.spring(response: 0.28, dampingFraction: 0.82)
    /// Liquid Glass indicator glide across segments and sidebar items.
    static let liquidSlide = Animation.spring(response: 0.34, dampingFraction: 0.78, blendDuration: 0.12)
    /// Transient droplet meniscus swell and settle when a Liquid Glass indicator starts/ends sliding.
    static let liquidDroplet = Animation.spring(response: 0.24, dampingFraction: 0.70)
    /// Responsive clear-glass row selection, deselection, and floating action capsule feedback.
    static let rowSelection = Animation.spring(response: 0.24, dampingFraction: 0.86)
    /// Smooth content settle when switching between mounted workspace panes (`本地 | 外部` and tabs).
    static let pageTransition = Animation.spring(response: 0.30, dampingFraction: 0.86)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entranceProgress: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .opacity(isActive ? (reduceMotion ? 1 : (0.42 + 0.58 * Double(entranceProgress))) : 0)
            .offset(y: isActive && !reduceMotion ? (1.0 - entranceProgress) * 6 : 0)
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
            .onChange(of: isActive) { active in
                guard active, !reduceMotion else {
                    var reset = Transaction()
                    reset.animation = nil
                    withTransaction(reset) {
                        entranceProgress = 1
                    }
                    return
                }
                var start = Transaction()
                start.animation = nil
                withTransaction(start) {
                    entranceProgress = 0
                }
                withAnimation(AppMotion.pageTransition) {
                    entranceProgress = 1
                }
            }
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
