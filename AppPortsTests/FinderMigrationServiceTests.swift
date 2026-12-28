import AppKit
import XCTest
@testable import AppPorts

final class FinderMigrationServiceTests: XCTestCase {
    func testExtractFileURLsSupportsFileURLsAndDeduplicates() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let appURL = URL(fileURLWithPath: "/Applications/Demo.app")
        let folderURL = URL(fileURLWithPath: "/Users/example/Projects")
        pasteboard.clearContents()
        pasteboard.writeObjects([appURL as NSURL, folderURL as NSURL, appURL as NSURL])

        let extracted = FinderMigrationServiceProvider.extractFileURLs(from: pasteboard)
        XCTAssertEqual(extracted.map(\.path), [appURL.path, folderURL.path])
    }

    func testExtractFileURLsSupportsLegacyFilenamesPasteboardType() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        pasteboard.declareTypes([FinderMigrationServiceProvider.legacyFilenamesPasteboardType], owner: nil)
        pasteboard.setPropertyList(
            ["/Users/example/Projects", "/Users/example/ExtraFolder", "/Users/example/Projects"],
            forType: FinderMigrationServiceProvider.legacyFilenamesPasteboardType
        )

        let extracted = FinderMigrationServiceProvider.extractFileURLs(from: pasteboard)
        XCTAssertEqual(extracted.map(\.path), ["/Users/example/Projects", "/Users/example/ExtraFolder"])
    }

    func testExtractFileURLsReturnsEmptyForEmptyPasteboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()

        XCTAssertTrue(FinderMigrationServiceProvider.extractFileURLs(from: pasteboard).isEmpty)
    }

    @MainActor
    func testPendingFinderMigrationStoreDeduplicatesAndConsumesInOrder() {
        let store = PendingFinderMigrationStore.shared
        _ = store.consume()

        let first = URL(fileURLWithPath: "/Applications/One.app")
        let second = URL(fileURLWithPath: "/Users/example/Data")
        store.enqueue([first, second, first])
        store.enqueue([second, URL(fileURLWithPath: "/Applications/Two.app")])

        let consumed = store.consume()
        XCTAssertEqual(consumed.map(\.path), [first.path, second.path, "/Applications/Two.app"])
        XCTAssertTrue(store.consume().isEmpty)
    }
}
