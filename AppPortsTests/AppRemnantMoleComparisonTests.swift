import Foundation
import XCTest
@testable import AppPorts

/// Side-by-side behavioral comparison between AppPorts' `AppRemnantScanner`
/// and a locally installed Mole CLI (when present), strictly inside isolated
/// disposable fixture directories. Never reads or mutates the user's real HOME.
final class AppRemnantMoleComparisonTests: XCTestCase {
    private static let moleLibPath = "/opt/homebrew/Cellar/mole/1.74.0/libexec/lib"
    private let fm = FileManager.default

    private struct MoleResult {
        let discovered: Set<String>
        let preselected: Set<String>
        let systemPaths: Set<String>
    }

    private struct FixtureCase {
        let label: String
        let appName: String
        let bundleID: String
        let executable: String?
        let extraPlist: [String: Any]
        let setup: (_ home: URL, _ extApp: URL, _ localApps: URL, _ sysLib: URL) throws -> Void
    }

    private func touchDir(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("d".utf8).write(to: url.appendingPathComponent("payload.bin"))
    }

    private func touchFile(_ url: URL, data: Data = Data("f".utf8)) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url)
    }

    private func createApp(at url: URL, bundleID: String, appName: String, executable: String?, extraPlist: [String: Any]) throws {
        var plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": appName
        ]
        if let executable { plist["CFBundleExecutable"] = executable }
        for (k, v) in extraPlist { plist[k] = v }
        try writePlist(plist, to: url.appendingPathComponent("Contents/Info.plist"))
    }

    private func runMole(
        bundleID: String,
        appName: String,
        appURL: URL,
        homeURL: URL,
        localAppsURL: URL
    ) throws -> MoleResult {
        let script = """
        set -euo pipefail
        export HOME="$1"
        export MOLE_TEST_MODE=1
        export MOLE_TEST_APP_FAMILY_ROOT="$2"
        MOLE_LIB="$3"
        BUNDLE_ID="$4"
        APP_NAME="$5"
        APP_PATH="$6"
        source "$MOLE_LIB/core/common.sh"
        source "$MOLE_LIB/core/app_protection.sh"
        source "$MOLE_LIB/uninstall/review.sh"
        embedded=""
        embedded=$(_mole_uninstall_embedded_bundle_ids "$APP_PATH" "$BUNDLE_ID" 2>/dev/null || true)
        files=$(find_app_files "$BUNDLE_ID" "$APP_NAME" "$APP_PATH" 2>/dev/null || true)
        while IFS= read -r p; do
            [[ -n "$p" ]] || continue
            mode="HOLDBACK"
            if _uninstall_disposable_leftover "$p"; then
                mode="AUTO"
            elif _uninstall_own_identifier_data "$p" "$BUNDLE_ID" "$embedded" && ! _uninstall_data_preselect_holdback "$p"; then
                mode="AUTO"
            fi
            printf 'USER|%s|%s\n' "$mode" "$p"
        done <<< "$files"
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-c", script, "_", homeURL.path, localAppsURL.path, Self.moleLibPath, bundleID, appName, appURL.path]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "MoleComparison", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: errText])
        }

        let homePrefix = homeURL.standardizedFileURL.path
        func rel(_ raw: String) -> String {
            let std = URL(fileURLWithPath: raw).standardizedFileURL.path
            if std.hasPrefix(homePrefix + "/") {
                return "~/" + std.dropFirst(homePrefix.count + 1)
            }
            return std
        }

        var discovered = Set<String>()
        var preselected = Set<String>()
        var systemPaths = Set<String>()
        let output = String(data: outData, encoding: .utf8) ?? ""
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "|", maxSplits: 2).map(String.init)
            guard parts.count == 3 else { continue }
            // Mole reads host confstr for Darwin /var/folders C/T even when HOME is overridden.
            if parts[2].hasPrefix("/var/folders/") || parts[2].hasPrefix("/private/var/folders/") {
                continue
            }
            let path = rel(parts[2])
            if parts[0] == "USER" {
                discovered.insert(path)
                if parts[1] == "AUTO" { preselected.insert(path) }
            } else {
                systemPaths.insert(path)
            }
        }
        return MoleResult(discovered: discovered, preselected: preselected, systemPaths: systemPaths)
    }

    func testSideBySideComparisonAgainstInstalledMole() async throws {
        guard fm.fileExists(atPath: "\(Self.moleLibPath)/core/app_protection.sh") else {
            throw XCTSkip("Local Mole 1.74.0 is not installed at \(Self.moleLibPath)")
        }

        let cases: [FixtureCase] = [
            FixtureCase(
                label: "Acme Studio (full matrix)",
                appName: "Acme Studio",
                bundleID: "com.acme.studio",
                executable: "AcmeStudio",
                extraPlist: [:],
                setup: { home, extApp, _, _ in
                    let lib = home.appendingPathComponent("Library")
                    try self.createApp(at: extApp.appendingPathComponent("Contents/PlugIns/Share.appex"), bundleID: "com.acme.studio.share", appName: "Share", executable: nil, extraPlist: [:])
                    try self.touchDir(lib.appendingPathComponent("Application Support/com.acme.studio"))
                    try self.touchDir(lib.appendingPathComponent("Caches/com.acme.studio"))
                    try self.touchDir(lib.appendingPathComponent("Caches/com.acme.studio.ShipIt"))
                    try self.touchDir(lib.appendingPathComponent("Caches/acme-studio-updater"))
                    try self.touchFile(lib.appendingPathComponent("Preferences/com.acme.studio.plist"))
                    try self.touchFile(lib.appendingPathComponent("Preferences/ByHost/com.acme.studio.AABBCCDD-1122.plist"))
                    try self.touchFile(lib.appendingPathComponent("Cookies/com.acme.studio.binarycookies"))
                    try self.touchFile(lib.appendingPathComponent("HTTPStorages/com.acme.studio.binarycookies"))
                    try self.touchFile(lib.appendingPathComponent("SyncedPreferences/com.acme.studio.plist"))
                    try self.touchFile(lib.appendingPathComponent("Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/com.acme.studio.sfl3"))
                    try self.touchFile(lib.appendingPathComponent("Application Support/CrashReporter/AcmeStudio_1234.plist"))
                    try self.touchFile(lib.appendingPathComponent("Preferences/com.acme.studio.share.plist"))
                    try self.touchDir(lib.appendingPathComponent("Group Containers/TEAM12.com.acme.studio"))
                    try self.writePlist(["MCMMetadataIdentifier": "com.acme.studio"], to: lib.appendingPathComponent("Containers/11111111-2222-3333-4444-555555555555/.com.apple.containermanagerd.metadata.plist"))
                    try self.writePlist(["Label": "com.acme.agent", "Program": extApp.appendingPathComponent("Contents/MacOS/helper").path], to: lib.appendingPathComponent("LaunchAgents/com.acme.agent.plist"))
                    let nmh = try JSONSerialization.data(withJSONObject: ["path": extApp.appendingPathComponent("Contents/MacOS/nmh").path])
                    try self.touchFile(lib.appendingPathComponent("Application Support/Google/Chrome/NativeMessagingHosts/com.acme.host.json"), data: nmh)
                }
            ),
            FixtureCase(
                label: "Feishu (LarkShell)",
                appName: "Feishu",
                bundleID: "com.electron.lark",
                executable: "Feishu",
                extraPlist: [:],
                setup: { home, _, _, _ in
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/LarkShell"))
                    try self.touchDir(home.appendingPathComponent("Library/Caches/LarkShell"))
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/com.electron.lark.font_workaround"))
                }
            ),
            FixtureCase(
                label: "VS Code",
                appName: "Visual Studio Code",
                bundleID: "com.microsoft.VSCode",
                executable: "Electron",
                extraPlist: [:],
                setup: { home, _, _, _ in
                    try self.touchDir(home.appendingPathComponent(".vscode"))
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/Code"))
                    try self.touchDir(home.appendingPathComponent("Library/Caches/com.microsoft.VSCode"))
                }
            ),
            FixtureCase(
                label: "PyCharm (selector)",
                appName: "PyCharm",
                bundleID: "com.jetbrains.pycharm",
                executable: "pycharm",
                extraPlist: ["JVMOptions": ["Properties": ["idea.paths.selector": "PyCharm2026.2"]]],
                setup: { home, _, _, _ in
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/JetBrains/PyCharm2026.2"))
                    try self.touchDir(home.appendingPathComponent("Library/Caches/JetBrains/PyCharm2026.2"))
                    try self.touchDir(home.appendingPathComponent("Library/Logs/JetBrains/PyCharm2026.2"))
                }
            ),
            FixtureCase(
                label: "Claude Desktop (CLI guard)",
                appName: "Claude",
                bundleID: "com.anthropic.claudefordesktop",
                executable: "Claude",
                extraPlist: [:],
                setup: { home, _, _, _ in
                    try self.touchDir(home.appendingPathComponent(".claude"))
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/Claude"))
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/Claude-3p"))
                    try self.touchDir(home.appendingPathComponent("Library/Logs/Claude-3p"))
                }
            ),
            FixtureCase(
                label: "Chrome & UTM holdback",
                appName: "Google Chrome",
                bundleID: "com.google.Chrome",
                executable: "Google Chrome",
                extraPlist: [:],
                setup: { home, _, _, _ in
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/Google/Chrome"))
                    try self.touchDir(home.appendingPathComponent("Library/Caches/Google/Chrome"))
                }
            ),
            FixtureCase(
                label: "WorkBuddy (AppPorts KnownDotFolder)",
                appName: "WorkBuddy",
                bundleID: "com.tencent.workbuddy.mac",
                executable: "WorkBuddy",
                extraPlist: [:],
                setup: { home, _, _, _ in
                    try self.touchDir(home.appendingPathComponent(".workbuddy"))
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/com.tencent.workbuddy.mac"))
                }
            ),
            FixtureCase(
                label: "Zed Nightly (sibling Zed.app survives)",
                appName: "Zed Nightly",
                bundleID: "dev.zed.Zed-Nightly",
                executable: "zed",
                extraPlist: [:],
                setup: { home, _, localApps, _ in
                    try self.createApp(at: localApps.appendingPathComponent("Zed.app"), bundleID: "dev.zed.Zed", appName: "Zed", executable: "zed", extraPlist: [:])
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/Zed"))
                    try self.touchDir(home.appendingPathComponent("Library/Caches/dev.zed.Zed-Nightly"))
                    try self.touchDir(home.appendingPathComponent("Library/Application Support/dev.zed.Zed-Nightly"))
                }
            )
        ]

        var reportLines: [String] = []
        var totalMoleFound = 0
        var totalMatched = 0
        var totalSelectionMatches = 0

        for fixture in cases {
            let root = try disposalFixtureRoot()
            defer { try? fm.removeItem(at: root) }
            let home = root.appendingPathComponent("Home", isDirectory: true)
            let extLib = root.appendingPathComponent("ExternalLib", isDirectory: true)
            let localApps = root.appendingPathComponent("LocalApps", isDirectory: true)
            let sysLib = root.appendingPathComponent("SysLib", isDirectory: true)
            for d in [home, extLib, localApps, sysLib] {
                try fm.createDirectory(at: d, withIntermediateDirectories: true)
            }
            let appURL = extLib.appendingPathComponent("\(fixture.appName).app", isDirectory: true)
            try createApp(at: appURL, bundleID: fixture.bundleID, appName: fixture.appName, executable: fixture.executable, extraPlist: fixture.extraPlist)
            try fixture.setup(home, appURL, localApps, sysLib)

            let mole = try runMole(bundleID: fixture.bundleID, appName: fixture.appName, appURL: appURL, homeURL: home, localAppsURL: localApps)

            let scanner = AppRemnantScanner(environment: .init(
                homeDir: home,
                darwinCacheRoot: nil,
                darwinTempRoot: nil,
                systemLibraryRoot: sysLib,
                sharedUsersRoot: root.appendingPathComponent("Shared"),
                receiptsRoot: root.appendingPathComponent("Receipts"),
                localAppsRoots: [localApps],
                externalLibraryRoot: extLib,
                externalApps: [],
                mountStore: ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist")),
                transferStore: AppTransferStore(directoryURL: root.appendingPathComponent("transfers")),
                workspaceLookup: { _ in nil },
                runner: ProcessCommandRunner(),
                measureSizes: false
            ))
            let item = AppItem(name: "\(fixture.appName).app", path: appURL, status: AppStatus.unlinked)
            let plan = await scanner.scan(for: item, externalDisposal: try ExternalAppDisposal.prepare(item, library: extLib, localApps: localApps))

            let homePrefix = home.standardizedFileURL.path
            let appPortsDiscovered = Set(plan.candidates.filter { $0.section != .systemReadOnly }.map { cand in
                let std = cand.url.standardizedFileURL.path
                return std.hasPrefix(homePrefix + "/") ? "~/" + std.dropFirst(homePrefix.count + 1) : std
            })
            let appPortsPreselected = Set(plan.candidates.filter { $0.selectionPolicy == .preselected }.map { cand in
                let std = cand.url.standardizedFileURL.path
                return std.hasPrefix(homePrefix + "/") ? "~/" + std.dropFirst(homePrefix.count + 1) : std
            })

            let overlap = mole.discovered.intersection(appPortsDiscovered)
            let moleOnly = mole.discovered.subtracting(appPortsDiscovered).sorted()
            let appPortsOnly = appPortsDiscovered.subtracting(mole.discovered).sorted()
            let selAgree = overlap.filter { mole.preselected.contains($0) == appPortsPreselected.contains($0) }.count

            totalMoleFound += mole.discovered.count
            totalMatched += overlap.count
            totalSelectionMatches += selAgree

            let summary = "[\(fixture.label)] mole=\(mole.discovered.count) appPorts=\(appPortsDiscovered.count) overlap=\(overlap.count) selAgree=\(selAgree)/\(overlap.count) moleOnly=\(moleOnly) appPortsOnly=\(appPortsOnly)"
            reportLines.append(summary)

            // Guard core safety: Claude CLI dir must never be preselected (AppPorts surfaces it as opt-in holdback);
            // Zed shared dir must stay excluded by both.
            if fixture.bundleID == "com.anthropic.claudefordesktop" {
                XCTAssertTrue(appPortsDiscovered.contains("~/.claude"))
                XCTAssertFalse(appPortsPreselected.contains("~/.claude"))
                XCTAssertFalse(mole.discovered.contains("~/.claude"))
            }
            if fixture.bundleID == "dev.zed.Zed-Nightly" {
                XCTAssertFalse(appPortsDiscovered.contains("~/Library/Application Support/Zed"))
                XCTAssertFalse(mole.discovered.contains("~/Library/Application Support/Zed"))
            }
            if fixture.bundleID == "com.google.Chrome" {
                XCTAssertFalse(appPortsPreselected.contains("~/Library/Application Support/Google/Chrome"))
                XCTAssertFalse(mole.preselected.contains("~/Library/Application Support/Google/Chrome"))
            }
        }

        let header = "MOLE_COMPARISON_SUMMARY matched=\(totalMatched)/\(totalMoleFound) selectionAgreement=\(totalSelectionMatches)/\(totalMatched)"
        let fullReport = ([header] + reportLines).joined(separator: "\n")
        let attachment = XCTAttachment(string: fullReport)
        attachment.name = "MoleComparisonReport"
        attachment.lifetime = .keepAlways
        add(attachment)

        // Write report to a stable scratch path if configured (via TEST_RUNNER_* or env).
        let outPath = ProcessInfo.processInfo.environment["TEST_RUNNER_APPPORTS_MOLE_REPORT_PATH"]
            ?? ProcessInfo.processInfo.environment["APPPORTS_MOLE_REPORT_PATH"]
        if let outPath, !outPath.isEmpty {
            try Data(fullReport.utf8).write(to: URL(fileURLWithPath: outPath))
        }
        // Assert AppPorts covers at least 90% of Mole's discovered user paths across the fixture suite.
        XCTAssertGreaterThanOrEqual(totalMatched, Int(Double(totalMoleFound) * 0.9), fullReport)
    }
}
