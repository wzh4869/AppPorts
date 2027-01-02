import Darwin
import Foundation
import XCTest
@testable import AppPorts

final class AppRemnantScannerTests: XCTestCase {
    private var root: URL!
    private var home: URL { root.appendingPathComponent("Home", isDirectory: true) }
    private var darwinC: URL { root.appendingPathComponent("Darwin/C", isDirectory: true) }
    private var darwinT: URL { root.appendingPathComponent("Darwin/T", isDirectory: true) }
    private var sysLib: URL { root.appendingPathComponent("SystemLibrary", isDirectory: true) }
    private var sharedUsers: URL { root.appendingPathComponent("UsersShared", isDirectory: true) }
    private var receipts: URL { root.appendingPathComponent("Receipts", isDirectory: true) }
    private var localApps: URL { root.appendingPathComponent("LocalApps", isDirectory: true) }
    private var extLib: URL { root.appendingPathComponent("ExternalLib", isDirectory: true) }
    private var mountStore: ContainerMountStore!
    private var transferStore: AppTransferStore!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = try disposalFixtureRoot()
        for dir in [home, darwinC, darwinT, sysLib, sharedUsers, receipts, localApps, extLib] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        mountStore = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        transferStore = AppTransferStore(directoryURL: root.appendingPathComponent("transfers"))
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func makeScanner(externalApps: [AppItem] = [], workspaceLookup: @escaping @Sendable (String) -> URL? = { _ in nil }) -> AppRemnantScanner {
        AppRemnantScanner(environment: .init(
            homeDir: home,
            darwinCacheRoot: darwinC,
            darwinTempRoot: darwinT,
            systemLibraryRoot: sysLib,
            sharedUsersRoot: sharedUsers,
            receiptsRoot: receipts,
            localAppsRoots: [localApps],
            externalLibraryRoot: extLib,
            externalApps: externalApps,
            mountStore: mountStore,
            transferStore: transferStore,
            workspaceLookup: workspaceLookup,
            runner: ProcessCommandRunner(),
            measureSizes: true
        ))
    }

    @discardableResult
    private func createBundle(
        at url: URL,
        bundleID: String,
        shortName: String? = nil,
        executable: String? = nil,
        extraPlist: [String: Any] = [:]
    ) throws -> URL {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleIdentifier": bundleID]
        if let shortName { plist["CFBundleName"] = shortName }
        if let executable { plist["CFBundleExecutable"] = executable }
        for (k, v) in extraPlist { plist[k] = v }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return url
    }

    @discardableResult
    private func touchFile(_ url: URL, contents: Data = Data("x".utf8)) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url)
        return url
    }

    @discardableResult
    private func touchDir(_ url: URL, markerFile: String? = nil) throws -> URL {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        if let markerFile {
            try Data("data".utf8).write(to: url.appendingPathComponent(markerFile))
        }
        return url
    }

    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url)
    }

    // MARK: - AppMatchProfile Enhancements

    func testExtendedMatchProfileVariantsAndBoundaries() {
        let alfred = DataDirScanner.buildMatchProfile(
            bundleID: "com.runningwithcrayons.Alfred",
            appName: "Alfred 5",
            bundleShortName: "Alfred",
            includeExtendedVariants: true
        )
        XCTAssertTrue(alfred.exactLowerNames.contains("alfred"))

        let ayu = DataDirScanner.buildMatchProfile(
            bundleID: "one.ayugram.AyuGramDesktop",
            appName: "AyuGram",
            includeExtendedVariants: true
        )
        XCTAssertTrue(ayu.exactLowerNames.contains("ayugramdesktop"))
        XCTAssertTrue(ayu.exactLowerNames.contains("ayugram desktop"))

        let multiWord = DataDirScanner.buildMatchProfile(
            bundleID: "com.maestro.studio",
            appName: "Maestro Studio",
            includeExtendedVariants: true
        )
        XCTAssertTrue(multiWord.exactLowerNames.contains("maestro-studio"))
        XCTAssertTrue(multiWord.exactLowerNames.contains("maestro_studio"))
        XCTAssertTrue(multiWord.exactLowerNames.contains("maestrostudio"))

        let qoder = DataDirScanner.buildMatchProfile(
            bundleID: "com.qoder.app",
            appName: "Qoder",
            includeExtendedVariants: true
        )
        XCTAssertTrue(qoder.channelExactBundleNames.contains("com.qoder.app.stable"))
        // Distinct channel isolation must remain intact in shared matcher.
        XCTAssertFalse(DataDirScanner.matchesCandidateDirectory(name: "com.qoder.app.beta", depth: 1, parentName: nil, profile: qoder))
    }

    // MARK: - LocalTrashTarget TOCTOU

    func testLocalTrashTargetRejectsKindMismatchReplacementAndDigestTampering() throws {
        let dir = try touchDir(home.appendingPathComponent("Library/Caches/org.test.app"), markerFile: "a")
        let file = try touchFile(home.appendingPathComponent("Library/LaunchAgents/org.test.app.plist"), contents: Data("v1".utf8))
        let link = home.appendingPathComponent("Library/Caches/org.test.link")
        try fm.createSymbolicLink(at: link, withDestinationURL: dir)

        XCTAssertThrowsError(try LocalTrashTarget.capture(home, under: home, expectedKind: .directory))
        XCTAssertThrowsError(try LocalTrashTarget.capture(file, under: home, expectedKind: .directory))

        let dirTarget = try LocalTrashTarget.capture(dir, under: home, expectedKind: .directory)
        let fileTarget = try LocalTrashTarget.capture(file, under: home, expectedKind: .regularFile, requireContentDigest: true)
        let linkTarget = try LocalTrashTarget.capture(link, under: home, expectedKind: .symbolicLink)

        try dirTarget.validate()
        try fileTarget.validate()
        try linkTarget.validate()

        // Mutating file bytes fails digest verification.
        try Data("v2".utf8).write(to: file)
        XCTAssertThrowsError(try fileTarget.validate())

        // Replacing directory with a new inode fails validation.
        let moved = root.appendingPathComponent("MovedDir")
        try fm.moveItem(at: dir, to: moved)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        XCTAssertThrowsError(try dirTarget.validate())
    }

    func testLocalTrashTargetPreservesPrivatePrefixForRealVarFoldersAndRejectsInternalSymlinks() async throws {
        // Use a real directory under /var/folders/.../T/ (via /var symlink) to verify `/private`
        // is preserved through realpath canonicalization rather than stripped by `.standardizedFileURL`.
        let rawTempPath = fm.temporaryDirectory.path
        let varRootPath = rawTempPath.hasPrefix("/private/var/")
            ? String(rawTempPath.dropFirst("/private".count))
            : rawTempPath
        let fixtureRoot = URL(fileURLWithPath: varRootPath, isDirectory: true)
            .appendingPathComponent("AppPortsDarwinCacheFixture-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixtureRoot) }

        let bundleCache = fixtureRoot.appendingPathComponent("codes.rambo.VirtualBuddy", isDirectory: true)
        _ = try touchDir(bundleCache, markerFile: "metal")

        // 1. Direct LocalTrashTarget capture under /var/folders/... preserves /private/var/... and validates.
        let captured = try LocalTrashTarget.capture(bundleCache, under: fixtureRoot, expectedKind: .directory)
        XCTAssertTrue(captured.url.path.hasPrefix("/private/var/"), "Expected /private/var prefix, got \(captured.url.path)")
        try captured.validate()

        // 2. Symlinked component *inside* the root must still be rejected.
        let realSub = try touchDir(fixtureRoot.appendingPathComponent("RealSub", isDirectory: true), markerFile: "x")
        let linkSub = fixtureRoot.appendingPathComponent("LinkSub", isDirectory: true)
        try fm.createSymbolicLink(at: linkSub, withDestinationURL: realSub)
        XCTAssertThrowsError(
            try LocalTrashTarget.capture(
                linkSub.appendingPathComponent("x"),
                under: fixtureRoot,
                expectedKind: .regularFile
            )
        )

        // 3. Full AppRemnantScanner discovers and preselects Darwin cache under real /var/folders/...
        let vbApp = try createBundle(at: extLib.appendingPathComponent("VirtualBuddy.app"), bundleID: "codes.rambo.VirtualBuddy")
        let vbItem = AppItem(name: "VirtualBuddy.app", path: vbApp, status: AppStatus.unlinked)
        let scanner = AppRemnantScanner(environment: AppRemnantScanner.Environment(
            homeDir: home,
            darwinCacheRoot: fixtureRoot,
            darwinTempRoot: nil,
            systemLibraryRoot: sysLib,
            sharedUsersRoot: sharedUsers,
            receiptsRoot: receipts,
            localAppsRoots: [localApps],
            externalLibraryRoot: extLib,
            externalApps: [],
            mountStore: mountStore,
            transferStore: transferStore,
            workspaceLookup: { _ in nil },
            runner: ProcessCommandRunner(),
            measureSizes: false
        ))
        let plan = await scanner.scan(
            for: vbItem,
            externalDisposal: try ExternalAppDisposal.prepare(vbItem, library: extLib, localApps: localApps)
        )
        let darwinCandidate = try XCTUnwrap(
            plan.candidates.first { $0.url.lastPathComponent == "codes.rambo.VirtualBuddy" }
        )
        XCTAssertTrue(darwinCandidate.url.path.hasPrefix("/private/var/"))
        XCTAssertEqual(darwinCandidate.selectionPolicy, .preselected)
        XCTAssertEqual(darwinCandidate.section, .safeAuto)
    }

    // MARK: - Full Discovery & Classification

    func testDiscoversFilesUUIDContainerEmbeddedHelperDarwinCacheLaunchAgentAndSystemReadOnly() async throws {
        let appURL = try createBundle(
            at: extLib.appendingPathComponent("Acme Studio.app"),
            bundleID: "com.acme.studio",
            executable: "AcmeStudio",
            extraPlist: ["SMPrivilegedExecutables": ["com.acme.helper": "identifier com.acme.helper"]]
        )
        // Embedded extension + ignored Sparkle helper
        try createBundle(
            at: appURL.appendingPathComponent("Contents/PlugIns/Share.appex"),
            bundleID: "com.acme.studio.share"
        )
        try createBundle(
            at: appURL.appendingPathComponent("Contents/Frameworks/Updater.xpc"),
            bundleID: "org.sparkle-project.Downloader"
        )

        let lib = home.appendingPathComponent("Library")
        let supportOwn = try touchDir(lib.appendingPathComponent("Application Support/com.acme.studio"), markerFile: "db")
        let cacheOwn = try touchDir(lib.appendingPathComponent("Caches/com.acme.studio"), markerFile: "c")
        let cacheShipIt = try touchDir(lib.appendingPathComponent("Caches/com.acme.studio.ShipIt"), markerFile: "u")
        let cacheUpdater = try touchDir(lib.appendingPathComponent("Caches/acme-studio-updater"), markerFile: "u")
        let prefPlist = try touchFile(lib.appendingPathComponent("Preferences/com.acme.studio.plist"))
        let byHostOwn = try touchFile(lib.appendingPathComponent("Preferences/ByHost/com.acme.studio.AABBCCDD-1122.plist"))
        let byHostOther = try touchFile(lib.appendingPathComponent("Preferences/ByHost/com.acme.studio.ce.AABBCCDD-1122.plist"))
        let cookie = try touchFile(lib.appendingPathComponent("Cookies/com.acme.studio.binarycookies"))
        let httpCookie = try touchFile(lib.appendingPathComponent("HTTPStorages/com.acme.studio.binarycookies"))
        let synced = try touchFile(lib.appendingPathComponent("SyncedPreferences/com.acme.studio.plist"))
        let sfl = try touchFile(lib.appendingPathComponent("Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/com.acme.studio.sfl3"))
        let crash = try touchFile(lib.appendingPathComponent("Application Support/CrashReporter/AcmeStudio_1234.plist"))
        let diag = try touchFile(lib.appendingPathComponent("Logs/DiagnosticReports/AcmeStudio-2026-12-01.ips"))
        let embeddedPrefs = try touchFile(lib.appendingPathComponent("Preferences/com.acme.studio.share.plist"))
        let sparkleIgnored = try touchFile(lib.appendingPathComponent("Preferences/org.sparkle-project.Downloader.plist"))
        let groupDir = try touchDir(lib.appendingPathComponent("Group Containers/TEAM12.com.acme.studio"), markerFile: "g")

        let uuidContainer = lib.appendingPathComponent("Containers/11111111-2222-3333-4444-555555555555")
        try writePlist(["MCMMetadataIdentifier": "com.acme.studio"], to: uuidContainer.appendingPathComponent(".com.apple.containermanagerd.metadata.plist"))

        let darwinCache = try touchDir(darwinC.appendingPathComponent("com.acme.studio"), markerFile: "d")
        let darwinWebKit = try touchDir(darwinC.appendingPathComponent("com.apple.WebKit.Networking+com.acme.studio"), markerFile: "w")

        let agent = lib.appendingPathComponent("LaunchAgents/com.acme.customagent.plist")
        try writePlist(["Label": "com.acme.customagent", "Program": appURL.appendingPathComponent("Contents/MacOS/helper").path], to: agent)

        let manifest = lib.appendingPathComponent("Application Support/Google/Chrome/NativeMessagingHosts/com.acme.host.json")
        let manifestData = try JSONSerialization.data(withJSONObject: ["path": appURL.appendingPathComponent("Contents/MacOS/nmh").path])
        try touchFile(manifest, contents: manifestData)

        // System-level read-only items
        let sysSupport = try touchDir(sysLib.appendingPathComponent("Application Support/Acme Studio"), markerFile: "s")
        let sysHelper = try touchFile(sysLib.appendingPathComponent("PrivilegedHelperTools/com.acme.helper"))
        let sysAssoc = sysLib.appendingPathComponent("LaunchDaemons/com.acme.assoc.plist")
        try writePlist(["AssociatedBundleIdentifiers": ["com.acme.studio"]], to: sysAssoc)
        let sysSharedAssoc = sysLib.appendingPathComponent("LaunchDaemons/com.acme.shared.plist")
        try writePlist(["AssociatedBundleIdentifiers": ["com.acme.studio", "com.acme.other"]], to: sysSharedAssoc)
        let sharedDir = try touchDir(sharedUsers.appendingPathComponent("Acme Studio"), markerFile: "sh")

        let appItem = AppItem(name: "Acme Studio.app", path: appURL, status: AppStatus.unlinked)
        let disposal = try ExternalAppDisposal.prepare(appItem, library: extLib, localApps: localApps)
        let plan = await makeScanner().scan(for: appItem, externalDisposal: disposal)
        let byPath = Dictionary(uniqueKeysWithValues: plan.candidates.map { ($0.id, $0) })

        for expectedPreselected in [
            supportOwn, cacheOwn, cacheShipIt, cacheUpdater, prefPlist, byHostOwn,
            cookie, httpCookie, synced, sfl, crash, diag, embeddedPrefs,
            uuidContainer, darwinCache, darwinWebKit, agent
        ] {
            XCTAssertEqual(byPath[expectedPreselected.standardizedFileURL.path]?.selectionPolicy, .preselected,
                           "Expected preselected: \(expectedPreselected.lastPathComponent)")
        }

        XCTAssertNil(byPath[byHostOther.standardizedFileURL.path], "Sibling channel ByHost plist must not match")
        XCTAssertNil(byPath[sparkleIgnored.standardizedFileURL.path], "Sparkle shared helper must be ignored")

        XCTAssertEqual(byPath[groupDir.standardizedFileURL.path]?.selectionPolicy, .unselectedHoldback)
        XCTAssertEqual(byPath[manifest.standardizedFileURL.path]?.selectionPolicy, .unselectedHoldback)

        for expectedSys in [sysSupport, sysHelper, sysAssoc, sharedDir] {
            let cand = byPath[expectedSys.standardizedFileURL.path]
            XCTAssertEqual(cand?.selectionPolicy, .readOnlySystem, expectedSys.lastPathComponent)
            XCTAssertEqual(cand?.action, AppRemnantCandidate.ExecutionAction.none, expectedSys.lastPathComponent)
        }
        XCTAssertNil(byPath[sysSharedAssoc.standardizedFileURL.path], "Multi-owner AssociatedBundleIdentifiers must be skipped")
    }

    // MARK: - Product Rules, Hard Protections & Holdbacks

    func testProductRulesIndependentCLIProtectionAndHoldbacks() async throws {
        // Claude Desktop collects Claude-3p and surfaces ~/.claude as an unselected CLI-shared holdback
        let claudeURL = try createBundle(at: extLib.appendingPathComponent("Claude.app"), bundleID: "com.anthropic.claudefordesktop")
        let claudeCLI = try touchDir(home.appendingPathComponent(".claude"), markerFile: "cfg")
        let claude3p = try touchDir(home.appendingPathComponent("Library/Application Support/Claude-3p"), markerFile: "data")
        let claude3pLog = try touchDir(home.appendingPathComponent("Library/Logs/Claude-3p"), markerFile: "log")
        let steam = try touchDir(home.appendingPathComponent("Library/Application Support/Steam/Claude"), markerFile: "game")
        let edrDarwin = try touchDir(darwinC.appendingPathComponent("com.crowdstrike.falcon"), markerFile: "sec")

        let claudeItem = AppItem(name: "Claude.app", path: claudeURL, status: AppStatus.unlinked)
        let claudePlan = await makeScanner().scan(
            for: claudeItem,
            externalDisposal: try ExternalAppDisposal.prepare(claudeItem, library: extLib, localApps: localApps)
        )
        let claudePaths = Dictionary(uniqueKeysWithValues: claudePlan.candidates.map { ($0.id, $0) })
        let claudeCLICandidate = try XCTUnwrap(claudePaths[claudeCLI.standardizedFileURL.path])
        XCTAssertEqual(claudeCLICandidate.selectionPolicy, .unselectedHoldback)
        XCTAssertEqual(claudeCLICandidate.section, .personalHoldback)
        XCTAssertEqual(claudeCLICandidate.detailNote, "可能与同名终端 CLI 共用，按需手动勾选".localized)
        XCTAssertNil(claudePaths[steam.standardizedFileURL.path])
        XCTAssertNil(claudePaths[edrDarwin.standardizedFileURL.path])
        XCTAssertEqual(claudePaths[claude3p.standardizedFileURL.path]?.selectionPolicy, .unselectedHoldback)
        XCTAssertEqual(claudePaths[claude3pLog.standardizedFileURL.path]?.selectionPolicy, .preselected)

        // OpenCode Desktop surfaces ~/.opencode and XDG config/cache/share/state dirs as unselected CLI-shared holdbacks
        let opencodeURL = try createBundle(at: extLib.appendingPathComponent("OpenCode.app"), bundleID: "ai.opencode.desktop")
        let opencodeDot = try touchDir(home.appendingPathComponent(".opencode"), markerFile: "bin")
        let opencodeConfig = try touchDir(home.appendingPathComponent(".config/opencode"), markerFile: "config.json")
        let opencodeCache = try touchDir(home.appendingPathComponent(".cache/opencode"), markerFile: "cache")
        let opencodeShare = try touchDir(home.appendingPathComponent(".local/share/opencode"), markerFile: "storage")
        let opencodeState = try touchDir(home.appendingPathComponent(".local/state/opencode"), markerFile: "state")
        let opencodePlainHomeDir = try touchDir(home.appendingPathComponent("opencode"), markerFile: "user-project")
        let opencodeItem = AppItem(name: "OpenCode.app", path: opencodeURL, status: AppStatus.unlinked)
        let opencodePlan = await makeScanner().scan(
            for: opencodeItem,
            externalDisposal: try ExternalAppDisposal.prepare(opencodeItem, library: extLib, localApps: localApps)
        )
        let opencodePaths = Dictionary(uniqueKeysWithValues: opencodePlan.candidates.map { ($0.id, $0) })
        for expected in [opencodeDot, opencodeConfig, opencodeCache, opencodeShare, opencodeState] {
            let cand = try XCTUnwrap(opencodePaths[expected.standardizedFileURL.path], "Expected \(expected.path)")
            XCTAssertEqual(cand.selectionPolicy, .unselectedHoldback, expected.path)
            XCTAssertEqual(cand.section, .personalHoldback, expected.path)
            XCTAssertEqual(cand.detailNote, "可能与同名终端 CLI 共用，按需手动勾选".localized, expected.path)
        }
        // Regular non-dot folder ~/opencode must never be scanned as a CLI dotfolder
        XCTAssertNil(opencodePaths[opencodePlainHomeDir.standardizedFileURL.path])

        // Chrome browser profile & Spotify cache must stay unselected holdback
        let chromeURL = try createBundle(at: extLib.appendingPathComponent("Google Chrome.app"), bundleID: "com.google.Chrome")
        let chromeProfile = try touchDir(home.appendingPathComponent("Library/Application Support/Google/Chrome"), markerFile: "Bookmarks")
        let chromeItem = AppItem(name: "Google Chrome.app", path: chromeURL, status: AppStatus.unlinked)
        let chromePlan = await makeScanner().scan(
            for: chromeItem,
            externalDisposal: try ExternalAppDisposal.prepare(chromeItem, library: extLib, localApps: localApps)
        )
        XCTAssertEqual(chromePlan.candidates.first { $0.id == chromeProfile.standardizedFileURL.path }?.selectionPolicy, .unselectedHoldback)

        // Feishu exact folder + WorkBuddy KnownDotFolder reverse mapping
        let larkURL = try createBundle(at: extLib.appendingPathComponent("Feishu.app"), bundleID: "com.electron.lark")
        let larkData = try touchDir(home.appendingPathComponent("Library/Application Support/LarkShell"), markerFile: "db")
        let larkItem = AppItem(name: "Feishu.app", path: larkURL, status: AppStatus.unlinked)
        let larkPlan = await makeScanner().scan(
            for: larkItem,
            externalDisposal: try ExternalAppDisposal.prepare(larkItem, library: extLib, localApps: localApps)
        )
        XCTAssertEqual(larkPlan.candidates.first { $0.id == larkData.standardizedFileURL.path }?.selectionPolicy, .preselected)

        let wbURL = try createBundle(at: extLib.appendingPathComponent("WorkBuddy.app"), bundleID: "com.tencent.workbuddy.mac")
        let wbDot = try touchDir(home.appendingPathComponent(".workbuddy"), markerFile: "session")
        let wbItem = AppItem(name: "WorkBuddy.app", path: wbURL, status: AppStatus.unlinked)
        let wbPlan = await makeScanner().scan(
            for: wbItem,
            externalDisposal: try ExternalAppDisposal.prepare(wbItem, library: extLib, localApps: localApps)
        )
        XCTAssertEqual(wbPlan.candidates.first { $0.id == wbDot.standardizedFileURL.path }?.selectionPolicy, .unselectedHoldback)

        // JetBrains selector
        let pycharmURL = try createBundle(
            at: extLib.appendingPathComponent("PyCharm.app"),
            bundleID: "com.jetbrains.pycharm",
            extraPlist: ["JVMOptions": ["Properties": ["idea.paths.selector": "PyCharm2026.2"]]]
        )
        let pySupport = try touchDir(home.appendingPathComponent("Library/Application Support/JetBrains/PyCharm2026.2"), markerFile: "cfg")
        let pyCache = try touchDir(home.appendingPathComponent("Library/Caches/JetBrains/PyCharm2026.2"), markerFile: "idx")
        let pyItem = AppItem(name: "PyCharm.app", path: pycharmURL, status: AppStatus.unlinked)
        let pyPlan = await makeScanner().scan(
            for: pyItem,
            externalDisposal: try ExternalAppDisposal.prepare(pyItem, library: extLib, localApps: localApps)
        )
        XCTAssertEqual(pyPlan.candidates.first { $0.id == pySupport.standardizedFileURL.path }?.selectionPolicy, .unselectedHoldback)
        XCTAssertEqual(pyPlan.candidates.first { $0.id == pyCache.standardizedFileURL.path }?.selectionPolicy, .preselected)
    }

    // MARK: - Surviving Copy & Managed Data Guards

    func testSurvivingCopyBlocksLocalCleanupAndFamilySiblingProtectsSharedLeaves() async throws {
        // Same bundleID installed locally -> hard block all remnant cleanup
        let extApp = try createBundle(at: extLib.appendingPathComponent("Demo.app"), bundleID: "org.demo.app")
        try createBundle(at: localApps.appendingPathComponent("Demo.app"), bundleID: "org.demo.app")
        _ = try touchDir(home.appendingPathComponent("Library/Caches/org.demo.app"), markerFile: "c")

        let item = AppItem(name: "Demo.app", path: extApp, status: AppStatus.unlinked)
        let blockedPlan = await makeScanner().scan(
            for: item,
            externalDisposal: try ExternalAppDisposal.prepare(item, library: extLib, localApps: localApps)
        )
        guard case .sameBundleInstalled = blockedPlan.survivingCopy else {
            return XCTFail("Expected sameBundleInstalled guard")
        }
        XCTAssertTrue(blockedPlan.candidates.isEmpty)

        // Family sibling installed (Zed.app survives while removing Zed Nightly.app)
        let zedNightly = try createBundle(at: extLib.appendingPathComponent("Zed Nightly.app"), bundleID: "dev.zed.Zed-Nightly")
        try createBundle(at: localApps.appendingPathComponent("Zed.app"), bundleID: "dev.zed.Zed")
        let sharedDir = try touchDir(home.appendingPathComponent("Library/Application Support/Zed"), markerFile: "s")
        let nightlyCache = try touchDir(home.appendingPathComponent("Library/Caches/dev.zed.Zed-Nightly"), markerFile: "n")

        let nightlyItem = AppItem(name: "Zed Nightly.app", path: zedNightly, status: AppStatus.unlinked)
        let siblingPlan = await makeScanner().scan(
            for: nightlyItem,
            externalDisposal: try ExternalAppDisposal.prepare(nightlyItem, library: extLib, localApps: localApps)
        )
        guard case .familySiblingInstalled = siblingPlan.survivingCopy else {
            return XCTFail("Expected familySiblingInstalled guard")
        }
        XCTAssertNil(siblingPlan.candidates.first { $0.id == sharedDir.standardizedFileURL.path })
        XCTAssertNotNil(siblingPlan.candidates.first { $0.id == nightlyCache.standardizedFileURL.path })
    }

    func testChannelExactBundleDirectoryPreselectsOnlyWithoutFamilySiblingOrBrowserHoldback() async throws {
        // Without a family sibling, Application Support/<bundleID>.<channel> (e.g. com.qodercn.app.stable) is preselected.
        let qoderCN = try createBundle(at: extLib.appendingPathComponent("Qoder CN.app"), bundleID: "com.qodercn.app")
        let stableDir = try touchDir(home.appendingPathComponent("Library/Application Support/com.qodercn.app.stable"), markerFile: "db")
        let qoderItem = AppItem(name: "Qoder CN.app", path: qoderCN, status: AppStatus.unlinked)

        let soloPlan = await makeScanner().scan(
            for: qoderItem,
            externalDisposal: try ExternalAppDisposal.prepare(qoderItem, library: extLib, localApps: localApps)
        )
        let soloCandidate = try XCTUnwrap(soloPlan.candidates.first { $0.id == stableDir.standardizedFileURL.path })
        XCTAssertEqual(soloCandidate.selectionPolicy, .preselected)
        XCTAssertEqual(soloCandidate.section, .safeAuto)

        // With a surviving family sibling (Qoder CN Beta.app), keep it as unselected holdback.
        try createBundle(at: localApps.appendingPathComponent("Qoder CN Beta.app"), bundleID: "com.qodercn.app.beta")
        let siblingPlan = await makeScanner().scan(
            for: qoderItem,
            externalDisposal: try ExternalAppDisposal.prepare(qoderItem, library: extLib, localApps: localApps)
        )
        guard case .familySiblingInstalled = siblingPlan.survivingCopy else {
            return XCTFail("Expected familySiblingInstalled guard when Qoder CN Beta survives")
        }
        let siblingCandidate = try XCTUnwrap(siblingPlan.candidates.first { $0.id == stableDir.standardizedFileURL.path })
        XCTAssertEqual(siblingCandidate.selectionPolicy, .unselectedHoldback)
        XCTAssertEqual(siblingCandidate.section, .personalHoldback)

        // Browser holdback bundle IDs stay unselected even for <bundleID>.<channel>.
        let arcApp = try createBundle(at: extLib.appendingPathComponent("Arc.app"), bundleID: "company.thebrowser.browser")
        let arcStableDir = try touchDir(home.appendingPathComponent("Library/Application Support/company.thebrowser.browser.stable"), markerFile: "profile")
        let arcItem = AppItem(name: "Arc.app", path: arcApp, status: AppStatus.unlinked)
        let arcPlan = await makeScanner().scan(
            for: arcItem,
            externalDisposal: try ExternalAppDisposal.prepare(arcItem, library: extLib, localApps: localApps)
        )
        let arcCandidate = try XCTUnwrap(arcPlan.candidates.first { $0.id == arcStableDir.standardizedFileURL.path })
        XCTAssertEqual(arcCandidate.selectionPolicy, .unselectedHoldback)
        XCTAssertEqual(arcCandidate.section, .personalHoldback)
    }

    func testManagedSymlinkPairsExternalTargetAndMultiAppFolderSkipsScan() async throws {
        let appURL = try createBundle(at: extLib.appendingPathComponent("Paired.app"), bundleID: "org.paired.app")
        let extCache = try touchDir(extLib.appendingPathComponent("Caches/org.paired.app"), markerFile: "blob")
        let localCache = home.appendingPathComponent("Library/Caches/org.paired.app")
        try fm.createDirectory(at: localCache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: localCache, withDestinationURL: extCache)

        let identity = try DataPathIdentity.capture(extCache)
        let linkRecord = ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: localCache.standardizedFileURL.path,
            destinationPath: extCache.standardizedFileURL.path,
            destinationIdentity: identity,
            appName: "Paired.app",
            bundleIdentifier: "org.paired.app",
            dataDirType: DataDirType.caches.rawValue,
            createdAt: Date()
        )
        try mountStore.upsertManagedLink(linkRecord)

        let item = AppItem(name: "Paired.app", path: appURL, status: AppStatus.unlinked)
        let plan = await makeScanner().scan(
            for: item,
            externalDisposal: try ExternalAppDisposal.prepare(item, library: extLib, localApps: localApps)
        )
        let managed = try XCTUnwrap(plan.candidates.first { $0.id == localCache.standardizedFileURL.path })
        XCTAssertEqual(managed.section, .managedExternal)
        XCTAssertEqual(managed.itemKind, .managedLink)
        XCTAssertEqual(managed.selectionPolicy, .unselectedHoldback)
        if case .trashManagedLinkAndExternal(_, let extTarget, let rec) = managed.action {
            XCTAssertEqual(extTarget.url.standardizedFileURL.path, extCache.standardizedFileURL.path)
            XCTAssertEqual(rec, linkRecord)
        } else {
            XCTFail("Expected trashManagedLinkAndExternal action")
        }

        // Multi-app suite folder skips remnant scanning completely
        let suiteDir = extLib.appendingPathComponent("Suite")
        try createBundle(at: suiteDir.appendingPathComponent("A.app"), bundleID: "org.suite.a")
        try createBundle(at: suiteDir.appendingPathComponent("B.app"), bundleID: "org.suite.b")
        let suiteItem = AppItem(name: "Suite", path: suiteDir, status: AppStatus.unlinked, isFolder: true, appCount: 2)
        let suitePlan = await makeScanner().scan(
            for: suiteItem,
            externalDisposal: try ExternalAppDisposal.prepare(suiteItem, library: extLib, localApps: localApps)
        )
        XCTAssertTrue(suitePlan.isMultiAppFolderSkipped)
        XCTAssertTrue(suitePlan.candidates.isEmpty)
    }

    func testSurvivingCopyExcludesBoundPortalsButStillBlocksRealDuplicate() async throws {
        let extApp = try createBundle(at: extLib.appendingPathComponent("PortalTarget.app"), bundleID: "org.portal.target")
        let stubURL = localApps.appendingPathComponent("PortalTarget.app", isDirectory: true)
        try fm.createDirectory(at: stubURL.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: stubURL.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try PropertyListEncoder().encode([
            "CFBundleIdentifier": "org.portal.target.appports.stub",
            "AppPortsTargetBundleIdentifier": "org.portal.target"
        ]).write(to: stubURL.appendingPathComponent("Contents/Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: stubURL.appendingPathComponent("Contents/MacOS/launcher"))
        try Data(extApp.path.utf8).write(to: stubURL.appendingPathComponent("Contents/Resources/real_app_path.txt"))

        let identity = try XCTUnwrap(AppRemnantScanner.inspectIdentity(at: extApp))
        XCTAssertEqual(
            makeScanner().checkSurvivingCopy(for: identity, excluding: extApp, excludingPortals: [stubURL]),
            .none
        )

        // Adding a separate real copy still blocks local cleanup.
        let copy = try createBundle(at: localApps.appendingPathComponent("PortalTarget Copy.app"), bundleID: "org.portal.target")
        guard case .sameBundleInstalled(let surviving) = makeScanner().checkSurvivingCopy(
            for: identity, excluding: extApp, excludingPortals: [stubURL]
        ) else {
            return XCTFail("Expected surviving duplicate to trigger sameBundleInstalled")
        }
        XCTAssertEqual(surviving.standardizedFileURL.path, copy.standardizedFileURL.path)
    }

    func testDeduplicatesCaseInsensitiveAliasesAndDiscoversTopLevelSystemLibraryDir() async throws {
        let moleURL = try createBundle(at: extLib.appendingPathComponent("Mole.app"), bundleID: "com.tw93.MoleApp")
        let lowerCache = try touchDir(home.appendingPathComponent(".cache/mole"), markerFile: "cache.db")
        let topSysMole = try touchDir(sysLib.appendingPathComponent("Mole"), markerFile: "mole-admin")
        _ = try touchDir(sysLib.appendingPathComponent("Logs"), markerFile: "keep.log")

        let moleItem = AppItem(name: "Mole.app", path: moleURL, status: AppStatus.unlinked)
        let molePlan = await makeScanner().scan(
            for: moleItem,
            externalDisposal: try ExternalAppDisposal.prepare(moleItem, library: extLib, localApps: localApps)
        )

        let cacheMatches = molePlan.candidates.filter {
            $0.url.deletingLastPathComponent().standardizedFileURL.path == home.appendingPathComponent(".cache").standardizedFileURL.path
                && $0.url.lastPathComponent.lowercased() == "mole"
        }
        XCTAssertEqual(cacheMatches.count, 1)
        XCTAssertEqual(cacheMatches.first?.url.lastPathComponent, lowerCache.lastPathComponent)

        let sysMole = try XCTUnwrap(molePlan.candidates.first { $0.id == topSysMole.standardizedFileURL.path })
        XCTAssertEqual(sysMole.section, .systemReadOnly)
        XCTAssertEqual(sysMole.selectionPolicy, .readOnlySystem)
        XCTAssertEqual(sysMole.action, AppRemnantCandidate.ExecutionAction.none)

        // Protected standard /Library subdirectory names must never be surfaced as top-level remnants.
        let logsAppURL = try createBundle(at: extLib.appendingPathComponent("Logs.app"), bundleID: "com.example.logs")
        let logsItem = AppItem(name: "Logs.app", path: logsAppURL, status: AppStatus.unlinked)
        let logsPlan = await makeScanner().scan(
            for: logsItem,
            externalDisposal: try ExternalAppDisposal.prepare(logsItem, library: extLib, localApps: localApps)
        )
        let sysLogsPath = sysLib.appendingPathComponent("Logs").standardizedFileURL.path
        XCTAssertNil(logsPlan.candidates.first { $0.id == sysLogsPath })
    }
}
