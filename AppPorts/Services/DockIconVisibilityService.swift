//
//  DockIconVisibilityService.swift
//  AppPorts
//

import AppKit

/// 控制「窗口最小化后是否在 Dock 里显示本应用图标」。
///
/// ## 为什么需要它
///
/// 常驻类工具（AppPorts 会留在后台同步挂载配置、维护磁盘）在收进菜单栏后，
/// 仍占着 Dock 图标会挤占用户的空间。开启本开关后，主窗口最小化即把应用切成
/// 辅助应用（`NSApplication.ActivationPolicy.accessory`），Dock 图标随之消失。
///
/// ## 关键约束：必须留恢复入口
///
/// 应用本身没有 `LSUIElement`，也没有任何菜单栏项。切到辅助应用后 Dock 图标消失，
/// 用户就再没有点击入口。因此开启开关时会创建菜单栏项（`NSStatusItem`），
/// 点击它恢复主窗口并切回 `.regular`；`applicationShouldHandleReopen` 是第二条
/// 恢复路径，覆盖菜单栏项被用户拖掉的情况。
///
/// ## 绑定时序
///
/// 主窗口由 `AppDelegate` 在 `viewDidMoveToWindow` 里登记，那一刻窗口才真正存在。
/// 服务必须从该登记点接收窗口（`attach(to:)`），不能在
/// `applicationWillFinishLaunching` 里自己找——那时 SwiftUI 还没创建窗口，
/// 结果就是最小化通知一个都没挂上，Dock 图标自然也不会消失。
@MainActor
final class DockIconVisibilityService {
    static let shared = DockIconVisibilityService()

    /// 设置项：关闭或最小化窗口后隐藏 Dock 图标。
    ///
    /// 键名与读取方法都标 `nonisolated`：它们只访问 `UserDefaults`，不碰 AppKit 状态，
    /// 设置视图、测试和后台代码都可以直接读取。
    nonisolated static let hideWhenMinimizedKey = "hideDockIconWhenMinimized"

    /// 菜单栏图标尺寸（与系统状态栏一致）。
    private static let statusIconLength: CGFloat = 18

    /// 当前是否处于辅助应用（Dock 图标已隐藏）状态。
    private(set) var isDockIconHidden = false

    private var statusItem: NSStatusItem?
    private var observers: [NSObjectProtocol] = []
    private weak var observedWindow: NSWindow?

    /// 菜单栏入口是否已安装。
    ///
    /// 非 private：测试需要断言 `NSStatusBar` 里确实创建了项目，
    /// 否则「最小化后无处可点」这类退化无法被自动化捕获。
    var hasStatusItem: Bool { statusItem != nil }

    /// 偏好读写用的 defaults。
    ///
    /// 允许注入：`AppPortsTests` 由 AppPorts.app 托管，`.standard` 会落到用户真实的
    /// 偏好域，测试就会读改、甚至清掉开发者自己的开关值。测试注入独立 suite，
    /// 生产走 `.standard`。
    private let defaults: UserDefaults

    /// 非 private：测试需要注入独立偏好域，避免触碰真实用户偏好。
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 用户是否开启该开关（读真实偏好域）。
    nonisolated static var isEnabled: Bool {
        isEnabled(in: .standard)
    }

    /// 指定偏好域下开关是否开启。
    ///
    /// 非隔离：测试注入独立 suite 后需要在不进入 MainActor 的前提下做断言。
    nonisolated static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: hideWhenMinimizedKey)
    }

    /// 按本实例的 defaults 判断开关。
    var isEnabled: Bool {
        defaults.bool(forKey: Self.hideWhenMinimizedKey)
    }

    /// 应用启动时调用：按开关准备菜单栏入口。
    ///
    /// 窗口绑定不在这里做，见类型注释说明的时序问题。
    /// 进程启动时激活策略本来就是 `.regular`，无需在这里纠正历史状态。
    func start() {
        guard isEnabled else { return }
        installStatusItem()
    }

    /// 主窗口登记时调用：绑定最小化通知并纠正当前状态。
    ///
    /// 由 `AppDelegate` 在 `viewDidMoveToWindow` 里驱动，因此重复调用是常态，
    /// 内部按 `observedWindow` 做幂等判断。
    func attach(to window: NSWindow) {
        guard isEnabled else {
            // 开关关闭时也要保证 Dock 图标可见，避免上次退出留下隐藏态。
            setDockIconHidden(false)
            return
        }

        installStatusItem()
        bindObserversIfNeeded(for: window)
        // 窗口刚出现时通常可见；若用户关闭后重新打开，这里把 Dock 图标纠正回来。
        setDockIconHidden(window.isMiniaturized)
    }

    /// 开关变化时调用。
    func applyPreference() {
        if isEnabled {
            installStatusItem()
            if let window = mainWindow {
                bindObserversIfNeeded(for: window)
                setDockIconHidden(window.isMiniaturized)
            }
        } else {
            setDockIconHidden(false)
            removeStatusItem()
        }
    }

    // MARK: - 窗口

    /// 主窗口：优先用 `AppDelegate` 登记的那一个。
    ///
    /// 应用里还有「关于」等窗口，自己按 `canBecomeMain` 猜会拿错，
    /// 表现就是点菜单栏后唤出的不是主界面。
    private var mainWindow: NSWindow? {
        AppDelegate.mainWindow
    }

    private func bindObserversIfNeeded(for window: NSWindow) {
        guard window !== observedWindow else { return }
        removeObservers()

        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.willCloseNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                guard let self, let eventWindow = note.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    self.handleWindowEvent(name: note.name, window: eventWindow)
                }
            }
            observers.append(token)
        }
        observedWindow = window
        AppLogger.shared.log("已绑定主窗口的收放监听（隐藏 Dock 图标）")
    }

    /// 按「窗口是否还在屏幕上」决定 Dock 图标可见性。
    ///
    /// 关闭（⌘W / 红点）与最小化都算「收进菜单栏」，因此统一隐藏 Dock 图标，
    /// 恢复入口交给菜单栏项与 `applicationShouldHandleReopen`。
    /// 这里不区分具体是关闭还是最小化——两者对用户都是「窗口不见了」。
    private func handleWindowEvent(name: Notification.Name, window: NSWindow) {
        guard isEnabled else { return }

        switch name {
        case NSWindow.willCloseNotification:
            setDockIconHidden(true)
        case NSWindow.didMiniaturizeNotification:
            setDockIconHidden(true)
        case NSWindow.didDeminiaturizeNotification:
            setDockIconHidden(false)
        case NSWindow.didBecomeKeyNotification:
            setDockIconHidden(window.isMiniaturized || !window.isVisible)
        case NSWindow.didChangeOcclusionStateNotification:
            // 窗口被 orderOut（红点、⌘W、程序内隐藏）后 `isVisible` 为假。
            // 只按可见性判断，不用遮挡状态本身——否则窗口被别的应用挡住也会误隐藏。
            setDockIconHidden(!window.isVisible || window.isMiniaturized)
        default:
            break
        }
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        observers.removeAll()
        observedWindow = nil
    }

    // MARK: - 激活策略

    /// 切换 Dock 图标可见性。
    ///
    /// 非 private：测试需要直接驱动它并断言 `NSApp.activationPolicy()`，
    /// 这是唯一能在无窗口环境下观察到的真实结果。
    func setDockIconHidden(_ hidden: Bool) {
        guard hidden != isDockIconHidden else { return }

        if hidden {
            NSApp.setActivationPolicy(.accessory)
        } else {
            NSApp.setActivationPolicy(.regular)
        }
        isDockIconHidden = hidden
        AppLogger.shared.logContext("Dock 图标可见性变化", details: [
            ("hidden", String(hidden)),
            ("activation_policy", hidden ? "accessory" : "regular"),
        ])
    }

    // MARK: - 菜单栏入口

    private func installStatusItem() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            // 用应用自己的图标（就是 Dock / 访达里显示的那个），不要另挑系统符号。
            button.image = Self.officialIcon()
            button.image?.size = NSSize(width: Self.statusIconLength, height: Self.statusIconLength)
            button.image?.isTemplate = false
            button.toolTip = "显示 AppPorts 主窗口".localized
        }

        let menu = NSMenu()
        let showItem = NSMenuItem(
            title: "显示主窗口".localized,
            action: #selector(showMainWindow),
            keyEquivalent: ""
        )
        showItem.target = self
        menu.addItem(showItem)
        item.menu = menu

        statusItem = item
        AppLogger.shared.log("已创建菜单栏入口（关闭或最小化后隐藏 Dock 图标）")
    }

    /// 应用官方图标。
    ///
    /// `NSApp.applicationIconImage` 就是 Dock 上显示的那张图；资源里没有单独配置时
    /// 它仍然可用，因此不依赖资源名，也不需要挑选替代符号。
    private static func officialIcon() -> NSImage? {
        if let icon = NSApp.applicationIconImage?.copy() as? NSImage {
            icon.size = NSSize(width: statusIconLength, height: statusIconLength)
            return icon
        }
        // 兜底用资源里的真实名字（Info.plist 的 CFBundleIconName 也是 `icon`）。
        return NSImage(named: "icon")
    }

    private func removeStatusItem() {
        guard let statusItem else { return }
        NSStatusBar.system.removeStatusItem(statusItem)
        self.statusItem = nil
        AppLogger.shared.log("已移除菜单栏入口")
    }

    @objc private func showMainWindow() {
        AppLogger.shared.log("菜单栏入口被点击，准备显示主窗口")

        // 切回常规应用是异步生效的：同一轮 runloop 里立刻 activate 会被系统忽略，
        // 表现就是「点了菜单栏但界面没出现」。因此把激活与置前推到下一轮 runloop。
        setDockIconHidden(false)
        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)

            guard let self, let window = self.mainWindow else {
                AppLogger.shared.log("菜单栏唤出失败：没有可用的主窗口引用", level: "WARN")
                return
            }
            // 最小化状态只 orderFront 是不够的：窗口仍在 Dock 里缩着，
            // 表现成「点了菜单栏但主界面没出来」，必须先取消最小化。
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            // 窗口可能被 `orderOut` 隐藏过，`orderFrontRegardless` 能把它强制带回来。
            window.orderFrontRegardless()
            AppLogger.shared.log("菜单栏唤出主窗口完成")
        }
    }
}
