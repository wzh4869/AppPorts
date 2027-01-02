import Darwin
import XCTest
@testable import AppPorts

/// Run alone under the isolated lifecycle host with two fresh coordinator images.
final class ExternalLinkRoundTripTests: XCTestCase {
    private struct Interrupted: Error {}

    func testReadOnlyDestinationIsRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        XCTAssertTrue(ExternalTransferDisk.isWritableDestination(root))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        XCTAssertFalse(ExternalTransferDisk.isWritableDestination(root))
    }

    func testPrivateImagesRelocateAndRestore() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let first = env["APPPORTS_REAL_MOUNT_ROOT"], let second = env["APPPORTS_SECOND_MOUNT_ROOT"],
              first != second, Bundle.main.bundleIdentifier == "org.appports.validation.lifecycle" else {
            throw XCTSkip("Requires two private images and the isolated test host")
        }
        let a = try RealMountFixture()
        let b = try Self.fixture(second, restoring: first)
        try requireRealMount(a.record.containerUUID != b.record.containerUUID && a.record.imageIdentity != b.record.imageIdentity,
                             "Expected independent images")
        let firstDisk = try await verifiedRoot(a)
        let secondDisk = try await verifiedRoot(b)
        try requireRealMount(ExternalTransferDisk.isWritableDestination(secondDisk), "Expected a writable second image")
        let local = a.home.appendingPathComponent("Applications/Fixture.app")
        let old = firstDisk.appendingPathComponent("Fixture.app")
        let new = secondDisk.appendingPathComponent("Fixture.app")
        let journal = a.root.appendingPathComponent("Journal")
        let facts = SignatureFactStore(backupDirectoryURL: a.root.appendingPathComponent("Backups"))
        var copies = 0
        func service(stoppingAt stop: AppTransferHooks.Checkpoint? = nil) -> AppMigrationService {
            AppMigrationService(dockShortcutUpdater: { _, _ in 0 }, transferStore: AppTransferStore(directoryURL: journal),
                signatureFactStore: facts, transferHooks: .init(checkpoint: { point, record in
                    guard record.direction == .relocate else { return }
                    if point == .copied {
                        copies += 1
                        XCTAssertEqual(record.sourcePath, old.path)
                        XCTAssertEqual(DiskUtility.mountedVolumeUUID(at: record.candidateURL), b.record.initialVolumeUUID)
                        XCTAssertEqual(AppScanner().resolveSizeCalculationURL(for: local).path, old.path)
                    }
                    if point == stop { throw Interrupted() }
                }), updaterCacheDirectory: a.root.appendingPathComponent("Caches"), runningApplications: { [] })
        }
        func app(_ url: URL) -> AppItem { .init(name: url.lastPathComponent, path: url, status: AppStatus.local) }
        let contents = local.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let executable = contents.appendingPathComponent("MacOS/Fixture")
        let bytes = Data("#!/bin/sh\nexit 0\n".utf8)
        try bytes.write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let info = ["CFBundleIdentifier": "org.appports.synthetic.fixture", "CFBundleExecutable": "Fixture",
                    "CFBundleName": "Fixture", "CFBundlePackageType": "APPL", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let initial = try await service().moveAndLink(appToMove: app(local), destinationURL: old,
                                                      isRunning: false, progressHandler: nil)
        try requireRealMount(initial.isComplete && AppScanner().resolveSizeCalculationURL(for: local).path == old.path,
                             initial.pendingMessage ?? "Initial migration failed")
        let store = AppTransferStore(directoryURL: journal)
        do {
            _ = try await service(stoppingAt: .portalPrepared).transferExternal(app: app(old), localEntry: local,
                                                                                destination: new, progress: nil)
            XCTFail("Expected pre-switch interruption")
        } catch is Interrupted { }
        let cancelled = try XCTUnwrap(store.records().first)
        _ = try await service().cancelTransfer(operationID: cancelled.operationID)
        try requireRealMount(try store.records().isEmpty && !AppTransferStore.exists(new)
            && AppScanner().resolveSizeCalculationURL(for: local).path == old.path && Data(contentsOf: old.appendingPathComponent("Contents/MacOS/Fixture")) == bytes,
            "Pre-switch cancellation changed the active application")
        let moved = try await service(stoppingAt: .entrySwitched).transferExternal(app: app(old), localEntry: local,
                                                                                  destination: new, progress: nil)
        try requireRealMount(try moved.isSwitchComplete && !moved.isComplete && AppTransferStore.exists(old)
            && AppScanner().resolveSizeCalculationURL(for: local).path == new.path, "Expected a committed switch awaiting cleanup")
        let pending = try XCTUnwrap(store.records().first)
        do {
            _ = try await service().cancelTransfer(operationID: pending.operationID)
            XCTFail("Cancellation after switch must be rejected")
        } catch { }
        let resumed = try await service().retryTransfer(operationID: pending.operationID)
        try requireRealMount(try resumed.isComplete && !AppTransferStore.exists(old) && copies == 2,
                             resumed.pendingMessage ?? "Recovery failed or copied the app again")
        let restored = try await service().moveBack(app: app(new), localDestinationURL: local, progressHandler: nil)
        try requireRealMount(try restored.transferResult.isComplete && store.records().isEmpty && !AppTransferStore.exists(new)
            && AppScanner().resolveSizeCalculationURL(for: local).path == local.path && Data(contentsOf: executable) == bytes,
            "Application restore lost content or left records")

        let lock = OperationLock(fileURL: a.root.appendingPathComponent("directory.lock"))
        try requireRealMount(await lock.acquire(timeout: 5), "Private operation lock unavailable")
        defer { lock.release() }
        let ledger = ContainerMountStore(fileURL: a.root.appendingPathComponent("data-records.plist"))
        let mover = DataDirMover(homeDir: a.home, store: ledger)
        let directory = a.home.appendingPathComponent(".test-external")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let payload = directory.appendingPathComponent("payload")
        let original = Data(repeating: 0x53, count: 65536)
        try original.write(to: payload)
        let item = DataDirItem(name: "Fixture", path: directory, type: .dotFolder, priority: .optional, description: "")
        _ = try await mover.migrateAndComplete(item: item, to: firstDisk, progressHandler: nil)
        let link = try XCTUnwrap(ledger.managedLink(forOriginalPath: directory.path))
        try requireRealMount(try directory.resolvingSymlinksInPath().path == link.destinationPath
            && link.destinationPath.hasPrefix(firstDisk.path + "/") && Data(contentsOf: payload) == original, "Wrong first directory")
        let added = directory.appendingPathComponent("live-write")
        try Data("A".utf8).write(to: added)
        let base = try ExternalTransfer.destinationBase(for: link, root: secondDisk, config: nil)
        let warning = try await mover.transferExternal(link: link, to: base, expectedRoot: secondDisk, progress: nil)
        let current = try XCTUnwrap(ledger.managedLink(forOriginalPath: directory.path))
        try requireRealMount(try warning == nil && !AppTransferStore.exists(URL(fileURLWithPath: link.destinationPath))
            && current.destinationPath.hasPrefix(secondDisk.path + "/") && directory.resolvingSymlinksInPath().path == current.destinationPath
            && Data(contentsOf: added) == Data("A".utf8), warning ?? "Wrong second directory")
        try Data("B".utf8).write(to: added)
        _ = try await mover.restoreAndComplete(item: item, progressHandler: nil)
        try requireRealMount(try ledger.managedLink(forOriginalPath: directory.path) == nil && ledger.transfers().isEmpty
            && ledger.pendingCleanups().isEmpty && !AppTransferStore.exists(URL(fileURLWithPath: current.destinationPath))
            && directory.resolvingSymlinksInPath().path == directory.path && Data(contentsOf: added) == Data("B".utf8)
            && Data(contentsOf: payload) == original, "Directory restore lost data or left records")
        _ = try await verifiedRoot(a)
        _ = try await verifiedRoot(b)
        try await verifyCustomDirectory(a, source: firstDisk, target: secondDisk, store: ledger, mover: mover)
        let report = ["targetFormat": BackingEngineRouter.detectFileSystem(at: secondDisk)?.displayName ?? "unknown", "customBase": secondDisk.path, "status": "passed", "nonceA": a.record.nonce, "nonceB": b.record.nonce,
                      "first": a.record.initialVolumeUUID, "second": b.record.initialVolumeUUID,
                      "app": "local-A-cancel-A-B-retry-local", "relocationCopies": String(copies),
                      "directory": "local-A-write-A-B-write-B-local", "originalBytes": String(original.count)]
        try DurableFileIO.write(try JSONEncoder().encode(report), to: a.root.appendingPathComponent("relocation.json"))
    }

    @MainActor
    private func verifyCustomDirectory(_ a: RealMountFixture, source: URL, target: URL,
                                       store: ContainerMountStore, mover: DataDirMover) async throws {
        let suite = "org.appports.test." + a.record.nonce
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let configs = CustomDirConfigStore(defaults: defaults)
        let path = a.home.appendingPathComponent("TransferFixture")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let config = CustomDirConfig(localPath: path.path, externalBasePath: source.path)
        try configs.insert(config, homeURL: a.home)
        let payload = path.appendingPathComponent("sample")
        try Data("custom".utf8).write(to: payload)
        let item = DataDirItem(name: "TransferFixture", path: path, type: .custom, priority: .optional, description: "")
        _ = try await mover.migrateAndComplete(item: item, to: source, progressHandler: nil)
        let asset = try ExternalTransferSubject.directory(path).resolve(store: store)
        guard case .link(let original) = asset else { return XCTFail("Expected managed link") }
        let base = try ExternalTransfer.destinationBase(for: original, root: target, config: config)
        let warning = try await mover.transferExternal(link: original, to: base, expectedRoot: nil, progress: nil)
        try requireRealMount(warning == nil, warning ?? "Custom directory cleanup failed")
        try asset.updateCustomConfig(carrier: .link, base: base, store: configs)
        let saved = try XCTUnwrap(CustomDirConfig.loadSavedConfigs(defaults: defaults).first)
        XCTAssertEqual(saved.id, config.id)
        XCTAssertEqual(saved.externalBaseURL.path, target.path)
        XCTAssertEqual(saved.externalDestinationURL.path, path.resolvingSymlinksInPath().path)
        XCTAssertEqual(saved.carrier, .link)
        XCTAssertEqual(try store.managedLink(forOriginalPath: path.path)?.destinationPath, saved.externalDestinationURL.path)
        _ = try await mover.restoreAndComplete(item: item, progressHandler: nil)
        XCTAssertEqual(try Data(contentsOf: payload), Data("custom".utf8))
        XCTAssertTrue(try store.transfers().isEmpty && store.pendingCleanups().isEmpty)
    }

    private static func fixture(_ second: String, restoring first: String) throws -> RealMountFixture {
        try requireRealMount(setenv("APPPORTS_REAL_MOUNT_ROOT", second, 1) == 0, "Cannot select second fixture")
        defer { setenv("APPPORTS_REAL_MOUNT_ROOT", first, 1) }
        return try RealMountFixture()
    }

    private func verifiedRoot(_ fixture: RealMountFixture) async throws -> URL {
        let root = URL(fileURLWithPath: "/Volumes/AP-" + fixture.record.nonce)
        if BackingEngineRouter.detectFileSystem(at: root) == .hfsPlus {
            try fixture.requireOwnedFiles()
            let result = try await ProcessCommandRunner().run(executable: "/usr/bin/hdiutil", arguments: ["info", "-plist"], timeout: 45)
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: result.standardOutput, format: nil) as? [String: Any])
            let images = try XCTUnwrap(plist["images"] as? [[String: Any]])
            let matches = images.filter { image in
                guard let path = image["image-path"] as? String,
                      URL(fileURLWithPath: path).resolvingSymlinksInPath().path == fixture.image.path,
                      let devices = image["system-entities"] as? [[String: Any]] else { return false }
                return devices.contains { $0["mount-point"] as? String == root.path
                    && $0["dev-entry"] as? String == "/dev/" + fixture.record.initialVolumeDevice }
            }
            try requireRealMount(matches.count == 1, "Unverified HFS+ image")
        } else {
            let inventory = try await PrivateImageDiskRunner(fixture: fixture).inventory()
            try requireRealMount(inventory.volumes.count == 1, "Unexpected APFS inventory")
        }
        try requireRealMount(try DiskUtility.isMountPoint(root)
            && DiskUtility.mountedVolumeUUID(at: root) == fixture.record.initialVolumeUUID
            && String(contentsOf: root.appendingPathComponent("coordinator-sentinel.txt"), encoding: .utf8) == fixture.record.nonce,
            "Private image identity changed")
        return root
    }
}
