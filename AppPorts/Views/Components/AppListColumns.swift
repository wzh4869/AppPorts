import SwiftUI
import AppKit

/// Capture the existing path identity once; List reads IDs repeatedly while scrolling.
struct AppListEntry: Identifiable {
    let id: String
    let app: AppItem
    let index: Int

    init(app: AppItem, index: Int) {
        self.id = app.id
        self.app = app
        self.index = index
    }
}

/// Shared column widths keep the list header and application rows aligned.
struct AppListColumns<Name: View, Size: View, Actions: View>: View {
    @ViewBuilder var name: Name
    @ViewBuilder var size: Size
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            name.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            size.frame(width: 64, alignment: .leading)
            actions.frame(width: 28, alignment: .trailing)
        }
    }
}

struct AppLibraryPane<Content: View>: View {
    @ViewBuilder let content: (_ columnTrailingInset: CGFloat, _ nameLineLimit: Int) -> Content

    var body: some View {
        GeometryReader { pane in
            content(24, pane.size.width < 420 ? 2 : 1)
        }
        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The two application libraries share the same panel appearance.
struct AppListPanelStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(AppSurfaceColors.content)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

struct AppListFooterStyle: ViewModifier {
    var columnTrailingInset: CGFloat?

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            content
        }
        .font(.system(size: 12.5, weight: .medium))
        .controlSize(.regular)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.leading, 12)
        // The native ellipsis ends just inside its action column.
        .padding(.trailing, columnTrailingInset.map { $0 + 4 } ?? 12)
        .padding(.top, 18)
        .padding(.bottom, 10)
        .background(
            LinearGradient(
                stops: [
                    .init(color: AppSurfaceColors.content.opacity(0), location: 0),
                    .init(color: AppSurfaceColors.content.opacity(0.86), location: 0.48),
                    .init(color: AppSurfaceColors.content, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        )
    }
}

/// Hover updates stay within the row so scrolling cannot invalidate and sort both lists.
struct AppListRowAppearance: ViewModifier {
    let isSelected: Bool
    let index: Int
    @State private var isHovered = false

    private var background: Color {
        if isSelected { return Color.accentColor.opacity(0.20) }
        if isHovered { return Color.primary.opacity(0.08) }
        return AppSurfaceColors.content
    }

    func body(content: Content) -> some View {
        content
            .listRowBackground(
                background.overlay(alignment: .top) {
                    if index > 0 {
                        Divider()
                            .padding(.horizontal, 16)
                            .background(AppSurfaceColors.content)
                            .allowsHitTesting(false)
                    }
                }
            )
            .onHover { hovering in
                if isHovered != hovering { isHovered = hovering }
            }
    }
}

/// Disabled primary actions use a neutral surface instead of a faded accent fill.
struct AppListPrimaryButtonStyle: ButtonStyle {
    var isSecondary = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isActivePrimary = isEnabled && !isSecondary
        configuration.label
            .foregroundColor(isEnabled ? (isSecondary ? .primary : .white) : .secondary.opacity(0.75))
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isActivePrimary ? Color.accentColor : AppSurfaceColors.content.opacity(isEnabled ? 0.96 : 0.88))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isActivePrimary
                            ? Color.clear
                            : Color.primary.opacity(isEnabled ? 0.14 : 0.08),
                        lineWidth: 0.75
                    )
            )
            .shadow(
                color: isActivePrimary ? Color.accentColor.opacity(0.22) : Color.black.opacity(isEnabled ? 0.07 : 0.04),
                radius: isActivePrimary ? 6 : 4,
                y: 2
            )
            .opacity(isEnabled && configuration.isPressed ? 0.82 : 1)
            .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.97 : 1)
            .animation(reduceMotion ? nil : AppMotion.interaction, value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// Keep native List keyboard and multiple selection behavior while drawing selection in AppRowView.
struct AppListSelectionAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> SelectionView { SelectionView() }

    func updateNSView(_ nsView: SelectionView, context: Context) {
        nsView.updateSelectionAppearance()
    }

    final class SelectionView: NSView {
        private weak var configuredTable: NSTableView?
        private var updateScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { configuredTable = nil }
            updateSelectionAppearance()
        }

        func updateSelectionAppearance() {
            guard window != nil, configuredTable == nil, !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateScheduled = false
                var ancestor = self.superview
                while let view = ancestor {
                    // AppKit also draws a focus ring around the right-clicked row.
                    view.focusRingType = .none
                    if let table = view as? NSTableView {
                        self.configuredTable = table
                        if table.selectionHighlightStyle != .none {
                            table.selectionHighlightStyle = .none
                        }
                        return
                    }
                    ancestor = view.superview
                }
            }
        }
    }
}
