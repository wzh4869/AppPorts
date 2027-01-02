import XCTest
import Darwin
@testable import AppPorts

final class DataDirScannerTests: XCTestCase {
    private let fileManager = FileManager.default
    private var originalLogEnabledValue: Any?
    private var originalLogPath: String?
    private let issue49RelativePaths = [".gradle", ".android", ".pub-cache"]

    /// 工具目录的外部路径规则是「分类目录 + 末段路径」，两条记录末段相同就会
    /// 指向同一个外部目录，迁移时互相覆盖。这个约束靠清单维护，用测试钉住。
    func testKnownDotFolderExternalNamesAreUnique() {
        let paths = DataDirScanner.knownDotFolderRelativePaths
        XCTAssertFalse(paths.isEmpty, "工具目录清单不应为空")
        let names = paths.map { ($0 as NSString).lastPathComponent }
        let duplicates = Dictionary(grouping: names, by: { $0 }).filter { $0.value.count > 1 }
        XCTAssertTrue(duplicates.isEmpty,
                      "外部目录名重复会互相覆盖：\(duplicates.keys.sorted())")
    }

    /// 清单条目不能互相嵌套：父子目录同时出现会让大小重复统计，迁移也会重叠。
    func testKnownDotFoldersAreNotNested() {
        let paths = DataDirScanner.knownDotFolderRelativePaths.sorted()
        for (index, path) in paths.enumerated() {
            for other in paths[(index + 1)...] where other.hasPrefix(path + "/") {
                XCTFail("清单存在嵌套路径：\(path) 与 \(other)")
            }
        }
    }

    private enum Issue49LocalState: CaseIterable {
        case missing
        case directory
        case regularFile
        case unmanagedSymlink
        case danglingSymlink
    }

    private enum Issue49ExternalState: CaseIterable {
        case missing
        case directory
        case regularFile
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalLogEnabledValue = UserDefaults.standard.object(forKey: "LogEnabled")
        originalLogPath = UserDefaults.standard.string(forKey: "LogFilePath")
        UserDefaults.standard.set(false, forKey: "LogEnabled")
    }

    override func tearDownWithError() throws {
        if let originalLogEnabledValue {
            UserDefaults.standard.set(originalLogEnabledValue, forKey: "LogEnabled")
        } else {
            UserDefaults.standard.removeObject(forKey: "LogEnabled")
        }

        if let originalLogPath {
            UserDefaults.standard.set(originalLogPath, forKey: "LogFilePath")
        } else {
            UserDefaults.standard.removeObject(forKey: "LogFilePath")
        }

        try super.tearDownWithError()
    }

    func testIssue49KnownToolDirectoriesAreReportedAsLocalAndMigratable() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let expectedRelativePaths = [".gradle", ".android", ".pub-cache"]
        for relativePath in expectedRelativePaths {
            try createDirectoryWithPayload(at: workspace.homeURL.appendingPathComponent(relativePath))
        }

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanKnownDotFolders()
        let itemsByRelativePath = Dictionary(
            uniqueKeysWithValues: items.map {
                ($0.path.path.replacingOccurrences(of: workspace.homeURL.path + "/", with: ""), $0)
            }
        )

        for relativePath in expectedRelativePaths {
            let item = try XCTUnwrap(itemsByRelativePath[relativePath])
            XCTAssertEqual(item.status, "本地")
            XCTAssertTrue(item.isMigratable)
            XCTAssertEqual(item.type, .dotFolder)
            XCTAssertNil(item.linkedDestination)
        }
    }

    func testIssue49ExternalToolDirectoriesWithoutLocalPathsAreReportedAsPendingRelink() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let expectedRelativePaths = [".gradle", ".android", ".pub-cache"]
        for relativePath in expectedRelativePaths {
            let externalURL = workspace.externalRootURL
                .appendingPathComponent(DataDirType.dotFolder.rawValue)
                .appendingPathComponent(relativePath)
            try createDirectoryWithPayload(at: externalURL)
        }

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanKnownDotFolders(
            externalRootURL: workspace.externalRootURL
        )
        let itemsByRelativePath = Dictionary(
            uniqueKeysWithValues: items.map {
                ($0.path.path.replacingOccurrences(of: workspace.homeURL.path + "/", with: ""), $0)
            }
        )

        for relativePath in expectedRelativePaths {
            let item = try XCTUnwrap(itemsByRelativePath[relativePath])
            let externalURL = workspace.externalRootURL
                .appendingPathComponent(DataDirType.dotFolder.rawValue)
                .appendingPathComponent(relativePath)
            XCTAssertEqual(item.status, "待接回")
            XCTAssertEqual(item.linkedDestination?.standardizedFileURL, externalURL.standardizedFileURL)
            XCTAssertTrue(item.isMigratable)
        }
    }

    func testIssue49KnownToolDirectoriesRemainHiddenWhenMissingLocallyAndExternally() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanKnownDotFolders(
            externalRootURL: workspace.externalRootURL
        )
        let issue49Paths = Set([".gradle", ".android", ".pub-cache"])
        let returnedIssue49Paths = Set(
            items.map { $0.path.path.replacingOccurrences(of: workspace.homeURL.path + "/", with: "") }
                .filter { issue49Paths.contains($0) }
        )

        XCTAssertTrue(returnedIssue49Paths.isEmpty)
    }

    func testIssue49LocalDirectoryTakesPrecedenceWhenExternalMirrorAlsoExists() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localPubCacheURL = workspace.homeURL.appendingPathComponent(".pub-cache")
        let externalPubCacheURL = workspace.externalRootURL
            .appendingPathComponent(DataDirType.dotFolder.rawValue)
            .appendingPathComponent(".pub-cache")
        try createDirectoryWithPayload(at: localPubCacheURL)
        try createDirectoryWithPayload(at: externalPubCacheURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanKnownDotFolders(
            externalRootURL: workspace.externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localPubCacheURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "本地")
        XCTAssertNil(item.linkedDestination)
    }

    func testIssue49ExternalRegularFileDoesNotCreatePendingRelinkItem() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localPubCacheURL = workspace.homeURL.appendingPathComponent(".pub-cache")
        let externalToolRootURL = workspace.externalRootURL.appendingPathComponent(DataDirType.dotFolder.rawValue)
        let externalPubCacheURL = externalToolRootURL.appendingPathComponent(".pub-cache")
        try fileManager.createDirectory(at: externalToolRootURL, withIntermediateDirectories: true)
        try "not a directory".write(to: externalPubCacheURL, atomically: true, encoding: .utf8)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanKnownDotFolders(
            externalRootURL: workspace.externalRootURL
        )

        XCTAssertNil(items.first(where: { $0.path.standardizedFileURL == localPubCacheURL.standardizedFileURL }))
    }

    func testIssue49KnownToolDirectoryStateMatrix() async throws {
        for relativePath in issue49RelativePaths {
            for localState in Issue49LocalState.allCases {
                for externalState in Issue49ExternalState.allCases {
                    try await assertIssue49KnownToolDirectoryState(
                        relativePath: relativePath,
                        localState: localState,
                        externalState: externalState
                    )
                }
            }
        }
    }

    func testIssue49ManagedDotFolderLinkIsReportedAsLinked() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localPubCacheURL = workspace.homeURL.appendingPathComponent(".pub-cache")
        let externalPubCacheURL = workspace.externalRootURL
            .appendingPathComponent(DataDirType.dotFolder.rawValue)
            .appendingPathComponent(".pub-cache")
        try createDirectoryWithPayload(at: externalPubCacheURL)
        try writeManagedLinkMetadata(
            sourcePath: localPubCacheURL,
            destinationPath: externalPubCacheURL,
            dataDirType: DataDirType.dotFolder.rawValue
        )
        try fileManager.createSymbolicLink(at: localPubCacheURL, withDestinationURL: externalPubCacheURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanKnownDotFolders(
            externalRootURL: workspace.externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localPubCacheURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "已链接")
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, externalPubCacheURL.standardizedFileURL)
    }

    func testIssue49UnmanagedDotFolderSymlinkIsReportedAsExistingLink() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localPubCacheURL = workspace.homeURL.appendingPathComponent(".pub-cache")
        let externalPubCacheURL = workspace.externalRootURL
            .appendingPathComponent(DataDirType.dotFolder.rawValue)
            .appendingPathComponent(".pub-cache")
        try createDirectoryWithPayload(at: externalPubCacheURL)
        try fileManager.createSymbolicLink(at: localPubCacheURL, withDestinationURL: externalPubCacheURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanKnownDotFolders(
            externalRootURL: workspace.externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localPubCacheURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "现有软链")
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, externalPubCacheURL.standardizedFileURL)
    }

    func testIssue49DanglingLocalSymlinkIsNotReportedAsPendingRelink() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localPubCacheURL = workspace.homeURL.appendingPathComponent(".pub-cache")
        let danglingTargetURL = workspace.rootURL.appendingPathComponent("MissingPubCacheTarget")
        let externalPubCacheURL = workspace.externalRootURL
            .appendingPathComponent(DataDirType.dotFolder.rawValue)
            .appendingPathComponent(".pub-cache")
        try createDirectoryWithPayload(at: externalPubCacheURL)
        try fileManager.createSymbolicLink(at: localPubCacheURL, withDestinationURL: danglingTargetURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanKnownDotFolders(
            externalRootURL: workspace.externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localPubCacheURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "现有软链")
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, danglingTargetURL.standardizedFileURL)
    }

    func testManagedLinkAtNormalizedDestinationIsReportedAsLinked() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let localDataURL = workspace.homeURL
            .appendingPathComponent("Library/Application Support/com.example.focus")
        let externalRootURL = workspace.externalRootURL
        let externalDataURL = externalRootURL
            .appendingPathComponent("Application Support/com.example.focus")

        try createDirectoryWithPayload(at: externalDataURL)
        try await DataDirMover(homeDir: workspace.homeURL, store: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).createLink(
            localPath: localDataURL,
            externalPath: externalDataURL
        )

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "Focus.app", path: appURL, status: "本地"),
            externalRootURL: externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localDataURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "已链接")
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, externalDataURL.standardizedFileURL)
    }

    func testManagedLinkOutsideNormalizedRootIsReportedAsNeedsNormalization() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let localDataURL = workspace.homeURL
            .appendingPathComponent("Library/Application Support/com.example.focus")
        let currentExternalURL = workspace.rootURL
            .appendingPathComponent("ManualStore/com.example.focus")
        let externalRootURL = workspace.externalRootURL

        try createDirectoryWithPayload(at: currentExternalURL)
        try await DataDirMover(homeDir: workspace.homeURL, store: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).createLink(
            localPath: localDataURL,
            externalPath: currentExternalURL
        )

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "Focus.app", path: appURL, status: "本地"),
            externalRootURL: externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localDataURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "待规范")
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, currentExternalURL.standardizedFileURL)
    }

    func testUnmanagedSymlinkIsReportedAsExistingLink() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let localDataURL = workspace.homeURL
            .appendingPathComponent("Library/Application Support/com.example.focus")
        let externalDataURL = workspace.rootURL
            .appendingPathComponent("ManualStore/com.example.focus")

        try createDirectoryWithPayload(at: externalDataURL)
        try fileManager.createDirectory(at: localDataURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: localDataURL, withDestinationURL: externalDataURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "Focus.app", path: appURL, status: "本地")
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localDataURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "现有软链")
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, externalDataURL.standardizedFileURL)
    }

    func testHistoricalLogMatchDoesNotUpgradeUnmanagedSymlinkToManagedLink() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let localDataURL = workspace.homeURL
            .appendingPathComponent("Library/Application Support/com.example.focus")
        let externalDataURL = workspace.externalRootURL
            .appendingPathComponent("Application Support/com.example.focus")
        let logURL = workspace.rootURL.appendingPathComponent("AppPorts_Log.txt")

        try createDirectoryWithPayload(at: externalDataURL)
        try fileManager.createDirectory(at: localDataURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: localDataURL, withDestinationURL: externalDataURL)
        try "步骤3: 符号链接创建成功: \(localDataURL.path) -> \(externalDataURL.path)\n".write(
            to: logURL,
            atomically: true,
            encoding: .utf8
        )
        UserDefaults.standard.set(logURL.path, forKey: "LogFilePath")

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "Focus.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localDataURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "现有软链")
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, externalDataURL.standardizedFileURL)
    }

    func testMirroredExternalDirectoryWithoutLocalPathIsReportedAsPendingRelink() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let localDataURL = workspace.homeURL
            .appendingPathComponent("Library/Application Support/com.example.focus")
        let externalRootURL = workspace.externalRootURL
        let externalDataURL = externalRootURL
            .appendingPathComponent("Library/Application Support/com.example.focus")

        try createDirectoryWithPayload(at: externalDataURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "Focus.app", path: appURL, status: "本地"),
            externalRootURL: externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localDataURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "待接回")
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, externalDataURL.standardizedFileURL)
    }

    func testLocalGroupContainerRootIsNotOfferedAsMigratableData() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let localGroupContainerURL = workspace.homeURL
            .appendingPathComponent("Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat")

        try createDirectoryWithPayload(at: localGroupContainerURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        XCTAssertFalse(try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localGroupContainerURL.standardizedFileURL })).isMigratable)
    }

    func testAppDataDiscoveryStopsAtTwoLevelsAndIgnoresSpecialFiles() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let base = workspace.homeURL.appendingPathComponent("Library/Application Support")
        let direct = base.appendingPathComponent("Focus")
        let vendorChild = base.appendingPathComponent("Vendor/Focus")
        let tooDeep = base.appendingPathComponent("Other/Products/Focus")
        for url in [direct, vendorChild, tooDeep] { try createDirectoryWithPayload(at: url) }
        let pipe = base.appendingPathComponent("Focus.pipe")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)

        let result = await DataDirScanner(homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")))
            .scanLibraryDirsWithDiagnostics(for: AppItem(name: "Focus.app", path: appURL, status: AppStatus.local))
        let paths = Set(result.items.map { $0.path.standardizedFileURL })
        XCTAssertTrue(paths.contains(direct.standardizedFileURL))
        XCTAssertTrue(paths.contains(vendorChild.standardizedFileURL))
        XCTAssertFalse(paths.contains(tooDeep.standardizedFileURL))
        XCTAssertFalse(paths.contains(pipe.standardizedFileURL))
    }

    func testCancelledAppDataDiscoveryReturnsWithoutPublishingItems() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        try createDirectoryWithPayload(at: workspace.homeURL.appendingPathComponent("Library/Application Support/Focus"))
        let scanner = DataDirScanner(homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")))
        let app = AppItem(name: "Focus.app", path: appURL, status: AppStatus.local)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await scanner.scanLibraryDirsWithDiagnostics(for: app)
        }
        let result = await task.value
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertTrue(result.readIssues.isEmpty)
    }

    // MARK: - Bundle ID 后缀匹配

    func testOrdinaryContainersRequireExactBundleIdentifierAtContainerRoot() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let base = workspace.homeURL.appendingPathComponent("Library/Containers")
        let own = base.appendingPathComponent("com.example.focus/Data/Documents/Payload")
        try createDirectoryWithPayload(at: own)
        for name in ["Focus", "com.other.focus", "com.example.focusBackup", "com.example.focus.helper", "unrelated/com.example.focus"] {
            try createDirectoryWithPayload(at: base.appendingPathComponent(name + "/Data/Documents/Payload"))
        }
        let items = await DataDirScanner(homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")))
            .scanLibraryDirs(for: AppItem(name: "Focus.app", path: appURL, status: AppStatus.local))
        let containerItems = items.filter { $0.type == .containers }
        XCTAssertTrue(containerItems.contains { $0.path.standardizedFileURL == own.standardizedFileURL })
        let ownRoot = base.appendingPathComponent("com.example.focus").standardizedFileURL.path
        XCTAssertFalse(containerItems.isEmpty)
        XCTAssertTrue(containerItems.allSatisfy { $0.path.standardizedFileURL.path == ownRoot || $0.path.standardizedFileURL.path.hasPrefix(ownRoot + "/") },
                      "Similar names, helper prefixes and nested exact names do not establish container ownership")
    }

    func testMissingExactContainerDoesNotFallBackToProductName() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        try createDirectoryWithPayload(at: workspace.homeURL.appendingPathComponent("Library/Containers/com.other.focus/Data/Documents/Payload"))
        let result = await DataDirScanner(homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")))
            .scanLibraryDirsWithDiagnostics(for: AppItem(name: "Focus.app", path: appURL, status: AppStatus.local))
        XCTAssertFalse(result.items.contains { $0.type == .containers })
        XCTAssertTrue(result.readIssues.isEmpty, "An absent optional container is not a read failure")
    }

    func testGenericBundleIDSuffixDoesNotMatchOtherAppsContainers() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Termius.app", bundleID: "com.termius-dmg.mac", in: workspace.appsURL)
        let ownContainerURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.termius-dmg.mac/Data/Documents/Payload")
        let foreignContainerURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.tencent.QQMusicMac/Data/Documents/Payload")
        try createDirectoryWithPayload(at: ownContainerURL)
        try createDirectoryWithPayload(at: foreignContainerURL)

        let items = await DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")),
            isSandboxedApplication: { _ in false }
        ).scanLibraryDirs(for: AppItem(name: "Termius.app", path: appURL, status: "本地"))

        XCTAssertNotNil(items.first(where: { $0.path.standardizedFileURL == ownContainerURL.standardizedFileURL }))
        XCTAssertNil(items.first(where: { $0.path.path.contains("QQMusicMac") }), "通用后缀 mac 不应匹配到其他应用的容器")
    }

    func testAppNameRegionDoesNotIncludeUnrelatedLinkedContainersInRepair() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Trae CN.app", bundleID: "cn.trae.app", in: workspace.appsURL)
        let ownDataURL = workspace.homeURL.appendingPathComponent("Library/Containers/cn.trae.app/Data/Documents/Payload")
        let unrelatedURL = workspace.homeURL.appendingPathComponent("Library/Containers/cn.wps.wpslaunchhelper/Data/Library/Application Support/Kingsoft")
        let externalDataURL = workspace.externalRootURL.appendingPathComponent("Kingsoft")
        try createDirectoryWithPayload(at: ownDataURL)
        try createDirectoryWithPayload(at: externalDataURL)
        try fileManager.createDirectory(at: unrelatedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: unrelatedURL, withDestinationURL: externalDataURL)

        let items = await DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")),
            isSandboxedApplication: { _ in false }
        ).scanLibraryDirs(for: AppItem(name: "Trae CN.app", path: appURL, status: AppStatus.local))

        XCTAssertTrue(items.contains { $0.path.standardizedFileURL == ownDataURL.standardizedFileURL })
        XCTAssertFalse(items.contains { $0.path.path.contains("cn.wps.wpslaunchhelper") }, "地区词 CN 不能把其他应用的链接送进签名修复的还原列表")
        XCTAssertEqual(try fileManager.destinationOfSymbolicLink(atPath: unrelatedURL.path), externalDataURL.path)
    }

    func testShortProductNameStillMatchesItsOwnData() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "QQ.app", bundleID: "com.tencent.qq", in: workspace.appsURL)
        let ownDataURL = workspace.homeURL.appendingPathComponent("Library/Application Support/QQ")
        try createDirectoryWithPayload(at: ownDataURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "QQ.app", path: appURL, status: AppStatus.local)
        )
        XCTAssertTrue(items.contains { $0.path.standardizedFileURL == ownDataURL.standardizedFileURL })
    }

    // MARK: - 沙盒应用与挂载迁移

    func testSandboxedAppContainerDataRequiresMountMigration() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let containerDataURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.example.focus/Data/Documents/Payload")
        let appSupportURL = workspace.homeURL
            .appendingPathComponent("Library/Application Support/com.example.focus")
        try createDirectoryWithPayload(at: containerDataURL)
        try createDirectoryWithPayload(at: appSupportURL)

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")),
            isSandboxedApplication: { _ in true }
        )
        let app = AppItem(name: "Focus.app", path: appURL, status: "本地")
        let requiresMount = await scanner.isSandboxed(app)
        let items = await scanner.scanLibraryDirs(for: app, externalRootURL: workspace.externalRootURL)

        XCTAssertTrue(requiresMount)
        let containerItem = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == containerDataURL.standardizedFileURL }))
        XCTAssertTrue(containerItem.requiresMountMigration)
        XCTAssertTrue(containerItem.isMigratable)
        XCTAssertNil(containerItem.migrationWarning, "沙盒应用不再走符号链接迁移，符号链接风险提示不适用")
        XCTAssertEqual(containerItem.status, "本地")

        let appSupportItem = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == appSupportURL.standardizedFileURL }))
        XCTAssertFalse(appSupportItem.requiresMountMigration, "容器外的目录仍然使用符号链接迁移")
    }

    func testNonSandboxedAppContainerDataStillRequiresMountMigration() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let containerDataURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.example.focus/Data/Documents/Payload")
        try createDirectoryWithPayload(at: containerDataURL)

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")),
            isSandboxedApplication: { _ in false }
        )
        let items = await scanner.scanLibraryDirs(
            for: AppItem(name: "Focus.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        // 容器的主人可能是沙盒的小组件/扩展，主应用不沙盒也不能用符号链接。
        let containerItem = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == containerDataURL.standardizedFileURL }))
        XCTAssertTrue(containerItem.requiresMountMigration)
        XCTAssertNil(containerItem.migrationWarning)
    }

    func testMountRecordsAreReportedByMountAndVolumeState() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Focus.app", bundleID: "com.example.focus", in: workspace.appsURL)
        let documentsURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.example.focus/Data/Documents")
        let mountedURL = documentsURL.appendingPathComponent("Mounted")
        let pendingURL = documentsURL.appendingPathComponent("Pending")
        let missingURL = documentsURL.appendingPathComponent("Missing")
        for url in [mountedURL, pendingURL, missingURL] {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }

        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist"))
        for (url, uuid) in [(mountedURL, "MOUNTED"), (pendingURL, "PENDING"), (missingURL, "MISSING")] {
            try store.upsert(ContainerMountRecord(
                appName: "Focus", bundleIdentifier: "com.example.focus", dataDirType: DataDirType.containers.rawValue,
                mountPointPath: url.standardizedFileURL.path, volumeUUID: uuid, volumeName: "AppPorts-\(uuid)",
                externalRootPath: workspace.externalRootURL.path
            ))
        }

        let mountedPath = mountedURL.resolvingSymlinksInPath().path
        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: store,
            isMountPoint: { $0.resolvingSymlinksInPath().path == mountedPath },
            isVolumeOnline: { $0 == "PENDING" },
            isSandboxedApplication: { _ in true }
        )
        let items = await scanner.scanLibraryDirs(
            for: AppItem(name: "Focus.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )
        let statuses = Dictionary(uniqueKeysWithValues: items.map { ($0.path.lastPathComponent, $0.status) })

        XCTAssertEqual(statuses["Mounted"], "已挂载")
        XCTAssertEqual(statuses["Pending"], "待挂载")
        XCTAssertEqual(statuses["Missing"], "卷丢失")
        for name in ["Mounted", "Pending", "Missing"] {
            let item = try XCTUnwrap(items.first(where: { $0.path.lastPathComponent == name }))
            XCTAssertTrue(item.requiresMountMigration)
            XCTAssertNil(item.linkedDestination)
        }
    }

    func testManagedGroupContainerRootLinkIsReportedButNotMigratable() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let localGroupContainerURL = workspace.homeURL
            .appendingPathComponent("Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat")
        let externalGroupContainerURL = workspace.externalRootURL
            .appendingPathComponent("Group Containers/5A4RE8SF68.com.tencent.xinWeChat")

        try createDirectoryWithPayload(at: externalGroupContainerURL)
        try writeManagedLinkMetadata(
            sourcePath: localGroupContainerURL,
            destinationPath: externalGroupContainerURL,
            dataDirType: DataDirType.groupContainers.rawValue
        )
        try fileManager.createDirectory(
            at: localGroupContainerURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fileManager.createSymbolicLink(at: localGroupContainerURL, withDestinationURL: externalGroupContainerURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        let item = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == localGroupContainerURL.standardizedFileURL }))
        XCTAssertEqual(item.status, "已链接")
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, externalGroupContainerURL.standardizedFileURL)
        XCTAssertFalse(item.isMigratable)
        XCTAssertNotNil(item.nonMigratableReason)
    }

    // MARK: - 目录大小缓存

    func testFreshMeasurementIncludesWritesWhileFileRemainsOpen() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let directory = workspace.homeURL.appendingPathComponent("ActiveData")
        try createDirectoryWithPayload(at: directory)
        XCTAssertEqual(fastDirectorySize(at: directory), 7)

        let handle = try FileHandle(forWritingTo: directory.appendingPathComponent("payload.txt"))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 1, count: 4096))

        let result = measureDirectorySize(at: directory, useCache: false)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.bytes, 4103)
        XCTAssertEqual(fastDirectorySize(at: directory), 4103)
    }

    func testUnreadableDirectoryIsNotReportedOrCachedAsEmpty() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let directory = workspace.homeURL.appendingPathComponent("ProtectedData")
        try createDirectoryWithPayload(at: directory)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directory.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        guard !fileManager.isReadableFile(atPath: directory.path) else {
            throw XCTSkip("当前进程可绕过测试目录的文件权限")
        }

        let result = measureDirectorySize(at: directory)
        XCTAssertFalse(result.isComplete)
        XCTAssertEqual(result.bytes, 0)
        XCTAssertTrue(result.readIssues.contains(where: \.isPermissionDenied))

        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let retried = measureDirectorySize(at: directory)
        XCTAssertTrue(retried.isComplete)
        XCTAssertEqual(retried.bytes, 7)
    }

    func testPartialDirectorySizeIsNotCachedAsACompleteResult() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let directory = workspace.homeURL.appendingPathComponent("MixedData")
        let protected = directory.appendingPathComponent("Protected")
        try createDirectoryWithPayload(at: directory)
        try createDirectoryWithPayload(at: protected)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: protected.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: protected.path) }
        guard !fileManager.isReadableFile(atPath: protected.path) else {
            throw XCTSkip("当前进程可绕过测试目录的文件权限")
        }

        let partial = measureDirectorySize(at: directory)
        XCTAssertFalse(partial.isComplete)
        XCTAssertEqual(partial.bytes, 7)

        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: protected.path)
        let retried = measureDirectorySize(at: directory)
        XCTAssertTrue(retried.isComplete)
        XCTAssertEqual(retried.bytes, 14)
    }

    func testSizeMeasurementDistinguishesMissingAndEmptyDirectories() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let empty = workspace.homeURL.appendingPathComponent("Empty")
        try fileManager.createDirectory(at: empty, withIntermediateDirectories: true)

        let emptyResult = measureDirectorySize(at: empty)
        let missingResult = measureDirectorySize(at: workspace.homeURL.appendingPathComponent("Missing"))
        XCTAssertEqual(emptyResult.bytes, 0)
        XCTAssertTrue(emptyResult.isComplete)
        XCTAssertEqual(missingResult.bytes, 0)
        XCTAssertFalse(missingResult.isComplete)
    }

    func testSizeMeasurementDoesNotFollowNestedSymlinks() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let local = workspace.homeURL.appendingPathComponent("Local")
        let external = workspace.externalRootURL.appendingPathComponent("ExternalData")
        try createDirectoryWithPayload(at: local)
        try createDirectoryWithPayload(at: external)
        try fileManager.createSymbolicLink(at: local.appendingPathComponent("Linked"), withDestinationURL: external)

        let result = measureDirectorySize(at: local)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.bytes, 7)
    }

    func testNestedDirectoryChangesInvalidateEveryAncestorInBothMountStates() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let documents = workspace.homeURL.appendingPathComponent("Documents")
        let files = documents.appendingPathComponent("xwechat_files")
        let account = files.appendingPathComponent("account")
        try createDirectoryWithPayload(at: account)
        try Data(repeating: 1, count: 100).write(to: documents.appendingPathComponent("other.data"))
        try Data(repeating: 2, count: 20).write(to: files.appendingPathComponent("metadata.data"))

        for mounted in [false, true] {
            XCTAssertEqual(fastDirectorySize(at: account, isMountPoint: { _ in mounted }), 7)
            XCTAssertEqual(fastDirectorySize(at: files, isMountPoint: { _ in mounted }), 27)
            XCTAssertEqual(fastDirectorySize(at: documents, isMountPoint: { _ in mounted }), 127)
        }

        // Restore, unmount, and remount can grow or shrink the same nested path.
        for payloadSize in [4096, 0, 8192] {
            try Data(repeating: 3, count: payloadSize).write(to: account.appendingPathComponent("payload.txt"))
            invalidateSizeCache(for: account)

            for mounted in [false, true] {
                XCTAssertEqual(fastDirectorySize(at: account, isMountPoint: { _ in mounted }), Int64(payloadSize))
                XCTAssertEqual(fastDirectorySize(at: files, isMountPoint: { _ in mounted }), Int64(payloadSize + 20))
                XCTAssertEqual(fastDirectorySize(at: documents, isMountPoint: { _ in mounted }), Int64(payloadSize + 120))
            }
        }
    }

    func testAncestorInvalidationPreservesUnrelatedDirectoryCaches() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let changed = workspace.homeURL.appendingPathComponent("Documents/account")
        let sibling = workspace.homeURL.appendingPathComponent("Documents/other")
        let similarPrefix = workspace.homeURL.appendingPathComponent("DocumentsBackup")
        for directory in [changed, sibling, similarPrefix] {
            try createDirectoryWithPayload(at: directory)
            XCTAssertEqual(fastDirectorySize(at: directory), 7)
            try fileManager.removeItem(at: directory.appendingPathComponent("payload.txt"))
        }

        invalidateSizeCache(for: changed)

        XCTAssertEqual(fastDirectorySize(at: changed), 0)
        XCTAssertEqual(fastDirectorySize(at: sibling), 7)
        XCTAssertEqual(fastDirectorySize(at: similarPrefix), 7)
    }

    /// 未挂载的挂载点就是一个空目录，算出来是 0。这个 0 一旦被缓存，
    /// 卷挂好之后列表仍会一直显示「0 字节」，所以 0 不能进缓存。
    func testEmptyDirectorySizeIsNotCachedAsZero() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let mountPointURL = workspace.homeURL.appendingPathComponent("UnmountedMountPoint")
        try fileManager.createDirectory(at: mountPointURL, withIntermediateDirectories: true)
        XCTAssertEqual(fastDirectorySize(at: mountPointURL), 0)

        // 卷挂上了：同一个路径必须重新算出真实大小，而不是命中缓存的 0。
        try "payload".write(
            to: mountPointURL.appendingPathComponent("payload.txt"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(fastDirectorySize(at: mountPointURL), Int64("payload".utf8.count))
    }

    /// 卷被别的进程卸掉或挂回来时，缓存要跟着挂载状态走，不能沿用上一状态的大小。
    func testSizeCacheFollowsMountState() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let directoryURL = workspace.homeURL.appendingPathComponent("MountedDirectory")
        try createDirectoryWithPayload(at: directoryURL)
        let payloadSize = Int64("payload".utf8.count)

        var mounted = true
        let mountState: (URL) -> Bool = { _ in mounted }

        XCTAssertEqual(fastDirectorySize(at: directoryURL, isMountPoint: mountState), payloadSize)

        // 卷被外部卸载：同一路径现在是空目录，缓存里那份"已挂载"的大小不能继续沿用。
        try fileManager.removeItem(at: directoryURL.appendingPathComponent("payload.txt"))
        mounted = false
        XCTAssertEqual(fastDirectorySize(at: directoryURL, isMountPoint: mountState), 0)

        // 卷挂回来：重新算出真实大小，而不是命中卸载期间算出的 0。
        try "payload".write(
            to: directoryURL.appendingPathComponent("payload.txt"),
            atomically: true,
            encoding: .utf8
        )
        mounted = true
        XCTAssertEqual(fastDirectorySize(at: directoryURL, isMountPoint: mountState), payloadSize)
    }

    /// 非 0 结果仍然缓存，避免每次扫描都重新遍历大目录。
    func testNonZeroDirectorySizeIsCached() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let directoryURL = workspace.homeURL.appendingPathComponent("CachedDirectory")
        try createDirectoryWithPayload(at: directoryURL)
        let firstSize = fastDirectorySize(at: directoryURL)
        XCTAssertGreaterThan(firstSize, 0)

        // 文件被删掉后仍然命中缓存（这正是缓存存在的意义）。
        try fileManager.removeItem(at: directoryURL.appendingPathComponent("payload.txt"))
        XCTAssertEqual(fastDirectorySize(at: directoryURL), firstSize)

        // 缓存失效后回到真实大小。
        invalidateSizeCache(for: directoryURL)
        XCTAssertEqual(fastDirectorySize(at: directoryURL), 0)
    }

    func testInvalidateEvictsDescendantAndSymlinkCanonicalMemoryCaches() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        // 1. Invalidating an ancestor directory must also evict cached descendants.
        let parentDir = workspace.homeURL.appendingPathComponent("ParentApp")
        let childDir = parentDir.appendingPathComponent("Sub/Media")
        try createDirectoryWithPayload(at: childDir)
        XCTAssertEqual(fastDirectorySize(at: childDir), 7)
        XCTAssertEqual(fastDirectorySize(at: parentDir), 7)

        try Data(repeating: 0x41, count: 256).write(to: childDir.appendingPathComponent("payload.txt"))
        invalidateSizeCache(for: parentDir)
        XCTAssertEqual(fastDirectorySize(at: childDir), 256)
        XCTAssertEqual(fastDirectorySize(at: parentDir), 256)

        // 2. Invalidating via canonical real path evicts symlink-ancestor-keyed entry (and blocks stale epoch writes).
        let realParent = workspace.externalRootURL.appendingPathComponent("RealCacheParent")
        let realTarget = realParent.appendingPathComponent("TargetDir")
        let symlinkParent = workspace.homeURL.appendingPathComponent("SymlinkCacheParent")
        let aliasTarget = symlinkParent.appendingPathComponent("TargetDir")
        try createDirectoryWithPayload(at: realTarget)
        try fileManager.createSymbolicLink(at: symlinkParent, withDestinationURL: realParent)

        let staleEpoch = MemoryDirectorySizeCache.shared.currentEpoch()
        XCTAssertEqual(fastDirectorySize(at: aliasTarget), 7)
        try Data(repeating: 0x42, count: 512).write(to: realTarget.appendingPathComponent("payload.txt"))
        invalidateSizeCache(for: realTarget)

        // Stale epoch write for symlink alias must be rejected after realTarget invalidation.
        MemoryDirectorySizeCache.shared.store(
            7,
            forKey: sizeCacheKey(for: aliasTarget.standardizedFileURL.path, isMountPoint: false),
            path: aliasTarget.standardizedFileURL.path,
            canonicalPath: realTarget.resolvingSymlinksInPath().standardizedFileURL.path,
            startedAtEpoch: staleEpoch
        )
        XCTAssertEqual(fastDirectorySize(at: aliasTarget), 512)
    }

    // MARK: - 工具目录的卷挂载

    /// 工具目录扫描传 bundleID = nil，挂载账本必须照样生效；
    /// 早期实现用容器目录过滤记录，导致 `.codebuddy` 已挂载却一直显示「本地」。
    func testKnownToolDirectoryWithMountRecordIsReportedAsMounted() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent(".gradle").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)

        let storeURL = workspace.rootURL.appendingPathComponent("scanner-records.plist")
        let store = ContainerMountStore(fileURL: storeURL)
        try store.upsert(ContainerMountRecord(
            appName: "Gradle 缓存",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: localURL.path,
            volumeUUID: "11111111-2222-3333-4444-555555555555",
            volumeName: "AppPorts-Gradle-test",
            externalRootPath: workspace.externalRootURL.path
        ))

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: store,
            isMountPoint: { $0.standardizedFileURL.path == localURL.path },
            isVolumeOnline: { _ in true }
        )
        let items = await scanner.scanKnownDotFolders()
        let item = try XCTUnwrap(items.first { $0.path.standardizedFileURL.path == localURL.path })

        XCTAssertEqual(item.status, DataDirStatus.mounted)
        XCTAssertNil(item.linkedDestination)
    }

    func testKnownToolDirectoryWithOfflineVolumeIsReportedAsVolumeMissing() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent(".gradle").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)

        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "Gradle 缓存",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: localURL.path,
            volumeUUID: "11111111-2222-3333-4444-555555555555",
            volumeName: "AppPorts-Gradle-test",
            externalRootPath: workspace.externalRootURL.path
        ))

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: store,
            isMountPoint: { _ in false },
            isVolumeOnline: { _ in false }
        )
        let items = await scanner.scanKnownDotFolders()
        let item = try XCTUnwrap(items.first { $0.path.standardizedFileURL.path == localURL.path })

        XCTAssertEqual(item.status, DataDirStatus.volumeMissing)
    }

    /// 卷离线时工具目录要进「挂载暂停」名单：工具目录页据此跳过大小统计，
    /// 否则只读占位会被统计成 0，看起来像数据被清空了。
    func testKnownToolDirectoryWithOfflineVolumeIsPausedForSizeMeasurement() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent(".gradle").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)

        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "Gradle 缓存",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: localURL.path,
            volumeUUID: "11111111-2222-3333-4444-555555555555",
            volumeName: "AppPorts-Gradle-test",
            externalRootPath: workspace.externalRootURL.path
        ))

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: store,
            isMountPoint: { _ in false },
            isVolumeOnline: { _ in false }
        )
        _ = await scanner.scanKnownDotFolders()
        let paused = await scanner.pausedMountDirectoriesSnapshot()

        XCTAssertTrue(
            directoryIncludesPausedMount(at: localURL, pausedMountDirectories: paused),
            "卷离线的工具目录应进入挂载暂停名单"
        )
    }

    func testKnownToolDirectoryMountedIsNotPausedForSizeMeasurement() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent(".gradle").standardizedFileURL
        try createDirectoryWithPayload(at: localURL)

        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        try store.upsert(ContainerMountRecord(
            appName: "Gradle 缓存",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: localURL.path,
            volumeUUID: "11111111-2222-3333-4444-555555555555",
            volumeName: "AppPorts-Gradle-test",
            externalRootPath: workspace.externalRootURL.path
        ))

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: store,
            isMountPoint: { $0.standardizedFileURL.path == localURL.path },
            isVolumeOnline: { _ in true }
        )
        _ = await scanner.scanKnownDotFolders()
        let paused = await scanner.pausedMountDirectoriesSnapshot()

        XCTAssertFalse(directoryIncludesPausedMount(at: localURL, pausedMountDirectories: paused))
    }

    private func makeWorkspace() throws -> (rootURL: URL, homeURL: URL, appsURL: URL, externalRootURL: URL) {
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent("DataDirScannerTests-\(UUID().uuidString)")
        let homeURL = rootURL.appendingPathComponent("Home")
        let appsURL = rootURL.appendingPathComponent("Applications")
        let externalRootURL = rootURL.appendingPathComponent("External")

        try fileManager.createDirectory(at: homeURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appsURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: externalRootURL, withIntermediateDirectories: true)

        return (rootURL, homeURL, appsURL, externalRootURL)
    }

    private func cleanupWorkspace(_ rootURL: URL) {
        try? fileManager.removeItem(at: rootURL)
    }

    private func createAppBundle(named name: String, bundleID: String, in appsURL: URL) throws -> URL {
        let appURL = appsURL.appendingPathComponent(name)
        let contentsURL = appURL.appendingPathComponent("Contents")
        let macOSURL = contentsURL.appendingPathComponent("MacOS")
        try fileManager.createDirectory(at: macOSURL, withIntermediateDirectories: true)

        let executableURL = macOSURL.appendingPathComponent(name.replacingOccurrences(of: ".app", with: ""))
        try "echo test".write(to: executableURL, atomically: true, encoding: .utf8)

        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist")
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": name.replacingOccurrences(of: ".app", with: "")
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: infoPlistURL)

        return appURL
    }

    private func createDirectoryWithPayload(at directoryURL: URL) throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try "payload".write(
            to: directoryURL.appendingPathComponent("payload.txt"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func assertIssue49KnownToolDirectoryState(
        relativePath: String,
        localState: Issue49LocalState,
        externalState: Issue49ExternalState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localURL = workspace.homeURL.appendingPathComponent(relativePath)
        let externalURL = workspace.externalRootURL
            .appendingPathComponent(DataDirType.dotFolder.rawValue)
            .appendingPathComponent(relativePath)
        let externalParentURL = externalURL.deletingLastPathComponent()
        let manualTargetURL = workspace.rootURL
            .appendingPathComponent("ManualTargets")
            .appendingPathComponent(relativePath)
        let danglingTargetURL = workspace.rootURL
            .appendingPathComponent("MissingTargets")
            .appendingPathComponent(relativePath)

        switch externalState {
        case .missing:
            break
        case .directory:
            try createDirectoryWithPayload(at: externalURL)
        case .regularFile:
            try fileManager.createDirectory(at: externalParentURL, withIntermediateDirectories: true)
            try "external file".write(to: externalURL, atomically: true, encoding: .utf8)
        }

        switch localState {
        case .missing:
            break
        case .directory:
            try createDirectoryWithPayload(at: localURL)
        case .regularFile:
            try "local file".write(to: localURL, atomically: true, encoding: .utf8)
        case .unmanagedSymlink:
            try createDirectoryWithPayload(at: manualTargetURL)
            try fileManager.createSymbolicLink(at: localURL, withDestinationURL: manualTargetURL)
        case .danglingSymlink:
            try fileManager.createSymbolicLink(at: localURL, withDestinationURL: danglingTargetURL)
        }

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanKnownDotFolders(
            externalRootURL: workspace.externalRootURL
        )
        let item = items.first { $0.path.standardizedFileURL == localURL.standardizedFileURL }
        let caseDescription = "\(relativePath), local=\(localState), external=\(externalState)"

        switch localState {
        case .missing:
            if externalState == .directory {
                let item = try XCTUnwrap(item, caseDescription, file: file, line: line)
                XCTAssertEqual(item.status, "待接回", caseDescription, file: file, line: line)
                XCTAssertEqual(
                    item.linkedDestination?.standardizedFileURL,
                    externalURL.standardizedFileURL,
                    caseDescription,
                    file: file,
                    line: line
                )
            } else {
                XCTAssertNil(item, caseDescription, file: file, line: line)
            }
        case .directory:
            let item = try XCTUnwrap(item, caseDescription, file: file, line: line)
            XCTAssertEqual(item.status, "本地", caseDescription, file: file, line: line)
            XCTAssertNil(item.linkedDestination, caseDescription, file: file, line: line)
        case .regularFile:
            XCTAssertNil(item, caseDescription, file: file, line: line)
        case .unmanagedSymlink:
            let item = try XCTUnwrap(item, caseDescription, file: file, line: line)
            XCTAssertEqual(item.status, "现有软链", caseDescription, file: file, line: line)
            XCTAssertEqual(
                item.linkedDestination?.standardizedFileURL,
                manualTargetURL.standardizedFileURL,
                caseDescription,
                file: file,
                line: line
            )
        case .danglingSymlink:
            let item = try XCTUnwrap(item, caseDescription, file: file, line: line)
            XCTAssertEqual(item.status, "现有软链", caseDescription, file: file, line: line)
            XCTAssertEqual(
                item.linkedDestination?.standardizedFileURL,
                danglingTargetURL.standardizedFileURL,
                caseDescription,
                file: file,
                line: line
            )
        }
    }

    private func writeManagedLinkMetadata(
        sourcePath: URL,
        destinationPath: URL,
        dataDirType: String
    ) throws {
        let metadata: [String: Any] = [
            "schemaVersion": 1,
            "managedBy": "com.shimoko.AppPorts",
            "sourcePath": sourcePath.standardizedFileURL.path,
            "destinationPath": destinationPath.standardizedFileURL.path,
            "dataDirType": dataDirType
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: metadata, format: .binary, options: 0)
        try data.write(
            to: destinationPath.appendingPathComponent(".appports-link-metadata.plist"),
            options: .atomic
        )
    }

    // MARK: - 微信容器扫描策略测试

    func testUnreadableWeChatContainerReportsIncompleteScanAndCanBeRetried() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let dataURL = workspace.homeURL.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data")
        let accountURL = dataURL.appendingPathComponent("Documents/xwechat_files/account")
        let cacheURL = workspace.homeURL.appendingPathComponent("Library/Caches/com.tencent.xinWeChat")
        try createDirectoryWithPayload(at: accountURL)
        try createDirectoryWithPayload(at: cacheURL)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dataURL.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dataURL.path) }
        guard !fileManager.isReadableFile(atPath: dataURL.path) else {
            throw XCTSkip("当前进程可绕过测试目录的文件权限")
        }

        let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist")))
        let app = AppItem(name: "WeChat.app", path: appURL, status: "本地")
        let partial = await scanner.scanLibraryDirsWithDiagnostics(for: app)
        XCTAssertTrue(partial.items.contains { $0.path.resolvingSymlinksInPath() == cacheURL.resolvingSymlinksInPath() })
        XCTAssertTrue(partial.readIssues.contains {
            $0.url.resolvingSymlinksInPath() == dataURL.resolvingSymlinksInPath() && $0.isPermissionDenied
        })

        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dataURL.path)
        let retried = await scanner.scanLibraryDirsWithDiagnostics(for: app)
        XCTAssertTrue(retried.readIssues.isEmpty)
        XCTAssertTrue(retried.items.contains { $0.path.resolvingSymlinksInPath() == accountURL.resolvingSymlinksInPath() })
    }

    func testWeChatContainerSurfacesLockedSystemDataAtDataLevel() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let containerURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat")
        let dataURL = containerURL.appendingPathComponent("Data")

        try createDirectoryWithPayload(at: dataURL.appendingPathComponent("Documents"))
        try createDirectoryWithPayload(at: dataURL.appendingPathComponent("Library"))
        try createDirectoryWithPayload(at: dataURL.appendingPathComponent("SystemData"))

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        // 仅 Documents 和 Library 出现（作为不可迁移父节点）
        let dataLevelItems = items.filter { $0.path.deletingLastPathComponent().lastPathComponent == "Data" }
        let dataLevelNames = Set(dataLevelItems.map { $0.path.lastPathComponent })
        XCTAssertEqual(dataLevelNames, ["Documents", "Library", "SystemData"])
        for item in dataLevelItems {
            XCTAssertFalse(item.isMigratable)
        }
    }

    func testWeChatXwechatFilesSubdirectoriesAreIndividuallyMigratable() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let xwechatFilesURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files")

        try createDirectoryWithPayload(at: xwechatFilesURL.appendingPathComponent("msg"))
        try createDirectoryWithPayload(at: xwechatFilesURL.appendingPathComponent("file"))
        try createDirectoryWithPayload(at: xwechatFilesURL.appendingPathComponent("video"))

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        let xChildren = items.filter { $0.path.path.contains("xwechat_files/") }
        XCTAssertEqual(xChildren.count, 3)
        for child in xChildren {
            XCTAssertTrue(child.isMigratable)
            XCTAssertEqual(child.status, "本地")
        }
    }

    func testWeChatXwechatFilesItselfIsNotMigratable() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let xwechatFilesURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files")
        try createDirectoryWithPayload(at: xwechatFilesURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        let xDir = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == xwechatFilesURL.standardizedFileURL }))
        XCTAssertFalse(xDir.isMigratable)
        XCTAssertNotNil(xDir.nonMigratableReason)
    }

    func testWeChatApplicationSupportComTencentXinWeChatIsMigratable() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let weChatDataURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat")
        try createDirectoryWithPayload(at: weChatDataURL)

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        let weChatItem = try XCTUnwrap(items.first(where: { $0.path.standardizedFileURL == weChatDataURL.standardizedFileURL }))
        XCTAssertTrue(weChatItem.isMigratable)
        XCTAssertEqual(weChatItem.status, "本地")
    }

    func testWeChatOtherDocumentsChildrenAreVisibleButLocked() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let documentsURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents")
        try createDirectoryWithPayload(at: documentsURL.appendingPathComponent("OtherStuff"))
        try createDirectoryWithPayload(at: documentsURL.appendingPathComponent("RandomDir"))

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        XCTAssertTrue(items.contains { $0.path.lastPathComponent == "OtherStuff" })
        XCTAssertTrue(items.contains { $0.path.lastPathComponent == "RandomDir" })
        for item in items {
            if item.path.path.contains("OtherStuff") { XCTAssertFalse(item.isMigratable) }
            if item.path.path.contains("RandomDir") { XCTAssertFalse(item.isMigratable) }
        }
    }

    func testWeChatOtherLibraryChildrenAreVisibleButLocked() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let libraryURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Library")
        try createDirectoryWithPayload(at: libraryURL.appendingPathComponent("Caches"))
        try createDirectoryWithPayload(at: libraryURL.appendingPathComponent("Preferences"))

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        XCTAssertTrue(items.contains { $0.path.lastPathComponent == "Caches" })
        XCTAssertTrue(items.contains { $0.path.lastPathComponent == "Preferences" })
        for item in items {
            if item.path.path.contains("Data/Library/Caches") { XCTAssertFalse(item.isMigratable) }
            if item.path.path.contains("Data/Library/Preferences") { XCTAssertFalse(item.isMigratable) }
        }
    }

    func testWeChatOtherApplicationSupportChildrenAreVisibleButLocked() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let appSupportURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support")
        try createDirectoryWithPayload(at: appSupportURL.appendingPathComponent("com.other.App"))
        try createDirectoryWithPayload(at: appSupportURL.appendingPathComponent("RandomSupport"))

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        XCTAssertTrue(items.contains { $0.path.lastPathComponent == "com.other.App" })
        XCTAssertTrue(items.contains { $0.path.lastPathComponent == "RandomSupport" })
        for item in items {
            if item.path.path.contains("com.other.App") { XCTAssertFalse(item.isMigratable) }
            if item.path.path.contains("RandomSupport") { XCTAssertFalse(item.isMigratable) }
        }
    }

    func testWeChatNonDocumentsNonLibraryDataChildrenAreVisibleButLocked() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let dataURL = workspace.homeURL
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data")
        try createDirectoryWithPayload(at: dataURL.appendingPathComponent("SystemData"))

        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )

        XCTAssertTrue(items.contains { $0.path.lastPathComponent == "SystemData" })
        for item in items {
            if item.path.path.contains("SystemData") { XCTAssertFalse(item.isMigratable) }
        }
    }
    func testPersonalFolderShortcutsAreLockedUnmeasuredAndHiddenWithStructure() async throws {
        for bundleID in ["com.tencent.xinWeChat", "com.example.test"] {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            let appURL = try createAppBundle(named: "Example.app", bundleID: bundleID, in: workspace.appsURL)
            let data = workspace.homeURL.appendingPathComponent("Library/Containers/\(bundleID)/Data")
            try fileManager.createDirectory(at: data, withIntermediateDirectories: true)
            for name in ["Desktop", "Pictures", "Downloads"] {
                let target = workspace.homeURL.appendingPathComponent(name)
                try createDirectoryWithPayload(at: target)
                try fileManager.createSymbolicLink(at: data.appendingPathComponent(name), withDestinationURL: target)
            }
            let scanner = DataDirScanner(homeDir: workspace.homeURL,
                mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist")))
            let items = await scanner.scanLibraryDirs(for: AppItem(name: "Example.app", path: appURL, status: "本地"), externalRootURL: workspace.externalRootURL)
            for name in ["Desktop", "Pictures", "Downloads"] {
                let row = try XCTUnwrap(items.first { $0.path.standardizedFileURL.path == data.appendingPathComponent(name).standardizedFileURL.path })
                XCTAssertTrue(row.isUserDirectoryLink)
                XCTAssertFalse(row.isMigratable)
                XCTAssertFalse(row.canRestore)
                XCTAssertNil(row.sizeMeasurementURL)
                XCTAssertEqual(row.size, "—")
                XCTAssertEqual(row.sizeBytes, 0)
                let measured = await scanner.calculateSize(for: row)
                XCTAssertEqual(measured, 0)
                XCTAssertFalse(row.matchesVisibility(showZeroByteDirectories: true, showNonMigratableDirectories: false))
                XCTAssertFalse(row.matchesVisibility(showZeroByteDirectories: false, showNonMigratableDirectories: true))
                XCTAssertEqual(try String(contentsOf: workspace.homeURL.appendingPathComponent(name + "/payload.txt")), "payload")
            }
        }
    }

    func testEveryContainerStructuralDirectoryIsVisibleButCannotMigrate() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Example.app", bundleID: "com.example.test", in: workspace.appsURL)
        let container = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.test")
        let relatives = ["", "Data", "Data/Documents", "Data/Library", "Data/Library/Application Scripts",
                         "Data/Library/Application Support", "Data/Library/Caches", "Data/Library/Images",
                         "Data/Library/Logs", "Data/Library/Preferences", "Data/Library/Saved Application State",
                         "Data/SystemData", "Data/tmp"]
        for relative in relatives {
            try createDirectoryWithPayload(at: container.appendingPathComponent(relative))
        }
        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "Example.app", path: appURL, status: "本地"))
        for relative in relatives {
            let url = container.appendingPathComponent(relative).standardizedFileURL
            let item = try XCTUnwrap(items.first { $0.path.standardizedFileURL == url }, relative)
            XCTAssertFalse(item.isMigratable, relative)
            XCTAssertNotNil(item.nonMigratableReason, relative)
        }
    }

    func testChangingLockReasonChangesItemEquality() {
        var original = DataDirItem(name: "Data", path: URL(fileURLWithPath: "/Data"), type: .containers,
                                   priority: .critical, description: "", isMigratable: false,
                                   nonMigratableReason: "System structure")
        let previous = original
        original.nonMigratableReason = "Read failed"
        XCTAssertNotEqual(original, previous)
    }

    func testMissingAndDeepMountRecordsAreMergedByBundleIdentity() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        let paths = ["Library/Containers/com.tencent.xinWeChat/Data/Library/Caches",
                     "Library/Containers/com.tencent.xinWeChat/Data/SystemData/hidden/deep/history",
                     "Library/Group Containers/legacy-renamed/Data/deep"]
        for path in paths {
            try store.upsert(ContainerMountRecord(appName: "Old display name", bundleIdentifier: "com.tencent.xinWeChat",
                dataDirType: path.contains("Group Containers") ? DataDirType.groupContainers.rawValue : DataDirType.containers.rawValue,
                mountPointPath: workspace.homeURL.appendingPathComponent(path).path,
                volumeUUID: path, volumeName: "history", externalRootPath: workspace.externalRootURL.path))
        }
        let unrelated = workspace.homeURL.appendingPathComponent("Library/Containers/com.other/Data")
        try store.upsert(ContainerMountRecord(appName: "WeChat", bundleIdentifier: "com.other",
            dataDirType: DataDirType.containers.rawValue, mountPointPath: unrelated.path,
            volumeUUID: "unrelated", volumeName: "other", externalRootPath: workspace.externalRootURL.path))
        let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: store,
                                     isMountPoint: { _ in false }, isVolumeOnline: { _ in false })
        let items = await scanner.scanLibraryDirs(for: AppItem(name: "WeChat.app", path: appURL, status: "本地"))
        for path in paths {
            let item = try XCTUnwrap(items.first { $0.path.path == workspace.homeURL.appendingPathComponent(path).path })
            XCTAssertEqual(item.status, DataDirStatus.volumeMissing)
            XCTAssertTrue(item.canRestore)
        }
        XCTAssertFalse(items.contains { $0.path == unrelated })
    }

    func testLockedHistoricalLinkRetainsNeedsNormalizationRecovery() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let source = workspace.homeURL.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents")
        let target = workspace.externalRootURL.appendingPathComponent("old-location")
        try createDirectoryWithPayload(at: target)
        try writeManagedLinkMetadata(sourcePath: source, destinationPath: target, dataDirType: DataDirType.containers.rawValue)
        try fileManager.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: source, withDestinationURL: target)
        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"), externalRootURL: workspace.externalRootURL)
        let item = try XCTUnwrap(items.first { $0.path.standardizedFileURL == source.standardizedFileURL })
        XCTAssertEqual(item.status, DataDirStatus.needsNormalization)
        XCTAssertFalse(item.isMigratable)
        XCTAssertTrue(item.canRestore)
        XCTAssertFalse(items.contains { $0.path.path.hasPrefix(source.path + "/") })
    }

    func testIncompleteTransferOutsideDiscoveryDepthRemainsVisibleAndBlocked() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let source = workspace.homeURL.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/SystemData/hidden/deep/operation")
        try createDirectoryWithPayload(at: source)
        let destination = workspace.externalRootURL.appendingPathComponent("operation")
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        let transfer = DataTransferRecord(mode: .symlink, direction: .migrate, sourceID: source.path,
            appName: "Old name", bundleIdentifier: "com.tencent.xinWeChat", dataDirType: DataDirType.containers.rawValue,
            originalPath: source.path, activePath: source.path, destinationPath: destination.path,
            sourceIdentity: try DataPathIdentity.capture(source))
        try store.beginTransfer(transfer)
        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: store).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"))
        let item = try XCTUnwrap(items.first { $0.path.standardizedFileURL == source.standardizedFileURL })
        XCTAssertFalse(item.isMigratable)
        XCTAssertTrue(item.matchesVisibility(showZeroByteDirectories: false, showNonMigratableDirectories: false))
    }

    func testUnresolvedRetainedMigrationBlocksRemigrationAndRemainsVisible() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Synthetic.app", bundleID: "com.example.synthetic", in: workspace.appsURL)
        let source = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.synthetic/Data/Documents/Payload")
        try createDirectoryWithPayload(at: source)
        let destination = workspace.externalRootURL.appendingPathComponent("operation")
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        var transfer = DataTransferRecord(mode: .symlink, direction: .migrate, sourceID: source.path,
            appName: "Synthetic", bundleIdentifier: "com.example.synthetic", dataDirType: DataDirType.containers.rawValue,
            originalPath: source.path, activePath: source.path, destinationPath: destination.path,
            sourceIdentity: try DataPathIdentity.capture(source))
        try store.beginTransfer(transfer)
        transfer.phase = .copying
        try store.updateTransfer(transfer)
        transfer.phase = .verified
        transfer.destinationIdentity = try DataPathIdentity.capture(source)
        transfer.baseline = Data("fixture-baseline".utf8)
        try store.updateTransfer(transfer)
        transfer.phase = .switching
        try store.updateTransfer(transfer)
        try store.finalizeTransfer(operationID: transfer.operationID, baseline: transfer.baseline!)
        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: store).scanLibraryDirs(
            for: AppItem(name: "Synthetic.app", path: appURL, status: "本地"))
        let item = try XCTUnwrap(items.first { $0.path.standardizedFileURL == source.standardizedFileURL })
        XCTAssertFalse(item.isMigratable)
        XCTAssertEqual(item.pathPolicy?.reason, .retainedOriginal)
        XCTAssertTrue(item.matchesVisibility(showZeroByteDirectories: false, showNonMigratableDirectories: false))
    }

    func testCompletedRestoreIsMigratableWithTwoRetainedCopiesUnlessEntryChangedOrRecoveryIsPending() async throws {
        for state in ["restored", "used-after-restore", "cleanup-retry", "replaced", "needs-recovery"] {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            let bundleID = "com.example.restored"
            let appURL = try createAppBundle(named: "Restored.app", bundleID: bundleID, in: workspace.appsURL)
            let source = workspace.homeURL.appendingPathComponent("Library/Application Support/Restored")
            try createDirectoryWithPayload(at: source)
            let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("roundtrip.plist"))
            let mover = DataDirMover(homeDir: workspace.homeURL, store: store, runner: IdleScannerFixtureRunner())
            let item = DataDirItem(name: "Restored", path: source, type: .applicationSupport,
                                   priority: .critical, description: "", associatedAppName: "Restored",
                                   associatedBundleIdentifier: bundleID)
            try await mover.migrate(item: item, to: workspace.externalRootURL, progressHandler: nil)
            let external = source.resolvingSymlinksInPath()
            try Data("used-on-external".utf8).write(to: external.appendingPathComponent("payload.txt"))
            try await mover.restore(item: item, progressHandler: nil)
            XCTAssertEqual(try store.transfers().count, 2)
            var restored = try XCTUnwrap(try store.transfers().first { $0.direction == .restore })

            switch state {
            case "used-after-restore":
                try Data("used-locally".utf8).write(to: source.appendingPathComponent("payload.txt"))
            case "cleanup-retry":
                restored.phase = .cleanupRequested
                restored.recoverableReason = "Cleanup can retry after the completed restore"
                try store.updateTransfer(restored)
            case "replaced":
                try fileManager.moveItem(at: source, to: source.appendingPathExtension("previous"))
                try createDirectoryWithPayload(at: source)
            case "needs-recovery":
                restored.phase = .needsRecovery
                restored.recoverableReason = "Interrupted cleanup"
                try store.updateTransfer(restored)
            default:
                break
            }

            let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: store).scanLibraryDirs(
                for: AppItem(name: "Restored.app", path: appURL, status: DataDirStatus.local),
                externalRootURL: workspace.externalRootURL)
            let scanned = try XCTUnwrap(items.first { $0.path.standardizedFileURL == source.standardizedFileURL })
            XCTAssertEqual(scanned.status, DataDirStatus.local, state)
            XCTAssertEqual(scanned.isMigratable, ["restored", "used-after-restore", "cleanup-retry"].contains(state), state)
            XCTAssertEqual(scanned.hasCompletedRestore, scanned.isMigratable, state)
            XCTAssertEqual(scanned.recoveryOperationID, restored.operationID, state)
            XCTAssertNil(scanned.linkedDestination, state)
            XCTAssertTrue(scanned.matchesVisibility(showZeroByteDirectories: false, showNonMigratableDirectories: false), state)
            XCTAssertEqual(try store.transfers().count, 2, "Scanning must not delete retained data")
        }
    }

    private struct IdleScannerFixtureRunner: ShellCommandRunning {
        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data(), timedOut: false)
        }
    }

    func testPersistedRemountInterventionReasonIsVisibleAfterRescan() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Synthetic.app", bundleID: "com.example.synthetic", in: workspace.appsURL)
        let source = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.synthetic/Data/Documents/Payload")
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        try store.upsert(ContainerMountRecord(appName: "Synthetic", bundleIdentifier: "com.example.synthetic",
            dataDirType: DataDirType.containers.rawValue, mountPointPath: source.path, volumeUUID: "OFFLINE",
            volumeName: "Synthetic", externalRootPath: workspace.externalRootURL.path))
        try store.setRemountIntervention(volumeUUID: "OFFLINE", reason: "Preserved local files prevent overlay")
        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: store).scanLibraryDirs(
            for: AppItem(name: "Synthetic.app", path: appURL, status: "本地"))
        let item = try XCTUnwrap(items.first { $0.path.standardizedFileURL == source.standardizedFileURL })
        XCTAssertFalse(item.isMigratable)
        XCTAssertEqual(item.nonMigratableReason, "Preserved local files prevent overlay")
        XCTAssertTrue(item.canRestore)
    }

    func testPersistentLinkIndexRetainsMissingDeepHistoricalSourceWithRecovery() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let source = workspace.homeURL.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/SystemData/a/b/missing")
        let target = workspace.externalRootURL.appendingPathComponent("historic-target")
        try createDirectoryWithPayload(at: target)
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        try store.upsertManagedLink(ManagedDataLinkRecord(operationID: UUID(), originalPath: source.path,
            destinationPath: target.path, destinationIdentity: try DataPathIdentity.capture(target), appName: "Old display name",
            bundleIdentifier: "com.tencent.xinWeChat", dataDirType: DataDirType.containers.rawValue))
        let items = await DataDirScanner(homeDir: workspace.homeURL, mountStore: store).scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"))
        let item = try XCTUnwrap(items.first { $0.path.standardizedFileURL == source.standardizedFileURL })
        XCTAssertEqual(item.status, DataDirStatus.missing)
        XCTAssertFalse(item.isMigratable)
        XCTAssertTrue(item.canRestore)
        XCTAssertEqual(item.linkedDestination?.standardizedFileURL, target.standardizedFileURL)
        XCTAssertTrue(item.matchesVisibility(showZeroByteDirectories: false, showNonMigratableDirectories: false))
    }

    func testWeChatSplitDiscoveryAddsOnlyTwoMembersAndGroupsActionsAtAccount() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let account = PartialWeChatMigrationPolicy(homeDirectory: workspace.homeURL).accountsRoot.appendingPathComponent("wxid_fixture")
        for name in ["msg", "business", "db_storage", "config", "resource"] {
            try createDirectoryWithPayload(at: account.appendingPathComponent(name))
        }
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("split-records.plist"))
        let app = AppItem(name: "WeChat.app", path: appURL, status: "本地")
        let before = await DataDirScanner(homeDir: workspace.homeURL, mountStore: store,
            partialWeChatMigrationEnabled: false).scanLibraryDirs(for: app)
        let after = await DataDirScanner(homeDir: workspace.homeURL, mountStore: store,
            partialWeChatMigrationEnabled: true).scanLibraryDirs(for: app)
        XCTAssertEqual(Set(after.map(\.id)).subtracting(before.map(\.id)),
                       Set(["msg", "business"].map { account.appendingPathComponent($0).path }))
        for member in after where member.path.deletingLastPathComponent().standardizedFileURL.path == account.standardizedFileURL.path {
            XCTAssertTrue(member.requiresMountMigration)
            XCTAssertTrue(member.isMigratable)
        }
        var migrated = after
        for index in migrated.indices where migrated[index].path.deletingLastPathComponent().standardizedFileURL.path == account.standardizedFileURL.path {
            migrated[index].status = DataDirStatus.mounted
            migrated[index].hasMountTransferRecord = true
        }
        let grouped = WeChatAccountMigrationService.groupedItems(migrated, homeDirectory: workspace.homeURL)
        XCTAssertFalse(grouped.contains { $0.path.deletingLastPathComponent().standardizedFileURL.path == account.standardizedFileURL.path })
        let row = try XCTUnwrap(grouped.first { $0.path.standardizedFileURL.path == account.standardizedFileURL.path })
        XCTAssertEqual(row.weChatSplitMembers.count, 2)
        XCTAssertTrue(row.canRestore)
        XCTAssertFalse(row.isMigratable)
    }

    func testManualPauseIsIndependentFromMountedOnlineAndOfflineStates() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Example.app", bundleID: "com.example.test", in: workspace.appsURL)
        let source = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.test/Data/Documents/Cache")
        try createDirectoryWithPayload(at: source)
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        let record = ContainerMountRecord(appName: "Example", bundleIdentifier: "com.example.test", dataDirType: DataDirType.containers.rawValue,
            mountPointPath: source.path, volumeUUID: "PAUSED", volumeName: "Paused", externalRootPath: workspace.externalRootURL.path)
        try store.upsert(record)
        try store.setManuallyUnmounted(true, record: record)
        let app = AppItem(name: "Example.app", path: appURL, status: "本地")
        for expectedStatus in [DataDirStatus.mounted, DataDirStatus.pendingMount, DataDirStatus.volumeMissing] {
            let mounted = expectedStatus == DataDirStatus.mounted
            let online = expectedStatus != DataDirStatus.volumeMissing
            let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: store,
                isMountPoint: { $0.standardizedFileURL.path == source.standardizedFileURL.path && mounted },
                isVolumeOnline: { _ in online })
            let items = await scanner.scanLibraryDirs(for: app)
            let item = try XCTUnwrap(items.first { $0.path.standardizedFileURL == source.standardizedFileURL })
            XCTAssertEqual(item.status, expectedStatus)
            XCTAssertTrue(item.autoMountPaused)
            XCTAssertTrue(item.canRestore)
            var resumed = item
            resumed.autoMountPaused = false
            XCTAssertNotEqual(item, resumed, "A pause-only change must refresh an otherwise unchanged row")
        }
    }

    func testPausedGuardAndAncestorSizesRemainIncompleteWithoutPermissionGuidance() async throws {
        try await assertPausedGuardAndAncestorSizes(mode: 0)
    }

    func testReadablePausedGuardAndAncestorSizesRemainIncompleteWithoutPermissionGuidance() async throws {
        try await assertPausedGuardAndAncestorSizes(mode: 0o500)
    }

    func testReadableOfflineGuardWithoutManualPauseKeepsSizesIncomplete() async throws {
        try await assertPausedGuardAndAncestorSizes(mode: 0o500, manuallyPaused: false, volumeOnline: false)
    }

    func testReadablePendingGuardWithoutManualPauseKeepsSizesIncomplete() async throws {
        try await assertPausedGuardAndAncestorSizes(mode: 0o500, manuallyPaused: false)
    }

    private func assertPausedGuardAndAncestorSizes(mode: Int, manuallyPaused: Bool = true,
                                                  volumeOnline: Bool = true) async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Example.app", bundleID: "com.example.test", in: workspace.appsURL)
        let parent = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.test/Data/Documents")
        let source = parent.appendingPathComponent("Cache")
        try createDirectoryWithPayload(at: parent)
        try fileManager.createDirectory(at: source, withIntermediateDirectories: true)
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        let record = ContainerMountRecord(appName: "Example", bundleIdentifier: "com.example.test", dataDirType: DataDirType.containers.rawValue,
            mountPointPath: source.path, volumeUUID: "PAUSED", volumeName: "Paused", externalRootPath: workspace.externalRootURL.path)
        try store.upsert(record)
        try store.setManuallyUnmounted(manuallyPaused, record: record)
        // Prime the ancestor cache before the guard becomes unavailable.
        XCTAssertTrue(measureDirectorySize(at: parent).isComplete)
        try fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: source.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: source.path) }
        guard mode != 0 || !fileManager.isReadableFile(atPath: source.path) else { throw XCTSkip("当前进程可绕过测试目录的文件权限") }
        let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: store, isVolumeOnline: { _ in volumeOnline })
        let app = AppItem(name: "Example.app", path: appURL, status: "本地")
        let scan = await scanner.scanLibraryDirsWithDiagnostics(for: app)
        var item = try XCTUnwrap(scan.items.first { $0.path.standardizedFileURL == source.standardizedFileURL })
        XCTAssertEqual(item.autoMountPaused, manuallyPaused)
        XCTAssertEqual(item.status, volumeOnline ? DataDirStatus.pendingMount : DataDirStatus.volumeMissing)
        XCTAssertTrue(item.canRestore)
        XCTAssertFalse(scan.readIssues.contains(where: \.requiresAttention))
        let measured = measureDataDirectorySize(for: item, pausedMountDirectories: scan.pausedMountDirectories)
        XCTAssertFalse(measured.isComplete)
        XCTAssertFalse(measured.readIssues.isEmpty)
        XCTAssertTrue(measured.readIssues.allSatisfy(\.isExpectedMountPause))
        item.applySize(measured)
        XCTAssertEqual(item.size, "—")
        XCTAssertTrue(item.sizeIsIncomplete)
        let ancestor = measureDirectorySize(at: parent, pausedMountDirectories: scan.pausedMountDirectories)
        XCTAssertEqual(ancestor.bytes, 7)
        XCTAssertFalse(ancestor.isComplete)
        XCTAssertFalse(ancestor.readIssues.contains(where: \.requiresAttention))
        let addedPayload = parent.appendingPathComponent("added-payload")
        try Data("new".utf8).write(to: addedPayload)
        let remeasured = measureDirectorySize(at: parent, pausedMountDirectories: scan.pausedMountDirectories)
        XCTAssertEqual(remeasured.bytes, 10, "Incomplete ancestor totals must not be cached")
        XCTAssertFalse(remeasured.isComplete)
        let total = DataDirDisplaySizeSummary(items: [item], hasReadIssues: !measured.readIssues.isEmpty)
        XCTAssertTrue(total.isIncomplete)

        // A genuine unreadable sibling still produces the permission action.
        let denied = parent.deletingLastPathComponent().appendingPathComponent("Library/Caches")
        try createDirectoryWithPayload(at: denied)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: denied.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        let mixed = measureDirectorySize(at: parent.deletingLastPathComponent(), pausedMountDirectories: scan.pausedMountDirectories)
        XCTAssertTrue(mixed.readIssues.contains { $0.isExpectedMountPause })
        XCTAssertTrue(mixed.readIssues.contains { $0.requiresAttention && $0.isPermissionDenied })
        let mixedScan = await scanner.scanLibraryDirsWithDiagnostics(for: app)
        XCTAssertTrue(mixedScan.readIssues.contains { $0.requiresAttention && $0.isPermissionDenied })

        // Explicit resume removes pause classification; fresh data is measured.
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: source.path)
        try Data("resumed".utf8).write(to: source.appendingPathComponent("payload"))
        try store.setManuallyUnmounted(false, record: record)
        let resumed = await scanner.scanLibraryDirsWithDiagnostics(for: app)
        let resumedItem = try XCTUnwrap(resumed.items.first { $0.path.standardizedFileURL == source.standardizedFileURL })
        XCTAssertFalse(resumedItem.autoMountPaused)
        let refreshed = measureDataDirectorySize(for: resumedItem, useCache: true,
                                                pausedMountDirectories: resumed.pausedMountDirectories)
        XCTAssertTrue(refreshed.isComplete)
        XCTAssertEqual(refreshed.bytes, 7)
    }

    func testPauseClassificationRequiresExactUnmountedRealGuard() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let guardURL = workspace.homeURL.appendingPathComponent("Guard")
        try fileManager.createDirectory(at: guardURL, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: guardURL.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: guardURL.path) }
        let denied = POSIXError(.EACCES)
        let paused: Set<URL> = [guardURL.standardizedFileURL]
        XCTAssertTrue(DataDirReadIssue(url: guardURL, error: denied, pausedMountDirectories: paused,
                                       isMountPoint: { _ in false }).isExpectedMountPause)
        XCTAssertTrue(DataDirReadIssue(url: guardURL, error: denied).requiresAttention, "No trusted pause record")
        XCTAssertTrue(DataDirReadIssue(url: guardURL, error: denied, pausedMountDirectories: paused,
                                       isMountPoint: { _ in true }).requiresAttention, "Paused but still mounted")
        XCTAssertTrue(DataDirReadIssue(url: guardURL.deletingLastPathComponent(), error: denied,
                                       pausedMountDirectories: paused).requiresAttention, "Do not exempt ancestors")
        XCTAssertTrue(DataDirReadIssue(url: guardURL, error: POSIXError(.EIO),
                                       pausedMountDirectories: paused).requiresAttention, "Non-permission errors remain errors")
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: guardURL.path)
        XCTAssertTrue(DataDirReadIssue(url: guardURL, error: denied, pausedMountDirectories: paused).requiresAttention)
        try fileManager.removeItem(at: guardURL)
        let target = workspace.homeURL.appendingPathComponent("Target")
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: target.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path) }
        try fileManager.createSymbolicLink(at: guardURL, withDestinationURL: target)
        XCTAssertTrue(DataDirReadIssue(url: guardURL, error: denied, pausedMountDirectories: paused).requiresAttention,
                      "A replacement symlink must not inherit pause classification")
    }

    func testSplitAccountAggregatesPauseWithoutReplacingMountStatus() throws {
        let home = URL(fileURLWithPath: "/Synthetic/Home")
        let account = PartialWeChatMigrationPolicy(homeDirectory: home).accountsRoot.appendingPathComponent("wxid_fixture")
        let members = ["msg", "business"].map { name -> DataDirItem in
            var item = DataDirItem(name: name, path: account.appendingPathComponent(name), type: .containers,
                priority: .optional, description: "", status: DataDirStatus.mounted)
            item.hasMountTransferRecord = true
            item.autoMountPaused = name == "msg"
            return item
        }
        let grouped = WeChatAccountMigrationService.groupedItems(members, homeDirectory: home)
        let row = try XCTUnwrap(grouped.first { $0.path == account })
        XCTAssertEqual(row.status, DataDirStatus.mounted)
        XCTAssertTrue(row.autoMountPaused)
    }

    func testMountedDataRootDoesNotEnumerateBusinessChildren() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Example.app", bundleID: "com.example.test", in: workspace.appsURL)
        let data = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.test/Data")
        try createDirectoryWithPayload(at: data.appendingPathComponent("Documents/Business"))
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        try store.upsert(ContainerMountRecord(appName: "Example", bundleIdentifier: "com.example.test", dataDirType: DataDirType.containers.rawValue,
            mountPointPath: data.path, volumeUUID: "fixture", volumeName: "fixture", externalRootPath: workspace.externalRootURL.path))
        let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: store,
                                     isMountPoint: { $0.lastPathComponent == "Data" }, isVolumeOnline: { _ in true })
        let items = await scanner.scanLibraryDirs(for: AppItem(name: "Example.app", path: appURL, status: "本地"))
        let root = try XCTUnwrap(items.first { $0.path.standardizedFileURL == data.standardizedFileURL })
        XCTAssertTrue(root.canRestore)
        XCTAssertFalse(root.isMigratable)
        XCTAssertFalse(items.contains { $0.path.path.hasPrefix(data.path + "/") })
    }

    func testContradictoryLegacyMountHistoryRemainsVisibleWithDiagnostics() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let appURL = try createAppBundle(named: "Example.app", bundleID: "com.example.test", in: workspace.appsURL)
        let parent = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.test/Data")
        let child = parent.appendingPathComponent("Documents/deep/child")
        let records = [parent, child].map { path in
            ContainerMountRecord(appName: "Example", bundleIdentifier: "com.example.test", dataDirType: DataDirType.containers.rawValue,
                mountPointPath: path.path, volumeUUID: path.lastPathComponent, volumeName: "legacy", externalRootPath: workspace.externalRootURL.path)
        }
        let storeURL = workspace.rootURL.appendingPathComponent("records.plist")
        try PropertyListEncoder().encode(records).write(to: storeURL)
        let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: ContainerMountStore(fileURL: storeURL),
                                     isMountPoint: { _ in false }, isVolumeOnline: { _ in false })
        let result = await scanner.scanLibraryDirsWithDiagnostics(for: AppItem(name: "Example.app", path: appURL, status: "本地"))
        XCTAssertFalse(result.readIssues.isEmpty)
        for path in [parent, child] {
            let item = try XCTUnwrap(result.items.first { $0.path.standardizedFileURL == path.standardizedFileURL })
            XCTAssertFalse(item.isMigratable)
            XCTAssertTrue(item.canRestore)
        }
    }

    func testBatchAppDataSizingSplitsLocalAndMigratedUsesPersistentCacheAndRespectsOfflineMounts() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let alphaURL = try createAppBundle(named: "Alpha.app", bundleID: "com.example.alpha", in: workspace.appsURL)
        let betaURL = try createAppBundle(named: "Beta.app", bundleID: "com.example.beta", in: workspace.appsURL)
        let emptyURL = try createAppBundle(named: "Gamma.app", bundleID: "com.example.gamma", in: workspace.appsURL)

        let alpha = AppItem(name: "Alpha.app", path: alphaURL, status: AppStatus.local)
        let beta = AppItem(name: "Beta.app", path: betaURL, status: AppStatus.local)
        let gamma = AppItem(name: "Gamma.app", path: emptyURL, status: AppStatus.local)

        let alphaLocalContainer = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.alpha")
        let alphaLocalFile = alphaLocalContainer.appendingPathComponent("Data/local.bin")
        try fileManager.createDirectory(at: alphaLocalFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 120).write(to: alphaLocalFile)

        let alphaSupport = workspace.homeURL.appendingPathComponent("Library/Application Support/Alpha")
        let alphaExternalSupport = workspace.externalRootURL.appendingPathComponent("AppData/Alpha")
        try fileManager.createDirectory(at: alphaSupport.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: alphaExternalSupport, withIntermediateDirectories: true)
        try Data(repeating: 2, count: 340).write(to: alphaExternalSupport.appendingPathComponent("migrated.bin"))

        let storeURL = workspace.rootURL.appendingPathComponent("records.plist")
        let store = ContainerMountStore(fileURL: storeURL)
        let metadata = ["schemaVersion": 1, "managedBy": "com.shimoko.AppPorts",
                        "sourcePath": alphaSupport.standardizedFileURL.path,
                        "destinationPath": alphaExternalSupport.standardizedFileURL.path,
                        "dataDirType": DataDirType.applicationSupport.rawValue] as [String: Any]
        let markerData = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try markerData.write(to: alphaExternalSupport.appendingPathComponent(".appports-link-metadata.plist"))
        try fileManager.createSymbolicLink(at: alphaSupport, withDestinationURL: alphaExternalSupport)
        try store.upsertManagedLink(ManagedDataLinkRecord(
            operationID: UUID(),
            originalPath: alphaSupport.standardizedFileURL.path,
            destinationPath: alphaExternalSupport.standardizedFileURL.path,
            destinationIdentity: try DataPathIdentity.capture(alphaExternalSupport),
            appName: "Alpha",
            bundleIdentifier: "com.example.alpha",
            dataDirType: DataDirType.applicationSupport.rawValue
        ))

        let betaMountPoint = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.beta/Data/Media")
        try fileManager.createDirectory(at: betaMountPoint, withIntermediateDirectories: true)
        try store.upsert(ContainerMountRecord(
            appName: "Beta",
            bundleIdentifier: "com.example.beta",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: betaMountPoint.path,
            volumeUUID: "offline-fixture",
            volumeName: "Offline",
            externalRootPath: workspace.externalRootURL.path
        ))
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: betaMountPoint.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: betaMountPoint.path) }

        let cacheFile = workspace.rootURL.appendingPathComponent("app-data-sizes.json")
        let cacheStore = ToolDirectorySizeCacheStore(fileURL: cacheFile)
        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: store,
            isMountPoint: { _ in false },
            isVolumeOnline: { _ in false }
        )

        actor BatchCollector {
            var map: [String: AppDataRowSizeSummary] = [:]
            var callCount = 0
            func record(_ updates: [String: AppDataRowSizeSummary]) {
                callCount += 1
                for (k, v) in updates { map[k] = v }
            }
        }

        let cacheURL = workspace.homeURL.appendingPathComponent("Library/Caches/com.example.alpha")
        try fileManager.createDirectory(at: cacheURL, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 37).write(to: cacheURL.appendingPathComponent("cache.bin"))
        let apps = [alpha, beta, gamma]
        let plan = await scanner.buildAppDataBatchPlan(for: apps, externalRootURL: workspace.externalRootURL)
        let firstCollector = BatchCollector()
        await DataDirScanner.measureAppDataBatch(
            plan: plan,
            apps: apps,
            priorityAppIDs: [alpha.id],
            forceRefresh: false,
            cacheStore: cacheStore,
            isMountPoint: { _ in false }
        ) { updates in
            await firstCollector.record(updates)
        }
        let firstPass = await firstCollector.map

        let expectedMigratedBytes = measureDirectorySize(at: alphaExternalSupport, useCache: false).bytes
        let alphaFirst = try XCTUnwrap(firstPass[alpha.id])
        XCTAssertTrue(alphaFirst.hasMigratedItems)
        XCTAssertEqual(alphaFirst.localBytes, 157)
        XCTAssertEqual(alphaFirst.cacheBytes, 37)
        XCTAssertEqual(alphaFirst.migratedBytes, expectedMigratedBytes)
        XCTAssertFalse(alphaFirst.isCalculating)
        XCTAssertFalse(alphaFirst.isIncomplete)

        let betaFirst = try XCTUnwrap(firstPass[beta.id])
        XCTAssertTrue(betaFirst.hasMigratedItems)
        XCTAssertTrue(betaFirst.isIncomplete)
        XCTAssertFalse(betaFirst.isCalculating)

        let gammaFirst = try XCTUnwrap(firstPass[gamma.id])
        XCTAssertFalse(gammaFirst.hasMigratedItems)
        XCTAssertEqual(gammaFirst.totalBytes, 0)
        XCTAssertNil(gammaFirst.cacheBytes)
        XCTAssertFalse(gammaFirst.isCalculating)

        let savedSnapshot = cacheStore.load()
        XCTAssertNil(savedSnapshot.entries[betaMountPoint.standardizedFileURL.path], "Offline mount must not be cached")
        XCTAssertNotNil(savedSnapshot.entries[alphaLocalContainer.standardizedFileURL.path])

        // Mutate nested file inside alpha's container without changing container root inode, then clear in-memory cache.
        try Data(repeating: 9, count: 500).write(to: alphaLocalContainer.appendingPathComponent("Data/extra.bin"))
        clearSizeCache()

        let secondCollector = BatchCollector()
        await DataDirScanner.measureAppDataBatch(
            plan: plan,
            apps: apps,
            priorityAppIDs: [],
            forceRefresh: false,
            cacheStore: cacheStore,
            isMountPoint: { _ in false }
        ) { updates in
            await secondCollector.record(updates)
        }
        let secondPass = await secondCollector.map
        XCTAssertEqual(secondPass[alpha.id]?.cacheBytes, 37)
        XCTAssertEqual(secondPass[alpha.id]?.localBytes, 157, "Normal visit should reuse persistent cache")

        let refreshCollector = BatchCollector()
        await DataDirScanner.measureAppDataBatch(
            plan: plan,
            apps: apps,
            priorityAppIDs: [],
            forceRefresh: true,
            cacheStore: cacheStore,
            isMountPoint: { _ in false }
        ) { updates in
            await refreshCollector.record(updates)
        }
        let refreshedPass = await refreshCollector.map
        XCTAssertEqual(refreshedPass[alpha.id]?.cacheBytes, 37)
        XCTAssertEqual(refreshedPass[alpha.id]?.localBytes, 657, "Manual refresh must remeasure nested file changes")
    }

    func testCancelledBatchAppDataSizingDoesNotPublishOrSaveCache() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "Delta.app", bundleID: "com.example.delta", in: workspace.appsURL)
        let app = AppItem(name: "Delta.app", path: appURL, status: AppStatus.local)
        let container = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.delta")
        try createDirectoryWithPayload(at: container)

        let cacheFile = workspace.rootURL.appendingPathComponent("cancelled-sizes.json")
        let cacheStore = ToolDirectorySizeCacheStore(fileURL: cacheFile)
        let scanner = DataDirScanner(homeDir: workspace.homeURL, isMountPoint: { _ in false })
        let plan = await scanner.buildAppDataBatchPlan(for: [app], externalRootURL: nil)

        actor Counter {
            var count = 0
            func inc() { count += 1 }
        }
        let counter = Counter()
        let task = Task {
            await withTaskCancellationHandler {
                await DataDirScanner.measureAppDataBatch(
                    plan: plan,
                    apps: [app],
                    priorityAppIDs: [],
                    forceRefresh: false,
                    cacheStore: cacheStore,
                    isMountPoint: { _ in false }
                ) { _ in
                    await counter.inc()
                }
            } onCancel: {}
        }
        task.cancel()
        await task.value
        let publishedUpdates = await counter.count
        XCTAssertEqual(publishedUpdates, 0)
        XCTAssertFalse(fileManager.fileExists(atPath: cacheFile.path))
    }

    func testBatchSizingExcludesActiveTransferBackupFromCacheAndRemeasuresCleanly() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let wechatURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let wechat = AppItem(name: "WeChat.app", path: wechatURL, status: AppStatus.local)

        let container = workspace.homeURL.appendingPathComponent("Library/Containers/com.tencent.xinWeChat")
        let dataLocalFile = container.appendingPathComponent("Data/local.bin")
        try fileManager.createDirectory(at: dataLocalFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 120).write(to: dataLocalFile)

        let xwechatFiles = container.appendingPathComponent("Data/Documents/xwechat_files")
        let mountPoint = xwechatFiles.appendingPathComponent("wxid_fixture")
        let backup = xwechatFiles.appendingPathComponent(".wxid_fixture.backup")
        try fileManager.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: backup, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 1_000).write(to: backup.appendingPathComponent("retained.bin"))

        let storeURL = workspace.rootURL.appendingPathComponent("records.plist")
        let store = ContainerMountStore(fileURL: storeURL)
        let mountRecord = ContainerMountRecord(
            appName: "WeChat.app",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: mountPoint.path,
            volumeUUID: "MOUNTED-UUID",
            volumeName: "MountedWeChat",
            externalRootPath: workspace.externalRootURL.path
        )
        var transfer = DataTransferRecord(
            mode: .mount,
            direction: .migrate,
            appName: "WeChat.app",
            bundleIdentifier: "com.tencent.xinWeChat",
            dataDirType: DataDirType.containers.rawValue,
            originalPath: mountPoint.path,
            activePath: mountPoint.path,
            destinationPath: workspace.externalRootURL.appendingPathComponent("wxid_fixture").path,
            backupPath: backup.path,
            sourceIdentity: DataPathIdentity(device: 1, inode: 42),
            destinationIdentity: DataPathIdentity(device: 2, inode: 500, volumeUUID: "MOUNTED-UUID")
        )
        transfer.createdVolumeUUID = "MOUNTED-UUID"
        try store.beginTransfer(transfer)
        transfer.phase = .copying
        try store.updateTransfer(transfer)
        transfer.phase = .verified
        transfer.baseline = Data("baseline".utf8)
        try store.updateTransfer(transfer)
        transfer.phase = .switching
        try store.updateTransfer(transfer)
        try store.commitMigration(record: mountRecord, transfer: transfer)

        let cacheFile = workspace.rootURL.appendingPathComponent("wechat-cache.json")
        let cacheStore = ToolDirectorySizeCacheStore(fileURL: cacheFile)
        let isMountPointClosure: @Sendable (URL) -> Bool = {
            $0.standardizedFileURL == mountPoint.standardizedFileURL
        }
        let mountedScanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: store,
            isMountPoint: isMountPointClosure,
            isVolumeOnline: { _ in true }
        )

        actor BatchCollector {
            var map: [String: AppDataRowSizeSummary] = [:]
            func record(_ updates: [String: AppDataRowSizeSummary]) {
                for (k, v) in updates { map[k] = v }
            }
        }

        let planWhileActive = await mountedScanner.buildAppDataBatchPlan(for: [wechat], externalRootURL: workspace.externalRootURL)
        let containerTarget = try XCTUnwrap(planWhileActive.targetsByAppID[wechat.id]?.first {
            $0.item.path.standardizedFileURL == container.standardizedFileURL
        })
        XCTAssertFalse(planWhileActive.sizeCachePolicy.isCacheable(item: containerTarget.item))
        XCTAssertNil(planWhileActive.sizeCachePolicy.cacheIdentity(for: containerTarget.item))

        let firstCollector = BatchCollector()
        await DataDirScanner.measureAppDataBatch(
            plan: planWhileActive,
            apps: [wechat],
            priorityAppIDs: [wechat.id],
            forceRefresh: false,
            cacheStore: cacheStore,
            isMountPoint: isMountPointClosure
        ) { updates in
            await firstCollector.record(updates)
        }
        let firstMap = await firstCollector.map
        let firstSummary = try XCTUnwrap(firstMap[wechat.id])
        XCTAssertEqual(firstSummary.localBytes, 1_120)
        XCTAssertNil(
            cacheStore.load().entries[container.standardizedFileURL.path],
            "Container with pending transfer backup must not be persisted to cache"
        )

        try fileManager.removeItem(at: backup)
        try store.requestCleanup(operationID: transfer.operationID)
        try store.finishTransfer(operationID: transfer.operationID, deletionConfirmed: true)
        invalidateSizeCache(for: backup)
        invalidateSizeCache(for: container)

        let planAfterCleanup = await mountedScanner.buildAppDataBatchPlan(for: [wechat], externalRootURL: workspace.externalRootURL)
        let cleanedTarget = try XCTUnwrap(planAfterCleanup.targetsByAppID[wechat.id]?.first {
            $0.item.path.standardizedFileURL == container.standardizedFileURL
        })
        XCTAssertTrue(planAfterCleanup.sizeCachePolicy.isCacheable(item: cleanedTarget.item))

        let secondCollector = BatchCollector()
        await DataDirScanner.measureAppDataBatch(
            plan: planAfterCleanup,
            apps: [wechat],
            priorityAppIDs: [wechat.id],
            forceRefresh: false,
            cacheStore: cacheStore,
            isMountPoint: isMountPointClosure
        ) { updates in
            await secondCollector.record(updates)
        }
        let secondMap = await secondCollector.map
        let secondSummary = try XCTUnwrap(secondMap[wechat.id])
        XCTAssertEqual(secondSummary.localBytes, 120)

        let cachedEntry = try XCTUnwrap(cacheStore.load().entries[container.standardizedFileURL.path])
        XCTAssertEqual(cachedEntry.bytes, 120)
        XCTAssertTrue(cachedEntry.identity.contains("topo=M:\(mountPoint.standardizedFileURL.path):MOUNTED-UUID:1"))

        let unmountedScanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: store,
            isMountPoint: { _ in false },
            isVolumeOnline: { _ in true }
        )
        let planUnmounted = await unmountedScanner.buildAppDataBatchPlan(for: [wechat], externalRootURL: workspace.externalRootURL)
        let unmountedTarget = try XCTUnwrap(planUnmounted.targetsByAppID[wechat.id]?.first {
            $0.item.path.standardizedFileURL == container.standardizedFileURL
        })
        XCTAssertNotEqual(planUnmounted.sizeCachePolicy.cacheIdentity(for: unmountedTarget.item), cachedEntry.identity)
    }

    func testToolDirectorySizeCacheMergeDropsEntriesInvalidatedDuringScan() throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let parentURL = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.parent")
        let childURL = parentURL.appendingPathComponent("Data/Documents/backup")
        let unrelatedURL = workspace.homeURL.appendingPathComponent("Library/Containers/com.example.other")
        try fileManager.createDirectory(at: childURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: unrelatedURL, withIntermediateDirectories: true)

        let cacheStore = ToolDirectorySizeCacheStore(fileURL: workspace.rootURL.appendingPathComponent("merge-epoch.json"))
        let startedEpoch = storeEpochAfterInitialSetup(cacheStore)
        cacheStore.invalidate(for: childURL)

        let parentEntry = ToolDirectorySizeCacheStore.Entry(
            identity: "parent-id",
            sourcePath: parentURL.standardizedFileURL.path,
            targetPath: parentURL.resolvingSymlinksInPath().standardizedFileURL.path,
            bytes: 999,
            measuredAt: Date()
        )
        let unrelatedEntry = ToolDirectorySizeCacheStore.Entry(
            identity: "unrelated-id",
            sourcePath: unrelatedURL.standardizedFileURL.path,
            targetPath: unrelatedURL.resolvingSymlinksInPath().standardizedFileURL.path,
            bytes: 777,
            measuredAt: Date()
        )
        cacheStore.merge([parentEntry, unrelatedEntry], startedAtEpoch: startedEpoch)

        let loaded = cacheStore.load()
        XCTAssertNil(loaded.entries[parentURL.standardizedFileURL.path], "Parent invalidated via child must be dropped")
        XCTAssertEqual(loaded.entries[unrelatedURL.standardizedFileURL.path]?.bytes, 777)
    }

    private func storeEpochAfterInitialSetup(_ store: ToolDirectorySizeCacheStore) -> UInt64 {
        store.currentEpoch()
    }

    func testRuntimeMetadataSymlinksAreIgnoredWhileOfflineExternalSymlinksRemainVisible() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let chromeURL = try createAppBundle(named: "Google Chrome.app", bundleID: "com.google.Chrome", in: workspace.appsURL)
        let chrome = AppItem(name: "Google Chrome.app", path: chromeURL, status: AppStatus.local)
        let singletonURL = try createAppBundle(named: "Singleton.app", bundleID: "com.example.singleton", in: workspace.appsURL)
        let singletonApp = AppItem(name: "Singleton.app", path: singletonURL, status: AppStatus.local)

        let edgeSupport = workspace.homeURL.appendingPathComponent("Library/Application Support/Microsoft Edge")
        try fileManager.createDirectory(at: edgeSupport, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(
            atPath: edgeSupport.appendingPathComponent("RunningChromeVersion").path,
            withDestinationPath: "157.0.4341.60:1"
        )
        try fileManager.createSymbolicLink(
            atPath: edgeSupport.appendingPathComponent("SingletonLock").path,
            withDestinationPath: "Mac.local-1234"
        )

        let googleSupport = workspace.homeURL.appendingPathComponent("Library/Application Support/Google")
        try fileManager.createDirectory(at: googleSupport, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(
            atPath: googleSupport.appendingPathComponent("ChromeLock").path,
            withDestinationPath: "host-999"
        )
        try fileManager.createSymbolicLink(
            atPath: googleSupport.appendingPathComponent("Chrome").path,
            withDestinationPath: "/Volumes/OfflineDisk/AppData/Chrome"
        )
        let realCache = googleSupport.appendingPathComponent("RealChromeCache")
        try createDirectoryWithPayload(at: realCache)
        try fileManager.createSymbolicLink(
            atPath: googleSupport.appendingPathComponent("ChromeCache").path,
            withDestinationPath: "RealChromeCache"
        )

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        )

        let chromeItems = await scanner.scanLibraryDirs(for: chrome, externalRootURL: workspace.externalRootURL)
        let chromeNames = Set(chromeItems.map { $0.path.lastPathComponent })
        XCTAssertFalse(chromeNames.contains("RunningChromeVersion"))
        XCTAssertFalse(chromeNames.contains("SingletonLock"))
        XCTAssertFalse(chromeNames.contains("ChromeLock"))
        XCTAssertEqual(chromeItems.first(where: { $0.path.lastPathComponent == "Chrome" })?.status, DataDirStatus.existingSymlink)
        XCTAssertEqual(chromeItems.first(where: { $0.path.lastPathComponent == "ChromeCache" })?.status, DataDirStatus.existingSymlink)

        let singletonItems = await scanner.scanLibraryDirs(for: singletonApp, externalRootURL: workspace.externalRootURL)
        XCTAssertFalse(singletonItems.contains(where: { $0.path.lastPathComponent == "SingletonLock" }))

        let plan = await scanner.buildAppDataBatchPlan(for: [chrome, singletonApp], externalRootURL: workspace.externalRootURL)
        let batchChromeNames = Set((plan.targetsByAppID[chrome.id] ?? []).map { $0.item.path.lastPathComponent })
        XCTAssertFalse(batchChromeNames.contains("RunningChromeVersion"))
        XCTAssertFalse(batchChromeNames.contains("SingletonLock"))
        XCTAssertFalse(batchChromeNames.contains("ChromeLock"))
        XCTAssertTrue(batchChromeNames.contains("Chrome"))
        XCTAssertTrue(batchChromeNames.contains("ChromeCache"))
        let batchSingletonNames = Set((plan.targetsByAppID[singletonApp.id] ?? []).map { $0.item.path.lastPathComponent })
        XCTAssertFalse(batchSingletonNames.contains("SingletonLock"))
    }

    func testWeChatSandboxLibraryConvenienceSymlinksAreFilteredWhileRealExternalLinksRemainVisible() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let appURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let dataURL = workspace.homeURL.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data")
        let libraryURL = dataURL.appendingPathComponent("Library")
        let appSupportURL = libraryURL.appendingPathComponent("Application Support")
        let appScriptsURL = libraryURL.appendingPathComponent("Application Scripts")
        let imagesURL = libraryURL.appendingPathComponent("Images")
        let preferencesURL = libraryURL.appendingPathComponent("Preferences")
        for dir in [appSupportURL, appScriptsURL, imagesURL, preferencesURL] {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Top-level personal folder shortcut (kept as hidden non-actionable user directory link)
        let desktopTarget = workspace.homeURL.appendingPathComponent("Desktop")
        try createDirectoryWithPayload(at: desktopTarget)
        try fileManager.createSymbolicLink(
            atPath: dataURL.appendingPathComponent("Desktop").path,
            withDestinationPath: "../../../../Desktop"
        )

        // Existing macOS sandbox Library convenience links (relative symlinks matching real macOS layout)
        for name in ["Mail", "Keychains", "Dictionaries", "Sounds"] {
            let target = workspace.homeURL.appendingPathComponent("Library/\(name)")
            try createDirectoryWithPayload(at: target)
            try fileManager.createSymbolicLink(
                atPath: libraryURL.appendingPathComponent(name).path,
                withDestinationPath: "../../../../\(name)"
            )
        }
        // Dangling sandbox link (SyncServices does not exist on disk) and existing iCloud link
        let iCloudTarget = workspace.homeURL.appendingPathComponent("Library/Application Support/iCloud")
        try createDirectoryWithPayload(at: iCloudTarget)
        try fileManager.createSymbolicLink(
            atPath: appSupportURL.appendingPathComponent("iCloud").path,
            withDestinationPath: "../../../../../Application Support/iCloud"
        )
        try fileManager.createSymbolicLink(
            atPath: appSupportURL.appendingPathComponent("SyncServices").path,
            withDestinationPath: "../../../../../Application Support/SyncServices"
        )
        try fileManager.createSymbolicLink(
            atPath: appScriptsURL.appendingPathComponent("com.tencent.xinWeChat").path,
            withDestinationPath: "../../../../../Application Scripts/com.tencent.xinWeChat"
        )
        try fileManager.createSymbolicLink(
            atPath: imagesURL.appendingPathComponent("People").path,
            withDestinationPath: "../../../../../Images/People"
        )
        try fileManager.createSymbolicLink(
            atPath: preferencesURL.appendingPathComponent("com.apple.security.plist").path,
            withDestinationPath: "../../../../../Preferences/com.apple.security.plist"
        )

        // Genuine external migration symlink inside WeChat (even under a locked compatibility path) must stay visible
        let externalLegacy = workspace.externalRootURL.appendingPathComponent("WeChatLegacyAudio")
        try createDirectoryWithPayload(at: externalLegacy)
        let legacyLink = libraryURL.appendingPathComponent("LegacyMigrated")
        try fileManager.createSymbolicLink(at: legacyLink, withDestinationURL: externalLegacy)

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        )
        let items = await scanner.scanLibraryDirs(
            for: AppItem(name: "WeChat.app", path: appURL, status: "本地"),
            externalRootURL: workspace.externalRootURL
        )
        let discoveredPaths = Set(items.map { $0.path.standardizedFileURL.path })

        for omitted in [
            libraryURL.appendingPathComponent("Mail"),
            libraryURL.appendingPathComponent("Keychains"),
            libraryURL.appendingPathComponent("Dictionaries"),
            libraryURL.appendingPathComponent("Sounds"),
            appSupportURL.appendingPathComponent("iCloud"),
            appSupportURL.appendingPathComponent("SyncServices"),
            appScriptsURL.appendingPathComponent("com.tencent.xinWeChat"),
            imagesURL.appendingPathComponent("People"),
            preferencesURL.appendingPathComponent("com.apple.security.plist")
        ] {
            XCTAssertFalse(discoveredPaths.contains(omitted.standardizedFileURL.path), "Sandbox link must be filtered: \(omitted.path)")
        }

        let desktopRow = try XCTUnwrap(items.first { $0.path.standardizedFileURL == dataURL.appendingPathComponent("Desktop").standardizedFileURL })
        XCTAssertTrue(desktopRow.isUserDirectoryLink)
        XCTAssertFalse(desktopRow.matchesVisibility(showZeroByteDirectories: true, showNonMigratableDirectories: true))

        let legacyRow = try XCTUnwrap(items.first { $0.path.standardizedFileURL == legacyLink.standardizedFileURL })
        XCTAssertEqual(legacyRow.status, DataDirStatus.existingSymlink)
        XCTAssertFalse(legacyRow.isUserDirectoryLink)
        XCTAssertTrue(legacyRow.matchesVisibility(showZeroByteDirectories: false, showNonMigratableDirectories: false))
    }

    func testDotFolderRemainsLinkedAcrossLegacyAndCustomFolderRenamesAndFindsPendingRelinks() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let previousOverrides = UserDefaults.standard.object(forKey: "externalDirectoryNameOverrides")
        let previousHistory = UserDefaults.standard.object(forKey: "externalDirectoryNameHistory")
        defer {
            if let previousOverrides {
                UserDefaults.standard.set(previousOverrides, forKey: "externalDirectoryNameOverrides")
            } else {
                UserDefaults.standard.removeObject(forKey: "externalDirectoryNameOverrides")
            }
            if let previousHistory {
                UserDefaults.standard.set(previousHistory, forKey: "externalDirectoryNameHistory")
            } else {
                UserDefaults.standard.removeObject(forKey: "externalDirectoryNameHistory")
            }
        }

        ExternalDirectoryNaming.resetAll()
        ExternalDirectoryNaming.resetHistory()

        let mountStore = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        let mover = DataDirMover(homeDir: workspace.homeURL, store: mountStore)

        // 1. 先按旧的「工具目录」真实迁移 .gradle，再改名为 AppPorts_tools_custom：仍应显示「已链接」
        let localGradle = workspace.homeURL.appendingPathComponent(".gradle")
        try createDirectoryWithPayload(at: localGradle)
        let legacyToolsRoot = workspace.externalRootURL.appendingPathComponent("工具目录")
        try fileManager.createDirectory(at: legacyToolsRoot, withIntermediateDirectories: true)
        let gradleSeed = DataDirItem(
            name: "Gradle",
            path: localGradle,
            type: .dotFolder,
            priority: .recommended,
            description: "Gradle"
        )
        _ = try await mover.migrateAndComplete(item: gradleSeed, to: legacyToolsRoot, progressHandler: nil)
        let legacyGradleExternal = legacyToolsRoot.appendingPathComponent(".gradle")

        XCTAssertTrue(ExternalDirectoryNaming.setDirectoryName("AppPorts_tools_custom", for: .tools))

        // 2. 新建目录与旧目录并存时，两边缺少本地软链的目录都要被扫成「待接回」
        let newNpmExternal = workspace.externalRootURL.appendingPathComponent("AppPorts_tools_custom/.npm")
        let legacyAndroidExternal = workspace.externalRootURL.appendingPathComponent("工具目录/.android")
        try createDirectoryWithPayload(at: newNpmExternal)
        try createDirectoryWithPayload(at: legacyAndroidExternal)

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: mountStore
        )
        let items = await scanner.scanKnownDotFolders(externalRootURL: workspace.externalRootURL)
        let byFolderName = Dictionary(uniqueKeysWithValues: items.map { ($0.path.lastPathComponent, $0) })

        let gradleItem = try XCTUnwrap(byFolderName[".gradle"])
        XCTAssertEqual(gradleItem.status, DataDirStatus.linked)
        XCTAssertEqual(gradleItem.linkedDestination?.standardizedFileURL, legacyGradleExternal.standardizedFileURL)

        let npmItem = try XCTUnwrap(byFolderName[".npm"])
        XCTAssertEqual(npmItem.status, "待接回")
        XCTAssertEqual(npmItem.linkedDestination?.standardizedFileURL, newNpmExternal.standardizedFileURL)

        let androidItem = try XCTUnwrap(byFolderName[".android"])
        XCTAssertEqual(androidItem.status, "待接回")
        XCTAssertEqual(androidItem.linkedDestination?.standardizedFileURL, legacyAndroidExternal.standardizedFileURL)
    }

    func testToolUnderLinkedParentShowsTheRestrictionInDefaultList() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let relocated = workspace.rootURL.appendingPathComponent("RelocatedLocal")
        try createDirectoryWithPayload(at: relocated.appendingPathComponent("share/opencode/storage"))
        let parent = workspace.homeURL.appendingPathComponent(".local")
        try fileManager.createSymbolicLink(at: parent, withDestinationURL: relocated)
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: store)

        let items = await scanner.scanKnownDotFolders()
        let local = parent.appendingPathComponent("share/opencode/storage")
        var item = try XCTUnwrap(items.first { $0.id == local.standardizedFileURL.path })
        item.applySize(DirectorySizeResult(bytes: 512))
        XCTAssertEqual(item.displayedStatus, DataDirStatus.parentRestricted)
        XCTAssertFalse(item.isMigratable)
        XCTAssertTrue(item.matchesToolDirectoryVisibility(showZeroByteDirectories: false, showNonMigratableDirectories: false))
        XCTAssertEqual(item.nonMigratableReason, "上级目录 %@ 是符号链接，无法单独迁移此目录。".localizedFormat("~/.local"))
        XCTAssertEqual(DataDirSpaceSummary(items: [item], allItems: [item]).reclaimableBytes, 0)
        XCTAssertNil(item.linkedDestination)
    }

    func testToolScanDoesNotOfferRelinkThroughMissingChildOfLinkedParent() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let target = workspace.rootURL.appendingPathComponent("RelocatedCache")
        let parent = workspace.homeURL.appendingPathComponent(".cache")
        let local = parent.appendingPathComponent("huggingface")
        let external = workspace.externalRootURL.appendingPathComponent("工具目录/huggingface")
        try fileManager.createSymbolicLink(at: parent, withDestinationURL: target)
        try createDirectoryWithPayload(at: external)
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: store)

        for parentIsOnline in [false, true] {
            if parentIsOnline { try fileManager.createDirectory(at: target, withIntermediateDirectories: false) }
            let items = await scanner.scanKnownDotFolders(externalRootURL: workspace.externalRootURL)
            XCTAssertFalse(items.contains { $0.id == local.path })
        }

        try store.upsertManagedLink(ManagedDataLinkRecord(operationID: UUID(), originalPath: local.path,
            destinationPath: external.path, destinationIdentity: DataPathIdentity.capture(external),
            appName: "Fixture", bundleIdentifier: nil, dataDirType: DataDirType.dotFolder.rawValue))
        let indexedItems = await scanner.scanKnownDotFolders(externalRootURL: workspace.externalRootURL)
        let indexedItem = try XCTUnwrap(indexedItems.first { $0.id == local.path })
        XCTAssertEqual(indexedItem.status, DataDirStatus.parentRestricted)
        XCTAssertTrue(indexedItem.canRestore)
        XCTAssertEqual(indexedItem.linkedDestination?.path, external.path)
    }

    func testToolUnderMountedParentPreservesItsOwnManagedMountState() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let parent = workspace.homeURL.appendingPathComponent(".cache")
        let local = parent.appendingPathComponent("huggingface")
        try createDirectoryWithPayload(at: local)
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: store, isMountPoint: { $0.path == parent.path })
        let items = await scanner.scanKnownDotFolders()
        let blocked = try XCTUnwrap(items.first { $0.id == local.path })
        XCTAssertEqual(blocked.status, DataDirStatus.parentRestricted)
        XCTAssertEqual(blocked.nonMigratableReason, "上级目录 %@ 是卷挂载点，无法单独迁移此目录。".localizedFormat("~/.cache"))

        try store.upsert(ContainerMountRecord(appName: "Fixture", bundleIdentifier: nil, dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: local.path, volumeUUID: UUID().uuidString, volumeName: "Fixture", externalRootPath: workspace.externalRootURL.path))
        let managedScanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: store, isMountPoint: { $0.path == parent.path },
                                            isVolumeOnline: { _ in true })
        let managedItems = await managedScanner.scanKnownDotFolders()
        let managed = try XCTUnwrap(managedItems.first { $0.id == local.path })
        XCTAssertEqual(managed.status, DataDirStatus.pendingMount)
        XCTAssertTrue(managed.canRestore)
    }

    func testLocalBinWithSiblingRelativeSymlinkBlocksOnlySymlinkMigration() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localBin = workspace.homeURL.appendingPathComponent(".local/bin")
        let siblingBin = workspace.homeURL.appendingPathComponent(".local/share/tool/bin")
        try fileManager.createDirectory(at: localBin, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: siblingBin, withIntermediateDirectories: true)
        let targetBinary = siblingBin.appendingPathComponent("tool")
        try Data("bin".utf8).write(to: targetBinary)
        try fileManager.createSymbolicLink(
            atPath: localBin.appendingPathComponent("tool").path,
            withDestinationPath: "../share/tool/bin/tool"
        )

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        )
        let items = await scanner.scanKnownDotFolders()
        let binItem = try XCTUnwrap(items.first { $0.path.standardizedFileURL == localBin.standardizedFileURL })

        XCTAssertEqual(binItem.status, DataDirStatus.local)
        XCTAssertTrue(binItem.isMigratable)
        XCTAssertFalse(binItem.requiresMountMigration)
        XCTAssertNotNil(binItem.symlinkMigrationBlockedReason)
    }

    func testLocalBinWithNestedEscapingRelativeSymlinkBlocksOnlySymlinkMigration() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localBin = workspace.homeURL.appendingPathComponent(".local/bin")
        let nestedDir = localBin.appendingPathComponent("sub")
        let siblingBin = workspace.homeURL.appendingPathComponent(".local/share/tool/bin")
        try fileManager.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: siblingBin, withIntermediateDirectories: true)
        try Data("bin".utf8).write(to: siblingBin.appendingPathComponent("tool"))
        try fileManager.createSymbolicLink(
            atPath: nestedDir.appendingPathComponent("tool").path,
            withDestinationPath: "../../share/tool/bin/tool"
        )

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        )
        let items = await scanner.scanKnownDotFolders()
        let binItem = try XCTUnwrap(items.first { $0.path.standardizedFileURL == localBin.standardizedFileURL })

        XCTAssertEqual(binItem.status, DataDirStatus.local)
        XCTAssertTrue(binItem.isMigratable)
        XCTAssertFalse(binItem.requiresMountMigration)
        XCTAssertNotNil(binItem.symlinkMigrationBlockedReason)
    }

    func testLocalBinWithInternalAndAbsoluteSymlinksAllowsSymlinkMigration() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let localBin = workspace.homeURL.appendingPathComponent(".local/bin")
        let nestedDir = localBin.appendingPathComponent("sub")
        try fileManager.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let realTool = localBin.appendingPathComponent("real")
        try Data("bin".utf8).write(to: realTool)
        try fileManager.createSymbolicLink(
            atPath: localBin.appendingPathComponent("alias").path,
            withDestinationPath: "./real"
        )
        try fileManager.createSymbolicLink(
            atPath: nestedDir.appendingPathComponent("alias").path,
            withDestinationPath: "../real"
        )
        try fileManager.createSymbolicLink(
            atPath: localBin.appendingPathComponent("env-link").path,
            withDestinationPath: "/usr/bin/env"
        )

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        )
        let items = await scanner.scanKnownDotFolders()
        let binItem = try XCTUnwrap(items.first { $0.path.standardizedFileURL == localBin.standardizedFileURL })

        XCTAssertEqual(binItem.status, DataDirStatus.local)
        XCTAssertTrue(binItem.isMigratable)
        XCTAssertFalse(binItem.requiresMountMigration)
        XCTAssertNil(binItem.symlinkMigrationBlockedReason)
    }

    func testRelativeLinkChangesTargetErrorGuidesUserToMountMigration() throws {
        let relativeDesc = try XCTUnwrap(TreeCopyError.relativeLinkChangesTarget("/tmp/bin/tool").errorDescription)
        let genericDesc = try XCTUnwrap(TreeCopyError.unsafeLayout("/tmp/bin/tool").errorDescription)
        XCTAssertFalse(relativeDesc.isEmpty)
        XCTAssertNotEqual(relativeDesc, genericDesc)
        XCTAssertTrue(relativeDesc.localizedCaseInsensitiveContains("挂载迁移".localized))
    }

    func testKnownDotFoldersIncludeVerifiedAIToolDirectories() async throws {
        let expectedPaths = [
            ".gemini/antigravity",
            ".gemini/antigravity-ide",
            ".workbuddy",
            ".qoder",
            ".qoder-cn",
        ]
        let mountOnlyPaths: Set<String> = [".workbuddy"]
        let registered = Set(DataDirScanner.knownDotFolderRelativePaths)
        for path in expectedPaths {
            XCTAssertTrue(registered.contains(path), "内置清单缺少目录：\(path)")
        }

        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        for path in expectedPaths {
            try fileManager.createDirectory(
                at: workspace.homeURL.appendingPathComponent(path),
                withIntermediateDirectories: true
            )
        }

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
        )
        let items = await scanner.scanKnownDotFolders()
        let itemsByPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path.standardizedFileURL.path, $0) })

        for path in expectedPaths {
            let fullPath = workspace.homeURL.appendingPathComponent(path).standardizedFileURL.path
            let item = try XCTUnwrap(itemsByPath[fullPath], "扫描结果缺少：\(path)")
            XCTAssertEqual(item.status, DataDirStatus.local)
            XCTAssertTrue(item.isMigratable)
            XCTAssertFalse(item.requiresMountMigration)
            if mountOnlyPaths.contains(path) {
                XCTAssertNotNil(item.symlinkMigrationBlockedReason, "\(path) 应仅支持挂载迁移")
            } else {
                XCTAssertNil(item.symlinkMigrationBlockedReason, "\(path) 不应禁用符号链接迁移")
            }
        }
    }

    func testLegacyWorkBuddySubdirectoryCompatibilityBlocksParentNestingAndHidesWhenUnmigrated() async throws {
        // Case 1: Plain local .workbuddy/binaries & .workbuddy/plugins -> only .workbuddy appears (mount-only).
        do {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            try fileManager.createDirectory(at: workspace.homeURL.appendingPathComponent(".workbuddy/binaries"), withIntermediateDirectories: true)
            try fileManager.createDirectory(at: workspace.homeURL.appendingPathComponent(".workbuddy/plugins"), withIntermediateDirectories: true)
            let scanner = DataDirScanner(
                homeDir: workspace.homeURL,
                mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
            )
            let items = await scanner.scanKnownDotFolders()
            let paths = Set(items.map { $0.path.standardizedFileURL.path })
            let rootPath = workspace.homeURL.appendingPathComponent(".workbuddy").standardizedFileURL.path
            let binariesPath = workspace.homeURL.appendingPathComponent(".workbuddy/binaries").standardizedFileURL.path
            let pluginsPath = workspace.homeURL.appendingPathComponent(".workbuddy/plugins").standardizedFileURL.path
            XCTAssertTrue(paths.contains(rootPath))
            XCTAssertFalse(paths.contains(binariesPath))
            XCTAssertFalse(paths.contains(pluginsPath))
            let rootItem = try XCTUnwrap(items.first { $0.path.standardizedFileURL.path == rootPath })
            XCTAssertTrue(rootItem.isMigratable)
            XCTAssertNotNil(rootItem.symlinkMigrationBlockedReason)
        }

        // Case 2: .workbuddy/binaries symlinked to external slot -> legacy child visible, parent blocked.
        do {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            let binariesURL = workspace.homeURL.appendingPathComponent(".workbuddy/binaries")
            let externalBinaries = workspace.externalRootURL.appendingPathComponent("binaries")
            try fileManager.createDirectory(at: binariesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.createDirectory(at: externalBinaries, withIntermediateDirectories: true)
            try fileManager.createSymbolicLink(at: binariesURL, withDestinationURL: externalBinaries)
            let scanner = DataDirScanner(
                homeDir: workspace.homeURL,
                mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
            )
            let items = await scanner.scanKnownDotFolders()
            let rootItem = try XCTUnwrap(items.first { $0.path.standardizedFileURL == workspace.homeURL.appendingPathComponent(".workbuddy").standardizedFileURL })
            let legacyItem = try XCTUnwrap(items.first { $0.path.standardizedFileURL == binariesURL.standardizedFileURL })
            XCTAssertNotEqual(legacyItem.status, DataDirStatus.local)
            XCTAssertFalse(rootItem.isMigratable)
            XCTAssertNotNil(rootItem.nonMigratableReason)
            XCTAssertNil(rootItem.symlinkMigrationBlockedReason)
        }

        // Case 3: .workbuddy/plugins mounted via ContainerMountRecord -> legacy child visible, parent blocked.
        do {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            let pluginsURL = workspace.homeURL.appendingPathComponent(".workbuddy/plugins")
            try fileManager.createDirectory(at: pluginsURL, withIntermediateDirectories: true)
            let mountStore = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
            try mountStore.upsert(ContainerMountRecord(
                appName: "WorkBuddy 插件",
                bundleIdentifier: "com.tencent.workbuddy.mac",
                dataDirType: DataDirType.dotFolder.rawValue,
                mountPointPath: pluginsURL.path,
                volumeUUID: UUID().uuidString.uppercased(),
                volumeName: "AppPorts-WorkBuddy-plugins",
                externalRootPath: workspace.externalRootURL.path
            ))
            let scanner = DataDirScanner(
                homeDir: workspace.homeURL,
                mountStore: mountStore,
                isMountPoint: { $0.standardizedFileURL == pluginsURL.standardizedFileURL }
            )
            let items = await scanner.scanKnownDotFolders()
            let rootItem = try XCTUnwrap(items.first { $0.path.standardizedFileURL == workspace.homeURL.appendingPathComponent(".workbuddy").standardizedFileURL })
            let legacyItem = try XCTUnwrap(items.first { $0.path.standardizedFileURL == pluginsURL.standardizedFileURL })
            XCTAssertEqual(legacyItem.status, DataDirStatus.mounted)
            XCTAssertFalse(rootItem.isMigratable)
            XCTAssertNotNil(rootItem.nonMigratableReason)
        }

        // Case 4: .workbuddy itself mounted -> plain child dirs must NOT appear as parentRestricted.
        do {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            let rootURL = workspace.homeURL.appendingPathComponent(".workbuddy")
            let binariesURL = rootURL.appendingPathComponent("binaries")
            let pluginsURL = rootURL.appendingPathComponent("plugins")
            try fileManager.createDirectory(at: binariesURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: pluginsURL, withIntermediateDirectories: true)
            let mountStore = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
            try mountStore.upsert(ContainerMountRecord(
                appName: "WorkBuddy 数据",
                bundleIdentifier: "com.tencent.workbuddy.mac",
                dataDirType: DataDirType.dotFolder.rawValue,
                mountPointPath: rootURL.path,
                volumeUUID: UUID().uuidString.uppercased(),
                volumeName: "AppPorts-WorkBuddy",
                externalRootPath: workspace.externalRootURL.path
            ))
            let scanner = DataDirScanner(
                homeDir: workspace.homeURL,
                mountStore: mountStore,
                isMountPoint: { $0.standardizedFileURL == rootURL.standardizedFileURL }
            )
            let items = await scanner.scanKnownDotFolders()
            let paths = Set(items.map { $0.path.standardizedFileURL.path })
            XCTAssertTrue(paths.contains(rootURL.standardizedFileURL.path))
            XCTAssertFalse(paths.contains(binariesURL.standardizedFileURL.path))
            XCTAssertFalse(paths.contains(pluginsURL.standardizedFileURL.path))
        }

        // Case 5: .workbuddy absent locally but present in external tools dir -> never offers pendingRelink.
        do {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            let externalTools = workspace.externalRootURL.appendingPathComponent(ExternalDirectoryNaming.targetDirectoryName(for: .tools))
            try fileManager.createDirectory(at: externalTools.appendingPathComponent(".workbuddy"), withIntermediateDirectories: true)
            let scanner = DataDirScanner(
                homeDir: workspace.homeURL,
                mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
            )
            let items = await scanner.scanKnownDotFolders(externalRootURL: workspace.externalRootURL)
            let rootPath = workspace.homeURL.appendingPathComponent(".workbuddy").standardizedFileURL.path
            XCTAssertFalse(items.contains { $0.path.standardizedFileURL.path == rootPath })
        }
    }

    func testDeveloperToolSuggestionsMeasureCachesButKeepXcodeFilesReadOnly() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let store = ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
        let scanner = DataDirScanner(homeDir: workspace.homeURL, mountStore: store)
        let safety = DataOperationSafety(homeDirectory: workspace.homeURL, store: store)
        let caches = [".cache/ms-playwright", ".cache/mlx"]
        let restricted = ["Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/CoreSimulator"]
        for (index, path) in (caches + restricted).enumerated() {
            let folder = workspace.homeURL.appendingPathComponent(path)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 100 + index).write(to: folder.appendingPathComponent("sample"))
        }
        var items = await scanner.scanKnownDotFolders()
        for i in items.indices {
            let size = measureDataDirectorySize(for: items[i])
            items[i].applySize(size)
        }
        XCTAssertEqual(items.count, 4)
        for item in items {
            XCTAssertTrue(item.matchesToolDirectoryVisibility(showZeroByteDirectories: false, showNonMigratableDirectories: false))
            if restricted.contains(where: { item.path.path.hasSuffix($0) }) {
                XCTAssertFalse(item.isMigratable)
                XCTAssertFalse(item.canRestore)
                XCTAssertNotNil(item.nonMigratableReason)
                XCTAssertGreaterThan(item.sizeBytes, 101)
                XCTAssertThrowsError(try safety.requireToolDirectoryParent(at: item.path, sourceType: .dotFolder))
            } else {
                XCTAssertTrue(item.isMigratable)
                XCTAssertNoThrow(try safety.requireToolDirectoryParent(at: item.path, sourceType: .dotFolder))
            }
        }
        XCTAssertEqual(DataDirSpaceSummary(items: items, allItems: items).reclaimableBytes, 201)
    }

    func testUsageOnlyDeveloperToolsSkipExistingSymlinksAndExternalNames() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }
        let external = workspace.externalRootURL.appendingPathComponent(ExternalDirectoryNaming.targetDirectoryName(for: .tools))
        for name in ["iOS DeviceSupport", "CoreSimulator"] {
            try fileManager.createDirectory(at: external.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let developer = workspace.homeURL.appendingPathComponent("Library/Developer")
        try fileManager.createDirectory(at: developer, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: developer.appendingPathComponent("CoreSimulator"),
                                           withDestinationURL: external.appendingPathComponent("CoreSimulator"))
        let scanner = DataDirScanner(homeDir: workspace.homeURL,
                                     mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist")))
        let items = await scanner.scanKnownDotFolders(externalRootURL: workspace.externalRootURL)
        XCTAssertTrue(items.isEmpty)
    }

    func testPnpmStoreIsReadOnlyWithCleanupGuidanceAndPnpmCacheIsMigratable() async throws {
        let registered = Set(DataDirScanner.knownDotFolderRelativePaths)
        XCTAssertTrue(registered.contains("Library/pnpm/store"))
        XCTAssertTrue(registered.contains("Library/Caches/pnpm"))

        // Case 1: Both local directories exist -> store is read-only & excluded from reclaimable space; cache is migratable.
        do {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            let storeURL = workspace.homeURL.appendingPathComponent("Library/pnpm/store")
            let cacheURL = workspace.homeURL.appendingPathComponent("Library/Caches/pnpm")
            try fileManager.createDirectory(at: storeURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: cacheURL, withIntermediateDirectories: true)

            let scanner = DataDirScanner(
                homeDir: workspace.homeURL,
                mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("scanner-records.plist"))
            )
            let items = await scanner.scanKnownDotFolders()
            let itemsByPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path.standardizedFileURL.path, $0) })

            var storeItem = try XCTUnwrap(itemsByPath[storeURL.standardizedFileURL.path])
            XCTAssertEqual(storeItem.status, DataDirStatus.local)
            XCTAssertFalse(storeItem.isMigratable)
            XCTAssertTrue(storeItem.isMigrationUnsupported)
            XCTAssertTrue(storeItem.description.contains("pnpm store prune"))
            XCTAssertTrue(try XCTUnwrap(storeItem.nonMigratableReason).contains("pnpm store prune"))
            storeItem.sizeBytes = 10_000_000
            storeItem.size = "10 MB"

            var cacheItem = try XCTUnwrap(itemsByPath[cacheURL.standardizedFileURL.path])
            XCTAssertEqual(cacheItem.status, DataDirStatus.local)
            XCTAssertTrue(cacheItem.isMigratable)
            XCTAssertFalse(cacheItem.requiresMountMigration)
            XCTAssertNil(cacheItem.symlinkMigrationBlockedReason)
            cacheItem.sizeBytes = 2_000_000
            cacheItem.size = "2 MB"

            let summary = DataDirSpaceSummary(items: [storeItem, cacheItem], allItems: [storeItem, cacheItem])
            XCTAssertEqual(summary.reclaimableBytes, 2_000_000)
        }

        // Case 2: Restricted Library/pnpm/store absent locally but external tools dir has a folder named "store" -> never offers pendingRelink.
        do {
            let workspace = try makeWorkspace()
            defer { cleanupWorkspace(workspace.rootURL) }
            let externalTools = workspace.externalRootURL.appendingPathComponent(ExternalDirectoryNaming.targetDirectoryName(for: .tools))
            try fileManager.createDirectory(at: externalTools.appendingPathComponent("store"), withIntermediateDirectories: true)
            let scanner = DataDirScanner(
                homeDir: workspace.homeURL,
                mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("records.plist"))
            )
            let items = await scanner.scanKnownDotFolders(externalRootURL: workspace.externalRootURL)
            let storePath = workspace.homeURL.appendingPathComponent("Library/pnpm/store").standardizedFileURL.path
            XCTAssertFalse(items.contains { $0.path.standardizedFileURL.path == storePath })
        }
    }

    func testStrictAppDataMatchingRejectsCrossAppFalsePositivesAndKeepsVendorPaths() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let todeskURL = try createAppBundle(named: "ToDesk.app", bundleID: "com.youqu.todesk.mac", in: workspace.appsURL)
        let vscodeURL = try createAppBundle(named: "Visual Studio Code.app", bundleID: "com.microsoft.VSCode", in: workspace.appsURL)
        let wordURL = try createAppBundle(named: "Microsoft Word.app", bundleID: "com.microsoft.Word", in: workspace.appsURL)
        let obsURL = try createAppBundle(named: "OBS.app", bundleID: "com.obsproject.obs-studio", in: workspace.appsURL)
        let qqURL = try createAppBundle(named: "QQ.app", bundleID: "com.tencent.qq", in: workspace.appsURL)
        let sparkURL = try createAppBundle(named: "Spark.app", bundleID: "com.readdle.smartemail-Mac", in: workspace.appsURL)

        let todesk = AppItem(name: "ToDesk.app", path: todeskURL, status: AppStatus.local)
        let vscode = AppItem(name: "Visual Studio Code.app", path: vscodeURL, status: AppStatus.local)
        let word = AppItem(name: "Microsoft Word.app", path: wordURL, status: AppStatus.local)
        let obs = AppItem(name: "OBS.app", path: obsURL, status: AppStatus.local)
        let qq = AppItem(name: "QQ.app", path: qqURL, status: AppStatus.local)
        let spark = AppItem(name: "Spark.app", path: sparkURL, status: AppStatus.local)

        let library = workspace.homeURL.appendingPathComponent("Library")
        let todeskSupport = library.appendingPathComponent("Application Support/ToDesk")
        let todeskPrefs = library.appendingPathComponent("Preferences/com.youqu.todesk.mac")
        let todeskCaches = library.appendingPathComponent("Caches/com.youqu.todesk")
        let autodeskSupport = library.appendingPathComponent("Application Support/Autodesk")
        let autodeskMas = library.appendingPathComponent("Application Support/com.autodesk.mas")
        let todesktopSupport = library.appendingPathComponent("Application Support/com.todesktop.230313mzl4w4u92")

        let vscodeSupport = library.appendingPathComponent("Application Support/Code")
        let vscodeCache = library.appendingPathComponent("Caches/com.microsoft.VSCode")
        let vscodeShipIt = library.appendingPathComponent("Caches/com.microsoft.VSCode.ShipIt")
        let xcodeCache = library.appendingPathComponent("Caches/com.apple.dt.Xcode")
        let codeBuddy = library.appendingPathComponent("Application Support/CodeBuddy")
        let marsCode = library.appendingPathComponent("Application Support/MarsCode")
        let obsStudioSupport = library.appendingPathComponent("Application Support/OBS Studio")
        let discordCodeCache = library.appendingPathComponent("Application Support/Discord/Code Cache")

        let wordContainerPayload = library.appendingPathComponent("Containers/com.microsoft.Word/Data/Documents/Payload")
        let microsoftWordSupport = library.appendingPathComponent("Application Support/Microsoft/Word")
        let onePasswordSupport = library.appendingPathComponent("Application Support/1Password")
        let microsoftEdgeNested = library.appendingPathComponent("Application Support/Microsoft/Edge")
        let microsoftEdgeFlat = library.appendingPathComponent("Application Support/Microsoft Edge")

        let obsSupport = library.appendingPathComponent("Application Support/obs-studio")
        let obsidianSupport = library.appendingPathComponent("Application Support/obsidian")
        let qqSupport = library.appendingPathComponent("Application Support/QQ")
        let qqMusicSupport = library.appendingPathComponent("Application Support/QQMusic")
        let qqMusicCache = library.appendingPathComponent("Caches/com.tencent.QQMusicMac")
        let foreignSparkle = library.appendingPathComponent("Caches/com.other.app/Sparkle")
        let foreignOrgSparkle = library.appendingPathComponent("Caches/com.other.app/org.sparkle-project.Sparkle")

        for dir in [
            todeskSupport, todeskPrefs, todeskCaches, autodeskSupport, autodeskMas, todesktopSupport,
            vscodeSupport, vscodeCache, vscodeShipIt, xcodeCache, codeBuddy, marsCode, obsStudioSupport, discordCodeCache,
            wordContainerPayload, microsoftWordSupport, onePasswordSupport, microsoftEdgeNested, microsoftEdgeFlat,
            obsSupport, obsidianSupport, qqSupport, qqMusicSupport, qqMusicCache, foreignSparkle, foreignOrgSparkle
        ] {
            try createDirectoryWithPayload(at: dir)
        }

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("strict-records.plist")),
            isSandboxedApplication: { _ in false },
            applicationGroups: { _ in [] }
        )

        let apps = [todesk, vscode, word, obs, qq, spark]
        let plan = await scanner.buildAppDataBatchPlan(for: apps, externalRootURL: nil)

        func verify(
            _ app: AppItem,
            expectedIncluded: [URL],
            expectedExcluded: [URL],
            line: UInt = #line
        ) async {
            let detailPaths = Set(await scanner.scanLibraryDirs(for: app).map { $0.path.standardizedFileURL.path })
            let batchPaths = Set((plan.targetsByAppID[app.id] ?? []).map { $0.item.path.standardizedFileURL.path })

            for url in expectedIncluded {
                let path = url.standardizedFileURL.path
                XCTAssertTrue(detailPaths.contains(path), "\(app.name) detail scan missing \(path)", line: line)
                XCTAssertTrue(batchPaths.contains(path), "\(app.name) batch plan missing \(path)", line: line)
            }
            for url in expectedExcluded {
                let path = url.standardizedFileURL.path
                XCTAssertFalse(detailPaths.contains(path), "\(app.name) detail scan unexpectedly matched \(path)", line: line)
                XCTAssertFalse(batchPaths.contains(path), "\(app.name) batch plan unexpectedly matched \(path)", line: line)
            }
        }

        await verify(
            todesk,
            expectedIncluded: [todeskSupport, todeskPrefs, todeskCaches],
            expectedExcluded: [autodeskSupport, autodeskMas, todesktopSupport]
        )
        await verify(
            vscode,
            expectedIncluded: [vscodeSupport, vscodeCache, vscodeShipIt],
            expectedExcluded: [xcodeCache, codeBuddy, marsCode, obsStudioSupport, discordCodeCache]
        )
        let wordContainerRoot = library.appendingPathComponent("Containers/com.microsoft.Word")
        let wordDetailPaths = Set(await scanner.scanLibraryDirs(for: word).map { $0.path.standardizedFileURL.path })
        let wordBatchPaths = Set((plan.targetsByAppID[word.id] ?? []).map { $0.item.path.standardizedFileURL.path })
        XCTAssertTrue(wordDetailPaths.contains(wordContainerPayload.standardizedFileURL.path))
        XCTAssertTrue(wordBatchPaths.contains(wordContainerRoot.standardizedFileURL.path))
        for expected in [microsoftWordSupport] {
            XCTAssertTrue(wordDetailPaths.contains(expected.standardizedFileURL.path))
            XCTAssertTrue(wordBatchPaths.contains(expected.standardizedFileURL.path))
        }
        for excluded in [onePasswordSupport, microsoftEdgeNested, microsoftEdgeFlat] {
            XCTAssertFalse(wordDetailPaths.contains(excluded.standardizedFileURL.path))
            XCTAssertFalse(wordBatchPaths.contains(excluded.standardizedFileURL.path))
        }
        await verify(
            obs,
            expectedIncluded: [obsSupport],
            expectedExcluded: [obsidianSupport]
        )
        await verify(
            qq,
            expectedIncluded: [qqSupport],
            expectedExcluded: [qqMusicSupport, qqMusicCache]
        )
        await verify(
            spark,
            expectedIncluded: [],
            expectedExcluded: [foreignSparkle, foreignOrgSparkle]
        )
    }

    func testGroupContainerDiscoveryUsesEntitlementsAndExactBundleIdentity() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let wechatURL = try createAppBundle(named: "WeChat.app", bundleID: "com.tencent.xinWeChat", in: workspace.appsURL)
        let todeskURL = try createAppBundle(named: "ToDesk.app", bundleID: "com.youqu.todesk.mac", in: workspace.appsURL)
        let wordURL = try createAppBundle(named: "Microsoft Word.app", bundleID: "com.microsoft.Word", in: workspace.appsURL)

        let wechat = AppItem(name: "WeChat.app", path: wechatURL, status: AppStatus.local)
        let todesk = AppItem(name: "ToDesk.app", path: todeskURL, status: AppStatus.local)
        let word = AppItem(name: "Microsoft Word.app", path: wordURL, status: AppStatus.local)

        let groupBase = workspace.homeURL.appendingPathComponent("Library/Group Containers")
        let wechatTeamGroup = groupBase.appendingPathComponent("5A4RE8SF68.com.tencent.xinWeChat")
        let wechatAppleGroup = groupBase.appendingPathComponent("group.com.tencent.xinWeChat")
        let autodeskGroup = groupBase.appendingPathComponent("UBF8T346G9.com.autodesk.shared")
        let unrelatedToPrefixGroup = groupBase.appendingPathComponent("TO12345678.com.other.unrelated")
        let msSharedGroup = groupBase.appendingPathComponent("UBF8T346G9.ms")
        let msOtherGroup = groupBase.appendingPathComponent("UBF8T346G9.other")

        for dir in [wechatTeamGroup, wechatAppleGroup, autodeskGroup, unrelatedToPrefixGroup, msSharedGroup, msOtherGroup] {
            try createDirectoryWithPayload(at: dir)
        }

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("group-records.plist")),
            isSandboxedApplication: { _ in false },
            applicationGroups: { url in
                url.standardizedFileURL == wordURL.standardizedFileURL ? ["UBF8T346G9.ms"] : []
            }
        )

        let apps = [wechat, todesk, word]
        let plan = await scanner.buildAppDataBatchPlan(for: apps, externalRootURL: nil)

        let wechatDetailGroups = Set(await scanner.scanLibraryDirs(for: wechat).filter { $0.type == .groupContainers }.map { $0.path.standardizedFileURL.path })
        let wechatBatchGroups = Set((plan.targetsByAppID[wechat.id] ?? []).filter { $0.item.type == .groupContainers }.map { $0.item.path.standardizedFileURL.path })
        XCTAssertEqual(wechatDetailGroups, Set([wechatTeamGroup.standardizedFileURL.path, wechatAppleGroup.standardizedFileURL.path]))
        XCTAssertEqual(wechatBatchGroups, Set([wechatTeamGroup.standardizedFileURL.path, wechatAppleGroup.standardizedFileURL.path]))

        let todeskDetailGroups = await scanner.scanLibraryDirs(for: todesk).filter { $0.type == .groupContainers }
        let todeskBatchGroups = (plan.targetsByAppID[todesk.id] ?? []).filter { $0.item.type == .groupContainers }
        XCTAssertTrue(todeskDetailGroups.isEmpty)
        XCTAssertTrue(todeskBatchGroups.isEmpty)

        let wordDetailGroups = Set(await scanner.scanLibraryDirs(for: word).filter { $0.type == .groupContainers }.map { $0.path.standardizedFileURL.path })
        let wordBatchGroups = Set((plan.targetsByAppID[word.id] ?? []).filter { $0.item.type == .groupContainers }.map { $0.item.path.standardizedFileURL.path })
        XCTAssertEqual(wordDetailGroups, Set([msSharedGroup.standardizedFileURL.path]))
        XCTAssertEqual(wordBatchGroups, Set([msSharedGroup.standardizedFileURL.path]))
        XCTAssertFalse(wordDetailGroups.contains(msOtherGroup.standardizedFileURL.path))
    }

    func testStableChromeDoesNotClaimBetaCacheByBundleIdentifierPrefix() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let chromeURL = try createAppBundle(named: "Google Chrome.app", bundleID: "com.google.Chrome", in: workspace.appsURL)
        let betaURL = try createAppBundle(named: "Google Chrome Beta.app", bundleID: "com.google.Chrome.beta", in: workspace.appsURL)
        let chrome = AppItem(name: "Google Chrome.app", path: chromeURL, status: AppStatus.local)
        let beta = AppItem(name: "Google Chrome Beta.app", path: betaURL, status: AppStatus.local)

        let caches = workspace.homeURL.appendingPathComponent("Library/Caches")
        let stableCache = caches.appendingPathComponent("com.google.Chrome")
        let betaCache = caches.appendingPathComponent("com.google.Chrome.beta")
        let stableUpdater = caches.appendingPathComponent("com.google.Chrome.ShipIt")
        let betaNamedCache = caches.appendingPathComponent("Google Chrome Beta")
        let support = workspace.homeURL.appendingPathComponent("Library/Application Support")
        let stableProfile = support.appendingPathComponent("Google/Chrome")
        let stableProfileCache = support.appendingPathComponent("Google/ChromeCache")
        let betaProfile = support.appendingPathComponent("Google/Chrome Beta")
        let devProfile = support.appendingPathComponent("Google/Chrome Dev")
        let groupBase = workspace.homeURL.appendingPathComponent("Library/Group Containers")
        let stableGroup = groupBase.appendingPathComponent("EQHXZ8M8AV.group.com.google.Chrome")
        let betaGroup = groupBase.appendingPathComponent("EQHXZ8M8AV.group.com.google.Chrome.beta")
        for path in [
            stableCache, betaCache, stableUpdater, betaNamedCache,
            stableProfile, stableProfileCache, betaProfile, devProfile,
            stableGroup, betaGroup
        ] {
            try createDirectoryWithPayload(at: path)
        }

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")),
            isSandboxedApplication: { _ in false },
            applicationGroups: { _ in [] }
        )

        let expectedStable: Set<URL> = [
            stableCache.standardizedFileURL,
            stableUpdater.standardizedFileURL,
            stableProfile.standardizedFileURL,
            stableProfileCache.standardizedFileURL,
            stableGroup.standardizedFileURL
        ]
        let expectedBeta: Set<URL> = [
            betaCache.standardizedFileURL,
            betaNamedCache.standardizedFileURL,
            betaProfile.standardizedFileURL,
            betaGroup.standardizedFileURL
        ]

        let stableResult = await scanner.scanLibraryDirsWithDiagnostics(for: chrome)
        XCTAssertEqual(Set(stableResult.items.map { $0.path.standardizedFileURL }), expectedStable)
        let betaResult = await scanner.scanLibraryDirsWithDiagnostics(for: beta)
        XCTAssertEqual(Set(betaResult.items.map { $0.path.standardizedFileURL }), expectedBeta)

        let plan = await scanner.buildAppDataBatchPlan(for: [chrome, beta], externalRootURL: nil)
        XCTAssertEqual(
            Set((plan.targetsByAppID[chrome.id] ?? []).map { $0.item.path.standardizedFileURL }),
            expectedStable
        )
        XCTAssertEqual(
            Set((plan.targetsByAppID[beta.id] ?? []).map { $0.item.path.standardizedFileURL }),
            expectedBeta
        )

        let forgedBetaForStable = DataDirItem(
            name: "Chrome Beta",
            path: betaProfile,
            type: .applicationSupport,
            priority: .critical,
            description: "",
            isMigratable: true
        )
        XCTAssertThrowsError(try AppDataMigrationPreparation.refreshedItem(forgedBetaForStable, result: stableResult) { _ in
            DirectorySizeResult(bytes: 1024)
        })
        let forgedStableForBeta = DataDirItem(
            name: "Chrome",
            path: stableProfile,
            type: .applicationSupport,
            priority: .critical,
            description: "",
            isMigratable: true
        )
        XCTAssertThrowsError(try AppDataMigrationPreparation.refreshedItem(forgedStableForBeta, result: betaResult) { _ in
            DirectorySizeResult(bytes: 1024)
        })
    }

    func testLegacyManagedSymlinkUnderMatchedParentRetainsRestoreEntry() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let vscodeURL = try createAppBundle(
            named: "Visual Studio Code.app",
            bundleID: "com.microsoft.VSCode",
            in: workspace.appsURL
        )
        let vscode = AppItem(name: "Visual Studio Code.app", path: vscodeURL, status: AppStatus.local)

        let codeDir = workspace.homeURL.appendingPathComponent("Library/Application Support/Code")
        let localCodeCache = codeDir.appendingPathComponent("Code Cache")
        let externalCodeCache = workspace.externalRootURL.appendingPathComponent("Application Support/Code/Code Cache")
        try createDirectoryWithPayload(at: codeDir)
        try createDirectoryWithPayload(at: externalCodeCache)
        try writeManagedLinkMetadata(
            sourcePath: localCodeCache,
            destinationPath: externalCodeCache,
            dataDirType: DataDirType.applicationSupport.rawValue
        )
        try fileManager.createSymbolicLink(at: localCodeCache, withDestinationURL: externalCodeCache)

        // 无关父目录 CherryStudio 下的受管软链仍不得串入 VS Code
        let cherryDir = workspace.homeURL.appendingPathComponent("Library/Application Support/CherryStudio")
        let foreignCodeCache = cherryDir.appendingPathComponent("Code Cache")
        let externalForeignCache = workspace.externalRootURL.appendingPathComponent("Application Support/CherryStudio/Code Cache")
        try createDirectoryWithPayload(at: cherryDir)
        try createDirectoryWithPayload(at: externalForeignCache)
        try writeManagedLinkMetadata(
            sourcePath: foreignCodeCache,
            destinationPath: externalForeignCache,
            dataDirType: DataDirType.applicationSupport.rawValue
        )
        try fileManager.createSymbolicLink(at: foreignCodeCache, withDestinationURL: externalForeignCache)

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("mounts.plist")),
            isSandboxedApplication: { _ in false },
            applicationGroups: { _ in [] }
        )

        let detailItems = await scanner.scanLibraryDirs(for: vscode, externalRootURL: workspace.externalRootURL)
        let detailByPath = Dictionary(uniqueKeysWithValues: detailItems.map { ($0.path.standardizedFileURL, $0) })
        let detailChild = try XCTUnwrap(detailByPath[localCodeCache.standardizedFileURL], "已命中父目录下的旧受管软链应保留迁回入口")
        XCTAssertEqual(detailChild.status, DataDirStatus.linked)
        XCTAssertTrue(detailChild.canRestore)
        XCTAssertEqual(detailChild.linkedDestination?.standardizedFileURL, externalCodeCache.standardizedFileURL)
        XCTAssertNil(detailByPath[foreignCodeCache.standardizedFileURL], "无关应用父目录下的旧受管软链不得串入 VS Code")

        let plan = await scanner.buildAppDataBatchPlan(for: [vscode], externalRootURL: workspace.externalRootURL)
        let batchByPath = Dictionary(uniqueKeysWithValues: (plan.targetsByAppID[vscode.id] ?? []).map {
            ($0.item.path.standardizedFileURL, $0.item)
        })
        let batchChild = try XCTUnwrap(batchByPath[localCodeCache.standardizedFileURL], "左侧批量应保留旧受管软链")
        XCTAssertEqual(batchChild.status, DataDirStatus.linked)
        XCTAssertTrue(batchChild.canRestore)
        XCTAssertNil(batchByPath[foreignCodeCache.standardizedFileURL])
    }

    func testCrossCorroboratedShortProductExactMatchRequiresBothAppNameAndBundleID() async throws {
        let workspace = try makeWorkspace()
        defer { cleanupWorkspace(workspace.rootURL) }

        let jx3URL = try createAppBundle(named: "JX3_Client.app", bundleID: "com.seasun.jx3", in: workspace.appsURL)
        let jx3MacURL = try createAppBundle(named: "JX3_Client_Mac.app", bundleID: "com.seasun.jx3.client", in: workspace.appsURL)
        let jx3BetaURL = try createAppBundle(named: "JX3_Beta_Client.app", bundleID: "com.seasun.jx3.beta", in: workspace.appsURL)
        let sshClientURL = try createAppBundle(named: "SSH Client.app", bundleID: "com.vendor.sshclient", in: workspace.appsURL)
        let foreignShortURL = try createAppBundle(named: "OtherApp.app", bundleID: "com.vendor.jx3", in: workspace.appsURL)
        let twoCharURL = try createAppBundle(named: "My_App.app", bundleID: "com.vendor.my", in: workspace.appsURL)

        let jx3 = AppItem(name: "JX3_Client.app", path: jx3URL, status: AppStatus.local)
        let jx3Mac = AppItem(name: "JX3_Client_Mac.app", path: jx3MacURL, status: AppStatus.local)
        let jx3Beta = AppItem(name: "JX3_Beta_Client.app", path: jx3BetaURL, status: AppStatus.local)
        let sshClient = AppItem(name: "SSH Client.app", path: sshClientURL, status: AppStatus.local)
        let foreignShort = AppItem(name: "OtherApp.app", path: foreignShortURL, status: AppStatus.local)
        let twoChar = AppItem(name: "My_App.app", path: twoCharURL, status: AppStatus.local)

        let library = workspace.homeURL.appendingPathComponent("Library")
        let jx3Support = library.appendingPathComponent("Application Support/JX3")
        let jx3Cache = library.appendingPathComponent("Caches/com.seasun.jx3")
        let jx3TestSupport = library.appendingPathComponent("Application Support/JX3_Test")
        let jx3HelperSupport = library.appendingPathComponent("Application Support/JX3 Helper")
        let jx3BetaSupport = library.appendingPathComponent("Application Support/JX3Beta")
        let sshSupport = library.appendingPathComponent("Application Support/SSH")
        let mySupport = library.appendingPathComponent("Application Support/My")

        for dir in [
            jx3Support, jx3Cache, jx3TestSupport, jx3HelperSupport, jx3BetaSupport, sshSupport, mySupport
        ] {
            try createDirectoryWithPayload(at: dir)
        }

        let scanner = DataDirScanner(
            homeDir: workspace.homeURL,
            mountStore: ContainerMountStore(fileURL: workspace.rootURL.appendingPathComponent("corroborated-records.plist")),
            isSandboxedApplication: { _ in false },
            applicationGroups: { _ in [] }
        )

        let apps = [jx3, jx3Mac, jx3Beta, sshClient, foreignShort, twoChar]
        let plan = await scanner.buildAppDataBatchPlan(for: apps, externalRootURL: nil)

        func verify(
            _ app: AppItem,
            expectedIncluded: [URL],
            expectedExcluded: [URL],
            line: UInt = #line
        ) async {
            let detailPaths = Set(await scanner.scanLibraryDirs(for: app).map { $0.path.standardizedFileURL.path })
            let batchPaths = Set((plan.targetsByAppID[app.id] ?? []).map { $0.item.path.standardizedFileURL.path })

            for url in expectedIncluded {
                let path = url.standardizedFileURL.path
                XCTAssertTrue(detailPaths.contains(path), "\(app.name) detail scan missing \(path)", line: line)
                XCTAssertTrue(batchPaths.contains(path), "\(app.name) batch plan missing \(path)", line: line)
            }
            for url in expectedExcluded {
                let path = url.standardizedFileURL.path
                XCTAssertFalse(detailPaths.contains(path), "\(app.name) detail scan unexpectedly matched \(path)", line: line)
                XCTAssertFalse(batchPaths.contains(path), "\(app.name) batch plan unexpectedly matched \(path)", line: line)
            }
        }

        await verify(
            jx3,
            expectedIncluded: [jx3Support, jx3Cache],
            expectedExcluded: [jx3TestSupport, jx3HelperSupport, jx3BetaSupport, sshSupport, mySupport]
        )
        await verify(
            jx3Mac,
            expectedIncluded: [jx3Support, jx3Cache],
            expectedExcluded: [jx3TestSupport, jx3HelperSupport, jx3BetaSupport]
        )
        await verify(
            jx3Beta,
            expectedIncluded: [],
            expectedExcluded: [jx3Support, jx3Cache, jx3TestSupport, jx3BetaSupport]
        )
        await verify(
            sshClient,
            expectedIncluded: [],
            expectedExcluded: [sshSupport]
        )
        await verify(
            foreignShort,
            expectedIncluded: [],
            expectedExcluded: [jx3Support]
        )
        await verify(
            twoChar,
            expectedIncluded: [],
            expectedExcluded: [mySupport]
        )
    }

}
