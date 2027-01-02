import Darwin
import Foundation

struct DetachedExternalCache: Identifiable, Equatable, Sendable {
    enum Reason: Equatable, Hashable, Sendable {
        case localEntryMissing
        case localRecreatedAsDirectory
        case localRelinkedElsewhere
    }

    let id: String
    let name: String
    let dataDirType: DataDirType
    let externalURL: URL
    let localURL: URL
    let driveURL: URL
    let driveName: String
    let reason: Reason
    let sizeBytes: Int64
    let managedLink: ManagedDataLinkRecord?

    var reasonText: String {
        switch reason {
        case .localEntryMissing:
            return "本地入口已被清理".localized
        case .localRecreatedAsDirectory:
            return "本地已重建新缓存".localized
        case .localRelinkedElsewhere:
            return "本地链接已指向其他位置".localized
        }
    }
}

enum DetachedCacheCleaner {
    static let eligibleTypes: Set<DataDirType> = [.caches, .httpStorages, .logs, .savedState]
    private static let metadataFileName = ".appports-link-metadata.plist"
    private static let managedIdentifier = "com.shimoko.AppPorts"
    private static let maxMetadataBytes = 64 * 1024

    static func localParentDirectory(for type: DataDirType, homeDir: URL) -> URL? {
        let library = homeDir.standardizedFileURL.appendingPathComponent("Library", isDirectory: true)
        switch type {
        case .caches: return library.appendingPathComponent("Caches", isDirectory: true)
        case .httpStorages: return library.appendingPathComponent("HTTPStorages", isDirectory: true)
        case .logs: return library.appendingPathComponent("Logs", isDirectory: true)
        case .savedState: return library.appendingPathComponent("Saved Application State", isDirectory: true)
        default: return nil
        }
    }

    /// Classifies the current local entry relative to a known external cache directory.
    /// Returns `nil` when the local entry is actively wired to `externalURL` or cannot be inspected safely.
    static func classifyLocalState(
        localURL: URL,
        externalURL: URL,
        isMountPoint: (URL) -> Bool = { DiskUtility.isMountPoint($0) }
    ) -> DetachedExternalCache.Reason? {
        let localPath = localURL.standardizedFileURL.path
        var info = stat()
        if lstat(localPath, &info) != 0 {
            return errno == ENOENT ? .localEntryMissing : nil
        }
        let kind = info.st_mode & S_IFMT
        if kind == S_IFLNK {
            let resolved = localURL.resolvingSymlinksInPath().standardizedFileURL
            if matchesSameDirectory(resolved, externalURL) {
                return nil
            }
            return .localRelinkedElsewhere
        }
        if kind == S_IFDIR {
            if isMountPoint(localURL) {
                return nil
            }
            return .localRecreatedAsDirectory
        }
        return nil
    }

    static func collectLiveClaimedPaths(
        appTransferStore: AppTransferStore = .shared,
        mountStore: ContainerMountStore = .shared
    ) throws -> Set<String> {
        let appTransfers = try appTransferStore.inventory()
        let inspection = try mountStore.recordsForInspection()
        let updateBackups = try ShipItUpdateRecovery().retainedBackups(requireOnlinePresence: false)
        let updateAttentions = try ShipItUpdateRecovery().attentionSummaries()
        let sigMaterials = try SignatureHistoryStore(backupDirectoryURL: CodeSigner.defaultBackupDirectoryURL).materials()
        var claimed = OverviewDashboardModel.collectClaimedRetainedPaths(
            appTransfers: appTransfers,
            inspection: inspection,
            updateBackups: updateBackups,
            updateAttentions: updateAttentions,
            signatureMaterials: sigMaterials
        )
        for mount in inspection.mounts {
            // Do NOT claim `mount.externalRootPath`: it is the shared drive/library root
            // (e.g. `/Volumes/hano` or `/Volumes/hano/appdisks`), so claiming it would suppress
            // every detached cache beneath that disk via ancestor/descendant overlap checks.
            for raw in [mount.mountPointPath, mount.imagePath] {
                guard let raw, !raw.isEmpty else { continue }
                let normalized = DiskEjectionController.standardizedPath(raw)
                if !normalized.isEmpty {
                    claimed.insert(normalized)
                }
            }
        }
        return claimed
    }

    static func scan(
        drives: [RegisteredExternalDrive],
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        store: ContainerMountStore = .shared,
        claimedPaths: Set<String>,
        isSuppressed: (URL) -> Bool = { _ in false },
        isMountPoint: (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        measureSize: (URL) -> Int64 = { measureDirectorySize(at: $0, useCache: false, allowWriteToCache: false).bytes }
    ) -> [DetachedExternalCache] {
        let normalizedHome = homeDir.standardizedFileURL
        let managedLinks = (try? store.managedLinks()) ?? []
        let fm = FileManager.default

        var seenDriveRoots = Set<String>()
        var seenExternalPaths = Set<String>()
        var results: [DetachedExternalCache] = []

        func consider(
            externalURL: URL,
            type: DataDirType,
            drive: RegisteredExternalDrive,
            localParent: URL
        ) {
            let standardizedExternal = externalURL.standardizedFileURL
            let externalKey = DiskEjectionController.standardizedPath(standardizedExternal.path)
            guard !externalKey.isEmpty, !seenExternalPaths.contains(externalKey) else { return }
            guard isRealNonMountedDirectory(at: standardizedExternal, isMountPoint: isMountPoint) else { return }
            guard !overlapsAny(path: externalKey, claimedPaths: claimedPaths) else { return }
            guard let provenance = readProvenance(
                at: standardizedExternal,
                expectedType: type,
                localParent: localParent,
                managedLinks: managedLinks
            ) else { return }
            guard let reason = classifyLocalState(
                localURL: provenance.localURL,
                externalURL: standardizedExternal,
                isMountPoint: isMountPoint
            ) else { return }
            seenExternalPaths.insert(externalKey)
            results.append(
                DetachedExternalCache(
                    id: externalKey,
                    name: standardizedExternal.lastPathComponent,
                    dataDirType: type,
                    externalURL: standardizedExternal,
                    localURL: provenance.localURL,
                    driveURL: drive.url.standardizedFileURL,
                    driveName: drive.displayName,
                    reason: reason,
                    sizeBytes: max(0, measureSize(standardizedExternal)),
                    managedLink: provenance.managedLink
                )
            )
        }

        let orderedTypes = DataDirType.allCases.filter { eligibleTypes.contains($0) }
        var eligibleDrives: [RegisteredExternalDrive] = []
        for drive in drives where !drive.isNetworkShare {
            let driveURL = drive.url.standardizedFileURL
            let driveKey = DiskEjectionController.standardizedPath(driveURL.path)
            guard !driveKey.isEmpty, seenDriveRoots.insert(driveKey).inserted else { continue }
            guard !isSuppressed(driveURL) else { continue }
            var dirInfo = stat()
            guard lstat(driveURL.path, &dirInfo) == 0, (dirInfo.st_mode & S_IFMT) == S_IFDIR else { continue }
            eligibleDrives.append(drive)
        }

        for drive in eligibleDrives {
            let driveURL = drive.url.standardizedFileURL
            for type in orderedTypes {
                guard let localParent = localParentDirectory(for: type, homeDir: normalizedHome) else { continue }
                let categoryDir = driveURL.appendingPathComponent(type.defaultExternalDirectoryName, isDirectory: true)
                guard ExternalDirectoryNaming.isValidCategoryDestination(categoryDir, under: driveURL, fileManager: fm),
                      isRealNonMountedDirectory(at: categoryDir, isMountPoint: isMountPoint),
                      let entries = try? fm.contentsOfDirectory(
                        at: categoryDir,
                        includingPropertiesForKeys: nil,
                        options: []
                      ) else { continue }
                for entry in entries {
                    let name = entry.lastPathComponent
                    guard !name.isEmpty, !name.hasPrefix("."), name != "README.md" else { continue }
                    consider(externalURL: entry, type: type, drive: drive, localParent: localParent)
                }
            }
        }

        // Catch any indexed managedLinks whose external path still sits inside an eligible drive
        // even if its category folder name differed from the default.
        for link in managedLinks {
            guard let type = DataDirType(rawValue: link.dataDirType),
                  eligibleTypes.contains(type),
                  let localParent = localParentDirectory(for: type, homeDir: normalizedHome) else { continue }
            let externalURL = URL(fileURLWithPath: link.destinationPath).standardizedFileURL
            guard let drive = eligibleDrives.first(where: {
                DiskEjectionController.path(externalURL.path, isWithin: $0.url.standardizedFileURL.path)
            }) else { continue }
            consider(externalURL: externalURL, type: type, drive: drive, localParent: localParent)
        }

        return results.sorted { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    @discardableResult
    static func trash(
        _ item: DetachedExternalCache,
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        store: ContainerMountStore = .shared,
        claimedPaths: Set<String>,
        isSuppressed: (URL) -> Bool = { _ in false },
        isMountPoint: (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        trashHandler: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> Bool {
        guard !isSuppressed(item.driveURL) else {
            throw DiskEjectionError.paused
        }
        guard eligibleTypes.contains(item.dataDirType),
              let localParent = localParentDirectory(for: item.dataDirType, homeDir: homeDir.standardizedFileURL) else {
            throw DataOperationSafety.Failure.conflict(item.externalURL.path)
        }
        let externalURL = item.externalURL.standardizedFileURL
        let externalKey = DiskEjectionController.standardizedPath(externalURL.path)
        let parentDir = externalURL.deletingLastPathComponent()
        guard ExternalDirectoryNaming.isValidCategoryDestination(parentDir, under: item.driveURL.standardizedFileURL) else {
            throw DataOperationSafety.Failure.conflict(externalURL.path)
        }
        var info = stat()
        if lstat(externalURL.path, &info) != 0 {
            if errno == ENOENT {
                if let link = item.managedLink {
                    try store.removeDetachedManagedLink(link)
                }
                return false
            }
            throw DataOperationSafety.Failure.conflict(externalURL.path)
        }
        guard isRealNonMountedDirectory(at: externalURL, isMountPoint: isMountPoint),
              !overlapsAny(path: externalKey, claimedPaths: claimedPaths) else {
            throw DataOperationSafety.Failure.conflict(externalURL.path)
        }
        let managedLinks = try store.managedLinks()
        guard let provenance = readProvenance(
            at: externalURL,
            expectedType: item.dataDirType,
            localParent: localParent,
            managedLinks: managedLinks
        ), provenance.localURL.standardizedFileURL.path == item.localURL.standardizedFileURL.path else {
            throw DataOperationSafety.Failure.conflict(externalURL.path)
        }
        guard classifyLocalState(
            localURL: provenance.localURL,
            externalURL: externalURL,
            isMountPoint: isMountPoint
        ) != nil else {
            throw DataOperationSafety.Failure.conflict(externalURL.path)
        }
        try trashHandler(externalURL)
        if let link = provenance.managedLink ?? item.managedLink {
            try store.removeDetachedManagedLink(link)
        }
        return true
    }

    // MARK: - Helpers

    private static func readProvenance(
        at candidate: URL,
        expectedType: DataDirType,
        localParent: URL,
        managedLinks: [ManagedDataLinkRecord]
    ) -> (localURL: URL, managedLink: ManagedDataLinkRecord?)? {
        let normalizedParentPath = DiskEjectionController.standardizedPath(localParent.path)
        let candidateName = candidate.lastPathComponent

        if let link = managedLinks.first(where: { link in
            guard link.dataDirType == expectedType.rawValue else { return false }
            let linkExternal = URL(fileURLWithPath: link.destinationPath).standardizedFileURL
            return matchesSameDirectory(linkExternal, candidate)
        }) {
            let localURL = URL(fileURLWithPath: link.originalPath).standardizedFileURL
            let localParentPath = DiskEjectionController.standardizedPath(localURL.deletingLastPathComponent().path)
            if localParentPath == normalizedParentPath, localURL.lastPathComponent == candidateName {
                return (localURL, link)
            }
            return nil
        }

        let metaURL = candidate.appendingPathComponent(metadataFileName)
        guard let data = readRegularFile(at: metaURL, maxBytes: maxMetadataBytes),
              let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              (plist["managedBy"] as? String) == managedIdentifier,
              (plist["dataDirType"] as? String) == expectedType.rawValue,
              let sourcePath = plist["sourcePath"] as? String,
              sourcePath.hasPrefix("/") else {
            return nil
        }
        let localURL = URL(fileURLWithPath: sourcePath).standardizedFileURL
        let sourceParentPath = DiskEjectionController.standardizedPath(localURL.deletingLastPathComponent().path)
        guard sourceParentPath == normalizedParentPath,
              localURL.lastPathComponent == candidateName else {
            return nil
        }
        return (localURL, nil)
    }

    private static func readRegularFile(at url: URL, maxBytes: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= maxBytes else {
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        return try? handle.read(upToCount: maxBytes)
    }

    private static func isRealNonMountedDirectory(at url: URL, isMountPoint: (URL) -> Bool) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR,
              !isMountPoint(url) else {
            return false
        }
        return true
    }

    private static func matchesSameDirectory(_ lhs: URL, _ rhs: URL) -> Bool {
        let lp = DiskEjectionController.standardizedPath(lhs.path)
        let rp = DiskEjectionController.standardizedPath(rhs.path)
        if lp == rp { return true }
        var linfo = stat()
        var rinfo = stat()
        guard stat(lhs.path, &linfo) == 0,
              stat(rhs.path, &rinfo) == 0,
              (linfo.st_mode & S_IFMT) == S_IFDIR,
              (rinfo.st_mode & S_IFMT) == S_IFDIR else {
            return false
        }
        return linfo.st_dev == rinfo.st_dev && linfo.st_ino == rinfo.st_ino
    }

    private static func overlapsAny(path: String, claimedPaths: Set<String>) -> Bool {
        for claimed in claimedPaths {
            if DataPathTopology.overlaps(DataPathTopology.relationship(path, claimed)) {
                return true
            }
        }
        return false
    }
}
