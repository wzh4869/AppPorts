import Darwin
import Foundation
import Testing
@testable import AppPorts

struct CustomDirectoryDisposalTests {
    @MainActor
    @Test func configurationRemovalIsBoundToTheConfirmedEntry() throws {
        let suite = "AppPortsDisposal-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = CustomDirConfig(localPath: "/Home/Reports", externalBasePath: "/External")
        let other = CustomDirConfig(localPath: "/Home/Notes", externalBasePath: "/External")
        defaults.set(try JSONEncoder().encode([config, other]), forKey: CustomDirConfig.userDefaultsKey)
        let store = CustomDirConfigStore(defaults: defaults)
        var stale = config
        stale.externalBasePath = "/Previous"
        #expect(throws: ExternalDisposalError.self) { try store.remove(id: config.id, matching: stale) }
        #expect(store.configs == [config, other])
        try store.remove(id: config.id, matching: config)
        #expect(store.configs == [other])
        #expect(CustomDirConfig.loadSavedConfigs(defaults: defaults) == [other])
    }

    private struct Fixture {
        let root: URL
        let home: URL
        let store: ContainerMountStore
        let config: CustomDirConfig
        var local: URL { config.localURL }
        var external: URL { config.externalDestinationURL }
        var trashed: URL { root.appendingPathComponent("Trash/Trashed") }

        init() throws {
            root = try disposalFixtureRoot()
            home = root.appendingPathComponent("Home")
            store = ContainerMountStore(fileURL: root.appendingPathComponent("records.plist"))
            config = CustomDirConfig(localPath: home.appendingPathComponent("Projects/Reports").path,
                                     externalBasePath: root.appendingPathComponent("External").path)
            try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: config.externalBaseURL, withIntermediateDirectories: true)
            // Without Full Disk Access, macOS allows moving items in and out of the Trash but not reading it.
            try FileManager.default.createDirectory(at: trashed.deletingLastPathComponent(), withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o300])
        }

        enum Origin { case adopted, migrated, retainedBackup }

        func disconnect(_ origin: Origin = .adopted) async throws {
            let mover = DataDirMover(homeDir: home, store: store, runner: SyntheticNoWritersRunner())
            let source = origin == .adopted ? external : local
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            try Data("user data".utf8).write(to: source.appendingPathComponent("payload"))
            let item = DataDirItem(name: "Reports", path: local, type: .custom, priority: .optional, description: "")
            switch origin {
            case .adopted:
                try await mover.createLink(localPath: local, externalPath: external)
            case .migrated:
                let result = try await mover.migrateAndComplete(item: item, to: config.externalBaseURL, progressHandler: nil)
                #expect(result.cleanupWarning == nil)
            case .retainedBackup:
                try await mover.migrate(item: item, to: config.externalBaseURL, progressHandler: nil)
            }
            try FileManager.default.removeItem(at: local)
        }

        func prepare(using alternate: ContainerMountStore? = nil,
                     runner: any ShellCommandRunning = SyntheticNoWritersRunner(),
                     failTrash: Bool = false) throws -> CustomDirectoryDisposal {
            let safety = DataOperationSafety(homeDirectory: home, store: alternate ?? store, runner: runner)
            return try CustomDirectoryDisposal.prepare(config, safety: safety, configurations: { [config] in [config] }) { [trashed] target in
                if failTrash { throw POSIXError(.EACCES) }
                try FileManager.default.moveItem(at: target.url, to: trashed)
                return trashed
            }
        }

        func cleanup() {
            _ = chmod(trashed.deletingLastPathComponent().path, 0o700)
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func movesOnlyConfirmedTreeAndReleasesIndex() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try await fixture.disconnect(.migrated)
        let plan = try fixture.prepare()
        try await plan.execute()
        #expect(try fixture.store.managedLinks().isEmpty)
        #expect(try String(contentsOf: fixture.trashed.appendingPathComponent("payload")) == "user data")
        #expect(!FileManager.default.fileExists(atPath: fixture.external.path))
        await #expect(throws: (any Error).self) { try await plan.execute() }
    }

    @Test func rejectsUnmanagedDirectoryAndMissingMarker() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try await fixture.disconnect()
        let empty = ContainerMountStore(fileURL: fixture.root.appendingPathComponent("empty.plist"))
        #expect(throws: ExternalDisposalError.self) { try fixture.prepare(using: empty) }
        try FileManager.default.removeItem(at: fixture.external.appendingPathComponent(".appports-link-metadata.plist"))
        #expect(throws: ExternalDisposalError.self) { try fixture.prepare() }
        #expect(try fixture.store.managedLinks().count == 1)
    }

    @Test func blocksRetainedMigrationBackup() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try await fixture.disconnect(.retainedBackup)
        #expect(throws: DataOperationSafety.Failure.self) { try fixture.prepare() }
        let backup = try #require(try fixture.store.transfers().first?.backupPath)
        #expect(FileManager.default.fileExists(atPath: backup))
        #expect(FileManager.default.fileExists(atPath: fixture.external.path))
    }

    @Test(arguments: ["local", "dangling", "external", "parent"])
    func rejectsChangesDuringConfirmation(change: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try await fixture.disconnect()
        let plan = try fixture.prepare()
        let manager = FileManager.default
        switch change {
        case "local":
            try manager.createDirectory(at: fixture.local, withIntermediateDirectories: false)
        case "dangling":
            try manager.createSymbolicLink(at: fixture.local, withDestinationURL: fixture.root.appendingPathComponent("absent"))
        case "external":
            try manager.moveItem(at: fixture.external, to: fixture.root.appendingPathComponent("prior"))
            try manager.createDirectory(at: fixture.external, withIntermediateDirectories: false)
        default:
            let parent = fixture.local.deletingLastPathComponent()
            try manager.moveItem(at: parent, to: fixture.root.appendingPathComponent("prior"))
            try manager.createDirectory(at: parent, withIntermediateDirectories: false)
        }
        await #expect(throws: (any Error).self) { try await plan.execute() }
        #expect(try fixture.store.managedLinks().count == 1)
        #expect(manager.fileExists(atPath: fixture.external.path))
        #expect(!manager.fileExists(atPath: fixture.trashed.path))
    }

    private struct BusyRunner: ShellCommandRunning {
        let file: URL

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            ShellCommandResult(status: 0, standardOutput: Data("p999999\ncWriter\nf3\naw\nn\(file.path)\n".utf8),
                               standardError: Data(), timedOut: false)
        }
    }

    @Test func writerAndTrashFailurePreserveLinkAndReleaseLock() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try await fixture.disconnect()
        let busy = try fixture.prepare(runner: BusyRunner(file: fixture.external.appendingPathComponent("payload")))
        await #expect(throws: DataOperationSafety.Failure.self) { try await busy.execute() }
        let blocked = try fixture.prepare(failTrash: true)
        await #expect(throws: POSIXError.self) { try await blocked.execute() }
        #expect(try fixture.store.managedLinks().count == 1)
        #expect(FileManager.default.fileExists(atPath: fixture.external.path))
        #expect(!OperationLock.isCurrentlyHeld(fileURL: fixture.root.appendingPathComponent("operation.lock")))
    }

    @Test func failedIndexWriteMovesOriginalBackExclusively() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try await fixture.disconnect()
        let failing = ContainerMountStore(fileURL: fixture.store.fileURLForDeletionAuthorization) { _, _ in
            throw POSIXError(.ENOSPC)
        }
        let plan = try fixture.prepare(using: failing)
        await #expect(throws: POSIXError.self) { try await plan.execute() }
        #expect(try fixture.store.managedLinks().count == 1)
        #expect(try String(contentsOf: fixture.external.appendingPathComponent("payload")) == "user data")
        #expect(!FileManager.default.fileExists(atPath: fixture.trashed.path))
    }
}
