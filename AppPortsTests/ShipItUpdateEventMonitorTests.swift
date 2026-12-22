import Foundation
import XCTest
@testable import AppPorts

final class ShipItUpdateEventMonitorTests: XCTestCase {
    func testAtomicMigrationRecordReplacementTriggersWhileUnrelatedFilesAreIgnored() async throws {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShipIt-record-events-\(UUID().uuidString)")
            .resolvingSymlinksInPath().standardizedFileURL
        let caches = root.appendingPathComponent("Caches")
        let records = root.appendingPathComponent("Records/search.json")
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: records.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: records)
        defer { try? FileManager.default.removeItem(at: root) }
        let count = EventCounter()
        let first = ShipItUpdateEventMonitor(caches: caches, latency: 0.02, watchedFiles: [records]) { count.increment() }
        XCTAssertTrue(first.start(identifiers: []))
        // The newly created watch roots may initially request a state rescan.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let baseline = count.value
        try Data("unrelated".utf8).write(to: records.deletingLastPathComponent().appendingPathComponent("other.json"))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(count.value, baseline)
        first.stop()
        let changed = expectation(description: "Migration record replacement")
        changed.assertForOverFulfill = false
        let monitor = ShipItUpdateEventMonitor(caches: caches, latency: 0.02, watchedFiles: [records]) { changed.fulfill() }
        XCTAssertTrue(monitor.start(identifiers: []))
        defer { monitor.stop() }
        try Data("[{}]".utf8).write(to: records, options: .atomic)
        await fulfillment(of: [changed], timeout: 5)
    }

    private final class EventCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    func testAtomicStateReplacementTriggersAnEvent() async throws {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ShipIt-events-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: caches) }
        let cache = caches.appendingPathComponent("org.appports.fixture.ShipIt")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let state = cache.appendingPathComponent("ShipItState.plist")
        try Data("old state".utf8).write(to: state)
        let changed = expectation(description: "Atomic state replacement")
        changed.assertForOverFulfill = false
        let monitor = ShipItUpdateEventMonitor(caches: caches, latency: 0.02) { changed.fulfill() }
        XCTAssertTrue(monitor.start(identifiers: ["org.appports.fixture"]))
        defer { monitor.stop() }
        try Data("new state".utf8).write(to: state, options: .atomic)
        await fulfillment(of: [changed], timeout: 5)
        XCTAssertEqual(try Data(contentsOf: state), Data("new state".utf8))
    }

    func testChangingIdentifiersAcceptsOnlyTheNewManagedApp() async throws {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ShipIt-events-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: caches) }
        let cache = caches.appendingPathComponent("org.appports.new.ShipIt")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let changed = expectation(description: "Newly managed app")
        changed.assertForOverFulfill = false
        let monitor = ShipItUpdateEventMonitor(caches: caches, latency: 0.02) { changed.fulfill() }
        XCTAssertTrue(monitor.start(identifiers: ["org.appports.old"]))
        XCTAssertTrue(monitor.start(identifiers: ["org.appports.new"]))
        defer { monitor.stop() }
        try Data("state".utf8).write(to: cache.appendingPathComponent("ShipItState.plist"))
        await fulfillment(of: [changed], timeout: 5)
    }

    func testWatchedLocalAppAndHomebrewCaskEventsTriggerWhileUnrelatedEntriesAreIgnored() async throws {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShipIt-extended-events-\(UUID().uuidString)")
            .resolvingSymlinksInPath().standardizedFileURL
        let caches = root.appendingPathComponent("Caches", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let watchedApp = appsDir.appendingPathComponent("Watched.app", isDirectory: true)
        let unrelatedApp = appsDir.appendingPathComponent("Unrelated.app", isDirectory: true)
        let caskroom = root.appendingPathComponent("Caskroom", isDirectory: true)
        let watchedCask = caskroom.appendingPathComponent("watched-cask", isDirectory: true)
        let unrelatedCask = caskroom.appendingPathComponent("other-cask", isDirectory: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: watchedApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unrelatedApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: watchedCask.appendingPathComponent(".metadata"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unrelatedCask.appendingPathComponent(".metadata"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let count = EventCounter()
        let monitor = ShipItUpdateEventMonitor(caches: caches, latency: 0.02) { count.increment() }
        XCTAssertTrue(monitor.start(
            identifiers: [],
            watchedAppPaths: [watchedApp.path],
            homebrewCaskPaths: [watchedCask.path]
        ))
        defer { monitor.stop() }
        try await Task.sleep(nanoseconds: 800_000_000)

        let baseline = count.value
        try Data("ignore".utf8).write(to: unrelatedApp.appendingPathComponent("Contents/Info.plist"))
        try Data("ignore".utf8).write(to: unrelatedCask.appendingPathComponent(".metadata/INSTALL_RECEIPT.json"))
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(count.value, baseline)

        // Updating watched local app Info.plist must trigger.
        try Data("updated".utf8).write(to: watchedApp.appendingPathComponent("Contents/Info.plist"), options: .atomic)
        let appDeadline = Date().addingTimeInterval(5)
        while count.value == baseline && Date() < appDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThan(count.value, baseline)

        // Updating watched Homebrew cask receipt must also trigger.
        let afterApp = count.value
        try Data("{}".utf8).write(to: watchedCask.appendingPathComponent(".metadata/INSTALL_RECEIPT.json"), options: .atomic)
        let caskDeadline = Date().addingTimeInterval(5)
        while count.value == afterApp && Date() < caskDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThan(count.value, afterApp)
    }
}
