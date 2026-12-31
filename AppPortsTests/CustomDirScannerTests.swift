import XCTest
@testable import AppPorts

final class CustomDirScannerTests: XCTestCase {
    private let fileManager = FileManager.default

    func testConfigUsesExternalParentAndLocalFolderNameForDestination() {
        let localURL = URL(fileURLWithPath: "/Users/ping/develop")
        let externalBaseURL = URL(fileURLWithPath: "/Volumes/ExternalSSD/work")
        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: externalBaseURL.path)

        XCTAssertEqual(
            config.externalDestinationURL,
            externalBaseURL.appendingPathComponent("develop").standardizedFileURL
        )
    }

    func testMigrationPairForNewConfigUsesLocalSourceAndExternalDestination() {
        let localURL = URL(fileURLWithPath: "/Users/ping/develop")
        let externalBaseURL = URL(fileURLWithPath: "/Volumes/ExternalSSD/work")
        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: externalBaseURL.path)
        let pair = CustomDirPair.pendingMigration(for: config)

        XCTAssertEqual(pair.config, config)
        XCTAssertEqual(pair.local.kind, .local)
        XCTAssertEqual(pair.local.url, localURL.standardizedFileURL)
        XCTAssertEqual(pair.local.status, CustomDirStatus.local)
        XCTAssertTrue(pair.local.dataDirItem.isMigratable)
        XCTAssertEqual(pair.external.kind, .external)
        XCTAssertEqual(pair.external.url, externalBaseURL.appendingPathComponent("develop").standardizedFileURL)
        XCTAssertEqual(pair.external.status, CustomDirStatus.missing)
    }

    func testScannerReportsLocalDirectoryAndMissingExternalDestination() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop")
        try createDirectoryWithPayload(at: localURL)

        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let scanner = CustomDirScanner(fileManager: fileManager)
        let result = await scanner.scan(configs: [config])

        let pair = try XCTUnwrap(result.first)
        XCTAssertEqual(pair.local.status, CustomDirStatus.local)
        XCTAssertEqual(pair.external.status, CustomDirStatus.missing)
        XCTAssertEqual(pair.external.url, workspace.externalBaseURL.appendingPathComponent("develop").standardizedFileURL)
    }

    func testScannerReportsLinkedDirectoryAndExternalLinkedDestination() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop")
        let externalURL = workspace.externalBaseURL.appendingPathComponent("develop")
        try createDirectoryWithPayload(at: externalURL)
        try fileManager.createSymbolicLink(at: localURL, withDestinationURL: externalURL)

        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let scanner = CustomDirScanner(fileManager: fileManager)
        let result = await scanner.scan(configs: [config])

        let pair = try XCTUnwrap(result.first)
        XCTAssertEqual(pair.local.status, CustomDirStatus.linked)
        XCTAssertEqual(pair.local.linkedDestination, externalURL.standardizedFileURL)
        XCTAssertEqual(pair.external.status, CustomDirStatus.linked)
    }

    func testScannerReturnsStatusesBeforeMeasuringLinkedDirectoryOnce() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop")
        let externalURL = workspace.externalBaseURL.appendingPathComponent("develop")
        try createDirectoryWithPayload(at: externalURL)
        try fileManager.createSymbolicLink(at: localURL, withDestinationURL: externalURL)
        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let traversal = SizeTraversalRecorder()
        let cache = ToolDirectorySizeCacheStore(fileURL: workspace.rootURL.appendingPathComponent("sizes.json"))
        let scanner = CustomDirScanner(
            fileManager: fileManager,
            isMountPoint: { _ in false },
            volumeState: { _ in .init(isOnline: true, isLocked: false) },
            sizeTraversal: { url, _ in
                traversal.record(url)
                return DirectorySizeResult(bytes: 7)
            },
            sizeCache: cache
        )

        let statusPairs = await scanner.scan(configs: [config], mountRecords: [])
        let statusPair = try XCTUnwrap(statusPairs.first)
        XCTAssertEqual(statusPair.local.status, CustomDirStatus.linked)
        XCTAssertEqual(statusPair.external.status, CustomDirStatus.linked)
        XCTAssertNil(statusPair.local.size)
        XCTAssertNil(statusPair.external.size)

        let measuredPairs = await scanner.measureSizes(for: statusPairs)
        let measuredPair = try XCTUnwrap(measuredPairs.first)
        XCTAssertEqual(measuredPair.local.sizeBytes, 7)
        XCTAssertEqual(measuredPair.external.sizeBytes, 7)
        XCTAssertEqual(traversal.paths, [externalURL.resolvingSymlinksInPath().standardizedFileURL.path])
        XCTAssertEqual(traversal.mainThreadValues, [false])
    }

    func testScannerReusesFreshSizeCacheAndForceRefreshesSharedLinkedTargetOnce() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop")
        let externalURL = workspace.externalBaseURL.appendingPathComponent("develop")
        try createDirectoryWithPayload(at: externalURL)
        try fileManager.createSymbolicLink(at: localURL, withDestinationURL: externalURL)
        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let traversal = SizeTraversalRecorder()
        let cache = ToolDirectorySizeCacheStore(fileURL: workspace.rootURL.appendingPathComponent("sizes.json"))
        let scanner = CustomDirScanner(
            fileManager: fileManager,
            isMountPoint: { _ in false },
            volumeState: { _ in .init(isOnline: true, isLocked: false) },
            sizeTraversal: { url, _ in
                traversal.record(url)
                return DirectorySizeResult(bytes: Int64(traversal.paths.count * 7))
            },
            sizeCache: cache
        )

        let statusPairs = await scanner.scan(configs: [config], mountRecords: [])
        let firstMeasurement = await scanner.measureSizes(for: statusPairs)
        XCTAssertEqual(firstMeasurement.first?.local.sizeBytes, 7)
        XCTAssertEqual(firstMeasurement.first?.external.sizeBytes, 7)
        XCTAssertEqual(traversal.paths.count, 1)

        let cachedMeasurement = await scanner.measureSizes(for: statusPairs)
        XCTAssertEqual(cachedMeasurement.first?.local.sizeBytes, 7)
        XCTAssertEqual(cachedMeasurement.first?.external.sizeBytes, 7)
        XCTAssertEqual(traversal.paths.count, 1)

        let forcedMeasurement = await scanner.measureSizes(for: statusPairs, forceRefresh: true)
        XCTAssertEqual(forcedMeasurement.first?.local.sizeBytes, 14)
        XCTAssertEqual(forcedMeasurement.first?.external.sizeBytes, 14)
        XCTAssertEqual(traversal.paths.count, 2)
    }

    func testScannerUsesSuppliedMountSnapshotInsteadOfReadingStorePerConfig() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)
        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let mountRecord = ContainerMountRecord(
            appName: "develop",
            bundleIdentifier: nil,
            dataDirType: DataDirType.custom.rawValue,
            mountPointPath: localURL.path,
            volumeUUID: "11111111-2222-3333-4444-555555555555",
            volumeName: "AppPorts-develop-test",
            externalRootPath: workspace.externalBaseURL.path
        )
        let scanner = CustomDirScanner(
            fileManager: fileManager,
            mountStore: try makeMountStore(in: workspace.rootURL),
            isMountPoint: { _ in false },
            volumeState: { _ in .init(isOnline: true, isLocked: false) }
        )

        let result = await scanner.scan(configs: [config], mountRecords: [mountRecord])

        XCTAssertEqual(result.first?.local.status, CustomDirStatus.pendingMount)
    }

    func testScannerClearsVolumeStateCacheBetweenScansAndLocalizesWaitingForUnlock() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)
        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let mountRecord = ContainerMountRecord(
            appName: "develop",
            bundleIdentifier: nil,
            dataDirType: DataDirType.custom.rawValue,
            mountPointPath: localURL.path,
            volumeUUID: "11111111-2222-3333-4444-555555555555",
            volumeName: "AppPorts-develop-test",
            externalRootPath: workspace.externalBaseURL.path,
            isEncrypted: true
        )

        final class MutableVolumeState: @unchecked Sendable {
            private let lock = NSLock()
            private var value = DiskUtility.VolumePresenceAndLockState(isOnline: true, isLocked: true)
            func get() -> DiskUtility.VolumePresenceAndLockState { lock.withLock { value } }
            func set(_ newValue: DiskUtility.VolumePresenceAndLockState) { lock.withLock { value = newValue } }
        }
        let liveState = MutableVolumeState()
        let scanner = CustomDirScanner(
            fileManager: fileManager,
            mountStore: try makeMountStore(in: workspace.rootURL),
            isMountPoint: { _ in false },
            volumeState: { _ in liveState.get() }
        )

        let firstScan = await scanner.scan(configs: [config], mountRecords: [mountRecord])
        XCTAssertEqual(firstScan.first?.local.status, CustomDirStatus.waitingForUnlock)
        XCTAssertEqual(CustomDirStatus.localized(CustomDirStatus.waitingForUnlock), DataDirStatus.localized(DataDirStatus.waitingForUnlock))

        liveState.set(.init(isOnline: true, isLocked: false))
        let secondScan = await scanner.scan(configs: [config], mountRecords: [mountRecord])
        XCTAssertEqual(secondScan.first?.local.status, CustomDirStatus.pendingMount)
    }

    func testScannerReportsExternalPendingRelinkWhenLocalPathIsMissing() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop")
        let externalURL = workspace.externalBaseURL.appendingPathComponent("develop")
        try createDirectoryWithPayload(at: externalURL)

        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let scanner = CustomDirScanner(fileManager: fileManager)
        let result = await scanner.scan(configs: [config])

        let pair = try XCTUnwrap(result.first)
        XCTAssertEqual(pair.local.status, CustomDirStatus.missing)
        XCTAssertEqual(pair.external.status, CustomDirStatus.pendingRelink)
    }

    func testValidatorRejectsLocalDirectoryOutsideCurrentUserHome() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let outsideHomeURL = workspace.rootURL.appendingPathComponent("Outside/develop")
        try fileManager.createDirectory(at: outsideHomeURL, withIntermediateDirectories: true)

        XCTAssertThrowsError(
            try CustomDirValidator.validateLocalDirectory(
                outsideHomeURL,
                existingConfigs: [],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        ) { error in
            XCTAssertEqual(error as? CustomDirValidationError, .localOutsideHome)
        }
    }

    func testValidatorRejectsCurrentUserHomeItself() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        XCTAssertThrowsError(
            try CustomDirValidator.validateLocalDirectory(
                workspace.homeURL,
                existingConfigs: [],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        ) { error in
            XCTAssertEqual(error as? CustomDirValidationError, .localIsHome)
        }
    }

    func testValidatorRejectsLocalSymlink() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let realURL = workspace.homeURL.appendingPathComponent("real")
        let linkURL = workspace.homeURL.appendingPathComponent("linked")
        try createDirectoryWithPayload(at: realURL)
        try fileManager.createSymbolicLink(at: linkURL, withDestinationURL: realURL)

        XCTAssertThrowsError(
            try CustomDirValidator.validateLocalDirectory(
                linkURL,
                existingConfigs: [],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        ) { error in
            XCTAssertEqual(error as? CustomDirValidationError, .localIsSymlink)
        }
    }

    func testValidatorRejectsLocalDirectoryInsideSymlinkedParent() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let realParentURL = workspace.rootURL.appendingPathComponent("RealParent")
        let realChildURL = realParentURL.appendingPathComponent("project")
        let linkedParentURL = workspace.homeURL.appendingPathComponent("linked")
        let linkedChildURL = linkedParentURL.appendingPathComponent("project")
        try createDirectoryWithPayload(at: realChildURL)
        try fileManager.createSymbolicLink(at: linkedParentURL, withDestinationURL: realParentURL)

        XCTAssertThrowsError(
            try CustomDirValidator.validateLocalDirectory(
                linkedChildURL,
                existingConfigs: [],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        ) { error in
            XCTAssertEqual(error as? CustomDirValidationError, .localIsSymlink)
        }
    }

    func testLocalOpenPanelGuardRejectsSymlinkDirectoryBeforeNavigation() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let realURL = workspace.rootURL.appendingPathComponent("RealPanelTarget")
        let linkURL = workspace.homeURL.appendingPathComponent("panel-linked")
        try createDirectoryWithPayload(at: realURL)
        try fileManager.createSymbolicLink(at: linkURL, withDestinationURL: realURL)

        let guardrail = CustomDirLocalOpenPanelGuard(
            homeURL: workspace.homeURL,
            existingConfigs: [],
            fileManager: fileManager
        )

        XCTAssertFalse(guardrail.shouldEnable(linkURL))
        XCTAssertEqual(guardrail.validationError(for: linkURL) as? CustomDirValidationError, .localIsSymlink)
    }

    func testValidatorRejectsNestedManagedLocalDirectories() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let parentURL = workspace.homeURL.appendingPathComponent("aaa")
        let childURL = parentURL.appendingPathComponent("bbb")
        try fileManager.createDirectory(at: childURL, withIntermediateDirectories: true)

        let childConfig = CustomDirConfig(localPath: childURL.path, externalBasePath: workspace.externalBaseURL.path)
        XCTAssertThrowsError(
            try CustomDirValidator.validateLocalDirectory(
                parentURL,
                existingConfigs: [childConfig],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        ) { error in
            XCTAssertEqual(error as? CustomDirValidationError, .localOverlapsManagedDirectory)
        }

        let parentConfig = CustomDirConfig(localPath: parentURL.path, externalBasePath: workspace.externalBaseURL.path)
        XCTAssertThrowsError(
            try CustomDirValidator.validateLocalDirectory(
                childURL,
                existingConfigs: [parentConfig],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        ) { error in
            XCTAssertEqual(error as? CustomDirValidationError, .localOverlapsManagedDirectory)
        }
    }

    func testValidatorRejectsExternalBaseInsideCurrentUserHome() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop")
        let externalBaseURL = workspace.homeURL.appendingPathComponent("ExternalInHome")
        try createDirectoryWithPayload(at: localURL)
        try fileManager.createDirectory(at: externalBaseURL, withIntermediateDirectories: true)

        XCTAssertThrowsError(
            try CustomDirValidator.validate(
                localURL: localURL,
                externalBaseURL: externalBaseURL,
                existingConfigs: [],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        ) { error in
            XCTAssertEqual(error as? CustomDirValidationError, .externalInsideHome)
        }
    }

    func testValidationErrorsHaveSpecificUserFacingMessages() {
        XCTAssertEqual(
            CustomDirValidationError.localOutsideHome.errorDescription,
            "本地目录必须位于当前用户目录下".localized
        )
        XCTAssertEqual(
            CustomDirValidationError.localIsHome.errorDescription,
            "不能迁移整个用户目录".localized
        )
        XCTAssertEqual(
            CustomDirValidationError.localIsSymlink.errorDescription,
            "不能迁移软链接目录，请选择真实文件夹".localized
        )
        XCTAssertEqual(
            CustomDirValidationError.localOverlapsManagedDirectory.errorDescription,
            "该目录与已管理目录存在包含关系".localized
        )
        XCTAssertEqual(
            CustomDirValidationError.externalInsideHome.errorDescription,
            "外部目标不能位于当前用户目录内".localized
        )
        XCTAssertEqual(
            CustomDirValidationError.externalOverlapsManagedDirectory.errorDescription,
            "外部目标与已管理目录存在包含关系".localized
        )
    }

    // MARK: - 卷挂载

    func testScannerReportsMountedVolumeForLocalEntry() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)
        let store = try makeMountStore(in: workspace.rootURL)
        try upsertMount(store, mountPoint: localURL, externalRoot: workspace.externalBaseURL)

        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let scanner = CustomDirScanner(
            fileManager: fileManager,
            mountStore: store,
            isMountPoint: { $0.standardizedFileURL.path == localURL.path },
            volumeState: { _ in .init(isOnline: true, isLocked: false) }
        )
        let result = await scanner.scan(configs: [config])

        let pair = try XCTUnwrap(result.first)
        XCTAssertEqual(pair.local.status, CustomDirStatus.mounted)
        XCTAssertTrue(CustomDirStatus.mountStatuses.contains(pair.local.status))
        XCTAssertFalse(pair.local.dataDirItem.isMigratable)
        XCTAssertEqual(pair.local.linkedDestination, nil)
    }

    func testScannerReportsPendingMountWhenVolumeOnlineButNotMounted() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)
        let store = try makeMountStore(in: workspace.rootURL)
        try upsertMount(store, mountPoint: localURL, externalRoot: workspace.externalBaseURL)

        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let scanner = CustomDirScanner(
            fileManager: fileManager,
            mountStore: store,
            isMountPoint: { _ in false },
            volumeState: { _ in .init(isOnline: true, isLocked: false) }
        )
        let result = await scanner.scan(configs: [config])

        let pair = try XCTUnwrap(result.first)
        XCTAssertEqual(pair.local.status, CustomDirStatus.pendingMount)
    }

    func testScannerReportsVolumeMissingWhenVolumeOffline() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)
        let store = try makeMountStore(in: workspace.rootURL)
        try upsertMount(store, mountPoint: localURL, externalRoot: workspace.externalBaseURL)

        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let scanner = CustomDirScanner(
            fileManager: fileManager,
            mountStore: store,
            isMountPoint: { _ in false },
            volumeState: { _ in .init(isOnline: false, isLocked: false) }
        )
        let result = await scanner.scan(configs: [config])

        let pair = try XCTUnwrap(result.first)
        XCTAssertEqual(pair.local.status, CustomDirStatus.volumeMissing)
    }

    func testScannerKeepsPlainLocalStatusWithoutMountRecord() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)

        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)
        let scanner = CustomDirScanner(
            fileManager: fileManager,
            mountStore: try makeMountStore(in: workspace.rootURL),
            isMountPoint: { _ in true },
            volumeState: { _ in .init(isOnline: true, isLocked: false) }
        )
        let result = await scanner.scan(configs: [config])

        let pair = try XCTUnwrap(result.first)
        XCTAssertEqual(pair.local.status, CustomDirStatus.local)
        XCTAssertTrue(pair.local.dataDirItem.isMigratable)
    }

    func testValidatorRejectsSystemProtectedHomeDirectoriesButAllowsSubfolders() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let downloadsURL = workspace.homeURL.appendingPathComponent("Downloads")
        let downloadsChildURL = downloadsURL.appendingPathComponent("MyProject")
        let libraryURL = workspace.homeURL.appendingPathComponent("Library")
        let libraryChildURL = libraryURL.appendingPathComponent("pnpm/store")
        try createDirectoryWithPayload(at: downloadsChildURL)
        try createDirectoryWithPayload(at: libraryChildURL)

        for protectedURL in [downloadsURL, libraryURL] {
            XCTAssertThrowsError(
                try CustomDirValidator.validateLocalDirectory(
                    protectedURL,
                    existingConfigs: [],
                    homeURL: workspace.homeURL,
                    fileManager: fileManager
                )
            ) { error in
                XCTAssertEqual(error as? CustomDirValidationError, .localProtectedBySystem)
            }
        }

        XCTAssertNoThrow(
            try CustomDirValidator.validateLocalDirectory(
                downloadsChildURL,
                existingConfigs: [],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        )
        XCTAssertNoThrow(
            try CustomDirValidator.validateLocalDirectory(
                libraryChildURL,
                existingConfigs: [],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        )

        let guardrail = CustomDirLocalOpenPanelGuard(
            homeURL: workspace.homeURL,
            existingConfigs: [],
            fileManager: fileManager
        )
        // 用户必须仍能点进 Downloads 挑选其内部子文件夹，但在确认选择 Downloads 本身时应被拦截。
        XCTAssertTrue(guardrail.shouldEnable(downloadsURL))
        XCTAssertEqual(guardrail.validationError(for: downloadsURL) as? CustomDirValidationError, .localProtectedBySystem)
        XCTAssertNil(guardrail.validationError(for: downloadsChildURL))
    }

    func testValidatorRejectsImmutableDirectoryOnDisk() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let lockedURL = workspace.homeURL.appendingPathComponent("LockedDir")
        try createDirectoryWithPayload(at: lockedURL)
        XCTAssertEqual(chflags(lockedURL.path, UInt32(UF_IMMUTABLE)), 0)
        defer { _ = chflags(lockedURL.path, 0) }

        XCTAssertThrowsError(
            try CustomDirValidator.validateLocalDirectory(
                lockedURL,
                existingConfigs: [],
                homeURL: workspace.homeURL,
                fileManager: fileManager
            )
        ) { error in
            XCTAssertEqual(error as? CustomDirValidationError, .localProtectedBySystem)
        }
    }

    func testInvalidateSizeCacheClearsCustomDirectoriesCacheAndEpochGuardSkipsStaleSave() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent("develop")
        try createDirectoryWithPayload(at: localURL)
        let config = CustomDirConfig(localPath: localURL.path, externalBasePath: workspace.externalBaseURL.path)

        // 1. Verify global `invalidateSizeCache(for:)` invalidates `ToolDirectorySizeCacheStore.customDirectories`.
        let sharedCustomCache = ToolDirectorySizeCacheStore.customDirectories
        sharedCustomCache.removeAll()
        defer { sharedCustomCache.removeAll() }

        let sharedScanner = CustomDirScanner(
            fileManager: fileManager,
            isMountPoint: { _ in false },
            volumeState: { _ in .init(isOnline: true, isLocked: false) },
            sizeTraversal: { _, _ in DirectorySizeResult(bytes: 128) },
            sizeCache: sharedCustomCache
        )
        let pairs = await sharedScanner.scan(configs: [config], mountRecords: [])
        _ = await sharedScanner.measureSizes(for: pairs)
        XCTAssertFalse(sharedCustomCache.load().entries.isEmpty)

        invalidateSizeCache(for: localURL)
        XCTAssertTrue(sharedCustomCache.load().entries.isEmpty)

        // 2. Verify concurrent invalidation during `measureSizes` prevents stale bytes from overwriting disk cache.
        let isolatedCache = ToolDirectorySizeCacheStore(fileURL: workspace.rootURL.appendingPathComponent("epoch-sizes.json"))
        let invalidatingScanner = CustomDirScanner(
            fileManager: fileManager,
            isMountPoint: { _ in false },
            volumeState: { _ in .init(isOnline: true, isLocked: false) },
            sizeTraversal: { url, _ in
                isolatedCache.invalidate(for: url)
                return DirectorySizeResult(bytes: 999)
            },
            sizeCache: isolatedCache
        )
        _ = await invalidatingScanner.measureSizes(for: pairs)
        XCTAssertTrue(isolatedCache.load().entries.isEmpty)
    }

    private func makeMountStore(in rootURL: URL) throws -> ContainerMountStore {
        let url = rootURL.appendingPathComponent("mounts.plist")
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return ContainerMountStore(fileURL: url)
    }

    private func upsertMount(_ store: ContainerMountStore, mountPoint: URL, externalRoot: URL) throws {
        try store.upsert(ContainerMountRecord(
            appName: "develop",
            bundleIdentifier: nil,
            dataDirType: DataDirType.custom.rawValue,
            mountPointPath: mountPoint.path,
            volumeUUID: "11111111-2222-3333-4444-555555555555",
            volumeName: "AppPorts-develop-test",
            externalRootPath: externalRoot.path
        ))
    }

    private func makeWorkspace() throws -> (rootURL: URL, homeURL: URL, externalBaseURL: URL) {
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent("CustomDirScannerTests-\(UUID().uuidString)")
        let homeURL = rootURL.appendingPathComponent("Home")
        let externalBaseURL = rootURL.appendingPathComponent("External")

        try fileManager.createDirectory(at: homeURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: externalBaseURL, withIntermediateDirectories: true)

        return (rootURL, homeURL, externalBaseURL)
    }

    private func cleanupWorkspace(_ rootURL: URL) {
        try? fileManager.removeItem(at: rootURL)
    }

    private func createDirectoryWithPayload(at directoryURL: URL) throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try "payload".write(
            to: directoryURL.appendingPathComponent("payload.txt"),
            atomically: true,
            encoding: .utf8
        )
    }

    private final class SizeTraversalRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var recordedPaths: [String] = []
        private var recordedMainThreadValues: [Bool] = []

        var paths: [String] { lock.withLock { recordedPaths } }
        var mainThreadValues: [Bool] { lock.withLock { recordedMainThreadValues } }

        func record(_ url: URL) {
            lock.withLock {
                recordedPaths.append(url.standardizedFileURL.path)
                recordedMainThreadValues.append(Thread.isMainThread)
            }
        }
    }
}
