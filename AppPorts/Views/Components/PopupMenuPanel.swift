import AppKit
import SwiftUI

/// 自定义下拉浮层。
///
/// 为什么不用 SwiftUI 现成的手段：
/// - `.overlay` 溢出父视图 bounds 的部分**能画出来、能触发 hover，但不参与
///   点击命中**，所以自绘卡片会点不到，点击还会穿透到背后的行。
/// - `.popover` 是独立窗口所以能点，但它会加固定间距、画出指向按钮的尖角，
///   下方空间不足时还会自己翻到上方，三样都改不了。
///
/// 所以用无边框面板自己画：位置自己算，背景全透明，内容完全由 SwiftUI 提供。
@MainActor
final class PopupMenuPanel {
    static let shared = PopupMenuPanel()

    private var panel: NSPanel?
    private var outsideClickMonitor: Any?
    /// 锚点在屏幕上的位置。点它自己不收起，交给按钮做开关。
    private var anchorScreenRect: NSRect?

    /// 在 `anchor` 下方右对齐展开；只有下方真的放不下才向上。
    func present<Content: View>(_ content: Content, below anchor: NSView,
                                gap: CGFloat = 4, onDismiss: (() -> Void)? = nil) {
        dismiss()
        guard let hostWindow = anchor.window else { return }

        let hosting = NSHostingView(rootView: content)
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return }

        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        // 非激活面板默认不跟踪鼠标移动，SwiftUI 的 onHover 就不会触发。
        panel.acceptsMouseMovedEvents = true
        panel.contentView = hosting

        let anchorInWindow = anchor.convert(anchor.bounds, to: nil)
        let onScreen = hostWindow.convertToScreen(anchorInWindow)
        var origin = NSPoint(x: onScreen.maxX - size.width, y: onScreen.minY - size.height - gap)
        if let visible = (hostWindow.screen ?? NSScreen.main)?.visibleFrame,
           origin.y < visible.minY - 1 {
            // 下方确实放不下时才翻到上方。
            origin.y = onScreen.maxY + gap
        }
        panel.setFrameOrigin(origin)
        hostWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        self.panel = panel
        self.anchorScreenRect = onScreen

        // 点面板外面就收起。用本地事件监听比 resignKey 稳，
        // 面板是非激活的，不会抢走键盘焦点。
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.window !== panel {
                // 点在锚点按钮上时不收起，让按钮自己做开关，否则会「关了又开」。
                if let host = panel.parent, event.window === host,
                   let anchorRect = self.anchorScreenRect,
                   anchorRect.contains(host.convertPoint(toScreen: event.locationInWindow)) {
                    return event
                }
                self.dismiss()
                onDismiss?()
            }
            return event
        }
    }

    func dismiss() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        anchorScreenRect = nil
    }

    var isPresenting: Bool { panel != nil }
}

/// 引用盒持有一份弱引用锚点视图，避免在滚动首帧通过 DispatchQueue + @State 触发第二次重排。
final class PopupAnchorBox: ObservableObject {
    weak var view: NSView?
}

/// 把锚点按钮的 NSView 暴露给 SwiftUI，用来定位浮层。
struct PopupMenuAnchor: NSViewRepresentable, Equatable {
    let box: PopupAnchorBox

    static func == (lhs: PopupMenuAnchor, rhs: PopupMenuAnchor) -> Bool {
        lhs.box === rhs.box
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}
