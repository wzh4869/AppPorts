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

    func testAppPortsURLSchemeRoundTripAndValidation() throws {
        let appURL = URL(fileURLWithPath: "/Applications/My App.app")
        let cjkFolder = URL(fileURLWithPath: "/Users/example/我的项目")
        let generated = try XCTUnwrap(FinderMigrationServiceProvider.makeMigrationURL(for: [appURL, cjkFolder, appURL]))
        XCTAssertEqual(generated.scheme, "appports")
        XCTAssertEqual(generated.host, "migrate")

        let decoded = FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: generated)
        XCTAssertEqual(decoded.map(\.path), [appURL.path, cjkFolder.path])

        XCTAssertTrue(FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: URL(string: "https://example.com/migrate?path=/Applications/Demo.app")!).isEmpty)
        XCTAssertTrue(FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: URL(string: "appports://other?path=/Applications/Demo.app")!).isEmpty)
        XCTAssertTrue(FinderMigrationServiceProvider.extractFileURLs(fromAppPortsURL: URL(string: "appports://migrate?path=relative/path")!).isEmpty)
    }

    @MainActor
    func testPluginkitEnabledParserHandlesPlusMinusAndEmptyOutput() {
        let id = FinderSyncExtensionController.extensionBundleIdentifier
        XCTAssertTrue(FinderSyncExtensionController.parsePluginkitEnabled(stdout: "+    \(id)(2.7.2)\tUUID\t/Applications/AppPorts.app/Contents/PlugIns/AppPortsFinderSync.appex"))
        XCTAssertFalse(FinderSyncExtensionController.parsePluginkitEnabled(stdout: "-    \(id)(2.7.2)\tUUID\t/Applications/AppPorts.app/Contents/PlugIns/AppPortsFinderSync.appex"))
        XCTAssertFalse(FinderSyncExtensionController.parsePluginkitEnabled(stdout: "     \(id)(2.7.2)"))
        XCTAssertFalse(FinderSyncExtensionController.parsePluginkitEnabled(stdout: ""))
    }

    @MainActor
    func testFinderSyncExtensionControllerToggleFlows() async {
        let id = FinderSyncExtensionController.extensionBundleIdentifier
        let fakeExtURL = URL(fileURLWithPath: "/Applications/AppPorts.app/Contents/PlugIns/AppPortsFinderSync.appex")

        // Case 1: Enable succeeds and reports active.
        actor Recorder {
            var commands: [[String]] = []
            func append(_ args: [String]) { commands.append(args) }
            func all() -> [[String]] { commands }
        }
        let rec = Recorder()
        let controller = FinderSyncExtensionController(
            runner: { args in
                await rec.append(args)
                if args.first == "-m" {
                    let isIgnored = await rec.all().contains { $0 == ["-e", "ignore", "-i", id] }
                    let line = isIgnored ? "-    \(id)(2.7.2)" : "+    \(id)(2.7.2)"
                    return (0, line)
                }
                return (0, "")
            },
            extensionBundleURLProvider: { fakeExtURL }
        )

        controller.setEnabled(true)
        while controller.isUpdating || !controller.isEnabled {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(controller.isEnabled)
        XCTAssertFalse(controller.needsManualApproval)

        controller.setEnabled(false)
        while controller.isUpdating || controller.isEnabled {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(controller.isEnabled)
        XCTAssertFalse(controller.needsManualApproval)

        // Case 2: System refuses auto-enable -> surfaces manual approval guidance.
        let manualController = FinderSyncExtensionController(
            runner: { args in
                if args.first == "-m" { return (0, "-    \(id)(2.7.2)") }
                return (0, "")
            },
            extensionBundleURLProvider: { fakeExtURL }
        )
        manualController.setEnabled(true)
        while manualController.isUpdating || !manualController.needsManualApproval {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(manualController.isEnabled)
        XCTAssertTrue(manualController.needsManualApproval)
    }
}
