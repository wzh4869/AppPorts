import CryptoKit
import Darwin
import Foundation

/// Background lifecycle maintenance run by the update guardian alongside ShipIt failure recovery:
/// 1. Silently refreshes outdated local Stub Portals after independent app updates (including Tauri/Dock metadata).
/// 2. Reconciles registered Homebrew Cask uninstalls and post-upgrade Stub Portal refreshes.
/// 3. Detects newer real apps installed back into local `/Applications` (`待迁出`) with persistent dedup notices.
final class UpdateGuardianMaintenance: @unchecked Sendable {
    struct PendingLocalReplacement: Identifiable, Codable, Equatable, Sendable {
        var id: String { localPath }
        let appName: String
        let bundleIdentifier: String
        let localPath: String
        let externalPath: String
        let volumeUUID: String?
        let localVersion: String
        let externalVersion: String
        let localIdentity: DataPathIdentity
        var notifiedVersion: String?

        var notificationKey: String {
            let digest = SHA256.hash(data: Data(localPath.utf8)).map { String(format: "%02x", $0) }.joined()
            return "moveout-\(digest.prefix(16))"
        }
    }

    struct MaintenanceResult: Equatable, Sendable {
        var refreshedPortals: [URL] = []
        var retiredHomebrewLocals: [URL] = []
        var newlyDetectedReplacements: [PendingLocalReplacement] = []
        var activeReplacements: [PendingLocalReplacement] = []
    }

    struct WatchTargets: Equatable, Sendable {
        let localAppPaths: Set<String>
        let homebrewCaskPaths: Set<String>
        let homebrewRecordsDirectory: String?
    }

    let records: AppSearchRecordStore
    let dataDirectory: URL
    let noticesFileURL: URL
    let operationLock: OperationLock
    let ejectionPauses: DiskEjectionPauseStore
    let homebrewRouting: HomebrewCaskRouting?
    private let refreshPortalAction: @Sendable (URL, URL) -> Bool
    private let isManagedPortalCheck: @Sendable (URL) -> Bool

    init(
        records: AppSearchRecordStore = .shared,
        dataDirectory: URL = WriterAdmission.defaultDataDirectory,
        operationLock: OperationLock? = nil,
        ejectionPauses: DiskEjectionPauseStore? = nil,
        homebrewRouting: HomebrewCaskRouting? = HomebrewCaskRouting.system,
        refreshPortalAction: (@Sendable (URL, URL) -> Bool)? = nil,
        isManagedPortalCheck: @escaping @Sendable (URL) -> Bool = { local in
            AppMigrationService().isManagedPortal(at: local)
        }
    ) {
        self.records = records
        self.dataDirectory = dataDirectory
        self.noticesFileURL = dataDirectory.appendingPathComponent("update-guardian-notices.json")
        self.operationLock = operationLock ?? OperationLock(fileURL: dataDirectory.appendingPathComponent("operation.lock"))
        self.ejectionPauses = ejectionPauses ?? DiskEjectionPauseStore(directory: dataDirectory)
        self.homebrewRouting = homebrewRouting
        let transferStore = dataDirectory == WriterAdmission.defaultDataDirectory
            ? AppTransferStore.shared
            : AppTransferStore(directoryURL: dataDirectory.appendingPathComponent("app-transfers"))
        self.refreshPortalAction = refreshPortalAction ?? { local, external in
            AppMigrationService(transferStore: transferStore).refreshStubPortal(at: local, from: external, force: false)
        }
        self.isManagedPortalCheck = isManagedPortalCheck
    }

    func isVolumePausedOrUnmounting(
        volumeUUID: String?,
        externalPath: String,
        excludedVolumePaths: Set<String> = []
    ) -> Bool {
        if excludedVolumePaths.contains(where: { DiskEjectionController.path(externalPath, isWithin: $0) }) {
            return true
        }
        do {
            return try ejectionPauses.snapshot().blocks(
                volumeUUIDs: [volumeUUID],
                paths: [externalPath]
            )
        } catch {
            AppLogger.shared.logError("读取外盘弹出暂停状态失败，已保守暂停后台入口维护", error: error)
            return true
        }
    }

    func watchTargets() -> WatchTargets {
        let activeRecords = ((try? records.records()) ?? []).filter { !$0.isRestored && $0.expectsLocalEntry }
        let localPaths = Set(activeRecords.map { URL(fileURLWithPath: $0.localPath).standardizedFileURL.path })
        var caskPaths: Set<String> = []
        var homebrewDir: String?
        if let routing = homebrewRouting {
            if let regs = try? routing.registrations(), !regs.isEmpty {
                caskPaths = Set(regs.map { $0.cask.standardizedFileURL.path })
            }
            if FileManager.default.fileExists(atPath: routing.recordsDirectory.path) {
                homebrewDir = routing.recordsDirectory.standardizedFileURL.path
            }
        }
        return WatchTargets(
            localAppPaths: localPaths,
            homebrewCaskPaths: caskPaths,
            homebrewRecordsDirectory: homebrewDir
        )
    }

    /// Pure local read (zero `/Volumes/...` I/O), safe offline and during ejection yielding.
    func savedLocalReplacements() -> [PendingLocalReplacement] {
        loadSavedNotices().filter { notice in
            var info = stat()
            guard lstat(notice.localPath, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR else { return false }
            return !isManagedPortalCheck(URL(fileURLWithPath: notice.localPath))
        }
    }

    /// Read-only fast pre-check before touching `operation.lock`.
    func portalNeedsRefresh(localURL: URL, externalURL: URL) -> Bool {
        guard AppPortalMaintenance.targetIdentityMatches(localURL: localURL, externalURL: externalURL) else {
            return false
        }
        guard let localPlist = Self.readInfoPlist(at: localURL),
              localPlist["CFBundleExecutable"] as? String == "launcher",
              let extPlist = Self.readInfoPlist(at: externalURL) else {
            return false
        }
        if PortalPresentation.needsRefresh(local: localPlist, external: extPlist) {
            return true
        }
        if let preparation = try? PortalImageLaunchPreparation.metadata(
            targetPath: externalURL.path,
            identifier: extPlist["CFBundleIdentifier"] as? String ?? "",
            previous: localPlist
        ), !preparation.matches(localPlist) {
            return true
        }
        let expectedTauri = TauriUpdateSupport.requiresExternalTemporaryDirectory(at: externalURL, info: extPlist)
        if (localPlist[TauriUpdateSupport.portalKey] as? Bool == true) != expectedTauri {
            return true
        }
        return false
    }

    @discardableResult
    func runMaintenancePass(
        matchingBundleIdentifier: String? = nil,
        includeHomebrew: Bool = true,
        includeLocalReplacementCheck: Bool = true,
        excludedVolumePaths: Set<String> = []
    ) -> MaintenanceResult {
        var result = MaintenanceResult()
        var retiredPaths = Set<String>()
        var homebrewLocalPathsToRefresh = Set<String>()

        // 1. Reconcile registered Homebrew Casks (uninstall retirement + post-upgrade portal refresh).
        if includeHomebrew, let routing = homebrewRouting {
            let registrations = (try? routing.registrations()) ?? []
            for reg in registrations {
                if let matchingBundleIdentifier, reg.bundleID != matchingBundleIdentifier { continue }
                guard !isVolumePausedOrUnmounting(
                    volumeUUID: reg.volumeUUID,
                    externalPath: reg.external.path,
                    excludedVolumePaths: excludedVolumePaths
                ) else { continue }

                let caskMissing = (try? !AppTransferStore.exists(reg.cask)) == true
                if caskMissing {
                    guard HomebrewCaskInstallation.realDirectory(reg.volume),
                          (try? Self.volumeUUID(at: reg.volume)) == reg.volumeUUID,
                          (try? !AppTransferStore.exists(reg.external)) == true else { continue }
                    let lock = operationLock.freshInstance()
                    guard lock.tryAcquire() else { continue }
                    defer { lock.release() }
                    do {
                        try lock.recheckWriterAdmission()
                        guard !isVolumePausedOrUnmounting(
                            volumeUUID: reg.volumeUUID,
                            externalPath: reg.external.path,
                            excludedVolumePaths: excludedVolumePaths
                        ) else { continue }
                        if try routing.retireUninstalled(reg) {
                            let localPath = HomebrewCaskRouting.localPath(reg.local)
                            retiredPaths.insert(localPath)
                            result.retiredHomebrewLocals.append(reg.local)
                            try? records.setExpectedPresence(localURL: reg.local, present: false)
                            AppLogger.shared.logContext("更新守护已自动清理已卸载的 Homebrew 应用入口", details: [
                                ("bundle_id", reg.bundleID)
                            ])
                        }
                    } catch {
                        AppLogger.shared.logError("更新守护核对 Homebrew 卸载状态失败", error: error)
                    }
                } else {
                    homebrewLocalPathsToRefresh.insert(URL(fileURLWithPath: reg.local.path).standardizedFileURL.path)
                }
            }
        }

        let allRecords = (try? records.records()) ?? []

        // 2. Silently refresh outdated Stub Portals for active migrated apps.
        for record in allRecords where !record.isRestored && record.expectsLocalEntry {
            let normalizedLocalPath = URL(fileURLWithPath: record.localPath).standardizedFileURL.path
            if retiredPaths.contains(normalizedLocalPath) { continue }
            if let matchingBundleIdentifier,
               record.targetBundleIdentifier != matchingBundleIdentifier,
               !homebrewLocalPathsToRefresh.contains(normalizedLocalPath) {
                continue
            }
            guard !isVolumePausedOrUnmounting(
                volumeUUID: record.volumeUUID,
                externalPath: record.externalPath,
                excludedVolumePaths: excludedVolumePaths
            ) else { continue }

            let local = URL(fileURLWithPath: record.localPath)
            let external = URL(fileURLWithPath: record.externalPath)
            guard FileManager.default.fileExists(atPath: local.path),
                  FileManager.default.fileExists(atPath: external.path) else { continue }
            if let expectedUUID = record.volumeUUID, !expectedUUID.isEmpty,
               (try? Self.volumeUUID(at: external)) != expectedUUID {
                continue
            }
            guard AppPortalMaintenance.entries(at: local).contains(where: {
                ShipItUpdateRecovery.pathsMatch($0.externalURL.path, external.path)
            }) else { continue }
            guard portalNeedsRefresh(localURL: local, externalURL: external) else { continue }

            if refreshPortalAction(local, external) {
                result.refreshedPortals.append(local)
                AppLogger.shared.logContext("更新守护已静默刷新本地应用入口", details: [
                    ("bundle_id", record.targetBundleIdentifier ?? "")
                ])
            }
        }

        // 3. Detect newer real app installed back into local `/Applications` (`待迁出`) without auto-migrating.
        if includeLocalReplacementCheck {
            let existingNotices = loadSavedNotices()
            let existingByPath = Dictionary(existingNotices.map { ($0.localPath, $0) }, uniquingKeysWith: { _, latest in latest })
            var updatedByPath = existingByPath
            let knownLocalPaths = Set(allRecords.map { URL(fileURLWithPath: $0.localPath).standardizedFileURL.path })

            // Prune notices whose records no longer exist at all.
            for path in Array(updatedByPath.keys) where !knownLocalPaths.contains(path) {
                updatedByPath.removeValue(forKey: path)
            }

            for record in allRecords {
                let normalizedLocalPath = URL(fileURLWithPath: record.localPath).standardizedFileURL.path
                if record.isRestored || !record.expectsLocalEntry || retiredPaths.contains(normalizedLocalPath) {
                    updatedByPath.removeValue(forKey: normalizedLocalPath)
                    continue
                }
                if let matchingBundleIdentifier, record.targetBundleIdentifier != matchingBundleIdentifier {
                    continue
                }
                guard let expectedBundleID = record.targetBundleIdentifier, !expectedBundleID.isEmpty else {
                    updatedByPath.removeValue(forKey: normalizedLocalPath)
                    continue
                }

                let local = URL(fileURLWithPath: normalizedLocalPath)
                var localStat = stat()
                guard lstat(local.path, &localStat) == 0,
                      (localStat.st_mode & S_IFMT) == S_IFDIR,
                      !isManagedPortalCheck(local) else {
                    // Local entry is missing, a symlink, or still a managed portal -> no local replacement.
                    updatedByPath.removeValue(forKey: normalizedLocalPath)
                    continue
                }

                // Pause/unmounting safety: preserve prior notice without touching `/Volumes/...`.
                guard !isVolumePausedOrUnmounting(
                    volumeUUID: record.volumeUUID,
                    externalPath: record.externalPath,
                    excludedVolumePaths: excludedVolumePaths
                ) else { continue }

                let external = URL(fileURLWithPath: record.externalPath)
                // If external volume is currently offline (parent missing or volume UUID mismatch), preserve existing notice.
                let externalParent = external.deletingLastPathComponent()
                guard FileManager.default.fileExists(atPath: externalParent.path) else { continue }
                if let expectedUUID = record.volumeUUID, !expectedUUID.isEmpty,
                   (try? Self.volumeUUID(at: externalParent)) != expectedUUID {
                    continue
                }

                var externalStat = stat()
                guard lstat(external.path, &externalStat) == 0,
                      (externalStat.st_mode & S_IFMT) == S_IFDIR else {
                    // Volume is online with matching UUID, yet external old copy is gone -> clear notice.
                    updatedByPath.removeValue(forKey: normalizedLocalPath)
                    continue
                }

                guard let localVer = try? SignatureAppVersion.read(at: local),
                      let extVer = try? SignatureAppVersion.read(at: external),
                      localVer.bundleIdentifier == expectedBundleID,
                      extVer.bundleIdentifier == expectedBundleID,
                      Self.hasReadableExecutable(at: local),
                      Self.isLocalVersionNewer(local: localVer, external: extVer),
                      let localIdentity = try? DataPathIdentity.capture(local) else {
                    updatedByPath.removeValue(forKey: normalizedLocalPath)
                    continue
                }

                let localVersionLabel = Self.displayVersion(localVer)
                let externalVersionLabel = Self.displayVersion(extVer)
                let previous = existingByPath[normalizedLocalPath]
                let alreadyNotified = previous?.localIdentity == localIdentity
                    && previous?.localVersion == localVersionLabel
                    && previous?.notifiedVersion == localVersionLabel

                let notice = PendingLocalReplacement(
                    appName: record.name,
                    bundleIdentifier: expectedBundleID,
                    localPath: normalizedLocalPath,
                    externalPath: record.externalPath,
                    volumeUUID: record.volumeUUID,
                    localVersion: localVersionLabel,
                    externalVersion: externalVersionLabel,
                    localIdentity: localIdentity,
                    notifiedVersion: alreadyNotified ? localVersionLabel : nil
                )
                updatedByPath[normalizedLocalPath] = notice
                if !alreadyNotified {
                    result.newlyDetectedReplacements.append(notice)
                }
            }

            let sortedUpdated = updatedByPath.values.sorted { lhs, rhs in
                let nameOrder = lhs.appName.localizedCaseInsensitiveCompare(rhs.appName)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                return lhs.localPath < rhs.localPath
            }
            if sortedUpdated != existingNotices {
                saveNotices(sortedUpdated)
            }
            result.activeReplacements = sortedUpdated
        }

        return result
    }

    func markReplacementsNotified(_ replacements: [PendingLocalReplacement]) {
        guard !replacements.isEmpty else { return }
        var current = Dictionary(loadSavedNotices().map { ($0.localPath, $0) }, uniquingKeysWith: { _, latest in latest })
        var changed = false
        for item in replacements {
            if var saved = current[item.localPath],
               saved.localIdentity == item.localIdentity,
               saved.localVersion == item.localVersion,
               saved.notifiedVersion != item.localVersion {
                saved.notifiedVersion = item.localVersion
                current[item.localPath] = saved
                changed = true
            }
        }
        if changed {
            let sorted = current.values.sorted { lhs, rhs in
                let nameOrder = lhs.appName.localizedCaseInsensitiveCompare(rhs.appName)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                return lhs.localPath < rhs.localPath
            }
            saveNotices(sorted)
        }
    }

    // MARK: - Helpers

    static func isLocalVersionNewer(local: SignatureAppVersion, external: SignatureAppVersion) -> Bool {
        if let lhs = local.shortVersion, let rhs = external.shortVersion,
           let comparison = ShipItUpdateRecovery.compareVersion(lhs, rhs) {
            if comparison != .orderedSame { return comparison == .orderedDescending }
        }
        if let lhs = local.buildVersion, let rhs = external.buildVersion,
           let comparison = ShipItUpdateRecovery.compareVersion(lhs, rhs) {
            return comparison == .orderedDescending
        }
        return false
    }

    private static func displayVersion(_ version: SignatureAppVersion) -> String {
        if let short = version.shortVersion, !short.isEmpty { return short }
        if let build = version.buildVersion, !build.isEmpty { return build }
        return ""
    }

    private static func hasReadableExecutable(at appURL: URL) -> Bool {
        guard let plist = readInfoPlist(at: appURL),
              let exec = plist["CFBundleExecutable"] as? String,
              !exec.isEmpty,
              exec == (exec as NSString).lastPathComponent,
              exec != ".", exec != ".." else { return false }
        let execURL = appURL.appendingPathComponent("Contents/MacOS").appendingPathComponent(exec)
        var info = stat()
        guard stat(execURL.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              (info.st_mode & 0o111) != 0 else { return false }
        return true
    }

    private static func readInfoPlist(at appURL: URL) -> [String: Any]? {
        let url = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return plist
    }

    private static func volumeUUID(at url: URL) throws -> String? {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return try fresh.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    private func loadSavedNotices() -> [PendingLocalReplacement] {
        guard FileManager.default.fileExists(atPath: noticesFileURL.path) else { return [] }
        do {
            let data = try SignatureRecordFile.data(at: noticesFileURL, maxBytes: 1_048_576)
            return try JSONDecoder().decode([PendingLocalReplacement].self, from: data)
        } catch {
            AppLogger.shared.logError("读取更新守护本机新版提醒记录失败", error: error)
            return []
        }
    }

    private func saveNotices(_ notices: [PendingLocalReplacement]) {
        do {
            try WriterAdmission.recheck(dataDirectory: dataDirectory)
            try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(notices)
            try DurableFileIO.write(data, to: noticesFileURL)
        } catch {
            AppLogger.shared.logError("保存更新守护本机新版提醒记录失败", error: error)
        }
    }
}
