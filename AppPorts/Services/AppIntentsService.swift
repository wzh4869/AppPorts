import AppKit
import Foundation

/// Structured summary returned by the "查询外置盘状态与释放空间" shortcut action.
struct ShortcutDriveSummary: Equatable, Sendable {
    let id: String
    let displayName: String
    let path: String
    let volumeUUID: String?
    let isOnline: Bool
    let isPaused: Bool
    let formatBadge: String
    let availableBytes: Int64?
    let totalBytes: Int64?
    let freedBytes: Int64
    let migratedAppCount: Int
    let mountedVolumeCount: Int
    let unmountedVolumeCount: Int
    let customDirCount: Int
    let dialogSummary: String
}

struct ShortcutEjectResult: Equatable, Sendable {
    let driveName: String
    let message: String
}

struct ShortcutRemountResult: Equatable, Sendable {
    let mountedCount: Int
    let alreadyMountedCount: Int
    let pendingCount: Int
    let encryptedNeedsUnlockCount: Int
    let pausedSkippedCount: Int
    let message: String
}

enum ShortcutActionError: LocalizedError, Equatable, Sendable {
    case appBusy
    case noExternalDriveConfigured
    case driveNotFound(String)
    case driveOffline(String)
    case blockingAppsRunning(driveName: String, appNames: [String])
    case gracefulQuitFailed(appNames: [String])
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .appBusy:
            return "AppPorts 正在执行其他迁移或磁盘操作，请等待完成后重试。".localized
        case .noExternalDriveConfigured:
            return "尚未在 AppPorts 中配置外置存储。".localized
        case .driveNotFound(let name):
            return String(format: "找不到指定的外置存储「%@」。".localized, name)
        case .driveOffline(let name):
            return String(format: "外置存储「%@」当前未连接，请接入后重试。".localized, name)
        case .blockingAppsRunning(let driveName, let appNames):
            return String(
                format: "无法安全弹出「%@」，以下应用正在占用：%@。请先退出这些应用，或在快捷指令中开启“自动温和退出”。".localized,
                driveName,
                appNames.localizedListJoined
            )
        case .gracefulQuitFailed(let appNames):
            return String(
                format: "以下应用未能退出，已取消拔盘（不会强制关闭未保存的工作）：%@".localized,
                appNames.localizedListJoined
            )
        case .operationFailed(let detail):
            return detail
        }
    }
}

/// Testable business layer backing AppPorts' Shortcuts (`AppIntents`) actions.
/// Kept macOS 12+ compatible so the app and test target compile unconditionally.
struct AppIntentsService: Sendable {
    struct Dependencies: Sendable {
        var isAppBusy: @MainActor @Sendable () -> Bool
        var registeredDrives: @MainActor @Sendable () -> [RegisteredExternalDrive]
        var activeDrivePath: @Sendable () -> String?
        var isDriveOnline: @Sendable (URL) -> Bool
        var driveCapacity: @Sendable (URL) -> (available: Int64?, total: Int64?)
        var fileSystemName: @Sendable (URL) -> String?
        var loadPauseSnapshot: @Sendable () -> DiskEjectionPauseStore.Snapshot
        var selectedLibraryImage: @Sendable () -> AppLibraryImageService.Record?
        var inspectBlockingApps: @Sendable (URL, AppLibraryImageService.Record?) async -> [OverviewDashboardModel.ActiveExternalApp]
        var requestGracefulQuit: @Sendable ([OverviewDashboardModel.ActiveExternalApp]) async throws -> Void
        var requestEject: @Sendable (URL) async throws -> DiskEjectionService.RequestOutcome
        var refreshEjectionController: @MainActor @Sendable () async -> Void
        var loadMountRecords: @Sendable () throws -> [ContainerMountRecord]
        var isMountPointMounted: @Sendable (URL) -> Bool
        var loadCustomDirConfigs: @MainActor @Sendable () -> [CustomDirConfig]
        var loadCachedAppSizes: @Sendable () -> [String: AppSizeCacheStore.Entry]
        var loadAppSearchRecords: @Sendable () -> [AppSearchRecord]
        var resumePauses: @Sendable (DiskEjectionPauseStore.Snapshot) throws -> Void
        var remountRecords: @Sendable () async throws -> [ContainerVolumeMigrator.RemountOutcome]
        var recoverSelectedLibraryImage: @Sendable (DiskEjectionPauseStore.Snapshot) async -> Void
        var notifyRecordsDidChange: @MainActor @Sendable () -> Void

        static let live = Dependencies(
            isAppBusy: {
                AppOperationState.shared.isBusy || MigrationTaskCenter.shared.hasUnfinishedJobs
            },
            registeredDrives: {
                let drives = ExternalDriveRegistry.shared.drives
                if !drives.isEmpty { return drives }
                guard let path = UserDefaults.standard.string(forKey: "ExternalDrivePath"), !path.isEmpty else {
                    return []
                }
                let url = URL(fileURLWithPath: path).standardizedFileURL
                let name = url.lastPathComponent.isEmpty ? path : url.lastPathComponent
                return [RegisteredExternalDrive(
                    id: DiskEjectionController.standardizedPath(url.path),
                    path: url.path,
                    displayName: name
                )]
            },
            activeDrivePath: {
                UserDefaults.standard.string(forKey: "ExternalDrivePath")
            },
            isDriveOnline: { url in
                DiskEjectionController.mountedExternalVolumeRoot(for: url) != nil
                    || FileManager.default.fileExists(atPath: url.path)
            },
            driveCapacity: { url in
                let available = DiskUtility.availableCapacity(at: url)
                let total = (try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity)
                    .map(Int64.init)
                return (available: available, total: total)
            },
            fileSystemName: { url in
                BackingEngineRouter.detectFileSystem(at: url)?.displayName
            },
            loadPauseSnapshot: {
                (try? DiskEjectionPauseStore().snapshot()) ?? DiskEjectionPauseStore.Snapshot(pauses: [])
            },
            selectedLibraryImage: {
                AppLibraryImageRecovery.selectedRecord()
            },
            inspectBlockingApps: { url, legacyImage in
                await OverviewDashboardModel.inspectAppsBlockingEjection(
                    externalDriveURL: url,
                    legacyImageRecord: legacyImage
                )
            },
            requestGracefulQuit: { apps in
                try await OverviewDashboardModel.requestGracefulQuit(for: apps)
            },
            requestEject: { url in
                BackingEngineWiring.registerRuntimeDefaults()
                return try await DiskEjectionService().request(at: url)
            },
            refreshEjectionController: {
                await DiskEjectionController.shared.refresh()
            },
            loadMountRecords: {
                try ContainerMountStore.shared.recordsStrict()
            },
            isMountPointMounted: { url in
                DiskUtility.isMountPoint(url)
            },
            loadCustomDirConfigs: {
                CustomDirConfigStore.shared.configs
            },
            loadCachedAppSizes: {
                AppSizeCacheStore.shared.load().entries
            },
            loadAppSearchRecords: {
                (try? AppSearchRecordStore.shared.records()) ?? []
            },
            resumePauses: { snapshot in
                let store = DiskEjectionPauseStore()
                _ = try store.removePauses(matching: { _ in true })
                for image in snapshot.images {
                    for mountPath in image.mountPaths {
                        _ = try? store.resumeManagedImages(under: mountPath)
                    }
                    let parent = URL(fileURLWithPath: image.imagePath).deletingLastPathComponent().path
                    _ = try? store.resumeManagedImages(under: parent)
                }
            },
            remountRecords: {
                BackingEngineWiring.registerRuntimeDefaults()
                let lock = OperationLock()
                guard await lock.acquire(timeout: 5) else {
                    throw ShortcutActionError.appBusy
                }
                defer { lock.release() }
                let migrator = BackingEngineWiring.migrator()
                return await migrator.remountAvailableRecords()
            },
            recoverSelectedLibraryImage: { snapshot in
                BackingEngineWiring.registerRuntimeDefaults()
                await AppLibraryImageRecovery.recoverSelected(ejection: snapshot)
            },
            notifyRecordsDidChange: {
                NotificationCenter.default.post(name: .appPortsRecordsDidChange, object: nil)
            }
        )
    }

    let dependencies: Dependencies

    init(dependencies: Dependencies = .live) {
        self.dependencies = dependencies
    }

    func availableDrives() async -> [RegisteredExternalDrive] {
        await dependencies.registeredDrives()
    }

    func resolveTargetDrive(requestedID: String?) async throws -> RegisteredExternalDrive {
        let drives = await dependencies.registeredDrives()
        guard !drives.isEmpty else {
            throw ShortcutActionError.noExternalDriveConfigured
        }
        if let requestedID, !requestedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = requestedID.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedPath = DiskEjectionController.standardizedPath(trimmed)
            if let matched = drives.first(where: {
                $0.id == trimmed
                    || $0.volumeUUID?.caseInsensitiveCompare(trimmed) == .orderedSame
                    || $0.path == normalizedPath
            }) {
                return matched
            }
            throw ShortcutActionError.driveNotFound(trimmed)
        }
        if let activePath = dependencies.activeDrivePath() {
            let normalized = DiskEjectionController.standardizedPath(activePath)
            if let matched = drives.first(where: { $0.path == normalized }) {
                return matched
            }
        }
        if let online = drives.first(where: { dependencies.isDriveOnline($0.url) }) {
            return online
        }
        return drives[0]
    }

    func ejectExternalDrive(
        driveID: String? = nil,
        gracefullyQuitBlockingApps: Bool = false
    ) async throws -> ShortcutEjectResult {
        if await dependencies.isAppBusy() {
            throw ShortcutActionError.appBusy
        }
        let drive = try await resolveTargetDrive(requestedID: driveID)
        guard dependencies.isDriveOnline(drive.url) else {
            throw ShortcutActionError.driveOffline(drive.displayName)
        }

        let legacyImage = dependencies.selectedLibraryImage().flatMap { record in
            PortalImageLaunchPreparation.contains(drive.path, in: record.libraryPath ?? record.mountPath)
                ? record : nil
        }
        let blockers = await dependencies.inspectBlockingApps(drive.url, legacyImage)
        if !blockers.isEmpty {
            let names = blockers.map(\.name)
            guard gracefullyQuitBlockingApps else {
                throw ShortcutActionError.blockingAppsRunning(driveName: drive.displayName, appNames: names)
            }
            do {
                try await dependencies.requestGracefulQuit(blockers)
            } catch ManualSparseCompactService.CompactError.appsStillRunning(let remaining) {
                throw ShortcutActionError.gracefulQuitFailed(appNames: remaining)
            } catch {
                throw ShortcutActionError.operationFailed(error.localizedDescription)
            }
        }

        let outcome: DiskEjectionService.RequestOutcome
        do {
            outcome = try await dependencies.requestEject(drive.url)
        } catch DiskEjectionError.busy {
            throw ShortcutActionError.appBusy
        } catch {
            throw ShortcutActionError.operationFailed(error.localizedDescription)
        }
        await dependencies.refreshEjectionController()

        let message: String
        switch outcome {
        case .imageUnmounted:
            message = String(format: "已安全卸载「%@」应用库映像，自动挂载已暂停。".localized, drive.displayName)
        case .networkShareRequested:
            message = String(format: "已断开网络存储「%@」上的受管映像并请求断开共享。".localized, drive.displayName)
        case .physicalDiskRequested:
            message = String(format: "已安全断开「%@」上的数据卷并请求弹出硬盘，请在桌面图标消失后拔出。".localized, drive.displayName)
        }
        return ShortcutEjectResult(driveName: drive.displayName, message: message)
    }

    func queryDriveStatus(driveID: String? = nil) async throws -> ShortcutDriveSummary {
        let drive = try await resolveTargetDrive(requestedID: driveID)
        let isOnline = dependencies.isDriveOnline(drive.url)
        let pauses = dependencies.loadPauseSnapshot()
        let isPaused = pauses.blocks(volumeUUIDs: [drive.volumeUUID], paths: [drive.path])
        let capacity: (available: Int64?, total: Int64?) = isOnline ? dependencies.driveCapacity(drive.url) : (available: nil, total: nil)
        let formatBadge = (isOnline ? dependencies.fileSystemName(drive.url) : nil) ?? drive.formatHint ?? "未知格式".localized
        let targetVolumeRoot = ExternalDriveRegistry.externalVolumeRoot(from: drive.path)

        let mountRecords = (try? dependencies.loadMountRecords()) ?? []
        let driveMounts = mountRecords.filter { record in
            ExternalDriveRegistry.belongsToDrive(
                recordPath: record.externalRootPath,
                recordVolumeUUID: record.backingVolumeUUID ?? record.volumeUUID,
                targetURL: drive.url,
                targetVolumeRoot: targetVolumeRoot,
                targetVolumeUUID: drive.volumeUUID
            )
        }
        var mountedVolumeCount = 0
        var unmountedVolumeCount = 0
        var dataFreedBytes: Int64 = 0
        for record in driveMounts {
            if dependencies.isMountPointMounted(record.mountPointURL) {
                mountedVolumeCount += 1
            } else {
                unmountedVolumeCount += 1
            }
            if let used = record.lastKnownLogicalUsedBytes, used > 0 {
                dataFreedBytes += used
            }
        }

        let customDirs = await dependencies.loadCustomDirConfigs()
        let customDirCount = customDirs.filter { config in
            ExternalDriveRegistry.belongsToDrive(
                recordPath: config.externalBasePath,
                recordVolumeUUID: nil,
                targetURL: drive.url,
                targetVolumeRoot: targetVolumeRoot,
                targetVolumeUUID: drive.volumeUUID
            )
        }.count

        let appRecords = dependencies.loadAppSearchRecords().filter { !$0.isRestored }
        let cachedSizes = dependencies.loadCachedAppSizes()
        var migratedAppCount = 0
        var appFreedBytes: Int64 = 0
        for record in appRecords {
            guard ExternalDriveRegistry.belongsToDrive(
                recordPath: record.externalPath,
                recordVolumeUUID: record.volumeUUID,
                targetURL: drive.url,
                targetVolumeRoot: targetVolumeRoot,
                targetVolumeUUID: drive.volumeUUID
            ) else { continue }
            migratedAppCount += 1
            if let entry = cachedSizes[record.externalPath] ?? cachedSizes[record.localPath] {
                appFreedBytes += max(0, entry.bytes)
            }
        }

        let freedBytes = appFreedBytes + dataFreedBytes
        let stateText: String = {
            if !isOnline {
                return isPaused ? "已断开 · 已暂停自动挂载".localized : "未连接".localized
            }
            return isPaused ? "已连接 · 已暂停自动挂载".localized : "已连接".localized
        }()

        var segments: [String] = ["\(drive.displayName)：\(stateText)（\(formatBadge)）"]
        if let available = capacity.available, let total = capacity.total, total > 0 {
            segments.append(String(
                format: "可用 %@ / %@".localized,
                LocalizedByteCountFormatter.string(fromByteCount: available),
                LocalizedByteCountFormatter.string(fromByteCount: total)
            ))
        }
        if freedBytes > 0 {
            segments.append(String(
                format: "已释放约 %@".localized,
                LocalizedByteCountFormatter.string(fromByteCount: freedBytes)
            ))
        }
        let countsSummary = "%d 个应用、%d 个数据卷、%d 个目录".localizedFormat(
            migratedAppCount,
            mountedVolumeCount + unmountedVolumeCount,
            customDirCount
        )
        segments.append(countsSummary)

        return ShortcutDriveSummary(
            id: drive.id,
            displayName: drive.displayName,
            path: drive.path,
            volumeUUID: drive.volumeUUID,
            isOnline: isOnline,
            isPaused: isPaused,
            formatBadge: formatBadge,
            availableBytes: capacity.available,
            totalBytes: capacity.total,
            freedBytes: freedBytes,
            migratedAppCount: migratedAppCount,
            mountedVolumeCount: mountedVolumeCount,
            unmountedVolumeCount: unmountedVolumeCount,
            customDirCount: customDirCount,
            dialogSummary: segments.joined(separator: " · ")
        )
    }

    func remountDataVolumes(resumePausedDrives: Bool = false) async throws -> ShortcutRemountResult {
        if await dependencies.isAppBusy() {
            throw ShortcutActionError.appBusy
        }
        let initialSnapshot = dependencies.loadPauseSnapshot()
        let records = (try? dependencies.loadMountRecords()) ?? []
        var pausedSkippedCount = 0
        var activePauseSnapshot = initialSnapshot
        if resumePausedDrives {
            if !initialSnapshot.pauses.isEmpty || !initialSnapshot.images.isEmpty {
                do {
                    try dependencies.resumePauses(initialSnapshot)
                    activePauseSnapshot = DiskEjectionPauseStore.Snapshot(pauses: [], images: [])
                } catch {
                    throw ShortcutActionError.operationFailed(error.localizedDescription)
                }
            }
        } else {
            pausedSkippedCount = records.filter { initialSnapshot.blocks($0) }.count
        }

        await dependencies.recoverSelectedLibraryImage(activePauseSnapshot)
        let outcomes: [ContainerVolumeMigrator.RemountOutcome]
        do {
            outcomes = try await dependencies.remountRecords()
        } catch let error as ShortcutActionError {
            throw error
        } catch {
            throw ShortcutActionError.operationFailed(error.localizedDescription)
        }

        var mountedCount = 0
        var alreadyMountedCount = 0
        var pendingCount = 0
        var encryptedNeedsUnlockCount = 0
        for outcome in outcomes {
            switch outcome.state {
            case .mounted:
                mountedCount += 1
            case .alreadyMounted:
                alreadyMountedCount += 1
            case .requiresIntervention:
                if outcome.record.isEncrypted == true {
                    encryptedNeedsUnlockCount += 1
                } else {
                    pendingCount += 1
                }
            case .failed, .unavailable:
                pendingCount += 1
            }
        }
        if mountedCount > 0 {
            await dependencies.notifyRecordsDidChange()
        }

        var parts: [String] = []
        if mountedCount > 0 {
            parts.append("新挂回 %d 项".localizedFormat(mountedCount))
        }
        if alreadyMountedCount > 0 {
            parts.append("已在位 %d 项".localizedFormat(alreadyMountedCount))
        }
        if encryptedNeedsUnlockCount > 0 {
            parts.append("需打开 AppPorts 解锁 %d 项加密卷".localizedFormat(encryptedNeedsUnlockCount))
        }
        if pausedSkippedCount > 0 {
            parts.append("已暂停跳过 %d 项".localizedFormat(pausedSkippedCount))
        }
        if pendingCount > 0 {
            parts.append("离线或待处理 %d 项".localizedFormat(pendingCount))
        }
        let message = parts.isEmpty
            ? "当前没有需要重新挂载的数据卷。".localized
            : parts.joined(separator: "，")
        return ShortcutRemountResult(
            mountedCount: mountedCount,
            alreadyMountedCount: alreadyMountedCount,
            pendingCount: pendingCount,
            encryptedNeedsUnlockCount: encryptedNeedsUnlockCount,
            pausedSkippedCount: pausedSkippedCount,
            message: message
        )
    }
}
