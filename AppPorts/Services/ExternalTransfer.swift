import Foundation

/// A row is only a hint. Bind the actual managed object before offering a destination.
enum ExternalTransferSubject: Sendable {
    case application(AppItem)
    case directory(URL)

    func resolve(store: ContainerMountStore = .shared) throws -> ExternalTransfer {
        switch self {
        case .application(let item):
            let service = AppMigrationService()
            if service.isManagedPortal(at: item.path) {
                var app = item
                app.path = AppScanner().resolveSizeCalculationURL(for: item.path)
                guard app.path.path != item.path.path else { throw DataOperationSafety.Failure.conflict(item.path.path) }
                app.name = app.path.lastPathComponent
                app.bundleURL = nil
                return .application(app, entry: item.path)
            }
            let paths = UserDefaults.standard.stringArray(forKey: "customLocalScanPaths") ?? []
            let entry = service.localDestinationForRestore(of: item, defaultDirectory: URL(fileURLWithPath: "/Applications"),
                additionalDirectories: paths.map { URL(fileURLWithPath: $0) })
            guard service.isManagedPortal(at: entry) else { throw DataOperationSafety.Failure.conflict(entry.path) }
            return .application(item, entry: entry)
        case .directory(let local):
            let path = local.standardizedFileURL.path
            if let record = try store.recordsStrict().first(where: { $0.mountPointPath == path }) {
                return .volume(record)
            }
            guard let link = try store.managedLink(forOriginalPath: path) else {
                throw DataOperationSafety.Failure.conflict(path)
            }
            return .link(link)
        }
    }
}

enum ExternalTransfer: Sendable {
    case application(AppItem, entry: URL)
    case link(ManagedDataLinkRecord)
    case volume(ContainerMountRecord)

    var local: URL {
        switch self {
        case .application(_, let entry): return entry
        case .link(let link): return URL(fileURLWithPath: link.originalPath)
        case .volume(let record): return record.mountPointURL
        }
    }

    var external: URL {
        switch self {
        case .application(let app, _): return app.path
        case .link(let link): return URL(fileURLWithPath: link.destinationPath)
        case .volume(let record): return URL(fileURLWithPath: record.externalRootPath)
        }
    }

    var category: MigrationCategory {
        switch self {
        case .application: return .apps
        case .link(let link): return Self.category(link.dataDirType)
        case .volume(let record): return Self.category(record.dataDirType)
        }
    }

    private static func category(_ type: String) -> MigrationCategory {
        switch DataDirType(rawValue: type) {
        case .dotFolder: return .tools
        case .custom: return .directories
        default: return .appData
        }
    }

    func resources(for target: URL) -> MigrationResources {
        let paths = [local, external, target]
        switch self {
        case .application(let app, _): return .application(paths: paths, appURL: app.displayURL)
        case .link: return MigrationResources(paths: paths, subjectPaths: [local, external])
        case .volume: return MigrationResources(paths: paths, keys: ["apfs-layout"], subjectPaths: [local])
        }
    }

    /// Run inside MigrationTaskCenter after its cross-process lock has been acquired.
    func run(to target: ExternalTransferDisk, from source: ExternalTransferDisk,
             credentials: APFSVolumeEncryption.Credentials?, progress: FileCopier.ProgressHandler?) async throws -> String? {
        try await source.validate()
        try await target.validate(asDestination: true)
        guard source.device != target.device,
              DiskUtility.mountedVolumePath(containing: external) == source.root.path else {
            throw DataOperationSafety.Failure.conflict(external.path)
        }
        let warning: String?
        let base: URL
        let carrier: DirectoryCarrier
        switch self {
        case .application(var app, let entry):
            let root = target.drive.url
            let parent: URL
            if app.isAppStoreApp, app.path.deletingLastPathComponent().path == AppMigrationService.masApplicationsURL(for: app.path).path {
                app.isMASExternal = true
            }
            if app.isMASExternal {
                parent = AppMigrationService.masApplicationsURL(for: root)
            } else if AppSearchExclusionService.isExcluded(app.path) {
                parent = AppSearchExclusionService.library(in: root)
            } else { parent = root }
            let destination = parent.appendingPathComponent(app.path.lastPathComponent)
            return try await AppMigrationService().transferExternal(app: app, localEntry: entry,
                destination: destination, progress: progress).pendingMessage
        case .link(let link):
            let config = CustomDirConfig.loadSavedConfigs().first { $0.localURL.path == local.path }
            base = try Self.destinationBase(for: link, root: target.drive.url, config: config)
            carrier = .link
            warning = try await DataDirMover().transferExternal(link: link, to: base,
                expectedRoot: config == nil ? target.drive.url : nil, progress: progress)
        case .volume(let record):
            base = target.root
            carrier = .volume
            warning = try await ContainerVolumeMigrator(encryption: credentials).transferExternal(
                record: record, to: base, progress: progress)
        }
        do {
            try await updateCustomConfig(carrier: carrier, base: base, store: .shared)
        } catch { return [warning, error.localizedDescription].compactMap { $0 }.joined(separator: "\n") }
        return warning
    }

    @MainActor
    func updateCustomConfig(carrier: DirectoryCarrier, base: URL, store: CustomDirConfigStore) throws {
        if let config = store.configs.first(where: { $0.localURL.path == local.path }) {
            try store.updateCarrier(carrier, externalBasePath: base.path, for: config.id)
        }
    }

    static func destinationBase(for link: ManagedDataLinkRecord, root: URL, config: CustomDirConfig?) throws -> URL {
        if let config {
            guard config.externalDestinationURL.path == link.destinationPath else {
                throw DataOperationSafety.Failure.conflict(config.externalDestinationURL.path)
            }
            try CustomDirValidator.validateExternalBaseDirectory(root)
            let destination = root.appendingPathComponent(config.localURL.lastPathComponent)
            for other in CustomDirConfig.loadSavedConfigs() where other.id != config.id {
                if DataPathTopology.overlaps(DataPathTopology.relationship(other.externalDestinationURL.path, destination.path)) {
                    throw CustomDirValidationError.externalOverlapsManagedDirectory
                }
            }
            return root
        }
        guard let type = DataDirType(rawValue: link.dataDirType),
              let base = ExternalDirectoryNaming.validatedTargetDirectory(for: type, under: root) else {
            throw DataDirError.destinationEscapesRoot(root)
        }
        return base
    }
}

struct ExternalTransferDisk: Sendable {
    let drive: RegisteredExternalDrive
    let root: URL
    let device: String
    let identity: DataPathIdentity

    /// Registration is optional for a new target. Keep the user's chosen subdirectory
    /// when its volume is already registered and still mounted at that path.
    static func destinations(online: [RegisteredExternalDrive], registered: [RegisteredExternalDrive]) -> [RegisteredExternalDrive] {
        online.map { root in
            registered.first { drive in
                !drive.isNetworkShare && (drive.volumeUUID == nil || drive.volumeUUID == root.volumeUUID)
                    && (drive.path == root.path || drive.path.hasPrefix(root.path + "/"))
            } ?? root
        }
    }

    static func connectedDrives() async -> [RegisteredExternalDrive] {
        let roots = AssetDiscovery.externalRoots()
        guard roots.count > 1 else { return [] }
        var devices = Set<String>()
        var drives: [RegisteredExternalDrive] = []
        for root in roots {
            guard !Task.isCancelled else { return [] }
            guard await !DiskEjectionController.shared.suppressesVolumeAccess(at: root),
                  let uuid = DiskUtility.mountedVolumeUUID(at: root)?.uppercased(),
                  let device = await ExternalVolumeCatalog.wholeDiskIdentifier(for: root, runner: ProcessCommandRunner()),
                  !drives.contains(where: { $0.id == uuid }) else { continue }
            devices.insert(device)
            drives.append(.init(id: uuid, path: root.path, displayName: root.lastPathComponent, volumeUUID: uuid))
        }
        return devices.count > 1 ? drives : []
    }

    static func isWritableDestination(_ url: URL) -> Bool {
        var fresh = URL(fileURLWithPath: url.path)
        fresh.removeAllCachedResourceValues()
        return (try? fresh.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == false
            && FileManager.default.isWritableFile(atPath: fresh.path)
    }

    static func inspect(_ drive: RegisteredExternalDrive, asDestination: Bool = false) async throws -> Self {
        let url = drive.url.standardizedFileURL
        guard url.resolvingSymlinksInPath().path == url.path,
              let path = DiskEjectionController.mountedExternalVolumeRoot(for: url), path.hasPrefix("/Volumes/"),
              DiskUtility.mountedVolumePath(containing: url) == path else {
            throw DataOperationSafety.Failure.conflict(url.path)
        }
        let root = URL(fileURLWithPath: path)
        let identity = try DataPathIdentity.capture(url)
        guard !asDestination || isWritableDestination(url),
              drive.volumeUUID == nil || drive.volumeUUID == identity.volumeUUID?.uppercased(),
              SignatureBackupStorage.isPhysicalExternalVolume(root),
              let device = await ExternalVolumeCatalog.wholeDiskIdentifier(for: root, runner: ProcessCommandRunner()) else {
            throw DataOperationSafety.Failure.conflict(url.path)
        }
        return Self(drive: drive, root: root, device: device, identity: identity)
    }

    func validate(asDestination: Bool = false) async throws {
        guard await MainActor.run(body: { !DiskEjectionController.shared.suppressesVolumeAccess(at: drive.url) }) else {
            throw DiskEjectionError.paused
        }
        let current = try await Self.inspect(drive, asDestination: asDestination)
        guard current.root.path == root.path, current.device == device,
              identity.matchesFilesystemObject(current.identity) else { throw DataOperationSafety.Failure.conflict(drive.path) }
    }
}
