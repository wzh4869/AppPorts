//
//  LeftoverDataVolumeService.swift
//  AppPorts
//
//  Detects migrated data volumes whose host applications have been uninstalled
//  and provides safe, lock-guarded permanent deletion.
//

import AppKit
import Darwin
import Foundation

/// A mounted or recorded migrated data volume whose host app is no longer installed.
struct LeftoverDataVolumeItem: Identifiable, Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case appUninstalled(bundleIdentifier: String)
        case toolAppUninstalled(appNames: [String])
    }

    let record: ContainerMountRecord
    let sizeBytes: Int64?
    let isMounted: Bool
    let reason: Reason

    var id: String { record.id }

    var displayAppName: String {
        Self.displayAppName(for: record.appName)
    }

    static func displayAppName(for raw: String) -> String {
        raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
    }

    var directoryName: String {
        record.mountPointURL.lastPathComponent
    }

    var shortMountPointPath: String {
        (record.mountPointPath as NSString).abbreviatingWithTildeInPath
    }

    var engineLabel: String {
        record.effectiveBackingEngine == .sparseBundle
            ? "稀疏映像".localized
            : "APFS 子卷".localized
    }

    var formattedSize: String? {
        guard let sizeBytes, sizeBytes > 0 else { return nil }
        return LocalizedByteCountFormatter.string(fromByteCount: sizeBytes)
    }
}

/// Snapshot of currently installed macOS apps used to verify whether a mount record's
/// host app still exists without performing expensive repeated disk scans.
struct InstalledAppPresenceSnapshot: Sendable {
    let bundleIdentifiers: Set<String>
    let appNames: Set<String>
    private let workspaceLookup: @Sendable (String) -> URL?

    init(
        bundleIdentifiers: Set<String>,
        appNames: Set<String>,
        workspaceLookup: @escaping @Sendable (String) -> URL? = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
    ) {
        self.bundleIdentifiers = Set(bundleIdentifiers.map(Self.normalizedBundleIdentifier))
        self.appNames = Set(appNames.map { $0.lowercased() })
        self.workspaceLookup = workspaceLookup
    }

    static func normalizedBundleIdentifier(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stubSuffix = ".appports.stub"
        if trimmed.hasSuffix(stubSuffix) {
            return String(trimmed.dropLast(stubSuffix.count))
        }
        return trimmed
    }

    func contains(bundleIdentifier: String, fileManager: FileManager = .default) -> Bool {
        let normalized = Self.normalizedBundleIdentifier(bundleIdentifier)
        guard !normalized.isEmpty else { return false }
        if bundleIdentifiers.contains(normalized) {
            return true
        }
        for candidate in [normalized, "\(normalized).appports.stub"] {
            if let url = workspaceLookup(candidate),
               !Self.isTrashedURL(url),
               fileManager.fileExists(atPath: url.path) {
                return true
            }
        }
        return false
    }

    func contains(appName: String) -> Bool {
        let normalized = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        return appNames.contains(normalized)
    }

    static func isTrashedURL(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.contains("/.Trash/")
            || path.hasSuffix("/.Trash")
            || path.contains("/.Trashes/")
    }

    /// Captures installed app identifiers and bundle names from the already-scanned
    /// local/external app lists, falling back to a shallow `/Applications` and
    /// `~/Applications` scan if `localApps` has not populated yet.
    static func capture(
        localApps: [AppItem],
        externalApps: [AppItem],
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        workspaceLookup: @escaping @Sendable (String) -> URL? = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
    ) -> InstalledAppPresenceSnapshot {
        var ids: Set<String> = []
        var names: Set<String> = []

        func recordApp(at url: URL, displayName: String? = nil) {
            let bundleName = (displayName ?? url.lastPathComponent).lowercased()
            if bundleName.hasSuffix(".app") {
                names.insert(bundleName)
            }
            if let bundle = Bundle(url: url), let rawID = bundle.bundleIdentifier {
                let normalized = normalizedBundleIdentifier(rawID)
                if !normalized.isEmpty { ids.insert(normalized) }
            } else if let rawID = CodeSigner.bundleIdentifier(at: url) {
                let normalized = normalizedBundleIdentifier(rawID)
                if !normalized.isEmpty { ids.insert(normalized) }
            }
        }

        for app in localApps + externalApps {
            recordApp(at: app.displayURL, displayName: app.name)
            if app.path != app.displayURL {
                recordApp(at: app.path, displayName: app.name)
            }
        }

        if localApps.isEmpty {
            let roots = [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                homeDirectory.appendingPathComponent("Applications", isDirectory: true)
            ]
            for root in roots {
                guard let topLevel = try? fileManager.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for entry in topLevel {
                    if entry.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                        recordApp(at: entry)
                    } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                              let nested = try? fileManager.contentsOfDirectory(
                                  at: entry,
                                  includingPropertiesForKeys: nil,
                                  options: [.skipsHiddenFiles]
                              ) {
                        for child in nested where child.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                            recordApp(at: child)
                        }
                    }
                }
            }
        }

        return InstalledAppPresenceSnapshot(
            bundleIdentifiers: ids,
            appNames: names,
            workspaceLookup: workspaceLookup
        )
    }
}

enum LeftoverDataVolumeService {
    /// Detects mounted or recorded data volumes whose host app is no longer installed.
    ///
    /// Only call when the target external drive is online and not suppressed, so
    /// apps migrated onto offline external drives are never misclassified.
    static func detectLeftoverVolumes(
        mounts: [ContainerMountRecord],
        transfers: [DataTransferRecord],
        cleanups: [ContainerCleanupRecord],
        preservedMaterials: [DataTransferMaterial],
        knownDotFolders: [KnownDotFolder] = DataDirScanner.allKnownDotFoldersForMetadata,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        presence: InstalledAppPresenceSnapshot,
        isMountPoint: (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        measureSizeBytes: (ContainerMountRecord, Bool) -> Int64? = defaultMeasureSizeBytes
    ) -> [LeftoverDataVolumeItem] {
        let dotFoldersByPath: [String: KnownDotFolder] = Dictionary(
            knownDotFolders.map { folder in
                let path = homeDirectory.appendingPathComponent(folder.relativePath).standardizedFileURL.path
                return (path, folder)
            },
            uniquingKeysWith: { first, _ in first }
        )

        var items: [LeftoverDataVolumeItem] = []
        for record in mounts {
            guard !hasPendingOperation(
                for: record,
                transfers: transfers,
                cleanups: cleanups,
                preservedMaterials: preservedMaterials
            ) else { continue }

            let reason: LeftoverDataVolumeItem.Reason?
            if let rawBundleID = record.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawBundleID.isEmpty {
                let appStillInstalled = presence.contains(bundleIdentifier: rawBundleID)
                    || (record.appName.lowercased().hasSuffix(".app") && presence.contains(appName: record.appName))
                reason = appStillInstalled ? nil : .appUninstalled(bundleIdentifier: rawBundleID)
            } else if record.dataDirType == DataDirType.dotFolder.rawValue {
                let normalizedPath = URL(fileURLWithPath: record.mountPointPath).standardizedFileURL.path
                if let dotFolder = dotFoldersByPath[normalizedPath],
                   !dotFolder.associatedAppBundleIdentifiers.isEmpty || !dotFolder.associatedAppNames.isEmpty {
                    let anyBundleInstalled = dotFolder.associatedAppBundleIdentifiers.contains {
                        presence.contains(bundleIdentifier: $0)
                    }
                    let anyNameInstalled = dotFolder.associatedAppNames.contains {
                        presence.contains(appName: $0)
                    }
                    reason = (anyBundleInstalled || anyNameInstalled)
                        ? nil
                        : .toolAppUninstalled(appNames: dotFolder.associatedAppNames)
                } else {
                    reason = nil
                }
            } else {
                reason = nil
            }

            guard let reason else { continue }
            let mounted = isMountPoint(record.mountPointURL)
            let size = measureSizeBytes(record, mounted)
            items.append(LeftoverDataVolumeItem(
                record: record,
                sizeBytes: size,
                isMounted: mounted,
                reason: reason
            ))
        }

        return items.sorted { lhs, rhs in
            let nameOrder = lhs.displayAppName.localizedCaseInsensitiveCompare(rhs.displayAppName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.directoryName.localizedCaseInsensitiveCompare(rhs.directoryName) == .orderedAscending
        }
    }

    static func hasPendingOperation(
        for record: ContainerMountRecord,
        transfers: [DataTransferRecord],
        cleanups: [ContainerCleanupRecord],
        preservedMaterials: [DataTransferMaterial]
    ) -> Bool {
        let recordUUID = record.volumeUUID.uppercased()
        let hasBlockingTransfer = transfers.contains { transfer in
            let samePath = DataPathTopology.relationship(transfer.originalPath, record.mountPointPath) == .same
            let sameUUID = transfer.createdVolumeUUID?.uppercased() == recordUUID
                || transfer.sourceIdentity.volumeUUID?.uppercased() == recordUUID
                || transfer.destinationIdentity?.volumeUUID?.uppercased() == recordUUID
                || transfer.destinationVolumeUUID?.uppercased() == recordUUID
                || transfer.recoveryMountRecord?.volumeUUID.uppercased() == recordUUID
            return samePath || sameUUID
        }
        if hasBlockingTransfer { return true }

        let hasBlockingCleanup = cleanups.contains { cleanup in
            DataPathTopology.relationship(cleanup.mountRecord.mountPointPath, record.mountPointPath) == .same
                || DataPathTopology.relationship(cleanup.localPath, record.mountPointPath) == .same
                || cleanup.mountRecord.volumeUUID.uppercased() == recordUUID
        }
        if hasBlockingCleanup { return true }

        return preservedMaterials.contains { material in
            DataPathTopology.relationship(material.originalPath, record.mountPointPath) == .same
                || material.volumeUUID?.uppercased() == recordUUID
        }
    }

    static func defaultMeasureSizeBytes(for record: ContainerMountRecord, isMounted: Bool) -> Int64? {
        if isMounted,
           let used = mountedVolumeUsedBytes(at: record.mountPointURL) {
            return used
        }
        if let logical = record.lastKnownLogicalUsedBytes, logical > 0 {
            return logical
        }
        if record.effectiveBackingEngine == .sparseBundle, record.poolID == nil,
           let imageURL = SparseBundleBackend.resolveLocalImageURL(
               imagePath: record.imagePath,
               backingVolumeUUID: record.backingVolumeUUID,
               imageRelativePath: record.imageRelativePath
           ) ?? record.imagePath.map({ URL(fileURLWithPath: $0) }) {
            let bytes = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL)
            return bytes > 0 ? bytes : nil
        }
        return nil
    }

    /// Reads the individual volume's space in use (`ATTR_VOL_SPACEUSED` / APFS `CapacityInUse`)
    /// rather than `volumeTotalCapacity - volumeAvailableCapacity`, which on space-sharing APFS
    /// containers returns the entire container's used space instead of the subvolume's own usage.
    static func mountedVolumeUsedBytes(
        at url: URL,
        isMountPoint: (URL) -> Bool = { DiskUtility.isMountPoint($0) }
    ) -> Int64? {
        guard isMountPoint(url) else { return nil }
        var attrList = attrlist()
        attrList.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrList.volattr = UInt32(ATTR_VOL_INFO) | UInt32(ATTR_VOL_SPACEUSED)
        var buffer = [UInt8](repeating: 0, count: 16)
        let status = url.path.withCString { cPath in
            buffer.withUnsafeMutableBytes { rawBuffer in
                getattrlist(cPath, &attrList, rawBuffer.baseAddress, rawBuffer.count, UInt32(FSOPT_NOFOLLOW))
            }
        }
        guard status == 0 else { return nil }
        let length = buffer.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) }
        guard length >= 12 else { return nil }
        let used = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
        return used > 0 ? used : nil
    }
}

extension ContainerVolumeMigrator {
    enum LeftoverDeletionError: LocalizedError {
        case backingUnavailable(String)
        case occupied(path: String, processes: [WriterProcess])

        var errorDescription: String? {
            switch self {
            case .backingUnavailable(let name):
                return String(format: "无法访问「%@」对应的外置数据卷，请确认外置盘已连接并解锁后重试。".localized, name)
            case .occupied(let path, let processes):
                let names = processes.map(\.name).localizedListJoined
                return String(format: "目录「%@」当前正被以下进程占用（%@），已取消删除。".localized, path, names)
            }
        }
    }

    /// Permanently deletes a leftover data volume (without restoring its data back to
    /// local disk), removes its empty local mount-point stub if safe, and removes its
    /// ledger entry and Finder shortcut.
    func deleteLeftoverVolume(
        record: ContainerMountRecord,
        customDirectory: CustomVolumeDisposal? = nil,
        detectWriters: @Sendable (URL) async throws -> [WriterProcess] = { url in
            try await DataOperationSafety().detectWriterProcessesForOperation(at: url)
        }
    ) async throws {
        let launchDirectory = store.fileURLForDeletionAuthorization
            .deletingLastPathComponent()
            .appendingPathComponent("launch-locks", isDirectory: true)
        let launchIdentifier = record.bundleIdentifier
        if !ApplicationLaunchProtection.contains(launchIdentifier, directory: launchDirectory) {
            try await ApplicationLaunchProtection.run(identifier: launchIdentifier, directory: launchDirectory) {
                try await self.deleteLeftoverVolume(record: record, customDirectory: customDirectory, detectWriters: detectWriters)
            }
            return
        }
        if DataTransferSession.current == nil {
            try await DataTransferSession.run {
                try await self.deleteLeftoverVolume(record: record, customDirectory: customDirectory, detectWriters: detectWriters)
            }
            return
        }

        try store.recheckWriterAdmission()
        let inspection = try store.recordsForInspection()
        if let validationError = inspection.validationError {
            throw validationError
        }
        // App data such as a Conda install root also uses the custom type, but names its owning app.
        let isUserConfigured = record.dataDirType == DataDirType.custom.rawValue
            && record.bundleIdentifier?.isEmpty != false
        if isUserConfigured || customDirectory != nil {
            guard customDirectory?.record == record else { throw ExternalDisposalError.unsafeTarget }
        }
        guard inspection.mounts.contains(where: {
            $0.mountPointPath == record.mountPointPath
                && $0.volumeUUID.caseInsensitiveCompare(record.volumeUUID) == .orderedSame
        }) else {
            throw DataOperationSafety.Failure.conflict(record.mountPointPath)
        }
        guard !LeftoverDataVolumeService.hasPendingOperation(
            for: record,
            transfers: inspection.transfers,
            cleanups: inspection.cleanups,
            preservedMaterials: inspection.preservedMaterials
        ) else {
            throw DataOperationSafety.Failure.conflict(record.mountPointPath)
        }

        let displayName = LeftoverDataVolumeItem.displayAppName(for: record.appName)

        // 1. Verify the backing storage is online and reachable before mutating anything.
        var activeMountURL: URL?
        switch record.effectiveBackingEngine {
        case .apfsSubvolume:
            let info: DiskUtility.VolumeInfo
            do {
                info = try await disk.volumeInfo(for: record.volumeUUID)
            } catch {
                throw LeftoverDeletionError.backingUnavailable(displayName)
            }
            guard info.isAPFS,
                  info.volumeUUID?.caseInsensitiveCompare(record.volumeUUID) == .orderedSame else {
                throw LeftoverDeletionError.backingUnavailable(displayName)
            }
            if let mountPath = info.mountPoint, !mountPath.isEmpty {
                activeMountURL = URL(fileURLWithPath: mountPath)
            }
        case .sparseBundle:
            let resolvedURL: URL?
            if let shareAddress = record.networkShareURL, !shareAddress.isEmpty,
               let remote = URL(string: shareAddress) {
                if let shareRoot = AppLibraryImageRecovery.mountedShare(for: remote) {
                    if let relative = record.imageRelativePath,
                       AppLibraryImageRecovery.validRelativePath(relative) {
                        resolvedURL = shareRoot.appendingPathComponent(relative)
                    } else if let rawPath = record.imagePath,
                              DiskEjectionController.path(rawPath, isWithin: shareRoot.path) {
                        resolvedURL = URL(fileURLWithPath: rawPath)
                    } else {
                        resolvedURL = nil
                    }
                } else {
                    resolvedURL = nil
                }
            } else {
                resolvedURL = SparseBundleBackend.resolveLocalImageURL(
                    imagePath: record.imagePath,
                    backingVolumeUUID: record.backingVolumeUUID,
                    imageRelativePath: record.imageRelativePath
                ) ?? (record.backingVolumeUUID == nil
                    ? record.imagePath.map { URL(fileURLWithPath: $0) }
                    : nil)
            }
            guard let imageURL = resolvedURL,
                  FileManager.default.fileExists(atPath: imageURL.path) else {
                throw LeftoverDeletionError.backingUnavailable(displayName)
            }
            if isMountPoint(record.mountPointURL) {
                activeMountURL = record.mountPointURL
            } else if let info = try? await disk.volumeInfo(for: record.volumeUUID),
                      info.volumeUUID?.caseInsensitiveCompare(record.volumeUUID) == .orderedSame,
                      let mountPath = info.mountPoint, !mountPath.isEmpty {
                activeMountURL = URL(fileURLWithPath: mountPath)
            }
        }

        // 2. Verify volume identity, check open file writers, and unmount if currently mounted.
        try customDirectory?.validateMounted(at: activeMountURL)
        var evidence: DiskUtility.DeletionAuthorizationEvidence?
        var stubIdentity: DataPathIdentity?
        if let mountURL = activeMountURL {
            try await requireExpectedVolume(record.volumeUUID, at: mountURL)
            let writers = try await detectWriters(mountURL)
            if !writers.isEmpty {
                throw LeftoverDeletionError.occupied(path: mountURL.path, processes: writers)
            }
            if let customDirectory {
                try customDirectory.validateMounted(at: mountURL)
                try requireVolumeMarker(at: mountURL, record: record)
                let authorization = try DiskUtility.DeletionAuthorizationEvidence(
                    ledger: store.fileURLForDeletionAuthorization,
                    directories: [mountURL.deletingLastPathComponent()]
                )
                try await disk.unmountCandidate(record.volumeUUID, at: mountURL, authorizationEvidence: authorization) {
                    try self.store.recheckWriterAdmission()
                    try customDirectory.validateMounted(at: mountURL)
                }
                var info = stat()
                guard customDirectory.isOriginalMountParent, lstat(mountURL.path, &info) == 0,
                      info.st_mode & S_IFMT == S_IFDIR, MountPointLease.isProtectedMode(info.st_mode & 0o7777) else {
                    throw ExternalDisposalError.unsafeTarget
                }
                try MountPointLease.lockOfflineMountPoint(at: mountURL, engine: record.effectiveBackingEngine)
                stubIdentity = try DataPathIdentity.capture(mountURL)
                evidence = authorization
            } else {
                try await unmountVolume(mountPoint: mountURL)
            }
        }

        // 3. Release/destroy the backing volume itself.
        DataTransferSession.progress?.begin(.cleaning)
        try store.recheckWriterAdmission()
        try await engine(for: record.effectiveBackingEngine).release(
            record.provisionedBackingVolume,
            requireUnmounted: customDirectory != nil,
            evidence: evidence,
            beforeRelease: {
                try self.store.recheckWriterAdmission()
                try customDirectory?.validateForRelease()
            }
        )

        // 4. Clean up the protected empty mount-point stub without ever deleting real local files.
        if customDirectory == nil || (customDirectory?.isOriginalMountParent == true &&
            (try? DataPathIdentity.capture(record.mountPointURL)) == stubIdentity) {
            Self.removeEmptyProtectedMountStubIfSafe(at: record.mountPointURL)
        }

        // 5. Remove ledger entry, retire any now-empty shared pool image, clear Finder shortcut, and synchronize agent.
        try store.removeLeftoverMount(record)
        if let poolID = record.poolID,
           let sparse = engine(for: .sparseBundle) as? SparseBundleBackend {
            do {
                try await sparse.retireEmptyPoolIfNeeded(poolID: poolID, volume: record.provisionedBackingVolume)
                if (try? store.pool(id: poolID)) != nil {
                    try? await detachSparseBundleImageIfIdle(record)
                }
            } catch {
                AppLogger.shared.logError(
                    "清理空共享稀疏映像池失败，已保留空池记录待后续回收",
                    error: error,
                    context: [
                        ("pool_id", poolID.uuidString),
                        ("image_path", record.imagePath ?? "")
                    ]
                )
            }
        }
        AppDataShortcutService.update(for: record, removing: true)
        synchronizeAgent(store)

        AppLogger.shared.logContext(
            "已永久删除遗留数据卷",
            details: [
                ("app_name", record.appName),
                ("volume_name", record.volumeName),
                ("volume_uuid", record.volumeUUID),
                ("engine", record.effectiveBackingEngine.rawValue),
                ("mount_point", record.mountPointURL.path)
            ]
        )
    }

    /// Removes an unmounted, empty mount-point placeholder (`000`/`0500` or empty dir).
    /// Non-empty directories or symlinks are never removed.
    nonisolated static func removeEmptyProtectedMountStubIfSafe(at url: URL) {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        guard !DiskUtility.isMountPoint(standardized) else { return }
        var info = stat()
        guard lstat(path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR else { return }
        do {
            try MountPointLease.clearImmutableFlag(at: standardized)
            let mode = info.st_mode & 0o7777
            if MountPointLease.isProtectedMode(mode) {
                _ = chmod(path, 0o700)
            }
            // rmdir atomically fails with ENOTEMPTY if any file exists inside.
            if rmdir(path) != 0 && errno != ENOENT && MountPointLease.isProtectedMode(mode) {
                _ = chmod(path, mode)
            }
        } catch {
            AppLogger.shared.logError(
                "清理空挂载占位目录失败",
                error: error,
                relatedURLs: [("mount_point", standardized)]
            )
        }
    }
}
