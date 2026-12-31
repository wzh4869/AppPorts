import Darwin
import XCTest
@testable import AppPorts

final class PartialWeChatMigrationPolicyTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/fixture/home")
    private var account: URL { PartialWeChatMigrationPolicy(homeDirectory: home).accountsRoot.appendingPathComponent("wxid_account") }

    func testDisabledPolicyKeepsExistingWhitelist() {
        let policy = DataPathPolicy(homeDirectory: home, partialWeChatMigrationEnabled: false)
        XCTAssertTrue(policy.evaluate(account).canMigrate)
        XCTAssertFalse(policy.evaluate(account).mayDiscoverChildren)
        for name in ["msg", "business", "msg/file", "msg/video", "db_storage", "config", "resource"] {
            XCTAssertFalse(policy.evaluate(account.appendingPathComponent(name)).canMigrate, name)
        }
    }

    func testEnabledPolicyOnlyAllowsExactMediaMembers() {
        let policy = DataPathPolicy(homeDirectory: home, partialWeChatMigrationEnabled: true)
        for name in ["msg", "business", "msg/file", "msg/video"] {
            let decision = policy.evaluate(account.appendingPathComponent(name))
            XCTAssertTrue(decision.canMigrate, name)
            XCTAssertTrue(decision.partialSubdirectory, name)
            XCTAssertFalse(decision.mayDiscoverChildren, name)
        }
        for name in ["db_storage", "config", "resource", "all_users", "msg_other", "business/deeper",
                     "msg/deeper", "msg/attach", "msg/migrate", "msg/file/2026-11", "msg/video/2026-11"] {
            XCTAssertFalse(policy.evaluate(account.appendingPathComponent(name)).canMigrate, name)
        }
        XCTAssertTrue(policy.evaluate(account).mayDiscoverChildren)
        XCTAssertFalse(policy.evaluate(account).partialSubdirectory)
    }

    func testLegacyVideoRemainsRecoverableWhenMsgFileIsARegularFile() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let sqliteFile = fixture.account.appendingPathComponent("msg/file")
        let video = fixture.account.appendingPathComponent("msg/video")
        try Data("sqlite-payload".utf8).write(to: sqliteFile)
        try FileManager.default.createDirectory(at: video, withIntermediateDirectories: true)
        try fixture.store.upsert(fixture.record(at: video))
        let safety = DataOperationSafety(homeDirectory: fixture.home, store: fixture.store,
                                         partialWeChatMigrationEnabled: true)
        XCTAssertThrowsError(try safety.requirePolicy(at: sqliteFile))
        XCTAssertNoThrow(try safety.requirePolicy(at: video))
        let identifier = PartialWeChatMigrationPolicy.bundleIdentifier
        XCTAssertThrowsError(try safety.requireExistingMigrationPolicy(at: sqliteFile, bundleIdentifier: identifier))
        XCTAssertNoThrow(try safety.requireExistingMigrationPolicy(at: video, bundleIdentifier: identifier))

        let service = fixture.service(enabled: false)
        XCTAssertEqual(try service.state(of: fixture.account), .filesAndVideos)
        let warnings = try await service.restoreSplit(account: fixture.account)
        XCTAssertTrue(warnings.isEmpty)
        XCTAssertEqual(try service.state(of: fixture.account), .local)
        XCTAssertEqual(try Data(contentsOf: sqliteFile), Data("sqlite-payload".utf8))
    }

    func testLegacyFilesAndVideosStayGroupedAndBlockSwitchingUntilRestored() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let memberPaths = ["msg/file", "msg/video"].map { fixture.account.appendingPathComponent($0) }
        var legacyItems: [DataDirItem] = []
        for path in memberPaths {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            try fixture.store.upsert(fixture.record(at: path))
            var item = DataDirItem(name: path.lastPathComponent, path: path, type: .containers,
                                   priority: .critical, description: "", status: DataDirStatus.mounted)
            item.hasMountTransferRecord = true
            legacyItems.append(item)
        }
        let service = fixture.service()
        XCTAssertEqual(WeChatAccountMigrationService.Mode.allCases, [.whole, .split, .filesAndVideos])
        XCTAssertEqual(try service.state(of: fixture.account), .filesAndVideos)
        let row = try XCTUnwrap(WeChatAccountMigrationService.groupedItems(legacyItems,
            homeDirectory: fixture.home, splitMode: false).first)
        XCTAssertTrue(row.isWeChatFilesAndVideosSplit)
        XCTAssertFalse(row.isMigratable)
        XCTAssertTrue(row.canRestore)
        XCTAssertEqual(row.weChatSplitMembers.map(\.path), memberPaths)

        var localSibling = legacyItems[1]
        localSibling.hasMountTransferRecord = false
        localSibling.status = DataDirStatus.local
        let partialRow = try XCTUnwrap(WeChatAccountMigrationService.groupedItems([legacyItems[0], localSibling],
            homeDirectory: fixture.home, splitMode: true).first)
        XCTAssertEqual(partialRow.status, DataDirStatus.pendingCompletion)
        XCTAssertEqual(partialRow.weChatSplitMembers.map(\.path), memberPaths)
        XCTAssertFalse(partialRow.isMigratable)
        XCTAssertTrue(partialRow.canRestore)

        for mode in [WeChatAccountMigrationService.Mode.whole, .split] {
            do {
                _ = try await service.migrate(account: fixture.account, mode: mode,
                                              externalRoot: fixture.external, appName: "WeChat")
                XCTFail("Switching to \(mode) must require restoring first")
            } catch WeChatAccountMigrationService.Failure.restoreFirst {}
        }
        let warnings = try await fixture.service(enabled: false).restoreSplit(account: fixture.account)
        XCTAssertTrue(warnings.isEmpty)
        XCTAssertEqual(try service.state(of: fixture.account), .local)
        XCTAssertTrue(try fixture.store.recordsStrict().isEmpty)
        let migratedMembers = await fixture.driver.migratedMembers
        XCTAssertTrue(migratedMembers.isEmpty)
    }

    func testWeChatCompatibilityRejectionUsesDedicatedGuidanceInsteadOfSystemProtectionCopy() throws {
        let disallowed = account.appendingPathComponent("msg/attach")
        let safety = DataOperationSafety(homeDirectory: home, partialWeChatMigrationEnabled: false)
        XCTAssertThrowsError(try safety.requirePolicy(at: disallowed)) { error in
            guard case DataOperationSafety.Failure.protectedPath(_, let reason) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(reason, .weChatCompatibility)
            let text = error.localizedDescription
            let expectedPrefix = String(
                format: "为保证微信数据稳定，不支持直接迁移此目录：%@。请在“应用数据”页选择微信，对账号目录迁移或开启“微信账号拆分迁移”。".localized,
                disallowed.path
            )
            XCTAssertEqual(text, expectedPrefix)
        }

        let moverWeChatError = DataDirError.protectedPath(disallowed, .weChatCompatibility)
        let expectedMoverText = String(
            format: "为保证微信数据稳定，不支持直接迁移此目录：%@。请在“应用数据”页选择微信，对账号目录迁移或开启“微信账号拆分迁移”。".localized,
            disallowed.lastPathComponent
        )
        XCTAssertEqual(moverWeChatError.localizedDescription, expectedMoverText)

        let systemDir = home.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data")
        let moverSystemError = DataDirError.protectedPath(systemDir, .systemManagedStructure)
        let expectedSystemText = String(
            format: "该目录受 macOS 系统保护，无法迁移：%@。请改为迁移容器内的子目录。".localized,
            systemDir.lastPathComponent
        )
        XCTAssertEqual(moverSystemError.localizedDescription, expectedSystemText)
    }

    func testDisplayMemberLabelScopesMsgPrefixToXWeChatFiles() {
        XCTAssertEqual(
            PartialWeChatMigrationPolicy.displayMemberLabel(for: account.appendingPathComponent("msg/file")),
            "msg/file"
        )
        XCTAssertEqual(
            PartialWeChatMigrationPolicy.displayMemberLabel(for: account.appendingPathComponent("msg/video")),
            "msg/video"
        )
        XCTAssertEqual(
            PartialWeChatMigrationPolicy.displayMemberLabel(for: URL(fileURLWithPath: "/tmp/msg/file")),
            "file"
        )
    }

    func testSpecialSharedDirectoriesAreNotAccounts() {
        let policy = PartialWeChatMigrationPolicy(homeDirectory: home)
        for name in ["all_users", "config", "resource"] {
            let shared = policy.accountsRoot.appendingPathComponent(name)
            XCTAssertFalse(policy.isAccount(shared))
            XCTAssertFalse(policy.isAccount(shared.appendingPathComponent(".")))
            XCTAssertNil(policy.account(forMember: shared.appendingPathComponent("msg")))
        }
    }

    func testOtherContainersAndGroupContainersAreUnaffected() {
        let enabled = DataPathPolicy(homeDirectory: home, partialWeChatMigrationEnabled: true)
        let disabled = DataPathPolicy(homeDirectory: home, partialWeChatMigrationEnabled: false)
        for relative in ["Library/Containers/com.other.app/Data/Documents/xwechat_files/account/msg",
                         "Library/Group Containers/com.tencent.xinWeChat/Data/Documents/account/business",
                         "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat"] {
            let url = home.appendingPathComponent(relative)
            XCTAssertEqual(enabled.evaluate(url), disabled.evaluate(url))
        }
        let matching = PartialWeChatMigrationPolicy(homeDirectory: home)
        XCTAssertFalse(matching.isAccount(URL(fileURLWithPath: account.path + "-other/deeper")))
        XCTAssertNil(matching.account(forMember: URL(fileURLWithPath: account.path.replacingOccurrences(of: "/fixture/home/", with: "/fixture/home-other/") + "/msg")))
    }

    func testAliasCannotExposeDatabaseAsMedia() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let account = PartialWeChatMigrationPolicy(homeDirectory: root).accountsRoot.appendingPathComponent("wxid_test")
        let database = account.appendingPathComponent("db_storage")
        try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
        let media = account.appendingPathComponent("msg")
        try FileManager.default.createSymbolicLink(at: media, withDestinationURL: database)
        XCTAssertFalse(DataPathPolicy(homeDirectory: root, partialWeChatMigrationEnabled: true).evaluate(media).canMigrate)
    }

    func testAppListIdentityIgnoresUUIDSizeAndRunningUpdates() {
        var first = AppItem(name: "WeChat.app", path: account, status: "本地")
        var next = AppItem(name: "WeChat.app", path: account, status: "本地")
        first.version = "4.1"
        next.version = "4.1"
        next.size = "20 GB"
        next.sizeBytes = 20_000_000_000
        next.isRunning = true
        XCTAssertEqual(first.id, next.id)
    }

    func testUnchangedStoreDoesNotWriteOrNotifyAgain() throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let record = fixture.record(at: fixture.account)
        try fixture.store.upsert(record)
        let noChange = expectation(description: "No event for an unchanged record")
        noChange.isInverted = true
        let observer = NotificationCenter.default.addObserver(forName: .appPortsRecordsDidChange,
            object: fixture.store, queue: nil) { _ in noChange.fulfill() }
        defer { NotificationCenter.default.removeObserver(observer) }
        try fixture.store.upsert(record)
        try fixture.store.setRemountIntervention(volumeUUID: record.volumeUUID, reason: nil)
        wait(for: [noChange], timeout: 0.1)
    }

    func testWholeAndSplitModesRejectOverlapsBeforeDiskCommands() async throws {
        for whole in [true, false] {
            let fixture = try Fixture(); defer { fixture.cleanup() }
            try fixture.store.upsert(fixture.record(at: whole ? fixture.account : fixture.account.appendingPathComponent("msg")))
            let service = fixture.service()
            XCTAssertEqual(try service.state(of: fixture.account), whole ? .whole : .split)
            do {
                _ = try await service.migrate(account: fixture.account, mode: whole ? .split : .whole,
                    externalRoot: fixture.external, appName: "WeChat")
                XCTFail("Mode switch must require restoration")
            } catch WeChatAccountMigrationService.Failure.restoreFirst {}
            XCTAssertTrue(fixture.runner.calls.isEmpty)
        }
    }

    func testSplitCoordinatesBothFakeMountsAndRestoresWhenDisabled() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let service = fixture.service()
        let database = fixture.account.appendingPathComponent("db_storage/payload")
        let before = try DataPathIdentity.capture(database)
        let warnings = try await service.migrate(account: fixture.account, mode: .split,
            externalRoot: fixture.external, appName: "WeChat")
        XCTAssertTrue(warnings.isEmpty, warnings.joined(separator: "\n"))
        XCTAssertEqual(try fixture.store.recordsStrict().count, 2)
        XCTAssertEqual(try service.state(of: fixture.account), .split)
        XCTAssertEqual(try DataPathIdentity.capture(database), before)
        XCTAssertEqual(try Data(contentsOf: database), Data("database".utf8))
        let restored = try await fixture.service(enabled: false).restoreSplit(account: fixture.account)
        XCTAssertTrue(restored.isEmpty, restored.joined(separator: "\n"))
        XCTAssertTrue(try fixture.store.recordsStrict().isEmpty)
        XCTAssertEqual(try service.state(of: fixture.account), .local)
        for member in ["msg", "business"] {
            XCTAssertEqual(try String(contentsOf: fixture.account.appendingPathComponent(member + "/payload"), encoding: .utf8), member)
        }
    }

    func testInterruptedSplitResumesOnlyTheRemainingMember() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        await fixture.driver.failNextMigration(of: "business")
        do {
            _ = try await fixture.service().migrate(account: fixture.account, mode: .split,
                externalRoot: fixture.external, appName: "WeChat")
            XCTFail("Expected the second member to fail")
        } catch DataOperationSafety.Failure.inspection {}
        XCTAssertEqual(try fixture.store.recordsStrict().count, 1)
        XCTAssertEqual(try fixture.service().state(of: fixture.account), .split)
        _ = try await fixture.service().migrate(account: fixture.account, mode: .split,
            externalRoot: URL(fileURLWithPath: fixture.external.path, isDirectory: true), appName: "WeChat")
        XCTAssertEqual(try fixture.store.recordsStrict().count, 2)
        let members = await fixture.driver.migratedMembers
        XCTAssertEqual(members, ["msg", "business"], "The completed member must not be copied again")
    }

    func testModeSwitchIsAllowedOnlyAfterCompleteRestoration() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let service = fixture.service()
        _ = try await service.migrate(account: fixture.account, mode: .split,
            externalRoot: fixture.external, appName: "WeChat")
        do {
            _ = try await service.migrate(account: fixture.account, mode: .whole,
                externalRoot: fixture.external, appName: "WeChat")
            XCTFail("Split migration must first be restored")
        } catch WeChatAccountMigrationService.Failure.restoreFirst {}
        _ = try await service.restoreSplit(account: fixture.account)
        _ = try await service.migrate(account: fixture.account, mode: .whole,
            externalRoot: fixture.external, appName: "WeChat")
        XCTAssertEqual(try service.state(of: fixture.account), .whole)
        do {
            _ = try await service.migrate(account: fixture.account, mode: .split,
                externalRoot: fixture.external, appName: "WeChat")
            XCTFail("Whole-account migration must first be restored")
        } catch WeChatAccountMigrationService.Failure.restoreFirst {}
    }

    func testDisabledSplitFailsBeforeCallingDriver() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        do {
            _ = try await fixture.service(enabled: false).migrate(account: fixture.account, mode: .split,
                externalRoot: fixture.external, appName: "WeChat")
            XCTFail("The feature defaults to disabled")
        } catch WeChatAccountMigrationService.Failure.disabled {}
        XCTAssertTrue(try fixture.store.recordsStrict().isEmpty)
    }

    func testGroupedMediaSizeExcludesLocalDatabase() throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let account = DataDirItem(name: "Account", path: fixture.account, type: .containers,
                                  priority: .critical, description: "")
        let members = PartialWeChatMigrationPolicy(homeDirectory: fixture.home).members(of: fixture.account).map { url in
            var item = DataDirItem(name: url.lastPathComponent, path: url, type: .containers,
                                   priority: .critical, description: "")
            item.status = DataDirStatus.mounted
            return item
        }
        let rows = WeChatAccountMigrationService.groupedItems([account] + members, homeDirectory: fixture.home)
        let row = try XCTUnwrap(rows.first)
        let measured = measureDataDirectorySize(for: row)
        XCTAssertTrue(measured.isComplete)
        XCTAssertEqual(measured.bytes, Int64("msg".utf8.count + "business".utf8.count))
        XCTAssertNil(row.sizeMeasurementURL, "The account root must not count local databases as external data")
    }

    func testRestoredMemberWithPendingCleanupRetainsItsRecoveryAction() throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        for path in ["msg", "msg/file"] {
            var member = DataDirItem(name: path, path: fixture.account.appendingPathComponent(path), type: .containers,
                                     priority: .critical, description: "")
            member.hasMountTransferRecord = true
            member.recoveryOperationID = UUID()
            member.status = DataDirStatus.local
            member.hasCompletedRestore = true
            let rows = WeChatAccountMigrationService.groupedItems([member], homeDirectory: fixture.home)
            let row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row.status, DataDirStatus.restored)
            XCTAssertEqual(row.weChatSplitMembers.first?.recoveryOperationID, member.recoveryOperationID)

            let siblingPath = path == "msg" ? "business" : "msg/video"
            var sibling = DataDirItem(name: siblingPath, path: fixture.account.appendingPathComponent(siblingPath),
                                      type: .containers, priority: .critical, description: "")
            sibling.status = DataDirStatus.mounted
            let mixed = WeChatAccountMigrationService.groupedItems([member, sibling], homeDirectory: fixture.home)
            XCTAssertEqual(mixed.first?.status, DataDirStatus.pendingCompletion)
        }
    }

    func testRestoredSplitAllowsRemigrationWhenSplitModeEnabled() throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        for path in ["msg/file", "msg/video"] {
            try FileManager.default.createDirectory(at: fixture.account.appendingPathComponent(path),
                                                    withIntermediateDirectories: true)
        }
        for paths in [["msg", "business"], ["msg/file", "msg/video"]] {
            let members: [DataDirItem] = paths.map { relative in
                var member = DataDirItem(name: relative, path: fixture.account.appendingPathComponent(relative),
                                         type: .containers, priority: .critical, description: "")
                member.hasMountTransferRecord = true
                member.recoveryOperationID = UUID()
                member.status = DataDirStatus.local
                member.hasCompletedRestore = true
                member.isMigratable = true
                return member
            }
            let enabledRow = try XCTUnwrap(WeChatAccountMigrationService.groupedItems(
                members, homeDirectory: fixture.home, splitMode: true).first)
            XCTAssertEqual(enabledRow.status, DataDirStatus.restored)
            XCTAssertTrue(enabledRow.isMigratable, "Restored \(paths) should remain migratable when splitMode is enabled")

            let disabledRow = try XCTUnwrap(WeChatAccountMigrationService.groupedItems(
                members, homeDirectory: fixture.home, splitMode: false).first)
            XCTAssertEqual(disabledRow.status, DataDirStatus.restored)
            XCTAssertFalse(disabledRow.isMigratable)
        }
    }

    func testFilesAndVideosSizingIgnoresUnreadableUnrelatedSibling() throws {
        guard geteuid() != 0 else { throw XCTSkip("Requires an unprivileged process") }
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let fileDir = fixture.account.appendingPathComponent("msg/file")
        let videoDir = fixture.account.appendingPathComponent("msg/video")
        let attachDir = fixture.account.appendingPathComponent("msg/attach")
        for dir in [fileDir, videoDir, attachDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("file-bytes".utf8).write(to: fileDir.appendingPathComponent("a.bin"))
        try Data("video-bytes".utf8).write(to: videoDir.appendingPathComponent("b.mp4"))
        try Data("attach-bytes".utf8).write(to: attachDir.appendingPathComponent("c.dat"))
        defer { _ = chmod(attachDir.path, 0o700) }
        XCTAssertEqual(chmod(attachDir.path, 0), 0)

        let sizing = try fixture.service().measure(fixture.account)
        XCTAssertFalse(sizing.total.isComplete)
        XCTAssertFalse(sizing.isComplete)
        XCTAssertTrue(sizing.filesAndVideos.isComplete)
        XCTAssertEqual(sizing.filesAndVideosCount, 2)
        XCTAssertTrue(sizing.isFilesAndVideosComplete)
        XCTAssertEqual(sizing.filesAndVideos.bytes, Int64("file-bytes".utf8.count + "video-bytes".utf8.count))
    }

    func testMissingMemberFailsBeforeMovingEitherDirectory() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try FileManager.default.removeItem(at: fixture.account.appendingPathComponent("business"))
        do {
            _ = try await fixture.service().migrate(account: fixture.account, mode: .split,
                externalRoot: fixture.external, appName: "WeChat")
            XCTFail("Both members must pass preflight")
        } catch {}
        XCTAssertTrue(fixture.runner.calls.isEmpty)
        XCTAssertEqual(try String(contentsOf: fixture.account.appendingPathComponent("msg/payload"), encoding: .utf8), "msg")
    }

    func testWeChatSplitServiceWiresRedLineValidatorAndStrategyOverride() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let msgFile = f.account.appendingPathComponent("msg/file")
        try FileManager.default.createDirectory(at: msgFile, withIntermediateDirectories: true)

        let service = WeChatAccountMigrationService(
            homeDirectory: f.home,
            store: f.store,
            enabled: true,
            strategy: .encryptedStandaloneSparseBundle
        )
        let migrator = try XCTUnwrap(service.migrator as? ContainerVolumeMigrator)
        let strategy = await migrator.backingStrategyOverride
        XCTAssertEqual(strategy, .encryptedStandaloneSparseBundle)
        let rawValidator = await migrator.redLineValidator
        let validator = try XCTUnwrap(rawValidator)
        XCTAssertNoThrow(try validator.validateMountPoint(f.account.appendingPathComponent("msg"), imageURL: nil, existingManagedPaths: []))
        XCTAssertNoThrow(try validator.validateMountPoint(msgFile, imageURL: nil, existingManagedPaths: []))

        let wired = BackingEngineWiring.migrator(
            strategy: .standaloneSparseBundle,
            partialWeChatMigrationEnabled: true,
            weChatContainerIdentifier: PartialWeChatMigrationPolicy.bundleIdentifier
        )
        let wiredStrategy = await wired.backingStrategyOverride
        XCTAssertEqual(wiredStrategy, .standaloneSparseBundle)
        let rawWiredValidator = await wired.redLineValidator
        let wiredValidator = try XCTUnwrap(rawWiredValidator)
        XCTAssertNoThrow(try wiredValidator.validateMountPoint(
            PartialWeChatMigrationPolicy().accountsRoot.appendingPathComponent("wxid_wired/msg"),
            imageURL: nil,
            existingManagedPaths: []
        ))
    }

    private final class Fixture {
        let root: URL
        let home: URL
        let account: URL
        let external: URL
        let store: ContainerMountStore
        let runner = FakeDiskCommandRunner()
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("WeChatSplitTests-" + UUID().uuidString).resolvingSymlinksInPath()
            home = root.appendingPathComponent("Home")
            account = PartialWeChatMigrationPolicy(homeDirectory: home).accountsRoot.appendingPathComponent("wxid_test")
            external = root.appendingPathComponent("External")
            store = ContainerMountStore(fileURL: root.appendingPathComponent("records.plist"))
            for member in ["msg", "business", "db_storage"] {
                let folder = account.appendingPathComponent(member)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data((member == "db_storage" ? "database" : member).utf8).write(to: folder.appendingPathComponent("payload"))
            }
            try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
            runner.hideContentsOnUnmount()
        }
        func record(at source: URL) -> ContainerMountRecord {
            ContainerMountRecord(appName: "WeChat", bundleIdentifier: PartialWeChatMigrationPolicy.bundleIdentifier,
                dataDirType: DataDirType.containers.rawValue, mountPointPath: source.path,
                volumeUUID: UUID().uuidString, volumeName: "Synthetic", externalRootPath: external.path)
        }
        lazy var driver = FakeAccountMountDriver(store: store, runner: runner)
        func service(enabled: Bool = true) -> WeChatAccountMigrationService {
            WeChatAccountMigrationService(homeDirectory: home, store: store, migrator: driver, enabled: enabled)
        }
        func cleanup() {
            // Only this synthetic fixture's directories are ever touched.
            let urls = [root] + runner.stashedVolumeContents
            for url in urls {
                _ = chmod(url.path, 0o700)
                if let iterator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
                    for case let child as URL in iterator { _ = chmod(child.path, 0o700) }
                }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
    /// Models the mount-driver contract only. Real copy/verification/cleanup is
    /// covered separately by ContainerVolumeMigratorTests.completedMountRoundTrips.
    private actor FakeAccountMountDriver: WeChatAccountMountDriving {
        let store: ContainerMountStore
        let runner: FakeDiskCommandRunner
        var migratedMembers: [String] = []
        private var failedMember: String?
        func failNextMigration(of member: String) { failedMember = member }
        init(store: ContainerMountStore, runner: FakeDiskCommandRunner) { self.store = store; self.runner = runner }
        func migrateAndComplete(item: DataDirItem, externalRootURL: URL, appName: String,
                                bundleIdentifier: String?, progressHandler: FileCopier.ProgressHandler?) async throws -> ContainerVolumeMigrator.MigrationResult {
            if failedMember == item.path.lastPathComponent {
                failedMember = nil
                throw DataOperationSafety.Failure.inspection(item.path.path)
            }
            migratedMembers.append(item.path.lastPathComponent)
            let record = ContainerMountRecord(appName: appName, bundleIdentifier: bundleIdentifier,
                dataDirType: item.type.rawValue, mountPointPath: item.path.path, volumeUUID: UUID().uuidString,
                volumeName: "Synthetic", externalRootPath: externalRootURL.path)
            try store.upsert(record)
            runner.markVolumeMounted(record.volumeUUID, at: item.path.path)
            return .init(record: record, cleanupWarning: nil, operationID: UUID())
        }
        func restoreAndComplete(record: ContainerMountRecord, estimatedTotalBytes: Int64,
                                progressHandler: FileCopier.ProgressHandler?) async throws -> ContainerVolumeMigrator.CleanupWarning? {
            try store.remove(mountPointPath: record.mountPointPath)
            return nil
        }
        func mount(record: ContainerMountRecord) async throws { runner.markVolumeMounted(record.volumeUUID, at: record.mountPointPath) }
        func cancelPreparation(operationID: UUID, preserveUnclaimedMaterials: Bool) async throws {
            XCTFail("Unexpected cancellation in a completed fixture")
        }
        func resumeVerifiedTransfer(operationID: UUID, progressHandler: FileCopier.ProgressHandler?) async throws -> String? {
            XCTFail("Unexpected transfer recovery in a completed fixture")
            return nil
        }
    }

}
