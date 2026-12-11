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
        HStack(spacing: 12) {
            name.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            size.frame(width: 78, alignment: .trailing)
            actions.frame(width: 28, alignment: .trailing)
        }
    }
}

/// Shared column widths for the Tool Directories table (`名称 | 大小 | 状态 | 操作`).
struct ToolDirListColumns<Name: View, Size: View, Status: View, Actions: View>: View {
    @ViewBuilder var name: Name
    @ViewBuilder var size: Size
    @ViewBuilder var status: Status
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            name.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            size.frame(width: 84, alignment: .trailing)
            status.frame(width: 118, alignment: .trailing)
            actions.frame(width: 156, alignment: .trailing)
        }
    }
}

/// Reusable clickable table column header button with sort direction chevron.
struct AppSortableColumnButton: View {
    let title: String
    let isSelected: Bool
    let ascending: Bool
    var alignment: HorizontalAlignment = .leading
    var showsLeadingDivider: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                if isSelected {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .foregroundColor(isSelected || isHovered ? .primary : .secondary)
            .frame(maxWidth: .infinity, minHeight: AppMetrics.tableHeaderHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressButtonStyle())
        .onHover { isHovered = $0 }
        .overlay(alignment: .leading) {
            if showsLeadingDivider {
                Rectangle()
                    .fill(AppPalette.hairline)
                    .frame(width: 1, height: 14)
                    .offset(x: -10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

/// Shared surface card appearance across workspaces.
struct AppListPanelStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(AppSurfaceColors.content)
            .clipShape(RoundedRectangle(cornerRadius: AppMetrics.panelCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppMetrics.panelCornerRadius, style: .continuous)
                    .strokeBorder(AppPalette.hairline, lineWidth: 1)
            )
    }
}

/// Hover updates stay within the row so scrolling cannot invalidate and sort lists.
struct AppListRowAppearance: ViewModifier {
    let isSelected: Bool
    let index: Int
    @State private var isHovered = false

    private var background: Color {
        if isSelected { return Color.accentColor.opacity(0.14) }
        if isHovered { return Color.primary.opacity(0.045) }
        return AppSurfaceColors.content
    }

    func body(content: Content) -> some View {
        content
            .listRowBackground(
                background.overlay(alignment: .top) {
                    if index > 0 {
                        Divider()
                            .opacity(0.65)
                            .padding(.horizontal, 16)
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
        configuration.label
            .font(AppTypography.secondaryMedium)
            .foregroundColor(isEnabled ? (isSecondary ? .primary : .white) : .secondary.opacity(0.65))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                    .fill(isEnabled && !isSecondary ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                    .strokeBorder(isEnabled && !isSecondary ? Color.accentColor.opacity(0.2) : AppPalette.controlBorder, lineWidth: 1)
            )
            .opacity(isEnabled && configuration.isPressed ? 0.84 : 1)
            .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.98 : 1)
            .animation(reduceMotion ? nil : AppMotion.interaction, value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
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
