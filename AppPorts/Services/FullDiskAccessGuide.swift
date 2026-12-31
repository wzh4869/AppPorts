// Adapted from DogSC by 神烦老狗, copyright 2026, MIT License.
// Source: laogou717/dogsc, commit 567fd6ed3bf113227dcf3e815f87ce60f0b69497.
// See Resources/DogSC-LICENSE.txt for the retained license.
import AppKit
import Combine
import SwiftUI

/// macOS 27.3+ 权限分步引导的单个步骤。
///
/// macOS 27.3 移除了「完全磁盘访问权限」与「App 管理」的图标拖入入口，且
/// `Privacy_AllFiles` 深链会停留在「隐私与安全」列表页并新增「选取文件夹 / 绕过系统保护」
/// 与风险逐项确认弹窗，因此 27.3+ 改用分步图示引导；27.3 以下仍保留原拖拽浮窗。
enum PermissionGuideStep: Hashable, Identifiable, Sendable {
    case fdaOpenPane
    case fdaAddApp
    case fdaChooseBypass
    case fdaConfirmItems
    case fdaQuitReopen
    case appManagementAddApp
    case appManagementConfirm

    var id: Self { self }

    static func steps(for permission: LaunchReadinessChecker.Item.Action) -> [PermissionGuideStep] {
        switch permission {
        case .fullDiskAccess:
            return [.fdaOpenPane, .fdaAddApp, .fdaChooseBypass, .fdaConfirmItems, .fdaQuitReopen]
        case .appManagement:
            return [.appManagementAddApp, .appManagementConfirm]
        case .requestNotifications, .openNotificationSettings:
            return []
        }
    }

    var showsCopyPathAction: Bool {
        self == .fdaAddApp || self == .appManagementAddApp
    }

    var title: String {
        switch self {
        case .fdaOpenPane:
            return "在「隐私与安全」点进「完全磁盘访问权限」".localized
        case .fdaAddApp:
            return "点击列表左下角「+」添加 AppPorts".localized
        case .fdaChooseBypass:
            return "弹窗中请点左下角「绕过系统保护」".localized
        case .fdaConfirmItems:
            return "逐项点「好」，再点左下角「打开完全磁盘访问」".localized
        case .fdaQuitReopen:
            return "点击「现在退出」并重新打开 AppPorts".localized
        case .appManagementAddApp:
            return "点击列表左下角「+」添加 AppPorts".localized
        case .appManagementConfirm:
            return "确认「AppPorts」开关已开启".localized
        }
    }

    var subtitle: String {
        switch self {
        case .fdaOpenPane:
            return "macOS 27.3 不会直接跳进子页面，会先停在「隐私与安全」列表。请点击「完全磁盘访问权限」。".localized
        case .fdaAddApp:
            return "macOS 27.3 不再支持拖入图标。请点列表左下角「+」，在「应用程序」中选取 AppPorts。".localized
        case .fdaChooseBypass:
            return "不要点右下角蓝色的「选取文件夹」——整目录授权受保护容器会被拒绝，请点左下角「绕过系统保护」。".localized
        case .fdaConfirmItems:
            return "依次点完右侧 3 个「好」（锁图标打开后），左下角红色「打开完全磁盘访问」即亮起，再验证密码。".localized
        case .fdaQuitReopen:
            return "完全磁盘访问权限在重启后生效；重新打开 AppPorts 后，状态将自动变为「已就绪」。".localized
        case .appManagementAddApp:
            return "macOS 27.3 不再支持拖入图标。请点「App 管理」列表左下角「+」，在「应用程序」中选取 AppPorts。".localized
        case .appManagementConfirm:
            return "验证密码后确认 AppPorts 开关已开启；若系统提示退出并重新打开，请按提示完成重启。".localized
        }
    }
}

/// 分步引导浮窗的单一状态源，切换步骤时仅更新属性而不重建 `contentViewController`，避免窗口形变闪烁。
@MainActor
final class PermissionStepGuideState: ObservableObject {
    @Published var permission: LaunchReadinessChecker.Item.Action = .fullDiskAccess
    @Published var applicationURL: URL = Bundle.main.bundleURL
    @Published var stepIndex: Int = 0

    var steps: [PermissionGuideStep] {
        PermissionGuideStep.steps(for: permission)
    }

    var currentStep: PermissionGuideStep {
        let all = steps
        guard all.indices.contains(stepIndex) else { return all.first ?? .fdaOpenPane }
        return all[stepIndex]
    }

    func reset(permission: LaunchReadinessChecker.Item.Action, applicationURL: URL) {
        self.permission = permission
        self.applicationURL = applicationURL
        self.stepIndex = 0
    }

    func select(index: Int) {
        let all = steps
        guard all.indices.contains(index) else { return }
        stepIndex = index
    }

    func goPrevious() {
        select(index: stepIndex - 1)
    }

    func goNext() {
        select(index: stepIndex + 1)
    }
}

@MainActor
final class FullDiskAccessGuide {
    static let shared = FullDiskAccessGuide()
    nonisolated static let panelSize = NSSize(width: 640, height: 116)
    nonisolated static let stepGuidePanelSize = NSSize(width: 640, height: 168)

    private var panel: NSPanel?
    private var followTask: Task<Void, Never>?
    private var hasSeenSettings = false
    private var missingSamples = 0
    private var currentPanelSize = panelSize
    private var isHostingStepGuide = false
    private let stepGuideState = PermissionStepGuideState()

    /// macOS 27.3 起使用分步图示引导，27.3 以下保留原有图标拖拽引导。
    nonisolated static func usesStepByStepGuide(
        version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> Bool {
        version.majorVersion > 27 || (version.majorVersion == 27 && version.minorVersion >= 3)
    }

    nonisolated static func preferredPanelSize(
        version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> NSSize {
        usesStepByStepGuide(version: version) ? stepGuidePanelSize : panelSize
    }

    func openSettings(for permission: LaunchReadinessChecker.Item.Action = .fullDiskAccess,
                      dismiss: (() -> Void)? = nil) {
        guard AppInstallationLocation.confirmIfNeeded() else { return }
        Task {
            do {
                if let dismiss { try await Self.prepareForOpeningSettings(dismiss: dismiss) }
                guard permission.settingsURLs.contains(where: { NSWorkspace.shared.open($0) }) else { return }
                show(applicationURL: Bundle.main.bundleURL, permission: permission)
            } catch {
                AppLogger.shared.logError("打开权限设置前关闭弹窗失败", error: error,
                    errorCode: "PERMISSION-SETTINGS-DISMISS-FAILED")
            }
        }
    }

    static func prepareForOpeningSettings(dismiss: @MainActor () -> Void,
                                         windows: @MainActor () -> [NSWindow] = { NSApp.windows }) async throws {
        // Clear SwiftUI bindings first so ending the native sheets cannot recreate them.
        dismiss()
        await Task.yield()
        try await AppUpdateController.dismissSheets(in: windows())
    }

    private func show(applicationURL: URL, permission: LaunchReadinessChecker.Item.Action) {
        hide()
        let useStepGuide = Self.usesStepByStepGuide()
        currentPanelSize = useStepGuide ? Self.stepGuidePanelSize : Self.panelSize
        let panel = self.panel ?? makePanel(size: currentPanelSize)
        self.panel = panel

        if useStepGuide {
            stepGuideState.reset(permission: permission, applicationURL: applicationURL)
            if !isHostingStepGuide || panel.contentViewController == nil {
                let host = NSHostingController(rootView: PermissionStepGuideRootView(
                    state: stepGuideState,
                    onClose: { [weak self] in self?.hide() }
                ))
                if #available(macOS 13.0, *) {
                    host.sizingOptions = []
                }
                panel.contentViewController = host
                isHostingStepGuide = true
            }
        } else {
            let host = NSHostingController(rootView: FullDiskAccessGuideView(
                applicationURL: applicationURL,
                permission: permission,
                onDragEnded: { [weak self] accepted in self?.applicationDragEnded(accepted: accepted) })
                .environment(\.locale, LanguageManager.shared.locale)
                .environment(\.layoutDirection, LanguageManager.shared.layoutDirection))
            if #available(macOS 13.0, *) {
                host.sizingOptions = []
            }
            panel.contentViewController = host
            isHostingStepGuide = false
        }

        // Wait for the settings window before displaying, avoiding an initial jump.
        followTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.followSettings()
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
    }

    private func makePanel(size: NSSize) -> NSPanel {
        let panel = PermissionGuidePanel(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.tabbingMode = .disallowed
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        return panel
    }

    func hide() {
        followTask?.cancel()
        followTask = nil
        hasSeenSettings = false
        missingSamples = 0
        panel?.orderOut(nil)
    }

    private func applicationDragEnded(accepted: Bool) {
        guard accepted else { return }
        // Receiving a file is not proof of permission. Leave authorization to System Settings.
        hide()
        Self.settingsApplication()?.activate(options: [.activateAllWindows])
    }

    private func followSettings() {
        guard let panel else { return }
        if hasSeenSettings, let identifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           identifier != "com.apple.systempreferences" {
            hide()
            return
        }
        guard let settings = Self.settingsWindowFrame(),
              let screen = NSScreen.screens.max(by: {
                  Self.overlap($0.frame, settings) < Self.overlap($1.frame, settings)
              }) else {
            missingSamples += 1
            if missingSamples >= (hasSeenSettings ? 4 : 40) { hide() }
            return
        }
        hasSeenSettings = true
        missingSamples = 0
        let frame = Self.attachedFrame(to: settings, visibleFrame: screen.visibleFrame, panelHeight: currentPanelSize.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    static func attachedFrame(to reference: NSRect, visibleFrame: NSRect,
                              panelHeight: CGFloat = panelSize.height) -> NSRect {
        let inset: CGFloat = 12
        let gap: CGFloat = 10
        let width = min(reference.width, max(320, visibleFrame.width - inset * 2))
        let minX = visibleFrame.minX + inset
        let maxX = max(visibleFrame.maxX - width - inset, minX)
        let x = min(max(reference.minX, minX), maxX)
        let below = reference.minY - panelHeight - gap
        let above = reference.maxY + gap
        let y: CGFloat
        if below >= visibleFrame.minY + inset {
            y = below
        } else if above + panelHeight <= visibleFrame.maxY - inset {
            y = above
        } else {
            // A nearly full-height window leaves no room outside it. Overlay its
            // bottom edge so the title bar and window controls stay uncovered.
            y = max(reference.minY, visibleFrame.minY) + inset
        }
        return NSRect(x: x, y: y, width: width, height: panelHeight).integral
    }

    private static func overlap(_ lhs: NSRect, _ rhs: NSRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    private static func settingsApplication() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.systempreferences" }
    }

    private static func settingsWindowFrame() -> NSRect? {
        guard let application = settingsApplication(),
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID) as? [[String: Any]] else { return nil }
        let bounds = windows.compactMap { info -> CGRect? in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == application.processIdentifier,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dictionary),
                  frame.width >= 480, frame.height >= 320 else { return nil }
            return frame
        }.max { $0.width * $0.height < $1.width * $1.height }
        guard let bounds else { return nil }
        // WindowServer uses a top-left origin; AppKit uses the primary display's bottom-left.
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        return NSRect(x: bounds.minX, y: primaryTop - bounds.maxY,
            width: bounds.width, height: bounds.height).integral
    }
}

private final class PermissionGuidePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
