import CryptoKit
import Foundation
import XCTest
@testable import AppPorts

final class UpdateGuardianMaintenanceTests: XCTestCase {
    private var root: URL!
    private var dataDir: URL!
    private var recordsStore: AppSearchRecordStore!
    private var pauseStore: DiskEjectionPauseStore!
    private var lock: OperationLock!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UpdateGuardianMaint-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        dataDir = root.appendingPathComponent("AppSupport", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        recordsStore = AppSearchRecordStore(fileURL: dataDir.appendingPathComponent("app-search-records.json"))
        pauseStore = DiskEjectionPauseStore(directory: dataDir)
        lock = OperationLock(fileURL: dataDir.appendingPathComponent("operation.lock"), writerAdmissionCheck: {})
    }

    override func tearDownWithError() throws {
        if let root { try? fm.removeItem(at: root) }
    }

    private func makeRealApp(
        at url: URL,
        bundleID: String,
        shortVersion: String,
        buildVersion: String = "1",
        executableName: String = "DemoApp"
    ) throws {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": shortVersion,
            "CFBundleVersion": buildVersion,
            "CFBundleExecutable": executableName,
            "CFBundlePackageType": "APPL"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let execURL = macOS.appendingPathComponent(executableName)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
    }

    private func makeStubPortal(
        at localURL: URL,
        externalURL: URL,
        bundleID: String,
        shortVersion: String,
        buildVersion: String = "1"
    ) throws {
        let contents = localURL.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "\(bundleID).appports.stub",
            "AppPortsTargetBundleIdentifier": bundleID,
            PortalPresentation.versionKey: PortalPresentation.formatVersion,
            "CFBundleShortVersionString": shortVersion,
            "CFBundleVersion": buildVersion,
            "CFBundleExecutable": "launcher",
            "CFBundlePackageType": "APPL"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let launcherURL = macOS.appendingPathComponent("launcher")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: launcherURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherURL.path)
        try Data((externalURL.path + "\n").utf8).write(to: resources.appendingPathComponent("real_app_path.txt"))
    }

    private func saveRecord(
        name: String,
        localURL: URL,
        externalURL: URL,
        bundleID: String,
        volumeUUID: String? = nil,
        expectsLocalEntry: Bool = true,
        lifecycle: AppSearchLifecycle = .migrated
    ) throws {
        let record = AppSearchRecord(
            name: name,
            localPath: localURL.path,
            externalPath: externalURL.path,
            volumeUUID: volumeUUID,
            expectsLocalEntry: expectsLocalEntry,
            lifecycle: lifecycle,
            remainingExternal: nil,
            targetBundleIdentifier: bundleID
        )
        let data = try JSONEncoder().encode([record])
        try data.write(to: recordsStore.storageURL, options: .atomic)
    }

    // MARK: - 1. Silent Stub Portal Refresh

    func testPortalRefreshSkipsUnchangedPortalAndRefreshesOutdatedPortal() throws {
        let localURL = root.appendingPathComponent("Applications/Alpha.app")
        let externalURL = root.appendingPathComponent("External/Alpha.app")
        try makeRealApp(at: externalURL, bundleID: "com.example.alpha", shortVersion: "1.0", buildVersion: "10")
        try makeStubPortal(at: localURL, externalURL: externalURL, bundleID: "com.example.alpha", shortVersion: "1.0", buildVersion: "10")
        try saveRecord(name: "Alpha.app", localURL: localURL, externalURL: externalURL, bundleID: "com.example.alpha")

        let refreshCalls = RefBox<[URL]>([])
        let maintenance = UpdateGuardianMaintenance(
            records: recordsStore,
            dataDirectory: dataDir,
            operationLock: lock,
            ejectionPauses: pauseStore,
            homebrewRouting: nil,
            refreshPortalAction: { local, _ in
                refreshCalls.mutate { $0.append(local) }
                return true
            },
            isManagedPortalCheck: { url in
                FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Resources/real_app_path.txt").path)
            }
        )

        // Matching version -> fast read-only pre-check skips refresh entirely.
        XCTAssertFalse(maintenance.portalNeedsRefresh(localURL: localURL, externalURL: externalURL))
        let firstResult = maintenance.runMaintenancePass()
        XCTAssertTrue(firstResult.refreshedPortals.isEmpty)
        XCTAssertTrue(refreshCalls.value.isEmpty)

        // Simulate standalone update bumping external version to 2.0 -> triggers refresh.
        try fm.removeItem(at: externalURL)
        try makeRealApp(at: externalURL, bundleID: "com.example.alpha", shortVersion: "2.0", buildVersion: "20")
        XCTAssertTrue(maintenance.portalNeedsRefresh(localURL: localURL, externalURL: externalURL))

        let secondResult = maintenance.runMaintenancePass()
        XCTAssertEqual(secondResult.refreshedPortals.map(\.path), [localURL.path])
        XCTAssertEqual(refreshCalls.value.map(\.path), [localURL.path])

        // Pausing or excluding the external volume skips portal refresh completely.
        let excludedResult = maintenance.runMaintenancePass(excludedVolumePaths: [externalURL.deletingLastPathComponent().path])
        XCTAssertTrue(excludedResult.refreshedPortals.isEmpty)
        XCTAssertEqual(refreshCalls.value.count, 1)
    }

    // MARK: - 2. Local Newer Replacement (`待迁出`) Detection, Dedup & Safety

    func testDetectsNewerLocalReplacementDeduplicatesRenotifiesAndNeverAutoMigrates() throws {
        let localURL = root.appendingPathComponent("Applications/Beta.app")
        let externalURL = root.appendingPathComponent("External/Beta.app")
        try makeRealApp(at: externalURL, bundleID: "com.example.beta", shortVersion: "1.0", buildVersion: "10")
        try makeRealApp(at: localURL, bundleID: "com.example.beta", shortVersion: "2.0", buildVersion: "20")
        try saveRecord(name: "Beta.app", localURL: localURL, externalURL: externalURL, bundleID: "com.example.beta")

        let isPortal: @Sendable (URL) -> Bool = { url in
            FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Resources/real_app_path.txt").path)
        }
        let maintenance = UpdateGuardianMaintenance(
            records: recordsStore,
            dataDirectory: dataDir,
            operationLock: lock,
            ejectionPauses: pauseStore,
            homebrewRouting: nil,
            refreshPortalAction: { _, _ in false },
            isManagedPortalCheck: isPortal
        )

        // Pass 1: detects newer real local app without mutating either bundle.
        let pass1 = maintenance.runMaintenancePass()
        XCTAssertEqual(pass1.newlyDetectedReplacements.count, 1)
        XCTAssertEqual(pass1.activeReplacements.count, 1)
        let detected = try XCTUnwrap(pass1.newlyDetectedReplacements.first)
        XCTAssertEqual(detected.appName, "Beta.app")
        XCTAssertEqual(detected.localVersion, "2.0")
        XCTAssertEqual(detected.externalVersion, "1.0")
        XCTAssertFalse(isPortal(localURL), "Guardian must strictly never auto-migrate local replacements")
        XCTAssertTrue(fm.fileExists(atPath: externalURL.path))

        // Mark notified -> cold reload + pass 2 must not re-notify for the same version/identity.
        maintenance.markReplacementsNotified(pass1.newlyDetectedReplacements)
        let reloaded = UpdateGuardianMaintenance(
            records: recordsStore,
            dataDirectory: dataDir,
            operationLock: lock,
            ejectionPauses: pauseStore,
            homebrewRouting: nil,
            refreshPortalAction: { _, _ in false },
            isManagedPortalCheck: isPortal
        )
        let pass2 = reloaded.runMaintenancePass()
        XCTAssertTrue(pass2.newlyDetectedReplacements.isEmpty)
        XCTAssertEqual(pass2.activeReplacements.count, 1)
        XCTAssertEqual(reloaded.savedLocalReplacements().count, 1)

        // While external volume is paused/excluded, existing notice is preserved without touching external disk.
        let pausedPass = reloaded.runMaintenancePass(excludedVolumePaths: [externalURL.deletingLastPathComponent().path])
        XCTAssertTrue(pausedPass.newlyDetectedReplacements.isEmpty)
        XCTAssertEqual(pausedPass.activeReplacements.count, 1)

        // Installing an even newer 3.0 version locally emits a fresh notification.
        try fm.removeItem(at: localURL)
        try makeRealApp(at: localURL, bundleID: "com.example.beta", shortVersion: "3.0", buildVersion: "30")
        let pass3 = reloaded.runMaintenancePass()
        XCTAssertEqual(pass3.newlyDetectedReplacements.count, 1)
        XCTAssertEqual(pass3.newlyDetectedReplacements.first?.localVersion, "3.0")
        reloaded.markReplacementsNotified(pass3.newlyDetectedReplacements)

        // Once the user moves the app back out (restoring a Stub Portal), the notice is cleared automatically.
        try fm.removeItem(at: localURL)
        try makeStubPortal(at: localURL, externalURL: externalURL, bundleID: "com.example.beta", shortVersion: "3.0", buildVersion: "30")
        let pass4 = reloaded.runMaintenancePass()
        XCTAssertTrue(pass4.newlyDetectedReplacements.isEmpty)
        XCTAssertTrue(pass4.activeReplacements.isEmpty)
        XCTAssertTrue(reloaded.savedLocalReplacements().isEmpty)
    }

    func testDoesNotReportSameOrOlderLocalAppAsPendingMoveOut() throws {
        let localURL = root.appendingPathComponent("Applications/Gamma.app")
        let externalURL = root.appendingPathComponent("External/Gamma.app")
        try makeRealApp(at: externalURL, bundleID: "com.example.gamma", shortVersion: "2.0", buildVersion: "20")
        try makeRealApp(at: localURL, bundleID: "com.example.gamma", shortVersion: "2.0", buildVersion: "20")
        try saveRecord(name: "Gamma.app", localURL: localURL, externalURL: externalURL, bundleID: "com.example.gamma")

        let maintenance = UpdateGuardianMaintenance(
            records: recordsStore,
            dataDirectory: dataDir,
            operationLock: lock,
            ejectionPauses: pauseStore,
            homebrewRouting: nil,
            refreshPortalAction: { _, _ in false },
            isManagedPortalCheck: { _ in false }
        )

        let result = maintenance.runMaintenancePass()
        XCTAssertTrue(result.newlyDetectedReplacements.isEmpty)
        XCTAssertTrue(result.activeReplacements.isEmpty)
    }

    // MARK: - 3. Reporting Counts (Homebrew + Pending Move-Out)

    func testUpdateGuardianReportingCountsHomebrewAndPendingMoveOutWithoutLeakingPaths() throws {
        let localURL = root.appendingPathComponent("Applications/Delta.app")
        let externalURL = root.appendingPathComponent("External/Delta.app")
        try makeRealApp(at: externalURL, bundleID: "com.example.delta", shortVersion: "1.0")
        try makeRealApp(at: localURL, bundleID: "com.example.delta", shortVersion: "2.0")
        try saveRecord(name: "Delta.app", localURL: localURL, externalURL: externalURL, bundleID: "com.example.delta")

        let homebrewDir = dataDir.appendingPathComponent("homebrew-casks", isDirectory: true)
        try fm.createDirectory(at: homebrewDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: homebrewDir.appendingPathComponent("cask1.json"))
        try Data("{}".utf8).write(to: homebrewDir.appendingPathComponent("cask2.json"))

        let maintenance = UpdateGuardianMaintenance(
            records: recordsStore,
            dataDirectory: dataDir,
            operationLock: lock,
            ejectionPauses: pauseStore,
            homebrewRouting: nil,
            refreshPortalAction: { _, _ in false },
            isManagedPortalCheck: { _ in false }
        )
        _ = maintenance.runMaintenancePass()

        let suite = "UpdateGuardianReportingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: BackgroundAgentPreferences.updateGuardianKey)

        let snapshot = UpdateGuardianReporting.collect(defaults: defaults, dataDirectory: dataDir, readyPID: { 9001 })
        XCTAssertEqual(snapshot.monitoredCount, 1)
        XCTAssertEqual(snapshot.homebrewCount, 2)
        XCTAssertEqual(snapshot.pendingMoveOutCount, 1)

        let section = UpdateGuardianReporting.diagnosticSection(snapshot).joined(separator: "\n")
        XCTAssertTrue(section.contains("homebrew_count: 2"))
        XCTAssertTrue(section.contains("pending_move_out_count: 1"))
        XCTAssertFalse(section.contains("Delta"))
        XCTAssertFalse(section.contains("com.example.delta"))
    }

    // MARK: - 4. Homebrew Watch Targets & Offline Uninstall Safety

    func testHomebrewWatchTargetsPopulatedAndOfflineMissingCaskDoesNotRetireLocalPortal() throws {
        let caskroom = root.appendingPathComponent("Caskroom", isDirectory: true)
        let caskDir = caskroom.appendingPathComponent("demo-cask", isDirectory: true)
        let localURL = root.appendingPathComponent("Applications/BrewApp.app")
        let fakeVolume = URL(fileURLWithPath: "/Volumes/AppPortsNonexistentTestVolume-\(UUID().uuidString)")
        let externalURL = fakeVolume.appendingPathComponent("Apps/BrewApp.app")
        let recordsDir = dataDir.appendingPathComponent("homebrew-casks", isDirectory: true)
        try fm.createDirectory(at: caskroom, withIntermediateDirectories: true)
        try fm.createDirectory(at: recordsDir, withIntermediateDirectories: true)
        try makeStubPortal(at: localURL, externalURL: externalURL, bundleID: "com.example.brew", shortVersion: "1.0")
        try saveRecord(name: "BrewApp.app", localURL: localURL, externalURL: externalURL, bundleID: "com.example.brew")

        let roomIdentity = try DataPathIdentity.capture(caskroom)
        let registration = HomebrewCaskRouting.Registration(
            local: localURL,
            external: externalURL,
            cask: caskDir,
            caskroomIdentity: roomIdentity,
            originalTarget: localURL,
            originalExplicit: nil,
            volume: fakeVolume,
            volumeUUID: UUID().uuidString.uppercased(),
            bundleID: "com.example.brew"
        )
        let keyHex = UpdateGuardianMaintenanceTests.sha256Hex(HomebrewCaskRouting.localPath(localURL))
        let regFile = recordsDir.appendingPathComponent("\(keyHex).json")
        try JSONEncoder().encode(registration).write(to: regFile, options: .atomic)

        let routing = HomebrewCaskRouting(caskrooms: [caskroom], recordsDirectory: recordsDir)
        let maintenance = UpdateGuardianMaintenance(
            records: recordsStore,
            dataDirectory: dataDir,
            operationLock: lock,
            ejectionPauses: pauseStore,
            homebrewRouting: routing,
            refreshPortalAction: { _, _ in false }
        )

        let targets = maintenance.watchTargets()
        XCTAssertTrue(targets.localAppPaths.contains(localURL.standardizedFileURL.path))
        XCTAssertTrue(targets.homebrewCaskPaths.contains(caskDir.standardizedFileURL.path))
        XCTAssertEqual(targets.homebrewRecordsDirectory, recordsDir.standardizedFileURL.path)

        // Cask dir is absent, but external volume is offline -> guardian must NOT retire or trash the local stub!
        let result = maintenance.runMaintenancePass()
        XCTAssertTrue(result.retiredHomebrewLocals.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: localURL.path))
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private final class RefBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { self.storage = value }
    var value: T { lock.withLock { storage } }
    func mutate(_ block: (inout T) -> Void) { lock.withLock { block(&storage) } }
}
