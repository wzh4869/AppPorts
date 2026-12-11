import SwiftUI

enum AppDialogTypography {
    static let title = AppTypography.sheetTitle
    static let body = AppTypography.body
}

// MARK: - 独立浮层面板与模态弹窗的真实液态玻璃表面

struct AppLiquidGlassFloatingPanelModifier: ViewModifier {
    var cornerRadius: CGFloat = 12

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(shape.fill(AppSurfaceColors.content))
                .overlay(shape.strokeBorder(AppPalette.controlBorder, lineWidth: 1))
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: shape)
                .overlay(
                    shape.inset(by: 0.5).strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.28 : 0.88),
                                Color.white.opacity(colorScheme == .dark ? 0.08 : 0.28),
                                Color.white.opacity(colorScheme == .dark ? 0.18 : 0.54)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.85
                    )
                    .allowsHitTesting(false)
                )
                .overlay(
                    shape.strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.085),
                        lineWidth: 0.65
                    )
                    .allowsHitTesting(false)
                )
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.regularMaterial)
                        shape.fill(
                            colorScheme == .dark
                                ? Color.white.opacity(0.05)
                                : Color.white.opacity(0.58)
                        )
                    }
                }
                .clipShape(shape)
                .overlay(
                    shape.inset(by: 0.5).strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.26 : 0.86),
                                Color.white.opacity(colorScheme == .dark ? 0.07 : 0.28),
                                Color.white.opacity(colorScheme == .dark ? 0.16 : 0.52)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.85
                    )
                    .allowsHitTesting(false)
                )
                .overlay(
                    shape.strokeBorder(
                        colorScheme == .dark ? Color.black.opacity(0.38) : Color.black.opacity(0.085),
                        lineWidth: 0.65
                    )
                    .allowsHitTesting(false)
                )
        }
    }
}

// MARK: - 统一空状态视图

struct AppEmptyStateView<Actions: View>: View {
    let icon: String
    let title: String
    var detail: String? = nil
    @ViewBuilder var actions: Actions

    init(
        icon: String,
        title: String,
        detail: String? = nil,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.icon = icon
        self.title = title
        self.detail = detail
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundColor(.secondary.opacity(0.55))

            VStack(spacing: 4) {
                Text(title)
                    .font(AppTypography.rowTitle)
                    .foregroundColor(.secondary)

                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(AppTypography.secondary)
                        .foregroundColor(.secondary.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
            }

            actions
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    func appDialogTypography() -> some View {
        font(AppDialogTypography.body)
            .controlSize(.regular)
    }

    func appLiquidGlassFloatingPanel(cornerRadius: CGFloat = 12) -> some View {
        modifier(AppLiquidGlassFloatingPanelModifier(cornerRadius: cornerRadius))
    }
}
