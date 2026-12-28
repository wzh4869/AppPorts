import Foundation
import XCTest
@testable import AppPorts

final class AppIntentsServiceTests: XCTestCase {
    private func makeDrive(id: String = "DRIVE-1", name: String = "Samsung T7", path: String = "/Volumes/T7", uuid: String? = "UUID-T7") -> RegisteredExternalDrive {
        RegisteredExternalDrive(id: id, path: path, displayName: name, volumeUUID: uuid, formatHint: "APFS")
    }

    private func makeDeps(
        isBusy: Bool = false,
        drives: [RegisteredExternalDrive] = [],
        onlinePaths: Set<String> = ["/Volumes/T7"],
        pauseSnapshot: DiskEjectionPauseStore.Snapshot = DiskEjectionPauseStore.Snapshot(pauses: []),
        blockers: [OverviewDashboardModel.ActiveExternalApp] = [],
        quitError: Error? = nil,
        onQuit: (@Sendable ([OverviewDashboardModel.ActiveExternalApp]) -> Void)? = nil,
        ejectOutcome: DiskEjectionService.RequestOutcome = .physicalDiskRequested(
            DiskEjectionPauseStore.Pause(disk: ExternalDiskInventory.Disk(
                deviceIdentifier: "disk4",
                connectionID: "conn-1",
                displayName: "Samsung T7",
                volumeUUIDs: ["UUID-T7"],
                containerUUIDs: [],
                mountPaths: ["/Volumes/T7"]
            ))
        ),
        mountRecords: [ContainerMountRecord] = [],
        mountedPoints: Set<String> = [],
        customDirs: [CustomDirConfig] = [],
        appRecords: [AppSearchRecord] = [],
        appSizes: [String: AppSizeCacheStore.Entry] = [:],
        remountOutcomes: [ContainerVolumeMigrator.RemountOutcome] = [],
        onResumePauses: (@Sendable () -> Void)? = nil
    ) -> AppIntentsService.Dependencies {
        AppIntentsService.Dependencies(
            isAppBusy: { isBusy },
            registeredDrives: { drives },
            activeDrivePath: { drives.first?.path },
            isDriveOnline: { onlinePaths.contains($0.path) },
            driveCapacity: { _ in (available: 1_200_000_000_000, total: 2_000_000_000_000) },
            fileSystemName: { _ in "APFS" },
            loadPauseSnapshot: { pauseSnapshot },
            selectedLibraryImage: { nil },
            inspectBlockingApps: { _, _ in blockers },
            requestGracefulQuit: { apps in
                onQuit?(apps)
                if let quitError { throw quitError }
            },
            requestEject: { _ in ejectOutcome },
            refreshEjectionController: {},
            loadMountRecords: { mountRecords },
            isMountPointMounted: { mountedPoints.contains($0.path) },
            loadCustomDirConfigs: { customDirs },
            loadCachedAppSizes: { appSizes },
            loadAppSearchRecords: { appRecords },
            resumePauses: { _ in onResumePauses?() },
            remountRecords: { remountOutcomes },
            recoverSelectedLibraryImage: { _ in },
            notifyRecordsDidChange: {}
        )
    }

    func testEjectRejectsWhenBusyOrOffline() async {
        let drive = makeDrive()
        let busyService = AppIntentsService(dependencies: makeDeps(isBusy: true, drives: [drive]))
        do {
            _ = try await busyService.ejectExternalDrive()
            XCTFail("Expected appBusy error")
        } catch let error as ShortcutActionError {
            XCTAssertEqual(error, .appBusy)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let offlineService = AppIntentsService(dependencies: makeDeps(drives: [drive], onlinePaths: []))
        do {
            _ = try await offlineService.ejectExternalDrive()
            XCTFail("Expected driveOffline error")
        } catch let error as ShortcutActionError {
            XCTAssertEqual(error, .driveOffline("Samsung T7"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testEjectRespectsGracefulQuitDefaultAndOptIn() async throws {
        let drive = makeDrive()
        let blocker = OverviewDashboardModel.ActiveExternalApp(
            pid: 1234,
            name: "WeChat",
            bundleIdentifier: "com.tencent.xinWeChat",
            bundlePath: nil,
            detail: "data"
        )

        // Default (false): report blocking apps and cancel without quitting.
        let defaultService = AppIntentsService(dependencies: makeDeps(
            drives: [drive],
            blockers: [blocker],
            onQuit: { _ in XCTFail("Must not quit when gracefullyQuitBlockingApps is false") }
        ))
        do {
            _ = try await defaultService.ejectExternalDrive(gracefullyQuitBlockingApps: false)
            XCTFail("Expected blockingAppsRunning")
        } catch let error as ShortcutActionError {
            XCTAssertEqual(error, .blockingAppsRunning(driveName: "Samsung T7", appNames: ["WeChat"]))
        }

        // Opt-in (true): gracefully quit then eject.
        var quitCalled = false
        let optInService = AppIntentsService(dependencies: makeDeps(
            drives: [drive],
            blockers: [blocker],
            onQuit: { _ in quitCalled = true }
        ))
        let result = try await optInService.ejectExternalDrive(gracefullyQuitBlockingApps: true)
        XCTAssertTrue(quitCalled)
        XCTAssertEqual(result.driveName, "Samsung T7")

        // Failed graceful quit aborts eject.
        let failedQuitService = AppIntentsService(dependencies: makeDeps(
            drives: [drive],
            blockers: [blocker],
            quitError: ManualSparseCompactService.CompactError.appsStillRunning(["WeChat"])
        ))
        do {
            _ = try await failedQuitService.ejectExternalDrive(gracefullyQuitBlockingApps: true)
            XCTFail("Expected gracefulQuitFailed")
        } catch let error as ShortcutActionError {
            XCTAssertEqual(error, .gracefulQuitFailed(appNames: ["WeChat"]))
        }
    }

    func testQueryDriveStatusAggregatesCapacityFreedSpaceAndCounts() async throws {
        let drive = makeDrive()
        let appRecord = AppSearchRecord(
            name: "Demo.app",
            localPath: "/Applications/Demo.app",
            externalPath: "/Volumes/T7/Apps/Demo.app",
            volumeUUID: "UUID-T7",
            expectsLocalEntry: true,
            targetBundleIdentifier: "org.example.demo"
        )
        var mountRecord = ContainerMountRecord(
            appName: "WeChat",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: "container",
            mountPointPath: "/Users/test/Library/Containers/com.tencent.xinWeChat",
            volumeUUID: "VOL-WX",
            volumeName: "WeChatData",
            externalRootPath: "/Volumes/T7",
            backingVolumeUUID: "UUID-T7"
        )
        mountRecord.lastKnownLogicalUsedBytes = 2_000_000_000
        let customDir = CustomDirConfig(
            localPath: "/Users/test/Projects",
            externalBasePath: "/Volumes/T7/Dirs",
            carrier: .link
        )
        let service = AppIntentsService(dependencies: makeDeps(
            drives: [drive],
            mountRecords: [mountRecord],
            mountedPoints: [mountRecord.mountPointPath],
            customDirs: [customDir],
            appRecords: [appRecord],
            appSizes: [appRecord.externalPath: AppSizeCacheStore.Entry(size: "5 GB", bytes: 5_000_000_000, mtime: nil)]
        ))
        let summary = try await service.queryDriveStatus(driveID: drive.id)
        XCTAssertTrue(summary.isOnline)
        XCTAssertFalse(summary.isPaused)
        XCTAssertEqual(summary.migratedAppCount, 1)
        XCTAssertEqual(summary.mountedVolumeCount, 1)
        XCTAssertEqual(summary.unmountedVolumeCount, 0)
        XCTAssertEqual(summary.customDirCount, 1)
        XCTAssertEqual(summary.freedBytes, 7_000_000_000)
        XCTAssertTrue(summary.dialogSummary.contains("Samsung T7"))
    }

    func testRemountSkipsOrResumesPausedDrivesAndSummarizesOutcomes() async throws {
        let encryptedRecord = ContainerMountRecord(
            appName: "Secret",
            bundleIdentifier: "com.example.secret",
            dataDirType: "container",
            mountPointPath: "/Users/test/Library/Containers/com.example.secret",
            volumeUUID: "VOL-SEC",
            volumeName: "SecretData",
            externalRootPath: "/Volumes/T7",
            isEncrypted: true,
            backingVolumeUUID: "UUID-T7"
        )
        let pause = DiskEjectionPauseStore.Pause(disk: ExternalDiskInventory.Disk(
            deviceIdentifier: "disk4",
            connectionID: "conn-1",
            displayName: "Samsung T7",
            volumeUUIDs: ["UUID-T7"],
            containerUUIDs: [],
            mountPaths: ["/Volumes/T7"]
        ))
        var resumed = false
        let service = AppIntentsService(dependencies: makeDeps(
            drives: [makeDrive()],
            pauseSnapshot: DiskEjectionPauseStore.Snapshot(pauses: [pause]),
            mountRecords: [encryptedRecord],
            remountOutcomes: [
                .init(record: encryptedRecord, state: .requiresIntervention("needs unlock"))
            ],
            onResumePauses: { resumed = true }
        ))

        let skippedResult = try await service.remountDataVolumes(resumePausedDrives: false)
        XCTAssertFalse(resumed)
        XCTAssertEqual(skippedResult.pausedSkippedCount, 1)
        XCTAssertEqual(skippedResult.encryptedNeedsUnlockCount, 1)

        let resumedResult = try await service.remountDataVolumes(resumePausedDrives: true)
        XCTAssertTrue(resumed)
        XCTAssertEqual(resumedResult.pausedSkippedCount, 0)
    }
}
