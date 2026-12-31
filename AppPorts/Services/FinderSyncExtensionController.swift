import AppKit
import Combine
import Foundation

/// Manages enabling/disabling the embedded `AppPortsFinderSync.appex` Finder Sync extension
/// via `pluginkit`, keeping UI state testable without invoking real system tools in unit tests.
@MainActor
final class FinderSyncExtensionController: ObservableObject {
    static let shared = FinderSyncExtensionController()
    static let extensionBundleIdentifier = "com.shimoko.AppPorts.FinderSync"

    typealias PluginkitRunner = @Sendable ([String]) async -> (exitCode: Int32, stdout: String)

    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var isUpdating: Bool = false
    @Published private(set) var needsManualApproval: Bool = false
    @Published private(set) var statusMessage: String?

    private let runner: PluginkitRunner
    private let usesLiveRunner: Bool
    private let extensionBundleURLProvider: () -> URL?

    init(
        runner: PluginkitRunner? = nil,
        extensionBundleURLProvider: (() -> URL?)? = nil
    ) {
        self.usesLiveRunner = runner == nil
        self.runner = runner ?? Self.livePluginkitRunner
        self.extensionBundleURLProvider = extensionBundleURLProvider ?? {
            guard let url = Bundle.main.builtInPlugInsURL?
                .appendingPathComponent("AppPortsFinderSync.appex"),
                  FileManager.default.fileExists(atPath: url.path) else {
                return nil
            }
            return url
        }
    }

    static func parsePluginkitEnabled(
        stdout: String,
        identifier: String = extensionBundleIdentifier
    ) -> Bool {
        for rawLine in stdout.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.contains(identifier) else { continue }
            if trimmed.hasPrefix("+") {
                return true
            }
        }
        return false
    }

    func refresh() async {
        if usesLiveRunner, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        let result = await runner(["-m", "-i", Self.extensionBundleIdentifier])
        let enabled = result.exitCode == 0
            && Self.parsePluginkitEnabled(stdout: result.stdout)
        isEnabled = enabled
        if enabled {
            needsManualApproval = false
            statusMessage = nil
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard !isUpdating else { return }
        if usesLiveRunner, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        isUpdating = true
        statusMessage = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isUpdating = false }
            if enabled {
                guard let extensionURL = self.extensionBundleURLProvider() else {
                    self.isEnabled = false
                    self.needsManualApproval = false
                    self.statusMessage = "当前运行环境未包含访达扩展组件，请从正式安装的 AppPorts 打开。".localized
                    return
                }
                _ = await self.runner(["-a", extensionURL.path])
                _ = await self.runner(["-e", "use", "-i", Self.extensionBundleIdentifier])
                let check = await self.runner(["-m", "-i", Self.extensionBundleIdentifier])
                let active = check.exitCode == 0
                    && Self.parsePluginkitEnabled(stdout: check.stdout)
                self.isEnabled = active
                self.needsManualApproval = !active
                self.statusMessage = nil
            } else {
                _ = await self.runner(["-e", "ignore", "-i", Self.extensionBundleIdentifier])
                let check = await self.runner(["-m", "-i", Self.extensionBundleIdentifier])
                let active = check.exitCode == 0
                    && Self.parsePluginkitEnabled(stdout: check.stdout)
                self.isEnabled = active
                self.needsManualApproval = false
                self.statusMessage = nil
            }
        }
    }

    static func openSystemExtensionsSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "x-apple.systempreferences:com.apple.ExtensionsPreferences"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    private static let livePluginkitRunner: PluginkitRunner = { arguments in
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            let stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            process.arguments = arguments
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
            } catch {
                AppLogger.shared.logError("调用 pluginkit 管理访达扩展失败", error: error)
                return (-1, "")
            }
        }.value
    }
}
