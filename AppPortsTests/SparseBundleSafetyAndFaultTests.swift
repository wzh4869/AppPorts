import Foundation
import LocalAuthentication
import Security
import Testing
@testable import AppPorts

@Suite("Sparse bundle safety and fault handling")
struct SparseBundleSafetyAndFaultTests {
    private static let diskUUID = "EBDC9D56-CE50-4DB8-9013-A41D182DBC11"
    private static let imageVolumeUUID = "9C35A76E-DB4B-47D6-BC7A-27C2FA6A057C"

    // MARK: 红线

    @Test("Business subdirectories inside sandbox containers stay eligible")
    func businessSubdirectoriesAreEligible() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let validator = BackingMountRedLines(homeDirectory: home)
        for relative in [
            "Library/Containers/com.example.app/Data/Documents/Notes",
            "Library/Containers/com.example.app/Data/Library/Application Support/State",
            "Library/Containers/com.example.app/Data/Library/Caches/com.example.app",
            "Library/Group Containers/TEAM.com.example.app/Data/Cache",
            "Documents/Project Files",
        ] {
            try validator.validateMountPoint(home.appendingPathComponent(relative), imageURL: nil, existingManagedPaths: [])
        }
    }

    @Test("Container roots, group container roots and the Data directory are rejected exactly")
    func lockedRootsAreRejected() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let validator = BackingMountRedLines(homeDirectory: home)
        for relative in [
            "Library/Containers",
            "Library/Group Containers",
            "Library/Application Support",
            "Library/Preferences",
            "Library/Caches",
            "Library/Logs",
            "Library/Containers/com.example.app",
            "Library/Containers/com.example.app/Data",
            "Library/Group Containers/TEAM.com.example.app",
        ] {
            #expect(throws: BackingVolumeError.self, "expected a red line for \(relative)") {
                try validator.validateMountPoint(home.appendingPathComponent(relative), imageURL: nil, existingManagedPaths: [])
            }
        }
        #expect(throws: BackingVolumeError.self) {
            try validator.validateMountPoint(home, imageURL: nil, existingManagedPaths: [])
        }
    }

    @Test("Home itself, system roots, app bundles and non-file URLs are rejected")
    func unsafeLocationsAreRejected() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let validator = BackingMountRedLines(homeDirectory: home)
        let bundle = home.appendingPathComponent("Documents/Example.app/Contents/Resources")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        for url in [
            home,
            URL(fileURLWithPath: "/"),
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Library"),
            URL(fileURLWithPath: "/System"),
            URL(fileURLWithPath: "/usr"),
            URL(fileURLWithPath: "/etc"),
            URL(fileURLWithPath: "/var"),
            URL(fileURLWithPath: "/tmp"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            URL(fileURLWithPath: "/Library/Caches"),
            URL(fileURLWithPath: "/private/var/folders"),
            URL(fileURLWithPath: "/usr/local"),
            bundle,
            URL(string: "https://example.com/Library/Containers/com.example.app/Data/Documents")!,
        ] {
            #expect(throws: BackingVolumeError.self, "expected a red line for \(url.path)") {
                try validator.validateMountPoint(url, imageURL: nil, existingManagedPaths: [])
            }
        }
    }

    @Test("A mount point may not overlap a managed path in either direction")
    func managedPathOverlap() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let validator = BackingMountRedLines(homeDirectory: home)
        let managed = home.appendingPathComponent("Documents/Managed").path
        for relative in ["Documents/Managed", "Documents/Managed/Child", "Documents", "Documents/Managed/../Managed"] {
            #expect(throws: BackingVolumeError.self, "expected an overlap for \(relative)") {
                try validator.validateMountPoint(home.appendingPathComponent(relative), imageURL: nil, existingManagedPaths: [managed])
            }
        }
        try validator.validateMountPoint(home.appendingPathComponent("Documents/Sibling"), imageURL: nil, existingManagedPaths: [managed])
        try validator.validateMountPoint(
            home.appendingPathComponent("Documents/Sibling"),
            imageURL: URL(fileURLWithPath: "/Volumes/USB/AppPorts/Sibling.sparsebundle"),
            existingManagedPaths: [managed]
        )
    }

    @Test("An image may not sit inside the mount point it backs")
    func imageOverlapsMountPoint() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let validator = BackingMountRedLines(homeDirectory: home)
        #expect(throws: BackingVolumeError.self) {
            try validator.validateMountPoint(
                URL(fileURLWithPath: "/Volumes/USB/AppPorts/Data"),
                imageURL: URL(fileURLWithPath: "/Volumes/USB/AppPorts/Data/Image.sparsebundle"),
                existingManagedPaths: []
            )
        }
    }

    @Test("Images stay outside the home folder and the managed data they back")
    func imageLocations() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let validator = BackingMountRedLines(homeDirectory: home)
        let managed = home.appendingPathComponent("Documents/Managed").path
        for image in [
            home.appendingPathComponent("Documents/Image.sparsebundle"),
            home.appendingPathComponent("Documents/Managed/Image.sparsebundle"),
            URL(fileURLWithPath: "/Applications/Image.sparsebundle"),
            URL(fileURLWithPath: "/Library/Image.sparsebundle"),
            URL(string: "relative/Image.sparsebundle")!,
        ] {
            #expect(throws: BackingVolumeError.self, "expected an image red line for \(image.path)") {
                try validator.validateMountPoint(home.appendingPathComponent("Documents/Sibling"), imageURL: image, existingManagedPaths: [managed])
            }
        }
        try validator.validateMountPoint(
            home.appendingPathComponent("Documents/Sibling"),
            imageURL: URL(fileURLWithPath: "/Volumes/USB/AppPorts/Sibling.sparsebundle"),
            existingManagedPaths: [managed]
        )
    }

    @Test("A symbolic link back into the home folder does not hide an image location")
    func symlinkedImageLocation() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("track-g-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let link = outside.appendingPathComponent("USB")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home)
        let validator = BackingMountRedLines(homeDirectory: home)
        #expect(throws: BackingVolumeError.self) {
            try validator.validateMountPoint(
                home.appendingPathComponent("Documents/Sibling"),
                imageURL: link.appendingPathComponent("Image.sparsebundle"),
                existingManagedPaths: []
            )
        }
    }

    // MARK: 加密密码

    @Test("Passphrases round-trip in memory under an uppercased volume account")
    func passphraseRoundTrip() throws {
        let service = SparseBundleEncryptionService(serviceName: "track-g-tests", inMemory: true)
        let uuid = "9c35a76e-db4b-47d6-bc7a-27c2fa6a057c"
        #expect(try service.passphrase(forVolumeUUID: uuid, interactive: true) == nil)
        try service.savePassphrase("correct horse battery staple", forVolumeUUID: uuid, saveToKeychain: true)
        #expect(try service.passphrase(forVolumeUUID: uuid, interactive: true) == "correct horse battery staple")
        #expect(try service.passphrase(forVolumeUUID: uuid.uppercased(), interactive: false) == "correct horse battery staple")
        #expect(try service.passphrase(forVolumeUUID: "OTHER-VOLUME", interactive: true) == nil)
        service.removePassphrase(forVolumeUUID: uuid)
        #expect(try service.passphrase(forVolumeUUID: uuid, interactive: true) == nil)
    }

    @Test("Weak passphrases are refused before they reach the keychain")
    func weakPassphrasesAreRefused() throws {
        let service = SparseBundleEncryptionService(serviceName: "track-g-tests", inMemory: true)
        for weak in ["", "line\nbreak", "carriage\rreturn", "nul\0byte"] {
            #expect(throws: APFSVolumeEncryption.Failure.self) {
                try service.savePassphrase(weak, forVolumeUUID: "VOLUME", saveToKeychain: true)
            }
        }
        #expect(try service.passphrase(forVolumeUUID: "VOLUME", interactive: true) == nil)
    }

    @Test("Generated passphrases are long, typeable Base32 and never repeat")
    func generatedPassphrases() throws {
        let first = try SparseBundleEncryptionService.generatePassphrase()
        let second = try SparseBundleEncryptionService.generatePassphrase()
        #expect(first.count == 39)
        #expect(second.count == 39)
        #expect(first != second)
        #expect(first.allSatisfy { $0.isASCII && (($0.isLetter && $0.isUppercase) || ("2"..."7").contains(String($0))) })
        #expect(throws: SparseBundleEncryptionService.Failure.self) {
            try SparseBundleEncryptionService.generatePassphrase(byteCount: 0)
        }
        try APFSVolumeEncryption.validate(first)
    }

    @Test("Legacy keychain save deletes and re-adds duplicates to refresh binary ACL without updating stale ACLs")
    func legacyKeychainSaveRefreshesACLOnDuplicate() throws {
        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var events: [String] = []
            var deleteHadNonInteractiveContext = false
            var addAttempts = 0
        }
        let recorder = Recorder()
        let operations = LegacyKeychainAccess.Operations(
            add: { _ in
                recorder.lock.withLock {
                    recorder.addAttempts += 1
                    recorder.events.append("add#\(recorder.addAttempts)")
                    return recorder.addAttempts == 1 ? errSecDuplicateItem : errSecSuccess
                }
            },
            delete: { query in
                recorder.lock.withLock {
                    recorder.events.append("delete")
                    if let ctx = query[kSecUseAuthenticationContext as String] as? LAContext {
                        recorder.deleteHadNonInteractiveContext = ctx.interactionNotAllowed
                    }
                    return errSecSuccess
                }
            },
            update: { _, _ in
                recorder.lock.withLock { recorder.events.append("update") }
                return errSecSuccess
            }
        )

        try APFSVolumeEncryption.save(
            APFSVolumeEncryption.Credentials(passphrase: "fresh-secret", saveToKeychain: true),
            for: "11111111-2222-3333-4444-555555555555",
            operations: operations
        )
        #expect(recorder.events == ["add#1", "delete", "add#2"])
        #expect(recorder.deleteHadNonInteractiveContext)
        APFSVolumeEncryption.forgetTransientPassphrase(for: "11111111-2222-3333-4444-555555555555")
    }

    @Test("Legacy keychain save falls back to update only when non-interactive delete cannot remove the duplicate")
    func legacyKeychainSaveFallsBackToUpdateWhenDeleteFails() throws {
        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var events: [String] = []
        }
        let recorder = Recorder()
        let operations = LegacyKeychainAccess.Operations(
            add: { _ in
                recorder.lock.withLock { recorder.events.append("add") }
                return errSecDuplicateItem
            },
            delete: { _ in
                recorder.lock.withLock { recorder.events.append("delete") }
                return errSecInteractionNotAllowed
            },
            update: { _, _ in
                recorder.lock.withLock { recorder.events.append("update") }
                return errSecSuccess
            }
        )
        let service = SparseBundleEncryptionService(
            serviceName: "track-g-tests-fallback",
            inMemory: false,
            keychainOperations: operations
        )
        try service.savePassphrase("fallback-secret", forVolumeUUID: "66666666-7777-8888-9999-AAAAAAAAAAAA", saveToKeychain: true)
        #expect(recorder.events == ["add", "delete", "update"])
    }

    @Test("LegacyKeychainAccess suppresses macOS SecKeychain user interaction during the scoped call and restores prior state")
    func legacyKeychainAccessSuppressesAndRestoresUserInteraction() {
        let before = LegacyKeychainAccess.currentUserInteractionAllowed()
        #expect(before != nil)
        var inside: Bool?
        LegacyKeychainAccess.withUserInteractionSuppressed {
            inside = LegacyKeychainAccess.currentUserInteractionAllowed()
        }
        let after = LegacyKeychainAccess.currentUserInteractionAllowed()
        #expect(inside == false)
        #expect(after == before)
    }

    @Test("Batch APFS unlock unlocks matching locked and unlocked volumes, skips mismatched siblings, and throws when none match")
    func batchAPFSUnlockMatchesSiblingsAndThrowsWhenNoneMatch() async throws {
        let lockedA = "AAAA-1111"
        let unlockedB = "BBBB-2222"
        let wrongPassC = "CCCC-3333"
        let offlineD = "DDDD-4444"
        var unlockedCalls: [String] = []
        var verifiedCalls: [String] = []
        var savedUUIDs: [String] = []

        let infos: [String: DiskUtility.VolumeInfo] = [
            lockedA: .init(deviceIdentifier: "disk5s1", volumeUUID: lockedA, volumeName: "A",
                           filesystemType: "apfs", apfsContainerReference: "disk5", mountPoint: nil,
                           isEncrypted: true, isLocked: true),
            unlockedB: .init(deviceIdentifier: "disk5s2", volumeUUID: unlockedB, volumeName: "B",
                             filesystemType: "apfs", apfsContainerReference: "disk5", mountPoint: nil,
                             isEncrypted: true, isLocked: false),
            wrongPassC: .init(deviceIdentifier: "disk5s3", volumeUUID: wrongPassC, volumeName: "C",
                              filesystemType: "apfs", apfsContainerReference: "disk5", mountPoint: nil,
                              isEncrypted: true, isLocked: true)
        ]

        let creds = APFSVolumeEncryption.Credentials(passphrase: "shared-secret", saveToKeychain: true)
        let matched = try await APFSVolumeEncryption.unlockMatchingVolumes(
            volumeUUIDs: [lockedA, lockedA.lowercased(), unlockedB, wrongPassC, offlineD],
            credentials: creds,
            fetchInfo: { infos[$0.uppercased()] },
            unlock: { uuid, _ in
                if uuid.uppercased() == wrongPassC { throw APFSVolumeEncryption.Failure.commandFailed }
                unlockedCalls.append(uuid.uppercased())
            },
            verify: { uuid, _ in
                verifiedCalls.append(uuid.uppercased())
            },
            save: { _, uuid in
                savedUUIDs.append(uuid.uppercased())
            }
        )
        #expect(matched.map { $0.uppercased() } == [lockedA, unlockedB])
        #expect(unlockedCalls == [lockedA])
        #expect(verifiedCalls == [unlockedB])
        #expect(savedUUIDs == [lockedA, unlockedB])

        await #expect(throws: APFSVolumeEncryption.Failure.self) {
            _ = try await APFSVolumeEncryption.unlockMatchingVolumes(
                volumeUUIDs: [wrongPassC, offlineD],
                credentials: creds,
                fetchInfo: { infos[$0.uppercased()] },
                unlock: { _, _ in throw APFSVolumeEncryption.Failure.commandFailed },
                verify: { _, _ in throw APFSVolumeEncryption.Failure.commandFailed },
                save: { _, _ in }
            )
        }
    }

    // MARK: 恢复建议

    @Test("Every engine failure maps to localized guidance without developer text")
    func engineFailureAdvice() {
        let cases: [(Error, String, String, Bool, Bool)] = [
            (BackingVolumeError.passphraseRequired(volumeUUID: "VOLUME"), "需要加密密码",
             "这个数据镜像受密码保护。密码通常保存在本机钥匙串；换过 Mac 或删除了钥匙串条目后，需要重新输入原来的密码。", false, true),
            (BackingVolumeError.foreignMountDetected(volumeUUID: "VOLUME", mountPoint: "/Volumes/Elsewhere"), "数据镜像已在别处使用",
             "这个数据镜像已经挂载在另一台 Mac 或另一个位置。请先在那边卸载，再回到这里重试。没有做任何改动。", false, false),
            (BackingVolumeError.dirtyImageBlocked(volumeUUID: "VOLUME", summary: "fsck failed"), "数据镜像需要检查",
             "完整性检查没有通过。为避免损坏数据，AppPorts 没有挂载它。请先备份外部存储上的镜像文件，再尝试修复。", true, false),
            (BackingVolumeError.imageUnderMaintenance("/Volumes/USB/a.sparsebundle"), "数据镜像正在维护",
             "上一次镜像操作还没有结束，修复或整理期间不会挂载。请稍后重试；如果长时间没有变化，请重新打开 AppPorts。", false, false),
            (BackingVolumeError.imageStillAttached("/Volumes/USB/a.sparsebundle"), "数据镜像仍在使用中",
             "镜像还挂载着，暂时不能执行这个操作。请先卸载对应的数据目录，或稍后重试。", false, false),
            (BackingVolumeError.bandSizeMismatch(expectedBytes: 1, actualBytes: 2), "数据镜像参数不一致",
             "镜像的条带大小与当前设置不一致，无法安全挂载。请不要手动修改镜像文件，并保留外部存储上的原文件。", false, false),
            (BackingVolumeError.imageNotFound("/Volumes/USB/a.sparsebundle"), "找不到数据镜像",
             "读不到外部存储上的数据镜像。请确认外部存储已连接，镜像文件没有被移动或改名，然后重试。", false, false),
            (BackingVolumeError.missingImagePath, "找不到数据镜像",
             "读不到外部存储上的数据镜像。请确认外部存储已连接，镜像文件没有被移动或改名，然后重试。", false, false),
            (BackingVolumeError.redLineViolation("app bundle"), "位置不符合安全要求",
             "为保护系统和应用数据，这个目录或镜像的位置不能用于挂载迁移。没有做任何改动。", false, false),
            (BackingVolumeError.unsupportedStrategy(.apfsSubvolume), "数据镜像操作未完成",
             "外部存储上的镜像操作没有成功。请确认外部存储已连接并且可以写入，然后重试。", false, false),
            (BackingVolumeError.commandFailed("hdiutil attach -stdinpass failed with exit 1"), "数据镜像操作未完成",
             "外部存储上的镜像操作没有成功。请确认外部存储已连接并且可以写入，然后重试。", false, false),
        ]
        let forbiddenDeveloperTokens = [
            "hdiutil", "fsck", "sparsebundle", "/volumes/", "volume",
            "-stdinpass", "app bundle", "exit 1", "apfssubvolume",
        ]
        for (error, title, messageKey, canRepair, needsPassphrase) in cases {
            let advice = SparseBundleRecoveryAdvisor.advice(for: error)
            #expect(advice?.title == title.localized, "unexpected title for \(error)")
            #expect(advice?.canRepair == canRepair)
            #expect(advice?.needsPassphrase == needsPassphrase)
            let message = SparseBundleRecoveryAdvisor.message(for: error)
            #expect(message == advice?.message)
            #expect(message == messageKey.localized)
            #expect(message.isEmpty == false)
            #expect(message != error.localizedDescription, "raw engine error leaked: \(message)")

            let lowered = message.lowercased()
            for token in forbiddenDeveloperTokens {
                #expect(!lowered.contains(token), "developer token '\(token)' leaked in \(message)")
            }

            // Source Chinese copy itself must not embed raw English developer jargon.
            let chineseSourceWithoutProductName = messageKey.replacingOccurrences(of: "AppPorts", with: "")
            #expect(chineseSourceWithoutProductName.range(of: "[A-Za-z]{4,}", options: .regularExpression) == nil,
                    "developer text leaked in source key: \(messageKey)")
        }
    }

    @Test("Health reports map to guidance and only damaged or unclean images offer repair")
    func healthReportAdvice() {
        func report(_ status: BackingHealthReport.Status) -> BackingHealthReport {
            BackingHealthReport(status: status, toolUsed: "fsck_apfs", summary: "raw tool output")
        }
        let clean = SparseBundleRecoveryAdvisor.advice(for: report(.clean))
        #expect(clean.title == "数据镜像状态正常".localized)
        #expect(clean.canRepair == false)

        let dirty = SparseBundleRecoveryAdvisor.advice(for: report(.dirty))
        #expect(dirty.title == "数据镜像需要检查".localized)
        #expect(dirty.canRepair)

        let corrupt = SparseBundleRecoveryAdvisor.advice(for: report(.corrupt))
        #expect(corrupt.title == "数据镜像已损坏".localized)
        #expect(corrupt.canRepair)

        let unreadable = SparseBundleRecoveryAdvisor.advice(for: report(.unreadable))
        #expect(unreadable.title == "无法读取数据镜像".localized)
        #expect(unreadable.canRepair == false)

        let failure = NSError(domain: "track-g", code: 7, userInfo: [NSLocalizedDescriptionKey: "unrelated failure"])
        #expect(SparseBundleRecoveryAdvisor.advice(for: failure) == nil)
        #expect(SparseBundleRecoveryAdvisor.message(for: failure) == "unrelated failure")
    }

    @Test("The warning sheet offers only the actions the failure allows")
    func recoveryRequestActions() {
        func titles(_ request: WarningSheetRequest?) -> [String] {
            request?.actions.map(\.title) ?? []
        }
        let repair = {}
        let passphrase = {}

        let dirty = SparseBundleRecoveryAdvisor.request(
            for: BackingVolumeError.dirtyImageBlocked(volumeUUID: "VOLUME", summary: ""),
            retry: {}, repair: repair, supplyPassphrase: passphrase
        )
        #expect(titles(dirty) == ["检查并修复数据镜像…".localized, "重试".localized])
        #expect(dirty?.cancelTitle == "稍后".localized)
        #expect(dirty?.title == "数据镜像需要检查".localized)

        let locked = SparseBundleRecoveryAdvisor.request(
            for: BackingVolumeError.passphraseRequired(volumeUUID: "VOLUME"),
            retry: {}, repair: repair, supplyPassphrase: passphrase
        )
        #expect(titles(locked) == ["输入密码".localized, "重试".localized])

        let attached = SparseBundleRecoveryAdvisor.request(
            for: BackingVolumeError.imageStillAttached("/Volumes/USB/a.sparsebundle"),
            retry: {}, repair: repair, supplyPassphrase: passphrase
        )
        #expect(titles(attached) == ["重试".localized])

        let bare = SparseBundleRecoveryAdvisor.request(
            for: BackingVolumeError.dirtyImageBlocked(volumeUUID: "VOLUME", summary: ""), retry: {}
        )
        #expect(titles(bare) == ["重试".localized])
        #expect(SparseBundleRecoveryAdvisor.request(for: NSError(domain: "track-g", code: 1), retry: {}) == nil)
    }

    // MARK: 修复

    @Test("A confirmed repair marks the image under maintenance, detaches it and records a clean state")
    func repairSucceeds() async throws {
        let f = try RepairFixture(); defer { f.remove() }
        let engine = TrackGEngine()
        engine.repairResult = BackingHealthReport(status: .clean, toolUsed: "fsck_apfs", summary: "")
        let record = f.record(imageHealth: .dirty, encrypted: true)
        try f.store.upsert(record)

        let provider = TrackGPassphrases()
        let report = try await SparseBundleRecoveryAdvisor.repair(
            record: record, engine: engine, store: f.store, passphraseProvider: provider
        )

        #expect(report.status == .clean)
        #expect(engine.attaches.map(\.volumeUUID) == [Self.imageVolumeUUID])
        #expect(engine.attaches.first?.passphrase == "secret")
        #expect(engine.repairs == ["disk9s2"])
        #expect(engine.detaches.map(\.volume.volumeUUID) == [Self.imageVolumeUUID])
        #expect(engine.detaches.allSatisfy { $0.force == false })
        #expect(try f.store.recordsStrict().first?.imageHealth == .clean)
    }

    @Test("An image attached by someone else is repaired in place and left attached")
    func repairKeepsForeignAttachment() async throws {
        let f = try RepairFixture(); defer { f.remove() }
        let engine = TrackGEngine()
        engine.alreadyAttached = true
        let record = f.record(imageHealth: .dirty, encrypted: false)
        try f.store.upsert(record)

        _ = try await SparseBundleRecoveryAdvisor.repair(record: record, engine: engine, store: f.store, passphraseProvider: nil)
        #expect(engine.attaches.first?.passphrase == nil)
        #expect(engine.detaches.isEmpty)
        #expect(try f.store.recordsStrict().first?.imageHealth == .clean)
    }

    @Test("A failed repair releases maintenance but leaves the image marked dirty")
    func repairFailureLeavesDirtyState() async throws {
        let f = try RepairFixture(); defer { f.remove() }
        let engine = TrackGEngine()
        engine.repairError = BackingVolumeError.commandFailed("fsck failed")
        let record = f.record(imageHealth: .dirty, encrypted: false)
        try f.store.upsert(record)

        await #expect(throws: BackingVolumeError.self) {
            _ = try await SparseBundleRecoveryAdvisor.repair(record: record, engine: engine, store: f.store, passphraseProvider: nil)
        }
        #expect(engine.detaches.isEmpty)
        #expect(try f.store.recordsStrict().first?.imageHealth == .dirty)
    }

    @Test("An image already under maintenance is never touched")
    func repairSkipsMaintenance() async throws {
        let f = try RepairFixture(); defer { f.remove() }
        let engine = TrackGEngine()
        let record = f.record(imageHealth: .maintenance, encrypted: false)
        try f.store.upsert(record)

        await #expect(throws: BackingVolumeError.imageUnderMaintenance(record.imagePath ?? "")) {
            _ = try await SparseBundleRecoveryAdvisor.repair(record: record, engine: engine, store: f.store, passphraseProvider: nil)
        }
        #expect(engine.attaches.isEmpty)
        #expect(try f.store.recordsStrict().first?.imageHealth == .maintenance)
    }

    // MARK: 弹出

    @Test("Ejecting a disk with sparse bundles drains the images before Finder ejects")
    func ejectDrainsSparseBundles() async throws {
        let f = try EjectFixture(); defer { f.remove() }
        let second = f.root.appendingPathComponent("container-2")
        try f.store.upsert(f.record(volumeUUID: "VOLUME-B", imagePath: "/Volumes/USB/AppPorts/B.sparsebundle"))
        try f.store.upsert(f.record(volumeUUID: "VOLUME-A", mountPoint: second,
                                    imagePath: "/Volumes/USB/AppPorts/A.sparsebundle"))
        f.mountState.mount(f.mountPoint, second)

        let outcome = try await f.service().request(at: URL(fileURLWithPath: "/Volumes/USB"))

        let pause = try #require(try f.pauses.snapshot().pauses.first)
        #expect(outcome == .physicalDiskRequested(pause))
        #expect(f.engine.events == [
            "writer:\(f.mountPoint.path)", "writer:\(second.path)",
            "unmount:\(f.mountPoint.path)", "unmount:\(second.path)",
            "detach:/Volumes/USB/AppPorts/A.sparsebundle", "detach:/Volumes/USB/AppPorts/B.sparsebundle",
        ], "\(f.engine.events)")
        #expect(f.engine.unmounts.map(\.mountPoint.path) == [f.mountPoint.path, second.path])
        #expect(f.engine.detaches.map(\.force) == [false, false])
        #expect(f.engine.lockedPaths == [f.mountPoint.path, second.path])
        #expect(f.engine.pauseCountAtUnmount == 1)
        f.ejected.expect([URL(fileURLWithPath: "/Volumes/USB")])
        #expect(try f.pauses.snapshot().pauses.count == 1)
        #expect(try f.store.recordsStrict().map(\.imageHealth) == [.clean, .clean])
    }

    @Test("An image volume that is already unmounted is only detached")
    func ejectDetachesUnmountedImages() async throws {
        let f = try EjectFixture(); defer { f.remove() }
        try f.store.upsert(f.record(volumeUUID: "VOLUME-A"))

        _ = try await f.service().request(at: URL(fileURLWithPath: "/Volumes/USB"))

        #expect(f.engine.events == ["detach:/Volumes/USB/AppPorts/Image.sparsebundle"])
        #expect(f.engine.lockedPaths.isEmpty)
        f.ejected.expect([URL(fileURLWithPath: "/Volumes/USB")])
    }

    @Test("Ejecting preserves pre-existing unmounted dirty or maintenance health states")
    func ejectPreservesUnmountedDirtyAndMaintenanceHealth() async throws {
        let f = try EjectFixture(); defer { f.remove() }
        let dirtyMount = f.root.appendingPathComponent("dirty-container")
        let maintenanceMount = f.root.appendingPathComponent("maintenance-container")
        let cleanMount = f.root.appendingPathComponent("clean-container")
        let poolID = UUID()
        let poolImage = "/Volumes/USB/AppPorts/AppPortsPool-1.sparsebundle"
        try f.store.upsertPool(BackingPoolRecord(
            id: poolID,
            poolIndex: 1,
            imagePath: poolImage,
            imageRelativePath: "AppPorts/AppPortsPool-1.sparsebundle",
            backingVolumeUUID: Self.diskUUID,
            volumeUUIDs: ["VOL-DIRTY", "VOL-CLEAN"],
            estimatedLogicalBytes: 0,
            healthState: .dirty
        ))
        var dirtyRecord = f.record(volumeUUID: "VOL-DIRTY", imageHealth: .dirty, mountPoint: dirtyMount, imagePath: poolImage)
        dirtyRecord.poolID = poolID
        var cleanRecord = f.record(volumeUUID: "VOL-CLEAN", imageHealth: .dirty, mountPoint: cleanMount, imagePath: poolImage)
        cleanRecord.poolID = poolID
        let maintenanceRecord = f.record(volumeUUID: "VOL-MAINT", imageHealth: .maintenance, mountPoint: maintenanceMount,
                                         imagePath: "/Volumes/USB/AppPorts/Maint.sparsebundle")
        try f.store.upsert(dirtyRecord)
        try f.store.upsert(cleanRecord)
        try f.store.upsert(maintenanceRecord)
        // Only VOL-CLEAN was actively mounted; VOL-DIRTY and VOL-MAINT were already unmounted with fault states.
        f.mountState.mount(cleanMount)

        _ = try await f.service().request(at: URL(fileURLWithPath: "/Volumes/USB"))

        let byUUID = Dictionary(uniqueKeysWithValues: try f.store.recordsStrict().map { ($0.volumeUUID, $0.imageHealth) })
        #expect(byUUID["VOL-CLEAN"] == .clean)
        #expect(byUUID["VOL-DIRTY"] == .dirty)
        #expect(byUUID["VOL-MAINT"] == .maintenance)
        #expect(try f.store.pool(id: poolID)?.healthState == .dirty)
    }

    @Test("An app still writing to an image volume stops the eject before anything changes")
    func ejectStopsWhenWriterIsActive() async throws {
        let f = try EjectFixture(); defer { f.remove() }
        try f.store.upsert(f.record(volumeUUID: "VOLUME-A"))
        f.mountState.mount(f.mountPoint)
        f.writerError = DataOperationSafety.Failure.occupied(f.mountPoint.path)

        let thrown = await catchError { try await f.service().request(at: URL(fileURLWithPath: "/Volumes/USB")) }

        guard case .sparseBundleInUse(let path)? = thrown as? DiskEjectionError else {
            Issue.record("expected sparseBundleInUse, got \(String(describing: thrown))")
            return
        }
        #expect(path == f.mountPoint.path)
        // Only the read-only writer check ran; nothing was unmounted or detached.
        #expect(f.engine.events == ["writer:\(f.mountPoint.path)"])
        #expect(f.engine.lockedPaths.isEmpty)
        #expect(try f.pauses.snapshot().pauses.isEmpty)
        f.ejected.expect([])
    }

    @Test("An unmount or detach failure never forces, keeps the pause and skips the eject",
          arguments: ["unmount", "detach"])
    func ejectNeverForcesAfterFailure(stage: String) async throws {
        let f = try EjectFixture(); defer { f.remove() }
        try f.store.upsert(f.record(volumeUUID: "VOLUME-A", imageHealth: .dirty))
        f.mountState.mount(f.mountPoint)
        let failure = BackingVolumeError.commandFailed("busy")
        if stage == "unmount" { f.engine.unmountError = failure } else { f.engine.detachError = failure }

        let thrown = await catchError { try await f.service().request(at: URL(fileURLWithPath: "/Volumes/USB")) }

        guard case .sparseBundleBlocked? = thrown as? DiskEjectionError else {
            Issue.record("expected sparseBundleBlocked, got \(String(describing: thrown))")
            return
        }
        #expect(f.engine.unmounts.allSatisfy { $0.force == false })
        #expect(f.engine.detaches.allSatisfy { $0.force == false })
        #expect(try f.pauses.snapshot().pauses.count == 1)
        f.ejected.expect([])
        // A failed detach leaves the recorded health untouched rather than claiming a clean unmount.
        #expect(try f.store.recordsStrict().first?.imageHealth == .dirty)
    }

    @Test("Disks without sparse bundles keep the plain Finder eject path")
    func ejectWithoutSparseBundles() async throws {
        let f = try EjectFixture(); defer { f.remove() }
        _ = try await f.service().request(at: URL(fileURLWithPath: "/Volumes/USB"))
        #expect(f.engine.events.isEmpty)
        #expect(f.engine.lockedPaths.isEmpty)
        f.ejected.expect([URL(fileURLWithPath: "/Volumes/USB")])
    }

    // MARK: 手动维护

    @Test("Post-maintenance health clears a mounted active-write flag but preserves a pre-existing unmounted dirty state")
    func postMaintenanceHealthRule() {
        let mounted = sparseRecord(volumeUUID: "MOUNTED", mountPoint: "/tmp/track-g-mounted", imageHealth: .dirty)
        let clean = sparseRecord(volumeUUID: "CLEAN", mountPoint: "/tmp/track-g-clean", imageHealth: .clean)
        #expect(ManualSparseCompactService.postMaintenanceHealth(
            members: [mounted, clean],
            mountedMemberIDs: [mounted.id]
        ) == .clean)

        let unmountedDirty = sparseRecord(volumeUUID: "DIRTY", mountPoint: "/tmp/track-g-dirty", imageHealth: .dirty)
        #expect(ManualSparseCompactService.postMaintenanceHealth(
            members: [mounted, unmountedDirty],
            mountedMemberIDs: [mounted.id]
        ) == .dirty)

        #expect(ManualSparseCompactService.postMaintenanceHealth(
            members: [clean],
            mountedMemberIDs: []
        ) == .clean)
    }

    @Test("Expanding to a capacity that does not exceed the current capacity is refused without running hdiutil")
    func expandRefusesNonGrowingCapacity() async throws {
        let root = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Test.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let plist: [String: Any] = ["size": Int64(10) * 1_073_741_824]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: bundle.appendingPathComponent("Info.plist"))

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let record = sparseRecord(
            volumeUUID: Self.imageVolumeUUID,
            mountPoint: root.appendingPathComponent("mount").path,
            imagePath: bundle.path
        )
        try store.upsert(record)
        let runner = SparseTestRunner()
        let service = ManualSparseCompactService(
            store: store,
            runner: runner,
            isMountPoint: { _ in false }
        )
        let target = ManualSparseCompactService.Target.managedDataImage(
            imagePath: bundle.path,
            poolID: nil,
            volumeUUIDs: [record.volumeUUID],
            isEncrypted: false
        )

        for attempt in [10, 5] {
            do {
                _ = try await service.expand(target, newCapacityGiB: attempt)
                Issue.record("Expected capacity refusal for \(attempt) GiB")
            } catch ManualSparseCompactService.CompactError.commandFailed(let detail) {
                #expect(detail == "新的容量上限必须大于当前容量上限".localized)
            }
        }
        #expect(runner.calls.isEmpty)
    }

    @Test("Blocking-app inspection probes only mounted subvolumes owned by the target image")
    @MainActor
    func inspectBlockingAppsScopesLsofToTarget() async throws {
        let root = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let targetPool = UUID()
        let otherPool = UUID()
        let mounted = root.appendingPathComponent("mounted")
        let unmounted = root.appendingPathComponent("unmounted")
        let otherMounted = root.appendingPathComponent("other-mounted")
        for url in [mounted, unmounted, otherMounted] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let imagePath = "/Volumes/USB/AppPorts/Pool.sparsebundle"
        try store.upsertPool(BackingPoolRecord(
            id: targetPool, poolIndex: 1, imagePath: imagePath,
            volumeUUIDs: ["VOL-MOUNTED", "VOL-UNMOUNTED"]
        ))
        try store.upsertPool(BackingPoolRecord(
            id: otherPool, poolIndex: 2, imagePath: "/Volumes/USB/AppPorts/Other.sparsebundle",
            volumeUUIDs: ["VOL-OTHER"]
        ))
        let member = sparseRecord(volumeUUID: "VOL-MOUNTED", mountPoint: mounted.path, imagePath: imagePath, poolID: targetPool)
        let unmountedMember = sparseRecord(volumeUUID: "VOL-UNMOUNTED", mountPoint: unmounted.path, imagePath: imagePath, poolID: targetPool)
        let otherMember = sparseRecord(volumeUUID: "VOL-OTHER", mountPoint: otherMounted.path, imagePath: "/Volumes/USB/AppPorts/Other.sparsebundle", poolID: otherPool)
        try store.upsert(member)
        try store.upsert(unmountedMember)
        try store.upsert(otherMember)

        let mountedPaths: Set<String> = [mounted.path, otherMounted.path]
        let runner = SparseTestRunner()
        let service = ManualSparseCompactService(
            store: store,
            runner: runner,
            isMountPoint: { mountedPaths.contains($0.standardizedFileURL.path) }
        )
        let target = ManualSparseCompactService.Target.managedDataImage(
            imagePath: imagePath,
            poolID: targetPool,
            volumeUUIDs: [member.volumeUUID, unmountedMember.volumeUUID],
            isEncrypted: false
        )

        let apps = await service.inspectBlockingApps(for: target)
        #expect(apps.isEmpty)
        let lsofCalls = runner.calls.filter { $0.executable == "/usr/sbin/lsof" }
        #expect(lsofCalls.count == 1)
        let expectedPath = DiskEjectionController.standardizedPath(mounted.path)
        #expect(lsofCalls.first?.arguments == ["-nP", "-F", "pc", "+f", "--", expectedPath])
        #expect(lsofCalls.first?.arguments.contains(DiskEjectionController.standardizedPath(unmounted.path)) == false)
        #expect(lsofCalls.first?.arguments.contains(DiskEjectionController.standardizedPath(otherMounted.path)) == false)
    }

    @Test("Provisioning a new subvolume in an already-attached shared pool never detaches the pool")
    func provisionPoolSubvolumeKeepsAlreadyAttachedPoolAttached() async throws {
        let root = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let drive = root.appendingPathComponent("Drive", isDirectory: true)
        let bundle = drive.appendingPathComponent("AppPorts Volumes/AppPortsPool-1.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data("info".utf8).write(to: bundle.appendingPathComponent("Info.plist"))

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let poolID = UUID()
        let existingUUID = UUID().uuidString.uppercased()
        let addedUUID = UUID().uuidString.uppercased()
        try store.upsertPool(BackingPoolRecord(
            id: poolID,
            poolIndex: 1,
            imagePath: bundle.path,
            imageRelativePath: "AppPorts Volumes/AppPortsPool-1.sparsebundle",
            volumeUUIDs: [existingUUID],
            estimatedLogicalBytes: 1024,
            healthState: .clean
        ))

        let runner = AttachedPoolProvisionRunner(bundlePath: bundle.path, addedVolumeUUID: addedUUID)
        let disk = DiskUtility(runner: runner, commandTimeout: 5, administratorRunner: nil)
        let backend = SparseBundleBackend(store: store, disk: disk, runner: runner, commandTimeout: 5)
        let provisioned = try await backend.provision(BackingProvisionRequest(
            operationID: UUID(),
            volumeName: "AppPorts-SecondApp",
            dataBytes: 2048,
            strategy: .sharedPoolSparseBundle,
            destination: drive
        ))

        #expect(provisioned.volumeUUID == addedUUID)
        #expect(provisioned.poolID == poolID)
        #expect(runner.detachCallCount == 0)
    }

    @Test("Idle sparsebundle compact guards all pool members and marks every member dirty on failure")
    func idleCompactGuardsAllPoolMembersAndMarksAllDirtyOnFailure() async throws {
        let root = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let poolID = UUID()
        let imagePath = root.appendingPathComponent("AppPortsPool-1.sparsebundle").path
        let mountA = root.appendingPathComponent("MountA", isDirectory: true)
        let mountB = root.appendingPathComponent("MountB", isDirectory: true)
        try FileManager.default.createDirectory(at: mountA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountB, withIntermediateDirectories: true)

        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsertPool(BackingPoolRecord(
            id: poolID,
            poolIndex: 1,
            imagePath: imagePath,
            volumeUUIDs: ["POOL-VOL-A", "POOL-VOL-B"],
            estimatedLogicalBytes: 200_000_000,
            lastKnownLogicalUsedBytes: 200_000_000,
            healthState: .clean
        ))
        try store.upsert(sparseRecord(volumeUUID: "POOL-VOL-A", mountPoint: mountA.path, imagePath: imagePath, imageHealth: .clean, poolID: poolID))
        try store.upsert(sparseRecord(volumeUUID: "POOL-VOL-B", mountPoint: mountB.path, imagePath: imagePath, imageHealth: .clean, poolID: poolID))

        let engine = FailingReclaimPoolEngine()
        let lockURL = root.appendingPathComponent("operation.lock")

        // 1. Sibling member B is mounted -> skip compact completely.
        let skippedReports = await OperationMaintenance.runIdleSparseBundleCompactIfNeeded(
            store: store,
            engine: engine,
            lock: OperationLock(fileURL: lockURL, writerAdmissionCheck: {}),
            isMountPoint: { $0.standardizedFileURL.path == mountB.standardizedFileURL.path }
        )
        #expect(skippedReports.isEmpty)
        #expect(engine.reclaimAttempts == 0)

        // 2. Both unmounted, reclaim fails -> BOTH members and pool are marked `.dirty`.
        let failedReports = await OperationMaintenance.runIdleSparseBundleCompactIfNeeded(
            store: store,
            engine: engine,
            lock: OperationLock(fileURL: lockURL, writerAdmissionCheck: {}),
            isMountPoint: { _ in false }
        )
        #expect(failedReports.isEmpty)
        #expect(engine.reclaimAttempts == 1)
        let healthByUUID = Dictionary(uniqueKeysWithValues: try store.recordsStrict().map { ($0.volumeUUID, $0.imageHealth) })
        #expect(healthByUUID["POOL-VOL-A"] == .dirty)
        #expect(healthByUUID["POOL-VOL-B"] == .dirty)
        #expect(try store.pool(id: poolID)?.healthState == .dirty)
    }

    private final class AttachedPoolProvisionRunner: ShellCommandRunning, @unchecked Sendable {
        let bundlePath: String
        let addedVolumeUUID: String
        private let lock = NSLock()
        private(set) var detachCallCount = 0

        init(bundlePath: String, addedVolumeUUID: String) {
            self.bundlePath = bundlePath
            self.addedVolumeUUID = addedVolumeUUID
        }

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            if executable.hasSuffix("hdiutil") {
                if arguments == ["info", "-plist"] {
                    let plist: [String: Any] = [
                        "images": [[
                            "image-path": bundlePath,
                            "system-entities": [
                                ["dev-entry": "/dev/disk19", "content-hint": "GUID_partition_scheme"],
                                ["dev-entry": "/dev/disk19s1", "content-hint": "Apple_APFS"],
                                ["dev-entry": "/dev/disk20s1", "content-hint": "41504653-0000-11AA-AA11-00306543ECAC"]
                            ]
                        ]]
                    ]
                    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
                }
                if arguments.first == "detach" {
                    lock.withLock { detachCallCount += 1 }
                    return ShellCommandResult(status: 0, standardOutput: Data(), standardError: Data(), timedOut: false)
                }
            }
            if executable.hasSuffix("diskutil") {
                if arguments.prefix(2) == ["info", "-plist"] {
                    let target = arguments.last ?? ""
                    let plist: [String: Any]
                    if target == "disk20s2" || target == addedVolumeUUID {
                        plist = [
                            "DeviceIdentifier": "disk20s2",
                            "VolumeUUID": addedVolumeUUID,
                            "VolumeName": "AppPorts-SecondApp",
                            "FilesystemType": "apfs",
                            "APFSContainerReference": "disk20"
                        ]
                    } else {
                        plist = [
                            "DeviceIdentifier": "disk20s1",
                            "VolumeUUID": "EXISTING-UUID",
                            "VolumeName": "AppPorts-FirstApp",
                            "FilesystemType": "apfs",
                            "APFSContainerReference": "disk20"
                        ]
                    }
                    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
                }
                if arguments.prefix(2) == ["apfs", "addVolume"] {
                    let out = "Created new APFS Volume disk20s2\n"
                    return ShellCommandResult(status: 0, standardOutput: Data(out.utf8), standardError: Data(), timedOut: false)
                }
            }
            return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data("unexpected".utf8), timedOut: false)
        }
    }

    private final class FailingReclaimPoolEngine: BackingVolumeEngine, @unchecked Sendable {
        let kind = BackingEngineKind.sparseBundle
        private let lock = NSLock()
        private var attempts = 0
        var reclaimAttempts: Int { lock.withLock { attempts } }

        func provision(_ request: BackingProvisionRequest) async throws -> ProvisionedBackingVolume {
            throw BackingVolumeError.unsupportedStrategy(request.strategy)
        }
        func attach(_ volume: ProvisionedBackingVolume, passphrase: String?) async throws -> AttachedBackingVolume {
            throw BackingVolumeError.commandFailed("unused")
        }
        func verifyBeforeMount(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
            BackingHealthReport(status: .clean, toolUsed: "fsck_apfs", summary: "")
        }
        func mount(_ volume: ProvisionedBackingVolume, at mountPoint: URL, requireOwnership: Bool) async throws {}
        func unmount(at mountPoint: URL, force: Bool) async throws {}
        func detach(_ volume: ProvisionedBackingVolume, force: Bool) async throws {}
        func release(
            _ volume: ProvisionedBackingVolume,
            requireUnmounted: Bool,
            evidence: DiskUtility.DeletionAuthorizationEvidence?,
            beforeRelease: @escaping @Sendable () throws -> Void
        ) async throws {}
        func evaluateCompactNeed(_ volume: ProvisionedBackingVolume, logicalUsedBytes: Int64) async throws -> CompactEvaluation {
            CompactEvaluation(logicalUsedBytes: logicalUsedBytes, bandsPhysicalBytes: logicalUsedBytes + 3 * 1024 * 1024 * 1024)
        }
        func reclaim(
            _ volume: ProvisionedBackingVolume,
            passphrase: String?,
            progress: (@Sendable (Int64, Int64) -> Void)?
        ) async throws -> BackingReclaimReport {
            lock.withLock { attempts += 1 }
            throw BackingVolumeError.commandFailed("compact interrupted")
        }
        func repair(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
            BackingHealthReport(status: .clean, toolUsed: "fsck_apfs", summary: "")
        }
    }

    // MARK: 辅助

    private func sparseRecord(
        volumeUUID: String,
        mountPoint: String,
        imagePath: String? = nil,
        imageHealth: SparseBundleHealthState? = nil,
        poolID: UUID? = nil
    ) -> ContainerMountRecord {
        ContainerMountRecord(
            appName: "Fixture",
            bundleIdentifier: nil,
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: mountPoint,
            volumeUUID: volumeUUID,
            volumeName: "AppPorts-Fixture",
            externalRootPath: "/Volumes/USB",
            isEncrypted: false,
            backingEngine: .sparseBundle,
            imagePath: imagePath,
            poolID: poolID,
            imageHealth: imageHealth
        )
    }

    private final class SparseTestRunner: ShellCommandRunning, @unchecked Sendable {
        struct Call: Sendable {
            let executable: String
            let arguments: [String]
        }

        private let lock = NSLock()
        private var recorded: [Call] = []

        var calls: [Call] {
            lock.lock(); defer { lock.unlock() }
            return recorded
        }

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            lock.lock()
            recorded.append(Call(executable: executable, arguments: arguments))
            lock.unlock()
            return ShellCommandResult(status: 0, standardOutput: Data(), standardError: Data(), timedOut: false)
        }
    }

    private func catchError(_ operation: () async throws -> Void) async -> (any Error)? {
        do {
            try await operation()
            return nil
        } catch {
            return error
        }
    }

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("track-g-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private final class MountState: @unchecked Sendable {
        private let lock = NSLock()
        private var mounted: Set<String> = []
        func mount(_ urls: URL...) {
            lock.lock(); mounted.formUnion(urls.map(\.path)); lock.unlock()
        }
        func isMounted(_ url: URL) -> Bool {
            lock.lock(); defer { lock.unlock() }; return mounted.contains(url.path)
        }
        func didUnmount(_ url: URL) {
            lock.lock(); mounted.remove(url.path); lock.unlock()
        }
    }

    private final class Ejected: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func append(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
        func expect(_ expected: [URL]) {
            lock.lock(); defer { lock.unlock() }
            #expect(urls.map(\.path) == expected.map(\.path))
        }
    }

    private struct RepairFixture {
        let root: URL
        let store: ContainerMountStore
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("track-g-repair-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = ContainerMountStore(fileURL: root.appendingPathComponent("container-mounts.plist"))
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
        func record(imageHealth: SparseBundleHealthState, encrypted: Bool) -> ContainerMountRecord {
            ContainerMountRecord(
                appName: "Fixture", bundleIdentifier: "com.example.app", dataDirType: DataDirType.containers.rawValue,
                mountPointPath: "/tmp/track-g-container", volumeUUID: SparseBundleSafetyAndFaultTests.imageVolumeUUID,
                volumeName: "AppPorts-Fixture", externalRootPath: "/Volumes/USB",
                isEncrypted: encrypted, backingEngine: .sparseBundle,
                imagePath: "/Volumes/USB/AppPorts/Image.sparsebundle", backingVolumeUUID: SparseBundleSafetyAndFaultTests.diskUUID,
                imageHealth: imageHealth
            )
        }
    }

    private final class EjectFixture: @unchecked Sendable {
        let root: URL
        let store: ContainerMountStore
        let mountPoint: URL
        let mountState = MountState()
        let engine = TrackGEngine()
        let ejected = Ejected()
        var writerError: (any Error)?

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("track-g-eject-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = ContainerMountStore(fileURL: root.appendingPathComponent("container-mounts.plist"))
            mountPoint = root.appendingPathComponent("container")
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
        var pauses: DiskEjectionPauseStore { .init(directory: root) }

        func record(volumeUUID: String, imageHealth: SparseBundleHealthState = .clean,
                     mountPoint: URL? = nil, imagePath: String = "/Volumes/USB/AppPorts/Image.sparsebundle") -> ContainerMountRecord {
            ContainerMountRecord(
                appName: "Fixture", bundleIdentifier: "com.example.app", dataDirType: DataDirType.containers.rawValue,
                mountPointPath: (mountPoint ?? self.mountPoint).path, volumeUUID: volumeUUID, volumeName: "AppPorts-Fixture",
                externalRootPath: "/Volumes/USB", backingEngine: .sparseBundle,
                imagePath: imagePath, backingVolumeUUID: SparseBundleSafetyAndFaultTests.diskUUID,
                imageHealth: imageHealth
            )
        }

        func service() -> DiskEjectionService {
            let disk = DiskUtility(runner: TrackGInfoRunner(), ejectionInventory: {
                .init(disks: [ExternalDiskInventory.Disk(
                    deviceIdentifier: "disk6", connectionID: "boot:1", displayName: "USB",
                    volumeUUIDs: [SparseBundleSafetyAndFaultTests.diskUUID], containerUUIDs: ["CONTAINER"],
                    mountPaths: ["/Volumes/USB"]
                )])
            }, administratorRunner: nil)
            let mountState = mountState
            let ejected = ejected
            let writerError = writerError
            let pauses = pauses
            engine.pauses = pauses
            engine.mountState = mountState
            return DiskEjectionService(
                disk: disk, store: store,
                mountedVolumePath: { _ in "/Volumes/USB" },
                requestFinderEject: { ejected.append($0) },
                sparseBundleEngine: engine,
                writerCheck: { url, _ in
                    self.engine.recordEvent("writer:\(url.path)")
                    if let writerError { throw writerError }
                },
                lockOfflineMountPoint: { self.engine.recordLockedPath($0.path) },
                isMountPoint: { mountState.isMounted($0) }
            )
        }
    }

    private final class TrackGEngine: BackingVolumeEngine, @unchecked Sendable {
        let kind = BackingEngineKind.sparseBundle
        var alreadyAttached = false
        var repairResult = BackingHealthReport(status: .clean, toolUsed: "fsck_apfs", summary: "")
        var repairError: Error?
        var unmountError: Error?
        var detachError: Error?
        var mountState: MountState?
        var pauses: DiskEjectionPauseStore?
        private(set) var lockedPaths: [String] = []
        private let lock = NSLock()
        private func mutate(_ body: () -> Void) {
            lock.lock()
            body()
            lock.unlock()
        }
        func recordLockedPath(_ path: String) { mutate { lockedPaths.append(path) } }
        func recordEvent(_ event: String) { mutate { events.append(event) } }
        private(set) var events: [String] = []
        private(set) var unmounts: [(mountPoint: URL, force: Bool)] = []
        private(set) var detaches: [(volume: ProvisionedBackingVolume, force: Bool)] = []
        private(set) var attaches: [(volumeUUID: String, passphrase: String?)] = []
        private(set) var repairs: [String] = []
        private(set) var pauseCountAtUnmount = 0

        func provision(_ request: BackingProvisionRequest) async throws -> ProvisionedBackingVolume {
            throw BackingVolumeError.unsupportedStrategy(request.strategy)
        }
        func attach(_ volume: ProvisionedBackingVolume, passphrase: String?) async throws -> AttachedBackingVolume {
            mutate { attaches.append((volume.volumeUUID, passphrase)) }
            return AttachedBackingVolume(volumeUUID: volume.volumeUUID, wholeDiskDevice: nil, physicalStoreDevice: nil,
                                         containerReference: "disk9", volumeDevice: "disk9s2", existingMountPoint: nil,
                                         wasAlreadyAttached: alreadyAttached)
        }
        func verifyBeforeMount(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport { repairResult }
        func mount(_ volume: ProvisionedBackingVolume, at mountPoint: URL, requireOwnership: Bool) async throws {}
        func unmount(at mountPoint: URL, force: Bool) async throws {
            let pauseCount = (try? pauses?.snapshot().pauses.count) ?? 0
            mutate {
                events.append("unmount:\(mountPoint.path)")
                unmounts.append((mountPoint, force))
                pauseCountAtUnmount = pauseCount
            }
            if let unmountError { throw unmountError }
            if let mountState { mountState.didUnmount(mountPoint) }
        }
        func detach(_ volume: ProvisionedBackingVolume, force: Bool) async throws {
            mutate {
                events.append("detach:\(volume.imagePath ?? "")")
                detaches.append((volume, force))
            }
            if let detachError { throw detachError }
        }
        func release(
            _ volume: ProvisionedBackingVolume,
            requireUnmounted: Bool,
            evidence: DiskUtility.DeletionAuthorizationEvidence?,
            beforeRelease: @escaping @Sendable () throws -> Void
        ) async throws {}
        func evaluateCompactNeed(_ volume: ProvisionedBackingVolume, logicalUsedBytes: Int64) async throws -> CompactEvaluation {
            CompactEvaluation(logicalUsedBytes: 0, bandsPhysicalBytes: 0)
        }
        func reclaim(
            _ volume: ProvisionedBackingVolume,
            passphrase: String?,
            progress: (@Sendable (Int64, Int64) -> Void)?
        ) async throws -> BackingReclaimReport {
            throw BackingVolumeError.missingImagePath
        }
        func repair(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
            mutate { repairs.append(device) }
            if let repairError { throw repairError }
            return repairResult
        }
    }

    private final class TrackGPassphrases: SparseBundlePassphraseProviding, @unchecked Sendable {
        func passphrase(forVolumeUUID uuid: String, interactive: Bool) throws -> String? { "secret" }
        func savePassphrase(_ passphrase: String, forVolumeUUID uuid: String, saveToKeychain: Bool) throws {}
        func removePassphrase(forVolumeUUID uuid: String) {}
    }

    @Test("Wrong passphrase on encrypted sparsebundle attach throws passphraseRequired and evicts stored passphrase")
    func wrongPassphraseThrowsPassphraseRequiredAndEvictsStoredPassphrase() async throws {
        let root = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("AppPorts-Secret.sparsebundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: bundle.appendingPathComponent("Info.plist"))
        let mountPoint = root.appendingPathComponent("Library/Containers/com.example.secret/Data/Documents/Payload", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let volumeUUID = "ENC-VOL-UUID-1234"
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        let record = ContainerMountRecord(
            appName: "Secret",
            bundleIdentifier: "com.example.secret",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: mountPoint.path,
            volumeUUID: volumeUUID,
            volumeName: "AppPorts-Secret",
            externalRootPath: root.path,
            isEncrypted: true,
            backingEngine: .sparseBundle,
            imagePath: bundle.path,
            imageHealth: .clean
        )
        try store.upsert(record)

        // 1. Authentication failure classifies as `.passphraseRequired(volumeUUID:)` instead of `.commandFailed`.
        let authFailRunner = HdiutilErrorRunner(stderr: "hdiutil: attach failed - Authentication error\n")
        let backend = SparseBundleBackend(
            store: store,
            disk: DiskUtility(runner: authFailRunner, commandTimeout: 5, administratorRunner: nil),
            runner: authFailRunner,
            commandTimeout: 5
        )
        do {
            _ = try await backend.attach(record.provisionedBackingVolume, passphrase: "wrong-password-123")
            Issue.record("Expected passphraseRequired on hdiutil authentication failure")
        } catch BackingVolumeError.passphraseRequired(let reportedUUID) {
            #expect(reportedUUID == volumeUUID)
        }

        // 2. Non-authentication failure (e.g. Resource busy) stays `.commandFailed` so valid passphrases are not evicted.
        let busyRunner = HdiutilErrorRunner(stderr: "hdiutil: attach failed - Resource busy\n")
        let busyBackend = SparseBundleBackend(
            store: store,
            disk: DiskUtility(runner: busyRunner, commandTimeout: 5, administratorRunner: nil),
            runner: busyRunner,
            commandTimeout: 5
        )
        do {
            _ = try await busyBackend.attach(record.provisionedBackingVolume, passphrase: "valid-password-123")
            Issue.record("Expected commandFailed on non-authentication failure")
        } catch BackingVolumeError.commandFailed {
            // Expected
        }

        // 3. ContainerVolumeMigrator.mount evicts the bad stored passphrase and records remount intervention.
        let passphrases = SparseBundleEncryptionService(inMemory: true)
        try passphrases.savePassphrase("wrong-password-123", forVolumeUUID: volumeUUID, saveToKeychain: false)
        #expect(try passphrases.passphrase(forVolumeUUID: volumeUUID, interactive: true) == "wrong-password-123")

        let migrator = ContainerVolumeMigrator(
            disk: DiskUtility(runner: authFailRunner, commandTimeout: 5, administratorRunner: nil),
            store: store,
            isMountPoint: { _ in false },
            homeDirectory: root,
            sparseBundleEngine: backend,
            passphraseProvider: passphrases
        )
        do {
            try await migrator.mount(record: record, resumingManualPause: true)
            Issue.record("Expected passphraseRequired from migrator.mount")
        } catch BackingVolumeError.passphraseRequired(let reportedUUID) {
            #expect(reportedUUID == volumeUUID)
        }
        #expect(try passphrases.passphrase(forVolumeUUID: volumeUUID, interactive: true) == nil)
        #expect(try store.remountIntervention(forVolumeUUID: volumeUUID) != nil)
    }

    @Test("ContainerMountRecord runtime metadata changes do not deadlock restore or automatic rollback")
    func runtimeMetadataChangesDoNotDeadlockRestoreOrRollback() throws {
        let root = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let mountPoint = root.appendingPathComponent("Library/Containers/com.example.meta/Data", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))

        let original = ContainerMountRecord(
            appName: "Meta",
            bundleIdentifier: "com.example.meta",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: mountPoint.path,
            volumeUUID: "VOL-META-1",
            volumeName: "AppPorts-Meta",
            externalRootPath: "/Volumes/USB",
            backingEngine: .sparseBundle,
            imagePath: "/Volumes/USB/AppPorts Volumes/AppPorts-Meta.sparsebundle",
            imageRelativePath: "AppPorts Volumes/AppPorts-Meta.sparsebundle",
            backingVolumeUUID: "DISK-META-1",
            imageHealth: .clean
        )
        try store.upsert(original)

        // Simulate disk rename (`/Volumes/USB 1`), dirty health transition, and logical usage update.
        try store.updateImagePath("/Volumes/USB 1/AppPorts Volumes/AppPorts-Meta.sparsebundle", forVolumeUUID: original.volumeUUID)
        try store.updateImageHealth(.dirty, forVolumeUUID: original.volumeUUID)
        try store.updateLastKnownLogicalUsedBytes(4_096_000, forVolumeUUID: original.volumeUUID)
        let refreshed = try #require(store.recordsStrict().first)
        #expect(refreshed != original)
        #expect(refreshed.matchesIdentity(of: original))

        // Mutating an immutable contract field must still be rejected.
        var differentDisk = original
        differentDisk.backingVolumeUUID = "DISK-OTHER"
        #expect(!refreshed.matchesIdentity(of: differentDisk))

        // `setManuallyUnmounted` accepts the pre-refresh record snapshot.
        try store.setManuallyUnmounted(true, record: original)
        try store.setManuallyUnmounted(false, record: original)

        // `beginRestore` succeeds even though `transfer.recoveryMountRecord` captured `original` before relocation.
        let restoreID = UUID()
        var restore = DataTransferRecord(
            operationID: restoreID,
            mode: .mount,
            direction: .restore,
            appName: original.appName,
            bundleIdentifier: original.bundleIdentifier,
            dataDirType: original.dataDirType,
            originalPath: original.mountPointPath,
            activePath: original.mountPointPath,
            destinationPath: original.mountPointPath,
            backupPath: root.appendingPathComponent("recovery-\(restoreID.uuidString)").path,
            stagingPath: root.appendingPathComponent(".appports-restore-staging-\(restoreID.uuidString)").path,
            sourceIdentity: DataPathIdentity(volumeUUID: original.volumeUUID)
        )
        restore.recoveryMountRecord = original
        try store.beginTransfer(restore)

        // Automatic rollback preserves the fresher `refreshed` mount metadata instead of failing conflict.
        try store.finishAutomaticMountRollback(restore, preserving: nil, verifyingFilesystem: {})
        #expect(try store.recordsStrict().first == refreshed)

        // Starting a fresh restore and calling `beginRestore` removes the refreshed mount cleanly.
        let restoreID2 = UUID()
        let resolvedIdentity = try DataPathIdentity.capture(mountPoint)
        let resolvedSource = DataPathIdentity(
            device: resolvedIdentity.device ?? 1,
            inode: resolvedIdentity.inode ?? 1,
            volumeUUID: original.volumeUUID
        )
        var restore2 = DataTransferRecord(
            operationID: restoreID2,
            mode: .mount,
            direction: .restore,
            appName: original.appName,
            bundleIdentifier: original.bundleIdentifier,
            dataDirType: original.dataDirType,
            originalPath: original.mountPointPath,
            activePath: original.mountPointPath,
            destinationPath: original.mountPointPath,
            backupPath: root.appendingPathComponent("recovery-\(restoreID2.uuidString)").path,
            stagingPath: root.appendingPathComponent(".appports-restore-staging-\(restoreID2.uuidString)").path,
            sourceIdentity: resolvedSource
        )
        restore2.recoveryMountRecord = original
        try store.beginTransfer(restore2)
        restore2.phase = .copying
        try store.updateTransfer(restore2)
        restore2.baseline = Data([0x01])
        restore2.destinationIdentity = resolvedIdentity
        restore2.backupIdentity = resolvedSource
        restore2.phase = .verified
        try store.updateTransfer(restore2)
        try store.beginRestore(transfer: restore2, removingMount: original)
        #expect(try store.recordsStrict().isEmpty)
    }

    @Test("Ejection pause blocks records by backingVolumeUUID and imagePath, and unmounting an already-unmounted sparsebundle re-seals UF_IMMUTABLE")
    func ejectionPauseBlocksBackingIdentityAndAlreadyUnmountedSparseBundleResealsImmutable() async throws {
        let root = try makeHome()
        defer {
            let mountDir = root.appendingPathComponent("Library/Containers/com.example.seal/Data", isDirectory: true)
            try? MountPointLease.clearImmutableFlag(at: mountDir)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mountDir.path)
            try? FileManager.default.removeItem(at: root)
        }
        let mountPoint = root.appendingPathComponent("Library/Containers/com.example.seal/Data", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try MountPointLease.lockOfflineMountPoint(at: mountPoint, engine: .sparseBundle)

        let volumeUUID = UUID().uuidString.uppercased()
        let backingUUID = UUID().uuidString.uppercased()
        let imagePath = "/Volumes/ExtDisk/AppPorts Volumes/AppPorts-Seal.sparsebundle"
        let record = ContainerMountRecord(
            appName: "Seal",
            bundleIdentifier: "com.example.seal",
            dataDirType: DataDirType.containers.rawValue,
            mountPointPath: mountPoint.path,
            volumeUUID: volumeUUID,
            volumeName: "AppPorts-Seal",
            externalRootPath: "/Volumes/ExtDisk",
            backingEngine: .sparseBundle,
            imagePath: imagePath,
            imageRelativePath: "AppPorts Volumes/AppPorts-Seal.sparsebundle",
            backingVolumeUUID: backingUUID,
            imageHealth: .clean
        )

        // 1. Pause keyed by physical disk `backingUUID` blocks the sparsebundle record even when subvolume UUID isn't listed.
        let physicalPause = DiskEjectionPauseStore.Pause(disk: ExternalDiskInventory.Disk(
            deviceIdentifier: "disk7",
            connectionID: "conn-1",
            displayName: "ExtDisk",
            volumeUUIDs: [backingUUID],
            containerUUIDs: [],
            mountPaths: ["/Volumes/OtherName"]
        ))
        #expect(DiskEjectionPauseStore.Snapshot(pauses: [physicalPause]).blocks(record))

        // 2. Image pause keyed by `imagePath` blocks the record even when subvolume UUID differs.
        let imagePause = DiskEjectionPauseStore.ImagePause(
            imagePath: imagePath,
            volumeUUIDs: [UUID().uuidString.uppercased()],
            mountPaths: ["/Volumes/OtherName"]
        )
        #expect(DiskEjectionPauseStore.Snapshot(pauses: [], images: [imagePause]).blocks(record))

        // 3. Unmounting an already-unmounted sparsebundle preserves UF_IMMUTABLE on the offline stub.
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("mounts.plist"))
        try store.upsert(record)
        let migrator = ContainerVolumeMigrator(
            disk: DiskUtility(runner: TrackGInfoRunner(), commandTimeout: 5, administratorRunner: nil),
            store: store,
            isMountPoint: { _ in false },
            homeDirectory: root
        )
        try await migrator.unmount(record: record)
        var info = stat()
        #expect(lstat(mountPoint.path, &info) == 0)
        #expect(info.st_flags & UInt32(UF_IMMUTABLE) != 0)
    }

    private struct HdiutilErrorRunner: ShellCommandRunning {
        let stderr: String
        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            try respond(arguments: arguments)
        }
        func run(executable: String, arguments: [String], standardInput: Data, timeout: TimeInterval) async throws -> ShellCommandResult {
            try respond(arguments: arguments)
        }
        private func respond(arguments: [String]) throws -> ShellCommandResult {
            if arguments.first == "info" {
                let empty: [String: Any] = ["images": []]
                return ShellCommandResult(
                    status: 0,
                    standardOutput: try PropertyListSerialization.data(fromPropertyList: empty, format: .xml, options: 0),
                    standardError: Data(),
                    timedOut: false
                )
            }
            return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data(stderr.utf8), timedOut: false)
        }
    }

    private struct TrackGInfoRunner: ShellCommandRunning {
        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            let info: [String: Any] = ["DeviceIdentifier": "disk7s1", "VolumeUUID": SparseBundleSafetyAndFaultTests.diskUUID,
                                       "VolumeName": "USB", "FilesystemType": "apfs", "APFSContainerReference": "disk7",
                                       "MountPoint": "/Volumes/USB"]
            return ShellCommandResult(status: 0,
                standardOutput: try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0),
                standardError: Data(), timedOut: false)
        }
    }
}
