import SwiftUI
import AppKit

/// Capture the existing path identity once; List reads IDs repeatedly while scrolling.
struct AppListEntry: Identifiable {
    let id: String
    let app: AppItem
    let index: Int

    init(app: AppItem, index: Int) { self.id = app.id; self.app = app; self.index = index }
}

/// Shared column widths keep the list header and application rows aligned.
struct AppListColumns<Name: View, Size: View, Actions: View>: View {
    @ViewBuilder var name: Name; @ViewBuilder var size: Size; @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            name.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            size.frame(width: 84, alignment: .trailing)
            actions.frame(width: 28, alignment: .trailing)
        }
    }
}

/// Shared column widths for the App Migration table (`名称 | 状态 | 大小 | 操作`).
struct AppMigrationListColumns<Name: View, Status: View, Size: View, Actions: View>: View {
    @ViewBuilder var name: Name; @ViewBuilder var status: Status; @ViewBuilder var size: Size; @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            name.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            status.frame(width: 108, alignment: .leading)
            size.frame(width: 84, alignment: .trailing)
            actions.frame(width: 28, alignment: .trailing)
        }
    }
}

/// Shared column widths for the Tool Directories table (`名称 | 大小 | 说明与更多操作`).
struct ToolDirListColumns<Name: View, Size: View, Actions: View>: View {
    @ViewBuilder var name: Name; @ViewBuilder var size: Size; @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            name.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            size.frame(width: 84, alignment: .trailing)
            actions.frame(width: 56, alignment: .trailing)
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
                    .offset(x: -6)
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

/// Hover updates stay within the row so scrolling cannot invalidate and sort lists.
struct AppListRowAppearance: ViewModifier {
    let isSelected: Bool
    var index: Int = 0
    var showsTopDivider: Bool = false
    var cornerRadius: CGFloat = 11
    var horizontalInset: CGFloat = 4
    var verticalInset: CGFloat = 1.5
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .listRowBackground(AppRowSelectionBackground(
                isSelected: isSelected, isHovered: isHovered,
                cornerRadius: cornerRadius, horizontalInset: horizontalInset, verticalInset: verticalInset
            ))
            .onScrollAwareHover { hovering in if isHovered != hovering { isHovered = hovering } }
    }
}

/// Suppresses AppKit's opaque blue table selection bar, measures table column insets once at table level,
/// and adds click-to-deselect, empty-area clear, and Esc clear.
struct AppListSelectionAppearance: NSViewRepresentable {
    var onClearSelection: (() -> Void)? = nil
    var rowContentHorizontalInset: CGFloat = 16
    @Environment(\.appTableInsetsReporter) private var insetsReporter

    func makeNSView(context: Context) -> SelectionView {
        let view = SelectionView()
        view.onClearSelection = onClearSelection
        view.insetsReporter = insetsReporter
        view.rowContentHorizontalInset = rowContentHorizontalInset
        return view
    }

    func updateNSView(_ nsView: SelectionView, context: Context) {
        nsView.onClearSelection = onClearSelection
        nsView.insetsReporter = insetsReporter
        if nsView.rowContentHorizontalInset != rowContentHorizontalInset {
            nsView.rowContentHorizontalInset = rowContentHorizontalInset
            nsView.resetMeasuredInsets()
        }
        nsView.updateSelectionAppearance()
    }

    final class SelectionView: NSView {
        var onClearSelection: (() -> Void)?
        var insetsReporter: AppTableInsetsReporter?
        var rowContentHorizontalInset: CGFloat = 16
        private weak var configuredTable: NSTableView?
        private var updateScheduled = false
        private var eventMonitor: Any?
        private var frameObservers: [NSObjectProtocol] = []
        private var rewroteCommandEventNumber: Int?
        private var lastReportedInsets: AppTableColumnInsets?
        private var lastMeasuredSignature: (tableWidth: CGFloat, scrollWidth: CGFloat, hasRow: Bool)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                configuredTable = nil; removeMonitor(); removeFrameObservers()
            } else {
                installMonitorIfNeeded(); updateSelectionAppearance()
            }
        }

        override func layout() {
            super.layout()
            if configuredTable == nil || configuredTable?.window == nil { updateSelectionAppearance() }
        }

        deinit {
            if let monitor = eventMonitor { NSEvent.removeMonitor(monitor) }
            for observer in frameObservers { NotificationCenter.default.removeObserver(observer) }
        }

        func resetMeasuredInsets() { lastMeasuredSignature = nil; lastReportedInsets = nil }

        func updateSelectionAppearance() {
            if let table = configuredTable, table.window != nil { applyTableAppearance(table, measureInsets: true); return }
            guard window != nil, !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateScheduled = false; self.focusRingType = .none
                if let table = self.findOwningTableView() {
                    self.configuredTable = table
                    self.observeTableFrames(for: table)
                    self.applyTableAppearance(table, measureInsets: true)
                }
            }
        }

        private func applyTableAppearance(_ table: NSTableView, measureInsets: Bool = false) {
            table.focusRingType = .none
            table.allowsEmptySelection = true
            if !table.gridStyleMask.isEmpty { table.gridStyleMask = [] }
            if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
            if table.backgroundColor != .clear { table.backgroundColor = .clear }
            if let scrollView = table.enclosingScrollView, scrollView.drawsBackground { scrollView.drawsBackground = false }
            if measureInsets { reportColumnInsetsIfNeeded(for: table) }
        }

        private func observeTableFrames(for table: NSTableView) {
            removeFrameObservers()
            guard insetsReporter != nil else { return }
            table.postsFrameChangedNotifications = true
            var targets: [NSView] = [table]
            if let contentView = table.enclosingScrollView?.contentView {
                contentView.postsFrameChangedNotifications = true
                targets.append(contentView)
            }
            frameObservers = targets.map { target in
                NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: target, queue: .main) { [weak self, weak table] _ in
                    guard let self, let table else { return }
                    self.reportColumnInsetsIfNeeded(for: table)
                }
            }
        }

        private func removeFrameObservers() {
            for observer in frameObservers { NotificationCenter.default.removeObserver(observer) }
            frameObservers.removeAll()
        }

        private func firstNonGroupRow(in table: NSTableView) -> Int? {
            let limit = min(table.numberOfRows, 16)
            for row in 0..<limit {
                if table.delegate?.tableView?(table, isGroupRow: row) == true { continue }
                if table.rowView(atRow: row, makeIfNecessary: false)?.isGroupRowStyle == true { continue }
                return row
            }
            return nil
        }

        private func reportColumnInsetsIfNeeded(for table: NSTableView) {
            guard let insetsReporter,
                  let scrollView = table.enclosingScrollView,
                  scrollView.bounds.width > 80,
                  table.numberOfColumns > 0 else { return }
            let sampleRow = firstNonGroupRow(in: table)
            let signature = (table.bounds.width, scrollView.bounds.width, sampleRow != nil)
            if let last = lastMeasuredSignature, last == signature, lastReportedInsets != nil { return }
            let baseRect = sampleRow.map { table.frameOfCell(atColumn: 0, row: $0) }
                ?? table.rect(ofColumn: 0).insetBy(dx: table.intercellSpacing.width * 0.5, dy: 0)
            guard baseRect.width > 40 else { return }
            let cellInScroll = scrollView.convert(baseRect, from: table)
            let leading = ((cellInScroll.minX + rowContentHorizontalInset) * 2).rounded() / 2
            let trailing = ((scrollView.bounds.width - cellInScroll.maxX + rowContentHorizontalInset) * 2).rounded() / 2
            guard leading >= 4, leading <= 64, trailing >= 4, trailing <= 64 else { return }
            lastMeasuredSignature = signature
            let next = AppTableColumnInsets(leading: leading, trailing: trailing)
            guard next != lastReportedInsets else { return }
            lastReportedInsets = next
            DispatchQueue.main.async { insetsReporter.report(next) }
        }

        private func findOwningTableView() -> NSTableView? {
            let myRect = convert(bounds, to: nil)
            var candidates: [NSTableView] = []
            var seen = Set<ObjectIdentifier>()
            var ancestor = superview
            for _ in 0..<12 {
                guard let view = ancestor, !(view is NSSplitView) else { break }
                view.focusRingType = .none
                collectTableViews(in: view, seen: &seen, into: &candidates)
                if view === window?.contentView { break }
                ancestor = view.superview
            }
            guard !candidates.isEmpty else { return nil }
            guard myRect.width > 1, myRect.height > 1 else { return candidates.count == 1 ? candidates[0] : nil }
            var bestTable: NSTableView?; var bestArea: CGFloat = 0
            for table in candidates {
                let container = table.enclosingScrollView ?? table
                let overlap = container.convert(container.bounds, to: nil).intersection(myRect)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                if area > bestArea { bestArea = area; bestTable = table }
            }
            return bestTable
        }

        private func collectTableViews(in root: NSView, seen: inout Set<ObjectIdentifier>, into list: inout [NSTableView]) {
            for child in root.subviews where child !== self {
                if child is NSSplitView { continue }
                if let table = child as? NSTableView {
                    if seen.insert(ObjectIdentifier(table)).inserted { list.append(table) }
                    continue
                }
                if let scrollView = child as? NSScrollView, let table = scrollView.documentView as? NSTableView {
                    if seen.insert(ObjectIdentifier(table)).inserted { list.append(table) }
                    continue
                }
                collectTableViews(in: child, seen: &seen, into: &list)
            }
        }

        private func installMonitorIfNeeded() {
            guard eventMonitor == nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .keyDown]) { [weak self] event in
                self?.handleLocalEvent(event) ?? event
            }
        }

        private func removeMonitor() {
            if let monitor = eventMonitor {
                NSEvent.removeMonitor(monitor)
                eventMonitor = nil
            }
            rewroteCommandEventNumber = nil
        }

        private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
            guard let window = self.window, let table = configuredTable, table.window === window,
                  !isHiddenOrHasHiddenAncestor, !table.isHiddenOrHasHiddenAncestor else { return event }
            applyTableAppearance(table)
            let scrollContainer = table.enclosingScrollView ?? table
            let visibleRect = scrollContainer.convert(scrollContainer.bounds, to: nil)
            guard let contentBounds = window.contentView?.bounds, visibleRect.intersects(contentBounds) else { return event }

            switch event.type {
            case .leftMouseUp:
                if let rewrote = rewroteCommandEventNumber, event.eventNumber == rewrote {
                    rewroteCommandEventNumber = nil
                    return eventWithCommand(from: event)
                }
                return event
            case .leftMouseDown:
                rewroteCommandEventNumber = nil
                guard event.window === window, window.attachedSheet == nil, event.clickCount == 1 else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard flags.intersection([.command, .shift, .control, .option]).isEmpty else { return event }
                if let clipView = table.enclosingScrollView?.contentView {
                    guard clipView.bounds.contains(clipView.convert(event.locationInWindow, from: nil)) else { return event }
                } else if !visibleRect.contains(event.locationInWindow) { return event }
                let clickedRow = table.row(at: table.convert(event.locationInWindow, from: nil))
                if clickedRow < 0 {
                    if !table.selectedRowIndexes.isEmpty, !isInteractiveControlHit(at: event.locationInWindow, in: table) {
                        clearSelection(on: table)
                    }
                    return event
                }
                if table.isRowSelected(clickedRow), !isInteractiveControlHit(at: event.locationInWindow, in: table) {
                    rewroteCommandEventNumber = event.eventNumber
                    return eventWithCommand(from: event)
                }
                return event
            case .keyDown:
                guard event.keyCode == 53, event.window === window, window === NSApp.keyWindow,
                      window.attachedSheet == nil, (window.childWindows ?? []).isEmpty else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard flags.intersection([.command, .shift, .control, .option]).isEmpty,
                      !(window.firstResponder is NSTextView), !table.selectedRowIndexes.isEmpty else { return event }
                clearSelection(on: table)
                return nil
            default:
                return event
            }
        }

        private func clearSelection(on table: NSTableView) { table.deselectAll(nil); onClearSelection?() }

        private func eventWithCommand(from event: NSEvent) -> NSEvent {
            NSEvent.mouseEvent(
                with: event.type, location: event.locationInWindow,
                modifierFlags: event.modifierFlags.union(.command), timestamp: event.timestamp,
                windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                clickCount: event.clickCount, pressure: event.pressure
            ) ?? event
        }

        private func isInteractiveControlHit(at windowPoint: NSPoint, in table: NSTableView) -> Bool {
            let hitView = table.hitTest((table.superview ?? table).convert(windowPoint, from: nil))
            var current = hitView
            while let view = current, view !== table {
                if view is NSControl { return true }
                current = view.superview
            }
            guard let hitView, let window = table.window else { return false }
            var axCurrent: Any? = hitView.accessibilityHitTest(window.convertPoint(toScreen: windowPoint))
            for _ in 0..<5 {
                guard let axElement = axCurrent as? NSAccessibilityProtocol else { break }
                if let role = axElement.accessibilityRole() {
                    if [.row, .cell, .table, .outline, .scrollArea, .window].contains(role) { break }
                    if [.button, .popUpButton, .menuButton, .checkBox, .radioButton,
                        .disclosureTriangle, .link, .textField, .comboBox].contains(role) { return true }
                }
                axCurrent = axElement.accessibilityParent()
            }
            return false
        }
    }
}

/// On-demand native Cocoa menu presenter so scrolled list rows don't bridge `Menu` / `NSPopUpButton` per cell.
@MainActor
enum AppRowActionMenu {
    enum Item {
        case action(title: String, isDestructive: Bool = false, isEnabled: Bool = true, handler: @MainActor () -> Void)
        case divider
    }

    static func present(_ items: [Item]) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var lastWasDivider = true
        var addedActions = 0
        for item in items {
            switch item {
            case .divider:
                if !lastWasDivider, addedActions > 0 { menu.addItem(.separator()); lastWasDivider = true }
            case let .action(title, isDestructive, isEnabled, handler):
                let menuItem = ClosureMenuItem(title: title, action: #selector(ClosureMenuItem.perform(_:)), keyEquivalent: "")
                menuItem.isEnabled = isEnabled; menuItem.target = menuItem; menuItem.handler = handler
                if isDestructive {
                    menuItem.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.systemRed])
                }
                menu.addItem(menuItem); lastWasDivider = false; addedActions += 1
            }
        }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        guard !menu.items.isEmpty else { return }
        if let event = NSApp.currentEvent, let view = event.window?.contentView ?? NSApp.keyWindow?.contentView {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}

private final class ClosureMenuItem: NSMenuItem {
    var handler: (@MainActor () -> Void)?
    @objc func perform(_ sender: Any?) {
        let action = handler
        Task { @MainActor in action?() }
    }
}
