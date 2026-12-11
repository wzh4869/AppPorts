import AppKit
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

/// 监听全局 NSScrollView 滚动起止事件，滚动途中命令式冻结悬停状态翻转与 Task 创建，停稳后补发光标停留项。
/// 不使用 `@Published` / `@Environment` 广播布尔值，避免起滚/停滚瞬间同时使全部可见行重绘。
@MainActor
final class ListScrollActivityGate {
    static let shared = ListScrollActivityGate()

    private(set) var isScrolling = false
    private var activeScrollViews: Set<ObjectIdentifier> = []
    private var pendingHovers: [ObjectIdentifier: () -> Void] = [:]
    private var settleWorkItem: DispatchWorkItem?
    private var watchdogWorkItem: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let sv = notification.object as? NSScrollView, sv.window != nil else { return }
            let id = ObjectIdentifier(sv)
            MainActor.assumeIsolated { self?.handleWillStartScroll(id) }
        })
        observers.append(center.addObserver(
            forName: NSScrollView.didLiveScrollNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let sv = notification.object as? NSScrollView, sv.window != nil else { return }
            let id = ObjectIdentifier(sv)
            MainActor.assumeIsolated { self?.handleDidScroll(id) }
        })
        observers.append(center.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let sv = notification.object as? NSScrollView else { return }
            let id = ObjectIdentifier(sv)
            MainActor.assumeIsolated { self?.handleDidEndScroll(id) }
        })
    }

    func handleHover(_ hovering: Bool, token: ScrollHoverToken, apply: @escaping (Bool) -> Void) {
        let key = ObjectIdentifier(token)
        if !hovering {
            pendingHovers.removeValue(forKey: key)
            apply(false)
            return
        }
        if !isScrolling {
            pendingHovers.removeValue(forKey: key)
            apply(true)
        } else {
            pendingHovers[key] = { apply(true) }
        }
    }

    func cancelDeferred(forKey key: ObjectIdentifier) {
        pendingHovers.removeValue(forKey: key)
    }

    private func handleWillStartScroll(_ id: ObjectIdentifier) {
        activeScrollViews.insert(id)
        isScrolling = true
        settleWorkItem?.cancel()
        settleWorkItem = nil
        armWatchdog()
    }

    private func handleDidScroll(_ id: ObjectIdentifier) {
        isScrolling = true
        armWatchdog()
        if activeScrollViews.isEmpty {
            scheduleSettle(after: 0.10)
        }
    }

    private func handleDidEndScroll(_ id: ObjectIdentifier) {
        activeScrollViews.remove(id)
        guard activeScrollViews.isEmpty else { return }
        watchdogWorkItem?.cancel()
        watchdogWorkItem = nil
        scheduleSettle(after: 0.09)
    }

    private func armWatchdog() {
        watchdogWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.activeScrollViews.removeAll()
                self.finishScrolling()
            }
        }
        watchdogWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.60, execute: work)
    }

    private func scheduleSettle(after delay: TimeInterval) {
        settleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.finishScrolling()
            }
        }
        settleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func finishScrolling() {
        settleWorkItem?.cancel()
        settleWorkItem = nil
        watchdogWorkItem?.cancel()
        watchdogWorkItem = nil
        isScrolling = false
        guard !pendingHovers.isEmpty else { return }
        let callbacks = Array(pendingHovers.values)
        pendingHovers.removeAll(keepingCapacity: true)
        for callback in callbacks {
            callback()
        }
    }
}

final class ScrollHoverToken: ObservableObject {
    deinit {
        let key = ObjectIdentifier(self)
        Task { @MainActor in
            ListScrollActivityGate.shared.cancelDeferred(forKey: key)
        }
    }
}

private struct ScrollAwareHoverModifier: ViewModifier {
    let action: (Bool) -> Void
    @StateObject private var token = ScrollHoverToken()

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                ListScrollActivityGate.shared.handleHover(hovering, token: token, apply: action)
            }
            .onDisappear {
                ListScrollActivityGate.shared.cancelDeferred(forKey: ObjectIdentifier(token))
            }
    }
}

extension View {
    /// 滚动期间抑制 hover-enter 状态写入与 Task 派发，滚动停稳后再对当前停留元素补发悬停。
    func onScrollAwareHover(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(ScrollAwareHoverModifier(action: action))
    }
}
