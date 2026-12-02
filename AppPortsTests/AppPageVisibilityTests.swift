import AppKit
import SwiftUI
import XCTest
@testable import AppPorts

@MainActor
final class AppPageVisibilityTests: XCTestCase {
    private final class PageState: ObservableObject {
        @Published var isActive = true
    }

    private struct HarnessView: View {
        @ObservedObject var state: PageState

        var body: some View {
            ZStack(alignment: .topLeading) {
                if !state.isActive {
                    ScrollView {
                        VStack(alignment: .leading) {
                            Text("Settings Placeholder")
                                .padding()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                List(0..<30, id: \.self) { index in
                    Text("App \(index)")
                        .help("AppTooltip-\(index).app")
                }
                .modifier(AppPageVisibility(isActive: state.isActive))
            }
            .frame(width: 420, height: 260)
        }
    }

    func testHiddenPageMovesListTooltipTrackingAreasOutsideWindowAndPreservesScrollPosition() throws {
        let state = PageState()
        let host = NSHostingView(rootView: HarnessView(state: state))
        let windowBounds = NSRect(x: 0, y: 0, width: 420, height: 260)
        let window = NSWindow(
            contentRect: windowBounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        pumpRunLoop()

        let listScrollView = try XCTUnwrap(findListScrollView(in: host))
        let originalScrollViewID = ObjectIdentifier(listScrollView)
        listScrollView.contentView.scroll(to: NSPoint(x: 0, y: 200))
        listScrollView.reflectScrolledClipView(listScrollView.contentView)
        pumpRunLoop()

        XCTAssertEqual(listScrollView.contentView.bounds.origin.y, 200, accuracy: 1.0)
        XCTAssertGreaterThan(
            listCellTooltipAreasIntersecting(windowBounds, in: host),
            0,
            "激活页列表单元格应具有窗口内的悬停提示追踪区"
        )

        state.isActive = false
        pumpRunLoop()

        XCTAssertEqual(
            listCellTooltipAreasIntersecting(windowBounds, in: host),
            0,
            "隐藏页列表单元格的悬停提示追踪区不应留在窗口可见区域内"
        )
        XCTAssertEqual(listScrollView.contentView.bounds.origin.y, 200, accuracy: 1.0)

        state.isActive = true
        pumpRunLoop()

        let restoredScrollView = try XCTUnwrap(findListScrollView(in: host))
        XCTAssertEqual(ObjectIdentifier(restoredScrollView), originalScrollViewID)
        XCTAssertEqual(restoredScrollView.contentView.bounds.origin.y, 200, accuracy: 1.0)
        XCTAssertGreaterThan(listCellTooltipAreasIntersecting(windowBounds, in: host), 0)
    }

    private func pumpRunLoop() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }

    private func findListScrollView(in root: NSView) -> NSScrollView? {
        if let scrollView = root as? NSScrollView,
           NSStringFromClass(type(of: scrollView)).contains("List") {
            return scrollView
        }
        for subview in root.subviews {
            if let found = findListScrollView(in: subview) {
                return found
            }
        }
        return nil
    }

    private func listCellTooltipAreasIntersecting(_ windowBounds: NSRect, in root: NSView) -> Int {
        var count = 0
        func walk(_ view: NSView) {
            if view.isHiddenOrHasHiddenAncestor { return }
            let className = NSStringFromClass(type(of: view))
            if className.contains("CellHostingView") {
                for area in view.trackingAreas {
                    let ownerName = area.owner.map { NSStringFromClass(type(of: $0)) } ?? ""
                    if ownerName.contains("Tooltip") {
                        let rectInWindow = view.convert(area.rect, to: nil)
                        if rectInWindow.intersects(windowBounds) {
                            count += 1
                        }
                    }
                }
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        walk(root)
        return count
    }
}
