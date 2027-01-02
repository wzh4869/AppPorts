import Darwin
import Foundation

/// Only the relative description travels. No cleanup rights, passwords or local device numbers.
struct PortableAsset: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case application, directory, volume, image }
    let kind: Kind
    let name: String
    let local: String
    let relativeTarget: String?
    let dataType: String?
    let bundleID: String?
    var volumeUUID: String? = nil
    var volumeName: String? = nil
    var encrypted: Bool? = nil
    var poolID: UUID? = nil
    var owners: Bool? = nil
    var custom: Bool = false
    var id: String { [kind.rawValue, local, volumeUUID ?? relativeTarget ?? ""].joined(separator: "|") }

    func localURL(home: URL) throws -> URL {
        if local.hasPrefix("~/") {
            let path = String(local.dropFirst(2))
            guard kind != .application || path.hasPrefix("Applications/") else { throw AssetError.invalid }
            return try Self.child(path, of: home)
        }
        guard kind == .application, local.hasPrefix("/Applications/") else { throw AssetError.invalid }
        return try Self.child(String(local.dropFirst("/Applications/".count)), of: URL(fileURLWithPath: "/Applications"))
    }

    static func child(_ path: String, of root: URL) throws -> URL {
        let parts = path.components(separatedBy: "/")
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\0") }) else { throw AssetError.invalid }
        var next = root.standardizedFileURL
        for component in parts {
            next.appendPathComponent(component)
            var info = stat()
            if lstat(next.path, &info) == 0 {
                guard info.st_mode & S_IFMT != S_IFLNK else { throw AssetError.conflict(next.path) }
            } else if errno != ENOENT { throw AssetError.conflict(next.path) }
        }
        return next
    }

    static func relative(_ path: String, under root: URL) -> String? {
        let prefix = root.standardizedFileURL.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    static func abbreviated(_ path: String, home: URL) -> String {
        relative(path, under: home).map { "~/" + $0 } ?? path
    }
}

enum AssetError: LocalizedError {
    case invalid, conflict(String), incomplete
    var errorDescription: String? {
        switch self {
        case .invalid: return "无法核实资产清单或磁盘身份。".localized
        case .conflict(let path): return String(format: "已有内容或路径冲突，已跳过 %@".localized, path)
        case .incomplete: return "仍有离线资产或待处理任务，请先检查。".localized
        }
    }
}

struct ManagedAsset: Identifiable, Sendable {
    enum Source: Sendable {
        case application(AppSearchRecord)
        case link(ManagedDataLinkRecord)
        case mount(ContainerMountRecord)
    }
    let source: Source
    let local: URL
    let external: URL
    let name: String
    let custom: Bool
    var id: String { local.path }
    var root: URL { AppMigrationService.volumeRoot(for: external) }
    var dataURL: URL {
        if case .mount = source { return local }
        return external
    }

    func portable(home: URL, root: URL) -> PortableAsset? {
        let path = PortableAsset.abbreviated(local.path, home: home)
        guard path.hasPrefix("~/") || path.hasPrefix("/Applications/") else { return nil }
        let target = PortableAsset.relative(external.path, under: root)
        switch source {
        case .application(let app):
            guard let target else { return nil }
            return .init(kind: .application, name: name, local: path, relativeTarget: target,
                         dataType: nil, bundleID: app.targetBundleIdentifier)
        case .link(let link):
            guard let target else { return nil }
            return .init(kind: .directory, name: name, local: path, relativeTarget: target,
                         dataType: link.dataDirType, bundleID: link.bundleIdentifier, custom: custom)
        case .mount(let mount):
            let image = mount.effectiveBackingEngine == .sparseBundle
            let imagePath = mount.imagePath.flatMap { PortableAsset.relative($0, under: root) }
            guard !image || imagePath != nil else { return nil }
            return .init(kind: image ? .image : .volume, name: name, local: path, relativeTarget: imagePath,
                         dataType: mount.dataDirType, bundleID: mount.bundleIdentifier, volumeUUID: mount.volumeUUID,
                         volumeName: mount.volumeName, encrypted: mount.isEncrypted, poolID: mount.poolID,
                         owners: mount.ownershipPolicy == .owners, custom: custom)
        }
    }
}

struct AssetInventory: Sendable {
    let assets: [ManagedAsset]
    let pending: Int

    static func load(store: ContainerMountStore = .shared, apps: AppSearchRecordStore = .shared,
                     defaults: UserDefaults = .standard, transfers: AppTransferStore = .shared) throws -> Self {
        let inspection = try store.recordsForInspection()
        if let error = inspection.validationError { throw error }
        let custom = Set(CustomDirConfig.loadSavedConfigs(defaults: defaults).map { $0.localURL.path })
        var rows = try apps.records().filter { !$0.isRestored }.map { app in
            ManagedAsset(source: .application(app), local: URL(fileURLWithPath: app.localPath),
                         external: URL(fileURLWithPath: app.externalPath), name: app.name, custom: false)
        }
        rows += inspection.managedLinks.map { link in
            ManagedAsset(source: .link(link), local: URL(fileURLWithPath: link.originalPath),
                         external: URL(fileURLWithPath: link.destinationPath), name: link.appName,
                         custom: custom.contains(link.originalPath))
        }
        rows += inspection.mounts.map { record in
            ManagedAsset(source: .mount(record), local: record.mountPointURL,
                         external: URL(fileURLWithPath: record.externalRootPath), name: record.appName,
                         custom: custom.contains(record.mountPointPath))
        }
        let journal = try transfers.inventory()
        let pending = inspection.cleanups.count + inspection.transfers.count + inspection.preservedMaterials.count
            + journal.records.count + journal.issues.count
        return Self(assets: rows.sorted { $0.id < $1.id }, pending: pending)
    }
}

extension ManagedAsset {
    func verifyOnline() throws {
        switch source {
        case .application(let app):
            guard let uuid = app.volumeUUID, !uuid.isEmpty, Self.matches(external, uuid: uuid),
                  FileManager.default.fileExists(atPath: external.path) else { throw AssetError.invalid }
        case .link(let link):
            guard link.destinationIdentity.matchesFilesystemObject(try DataPathIdentity.capture(external)),
                  DataDirMover.canNormalizeExistingLinkTarget(external) else { throw AssetError.invalid }
        case .mount(let record):
            guard DiskUtility.isMountPoint(local), Self.matches(local, uuid: record.volumeUUID) else { throw AssetError.invalid }
        }
    }

    private static func matches(_ url: URL, uuid: String) -> Bool {
        DiskUtility.mountedVolumeUUID(at: url)?.caseInsensitiveCompare(uuid) == .orderedSame
    }

    func belongsToDisk(uuid: String, disk: DiskUtility) async throws -> Bool {
        switch source {
        case .application, .link:
            try verifyOnline()
            return Self.matches(external, uuid: uuid)
        case .mount(let mount):
            if mount.effectiveBackingEngine == .sparseBundle {
                guard let path = mount.imagePath, let backing = mount.backingVolumeUUID,
                      backing.caseInsensitiveCompare(uuid) == .orderedSame else { return false }
                return Self.matches(URL(fileURLWithPath: path), uuid: uuid)
            }
            let container = try await disk.apfsContainerUUID(containingVolume: uuid)
            return try await disk.apfsVolumeIsPresent(mount.volumeUUID, inContainer: container)
        }
    }
}
