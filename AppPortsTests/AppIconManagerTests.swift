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

    func testSelectingEachChoicePersistsPreferenceAndAppliesExpectedOverride() {
        var appliedImages: [NSImage?] = []
        let fallbackIcon = NSImage(size: NSSize(width: 64, height: 64))
        let manager = AppIconManager(
            defaults: defaults,
            bundle: .main,
            appliesInTests: true,
            defaultIconProvider: { fallbackIcon },
            applyImage: { appliedImages.append($0) }
        )

        XCTAssertEqual(manager.selectedChoice, .liquidGlass)

        manager.select(.azure)
        XCTAssertEqual(defaults.string(forKey: AppIconManager.defaultsKey), "azure")
        XCTAssertEqual(manager.selectedChoice, .azure)
        XCTAssertNotNil(appliedImages.last ?? nil)
        XCTAssertEqual(manager.currentIconImage.size, appliedImages.last??.size)

        manager.select(.frost)
        XCTAssertEqual(defaults.string(forKey: AppIconManager.defaultsKey), "frost")
        XCTAssertEqual(manager.selectedChoice, .frost)
        XCTAssertNotNil(appliedImages.last ?? nil)

        manager.select(.classic)
        XCTAssertEqual(defaults.string(forKey: AppIconManager.defaultsKey), "classic")
        XCTAssertEqual(manager.selectedChoice, .classic)
        XCTAssertNotNil(appliedImages.last ?? nil)

        manager.select(.liquidGlass)
        XCTAssertEqual(defaults.string(forKey: AppIconManager.defaultsKey), "liquidGlass")
        XCTAssertEqual(manager.selectedChoice, .liquidGlass)
        XCTAssertEqual(appliedImages.count, 4)
        XCTAssertNil(appliedImages[3])
        XCTAssertTrue(manager.currentIconImage === fallbackIcon)
    }

    func testApplyStoredIconIfNeededRestoresPersistedCustomChoice() {
        defaults.set(AppIconChoice.classic.rawValue, forKey: AppIconManager.defaultsKey)

        var appliedCount = 0
        var lastApplied: NSImage?
        let manager = AppIconManager(
            defaults: defaults,
            bundle: .main,
            appliesInTests: true,
            defaultIconProvider: { NSImage(size: NSSize(width: 64, height: 64)) },
            applyImage: { image in
                appliedCount += 1
                lastApplied = image
            }
        )

        manager.applyStoredIconIfNeeded()
        XCTAssertEqual(manager.selectedChoice, .classic)
        XCTAssertEqual(appliedCount, 1)
        XCTAssertNotNil(lastApplied)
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
}
