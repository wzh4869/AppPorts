import Foundation
import XCTest
@testable import AppPorts

// macOS rewrites /private/var to the /var symlink when standardizing existing
// temporary paths. Exercise a real parent chain like the one on an external disk.
func disposalFixtureRoot() throws -> URL {
    let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
    return cache.appendingPathComponent("AppPortsDisposalTests-\(UUID().uuidString)", isDirectory: true)
}

final class ExternalTrashTargetTests: XCTestCase {
    func testRejectsRootSiblingLinksAndSubstitutionsAfterConfirmation() throws {
        let files = FileManager.default
        let fixture = try disposalFixtureRoot()
        defer { try? files.removeItem(at: fixture) }
        let library = fixture.appendingPathComponent("Library")
        let item = library.appendingPathComponent("Example.app")
        let other = fixture.appendingPathComponent("Library2/Example.app")
        try files.createDirectory(at: item, withIntermediateDirectories: true)
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        XCTAssertThrowsError(try ExternalTrashTarget.capture(library, under: library))
        XCTAssertThrowsError(try ExternalTrashTarget.capture(other, under: library))
        let alias = library.appendingPathComponent("Alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: other.deletingLastPathComponent())
        XCTAssertThrowsError(try ExternalTrashTarget.capture(alias, under: library))
        XCTAssertThrowsError(try ExternalTrashTarget.capture(alias.appendingPathComponent("Example.app"), under: library))

        let target = try ExternalTrashTarget.capture(item, under: library)
        try target.validate()
        let old = library.appendingPathComponent("old")
        try files.moveItem(at: item, to: old)
        try files.createDirectory(at: item, withIntermediateDirectories: false)
        XCTAssertThrowsError(try target.validate())
        try files.removeItem(at: item)
        try files.moveItem(at: old, to: item)
        let moved = fixture.appendingPathComponent("moved")
        try files.moveItem(at: library, to: moved)
        try files.createSymbolicLink(at: library, withDestinationURL: moved)
        XCTAssertThrowsError(try target.validateParent())
        XCTAssertThrowsError(try target.validate())
    }
}
