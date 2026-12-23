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

    @Test func removingDriveClearsOnlyMatchingImageRecordWhenImageFileIsMissing() throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var record = AppLibraryImageService.Record(
            imageURL: URL(fileURLWithPath: "/Volumes/data2/internal-storage/AppPorts.sparsebundle")
        )
        record.mountPath = "/Volumes/AppPorts"
        record.libraryPath = "/Volumes/AppPorts"
        record.volumeUUID = "0C27DA5D-32C1-4C1C-9AAC-A5F469E7FD6F"
        try AppLibraryImageRecovery.save(record, defaults: defaults)

        // An existing image is not stale and must survive removal of the drive.
        #expect(!AppLibraryImageRecovery.removeStaleRecord(
            matchingDrivePath: "/Volumes/AppPorts",
            driveVolumeUUID: record.volumeUUID,
            defaults: defaults,
            imageExists: { _ in true }
        ))
        #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == record)

        // A different drive must not clear this record.
        #expect(!AppLibraryImageRecovery.removeStaleRecord(
            matchingDrivePath: "/Volumes/Other",
            driveVolumeUUID: "OTHER-UUID",
            defaults: defaults,
            imageExists: { _ in false }
        ))
        #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == record)

        // Removing the matching drive clears the stale record, leaving files untouched.
        #expect(AppLibraryImageRecovery.removeStaleRecord(
            matchingDrivePath: "/Volumes/AppPorts",
            driveVolumeUUID: nil,
            defaults: defaults,
            imageExists: { _ in false }
        ))
        #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == nil)
    }

    @Test @MainActor func removingDriveClearsPublishedStaleImageRecord() throws {
        let suite = "AppLibraryImageRecoveryTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var record = AppLibraryImageService.Record(
            imageURL: URL(fileURLWithPath: "/Volumes/data2/internal-storage/AppPorts.sparsebundle")
        )
        record.mountPath = "/Volumes/AppPorts"
        record.libraryPath = "/Volumes/AppPorts"
        record.volumeUUID = "0C27DA5D-32C1-4C1C-9AAC-A5F469E7FD6F"
        try AppLibraryImageRecovery.save(record, defaults: defaults)

        let controller = AppLibraryImageController(defaults: defaults)
        #expect(controller.record == record)
        let drive = RegisteredExternalDrive(
            id: "uuid:" + record.volumeUUID!,
            path: "/Volumes/AppPorts",
            displayName: "AppPorts",
            volumeUUID: record.volumeUUID
        )
        #expect(controller.removeStaleRecord(matching: drive))
        #expect(controller.record == nil)
        #expect(AppLibraryImageRecovery.loadRecord(defaults: defaults) == nil)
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
