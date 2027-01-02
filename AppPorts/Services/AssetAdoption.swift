import Darwin
import Foundation

extension PortableAsset {
    // Only the username and volume label can change. Never substitute a suffix alone.
    func matchesOriginal(_ original: String, home: URL) -> Bool {
        let path = URL(fileURLWithPath: original).standardizedFileURL
        if Self.abbreviated(path.path, home: home) == local { return true }
        let parts = path.pathComponents
        guard parts.count > 3, parts[1] == "Users", !parts[2].isEmpty else { return false }
        return "~/" + parts.dropFirst(3).joined(separator: "/") == local
    }

    func checkDataPath(home: URL) throws -> (URL, DataDirType) {
        let local = try localURL(home: home)
        guard let dataType, let type = DataDirType(rawValue: dataType),
              !CustomDirValidator.isSystemProtectedDirectory(local, homeURL: home),
              !local.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }) else { throw AssetError.invalid }
        let path = self.local.lowercased()
        let reserved = ["~/.ssh", "~/.gnupg", "~/library/launchagents", "~/library/keychains",
                        "~/library/application support/appports", "~/library/developer/coresimulator",
                        "~/library/developer/xcode/ios devicesupport"]
        guard !reserved.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { throw AssetError.invalid }
        if kind == .directory && !MigrationPreferences.isClassicDataMigrationActive {
            guard !path.hasPrefix("~/library/containers/"), !path.hasPrefix("~/library/group containers/") else { throw AssetError.invalid }
        }
        return (local, type)
    }
}

struct AssetAdoption {
    let home: URL
    let store: ContainerMountStore
    let apps: AppSearchRecordStore
    let defaults: UserDefaults
    let migration: AppMigrationService

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, store: ContainerMountStore = .shared,
         apps: AppSearchRecordStore = .shared, defaults: UserDefaults = .standard,
         migration: AppMigrationService = AppMigrationService()) {
        self.home = home.standardizedFileURL
        self.store = store
        self.apps = apps
        self.defaults = defaults
        self.migration = migration
    }

    func adopt(_ candidate: AdoptionCandidate, passphrase: String? = nil) async throws {
        try candidate.verifyDisk()
        let asset = candidate.asset
        let local = try asset.localURL(home: home)
        if asset.kind == .application {
            try await linkApplication(candidate, local: local)
            return
        }
        guard OrphanedVolumeAdoption.inspectMountPoint(local) == .adoptable else { throw AssetError.conflict(local.path) }
        let lock = OperationLock(fileURL: store.fileURLForDeletionAuthorization.deletingLastPathComponent().appendingPathComponent("operation.lock"))
        guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else { throw lock.diagnosticFailure(scope: .global) }
        defer { lock.release() }
        try candidate.verifyDisk()
        let (_, type) = try asset.checkDataPath(home: home)
        let safety = DataOperationSafety(homeDirectory: home, store: store)
        try safety.requirePolicy(at: local)
        if asset.kind != .directory { try safety.requireNoOverlap(at: local) }
        try safety.requireNoManagedFileSystemAncestor(at: local)
        try safety.requireToolDirectoryParent(at: local, sourceType: type)
        let configs = try savedConfigs()
        guard !configs.contains(where: { DataPathTopology.overlaps(DataPathTopology.relationship($0.localPath, local.path)) }) else {
            throw AssetError.conflict(local.path)
        }
        let base: URL
        if asset.kind == .directory {
            guard let relative = asset.relativeTarget else { throw AssetError.invalid }
            let target = try PortableAsset.child(relative, of: candidate.root)
            guard DiskUtility.mountedVolumeUUID(at: target) == candidate.diskUUID,
                  !asset.custom || target.lastPathComponent == local.lastPathComponent else { throw AssetError.invalid }
            base = target.deletingLastPathComponent()
            try await DataDirMover(homeDir: home, store: store).adoptPortableLink(asset, local: local, external: target, type: type)
        } else {
            base = candidate.root
            try await ContainerVolumeMigrator(store: store, homeDirectory: home).adoptPortableVolume(candidate, home: home,
                local: local, passphrase: passphrase)
        }
        if asset.custom {
            let new = CustomDirConfig(localPath: local.path, externalBasePath: base.path,
                                      carrier: asset.kind == .directory ? .link : .volume)
            let latest = try savedConfigs()
            guard !latest.contains(where: { DataPathTopology.overlaps(DataPathTopology.relationship($0.localPath, local.path)) }) else {
                throw AssetError.conflict(local.path)
            }
            defaults.set(try JSONEncoder().encode(latest + [new]), forKey: CustomDirConfig.userDefaultsKey)
        }
    }

    private func savedConfigs() throws -> [CustomDirConfig] {
        guard let data = defaults.data(forKey: CustomDirConfig.userDefaultsKey) else { return [] }
        return try JSONDecoder().decode([CustomDirConfig].self, from: data)
    }

    private func linkApplication(_ candidate: AdoptionCandidate, local: URL) async throws {
        let asset = candidate.asset
        guard let relative = asset.relativeTarget,
              try !apps.records().contains(where: { !$0.isRestored && $0.localPath == local.path }) else { throw AssetError.conflict(local.path) }
        let target = try PortableAsset.child(relative, of: candidate.root)
        guard target.lastPathComponent == local.lastPathComponent,
              DiskUtility.mountedVolumeUUID(at: target) == candidate.diskUUID,
              !local.deletingLastPathComponent().pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }) else { throw AssetError.invalid }
        let item = try await Self.application(at: target, bundleID: asset.bundleID)
        let identity = try DataPathIdentity.capture(target)
        try await migration.linkPortableApp(item, at: local, records: apps) {
            try candidate.verifyDisk()
            guard try asset.localURL(home: home).path == local.path,
                  try PortableAsset.child(relative, of: candidate.root).path == target.path,
                  identity.matchesFilesystemObject(try DataPathIdentity.capture(target)) else { throw AssetError.invalid }
            try DataOperationSafety(homeDirectory: home, store: store).requireLocalRestoreParent(at: local)
        }
    }

    static func application(at target: URL, bundleID: String?) async throws -> AppItem {
        let scanner = AppScanner()
        var item = AppItem(name: target.lastPathComponent, path: target, status: AppStatus.unlinked)
        if target.pathExtension.lowercased() == "app" {
            guard let info = await scanner.readInfoPlist(for: target), let actual = info["CFBundleIdentifier"] as? String,
                  !actual.isEmpty, bundleID == nil || actual == bundleID, !AppRunningState.isStubPortalBundle(at: target) else { throw AssetError.invalid }
        } else {
            let apps = await scanner.appBundlesInsideFolderPortal(at: target)
            guard !apps.isEmpty else { throw AssetError.invalid }
            item.isFolder = true
            item.containerKind = .appSuiteFolder
            item.appCount = apps.count
        }
        return item
    }
}
