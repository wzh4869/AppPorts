import Foundation
import Testing
@testable import AppPorts

@Suite("Mount migration preflight and guidance")
struct MountMigrationPreflightTests {
    private let destination = URL(fileURLWithPath: "/Volumes/hano/AppPorts")
    private let gigabyte: Int64 = 1_000_000_000
    private let apfsRoute = BackingRouteDecision(strategy: .apfsSubvolume, reason: .defaultAPFS)
    private let poolRoute = BackingRouteDecision(
        strategy: .sharedPoolSparseBundle, reason: .nonAPFSFileSystem
    )

    private func preflight(_ probe: FakeProbe, classic: Bool = false) -> MountMigrationPreflight {
        MountMigrationPreflight(
            probe: probe.probe,
            configuration: .init(isClassicModeEnabled: classic, poolPolicy: PoolPolicy())
        )
    }

    // MARK: 检查

    @Test("No destination is reported before any disk query")
    func noDestination() async {
        let probe = FakeProbe()
        let outcome = await preflight(FakeProbe()).evaluate(destination: nil, dataBytes: gigabyte)
        #expect(outcome == .noDestination)
        #expect(probe.volumeQueries == 0)
    }

    @Test("A disconnected destination is reported without asking diskutil")
    func disconnectedDestination() async {
        let probe = FakeProbe(pathExists: false)
        let outcome = await preflight(probe).evaluate(destination: destination, dataBytes: gigabyte)
        #expect(outcome == .destinationUnavailable)
        #expect(probe.volumeQueries == 0)
    }

    @Test("An unreadable volume is treated as unavailable")
    func unreadableVolume() async {
        let probe = FakeProbe(info: nil, fileSystem: nil)
        let outcome = await MountMigrationPreflight(probe: probe.probe).evaluate(destination: destination, dataBytes: gigabyte)
        #expect(outcome == .destinationUnavailable)
    }

    @Test("Network shares fall back to statfs and route to sparse bundles even when diskutil info fails")
    func networkShareRoutesToSparseBundleWithoutDiskutilInfo() async {
        let probe = FakeProbe(info: nil, available: 100 * gigabyte, fileSystem: .network("SMBFS"))
        let outcome = await preflight(probe).evaluate(destination: destination, dataBytes: gigabyte)
        #expect(outcome == .ready(
            availableBytes: 100 * gigabyte,
            route: BackingRouteDecision(
                strategy: .sharedPoolSparseBundle,
                reason: .networkFileSystem,
                warnings: [.networkSingleMacWriterOnly]
            )
        ))

        let classicOutcome = await preflight(probe, classic: true).evaluate(destination: destination, dataBytes: gigabyte)
        #expect(classicOutcome == .notAPFS(filesystem: "SMBFS"))
    }

    @Test("Non-APFS drives keep their file system for the guidance only while classic mode is on",
          arguments: ["exfat", "ntfs", "hfs", "msdos"])
    func nonAPFSInClassicMode(filesystem: String) async {
        let probe = FakeProbe(info: volume(filesystem: filesystem, container: nil))
        let outcome = await preflight(probe, classic: true).evaluate(destination: destination, dataBytes: gigabyte)
        #expect(outcome == .notAPFS(filesystem: filesystem))
    }

    @Test("Non-APFS drives are ready through sparse bundles outside classic mode",
          arguments: ["exfat", "ntfs", "hfs", "msdos"])
    func nonAPFSRoutesToSparseBundle(filesystem: String) async {
        let probe = FakeProbe(info: volume(filesystem: filesystem, container: nil), available: 100 * gigabyte)
        let outcome = await preflight(probe).evaluate(destination: destination, dataBytes: gigabyte)
        var expectedRoute = poolRoute
        if filesystem == "hfs" {
            expectedRoute = BackingRouteDecision(strategy: .sharedPoolSparseBundle, reason: .nonAPFSFileSystem,
                                                 warnings: [.hfsPlusConvertibleToAPFS])
        }
        #expect(outcome == .ready(availableBytes: 100 * gigabyte, route: expectedRoute))
    }

    @Test("An exFAT drive uses a managed sparse image by default and an encrypted image when requested")
    func nonAPFSStrategyFollowsEncryptionChoice() async {
        let probe = FakeProbe(info: volume(filesystem: "exfat", container: nil))
        let outcome = await preflight(probe).evaluate(destination: destination, dataBytes: gigabyte)
        guard case .ready(_, let route) = outcome else {
            Issue.record("expected a ready sparse bundle route, got \(outcome)")
            return
        }
        #expect(route.strategy == .sharedPoolSparseBundle)
        #expect(route.warnings.isEmpty)

        let encrypted = await preflight(probe).evaluate(destination: destination, dataBytes: gigabyte, wantsPerAppEncryption: true)
        guard case .ready(_, let encryptedRoute) = encrypted else {
            Issue.record("expected a ready encrypted route, got \(encrypted)")
            return
        }
        #expect(encryptedRoute.strategy == .encryptedStandaloneSparseBundle)
        #expect(encryptedRoute.reason == .perAppEncryption)
    }

    @Test("Encrypted APFS is refused so data never silently loses its protection")
    func encryptedAPFS() async {
        let probe = FakeProbe(info: volume(encrypted: true))
        let outcome = await preflight(probe).evaluate(destination: destination, dataBytes: gigabyte)
        #expect(outcome == .encrypted)
    }

    @Test("Too little free space is reported with the required and available sizes")
    func insufficientSpace() async {
        let probe = FakeProbe(available: gigabyte)
        let outcome = await preflight(probe).evaluate(destination: destination, dataBytes: 5 * gigabyte)
        #expect(outcome == .insufficientSpace(
            requiredBytes: ContainerVolumeMigrator.requiredFreeBytes(forDataBytes: 5 * gigabyte),
            availableBytes: gigabyte
        ))
    }

    @Test("Unknown data size skips the space check")
    func unknownSizeSkipsSpaceCheck() async {
        let probe = FakeProbe(available: 1)
        let outcome = await MountMigrationPreflight(probe: probe.probe).evaluate(destination: destination, dataBytes: 0)
        #expect(outcome == .ready(availableBytes: 1, route: apfsRoute))
    }

    @Test("Unencrypted APFS with enough space is ready")
    func ready() async {
        let probe = FakeProbe(available: 100 * gigabyte)
        let outcome = await MountMigrationPreflight(probe: probe.probe).evaluate(destination: destination, dataBytes: gigabyte)
        #expect(outcome == .ready(availableBytes: 100 * gigabyte, route: apfsRoute))
    }

    // MARK: 与迁移器路由一致

    @Test("The preflight reads the same storage preferences the migrator routes with")
    func currentConfigurationMirrorsPreferences() {
        // 其他测试套件可能正在改写并恢复这些设置，读到中间状态时重新读一遍再下结论。
        var matches = false
        for _ in 0..<5 {
            matches = Self.sameStorageSettings(.current, as: preferenceSnapshot())
            if matches { break }
        }
        #expect(matches)
    }

    private static func sameStorageSettings(
        _ lhs: MountMigrationPreflight.Configuration,
        as rhs: MountMigrationPreflight.Configuration
    ) -> Bool {
        lhs == rhs
    }

    @Test("Preflight and router agree on APFS, non-APFS disks, and per-app encryption",
          arguments: RouteScenario.all)
    func preflightMatchesRouter(scenario: RouteScenario) async {
        let probe = FakeProbe(info: volume(filesystem: scenario.filesystem, container: scenario.container,
                                           encrypted: scenario.encrypted))
        let preflight = MountMigrationPreflight(
            probe: probe.probe,
            configuration: scenario.configuration
        )
        // 这个路径在磁盘上不存在，预检只能采用假探针给出的格式，结果不依赖运行测试的机器。
        let outcome = await preflight.evaluate(
            destination: URL(fileURLWithPath: "/Volumes/track-g-preflight-\(UUID().uuidString)"),
            dataBytes: gigabyte, wantsPerAppEncryption: scenario.wantsPerAppEncryption)

        let isAPFS = scenario.container != nil
        let expected = BackingEngineRouter().resolve(BackingRouteInput(
            destination: destination,
            fileSystem: isAPFS ? .apfs : BackingEngineRouter.fileSystem(forType: scenario.filesystem),
            dataBytes: gigabyte,
            wantsPerAppEncryption: scenario.wantsPerAppEncryption,
            isClassicModeEnabled: isAPFS ? false : scenario.configuration.isClassicModeEnabled,
            poolPolicy: scenario.configuration.poolPolicy))

        guard case .ready(_, let route) = outcome else {
            #expect(expected.strategy == nil, "\(scenario.name): the router offered \(expected)")
            return
        }
        #expect(route == expected, "\(scenario.name): preflight \(route), router \(expected)")
        #expect(route.strategy?.engineKind == scenario.engine, "\(scenario.name)")
    }

    private func preferenceSnapshot() -> MountMigrationPreflight.Configuration {
        MountMigrationPreflight.Configuration(
            isClassicModeEnabled: MigrationPreferences.isClassicDataMigrationActive,
            poolPolicy: PoolPolicy()
        )
    }

    struct RouteScenario: Sendable {
        let name: String
        var filesystem = "apfs"
        var container: String? = "disk7"
        var encrypted = false
        var wantsPerAppEncryption = false
        var classic = false
        var engine: BackingEngineKind = .apfsSubvolume

        var configuration: MountMigrationPreflight.Configuration {
            MountMigrationPreflight.Configuration(isClassicModeEnabled: classic, poolPolicy: PoolPolicy())
        }

        static let all: [RouteScenario] = [
            RouteScenario(name: "exFAT", filesystem: "exfat", container: nil, engine: .sparseBundle),
            RouteScenario(name: "HFS+", filesystem: "hfs", container: nil, engine: .sparseBundle),
            RouteScenario(name: "NTFS", filesystem: "ntfs", container: nil, engine: .sparseBundle),
            RouteScenario(name: "per-app encryption", wantsPerAppEncryption: true, engine: .sparseBundle),
            RouteScenario(name: "per-app encryption on an encrypted disk",
                          encrypted: true, wantsPerAppEncryption: true, engine: .sparseBundle),
            RouteScenario(name: "APFS stays APFS", engine: .apfsSubvolume),
            RouteScenario(name: "classic mode on APFS", classic: true),
            RouteScenario(name: "classic mode on exFAT", filesystem: "exfat", container: nil, classic: true),
        ]
    }

    // MARK: 引导

    static let blockedOutcomes: [MountMigrationPreflight.Outcome] = [
        .noDestination,
        .destinationUnavailable,
        .notAPFS(filesystem: "exfat"),
        .notAPFS(filesystem: nil),
        .insufficientSpace(requiredBytes: 2_000_000_000, availableBytes: 1_000_000_000)
    ]

    @Test("Only a ready destination offers to migrate", arguments: blockedOutcomes)
    func blockedStatesNeverMigrate(outcome: MountMigrationPreflight.Outcome) {
        let guidance = makeGuidance(outcome)
        #expect(guidance.isReady == false)
        #expect(guidance.actions.contains { $0.kind == .migrate } == false)
        #expect(guidance.actions.isEmpty == false)
        #expect(guidance.intro.contains("%@") == false)
        #expect(guidance.title.contains("%@") == false)
    }

    @Test("A ready destination explains the change and offers one primary action")
    func readyGuidance() {
        let guidance = makeGuidance(.ready(availableBytes: nil, route: apfsRoute))
        #expect(guidance.isReady)
        #expect(guidance.actions.map(\.kind) == [.migrate])
        #expect(guidance.actions.first?.isPrimary == true)
        #expect(guidance.intro.contains("WeChat"))
        // 说盘名，不说用户选的子文件夹名
        #expect(guidance.intro.contains("hano"))
        #expect(guidance.bullets.contains { $0.text.contains("2.5 GB") })
        #expect(guidance.detail?.contains("~/Library/Containers/com.tencent.xinWeChat") == true)
    }

    @Test("Without a known size the ready guidance leaves out the space bullet")
    func readyGuidanceWithoutSize() {
        let guidance = MountMigrationGuidance.make(
            outcome: .ready(availableBytes: nil, route: apfsRoute),
            appName: "WeChat",
            dataSize: nil,
            sourcePath: "~/Library/Containers/com.tencent.xinWeChat",
            destinationPath: destination.path
        )
        #expect(guidance.bullets.contains { $0.icon == "internaldrive" } == false)
    }

    @Test("A sparse bundle route explains the image file and offers encryption as a second choice")
    func sparseBundleGuidance() {
        let guidance = makeGuidance(.ready(availableBytes: nil, route: poolRoute))
        #expect(guidance.isReady)
        #expect(guidance.actions.map(\.kind) == [.migrate, .encryptedMigrate])
        #expect(guidance.bullets.contains { $0.text == "数据保存在外部存储上的独立镜像文件里，按实际大小占用空间，平时不会出现在 Finder 边栏和桌面".localized })
        #expect(guidance.detail?.hasSuffix("挂载迁移".localized + " · " + "APFS 镜像文件".localized) == true)

        let encryptedRoute = BackingRouteDecision(strategy: .encryptedStandaloneSparseBundle, reason: .perAppEncryption)
        let encrypted = makeGuidance(.ready(availableBytes: nil, route: encryptedRoute))
        #expect(encrypted.actions.map(\.kind) == [.migrate])
        #expect(encrypted.bullets.contains { $0.text == "数据保存在外部存储上的独立加密镜像里，没有密码无法读取".localized })
    }

    @Test("Drives that need changes lead with keeping things as they are", arguments: [
        MountMigrationPreflight.Outcome.notAPFS(filesystem: "exfat")
    ])
    func keepAsIsIsTheDefault(outcome: MountMigrationPreflight.Outcome) {
        let guidance = makeGuidance(outcome)
        #expect(guidance.cancelTitle == "保留现状".localized)
        #expect(guidance.actions.allSatisfy { $0.isPrimary == false })
        #expect(guidance.bullets.first?.icon == "checkmark.circle")
        #expect(guidance.actions.contains { if case .openGuide = $0.kind { return true } else { return false } })
    }

    @Test("HFS+ is pointed at lossless conversion, other formats at backup first")
    func conversionAdviceMatchesFormat() {
        let hfs = makeGuidance(.notAPFS(filesystem: "hfs"))
        let exfat = makeGuidance(.notAPFS(filesystem: "exfat"))
        #expect(hfs.bullets.last?.text == "想把这块盘改成 APFS：Mac OS 扩展（HFS+）可以用「磁盘工具」无损转换为 APFS，转换前请先备份".localized)
        #expect(exfat.bullets.last?.text != hfs.bullets.last?.text)
        #expect(exfat.bullets.last?.text.contains("ExFAT") == true)
        #expect(exfat.title.contains("ExFAT"))
    }

    @Test("Guide links point at stable anchors in the APFS page")
    func guideAnchors() {
        let kinds = [makeGuidance(.notAPFS(filesystem: "exfat")), makeGuidance(.encrypted)]
            .flatMap(\.actions).map(\.kind)
        #expect(kinds.contains(.openGuide(page: "storage-guide", anchor: "prepare-apfs")))
        let encrypted = makeGuidance(.encrypted)
        #expect(encrypted.isReady)
        #expect(encrypted.actions.contains { $0.kind == .migrate && $0.isPrimary })
    }

    @Test("The drive is named by its volume, not by the chosen folder")
    func driveNames() {
        #expect(MountMigrationGuidance.driveName(for: "/Volumes/hano/AppPorts") == "hano")
        #expect(MountMigrationGuidance.driveName(for: "/Volumes/My Passport") == "My Passport")
        #expect(MountMigrationGuidance.driveName(for: "/Users/me/External") == "External")
    }

    @Test("Documentation links follow the interface language")
    func documentationLinks() {
        #expect(DocumentationLink.url(page: "storage-guide", anchor: "prepare-apfs", language: "zh-Hans").absoluteString
                == "https://docs-appports.shimoko.com/docs/storage-guide#prepare-apfs")
        #expect(DocumentationLink.url(page: "storage-guide", language: "zh-Hant").absoluteString
                == "https://docs-appports.shimoko.com/zh-Hant/docs/storage-guide")
        // The published site only ships zh-Hans, zh-Hant and en. Any other
        // interface language must fall back to the English edition instead of a
        // locale directory that was never built (which would 404).
        #expect(DocumentationLink.url(page: "datamigrae/operation", language: "ja").absoluteString
                == "https://docs-appports.shimoko.com/en/docs/datamigrae/operation")
        #expect(DocumentationLink.url(page: "storage-capabilities", anchor: "summary", language: "en").absoluteString
                == "https://docs-appports.shimoko.com/en/docs/storage-capabilities#summary")
        #expect(DocumentationLink.url(page: "storage-capabilities", anchor: "summary", language: "zh-Hans").absoluteString
                == "https://docs-appports.shimoko.com/docs/storage-capabilities#summary")
        #expect(DocumentationLink.url(page: "storage-capabilities", anchor: "degraded", language: "zh-Hant").absoluteString
                == "https://docs-appports.shimoko.com/zh-Hant/docs/storage-capabilities#degraded")
        #expect(DocumentationLink.sitePrefix(for: "de-DE") == "en/")
        #expect(DocumentationLink.sitePrefix(for: "zh-Hant-TW") == "zh-Hant/")
        #expect(DocumentationLink.sitePrefix(for: "zh-martian") == "")
        #expect(DocumentationLink.sitePrefix(for: "ru") == "en/")
        #expect(DocumentationLink.sitePrefix(for: "br") == "en/")
        #expect(DocumentationLink.homeURL(language: "zh-Hans").absoluteString == "https://docs-appports.shimoko.com/")
        #expect(DocumentationLink.homeURL(language: "zh-Hant").absoluteString == "https://docs-appports.shimoko.com/zh-Hant")
        #expect(DocumentationLink.homeURL(language: "en").absoluteString == "https://docs-appports.shimoko.com/en")
        #expect(DocumentationLink.homeURL(language: "ja").absoluteString == "https://docs-appports.shimoko.com/en")
    }

    @Test("目标外置盘在线且为非系统根卷的 APFS 时，非容器目录默认优先挂载迁移；非 APFS、掉盘或根卷回退符号链接")
    func dataDirMountPreferenceAdaptsToExternalFilesystem() {
        let apfsProbe = DataDirMountPreference.VolumeProbe(
            pathExists: { _ in true },
            filesystemInfo: { _ in (type: "apfs", mountPoint: "/Volumes/hano") }
        )
        let exfatProbe = DataDirMountPreference.VolumeProbe(
            pathExists: { _ in true },
            filesystemInfo: { _ in (type: "exfat", mountPoint: "/Volumes/USB") }
        )
        let rootProbe = DataDirMountPreference.VolumeProbe(
            pathExists: { _ in true },
            filesystemInfo: { _ in (type: "apfs", mountPoint: "/") }
        )
        let offlineProbe = DataDirMountPreference.VolumeProbe(
            pathExists: { _ in false },
            filesystemInfo: { _ in (type: "apfs", mountPoint: "/") }
        )

        #expect(DataDirMountPreference.prefersMountMigration(for: destination, probe: apfsProbe))
        #expect(!DataDirMountPreference.prefersMountMigration(for: destination, probe: exfatProbe))
        #expect(!DataDirMountPreference.prefersMountMigration(for: destination, probe: rootProbe))
        #expect(!DataDirMountPreference.prefersMountMigration(for: destination, probe: offlineProbe))
        #expect(!DataDirMountPreference.prefersMountMigration(for: nil, probe: apfsProbe))
    }

    @Test("机械硬盘与低速外置盘在预检确认框里给出非阻塞提示，且缓存测速可按卷读取")
    func mechanicalAndSlowDrivesSurfaceGuidanceBullets() async throws {
        let mechanicalInfo = volume(isSolidState: false)
        let slowBenchmark = ExternalDriveSpeedBenchmark.Result(
            writeBytesPerSecond: 28_000_000,
            readBytesPerSecond: 35_000_000,
            sampleBytes: ExternalDriveSpeedBenchmark.localSampleBytes,
            measuredAt: Date()
        )
        let fake = FakeProbe(info: mechanicalInfo, benchmarkResult: slowBenchmark)
        let outcome = await MountMigrationPreflight(probe: fake.probe, configuration: .init()).evaluate(
            destination: destination,
            dataBytes: 1_000_000,
            bundleIdentifier: "com.tencent.xinWeChat"
        )
        guard case .ready(_, let route) = outcome else {
            Issue.record("Expected .ready outcome, got \(outcome)")
            return
        }
        #expect(route.warnings.contains(.mechanicalDrivePerformance))
        #expect(route.warnings.contains(.slowDriveSpeedPerformance))

        let guidance = makeGuidance(outcome)
        #expect(guidance.isReady)
        #expect(guidance.bullets.contains { $0.text == "检测到目标外部存储是机械硬盘（HDD），应用数据的迁移和日常高频读写会明显偏慢，建议使用固态硬盘（SSD）".localized })
        #expect(guidance.bullets.contains { $0.text == "检测到目标外部存储测速偏低，迁移耗时可能较长；建议检查是否使用了 USB 2.0 线材或低速扩展坞".localized })

        // Verify cached benchmark persistence lookup via isolated UserDefaults suite.
        let suiteName = "MountMigrationPreflightTests.Benchmark.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let encoded = try JSONEncoder().encode(["EXTERNAL-UUID": slowBenchmark])
        defaults.set(encoded, forKey: ExternalDriveSpeedBenchmark.persistedDefaultsKey)
        let loaded = ExternalDriveSpeedBenchmark.cachedResult(
            for: destination,
            volumeUUID: "EXTERNAL-UUID",
            defaults: defaults
        )
        #expect(loaded?.writeMBPerSecond == 28)
        #expect(loaded?.readMBPerSecond == 35)
    }

    @Test("预检确认框在提供测速耗时估算时展示时钟条目")
    func readyGuidanceShowsOptionalEstimatedTransferDurationBullet() {
        let route = BackingRouteDecision(strategy: .apfsSubvolume, reason: .defaultAPFS, warnings: [])
        let outcome = MountMigrationPreflight.Outcome.ready(availableBytes: 50_000_000_000, route: route)
        let estimateText = "按上次测速，迁移与校验预计约 3～5 分钟"

        let withEstimate = MountMigrationGuidance.make(
            outcome: outcome,
            appName: "WeChat",
            dataSize: "2.5 GB",
            sourcePath: "~/Library/Containers/com.tencent.xinWeChat",
            destinationPath: destination.path,
            estimatedTransferDurationText: estimateText
        )
        #expect(withEstimate.bullets.contains { $0.icon == "clock" && $0.text == estimateText })

        let withoutEstimate = makeGuidance(outcome)
        #expect(!withoutEstimate.bullets.contains { $0.icon == "clock" })
    }

    // MARK: 辅助

    private func makeGuidance(_ outcome: MountMigrationPreflight.Outcome) -> MountMigrationGuidance {
        MountMigrationGuidance.make(
            outcome: outcome,
            appName: "WeChat",
            dataSize: "2.5 GB",
            sourcePath: "~/Library/Containers/com.tencent.xinWeChat",
            destinationPath: destination.path
        )
    }

    private func volume(
        filesystem: String = "apfs",
        container: String? = "disk7",
        encrypted: Bool = false,
        isSolidState: Bool? = nil
    ) -> DiskUtility.VolumeInfo {
        DiskUtility.VolumeInfo(
            deviceIdentifier: "disk7s1",
            volumeUUID: "EXTERNAL-UUID",
            volumeName: "hano",
            filesystemType: filesystem,
            apfsContainerReference: container,
            mountPoint: "/Volumes/hano",
            isEncrypted: encrypted,
            isSolidState: isSolidState
        )
    }

    private final class FakeProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var queries = 0
        let pathExists: Bool
        let info: DiskUtility.VolumeInfo?
        let available: Int64?
        let fileSystem: BackingDestinationFileSystem?
        let benchmarkResult: ExternalDriveSpeedBenchmark.Result?

        init(
            pathExists: Bool = true,
            info: DiskUtility.VolumeInfo? = DiskUtility.VolumeInfo(
                deviceIdentifier: "disk7s1", volumeUUID: "EXTERNAL-UUID", volumeName: "hano",
                filesystemType: "apfs", apfsContainerReference: "disk7", mountPoint: "/Volumes/hano"
            ),
            available: Int64? = nil,
            fileSystem: BackingDestinationFileSystem? = nil,
            benchmarkResult: ExternalDriveSpeedBenchmark.Result? = nil
        ) {
            self.pathExists = pathExists
            self.info = info
            self.available = available
            self.fileSystem = fileSystem
            self.benchmarkResult = benchmarkResult
        }

        var volumeQueries: Int {
            lock.lock(); defer { lock.unlock() }
            return queries
        }

        var probe: MountMigrationPreflight.Probe {
            MountMigrationPreflight.Probe(
                pathExists: { _ in self.pathExists },
                volumeInfo: { _ in
                    self.lock.lock(); self.queries += 1; self.lock.unlock()
                    return self.info
                },
                availableCapacity: { _ in self.available },
                mountPoint: { _ in "/Volumes/hano" },
                fileSystem: { _ in self.fileSystem },
                benchmarkResult: { _, _ in self.benchmarkResult }
            )
        }
    }
}
