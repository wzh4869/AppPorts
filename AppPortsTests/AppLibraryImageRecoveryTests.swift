import Darwin
import Foundation
import Testing
@testable import AppPorts

private actor RecoveryInspectionRunner: ShellCommandRunning {
    let attachedImage: String?
    private(set) var calls = 0

    init(attachedImage: String? = nil) { self.attachedImage = attachedImage }

    func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
        calls += 1
        #expect(executable == "/usr/bin/hdiutil")
        #expect(arguments == ["info", "-plist"])
        let images: [[String: Any]] = attachedImage.map { [["image-path": $0, "system-entities": []]] } ?? []
        return ShellCommandResult(status: 0,
            standardOutput: try PropertyListSerialization.data(fromPropertyList: ["images": images], format: .binary, options: 0),
            standardError: Data(), timedOut: false)
    }
}

struct AppLibraryImageRecoveryTests {
    @Test func localImageFollowsVolumeUUIDAfterUSBMountPathChanges() throws {
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/Volumes/USB/Apps/Library.sparsebundle"))
        record.backingVolumeUUID = "VOLUME-USB"
        record.imageRelativePath = "Apps/Library.sparsebundle"
        let old = URL(fileURLWithPath: "/Volumes/USB")
        let new = URL(fileURLWithPath: "/Volumes/USB 1")
        let rebound = try AppLibraryImageRecovery.resolveLocalImage(record, mountedVolumes: [old, new],
            volumeUUID: { $0 == new ? "volume-usb" : "OTHER-DISK" })
        #expect(rebound.imagePath == "/Volumes/USB 1/Apps/Library.sparsebundle")
        #expect(rebound.mountPath == record.mountPath)
        #expect(rebound.backingVolumeUUID == record.backingVolumeUUID)
    }

    @Test func missingOrAmbiguousLocalVolumeNeverFallsBackToTheOldPath() throws {
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/Volumes/USB/Library.sparsebundle"))
        record.backingVolumeUUID = "VOLUME-USB"
        record.imageRelativePath = "Library.sparsebundle"
        let old = URL(fileURLWithPath: "/Volumes/USB")
        #expect(throws: (any Error).self) {
            try AppLibraryImageRecovery.resolveLocalImage(record, mountedVolumes: [old], volumeUUID: { _ in "OTHER-DISK" })
        }
        #expect(throws: (any Error).self) {
            try AppLibraryImageRecovery.resolveLocalImage(record,
                mountedVolumes: [old, URL(fileURLWithPath: "/Volumes/Clone")], volumeUUID: { _ in "VOLUME-USB" })
        }
    }

    @Test func localIdentityCannotBeOverwrittenByAnotherDiskAtTheSamePath() {
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/fixture/USB/Library.sparsebundle"))
        record.backingVolumeUUID = "VOLUME-USB"
        record.imageRelativePath = "Library.sparsebundle"
        #expect(AppLibraryImageRecovery.captureStorageLocation(record) == record)
    }

    @Test func localImageRecoveryRespectsExplicitDiskEjectionPause() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/fixture/USB/Library.sparsebundle"))
        record.backingVolumeUUID = "VOLUME-USB"
        record.imageRelativePath = "Library.sparsebundle"
        try AppLibraryImageRecovery.save(record, defaults: defaults)
        defaults.set(record.mountPath, forKey: "ExternalDrivePath")
        let disk = ExternalDiskInventory.Disk(deviceIdentifier: "disk99", connectionID: "fixture:99", displayName: "USB",
            volumeUUIDs: ["VOLUME-USB"], containerUUIDs: [], mountPaths: ["/fixture/USB"])
        let pause = DiskEjectionPauseStore.Pause(disk: disk)
        let runner = RecoveryInspectionRunner()
        await AppLibraryImageRecovery.recoverSelected(defaults: defaults,
            service: AppLibraryImageService(runner: runner, mountedUUID: { _ in nil }), runner: runner,
            ejection: .init(pauses: [pause]),
            findShare: { _ in Issue.record("USB must not connect to SMB"); return nil },
            connect: { _ in Issue.record("USB must not connect to SMB") })
        #expect(await runner.calls == 0)
        #expect(AppLibraryImageRecovery.selectedRecord(defaults: defaults) == record)
    }

    @Test func missingShareReconnectsEvenWhileImageDeviceStillLooksMounted() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/fixture/Apps.sparsebundle"))
        let uuid = UUID().uuidString
        record.volumeUUID = uuid
        record.networkShareURL = "smb://nas.local/Apps"
        record.imageRelativePath = "Apps.sparsebundle"
        try AppLibraryImageRecovery.save(record, defaults: defaults)
        defaults.set(record.mountPath, forKey: "ExternalDrivePath")
        var connected = false
        var attempts = 0
        let runner = RecoveryInspectionRunner()
        await AppLibraryImageRecovery.recoverSelected(defaults: defaults,
            service: AppLibraryImageService(runner: runner, mountedUUID: { _ in uuid }), runner: runner,
            findShare: { _ in connected ? URL(fileURLWithPath: "/fixture/Share") : nil },
            connect: { _ in attempts += 1; connected = true })
        #expect(attempts == 1)
        #expect(await runner.calls == 0)
        #expect(AppLibraryImageRecovery.selectedRecord(defaults: defaults) == record)
    }

    @Test func mountedVolumeDoesNotReconnectNASOrRunDiskCommands() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/fixture/Apps.sparsebundle"))
        let uuid = UUID().uuidString
        record.volumeUUID = uuid
        record.backingVolumeUUID = "VOLUME-USB"
        record.imageRelativePath = "Apps.sparsebundle"
        try AppLibraryImageRecovery.save(record, defaults: defaults)
        defaults.set(record.mountPath, forKey: "ExternalDrivePath")
        let runner = RecoveryInspectionRunner()
        await AppLibraryImageRecovery.recoverSelected(defaults: defaults,
            service: AppLibraryImageService(runner: runner, mountedUUID: { _ in uuid }), runner: runner,
            findShare: { _ in Issue.record("Mounted images must not reconnect their NAS"); return nil },
            connect: { _ in Issue.record("Mounted images must not connect a share") })
        #expect(await runner.calls == 0)
    }

    @Test func offlineShareRetainsRecordForLaterRetries() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/fixture/Apps.sparsebundle"))
        record.networkShareURL = "smb://nas.local/Apps"
        record.imageRelativePath = "Apps.sparsebundle"
        try AppLibraryImageRecovery.save(record, defaults: defaults)
        defaults.set(record.mountPath, forKey: "ExternalDrivePath")
        var attempts = 0
        let runner = RecoveryInspectionRunner()
        for _ in 0..<2 {
            await AppLibraryImageRecovery.recoverSelected(defaults: defaults,
                service: AppLibraryImageService(runner: runner, mountedUUID: { _ in nil }), runner: runner,
                findShare: { _ in nil }, connect: { _ in attempts += 1; throw CocoaError(.fileReadUnknown) })
        }
        #expect(attempts == 2)
        #expect(AppLibraryImageRecovery.selectedRecord(defaults: defaults) == record)
        #expect(await runner.calls == 0)
    }

    @Test func remappedShareRefusesToDuplicateAnOldUnmountedAttachment() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/fixture/OldShare/Apps.sparsebundle"))
        record.networkShareURL = "smb://nas.local/Apps"
        record.imageRelativePath = "Apps.sparsebundle"
        try AppLibraryImageRecovery.save(record, defaults: defaults)
        defaults.set(record.mountPath, forKey: "ExternalDrivePath")
        let runner = RecoveryInspectionRunner(attachedImage: record.imagePath)
        await AppLibraryImageRecovery.recoverSelected(defaults: defaults,
            service: AppLibraryImageService(runner: runner, mountedUUID: { _ in nil }), runner: runner,
            findShare: { _ in URL(fileURLWithPath: "/fixture/NewShare") },
            connect: { _ in Issue.record("Share is already connected") })
        #expect(await runner.calls == 1)
        #expect(AppLibraryImageRecovery.selectedRecord(defaults: defaults) == record)
    }

    @Test func shareAddressNeverPersistsPasswordOrURLParameters() throws {
        let source = try #require(URL(string: "smb://alice:secret@NAS.local/Apps?password=secret#secret"))
        let clean = try #require(AppLibraryImageRecovery.sanitizedShareURL(source))
        #expect(clean.absoluteString == "smb://alice@nas.local/Apps")
        #expect(AppLibraryImageRecovery.sanitizedShareURL(URL(string: "https://nas.local/Apps")!) == nil)
        #expect(AppLibraryImageRecovery.sanitizedShareURL(URL(string: "smb://nas.local/")!) == nil)
    }

    @Test func relativeImageLocationSurvivesShareMountNameChanges() {
        let relative = AppLibraryImageRecovery.relativeImagePath(
            image: URL(fileURLWithPath: "/Volumes/Apps/Library/My Apps.sparsebundle"),
            root: URL(fileURLWithPath: "/Volumes/Apps"))
        #expect(relative == "Library/My Apps.sparsebundle")
        #expect(AppLibraryImageRecovery.relativeImagePath(
            image: URL(fileURLWithPath: "/Volumes/Apps-other/Library.sparsebundle"),
            root: URL(fileURLWithPath: "/Volumes/Apps")) == nil)
    }

    @Test(arguments: ["../Other.sparsebundle", "/Other.sparsebundle", "A/../Other.sparsebundle",
                       "A//Other.sparsebundle", "A/./Other.sparsebundle", "Other.dmg", ""])
    func refusesRelativePathEscapes(path: String) {
        #expect(!AppLibraryImageRecovery.validRelativePath(path))
    }

    @Test func onlyCurrentlySelectedImageCanRecover() throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/Volumes/NAS/Apps.sparsebundle"))
        record.libraryPath = "/Volumes/Apps"
        defaults.set(try JSONEncoder().encode(record), forKey: AppLibraryImageService.preferenceKey)
        defaults.set("/Volumes/AnotherLibrary", forKey: "ExternalDrivePath")
        #expect(AppLibraryImageRecovery.selectedRecord(defaults: defaults) == nil)
        defaults.set("/Volumes/Apps", forKey: "ExternalDrivePath")
        #expect(AppLibraryImageRecovery.selectedRecord(defaults: defaults) == record)
    }

    @Test func legacyRecordRemainsReadableWithoutNetworkMetadata() throws {
        let data = Data(#"{"imagePath":"/Volumes/NAS/Apps.sparsebundle","mountPath":"/Volumes/Apps"}"#.utf8)
        let record = try JSONDecoder().decode(AppLibraryImageService.Record.self, from: data)
        #expect(record.networkShareURL == nil)
        #expect(record.imageRelativePath == nil)
        #expect(record.backingVolumeUUID == nil)
    }

    @Test func networkTimerIsLimitedToSelectedImageLibraries() {
        let basic = ContainerMountAgentInstaller.launchAgentPayload(executablePath: "/fixture/AppPorts")
        let images = ContainerMountAgentInstaller.launchAgentPayload(executablePath: "/fixture/AppPorts", recoverImages: true)
        #expect(basic["StartInterval"] == nil)
        #expect(images["StartInterval"] as? Int == 60)
    }

    @Test func imageOnlyLibraryKeepsTheAgentWithoutContainerRecords() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImageAgent-" + UUID().uuidString).appendingPathComponent("mounts.plist")
        let store = ContainerMountStore(fileURL: file)
        #expect(try ContainerMountAgentInstaller.requiresAgent(store: store, imageSelected: true))
        #expect(try !ContainerMountAgentInstaller.requiresAgent(store: store, imageSelected: false))
    }

    @Test @MainActor func removingDriveKeepsImageRecordWhenBackingVolumeIsDisconnected() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var record = AppLibraryImageService.Record(
            imageURL: URL(fileURLWithPath: "/Volumes/USB/Apps/AppPorts.sparsebundle")
        )
        record.mountPath = "/Volumes/AppPorts"
        record.libraryPath = "/Volumes/AppPorts"
        record.volumeUUID = "0C27DA5D-32C1-4C1C-9AAC-A5F469E7FD6F"
        record.backingVolumeUUID = "BACKING-USB-UUID"
        record.imageRelativePath = "Apps/AppPorts.sparsebundle"
        try AppLibraryImageRecovery.save(record, defaults: defaults)

        let service = AppLibraryImageService(files: AppLibraryImageFileAccess(inspect: { request in
            switch request {
            case .recordImageExists(let inspected):
                return .init(value: try AppLibraryImageFileAccess.evaluateRecordImageExists(
                    inspected,
                    resolveLocalImage: { _ in throw CocoaError(.fileNoSuchFile) }, // backing volume unplugged/unmounted
                    probeExists: { _ in
                        Issue.record("Disconnected backing volume must stop before probing image existence")
                        return false
                    }
                ))
            default:
                Issue.record("Unexpected request \(request)")
                throw CocoaError(.featureUnsupported)
            }
        }))
        let controller = Self.isolatedController(defaults: defaults, service: service)
        let drive = RegisteredExternalDrive(
            id: "uuid:" + record.volumeUUID!,
            path: "/Volumes/AppPorts",
            displayName: "AppPorts",
            volumeUUID: record.volumeUUID
        )
        let removed = await controller.removeStaleRecord(matching: drive)
        #expect(!removed)
        #expect(controller.record == record)
        #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == record)
    }

    @Test @MainActor func removingDriveKeepsImageRecordWhenNetworkShareIsOffline() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var record = Self.shareRecord(uuid: "0C27DA5D-32C1-4C1C-9AAC-A5F469E7FD6F")
        record.mountPath = "/Volumes/AppPorts"
        record.libraryPath = "/Volumes/AppPorts"
        try AppLibraryImageRecovery.save(record, defaults: defaults)

        let service = AppLibraryImageService(files: AppLibraryImageFileAccess(inspect: { request in
            switch request {
            case .recordImageExists(let inspected):
                return .init(value: try AppLibraryImageFileAccess.evaluateRecordImageExists(
                    inspected,
                    mountedShare: { _ in nil }, // share offline / not mounted
                    probeExists: { _ in
                        Issue.record("Offline share must stop before probing image existence")
                        return false
                    }
                ))
            default:
                Issue.record("Unexpected request \(request)")
                throw CocoaError(.featureUnsupported)
            }
        }))
        let controller = Self.isolatedController(defaults: defaults, service: service)
        let drive = RegisteredExternalDrive(id: "uuid:" + record.volumeUUID!, path: "/Volumes/AppPorts",
            displayName: "AppPorts", volumeUUID: record.volumeUUID)
        let removed = await controller.removeStaleRecord(matching: drive)
        #expect(!removed)
        #expect(controller.record == record)
        #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == record)
    }

    @Test @MainActor func removingDriveUsesBoundedProbeAndClearsConfirmedMissingImage() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var record = AppLibraryImageService.Record(
            imageURL: URL(fileURLWithPath: "/fixture/AppPorts.sparsebundle")
        )
        record.mountPath = "/Volumes/AppPorts"
        record.libraryPath = "/Volumes/AppPorts"
        record.volumeUUID = "0C27DA5D-32C1-4C1C-9AAC-A5F469E7FD6F"
        try AppLibraryImageRecovery.save(record, defaults: defaults)

        let drive = RegisteredExternalDrive(id: "uuid:" + record.volumeUUID!, path: "/Volumes/AppPorts",
            displayName: "AppPorts", volumeUUID: record.volumeUUID)

        // The bounded reader reports the image still present even though this fixture path
        // does not exist locally; the UI must not use FileManager on the main actor.
        let presentService = AppLibraryImageService(files: AppLibraryImageFileAccess(inspect: { request in
            switch request {
            case .recordImageExists:
                return .init(value: true)
            default:
                Issue.record("Unexpected request \(request)")
                throw CocoaError(.featureUnsupported)
            }
        }))
        let presentController = Self.isolatedController(defaults: defaults, service: presentService)
        let presentRemoved = await presentController.removeStaleRecord(matching: drive)
        #expect(!presentRemoved)
        #expect(presentController.record == record)

        // Missing image confirmed by the bounded reader: clear the stale record and sync agent.
        let missingService = AppLibraryImageService(files: AppLibraryImageFileAccess(inspect: { request in
            switch request {
            case .recordImageExists:
                return .init(value: false)
            default:
                Issue.record("Unexpected request \(request)")
                throw CocoaError(.featureUnsupported)
            }
        }))
        let syncCounter = Counter()
        let missingController = Self.isolatedController(defaults: defaults, service: missingService) {
            syncCounter.increment()
        }
        let missingRemoved = await missingController.removeStaleRecord(matching: drive)
        #expect(missingRemoved)
        #expect(missingController.record == nil)
        #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == nil)
        #expect(syncCounter.value == 1)
    }

    @Test @MainActor func removingDriveKeepsImageRecordWhenBoundedProbeFails() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var record = AppLibraryImageService.Record(
            imageURL: URL(fileURLWithPath: "/fixture/AppPorts.sparsebundle")
        )
        record.mountPath = "/Volumes/AppPorts"
        record.libraryPath = "/Volumes/AppPorts"
        record.volumeUUID = "0C27DA5D-32C1-4C1C-9AAC-A5F469E7FD6F"
        try AppLibraryImageRecovery.save(record, defaults: defaults)

        let service = AppLibraryImageService(files: AppLibraryImageFileAccess(inspect: { request in
            switch request {
            case .recordImageExists:
                throw CocoaError(.fileReadUnknown) // timed out / EACCES / I/O error
            default:
                Issue.record("Unexpected request \(request)")
                throw CocoaError(.featureUnsupported)
            }
        }))
        let controller = Self.isolatedController(defaults: defaults, service: service)
        let drive = RegisteredExternalDrive(id: "uuid:" + record.volumeUUID!, path: "/Volumes/AppPorts",
            displayName: "AppPorts", volumeUUID: record.volumeUUID)
        let removed = await controller.removeStaleRecord(matching: drive)
        #expect(!removed)
        #expect(controller.record == record)
        #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == record)
    }

    @Test func imageExistsProbeDistinguishesENOENTFromPermissionDenied() throws {
        guard geteuid() != 0 else { return }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImageExistsProbe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            _ = chmod(root.path, 0o700)
            try? FileManager.default.removeItem(at: root)
        }
        let existing = root.appendingPathComponent("Present.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        let missing = root.appendingPathComponent("Missing.sparsebundle", isDirectory: true)

        #expect(try AppLibraryImageFileAccess.lstatImageExists(at: existing.path) == true)
        #expect(try AppLibraryImageFileAccess.lstatImageExists(at: missing.path) == false)

        // Deny search permission on parent: lstat returns EACCES, never ENOENT.
        // The bounded reader must fail closed instead of misreporting missing.
        #expect(chmod(root.path, 0o000) == 0)
        #expect(throws: (any Error).self) {
            _ = try AppLibraryImageFileAccess.lstatImageExists(at: existing.path)
        }
        #expect(throws: (any Error).self) {
            _ = try AppLibraryImageFileAccess.lstatImageExists(at: missing.path)
        }
    }

    @Test func recordMatchesDriveRejectsConflictingVolumeUUIDsAtSamePath() {
        var record = AppLibraryImageService.Record(
            imageURL: URL(fileURLWithPath: "/Volumes/Host/AppPorts.sparsebundle")
        )
        record.mountPath = "/Volumes/AppPorts"
        record.libraryPath = "/Volumes/AppPorts"
        record.volumeUUID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"

        #expect(!AppLibraryImageRecovery.recordMatchesDrive(
            record,
            drivePath: "/Volumes/AppPorts",
            driveVolumeUUID: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
        ))
        #expect(AppLibraryImageRecovery.recordMatchesDrive(
            record,
            drivePath: "/Volumes/OtherPath",
            driveVolumeUUID: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        ))
        #expect(AppLibraryImageRecovery.recordMatchesDrive(
            record,
            drivePath: "/Volumes/AppPorts",
            driveVolumeUUID: nil
        ))
        #expect(AppLibraryImageRecovery.recordMatchesDrive(
            record,
            drivePath: "/Volumes/AppPorts/Apps",
            driveVolumeUUID: nil
        ))
        #expect(!AppLibraryImageRecovery.recordMatchesDrive(
            record,
            drivePath: "/Volumes/AppPorts2",
            driveVolumeUUID: nil
        ))
    }

    @Test @MainActor func removingDriveChecksExternalBackingStorageForLegacyRecordsIncludingCustomMounts() async throws {
        for imagePath in ["/Volumes/LegacySMB/AppPorts.sparsebundle", "/mnt/custom-nas/AppPorts.sparsebundle"] {
            let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }

            var record = AppLibraryImageService.Record(
                imageURL: URL(fileURLWithPath: imagePath)
            )
            record.mountPath = "/Volumes/AppPorts"
            record.libraryPath = "/Volumes/AppPorts"
            record.volumeUUID = "0C27DA5D-32C1-4C1C-9AAC-A5F469E7FD6F"
            try AppLibraryImageRecovery.save(record, defaults: defaults)

            let drive = RegisteredExternalDrive(id: "uuid:" + record.volumeUUID!, path: "/Volumes/AppPorts",
                displayName: "AppPorts", volumeUUID: record.volumeUUID)

            // When the external/remote backing storage is offline (unmounted), keep the record without probing ENOENT.
            let unmountedService = AppLibraryImageService(files: AppLibraryImageFileAccess(inspect: { request in
                switch request {
                case .recordImageExists(let inspected):
                    return .init(value: try AppLibraryImageFileAccess.evaluateRecordImageExists(
                        inspected,
                        isExternalBackingStorageOnline: { probedPath in
                            #expect(probedPath == imagePath)
                            return false
                        },
                        probeExists: { _ in
                            Issue.record("Unmounted legacy storage must not probe ENOENT")
                            return false
                        }
                    ))
                default:
                    Issue.record("Unexpected request \(request)")
                    throw CocoaError(.featureUnsupported)
                }
            }))
            let unmountedController = Self.isolatedController(defaults: defaults, service: unmountedService)
            #expect(await !unmountedController.removeStaleRecord(matching: drive))
            #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == record)

            // When the backing storage IS online (even without a volume UUID) and lstat reports ENOENT, clear it.
            let mountedService = AppLibraryImageService(files: AppLibraryImageFileAccess(inspect: { request in
                switch request {
                case .recordImageExists(let inspected):
                    return .init(value: try AppLibraryImageFileAccess.evaluateRecordImageExists(
                        inspected,
                        isExternalBackingStorageOnline: { probedPath in
                            #expect(probedPath == imagePath)
                            return true
                        },
                        probeExists: { probedPath in
                            #expect(probedPath == imagePath)
                            return false
                        }
                    ))
                default:
                    Issue.record("Unexpected request \(request)")
                    throw CocoaError(.featureUnsupported)
                }
            }))
            let mountedController = Self.isolatedController(defaults: defaults, service: mountedService)
            #expect(await mountedController.removeStaleRecord(matching: drive))
            #expect(mountedController.record == nil)
            #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == nil)
        }
    }

    @Test func recordImageExistsRevalidatesBackingStorageAfterENOENT() throws {
        // 1. Backing volume unmounts between initial resolve and ENOENT: must fail closed (throw), never return false.
        var uuidRecord = AppLibraryImageService.Record(
            imageURL: URL(fileURLWithPath: "/Volumes/USB/Apps/AppPorts.sparsebundle")
        )
        uuidRecord.backingVolumeUUID = "BACKING-USB-UUID"
        uuidRecord.imageRelativePath = "Apps/AppPorts.sparsebundle"
        var resolveAttempts = 0
        #expect(throws: (any Error).self) {
            _ = try AppLibraryImageFileAccess.evaluateRecordImageExists(
                uuidRecord,
                resolveLocalImage: { rec in
                    resolveAttempts += 1
                    if resolveAttempts == 1 { return rec }
                    throw CocoaError(.fileNoSuchFile) // unmounted before ENOENT revalidation
                },
                probeExists: { _ in false }
            )
        }
        #expect(resolveAttempts == 2)

        // 2. Network share unmounts between initial lookup and ENOENT: must fail closed.
        let shareRecord = Self.shareRecord(uuid: "0C27DA5D-32C1-4C1C-9AAC-A5F469E7FD6F")
        var shareAttempts = 0
        #expect(throws: (any Error).self) {
            _ = try AppLibraryImageFileAccess.evaluateRecordImageExists(
                shareRecord,
                mountedShare: { _ in
                    shareAttempts += 1
                    return shareAttempts == 1 ? URL(fileURLWithPath: "/Volumes/Share") : nil
                },
                probeExists: { _ in false }
            )
        }
        #expect(shareAttempts == 2)

        // 3. Unmount-then-remount window: first probe sees ENOENT while unmounted,
        // revalidation sees mount back, second probe sees the bundle -> returns true.
        var probeAttempts = 0
        let survivedRemount = try AppLibraryImageFileAccess.evaluateRecordImageExists(
            uuidRecord,
            resolveLocalImage: { $0 },
            probeExists: { _ in
                probeAttempts += 1
                return probeAttempts >= 2
            }
        )
        #expect(survivedRemount == true)
        #expect(probeAttempts == 2)

        // 4. Legacy custom mount unmounts between initial check and ENOENT: must fail closed.
        let legacyRecord = AppLibraryImageService.Record(
            imageURL: URL(fileURLWithPath: "/mnt/custom-nas/AppPorts.sparsebundle")
        )
        var legacyAttempts = 0
        #expect(throws: (any Error).self) {
            _ = try AppLibraryImageFileAccess.evaluateRecordImageExists(
                legacyRecord,
                isExternalBackingStorageOnline: { _ in
                    legacyAttempts += 1
                    return legacyAttempts == 1
                },
                probeExists: { _ in false }
            )
        }
        #expect(legacyAttempts == 2)
    }

    @Test func backingStorageOnlineRejectsInternalLocalPlaceholderDirectory() throws {
        // An unmounted custom mount point outside /Volumes reverts to an empty directory
        // on the internal local volume; evaluate(.recordImageExists) must fail closed.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CustomMountPlaceholder-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let imageRecord = AppLibraryImageService.Record(
            imageURL: root.appendingPathComponent("AppPorts.sparsebundle")
        )
        #expect(throws: (any Error).self) {
            _ = try AppLibraryImageFileAccess.evaluate(.recordImageExists(imageRecord))
        }

        // Also when the parent folder itself is absent under the internal volume.
        let missingSubdirRecord = AppLibraryImageService.Record(
            imageURL: root.appendingPathComponent("missing/AppPorts.sparsebundle")
        )
        #expect(throws: (any Error).self) {
            _ = try AppLibraryImageFileAccess.evaluate(.recordImageExists(missingSubdirRecord))
        }
    }

    @Test @MainActor func removingDriveReloadsPersistedRecordBeforeClearing() async throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var initial = AppLibraryImageService.Record(
            imageURL: URL(fileURLWithPath: "/fixture/AppPorts.sparsebundle")
        )
        initial.mountPath = "/Volumes/AppPorts"
        try AppLibraryImageRecovery.save(initial, defaults: defaults)

        let service = AppLibraryImageService(files: AppLibraryImageFileAccess(inspect: { request in
            switch request {
            case .recordImageExists:
                return .init(value: false)
            default:
                throw CocoaError(.featureUnsupported)
            }
        }))
        let controller = Self.isolatedController(defaults: defaults, service: service)

        // Simulate background agent updating the record in UserDefaults after controller init.
        var updated = initial
        updated.volumeUUID = "0C27DA5D-32C1-4C1C-9AAC-A5F469E7FD6F"
        updated.libraryPath = "/Volumes/AppPorts"
        try AppLibraryImageRecovery.save(updated, defaults: defaults)

        let drive = RegisteredExternalDrive(id: "uuid:" + updated.volumeUUID!, path: "/Volumes/AppPorts",
            displayName: "AppPorts", volumeUUID: updated.volumeUUID)
        #expect(await controller.removeStaleRecord(matching: drive))
        #expect(controller.record == nil)
        #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == nil)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
        func increment() { lock.lock(); count += 1; lock.unlock() }
    }

    @MainActor
    private static func isolatedController(
        defaults: UserDefaults,
        service: AppLibraryImageService,
        synchronizeAgent: @escaping @Sendable () async -> Void = {}
    ) -> AppLibraryImageController {
        let lockURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLibraryImageLock-\(UUID().uuidString).lock")
        return AppLibraryImageController(
            defaults: defaults,
            service: service,
            makeOperationLock: { OperationLock(fileURL: lockURL, writerAdmissionCheck: {}) },
            synchronizeAgent: synchronizeAgent
        )
    }

    private static func shareRecord(uuid: String) -> AppLibraryImageService.Record {
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/Volumes/Share/Apps.sparsebundle"))
        record.volumeUUID = uuid
        record.libraryPath = "/Volumes/Apps"
        record.networkShareURL = "smb://nas.local/Share"
        record.imageRelativePath = "Apps.sparsebundle"
        return record
    }

    /// Launch readiness may only read: share lookup and library UUID, never hdiutil or a reconnect.
    private static func launchService(runner: RecoveryInspectionRunner, share: String?, resolvedPath: String? = nil,
                                      mounted: String?) -> AppLibraryImageService {
        AppLibraryImageService(runner: runner, mountedUUID: { $0.path == "/Volumes/Apps" ? mounted : nil },
            files: AppLibraryImageFileAccess(inspect: { request in
                switch request {
                case .share:
                    return .init(path: share)
                case .resolve(var record):
                    record.imagePath = resolvedPath ?? record.imagePath
                    return .init(record: record)
                default:
                    Issue.record("Launch readiness must not run \(request)")
                    throw CocoaError(.featureUnsupported)
                }
            }))
    }

    @Test func launchReadinessAcceptsOnlyTheRecordedMountedShareImage() async throws {
        let uuid = UUID().uuidString
        let record = Self.shareRecord(uuid: uuid)
        let runner = RecoveryInspectionRunner()
        let none = DiskEjectionPauseStore.Snapshot(pauses: [])
        #expect(try await AppLibraryImageRecovery.isMountedForLaunch(record,
            service: Self.launchService(runner: runner, share: "/Volumes/Share", mounted: uuid.lowercased()), ejection: none))
        // Offline share, share remounted elsewhere, foreign library volume, or no verified UUID.
        for (share, mounted) in [(nil, uuid), ("/Volumes/Share 1", uuid), ("/Volumes/Share", UUID().uuidString),
                                 ("/Volumes/Share", nil)] as [(String?, String?)] {
            #expect(try await AppLibraryImageRecovery.isMountedForLaunch(record,
                service: Self.launchService(runner: runner, share: share, mounted: mounted), ejection: none) == false)
        }
        var unverified = record
        unverified.volumeUUID = nil
        #expect(try await AppLibraryImageRecovery.isMountedForLaunch(unverified,
            service: Self.launchService(runner: runner, share: "/Volumes/Share", mounted: uuid), ejection: none) == false)
        #expect(await runner.calls == 0)
    }

    @Test func launchReadinessDefersMovedOrPausedLocalImages() async throws {
        let uuid = UUID().uuidString
        var record = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/fixture/USB/Library.sparsebundle"))
        record.volumeUUID = uuid
        record.libraryPath = "/Volumes/Apps"
        record.backingVolumeUUID = "VOLUME-USB"
        record.imageRelativePath = "Library.sparsebundle"
        let runner = RecoveryInspectionRunner()
        let none = DiskEjectionPauseStore.Snapshot(pauses: [])
        #expect(try await AppLibraryImageRecovery.isMountedForLaunch(record,
            service: Self.launchService(runner: runner, share: nil, mounted: uuid), ejection: none))
        #expect(try await AppLibraryImageRecovery.isMountedForLaunch(record,
            service: Self.launchService(runner: runner, share: nil, resolvedPath: "/fixture/USB 1/Library.sparsebundle",
                                        mounted: uuid), ejection: none) == false)
        let disk = ExternalDiskInventory.Disk(deviceIdentifier: "disk99", connectionID: "fixture:99", displayName: "USB",
            volumeUUIDs: ["VOLUME-USB"], containerUUIDs: [], mountPaths: ["/fixture/USB"])
        let paused = DiskEjectionPauseStore.Snapshot(pauses: [DiskEjectionPauseStore.Pause(disk: disk)])
        #expect(try await AppLibraryImageRecovery.isMountedForLaunch(record,
            service: Self.launchService(runner: runner, share: nil, mounted: uuid), ejection: paused) == false)
        #expect(await runner.calls == 0)
    }
}
