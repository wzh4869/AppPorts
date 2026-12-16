import AppKit
import Foundation
import Testing
@testable import AppPorts

struct WelcomeLaunchPolicyTests {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suite = "WelcomeLaunchPolicyTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    @Test("全新用户进入完整五步欢迎引导（含图标选择与外部存储选择）")
    func freshUserGetsFullOnboarding() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let mode = WelcomeLaunchPolicy.presentationMode(defaults: defaults, whatsNewVersion: 1)
        #expect(mode == .fullOnboarding)
        #expect(mode?.steps == [.intro, .appIcon, .boundaryConsensus, .externalStorage, .readiness])
    }

    @Test("已确认过边界共识的升级老用户展示逐页新版本说明")
    func upgradingExistingUserWithBoundaryConsensusGetsWhatsNewPages() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: WelcomeLaunchPolicy.welcomeCompletedDefaultsKey)
        defaults.set(
            WelcomeLaunchPolicy.currentBoundaryConsensusVersion,
            forKey: WelcomeLaunchPolicy.boundaryConsensusVersionDefaultsKey
        )

        #expect(
            WelcomeLaunchPolicy.presentationMode(defaults: defaults, whatsNewVersion: 1, whatsNewPageCount: 4)
                == .upgrade(steps: [.whatsNew(pageIndex: 0), .whatsNew(pageIndex: 1), .whatsNew(pageIndex: 2), .whatsNew(pageIndex: 3)])
        )
    }

    @Test("更早版本跨版本升级的老用户依次展示分页新版本说明与边界共识")
    func upgradingLegacyUserGetsWhatsNewAndBoundaryConsensus() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: WelcomeLaunchPolicy.welcomeCompletedDefaultsKey)

        #expect(
            WelcomeLaunchPolicy.presentationMode(defaults: defaults, whatsNewVersion: 1, whatsNewPageCount: 2)
                == .upgrade(steps: [.whatsNew(pageIndex: 0), .whatsNew(pageIndex: 1), .boundaryConsensus])
        )
    }

    @Test("已看过当前新版本说明但未确认边界共识的老用户仅展示单屏边界共识")
    func upgradingUserWhoSawWhatsNewGetsBoundaryConsensusOnly() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: WelcomeLaunchPolicy.welcomeCompletedDefaultsKey)
        defaults.set(1, forKey: WelcomeLaunchPolicy.whatsNewVersionDefaultsKey)

        #expect(
            WelcomeLaunchPolicy.presentationMode(defaults: defaults, whatsNewVersion: 1, whatsNewPageCount: 4)
                == .upgrade(steps: [.boundaryConsensus])
        )
    }

    @Test("升级老用户确认新版本说明后不再重复弹出，后续版本递增时自动再次触发，且保留 welcomeCompleted 语义")
    func acknowledgingWhatsNewStopsRepromptingUntilNextReleaseRevision() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: WelcomeLaunchPolicy.welcomeCompletedDefaultsKey)
        defaults.set(
            WelcomeLaunchPolicy.currentBoundaryConsensusVersion,
            forKey: WelcomeLaunchPolicy.boundaryConsensusVersionDefaultsKey
        )

        WelcomeLaunchPolicy.recordUpgradeCompleted(
            steps: [.whatsNew(pageIndex: 0), .whatsNew(pageIndex: 1)],
            defaults: defaults,
            whatsNewVersion: 1
        )

        #expect(defaults.bool(forKey: WelcomeView.completionDefaultsKey) == true)
        #expect(defaults.integer(forKey: WelcomeLaunchPolicy.whatsNewVersionDefaultsKey) == 1)
        #expect(WelcomeLaunchPolicy.presentationMode(defaults: defaults, whatsNewVersion: 1, whatsNewPageCount: 4) == nil)
        #expect(
            WelcomeLaunchPolicy.presentationMode(defaults: defaults, whatsNewVersion: 2, whatsNewPageCount: 2)
                == .upgrade(steps: [.whatsNew(pageIndex: 0), .whatsNew(pageIndex: 1)])
        )
    }

    @Test("老用户确认边界共识后不再重复弹出，且保留 welcomeCompleted 语义")
    func acknowledgingBoundaryConsensusKeepsWelcomeCompletedAndStopsReprompting() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: WelcomeLaunchPolicy.welcomeCompletedDefaultsKey)
        WelcomeLaunchPolicy.recordUpgradeCompleted(
            steps: [.whatsNew(pageIndex: 0), .boundaryConsensus],
            defaults: defaults,
            whatsNewVersion: 1
        )

        #expect(defaults.bool(forKey: WelcomeView.completionDefaultsKey) == true)
        #expect(
            defaults.integer(forKey: WelcomeLaunchPolicy.boundaryConsensusVersionDefaultsKey)
                == WelcomeLaunchPolicy.currentBoundaryConsensusVersion
        )
        #expect(defaults.integer(forKey: WelcomeLaunchPolicy.whatsNewVersionDefaultsKey) == 1)
        #expect(WelcomeLaunchPolicy.presentationMode(defaults: defaults, whatsNewVersion: 1, whatsNewPageCount: 4) == nil)
    }

    @Test("新用户走完完整欢迎引导后同时记录欢迎、边界共识与当前新版本说明，并在下次大版本升级时自动看到新版本说明")
    func completingFullOnboardingRecordsAllFlagsAndTriggersOnlyOnFutureRelease() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        WelcomeLaunchPolicy.recordFullOnboardingCompleted(defaults: defaults, whatsNewVersion: 1)

        #expect(defaults.bool(forKey: WelcomeView.completionDefaultsKey) == true)
        #expect(
            defaults.integer(forKey: WelcomeLaunchPolicy.boundaryConsensusVersionDefaultsKey)
                == WelcomeLaunchPolicy.currentBoundaryConsensusVersion
        )
        #expect(defaults.integer(forKey: WelcomeLaunchPolicy.whatsNewVersionDefaultsKey) == 1)
        #expect(WelcomeLaunchPolicy.presentationMode(defaults: defaults, whatsNewVersion: 1, whatsNewPageCount: 4) == nil)
        #expect(
            WelcomeLaunchPolicy.presentationMode(defaults: defaults, whatsNewVersion: 2, whatsNewPageCount: 1)
                == .upgrade(steps: [.whatsNew(pageIndex: 0)])
        )
    }

    @Test("新版本说明配图与视频按语言码精确匹配、基础语言回退与通用回退，缺失时返回 nil")
    func whatsNewImageLoaderResolvesLocalePriorityAndFallback() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhatsNewImageLoaderTests-\(UUID().uuidString)")
        let bundleURL = root.appendingPathComponent("Fixture.bundle")
        let whatsNewDir = bundleURL.appendingPathComponent("Contents/Resources/WhatsNew")
        try FileManager.default.createDirectory(at: whatsNewDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "org.appports.tests.whatsnew",
                "CFBundlePackageType": "BNDL"
            ],
            format: .xml,
            options: 0
        ).write(to: bundleURL.appendingPathComponent("Contents/Info.plist"))

        let pngData = try #require(makeTinyPNGData())
        try pngData.write(to: whatsNewDir.appendingPathComponent("demo_zh-Hans.png"))
        try pngData.write(to: whatsNewDir.appendingPathComponent("demo_en.png"))
        try pngData.write(to: whatsNewDir.appendingPathComponent("demo.png"))
        try Data("stub".utf8).write(to: whatsNewDir.appendingPathComponent("clip_en.mp4"))
        try Data("stub".utf8).write(to: whatsNewDir.appendingPathComponent("clip.mp4"))

        let bundle = try #require(Bundle(url: bundleURL))
        #expect(
            WhatsNewImageLoader.resourceURL(baseName: "demo", language: "zh-Hans", bundle: bundle)?.lastPathComponent
                == "demo_zh-Hans.png"
        )
        #expect(
            WhatsNewImageLoader.resourceURL(baseName: "demo", language: "en-US", bundle: bundle)?.lastPathComponent
                == "demo_en.png"
        )
        #expect(
            WhatsNewImageLoader.resourceURL(baseName: "demo", language: "ja", bundle: bundle)?.lastPathComponent
                == "demo.png"
        )
        #expect(
            WhatsNewImageLoader.image(baseName: "demo", language: "en", bundle: bundle) != nil
        )
        #expect(
            WhatsNewImageLoader.videoURL(baseName: "clip", language: "en-GB", bundle: bundle)?.lastPathComponent
                == "clip_en.mp4"
        )
        #expect(
            WhatsNewImageLoader.videoURL(baseName: "clip", language: "ja", bundle: bundle)?.lastPathComponent
                == "clip.mp4"
        )
        #expect(
            WhatsNewImageLoader.resourceURL(baseName: "missing", language: "zh-Hans", bundle: bundle) == nil
        )
    }

    private func makeTinyPNGData() -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }

    @Test("富文本格式化支持按位置占位符重排并保留链接属性")
    func editorialRichTextSupportsPositionalPlaceholdersAndLinks() {
        let docsURL = URL(string: "https://docs-appports.shimoko.com/")!
        let docsSegment = EditorialRichText.link("文档", destination: docsURL)
        let backupSegment = EditorialRichText.emphasis("备份提醒")

        let rendered = EditorialRichText.format(
            "先看 %2$@，再读 %1$@。",
            segments: [docsSegment, backupSegment]
        )

        #expect(String(rendered.characters) == "先看 备份提醒，再读 文档 ↗。")
        let links = rendered.runs.compactMap(\.link)
        #expect(links == [docsURL])
    }

    @Test("富文本格式化支持顺序占位符并保留链接属性")
    func editorialRichTextSupportsSequentialPlaceholder() {
        let issuesURL = BoundaryConsensusStyle.githubIssuesURL
        let rendered = EditorialRichText.format(
            "欢迎前往 %@ 反馈。",
            segments: [EditorialRichText.link("GitHub Issues", destination: issuesURL)]
        )

        #expect(String(rendered.characters) == "欢迎前往 GitHub Issues ↗ 反馈。")
        let links = rendered.runs.compactMap(\.link)
        #expect(links == [issuesURL])
    }

    @Test("2.7.0 当前新版本说明包含 5 页原生舞台，首页配默认启动页选择且末页配接回通知开关")
    func currentWhatsNewCatalogContainsFivePagesFor270() throws {
        let release = WhatsNewCatalog.current
        #expect(release.revision == 2)
        #expect(release.version == "2.7.0")
        #expect(release.pages.count == 5)

        #expect(release.pages[0].id == "overview-dashboard")
        #expect(release.pages[0].stage == .liveDemo(.overviewDashboard))
        #expect(release.pages[0].control == .defaultLaunchPagePicker)

        #expect(release.pages[1].id == "multi-drive-switching")
        #expect(release.pages[1].stage == .liveDemo(.multiDriveSwitching))
        #expect(release.pages[1].control == .none)

        #expect(release.pages[2].id == "overview-drag-drop")
        #expect(release.pages[2].stage == .liveDemo(.overviewDragDrop))
        #expect(release.pages[2].control == .none)

        #expect(release.pages[3].id == "dual-engine-sparsebundle")
        #expect(release.pages[3].stage == .liveDemo(.dualEngineSparseBundle))
        #expect(release.pages[3].control == .none)

        let lastPage = try #require(release.pages.last)
        #expect(lastPage.id == "plug-unplug-lifecycle")
        #expect(lastPage.stage == .liveDemo(.plugUnplugLifecycle))
        #expect(lastPage.control == .remountNotificationToggle)

        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: WelcomeLaunchPolicy.welcomeCompletedDefaultsKey)
        defaults.set(
            WelcomeLaunchPolicy.currentBoundaryConsensusVersion,
            forKey: WelcomeLaunchPolicy.boundaryConsensusVersionDefaultsKey
        )
        defaults.set(1, forKey: WelcomeLaunchPolicy.whatsNewVersionDefaultsKey)

        #expect(
            WelcomeLaunchPolicy.presentationMode(defaults: defaults)
                == .upgrade(steps: (0..<5).map { .whatsNew(pageIndex: $0) })
        )
    }

    @Test("欢迎页选盘方案 A 默认落到卷根目录下的 AppPorts 文件夹，支持创建与跳过清理")
    func welcomeExternalStorageOptionADefaultsToAppPortsSubfolderAndPersists() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempVolume = FileManager.default.temporaryDirectory
            .appendingPathComponent("WelcomeStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempVolume, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempVolume) }

        let volume = WelcomeExternalStorage.VolumeOption(
            id: tempVolume.standardizedFileURL.path,
            name: "TestSSD",
            mountURL: tempVolume,
            format: .apfs,
            availableBytes: 100_000_000_000,
            totalBytes: 500_000_000_000
        )
        let selection = WelcomeExternalStorage.selection(for: volume)
        #expect(selection.targetURL == tempVolume.standardizedFileURL.appendingPathComponent("AppPorts", isDirectory: true))
        #expect(selection.isCustomFolder == false)
        #expect(selection.volumeID == volume.id)

        try WelcomeExternalStorage.prepareAndPersistSelection(selection, defaults: defaults)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: selection.targetURL.path, isDirectory: &isDir))
        #expect(isDir.boolValue == true)
        #expect(defaults.string(forKey: LaunchReadinessChecker.externalDrivePathKey) == selection.targetURL.path)

        try WelcomeExternalStorage.prepareAndPersistSelection(nil, defaults: defaults)
        #expect(defaults.string(forKey: LaunchReadinessChecker.externalDrivePathKey) == nil)
    }

    @Test("欢迎页外部存储目标路径若被普通文件占用则报错")
    func welcomeExternalStorageRejectsRegularFileTarget() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("WelcomeStorageConflict-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let conflictFile = tempRoot.appendingPathComponent("AppPorts")
        try Data("occupied".utf8).write(to: conflictFile)

        let selection = WelcomeExternalStorage.Selection(
            targetURL: conflictFile,
            displayName: "Conflict",
            format: .exFAT,
            isCustomFolder: false
        )
        #expect(throws: (any Error).self) {
            try WelcomeExternalStorage.prepareAndPersistSelection(selection, defaults: defaults)
        }
        #expect(defaults.string(forKey: LaunchReadinessChecker.externalDrivePathKey) == nil)
    }
}
