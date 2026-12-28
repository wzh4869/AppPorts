import Foundation

/// Abstraction over macOS sleep-prevention assertions so unit tests can verify
/// lifecycle rules without acquiring real power assertions.
protocol SleepPreventionManaging: AnyObject {
    var isActive: Bool { get }
    func begin(reason: String)
    func end()
}

/// Holds an `idleSystemSleepDisabled` activity token only while at least one
/// managed migration task is actively running (not paused). Allows the display
/// to turn off to save power while preventing the Mac from sleeping and dropping
/// external USB or SMB storage mid-transfer.
final class SystemSleepPreventionController: SleepPreventionManaging {
    private var token: NSObjectProtocol?

    var isActive: Bool {
        token != nil
    }

    func begin(reason: String) {
        guard token == nil else { return }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        token = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: reason
        )
        AppLogger.shared.log("已启用迁移防休眠保护", level: "DIAG")
    }

    func end() {
        guard let current = token else { return }
        ProcessInfo.processInfo.endActivity(current)
        token = nil
        AppLogger.shared.log("已释放迁移防休眠保护", level: "DIAG")
    }

    deinit {
        end()
    }
}
