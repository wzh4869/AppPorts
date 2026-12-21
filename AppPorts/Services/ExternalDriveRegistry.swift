//
//  ExternalDriveRegistry.swift
//  AppPorts
//
//  Persists registered external storage targets (multiple physical drives or
//  network shares) while preserving full backward compatibility with the single
//  active `ExternalDrivePath` UserDefaults key.
//

import Foundation

/// A registered external storage target known to AppPorts.
struct RegisteredExternalDrive: Identifiable, Codable, Equatable, Sendable {
    /// Canonical stable identifier: uppercased volume UUID when known, else standardized path.
    var id: String
    /// Last known standardized directory path (e.g. `/Volumes/hano` or `/Volumes/hano/Apps`).
    var path: String
    /// Human-readable label shown in the sidebar and overview drive strip.
    var displayName: String
    /// Mounted volume UUID (uppercased) when available for physical/APFS identity matching.
    var volumeUUID: String?
    /// Last known filesystem display label (e.g. `APFS`, `exFAT`, `SMB`).
    var formatHint: String?
    /// Whether this target lives on a network filesystem (SMB / AFP / NFS).
    var isNetworkShare: Bool
    /// Most recent selection or activity timestamp.
    var lastUsedAt: Date
    /// Sticky flag indicating AppPorts-migrated apps or data were observed on this drive.
    var hasMigratedContent: Bool

    var url: URL {
        URL(fileURLWithPath: path)
    }

    enum CodingKeys: String, CodingKey {
        case id, path, displayName, volumeUUID, formatHint, isNetworkShare, lastUsedAt, hasMigratedContent
    }

    init(
        id: String,
        path: String,
        displayName: String,
        volumeUUID: String? = nil,
        formatHint: String? = nil,
        isNetworkShare: Bool = false,
        lastUsedAt: Date = Date(),
        hasMigratedContent: Bool = false
    ) {
        self.id = id
        self.path = DiskEjectionController.standardizedPath(path)
        self.displayName = displayName
        self.volumeUUID = volumeUUID?.uppercased()
        self.formatHint = formatHint
        self.isNetworkShare = isNetworkShare
        self.lastUsedAt = lastUsedAt
        self.hasMigratedContent = hasMigratedContent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        path = DiskEjectionController.standardizedPath(try container.decode(String.self, forKey: .path))
        displayName = try container.decode(String.self, forKey: .displayName)
        volumeUUID = try container.decodeIfPresent(String.self, forKey: .volumeUUID)?.uppercased()
        formatHint = try container.decodeIfPresent(String.self, forKey: .formatHint)
        isNetworkShare = try container.decodeIfPresent(Bool.self, forKey: .isNetworkShare) ?? false
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt) ?? Date()
        hasMigratedContent = try container.decodeIfPresent(Bool.self, forKey: .hasMigratedContent) ?? false
    }
}

/// Live, non-persistent presentation state for a registered drive row/pill.
struct ExternalDriveLiveStatus: Equatable, Sendable {
    let drive: RegisteredExternalDrive
    let isOnline: Bool
    let formatLabel: String
    let availableBytes: Int64?
    let totalBytes: Int64?
    let isEncrypted: Bool
}

@MainActor
final class ExternalDriveRegistry: ObservableObject {
    static let shared = ExternalDriveRegistry()
    static let defaultsKey = "registeredExternalDrivesV1"

    @Published private(set) var drives: [RegisteredExternalDrive] = []

    var registeredVolumeUUIDs: Set<UUID> {
        Set(drives.compactMap { $0.volumeUUID.flatMap(UUID.init(uuidString:)) })
    }

    private let defaults: UserDefaults
    private var metadataProbeTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let raw = Self.load(from: defaults)
        let preferredPath = defaults.string(forKey: "ExternalDrivePath")
            .map(DiskEjectionController.standardizedPath)
        let deduplicated = Self.deduplicate(raw, preferredActivePath: preferredPath)
        self.drives = deduplicated
        if deduplicated != raw {
            save()
        }
    }

    /// Registers or updates an external drive target. Deduplicates by volume UUID
    /// and `/Volumes/<VolumeName>` physical volume root so subdirectories on the same
    /// physical volume never produce duplicate entries.
    @discardableResult
    func register(
        url: URL,
        displayName: String? = nil,
        volumeUUID: String? = nil,
        formatHint: String? = nil,
        isNetworkShare: Bool? = nil,
        probeVolume: Bool = true,
        updatePathIfMatched: Bool = true,
        hasMigratedContent: Bool = false
    ) -> RegisteredExternalDrive {
        let standardized = DiskEjectionController.standardizedPath(url.path)
        guard !standardized.isEmpty else {
            return RegisteredExternalDrive(id: standardized, path: standardized, displayName: url.lastPathComponent)
        }

        let initialUUID = volumeUUID?.uppercased()
        let existingMatch = matchingIndex(standardizedPath: standardized, volumeUUID: initialUUID)
            .map { drives[$0] }
        let needsProbe = probeVolume
            && (existingMatch == nil || existingMatch?.volumeUUID == nil || existingMatch?.formatHint == nil)

        let probedUUID: String?
        let probedFS: BackingDestinationFileSystem?
        if needsProbe && FileManager.default.fileExists(atPath: standardized) {
            probedUUID = initialUUID ?? DiskUtility.mountedVolumeUUID(at: url)?.uppercased()
            probedFS = BackingEngineRouter.detectFileSystem(at: url)
        } else {
            probedUUID = initialUUID
            probedFS = nil
        }

        let resolvedFormat = formatHint ?? probedFS?.displayName
        let resolvedNetwork = isNetworkShare ?? (probedFS?.isNetworkFileSystem ?? false)
        let resolvedName = Self.resolvedDisplayName(
            explicit: displayName,
            standardizedPath: standardized
        )
        let now = Date()

        if let existingIndex = matchingIndex(standardizedPath: standardized, volumeUUID: probedUUID) {
            var existing = drives[existingIndex]
            let original = existing
            if updatePathIfMatched {
                existing.path = standardized
                if !resolvedName.isEmpty {
                    existing.displayName = resolvedName
                }
            }
            if let probedUUID, !probedUUID.isEmpty {
                existing.volumeUUID = probedUUID
            }
            if let resolvedFormat, !resolvedFormat.isEmpty {
                existing.formatHint = resolvedFormat
            }
            if resolvedNetwork {
                existing.isNetworkShare = true
            }
            if hasMigratedContent {
                existing.hasMigratedContent = true
            }
            existing.id = Self.canonicalID(standardizedPath: existing.path, volumeUUID: existing.volumeUUID)
            let metadataChanged = existing.path != original.path
                || existing.displayName != original.displayName
                || existing.volumeUUID != original.volumeUUID
                || existing.formatHint != original.formatHint
                || existing.isNetworkShare != original.isNetworkShare
                || existing.hasMigratedContent != original.hasMigratedContent
                || existing.id != original.id
            if updatePathIfMatched && (metadataChanged || now.timeIntervalSince(original.lastUsedAt) > 60) {
                existing.lastUsedAt = now
            }
            if existing != original {
                drives[existingIndex] = existing
                drives = Self.deduplicate(drives, preferredActivePath: existing.path)
                save()
            }
            return drives.first(where: { $0.path == existing.path })
                ?? drives.first(where: { $0.id == existing.id })
                ?? existing
        }

        let canonicalID = Self.canonicalID(standardizedPath: standardized, volumeUUID: probedUUID)
        let record = RegisteredExternalDrive(
            id: canonicalID,
            path: standardized,
            displayName: resolvedName,
            volumeUUID: probedUUID,
            formatHint: resolvedFormat,
            isNetworkShare: resolvedNetwork,
            lastUsedAt: now,
            hasMigratedContent: hasMigratedContent
        )
        drives.append(record)
        save()
        return record
    }

    /// Marks the registered drive matching `url` as having hosted AppPorts-migrated assets.
    func markHasMigratedContent(for url: URL) {
        let standardized = DiskEjectionController.standardizedPath(url.path)
        let targetRoot = DiskEjectionController.mountedExternalVolumeRoot(for: url)
            .map(DiskEjectionController.standardizedPath)
            ?? Self.externalVolumeRoot(from: standardized)
        guard let index = drives.firstIndex(where: { candidate in
            candidate.path == standardized
                || (targetRoot != nil && (candidate.path == targetRoot
                    || DiskEjectionController.path(standardized, isWithin: candidate.path)
                    || Self.externalVolumeRoot(from: candidate.path) == targetRoot))
        }) else {
            return
        }
        guard !drives[index].hasMigratedContent else { return }
        drives[index].hasMigratedContent = true
        save()
    }

    /// Refreshes missing volume UUID / filesystem metadata off the main thread.
    func probeMissingMetadataInBackground(for url: URL, suppressed: Bool) {
        metadataProbeTask?.cancel()
        guard !suppressed else { return }
        let existing = drive(matching: url)
        if existing?.volumeUUID != nil && existing?.formatHint != nil {
            return
        }
        metadataProbeTask = Task { [weak self] in
            let probed = await Task.detached(priority: .utility) { () -> (uuid: String?, fs: BackingDestinationFileSystem?) in
                guard FileManager.default.fileExists(atPath: url.path) else { return (nil, nil) }
                let uuid = DiskUtility.mountedVolumeUUID(at: url)?.uppercased()
                let fs = BackingEngineRouter.detectFileSystem(at: url)
                return (uuid, fs)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.updateMetadata(
                for: url,
                volumeUUID: probed.uuid,
                formatHint: probed.fs?.displayName,
                isNetworkShare: probed.fs?.isNetworkFileSystem ?? false
            )
        }
    }

    /// Updates cached format/UUID metadata when an already-registered drive refreshes online.
    func updateMetadata(
        for url: URL,
        volumeUUID: String?,
        formatHint: String?,
        isNetworkShare: Bool
    ) {
        let standardized = DiskEjectionController.standardizedPath(url.path)
        guard let index = matchingIndex(standardizedPath: standardized, volumeUUID: volumeUUID?.uppercased()) else {
            return
        }
        var updated = drives[index]
        var changed = false
        if let uuid = volumeUUID?.uppercased(), !uuid.isEmpty, updated.volumeUUID != uuid {
            updated.volumeUUID = uuid
            changed = true
        }
        let expectedID = Self.canonicalID(standardizedPath: updated.path, volumeUUID: updated.volumeUUID)
        if updated.id != expectedID {
            updated.id = expectedID
            changed = true
        }
        if let formatHint, !formatHint.isEmpty, updated.formatHint != formatHint {
            updated.formatHint = formatHint
            changed = true
        }
        if isNetworkShare && !updated.isNetworkShare {
            updated.isNetworkShare = true
            changed = true
        }
        if changed {
            drives[index] = updated
            drives = Self.deduplicate(drives, preferredActivePath: updated.path)
            save()
        }
    }

    /// Removes a drive from the registry without deleting any files on disk.
    func remove(id: String) {
        let before = drives.count
        drives.removeAll { $0.id == id }
        if drives.count != before {
            save()
        }
    }

    /// Removes a drive matching the given URL from the registry without touching disk contents.
    func remove(url: URL) {
        let standardized = DiskEjectionController.standardizedPath(url.path)
        let before = drives.count
        drives.removeAll { $0.path == standardized }
        if drives.count != before {
            save()
        }
    }

    /// Returns the registered entry matching `url`, if any.
    func drive(matching url: URL?) -> RegisteredExternalDrive? {
        guard let url else { return nil }
        let standardized = DiskEjectionController.standardizedPath(url.path)
        if let exact = drives.first(where: { $0.path == standardized }) {
            return exact
        }
        let targetRoot = DiskEjectionController.mountedExternalVolumeRoot(for: url)
            .map(DiskEjectionController.standardizedPath)
            ?? Self.externalVolumeRoot(from: standardized)
        if let targetRoot {
            return drives.first { candidate in
                candidate.path == targetRoot
                    || DiskEjectionController.path(standardized, isWithin: candidate.path)
                    || Self.externalVolumeRoot(from: candidate.path) == targetRoot
            }
        }
        return nil
    }

    /// Seeds the registry from the currently active drive, historical container mount
    /// records, custom directory configs, and legacy library image records.
    func seedFromExistingState(
        currentURL: URL?,
        store: ContainerMountStore = .shared,
        customDirConfigs: [CustomDirConfig] = [],
        legacyImageRecord: AppLibraryImageService.Record? = nil,
        probeVolume: Bool = true
    ) {
        if let currentURL {
            register(url: currentURL, probeVolume: probeVolume, updatePathIfMatched: true)
        }
        if let legacy = legacyImageRecord {
            let rootPath = legacy.libraryPath ?? legacy.mountPath
            if !rootPath.isEmpty {
                register(
                    url: URL(fileURLWithPath: rootPath),
                    volumeUUID: legacy.volumeUUID,
                    isNetworkShare: legacy.networkShareURL != nil,
                    probeVolume: matchingIndex(
                        standardizedPath: DiskEjectionController.standardizedPath(rootPath),
                        volumeUUID: legacy.volumeUUID?.uppercased()
                    ) == nil ? probeVolume : false,
                    updatePathIfMatched: false,
                    hasMigratedContent: true
                )
            }
        }
        if let inspection = try? store.recordsForInspection() {
            for mount in inspection.mounts {
                if let candidatePath = Self.externalVolumeRoot(from: mount.externalRootPath) {
                    let mountUUID = mount.backingVolumeUUID?.uppercased()
                    let isNew = matchingIndex(standardizedPath: candidatePath, volumeUUID: mountUUID) == nil
                    register(
                        url: URL(fileURLWithPath: candidatePath),
                        volumeUUID: mountUUID,
                        isNetworkShare: mount.networkShareURL != nil,
                        probeVolume: isNew ? probeVolume : false,
                        updatePathIfMatched: false,
                        hasMigratedContent: true
                    )
                }
            }
            for link in inspection.managedLinks {
                if let candidatePath = Self.externalVolumeRoot(from: link.destinationPath) {
                    let isNew = matchingIndex(standardizedPath: candidatePath, volumeUUID: nil) == nil
                    register(
                        url: URL(fileURLWithPath: candidatePath),
                        probeVolume: isNew ? probeVolume : false,
                        updatePathIfMatched: false,
                        hasMigratedContent: true
                    )
                }
            }
        }
        for config in customDirConfigs {
            if let candidatePath = Self.externalVolumeRoot(from: config.externalBasePath) {
                let isNew = matchingIndex(standardizedPath: candidatePath, volumeUUID: nil) == nil
                register(
                    url: URL(fileURLWithPath: candidatePath),
                    probeVolume: isNew ? probeVolume : false,
                    updatePathIfMatched: false,
                    hasMigratedContent: true
                )
            }
        }
    }

    /// Removes offline transient drives that have never hosted AppPorts-migrated apps or data,
    /// always keeping at least one entry in multi-drive setups.
    @discardableResult
    func pruneOfflineUnmigratedDrives(
        store: ContainerMountStore = .shared,
        customDirConfigs: [CustomDirConfig] = [],
        legacyImageRecord: AppLibraryImageService.Record? = nil,
        linkedAppTargetPaths: [String] = [],
        isOnlineCheck: ((RegisteredExternalDrive) -> Bool)? = nil
    ) -> [RegisteredExternalDrive] {
        guard drives.count >= 2 else { return [] }
        guard let inspection = try? store.recordsForInspection(),
              inspection.validationError == nil else {
            return []
        }
        let onlineProbe: (RegisteredExternalDrive) -> Bool = isOnlineCheck ?? { drive in
            if drive.path.hasPrefix("/Volumes/") {
                return DiskEjectionController.mountedExternalVolumeRoot(for: drive.url) != nil
            }
            return FileManager.default.fileExists(atPath: drive.path)
        }

        let candidates = drives.filter { drive in
            !onlineProbe(drive) && !Self.hasMigratedAssets(
                for: drive,
                inspection: inspection,
                customDirConfigs: customDirConfigs,
                legacyImageRecord: legacyImageRecord,
                linkedAppTargetPaths: linkedAppTargetPaths
            )
        }
        guard !candidates.isEmpty else { return [] }

        var candidateIDs = Set(candidates.map(\.id))
        // Never empty the registry completely if every registered drive is currently offline and unmigrated.
        if candidateIDs.count == drives.count,
           let keeper = drives.max(by: { $0.lastUsedAt < $1.lastUsedAt }) {
            candidateIDs.remove(keeper.id)
        }
        guard !candidateIDs.isEmpty else { return [] }

        let removed = drives.filter { candidateIDs.contains($0.id) }
        drives.removeAll { candidateIDs.contains($0.id) }
        save()
        return removed
    }

    /// Pure check determining whether AppPorts has any migrated apps, data volumes, pools, or links on `drive`.
    nonisolated static func hasMigratedAssets(
        for drive: RegisteredExternalDrive,
        inspection: ContainerMountStore.Inspection?,
        customDirConfigs: [CustomDirConfig],
        legacyImageRecord: AppLibraryImageService.Record?,
        linkedAppTargetPaths: [String]
    ) -> Bool {
        if drive.hasMigratedContent {
            return true
        }
        let targetURL = drive.url
        let targetRoot = externalVolumeRoot(from: drive.path)
        let targetUUID = drive.volumeUUID

        func matches(_ path: String?, _ uuid: String? = nil) -> Bool {
            belongsToDrive(
                recordPath: path,
                recordVolumeUUID: uuid,
                targetURL: targetURL,
                targetVolumeRoot: targetRoot,
                targetVolumeUUID: targetUUID
            )
        }

        if let inspection {
            if inspection.mounts.contains(where: {
                matches($0.imagePath ?? $0.externalRootPath, $0.backingVolumeUUID)
                    || matches($0.externalRootPath, $0.volumeUUID)
            }) {
                return true
            }
            if inspection.cleanups.contains(where: {
                matches($0.mountRecord.imagePath ?? $0.mountRecord.externalRootPath, $0.mountRecord.backingVolumeUUID)
                    || matches($0.mountRecord.externalRootPath, $0.mountRecord.volumeUUID)
            }) {
                return true
            }
            if inspection.transfers.contains(where: { transfer in
                if matches(transfer.destinationPath, transfer.destinationVolumeUUID) {
                    return true
                }
                if let createdUUID = transfer.createdVolumeUUID,
                   matches(transfer.destinationPath, createdUUID) {
                    return true
                }
                if let backupPath = transfer.backupPath {
                    let backupUUID = externalVolumeRoot(from: backupPath) != nil
                        ? transfer.backupIdentity?.volumeUUID
                        : nil
                    if matches(backupPath, backupUUID) {
                        return true
                    }
                }
                return false
            }) {
                return true
            }
            if inspection.managedLinks.contains(where: { matches($0.destinationPath) }) {
                return true
            }
            if inspection.pools.contains(where: { matches($0.imagePath, $0.backingVolumeUUID) }) {
                return true
            }
            if inspection.preservedMaterials.contains(where: { material in
                if let mount = material.recoveryRecord?.recoveryMountRecord,
                   matches(mount.imagePath ?? mount.externalRootPath, mount.backingVolumeUUID)
                    || matches(mount.externalRootPath, mount.volumeUUID) {
                    return true
                }
                if let uuid = material.volumeUUID,
                   matches(material.paths.first, uuid) {
                    return true
                }
                return material.paths.contains(where: { matches($0) })
            }) {
                return true
            }
        }
        if customDirConfigs.contains(where: { matches($0.externalBasePath) }) {
            return true
        }
        if let legacy = legacyImageRecord,
           matches(legacy.libraryPath ?? legacy.mountPath, legacy.volumeUUID) {
            return true
        }
        if linkedAppTargetPaths.contains(where: { matches($0) }) {
            return true
        }
        return false
    }

    /// Returns registered drives that are currently online (respecting ejection suppression).
    func onlineDrives(suppressVolumeAccess: (URL) -> Bool) -> [RegisteredExternalDrive] {
        drives.filter { drive in
            Self.isDriveOnline(drive, suppressed: suppressVolumeAccess(drive.url))
        }
    }

    /// True when at least two registered external drives are simultaneously online.
    func hasMultipleOnlineDrives(suppressVolumeAccess: (URL) -> Bool) -> Bool {
        onlineDrives(suppressVolumeAccess: suppressVolumeAccess).count >= 2
    }

    // MARK: - Nonisolated Pure Matching & Status Helpers

    /// Pure online check that strictly respects `suppressed` to avoid touching an ejecting volume.
    nonisolated static func isDriveOnline(
        _ drive: RegisteredExternalDrive,
        suppressed: Bool
    ) -> Bool {
        let url = drive.url
        if suppressed {
            return DiskEjectionController.mountedExternalVolumeRoot(for: url) != nil
        }
        return FileManager.default.fileExists(atPath: drive.path)
            && StorageSpaceSnapshot.read(at: url) != nil
    }

    /// Pure live status builder for a registered drive (safe to run off MainActor).
    nonisolated static func liveStatus(
        for drive: RegisteredExternalDrive,
        suppressed: Bool,
        encryptedVolumePaths: Set<String> = []
    ) -> ExternalDriveLiveStatus {
        let online = isDriveOnline(drive, suppressed: suppressed)
        let space: StorageSpaceSnapshot? = (online && !suppressed)
            ? StorageSpaceSnapshot.read(at: drive.url)
            : nil
        let detectedFS: BackingDestinationFileSystem? = (online && !suppressed)
            ? BackingEngineRouter.detectFileSystem(at: drive.url)
            : nil
        let formatLabel = detectedFS?.displayName
            ?? drive.formatHint
            ?? (drive.isNetworkShare ? "SMB" : "外置盘".localized)
        let isEncrypted = encryptedVolumePaths.contains { encryptedRoot in
            DiskEjectionController.path(drive.path, isWithin: encryptedRoot)
                || DiskEjectionController.path(encryptedRoot, isWithin: drive.path)
        }
        return ExternalDriveLiveStatus(
            drive: drive,
            isOnline: online,
            formatLabel: formatLabel,
            availableBytes: space?.available,
            totalBytes: space?.total,
            isEncrypted: isEncrypted
        )
    }

    /// Checks whether a record path / volume UUID belongs to the specified target drive.
    nonisolated static func belongsToDrive(
        recordPath: String?,
        recordVolumeUUID: String? = nil,
        targetURL: URL,
        targetVolumeRoot: String?,
        targetVolumeUUID: String?
    ) -> Bool {
        if let recUUID = recordVolumeUUID?.uppercased(), !recUUID.isEmpty,
           let tgtUUID = targetVolumeUUID?.uppercased(), !tgtUUID.isEmpty,
           recUUID == tgtUUID {
            return true
        }
        guard let recordPath, !recordPath.isEmpty else { return false }
        let normalizedRecord = DiskEjectionController.standardizedPath(recordPath)
        let normalizedTarget = DiskEjectionController.standardizedPath(targetURL.path)

        if DiskEjectionController.path(normalizedRecord, isWithin: normalizedTarget) {
            return true
        }
        if let targetVolumeRoot, !targetVolumeRoot.isEmpty {
            let normalizedRoot = DiskEjectionController.standardizedPath(targetVolumeRoot)
            if DiskEjectionController.path(normalizedRecord, isWithin: normalizedRoot) {
                return true
            }
        }
        // Fallback for offline drives: compare `/Volumes/<Name>` prefix directly.
        if let recordVol = externalVolumeRoot(from: normalizedRecord),
           let targetVol = externalVolumeRoot(from: normalizedTarget),
           recordVol == targetVol {
            return true
        }
        return false
    }

    /// Extracts `/Volumes/<VolumeName>` if the path lives under `/Volumes/`.
    nonisolated static func externalVolumeRoot(from path: String) -> String? {
        let standardized = DiskEjectionController.standardizedPath(path)
        guard standardized.hasPrefix("/Volumes/") else { return nil }
        let components = URL(fileURLWithPath: standardized).pathComponents
        // ["/", "Volumes", "<Name>", ...]
        guard components.count >= 3, components[1] == "Volumes", !components[2].isEmpty else {
            return nil
        }
        // Exclude AppPorts internal auto-mount staging directories.
        if components[2].hasPrefix("AppPorts-") { return nil }
        return "/Volumes/" + components[2]
    }

    // MARK: - Private

    private func matchingIndex(standardizedPath: String, volumeUUID: String?) -> Int? {
        if let exact = drives.firstIndex(where: { $0.path == standardizedPath }) {
            return exact
        }
        if let volumeUUID, !volumeUUID.isEmpty,
           let byUUID = drives.firstIndex(where: {
               $0.volumeUUID?.caseInsensitiveCompare(volumeUUID) == .orderedSame
           }) {
            return byUUID
        }
        if let targetRoot = Self.externalVolumeRoot(from: standardizedPath),
           let byVolumeRoot = drives.firstIndex(where: {
               Self.externalVolumeRoot(from: $0.path) == targetRoot
           }) {
            return byVolumeRoot
        }
        return nil
    }

    private static func canonicalID(standardizedPath: String, volumeUUID: String?) -> String {
        if let volumeUUID, !volumeUUID.isEmpty {
            return "uuid:\(volumeUUID.uppercased())"
        }
        if let root = externalVolumeRoot(from: standardizedPath) {
            return "vol:\(root)"
        }
        return "path:\(standardizedPath)"
    }

    /// Collapses duplicate entries sharing the same physical volume UUID or `/Volumes/<Name>` root.
    static func deduplicate(
        _ entries: [RegisteredExternalDrive],
        preferredActivePath: String?
    ) -> [RegisteredExternalDrive] {
        guard !entries.isEmpty else { return [] }
        let normalizedPreferred = preferredActivePath.map(DiskEjectionController.standardizedPath)

        var groups: [[RegisteredExternalDrive]] = []
        for rawEntry in entries {
            var entry = rawEntry
            entry.path = DiskEjectionController.standardizedPath(rawEntry.path)
            entry.volumeUUID = rawEntry.volumeUUID?.uppercased()

            let matchedIndices = groups.indices.filter { groupIndex in
                groups[groupIndex].contains { existing in
                    if existing.path == entry.path { return true }
                    if let eu = existing.volumeUUID, !eu.isEmpty,
                       let nu = entry.volumeUUID, !nu.isEmpty,
                       eu.caseInsensitiveCompare(nu) == .orderedSame {
                        return true
                    }
                    if let er = externalVolumeRoot(from: existing.path),
                       let nr = externalVolumeRoot(from: entry.path),
                       er == nr {
                        return true
                    }
                    return false
                }
            }
            if let primaryIndex = matchedIndices.first {
                groups[primaryIndex].append(entry)
                for extraIndex in matchedIndices.dropFirst().reversed() {
                    groups[primaryIndex].append(contentsOf: groups.remove(at: extraIndex))
                }
            } else {
                groups.append([entry])
            }
        }

        return groups.map { group in
            let winner = group.max { lhs, rhs in
                let lhsPreferred = normalizedPreferred != nil && lhs.path == normalizedPreferred
                let rhsPreferred = normalizedPreferred != nil && rhs.path == normalizedPreferred
                if lhsPreferred != rhsPreferred {
                    return !lhsPreferred && rhsPreferred
                }
                if lhs.lastUsedAt != rhs.lastUsedAt {
                    return lhs.lastUsedAt < rhs.lastUsedAt
                }
                let lhsIsTopRoot = externalVolumeRoot(from: lhs.path) == lhs.path
                let rhsIsTopRoot = externalVolumeRoot(from: rhs.path) == rhs.path
                if lhsIsTopRoot != rhsIsTopRoot {
                    return !lhsIsTopRoot && rhsIsTopRoot
                }
                return lhs.path.count > rhs.path.count
            }!

            var merged = winner
            for other in group {
                if (merged.volumeUUID ?? "").isEmpty, let uuid = other.volumeUUID, !uuid.isEmpty {
                    merged.volumeUUID = uuid.uppercased()
                }
                if (merged.formatHint ?? "").isEmpty, let fmt = other.formatHint, !fmt.isEmpty {
                    merged.formatHint = fmt
                }
                if other.isNetworkShare {
                    merged.isNetworkShare = true
                }
                if other.hasMigratedContent {
                    merged.hasMigratedContent = true
                }
                if other.lastUsedAt > merged.lastUsedAt {
                    merged.lastUsedAt = other.lastUsedAt
                }
            }
            merged.id = canonicalID(standardizedPath: merged.path, volumeUUID: merged.volumeUUID)
            return merged
        }
    }

    private static func resolvedDisplayName(explicit: String?, standardizedPath: String) -> String {
        if let explicit, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicit
        }
        let last = URL(fileURLWithPath: standardizedPath).lastPathComponent
        return last.isEmpty ? standardizedPath : last
    }

    private static func load(from defaults: UserDefaults) -> [RegisteredExternalDrive] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([RegisteredExternalDrive].self, from: data) else {
            return []
        }
        return decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(drives) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
