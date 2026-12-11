import AppKit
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

    func appMeasureTableColumns() -> some View {
        modifier(AppTableColumnsMeasureModifier())
    }
}

// MARK: - 列表列头与 NSTableView 行内容实时水平像素对齐（纯 AppKit 局部坐标，免疫离屏偏移）

struct AppTableColumnInsets: Equatable {
    let leading: CGFloat
    let trailing: CGFloat
}

private struct AppMeasuredTableColumnInsetsKey: EnvironmentKey {
    static let defaultValue: AppTableColumnInsets? = nil
}

private struct AppTableInsetsReporterKey: EnvironmentKey {
    static let defaultValue: ((AppTableColumnInsets) -> Void)? = nil
}

extension EnvironmentValues {
    var appMeasuredTableColumnInsets: AppTableColumnInsets? {
        get { self[AppMeasuredTableColumnInsetsKey.self] }
        set { self[AppMeasuredTableColumnInsetsKey.self] = newValue }
    }

    var appTableInsetsReporter: ((AppTableColumnInsets) -> Void)? {
        get { self[AppTableInsetsReporterKey.self] }
        set { self[AppTableInsetsReporterKey.self] = newValue }
    }
}

final class AppColumnsSpanMarkerNSView: NSView {
    var onReport: ((AppTableColumnInsets) -> Void)?
    private var lastReported: AppTableColumnInsets?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportIfPossible()
    }

    override func layout() {
        super.layout()
        reportIfPossible()
    }

    private func reportIfPossible() {
        guard window != nil, bounds.width > 40, let onReport else { return }
        var current = superview
        var scrollView: NSScrollView?
        var hops = 0
        while let view = current, hops < 10 {
            if let sv = view as? NSScrollView {
                scrollView = sv
                break
            }
            current = view.superview
            hops += 1
        }
        guard let scrollView, scrollView.bounds.width > 80 else { return }
        // Pure local NSView transform between row columns and enclosing NSScrollView:
        // completely invariant to SwiftUI .offset(x: 100_000) page isolation.
        let rectInScroll = scrollView.convert(bounds, from: self)
        let leading = (rectInScroll.minX * 2).rounded() / 2
        let trailing = ((scrollView.bounds.width - rectInScroll.maxX) * 2).rounded() / 2
        guard leading >= 4, leading <= 64, trailing >= 4, trailing <= 64 else { return }
        let next = AppTableColumnInsets(leading: leading, trailing: trailing)
        guard next != lastReported else { return }
        lastReported = next
        DispatchQueue.main.async {
            onReport(next)
        }
    }
}

private struct AppColumnsSpanMarkerRepresentable: NSViewRepresentable {
    let onReport: ((AppTableColumnInsets) -> Void)?

    func makeNSView(context: Context) -> AppColumnsSpanMarkerNSView {
        let view = AppColumnsSpanMarkerNSView(frame: .zero)
        view.onReport = onReport
        return view
    }

    func updateNSView(_ nsView: AppColumnsSpanMarkerNSView, context: Context) {
        nsView.onReport = onReport
    }
}

private struct AppTableColumnsMeasureModifier: ViewModifier {
    @Environment(\.appTableInsetsReporter) private var reporter

    func body(content: Content) -> some View {
        if let reporter {
            content.background(
                AppColumnsSpanMarkerRepresentable(onReport: reporter)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
        } else {
            content
        }
    }
}

struct AppAlignedTableContainer<Content: View>: View {
    @State private var measuredInsets: AppTableColumnInsets?
    @ViewBuilder let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .environment(\.appMeasuredTableColumnInsets, measuredInsets)
            .environment(\.appTableInsetsReporter) { updated in
                if measuredInsets != updated {
                    measuredInsets = updated
                }
            }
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
                if reduceMotion { onClear() }
                else { withAnimation(AppMotion.rowSelection) { onClear() } }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    Text("取消".localized).font(AppTypography.captionMedium)
                }
                .foregroundColor(isClearHovered ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(isClearHovered ? 0.11 : 0.065)))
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
        if #available(macOS 13.0, *) { Text(text).contentTransition(.numericText()) }
        else { Text(text) }
    }
}
