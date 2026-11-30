//
//  DockIconVisibilityTests.swift
//  AppPortsTests
//

import AppKit
import Foundation
import Testing

@testable import AppPorts

/// 覆盖「最小化后隐藏 Dock 图标」的偏好读写边界。
///
/// 不触碰真实 `NSApp.setActivationPolicy`：那会改变测试进程自己的 Dock 状态，
/// 且在无窗口的测试环境里没有可观察结果。这里只验证偏好的存储契约，
/// 以及开关默认值必须为「关闭」（不改变老用户行为）。
@Suite(.serialized)
struct DockIconVisibilityTests {

    /// 独立偏好域。
    ///
    /// `AppPortsTests` 由 AppPorts.app 托管，直接用 `.standard` 会落到用户真实的
    /// 偏好域：测试里的清理动作会把开发者自己开着的开关值删掉。这里统一用临时
    /// suite，测完整体移除。
    private static let suiteName = "org.appports.tests.dock-icon-visibility"
    private var defaults: UserDefaults { UserDefaults(suiteName: Self.suiteName)! }

    private func clearState() {
        defaults.removePersistentDomain(forName: Self.suiteName)
    }

    @Test("默认关闭，不改变老用户行为")
    func defaultsToDisabled() {
        clearState()
        defer { clearState() }
        #expect(!DockIconVisibilityService.isEnabled(in: defaults))
    }

    @Test("开关写入后即可读回")
    func persistsEnabledState() {
        clearState()
        defer { clearState() }

        defaults.set(true, forKey: DockIconVisibilityService.hideWhenMinimizedKey)
        #expect(DockIconVisibilityService.isEnabled(in: defaults))

        defaults.set(false, forKey: DockIconVisibilityService.hideWhenMinimizedKey)
        #expect(!DockIconVisibilityService.isEnabled(in: defaults))
    }

    @Test("键名稳定，避免升级后偏好丢失")
    func keyNameIsStable() {
        #expect(DockIconVisibilityService.hideWhenMinimizedKey == "hideDockIconWhenMinimized")
    }

    @Test("开启后切成辅助应用，Dock 图标消失")
    @MainActor
    func hidesDockIconBySwitchingToAccessory() {
        let service = makeService()
        service.setDockIconHidden(true)
        defer { service.setDockIconHidden(false) }

        #expect(service.isDockIconHidden)
        #expect(NSApp.activationPolicy() == .accessory)
    }

    @Test("恢复后回到常规应用，Dock 图标重新出现")
    @MainActor
    func restoresDockIconBySwitchingToRegular() {
        let service = makeService()
        service.setDockIconHidden(true)
        service.setDockIconHidden(false)
        defer { service.setDockIconHidden(false) }

        #expect(!service.isDockIconHidden)
        #expect(NSApp.activationPolicy() == .regular)
    }

    @Test("重复设置同一状态不会重复切换")
    @MainActor
    func repeatedSameStateIsNoOp() {
        let service = makeService()
        service.setDockIconHidden(false)
        defer { service.setDockIconHidden(false) }

        service.setDockIconHidden(false)
        #expect(!service.isDockIconHidden)
        #expect(NSApp.activationPolicy() == .regular)
    }

    @Test("开启开关会创建菜单栏入口，关闭后移除")
    @MainActor
    func statusItemFollowsPreference() {
        let service = makeService()
        let key = DockIconVisibilityService.hideWhenMinimizedKey
        defer { reset(service, key: key) }

        // 开启：菜单栏必须出现入口，否则最小化后用户没有任何办法叫回窗口
        defaults.set(true, forKey: key)
        service.applyPreference()
        #expect(service.hasStatusItem)

        // 关闭：入口移除，行为回到改动前
        defaults.set(false, forKey: key)
        service.applyPreference()
        #expect(!service.hasStatusItem)
    }

    @Test("未开启开关时不应创建菜单栏入口")
    @MainActor
    func noStatusItemWhenDisabled() {
        let service = makeService()
        let key = DockIconVisibilityService.hideWhenMinimizedKey
        defer { reset(service, key: key) }

        defaults.set(false, forKey: key)
        service.applyPreference()
        #expect(!service.hasStatusItem)
    }

    @Test("开始监听时按当前开关决定是否安装菜单栏入口")
    @MainActor
    func startRespectsPreference() {
        let service = makeService()
        let key = DockIconVisibilityService.hideWhenMinimizedKey
        defer { reset(service, key: key) }

        defaults.set(true, forKey: key)
        service.start()
        #expect(service.hasStatusItem)
    }

    @Test("绑定的主窗口收到最小化通知后隐藏 Dock 图标")
    @MainActor
    func attachedWindowMiniaturizeHidesDockIcon() async throws {
        let service = makeService()
        let key = DockIconVisibilityService.hideWhenMinimizedKey
        defer { reset(service, key: key) }

        defaults.set(true, forKey: key)
        let window = makeTestWindow()
        service.attach(to: window)
        #expect(service.hasStatusItem)
        #expect(NSApp.activationPolicy() == .regular)

        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(service.isDockIconHidden)
        #expect(NSApp.activationPolicy() == .accessory)

        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: window)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(!service.isDockIconHidden)
        #expect(NSApp.activationPolicy() == .regular)
    }

    @Test("绑定之外的窗口不会触发 Dock 图标切换")
    @MainActor
    func unrelatedWindowIsIgnored() async throws {
        let service = makeService()
        let key = DockIconVisibilityService.hideWhenMinimizedKey
        defer { reset(service, key: key) }

        defaults.set(true, forKey: key)
        let attached = makeTestWindow()
        let stranger = makeTestWindow()
        service.attach(to: attached)

        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: stranger)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(!service.isDockIconHidden)
    }

    @Test("关闭窗口（⌘W 路径）同样收进菜单栏并隐藏 Dock 图标")
    @MainActor
    func closingWindowHidesDockIcon() async throws {
        let service = makeService()
        let key = DockIconVisibilityService.hideWhenMinimizedKey
        defer { reset(service, key: key) }

        defaults.set(true, forKey: key)
        let window = makeTestWindow()
        service.attach(to: window)

        // 关闭时系统可能只发离屏通知，也可能连 willClose 一起发，两条都要覆盖
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(service.isDockIconHidden)
        #expect(NSApp.activationPolicy() == .accessory)

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(service.isDockIconHidden)
        #expect(NSApp.activationPolicy() == .accessory)
    }

    @Test("窗口重新上屏后 Dock 图标恢复")
    @MainActor
    func windowOnScreenRestoresDockIcon() async throws {
        let service = makeService()
        let key = DockIconVisibilityService.hideWhenMinimizedKey
        defer { reset(service, key: key) }

        defaults.set(true, forKey: key)
        let window = makeTestWindow()
        service.attach(to: window)

        // 先关闭让它收进菜单栏（Dock 图标隐藏）
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(service.isDockIconHidden)

        // 真实的「叫回窗口」会先 offscreen 再上屏，这里让窗口真的可见后成为活动窗口。
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.close()
        }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(!service.isDockIconHidden)
        #expect(NSApp.activationPolicy() == .regular)
    }

    /// 统一收尾：关掉偏好、移除菜单栏项、把测试进程恢复成常规应用。
    @MainActor
    private func reset(_ service: DockIconVisibilityService, key: String) {
        defaults.set(false, forKey: key)
        service.applyPreference()
        service.setDockIconHidden(false)
    }

    /// 行为类测试用测试专用偏好域构造实例。
    ///
    /// `shared` 读真实偏好域，与测试写入的 suite 不一致；同时它还会把用户
    /// 开着的开关值带进断言。激活策略本身仍是进程级的，靠 `@Suite(.serialized)`
    /// 串行与收尾恢复来保证不串味。
    @MainActor
    private func makeService() -> DockIconVisibilityService {
        DockIconVisibilityService(defaults: defaults)
    }

    private func makeTestWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    @Test("单例在同一进程内复用")
    @MainActor
    func sharedInstanceIsStable() {
        #expect(DockIconVisibilityService.shared === DockIconVisibilityService.shared)
    }

}
