import AppKit
import XCTest
@testable import AppPorts

@MainActor
final class AppIconManagerTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.appports.tests.app-icon.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testResolvedChoiceFallsBackToLiquidGlassForMissingAndUnknownValues() {
        XCTAssertEqual(AppIconChoice.resolved(from: nil), .liquidGlass)
        XCTAssertEqual(AppIconChoice.resolved(from: ""), .liquidGlass)
        XCTAssertEqual(AppIconChoice.resolved(from: "unknown-icon"), .liquidGlass)
        XCTAssertEqual(AppIconChoice.resolved(from: "liquidGlass"), .liquidGlass)
        XCTAssertEqual(AppIconChoice.resolved(from: "azure"), .azure)
        XCTAssertEqual(AppIconChoice.resolved(from: "frost"), .frost)
        XCTAssertEqual(AppIconChoice.resolved(from: "classic"), .classic)
    }

    func testBundledCustomIconResourcesExistAndLoadNonEmptyImages() throws {
        XCTAssertNil(AppIconChoice.liquidGlass.resourceName)
        XCTAssertNil(AppIconManager.resourceURL(for: .liquidGlass, in: .main))

        for choice in AppIconChoice.allCases {
            let previewURL = try XCTUnwrap(
                AppIconManager.previewResourceURL(for: choice, in: .main),
                "缺少内嵌预览图标资源: \(choice.rawValue)"
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: previewURL.path))
            let previewImage = try XCTUnwrap(NSImage(contentsOf: previewURL))
            XCTAssertGreaterThan(previewImage.size.width, 0)
            XCTAssertGreaterThan(previewImage.size.height, 0)
        }

        for choice in [AppIconChoice.azure, .frost, .classic] {
            let url = try XCTUnwrap(
                AppIconManager.resourceURL(for: choice, in: .main),
                "缺少内嵌图标资源: \(choice.rawValue)"
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

            let image = try XCTUnwrap(
                AppIconManager.bundledImage(for: choice, in: .main),
                "无法加载内嵌图标图片: \(choice.rawValue)"
            )
            XCTAssertGreaterThan(image.size.width, 0)
            XCTAssertGreaterThan(image.size.height, 0)
        }
    }

    func testSelectingEachChoicePersistsPreferenceAndAppliesExpectedOverride() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsIconTest-\(UUID().uuidString)")
        let fakeAppURL = tempRoot.appendingPathComponent("AppPorts.app")
        try FileManager.default.createDirectory(
            at: fakeAppURL.appendingPathComponent("Contents/Resources/AppIcons"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        for choice in AppIconChoice.allCases {
            let src = try XCTUnwrap(AppIconManager.previewResourceURL(for: choice, in: .main))
            try FileManager.default.copyItem(
                at: src,
                to: fakeAppURL.appendingPathComponent("Contents/Resources/AppIcons/\(src.lastPathComponent)")
            )
        }
        let fakeBundle = try XCTUnwrap(Bundle(url: fakeAppURL))

        var appliedImages: [NSImage?] = []
        var persistedCalls: [(hasImage: Bool, url: URL)] = []
        var dockNotifications: [(choice: AppIconChoice, transientRestore: Bool)] = []
        var simulatedCustomIconOnDisk = false
        let fallbackIcon = NSImage(size: NSSize(width: 64, height: 64))
        let restoredDefaultIcon = NSImage(size: NSSize(width: 128, height: 128))

        let manager = AppIconManager(
            defaults: defaults,
            bundle: fakeBundle,
            appliesInTests: true,
            defaultIconProvider: { fallbackIcon },
            restoredRuntimeDefaultIconProvider: { restoredDefaultIcon },
            applyImage: { appliedImages.append($0) },
            persistBundleIcon: { image, url in
                persistedCalls.append((image != nil, url))
                let marker = url.appendingPathComponent("Icon\r")
                if image != nil {
                    FileManager.default.createFile(atPath: marker.path, contents: Data())
                    simulatedCustomIconOnDisk = true
                } else {
                    try? FileManager.default.removeItem(at: marker)
                    simulatedCustomIconOnDisk = false
                }
                return true
            },
            notifyDockPlugin: { choice, transientRestore in
                dockNotifications.append((choice, transientRestore))
            }
        )

        XCTAssertEqual(manager.selectedChoice, .liquidGlass)
        XCTAssertFalse(manager.bundleIconPersistenceDegraded)

        manager.select(.azure)
        XCTAssertEqual(defaults.string(forKey: AppIconManager.defaultsKey), "azure")
        XCTAssertEqual(manager.selectedChoice, .azure)
        XCTAssertNotNil(appliedImages.last ?? nil)
        XCTAssertTrue(simulatedCustomIconOnDisk)
        XCTAssertEqual(dockNotifications.last?.choice, .azure)
        XCTAssertEqual(dockNotifications.last?.transientRestore, false)
        XCTAssertNotNil(defaults.string(forKey: AppIconManager.persistedBundleMarkerKey))

        manager.select(.frost)
        XCTAssertEqual(defaults.string(forKey: AppIconManager.defaultsKey), "frost")
        XCTAssertEqual(manager.selectedChoice, .frost)
        XCTAssertNotNil(appliedImages.last ?? nil)
        XCTAssertEqual(dockNotifications.last?.choice, .frost)
        XCTAssertEqual(dockNotifications.last?.transientRestore, false)

        manager.select(.classic)
        XCTAssertEqual(defaults.string(forKey: AppIconManager.defaultsKey), "classic")
        XCTAssertEqual(manager.selectedChoice, .classic)
        XCTAssertNotNil(appliedImages.last ?? nil)
        XCTAssertEqual(dockNotifications.last?.choice, .classic)
        XCTAssertEqual(dockNotifications.last?.transientRestore, false)

        manager.select(.liquidGlass)
        XCTAssertEqual(defaults.string(forKey: AppIconManager.defaultsKey), "liquidGlass")
        XCTAssertEqual(manager.selectedChoice, .liquidGlass)
        XCTAssertEqual(appliedImages.count, 4)
        XCTAssertTrue(appliedImages[3] === restoredDefaultIcon)
        XCTAssertFalse(simulatedCustomIconOnDisk)
        XCTAssertEqual(persistedCalls.last?.hasImage, false)
        XCTAssertNil(defaults.string(forKey: AppIconManager.persistedBundleMarkerKey))
        XCTAssertEqual(dockNotifications.map(\.choice), [.azure, .frost, .classic, .liquidGlass])
        XCTAssertEqual(dockNotifications.map(\.transientRestore), [false, false, false, true])
        XCTAssertGreaterThan(manager.currentIconImage.size.width, fallbackIcon.size.width)
    }

    func testApplyStoredIconIfNeededRestoresPersistedCustomChoiceAndRepairsMissingBundleIcon() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsIconRestore-\(UUID().uuidString)")
        let fakeAppURL = tempRoot.appendingPathComponent("AppPorts.app")
        try FileManager.default.createDirectory(
            at: fakeAppURL.appendingPathComponent("Contents/Resources/AppIcons"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let classicSrc = try XCTUnwrap(AppIconManager.resourceURL(for: .classic, in: .main))
        try FileManager.default.copyItem(
            at: classicSrc,
            to: fakeAppURL.appendingPathComponent("Contents/Resources/AppIcons/\(classicSrc.lastPathComponent)")
        )
        let fakeBundle = try XCTUnwrap(Bundle(url: fakeAppURL))

        defaults.set(AppIconChoice.classic.rawValue, forKey: AppIconManager.defaultsKey)

        var appliedCount = 0
        var persistedCount = 0
        var lastApplied: NSImage?
        var lastNotified: AppIconChoice?
        let manager = AppIconManager(
            defaults: defaults,
            bundle: fakeBundle,
            appliesInTests: true,
            defaultIconProvider: { NSImage(size: NSSize(width: 64, height: 64)) },
            applyImage: { image in
                appliedCount += 1
                lastApplied = image
            },
            persistBundleIcon: { image, url in
                persistedCount += 1
                if image != nil {
                    FileManager.default.createFile(atPath: url.appendingPathComponent("Icon\r").path, contents: Data())
                }
                return true
            },
            notifyDockPlugin: { choice, _ in lastNotified = choice }
        )

        manager.applyStoredIconIfNeeded()
        XCTAssertEqual(manager.selectedChoice, .classic)
        XCTAssertEqual(appliedCount, 1)
        XCTAssertEqual(persistedCount, 1)
        XCTAssertNotNil(lastApplied)
        XCTAssertEqual(lastNotified, .classic)

        // Second launch with unchanged bundle and existing Icon\r skips redundant disk rewrite.
        manager.applyStoredIconIfNeeded()
        XCTAssertEqual(persistedCount, 1)
    }

    func testReadOnlyBundleMarksDegradedStateWhileKeepingRuntimeSwitch() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsIconReadOnly-\(UUID().uuidString)")
        let fakeAppURL = tempRoot.appendingPathComponent("AppPorts.app")
        try FileManager.default.createDirectory(
            at: fakeAppURL.appendingPathComponent("Contents/Resources/AppIcons"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let azureSrc = try XCTUnwrap(AppIconManager.resourceURL(for: .azure, in: .main))
        try FileManager.default.copyItem(
            at: azureSrc,
            to: fakeAppURL.appendingPathComponent("Contents/Resources/AppIcons/\(azureSrc.lastPathComponent)")
        )
        let fakeBundle = try XCTUnwrap(Bundle(url: fakeAppURL))

        var runtimeApplied: NSImage?
        let manager = AppIconManager(
            defaults: defaults,
            bundle: fakeBundle,
            appliesInTests: true,
            defaultIconProvider: { NSImage(size: NSSize(width: 64, height: 64)) },
            applyImage: { runtimeApplied = $0 },
            persistBundleIcon: { _, _ in false },
            notifyDockPlugin: { _, _ in }
        )

        manager.select(.azure)
        XCTAssertEqual(manager.selectedChoice, .azure)
        XCTAssertNotNil(runtimeApplied)
        XCTAssertTrue(manager.bundleIconPersistenceDegraded)
    }

    func testBundledDockTilePluginExistsAndConformsToProtocol() throws {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSDockTilePlugIn") as? String, "DockTilePlugin.plugin")
        let pluginURL = try XCTUnwrap(Bundle.main.builtInPlugInsURL?.appendingPathComponent("DockTilePlugin.plugin"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pluginURL.path))
        let pluginBundle = try XCTUnwrap(Bundle(url: pluginURL))
        let principalClass: AnyClass = try XCTUnwrap(pluginBundle.principalClass)
        XCTAssertTrue(principalClass.conforms(to: NSDockTilePlugIn.self))
    }

    func testApplyWorkspaceBundleIconWritesAndClearsCustomFinderIconOnTemporaryApp() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsWorkspaceIcon-\(UUID().uuidString)")
        let tempApp = tempRoot.appendingPathComponent("Synthetic.app")
        try FileManager.default.createDirectory(at: tempApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        XCTAssertFalse(AppIconManager.hasCustomFinderIcon(at: tempApp))
        let icon = try XCTUnwrap(AppIconManager.bundledImage(for: .azure, in: .main))
        XCTAssertTrue(AppIconManager.applyWorkspaceBundleIcon(icon, to: tempApp))
        XCTAssertTrue(AppIconManager.hasCustomFinderIcon(at: tempApp))

        XCTAssertTrue(AppIconManager.applyWorkspaceBundleIcon(nil, to: tempApp))
        XCTAssertFalse(AppIconManager.hasCustomFinderIcon(at: tempApp))
    }

    func testDefaultTestHostGuardSkipsApplyingToApplication() {
        var appliedCount = 0
        let manager = AppIconManager(
            defaults: defaults,
            bundle: .main,
            appliesInTests: false,
            defaultIconProvider: { NSImage(size: NSSize(width: 64, height: 64)) },
            applyImage: { _ in appliedCount += 1 }
        )

        manager.applyStoredIconIfNeeded()
        manager.select(.azure)

        XCTAssertEqual(manager.selectedChoice, .azure)
        XCTAssertEqual(defaults.string(forKey: AppIconManager.defaultsKey), "azure")
        XCTAssertEqual(appliedCount, 0)
    }

    func testSwitchingBackToLiquidGlassClearsBundleIconBeforeResettingApplicationIconImage() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsIconOrder-\(UUID().uuidString)")
        let fakeAppURL = tempRoot.appendingPathComponent("AppPorts.app")
        try FileManager.default.createDirectory(
            at: fakeAppURL.appendingPathComponent("Contents/Resources/AppIcons"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        for choice in AppIconChoice.allCases {
            let src = try XCTUnwrap(AppIconManager.previewResourceURL(for: choice, in: .main))
            try FileManager.default.copyItem(
                at: src,
                to: fakeAppURL.appendingPathComponent("Contents/Resources/AppIcons/\(src.lastPathComponent)")
            )
        }
        let fakeBundle = try XCTUnwrap(Bundle(url: fakeAppURL))

        var events: [String] = []
        var customIconPresentWhenRestoredIconRead: Bool?
        var customIconPresentWhenApplyCalled: Bool?
        let restoredLiquidGlassIcon = NSImage(size: NSSize(width: 256, height: 256))
        let manager = AppIconManager(
            defaults: defaults,
            bundle: fakeBundle,
            appliesInTests: true,
            defaultIconProvider: { NSImage(size: NSSize(width: 64, height: 64)) },
            restoredRuntimeDefaultIconProvider: {
                customIconPresentWhenRestoredIconRead = AppIconManager.hasCustomFinderIcon(at: fakeAppURL)
                events.append("readRestoredDefault")
                return restoredLiquidGlassIcon
            },
            applyImage: { image in
                if image === restoredLiquidGlassIcon {
                    customIconPresentWhenApplyCalled = AppIconManager.hasCustomFinderIcon(at: fakeAppURL)
                    events.append("applyImage:restoredDefault")
                } else if image == nil {
                    customIconPresentWhenApplyCalled = AppIconManager.hasCustomFinderIcon(at: fakeAppURL)
                    events.append("applyImage:nil")
                } else {
                    events.append("applyImage:custom")
                }
            },
            persistBundleIcon: { image, url in
                let marker = url.appendingPathComponent("Icon\r")
                if image != nil {
                    FileManager.default.createFile(atPath: marker.path, contents: Data())
                    events.append("persist:custom")
                } else {
                    try? FileManager.default.removeItem(at: marker)
                    events.append("persist:nil")
                }
                return true
            },
            notifyDockPlugin: { choice, transientRestore in
                events.append("notify:\(choice.rawValue):\(transientRestore)")
            }
        )

        manager.select(.frost)
        events.removeAll()

        manager.select(.liquidGlass)
        XCTAssertEqual(customIconPresentWhenRestoredIconRead, false)
        XCTAssertEqual(customIconPresentWhenApplyCalled, false)
        XCTAssertEqual(events, ["persist:nil", "readRestoredDefault", "applyImage:restoredDefault", "notify:liquidGlass:true"])

        // Re-selecting liquidGlass while already clean does not trigger a transient cover.
        events.removeAll()
        manager.select(.liquidGlass)
        XCTAssertEqual(events, ["applyImage:nil", "notify:liquidGlass:false"])

        // Cold startup recovery clears stale Icon\r before resetting applicationIconImage to nil
        // and notifies DockTilePlugin with transientRestore=false to relinquish native dynamic compositing.
        FileManager.default.createFile(atPath: fakeAppURL.appendingPathComponent("Icon\r").path, contents: Data())
        defaults.set("stale-marker", forKey: AppIconManager.persistedBundleMarkerKey)
        events.removeAll()
        customIconPresentWhenApplyCalled = nil

        manager.applyStoredIconIfNeeded()
        XCTAssertEqual(customIconPresentWhenApplyCalled, false)
        XCTAssertEqual(events, ["persist:nil", "applyImage:nil", "notify:liquidGlass:false"])
    }

    func testLiveRestoredDefaultIconPreservesHighResolutionSize() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsIconHiRes-\(UUID().uuidString)")
        let fakeAppURL = tempRoot.appendingPathComponent("Synthetic.app")
        try FileManager.default.createDirectory(at: fakeAppURL.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fakeBundle = try XCTUnwrap(Bundle(url: fakeAppURL))
        let restoredIcon = try XCTUnwrap(AppIconManager.liveRestoredDefaultIcon(for: fakeBundle))
        XCTAssertGreaterThanOrEqual(restoredIcon.size.width, 512)
        XCTAssertGreaterThanOrEqual(restoredIcon.size.height, 512)

        let cgImage = try XCTUnwrap(restoredIcon.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertGreaterThanOrEqual(cgImage.width, 512)
        XCTAssertGreaterThanOrEqual(cgImage.height, 512)

        FileManager.default.createFile(atPath: fakeAppURL.appendingPathComponent("Icon\r").path, contents: Data())
        XCTAssertNil(AppIconManager.liveRestoredDefaultIcon(for: fakeBundle))
    }

    func testMissingCustomIconResourceDoesNotCacheFallbackIntoOverride() throws {
        let suite = "AppIconManagerMissingResource-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsMissingIcon-\(UUID().uuidString)")
        let fakeAppURL = tempRoot.appendingPathComponent("MissingIcons.app")
        try FileManager.default.createDirectory(at: fakeAppURL.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fakeBundle = try XCTUnwrap(Bundle(url: fakeAppURL))
        defaults.set(AppIconChoice.azure.rawValue, forKey: AppIconManager.defaultsKey)

        var appliedOverrides: [NSImage?] = []
        var persistedImages: [NSImage?] = []
        let fallbackMarker = NSImage(size: NSSize(width: 64, height: 64))

        let manager = AppIconManager(
            defaults: defaults,
            bundle: fakeBundle,
            appliesInTests: true,
            defaultIconProvider: { fallbackMarker },
            applyImage: { appliedOverrides.append($0) },
            persistBundleIcon: { image, _ in
                persistedImages.append(image)
                return true
            },
            notifyDockPlugin: { _, _ in }
        )

        // Previewing a missing custom icon returns the fallback without poisoning `imageCache`.
        _ = manager.previewImage(for: .azure)
        _ = manager.previewImage(for: .frost)

        manager.applyStoredIconIfNeeded()
        manager.select(.frost)

        XCTAssertEqual(appliedOverrides.count, 2)
        XCTAssertTrue(appliedOverrides.allSatisfy { $0 == nil }, "Missing custom icon must apply nil override instead of cached fallback")
        XCTAssertTrue(persistedImages.isEmpty, "Missing custom icon must not persist fallback image onto .app/Icon\\r")
    }
}
