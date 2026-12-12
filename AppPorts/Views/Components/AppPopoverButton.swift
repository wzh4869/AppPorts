import AppKit
import Combine
import SwiftUI

/// 绕开 SwiftUI `.popover` 与系统边框按钮在 macOS 上的追踪态卡死问题，
/// 直接通过受控的 `NSPopover` 管理弹出与重复点击开关。
@MainActor
final class AppPopoverController: NSObject, ObservableObject, NSPopoverDelegate {
    weak var anchorView: NSView?
    private var popover: NSPopover?
    private var hostingController: NSHostingController<AnyView>?
    private var suppressAnchorReopen = false
    private var closeMouseUpMonitor: Any?
    @Published private(set) var isShown = false

    func updateContent(_ rootView: AnyView) {
        if popover?.isShown == true {
            hostingController?.rootView = rootView
        }
    }

    func toggle(preferredEdge: NSRectEdge, content: () -> AnyView) {
        if popover?.isShown == true {
            popover?.performClose(nil)
            return
        }
        if suppressAnchorReopen {
            clearAnchorClickSuppression()
            return
        }
        clearAnchorClickSuppression()

        guard let anchor = anchorView, anchor.window != nil else { return }
        popover?.close()

        let hosting = NSHostingController(rootView: content())
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = hosting

        popover = pop
        hostingController = hosting
        isShown = true
        pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: preferredEdge)
    }

    nonisolated func popoverWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard notification.object as AnyObject? === popover,
                  let event = NSApp.currentEvent,
                  event.type == .leftMouseDown,
                  isMouseInsideAnchor() else { return }
            suppressAnchorReopen = true
            armMouseUpCleanupMonitor()
        }
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard notification.object as AnyObject? === popover else { return }
            isShown = false
            popover = nil
            hostingController = nil
        }
    }

    func closeImmediately() {
        clearAnchorClickSuppression()
        popover?.close()
        popover = nil
        hostingController = nil
        isShown = false
    }

    private func isMouseInsideAnchor() -> Bool {
        guard let anchor = anchorView, let window = anchor.window else { return false }
        let windowRect = anchor.convert(anchor.bounds, to: nil)
        let screenRect = window.convertToScreen(windowRect)
        return screenRect.contains(NSEvent.mouseLocation)
    }

    private func armMouseUpCleanupMonitor() {
        if let closeMouseUpMonitor {
            NSEvent.removeMonitor(closeMouseUpMonitor)
            self.closeMouseUpMonitor = nil
        }
        closeMouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            DispatchQueue.main.async {
                self?.clearAnchorClickSuppression()
            }
            return event
        }
    }

    private func clearAnchorClickSuppression() {
        suppressAnchorReopen = false
        if let closeMouseUpMonitor {
            NSEvent.removeMonitor(closeMouseUpMonitor)
            self.closeMouseUpMonitor = nil
        }
    }
}

private struct AppPopoverAnchorView: NSViewRepresentable {
    @ObservedObject var controller: AppPopoverController
    let content: AnyView

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        controller.anchorView = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        controller.anchorView = nsView
        controller.updateContent(content)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        // N/A: owned by the hosting SwiftUI view lifetime; closed if anchor leaves window.
    }
}

@MainActor
struct AppPopoverButton<Label: View, PopoverContent: View>: View {
    var preferredEdge: NSRectEdge = .maxY
    var isHighlighted: Bool = false
    var help: String? = nil
    var accessibilityLabel: String? = nil
    @ViewBuilder let label: () -> Label
    @ViewBuilder let popoverContent: () -> PopoverContent

    @StateObject private var controller = AppPopoverController()
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    private var isActive: Bool { controller.isShown || isHighlighted }

    private var foregroundColor: Color {
        guard isEnabled else { return .secondary.opacity(0.48) }
        if isActive { return glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle) }
        return isHovered ? .primary : .secondary
    }

    var body: some View {
        let button = Button {
            controller.toggle(preferredEdge: preferredEdge) {
                AnyView(popoverContent())
            }
        } label: {
            label()
                .font(AppTypography.secondaryMedium)
                .foregroundColor(foregroundColor)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .appLiquidGlassCapsule(
                    tint: isActive ? .accentColor : nil,
                    interactive: true,
                    isHovered: isHovered,
                    isEnabled: isEnabled
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .onDisappear { controller.closeImmediately() }
        .background(AppPopoverAnchorView(controller: controller, content: AnyView(popoverContent())))

        if let help, let accessibilityLabel {
            button
                .help(help)
                .accessibilityLabel(accessibilityLabel)
        } else if let help {
            button.help(help)
        } else if let accessibilityLabel {
            button.accessibilityLabel(accessibilityLabel)
        } else {
            button
        }
    }
}

/// 顶栏液态玻璃浮层胶囊按钮，对齐 `ToolbarGlassMenuCapsule` 视觉规格并支持多选浮层保活刷新。
@MainActor
struct ToolbarGlassPopoverCapsule<Label: View, PopoverContent: View>: View {
    var preferredEdge: NSRectEdge = .maxY
    var isHighlighted: Bool = false
    let help: String
    let accessibilityLabel: String
    var accessibilityValue: String? = nil
    @ViewBuilder let label: () -> Label
    @ViewBuilder let popoverContent: () -> PopoverContent

    @StateObject private var controller = AppPopoverController()
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle

    private var isActive: Bool { controller.isShown || isHighlighted }

    private var foregroundColor: Color {
        guard isEnabled else { return .secondary.opacity(0.48) }
        if isActive { return glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle) }
        return isHovered ? .primary : .secondary
    }

    var body: some View {
        let button = Button {
            controller.toggle(preferredEdge: preferredEdge) {
                AnyView(popoverContent())
            }
        } label: {
            label()
                .foregroundColor(foregroundColor)
                .padding(.horizontal, 12)
                .frame(height: AppMetrics.toolbarControlHeight)
                .appLiquidGlassCapsule(
                    tint: isActive ? .accentColor : nil,
                    interactive: true,
                    isHovered: isHovered,
                    isEnabled: isEnabled
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHovered = $0 }
        .onDisappear { controller.closeImmediately() }
        .background(AppPopoverAnchorView(controller: controller, content: AnyView(popoverContent())))
        .help(help)
        .accessibilityLabel(accessibilityLabel)

        if let accessibilityValue {
            button.accessibilityValue(accessibilityValue)
        } else {
            button
        }
    }
}
