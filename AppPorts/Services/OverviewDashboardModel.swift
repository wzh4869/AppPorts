//
//  OverviewDashboardModel.swift
//  AppPorts
//
//  Aggregates external storage status, migrated apps/volumes/images/links,
//  on-demand speed benchmarks, and manual space reclamation for the Overview tab.
//

import AppKit
import Darwin
import Foundation

@MainActor
final class OverviewDashboardModel: ObservableObject {
    enum DetailIconKind: Equatable, Sendable {
        case app
        case volume
        case symlink
        case retainedBackup
    }

    enum RetainedDeletionTarget: Equatable, Sendable {
        case orphanArtifact(URL)
        case signatureMaterial(String)
    }

    enum OrphanArtifactTrashError: LocalizedError, Equatable {
        case invalidLocation
        case stillClaimed
        case runningApplicationInside

        var errorDescription: String? {
            switch self {
            case .invalidLocation:
                return "目标路径不符合安全清理范围，已取消操作。".localized
            case .stillClaimed:
                return "该目录仍被活跃迁移或恢复记录占用，暂不能删除。".localized
            case .runningApplicationInside:
                return "检测到该备份目录中有应用正在运行，请先退出后再删除。".localized
            }
        }
    }

    struct DetailItem: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let subtitle: String
        let status: String
        var sizeBytes: Int64? = nil
        var volumeUUID: String? = nil
        var iconKind: DetailIconKind = .volume
        var iconPath: String? = nil
        var bundleIdentifier: String? = nil
        var launchURL: URL? = nil
        var revealURL: URL? = nil
        var localEntryURL: URL? = nil
        var copyPath: String? = nil
        var isOnline: Bool = true
        var updateBackupReceiptKey: String? = nil
        var retainedDeletionTarget: RetainedDeletionTarget? = nil

        var formattedSize: String? {
            guard let sizeBytes, sizeBytes > 0 else { return nil }
            return LocalizedByteCountFormatter.string(fromByteCount: sizeBytes)
        }
    }

    enum CategoryKind: String, Identifiable {
        case apps
        case apfsVolumes
        case sparseImages
        case symlinks
        case retainedBackups
        case updateBackups

        var id: String { rawValue }
    }

    struct SparseImageActionItem: Identifiable, Equatable, Sendable {
        let id: String
        let displayName: String
        let imagePath: String
        let bandsBytes: Int64
        let virtualCapacityBytes: Int64?
        let usedBytesForCeiling: Int64
        let isNearCapacityCeiling: Bool
        let recommendedExpandedGiB: Int?
        let memberCount: Int
        let isEncrypted: Bool
        let compactTarget: ManualSparseCompactService.Target
        let revealURL: URL
    }

    struct CategorySummary: Identifiable {
        let kind: CategoryKind
        let title: String
        let badge: String?
        let detail: String
        let count: Int
        let countText: String
        let sizeText: String?
        let compactTarget: ManualSparseCompactService.Target?
        let sparseImages: [SparseImageActionItem]
        let revealURL: URL?
        let items: [DetailItem]
        let overflowCount: Int
        let retainedCleanupOperationIDs: [UUID]
        let retainedUpdateBackupKeys: [String]
        let hasManageableDataRetainedCopies: Bool

        var id: CategoryKind { kind }

        init(
            kind: CategoryKind,
            title: String,
            badge: String?,
            detail: String,
            count: Int,
            countText: String,
            sizeText: String?,
            compactTarget: ManualSparseCompactService.Target?,
            sparseImages: [SparseImageActionItem] = [],
            revealURL: URL?,
            items: [DetailItem],
            overflowCount: Int = 0,
            retainedCleanupOperationIDs: [UUID] = [],
            retainedUpdateBackupKeys: [String] = [],
            hasManageableDataRetainedCopies: Bool = false
        ) {
            self.kind = kind
            self.title = title
            self.badge = badge
            self.detail = detail
            self.count = count
            self.countText = countText
            self.sizeText = sizeText
            self.compactTarget = compactTarget
            self.sparseImages = sparseImages
            self.revealURL = revealURL
            self.items = items
            self.overflowCount = overflowCount
            self.retainedCleanupOperationIDs = retainedCleanupOperationIDs
            self.retainedUpdateBackupKeys = retainedUpdateBackupKeys
            self.hasManageableDataRetainedCopies = hasManageableDataRetainedCopies
        }
    }

    struct StorageBreakdown: Equatable, Sendable {
        let totalBytes: Int64
        let usedBytes: Int64
        let availableBytes: Int64
        let appMigrationBytes: Int64
        let dataMigrationBytes: Int64
        let apfsVolumeDataBytes: Int64
        let sparseImageDataBytes: Int64
        let symlinkDataBytes: Int64
        let otherBytes: Int64
        let appCount: Int

        var appPortsTotalBytes: Int64 { appMigrationBytes + dataMigrationBytes }
        var hasAppPortsUsage: Bool { appPortsTotalBytes > 0 }
    }

    struct DriveSnapshot {
        let displayPath: String
        let formatBadge: String
        let isOnline: Bool
        let statusText: String
        let fileSystem: BackingDestinationFileSystem?
        let space: StorageSpaceSnapshot?
        let localSpace: StorageSpaceSnapshot?
        let legacyImageRecord: AppLibraryImageService.Record?
        let isNetworkShare: Bool
    }

    enum UpdateGuardianIssue: Equatable, Sendable {
        case notReady
        case syncError(String)
    }

    enum AttentionKind: String, Identifiable, Equatable, Sendable {
        case appTransferPending
        case updateRecoveryAttention
        case pendingMoveOutApps
        case pendingLedger
        case apfsPassphraseRequired
        case sparsePassphraseRequired
        case sparseRepairNeeded
        case dirtySparseImage
        case sparseCapacityNearLimit
        case lowExternalSpace
        case unmountedVolumes
        case orphanedVolumes
        case leftoverVolumes
        case agentDisabled
        case updateGuardianNotReady
        case signatureIssue

        var id: String { rawValue }
    }

    enum AttentionAction: Equatable {
        case openAppTransferRecoverySheet
        case cleanupAllAppTransfers([UUID])
        case openUpdateRecoveryTask(String?)
        case openPendingRecoverySheet
        case cleanupPendingDataTransfers([UUID])
        case unlockAPFSVolumes([ContainerMountRecord])
        case unlockSparseImage(ContainerMountRecord)
        case repairSparseImage(ContainerMountRecord)
        case expandSparseImage(SparseImageActionItem)
        case compactSparseImage(ManualSparseCompactService.Target)
        case openLeftoverVolumesSheet
        case recheckAndRemount
        case revealInFinder(URL)
        case openSettings
        case openApps
        case repairSingleApp(AppItem)
    }

    struct AttentionItem: Identifiable, Equatable {
        let kind: AttentionKind
        let iconName: String
        let title: String
        let detail: String
        let actionTitle: String
        let action: AttentionAction
        let isActionEnabled: Bool
        let isProminent: Bool
        let secondaryActionTitle: String?
        let secondaryAction: AttentionAction?

        var id: AttentionKind { kind }

        init(
            kind: AttentionKind,
            iconName: String,
            title: String,
            detail: String,
            actionTitle: String,
            action: AttentionAction,
            isActionEnabled: Bool,
            isProminent: Bool,
            secondaryActionTitle: String? = nil,
            secondaryAction: AttentionAction? = nil
        ) {
            self.kind = kind
            self.iconName = iconName
            self.title = title
            self.detail = detail
            self.actionTitle = actionTitle
            self.action = action
            self.isActionEnabled = isActionEnabled
            self.isProminent = isProminent
            self.secondaryActionTitle = secondaryActionTitle
            self.secondaryAction = secondaryAction
        }
    }

    /// Low-space threshold for external storage:
    /// triggers when free space is below 10 GiB, or below 10% AND under 50 GiB
    /// (prevents premature alerts on 2TB/4TB drives that still have hundreds of GB free).
    nonisolated static func isExternalSpaceLow(_ space: StorageSpaceSnapshot) -> Bool {
        guard space.total > 0 else { return false }
        let gib: Int64 = 1_073_741_824
        if space.available < 10 * gib { return true }
        let availableFraction = Double(space.available) / Double(space.total)
        return availableFraction < 0.10 && space.available < 50 * gib
    }

    struct ActiveExternalApp: Identifiable, Equatable, Sendable {
        let pid: pid_t
        let name: String
        let bundleIdentifier: String?
        let bundlePath: String?
        let detail: String
        let isBackgroundProcess: Bool

        init(
            pid: pid_t,
            name: String,
            bundleIdentifier: String?,
            bundlePath: String?,
            detail: String,
            isBackgroundProcess: Bool = false
        ) {
            self.pid = pid
            self.name = name
            self.bundleIdentifier = bundleIdentifier
            self.bundlePath = bundlePath
            self.detail = detail
            self.isBackgroundProcess = isBackgroundProcess
        }

        var id: pid_t { pid }
    }

    struct LsofProcessEntry: Equatable, Sendable {
        let pid: pid_t
        let command: String
    }

    struct OfflineAppEntry: Identifiable, Equatable, Codable, Sendable {
        let id: String
        let name: String
        let appPath: String
        let bundleIdentifier: String?
    }

    struct OfflineVolumeEntry: Identifiable, Equatable, Sendable {
        let id: String
        let appName: String
        let bundleIdentifier: String?
        let directoryName: String
        let mountPointPath: String
        let engineLabel: String
        let isMounted: Bool
    }

    struct LiveExternalSymlink: Equatable, Sendable {
        let originalPath: String
        let destinationPath: String
        let displayName: String
    }

    struct OrphanRetainedArtifact: Equatable, Sendable {
        let url: URL
        let displayTitle: String
        let isExternal: Bool
    }

    nonisolated static let maxPreviewAppsCount = 5

    struct LiveMountedAPFSVolume: Equatable, Codable, Sendable {
        let volumeUUID: String
        let volumeName: String
        let mountPointPath: String
        let appName: String
        let bundleIdentifier: String?
        let directoryName: String
        var isMisplacedAutoMount: Bool = false
        var targetMountPointPath: String? = nil
        var blockReason: String? = nil

        enum CodingKeys: String, CodingKey {
            case volumeUUID, volumeName, mountPointPath, appName, bundleIdentifier, directoryName
            case isMisplacedAutoMount, targetMountPointPath, blockReason
        }

        init(
            volumeUUID: String,
            volumeName: String,
            mountPointPath: String,
            appName: String,
            bundleIdentifier: String?,
            directoryName: String,
            isMisplacedAutoMount: Bool = false,
            targetMountPointPath: String? = nil,
            blockReason: String? = nil
        ) {
            self.volumeUUID = volumeUUID
            self.volumeName = volumeName
            self.mountPointPath = mountPointPath
            self.appName = appName
            self.bundleIdentifier = bundleIdentifier
            self.directoryName = directoryName
            self.isMisplacedAutoMount = isMisplacedAutoMount
            self.targetMountPointPath = targetMountPointPath
            self.blockReason = blockReason
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            volumeUUID = try container.decode(String.self, forKey: .volumeUUID)
            volumeName = try container.decode(String.self, forKey: .volumeName)
            mountPointPath = try container.decode(String.self, forKey: .mountPointPath)
            appName = try container.decode(String.self, forKey: .appName)
            bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
            directoryName = try container.decode(String.self, forKey: .directoryName)
            isMisplacedAutoMount = try container.decodeIfPresent(Bool.self, forKey: .isMisplacedAutoMount) ?? false
            targetMountPointPath = try container.decodeIfPresent(String.self, forKey: .targetMountPointPath)
            blockReason = try container.decodeIfPresent(String.self, forKey: .blockReason)
        }
    }

    enum OfflineClusterEntry: Equatable, Sendable {
        case app(OfflineAppEntry)
        case volume(OfflineVolumeEntry)
    }

    enum OnlineClusterEntry: Equatable, Sendable {
        case app(ActiveExternalApp)
        case volume(OfflineVolumeEntry)
    }

    struct RunningProcessDescriptor: Equatable, Sendable {
        let pid: pid_t
        let name: String
        let bundleIdentifier: String?
        let bundlePath: String?
        let isUserFacing: Bool
    }

    struct TerminableProcess: Equatable, Sendable {
        let pid: pid_t
        let name: String
        let bundlePath: String?
        let activationPolicy: NSApplication.ActivationPolicy
    }

    struct ReconnectProgress: Equatable, Sendable {
        let mountedCount: Int
        let totalCount: Int
        let volumes: [OfflineVolumeEntry]
        let currentMountingName: String?
        let currentMountingVolumeID: String?

        init(
            mountedCount: Int,
            totalCount: Int,
            volumes: [OfflineVolumeEntry],
            currentMountingName: String?,
            currentMountingVolumeID: String? = nil
        ) {
            self.mountedCount = mountedCount
            self.totalCount = totalCount
            self.volumes = volumes
            self.currentMountingName = currentMountingName
            self.currentMountingVolumeID = currentMountingVolumeID
        }

        var fraction: Double { totalCount > 0 ? Double(mountedCount) / Double(totalCount) : 1 }
    }

    struct ReconnectNotice: Equatable, Sendable {
        let text: String
        let isPartial: Bool
    }

    @Published private(set) var drive: DriveSnapshot?
    @Published private(set) var storageBreakdown: StorageBreakdown?
    @Published private(set) var categories: [CategorySummary] = []
    @Published private(set) var totalAppsCount: Int = 0
    @Published private(set) var totalDataItemsCount: Int = 0
    @Published private(set) var isRefreshing: Bool = false
    @Published private(set) var isBenchmarking: Bool = false
    @Published private(set) var benchmarkResultsByTarget: [String: ExternalDriveSpeedBenchmark.Result] = [:]
    @Published private(set) var attentionItems: [AttentionItem] = []
    @Published private(set) var activeExternalApps: [ActiveExternalApp] = []
    @Published private(set) var offlineApps: [OfflineAppEntry] = []
    @Published private(set) var offlineVolumes: [OfflineVolumeEntry] = []
    @Published private(set) var leftoverVolumes: [LeftoverDataVolumeItem] = []

    var mountedVolumes: [OfflineVolumeEntry] {
        Self.prioritizedOnlineVolumes(volumes: offlineVolumes, activeApps: activeExternalApps)
    }
    @Published private(set) var reconnectProgress: ReconnectProgress? = nil
    @Published private(set) var reconnectNotice: ReconnectNotice? = nil
    @Published private(set) var otherDrivesAssetCount: Int = 0
    @Published private(set) var otherDriveAttentionIDs: Set<String> = []
    @Published private(set) var driveStatusesByID: [String: ExternalDriveLiveStatus] = [:]
    @Published private(set) var addablePhysicalDrives: [ExternalVolumeCatalog.Candidate] = []
    @Published private(set) var isLoadingAddableDrives: Bool = false
    @Published private(set) var selectedDriveVolumeUUID: String? = nil
    @Published private(set) var hasSearchExclusionLibrary: Bool? = nil
    @Published var errorMessage: String?
    @Published var statusNotice: String?

    private static let benchmarkDefaultsKey = ExternalDriveSpeedBenchmark.persistedDefaultsKey
    private static let maxPersistedBenchmarks = 20
    private static let offlineAppSnapshotsKey = "overviewOfflineAppSnapshots"
    private static let offlineLiveVolumesKey = "overviewOfflineLiveAPFSVolumes"
    private static let driveNetworkFlagsKey = "overviewDriveNetworkFlags"
    private static let maxOfflineDriveSnapshots = 10
    private static let maxOfflineAppsPerDrive = 80
    private static let reconnectNoticeDisplayDuration: TimeInterval = 5

    private struct OfflineAppSnapshotBook: Codable {
        var drives: [String: [OfflineAppEntry]] = [:]
        var order: [String] = []

        mutating func update(_ entries: [OfflineAppEntry], for key: String, maxDrives: Int) {
            drives[key] = entries
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > maxDrives {
                drives[order.removeFirst()] = nil
            }
        }
    }

    private struct RefreshInputs {
        let externalDriveURL: URL?
        let localApps: [AppItem]
        let externalApps: [AppItem]
        let legacyImageRecord: AppLibraryImageService.Record?
        let suppressVolumeAccess: Bool
        let registeredDrives: [RegisteredExternalDrive]
        let suppressedDriveIDs: Set<String>
    }

    private let store: ContainerMountStore
    private let benchmark: ExternalDriveSpeedBenchmark
    private let defaults: UserDefaults
    private let iconCache: OverviewAppIconCache
    private let isMountPoint: @Sendable (URL) -> Bool
    private let agentReadyProvider: @Sendable () -> Bool
    private let remountActiveProvider: @Sendable () -> Bool
    private let kernelMountTableProvider: @Sendable () -> [String: String]
    private let liveAPFSVolumeDiscoverer: @Sendable (URL) -> [LiveMountedAPFSVolume]
    private let liveSymlinkDiscoverer: @Sendable (URL, String?) -> [LiveExternalSymlink]
    private let appPresenceProvider: (@Sendable ([AppItem], [AppItem]) -> InstalledAppPresenceSnapshot)?
    private let appTransferInventoryProvider: @Sendable () -> AppTransferStore.Inventory
    private let updateRecoveryAttentionProvider: @Sendable () -> [ShipItUpdateRecovery.AttentionSummary]
    private let pendingLocalReplacementsProvider: @Sendable () -> [UpdateGuardianMaintenance.PendingLocalReplacement]
    private let updateRetainedBackupsProvider: @Sendable () -> [ShipItUpdateRecovery.RetainedBackup]
    private let signatureMaterialsProvider: @Sendable () -> [SignatureMaterial]
    private let orphanRetainedArtifactsProvider: @Sendable ([URL], Set<String>) -> [OrphanRetainedArtifact]
    private let updateGuardianIssueProvider: @MainActor () -> UpdateGuardianIssue?
    private let lowSpaceEvaluator: @Sendable (StorageSpaceSnapshot) -> Bool
    private let apfsVolumeUsageProvider: (@Sendable (URL, Set<String>) async -> Int64?)?
    private let apfsVolumeUsageMapProvider: @Sendable (URL, Set<String>) async -> [String: Int64]?
    private let directorySizeProvider: (@Sendable ([String]) async -> Int64)?
    private let directorySizeMapProvider: @Sendable ([String]) async -> [String: Int64]
    private let openFileProbeRunner: any ShellCommandRunning
    private let hasStoredPassphrase: @Sendable (String) -> Bool
    private let hasStoredAPFSPassphrase: @Sendable (String) -> Bool
    private let reconnectGraceDuration: TimeInterval
    private let initialReconnectProbeDuration: TimeInterval
    private let reconnectPostLockGraceDuration: TimeInterval
    private let reconnectMaxDuration: TimeInterval
    private let reconnectPollInterval: TimeInterval

    private var refreshTask: Task<Void, Never>?
    private var addableDrivesTask: Task<Void, Never>?
    private var storageBreakdownTask: Task<Void, Never>?
    private var storageBreakdownGeneration: UInt64 = 0
    private var cachedAPFSBytesByTarget: [String: Int64] = [:]
    private var cachedAPFSUsageMapByTarget: [String: [String: Int64]] = [:]
    private var cachedSymlinkBytesByTarget: [String: Int64] = [:]
    private var cachedSymlinkSizeMapByTarget: [String: [String: Int64]] = [:]
    private var cachedUpdateBackupBytesByTarget: [String: Int64] = [:]
    private var cachedUpdateBackupSizeMapByTarget: [String: [String: Int64]] = [:]
    private var cachedRetainedBackupBytesByTarget: [String: Int64] = [:]
    private var cachedRetainedBackupSizeMapByTarget: [String: [String: Int64]] = [:]
    private var cachedSnapshotsByTarget: [String: ComputedSnapshot] = [:]
    private var cachedBreakdownsByTarget: [String: StorageBreakdown] = [:]
    private var cachedAttentionItemsByTarget: [String: [AttentionItem]] = [:]
    private var lastAppliedTargetKey: String?
    private var benchmarkTask: Task<Void, Never>?
    private var benchmarkGeneration: UInt64 = 0
    private var activeAppsProbeTask: Task<Void, Never>?
    private var activeAppsProbeGeneration: UInt64 = 0
    private var reconnectGraceTask: Task<Void, Never>?
    private var reconnectNoticeTask: Task<Void, Never>?
    private var reconnectTargetKey: String?
    private var lastKnownOnlineByTarget: [String: Bool] = [:]
    private var lastObservedMountedCountByTarget: [String: Int] = [:]
    private var initialProbeAttemptedTargets: Set<String> = []
    private var lastRefreshInputs: RefreshInputs?

    init(
        store: ContainerMountStore = .shared,
        benchmark: ExternalDriveSpeedBenchmark = ExternalDriveSpeedBenchmark(),
        defaults: UserDefaults = .standard,
        iconCache: OverviewAppIconCache? = nil,
        isMountPoint: @escaping @Sendable (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        agentReadyProvider: @escaping @Sendable () -> Bool = {
            BackgroundAgentPreferences.diskMaintenanceEnabled() && ContainerMountAgentInstaller.isInstalled
        },
        remountActiveProvider: @escaping @Sendable () -> Bool = {
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
                && OperationLock.isCurrentlyHeld()
        },
        kernelMountTableProvider: @escaping @Sendable () -> [String: String] = {
            (try? DiskUtility.kernelMountTable()) ?? [:]
        },
        liveAPFSVolumeDiscoverer: @escaping @Sendable (URL) -> [LiveMountedAPFSVolume] = {
            OverviewDashboardModel.discoverLiveAppPortsAPFSVolumes(for: $0)
        },
        liveSymlinkDiscoverer: (@Sendable (URL, String?) -> [LiveExternalSymlink])? = nil,
        appPresenceProvider: (@Sendable ([AppItem], [AppItem]) -> InstalledAppPresenceSnapshot)? = nil,
        appTransferInventoryProvider: (@Sendable () -> AppTransferStore.Inventory)? = nil,
        updateRecoveryAttentionProvider: (@Sendable () -> [ShipItUpdateRecovery.AttentionSummary])? = nil,
        pendingLocalReplacementsProvider: (@Sendable () -> [UpdateGuardianMaintenance.PendingLocalReplacement])? = nil,
        updateRetainedBackupsProvider: (@Sendable () -> [ShipItUpdateRecovery.RetainedBackup])? = nil,
        signatureMaterialsProvider: (@Sendable () -> [SignatureMaterial])? = nil,
        orphanRetainedArtifactsProvider: (@Sendable ([URL], Set<String>) -> [OrphanRetainedArtifact])? = nil,
        updateGuardianIssueProvider: (@MainActor () -> UpdateGuardianIssue?)? = nil,
        lowSpaceEvaluator: @escaping @Sendable (StorageSpaceSnapshot) -> Bool = {
            OverviewDashboardModel.isExternalSpaceLow($0)
        },
        apfsVolumeUsageProvider: (@Sendable (URL, Set<String>) async -> Int64?)? = nil,
        apfsVolumeUsageMapProvider: (@Sendable (URL, Set<String>) async -> [String: Int64]?)? = nil,
        directorySizeProvider: (@Sendable ([String]) async -> Int64)? = nil,
        directorySizeMapProvider: (@Sendable ([String]) async -> [String: Int64])? = nil,
        openFileProbeRunner: any ShellCommandRunning = ProcessCommandRunner(),
        hasStoredPassphrase: @escaping @Sendable (String) -> Bool = { uuid in
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
                return true
            }
            return (try? SparseBundleEncryptionService.shared.passphrase(forVolumeUUID: uuid, interactive: false))?.isEmpty == false
        },
        hasStoredAPFSPassphrase: @escaping @Sendable (String) -> Bool = { uuid in
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
                return true
            }
            return (try? APFSVolumeEncryption.reusablePassphrase(for: uuid))?.isEmpty == false
        },
        reconnectGraceDuration: TimeInterval = 15,
        initialReconnectProbeDuration: TimeInterval = 3,
        reconnectPostLockGraceDuration: TimeInterval = 4,
        reconnectMaxDuration: TimeInterval = 120,
        reconnectPollInterval: TimeInterval = 0.6
    ) {
        self.store = store
        self.benchmark = benchmark
        self.defaults = defaults
        self.iconCache = iconCache ?? .shared
        self.isMountPoint = isMountPoint
        self.agentReadyProvider = agentReadyProvider
        self.remountActiveProvider = remountActiveProvider
        self.kernelMountTableProvider = kernelMountTableProvider
        self.liveAPFSVolumeDiscoverer = liveAPFSVolumeDiscoverer
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.liveSymlinkDiscoverer = liveSymlinkDiscoverer ?? { externalDriveURL, targetVolumeRoot in
            guard !isRunningTests else { return [] }
            return OverviewDashboardModel.discoverLiveExternalSymlinks(
                for: externalDriveURL,
                targetVolumeRoot: targetVolumeRoot
            )
        }
        let defaultPresenceProvider: (@Sendable ([AppItem], [AppItem]) -> InstalledAppPresenceSnapshot)? = isRunningTests
            ? nil
            : { @Sendable localApps, externalApps in
                InstalledAppPresenceSnapshot.capture(localApps: localApps, externalApps: externalApps)
            }
        self.appPresenceProvider = appPresenceProvider ?? defaultPresenceProvider
        self.appTransferInventoryProvider = appTransferInventoryProvider ?? {
            guard !isRunningTests else {
                return AppTransferStore.Inventory(records: [], issues: [])
            }
            return (try? AppTransferStore.shared.inventory())
                ?? AppTransferStore.Inventory(records: [], issues: [])
        }
        self.updateRecoveryAttentionProvider = updateRecoveryAttentionProvider ?? {
            guard !isRunningTests else { return [] }
            return (try? ShipItUpdateRecovery().attentionSummaries()) ?? []
        }
        self.pendingLocalReplacementsProvider = pendingLocalReplacementsProvider ?? {
            guard !isRunningTests else { return [] }
            return UpdateGuardianMaintenance(homebrewRouting: nil).savedLocalReplacements()
        }
        self.updateRetainedBackupsProvider = updateRetainedBackupsProvider ?? {
            guard !isRunningTests else { return [] }
            return (try? ShipItUpdateRecovery().retainedBackups(requireOnlinePresence: true)) ?? []
        }
        self.signatureMaterialsProvider = signatureMaterialsProvider ?? {
            guard !isRunningTests else { return [] }
            return (try? SignatureHistoryStore(backupDirectoryURL: CodeSigner.defaultBackupDirectoryURL).materials()) ?? []
        }
        self.orphanRetainedArtifactsProvider = orphanRetainedArtifactsProvider ?? { externalDirectories, claimedPaths in
            guard !isRunningTests else { return [] }
            return OverviewDashboardModel.discoverOrphanRetainedArtifacts(
                localDirectories: [URL(fileURLWithPath: "/Applications")],
                externalDirectories: externalDirectories,
                claimedPaths: claimedPaths
            )
        }
        self.updateGuardianIssueProvider = updateGuardianIssueProvider ?? {
            guard !isRunningTests else { return nil }
            guard BackgroundAgentPreferences.updateGuardianEnabled() else { return nil }
            guard !AppUpdateController.shared.isInstalling else { return nil }
            let sync = AppLibraryAgentSync.shared
            guard !sync.isSynchronizing else { return nil }
            if let message = sync.errorMessage, !message.isEmpty {
                return .syncError(message)
            }
            if !sync.guardianReady && sync.guardianRetrying {
                return .notReady
            }
            return nil
        }
        self.lowSpaceEvaluator = lowSpaceEvaluator
        let runnerForAPFS = openFileProbeRunner
        self.apfsVolumeUsageProvider = apfsVolumeUsageProvider
        self.apfsVolumeUsageMapProvider = apfsVolumeUsageMapProvider ?? { externalURL, uuids in
            await OverviewDashboardModel.measureAPFSVolumesCapacityMap(
                externalDriveURL: externalURL,
                volumeUUIDs: uuids,
                runner: runnerForAPFS
            )
        }
        self.directorySizeProvider = directorySizeProvider
        self.directorySizeMapProvider = directorySizeMapProvider ?? { paths in
            await OverviewDashboardModel.measureDirectoryPathsSizeMap(paths)
        }
        self.openFileProbeRunner = openFileProbeRunner
        self.hasStoredPassphrase = hasStoredPassphrase
        self.hasStoredAPFSPassphrase = hasStoredAPFSPassphrase
        self.reconnectGraceDuration = reconnectGraceDuration
        self.initialReconnectProbeDuration = initialReconnectProbeDuration
        self.reconnectPostLockGraceDuration = reconnectPostLockGraceDuration
        self.reconnectMaxDuration = reconnectMaxDuration
        self.reconnectPollInterval = reconnectPollInterval
        self.benchmarkResultsByTarget = Self.loadBenchmarks(from: defaults)
    }

    func currentBenchmarkResult(
        for externalURL: URL?,
        suppressVolumeAccess: Bool = false
    ) -> ExternalDriveSpeedBenchmark.Result? {
        guard let externalURL else { return nil }
        let pathKey = externalURL.standardizedFileURL.path
        if suppressVolumeAccess {
            return benchmarkResultsByTarget[pathKey]
        }
        if let key = benchmarkCacheKey(for: externalURL), let hit = benchmarkResultsByTarget[key] {
            return hit
        }
        return benchmarkResultsByTarget[pathKey]
    }

    func benchmarkCacheKey(for externalURL: URL?) -> String? {
        guard let externalURL else { return nil }
        return DiskUtility.mountedVolumeUUID(at: externalURL)?.uppercased() ?? externalURL.standardizedFileURL.path
    }

    /// Returns true only when `unmountingVolumeURL` is the volume containing `externalDriveURL`.
    /// Sibling APFS subvolume relocations (`/Volumes/AppPorts-*` unmounting before mounting into `~`)
    /// must NOT cancel the active reconnect window or trigger ejection yield.
    nonisolated static func shouldYieldForWillUnmount(
        unmountingVolumeURL: URL?,
        externalDriveURL: URL?
    ) -> Bool {
        guard let unmountingVolumeURL, let externalDriveURL else { return false }
        let volumePath = DiskEjectionController.standardizedPath(unmountingVolumeURL.path)
        let targetPath = DiskEjectionController.standardizedPath(externalDriveURL.path)
        return DiskEjectionController.path(targetPath, isWithin: volumePath)
    }

    /// Cancels any in-flight volume probe or speed test immediately so Finder ejection
    /// is never blocked by AppPorts holding a descriptor on the external volume.
    func applySyntheticSnapshot(
        drive: DriveSnapshot?,
        categories: [CategorySummary],
        totalAppsCount: Int,
        totalDataItemsCount: Int,
        attentionItems: [AttentionItem],
        activeExternalApps: [ActiveExternalApp] = [],
        offlineVolumes: [OfflineVolumeEntry] = [],
        leftoverVolumes: [LeftoverDataVolumeItem] = [],
        storageBreakdown: StorageBreakdown? = nil,
        otherDrivesAssetCount: Int = 0,
        otherDriveAttentionIDs: Set<String> = [],
        driveStatusesByID: [String: ExternalDriveLiveStatus] = [:],
        addablePhysicalDrives: [ExternalVolumeCatalog.Candidate] = [],
        isBenchmarking: Bool = false,
        benchmarkResultsByTarget: [String: ExternalDriveSpeedBenchmark.Result]? = nil,
        reconnectProgress: ReconnectProgress? = nil,
        reconnectNotice: ReconnectNotice? = nil,
        selectedDriveVolumeUUID: String? = nil,
        hasSearchExclusionLibrary: Bool? = nil
    ) {
        self.drive = drive
        self.storageBreakdown = storageBreakdown
        self.categories = categories
        self.totalAppsCount = totalAppsCount
        self.totalDataItemsCount = totalDataItemsCount
        self.attentionItems = attentionItems
        self.activeExternalApps = activeExternalApps
        self.offlineVolumes = offlineVolumes
        self.leftoverVolumes = leftoverVolumes
        self.otherDrivesAssetCount = otherDrivesAssetCount
        self.otherDriveAttentionIDs = otherDriveAttentionIDs
        self.driveStatusesByID = driveStatusesByID
        self.addablePhysicalDrives = addablePhysicalDrives
        self.isBenchmarking = isBenchmarking
        if let benchmarkResultsByTarget {
            self.benchmarkResultsByTarget = benchmarkResultsByTarget
        }
        self.reconnectProgress = reconnectProgress
        self.reconnectNotice = reconnectNotice
        self.selectedDriveVolumeUUID = selectedDriveVolumeUUID
        self.hasSearchExclusionLibrary = hasSearchExclusionLibrary
    }

    func yieldForEjection() {
        refreshTask?.cancel()
        refreshTask = nil
        addableDrivesTask?.cancel()
        addableDrivesTask = nil
        isLoadingAddableDrives = false
        storageBreakdownTask?.cancel()
        storageBreakdownTask = nil
        storageBreakdownGeneration &+= 1
        cancelBenchmark()
        cancelActiveAppsProbe()
        isRefreshing = false
        cancelReconnectWindow()
    }

    /// On-demand physical drive discovery for the "+ 添加存储" popover.
    /// Never runs automatically on initial render and cancels immediately on ejection yield.
    func loadAddablePhysicalDrives(
        registeredDrives: [RegisteredExternalDrive],
        suppressVolumeAccess: Bool
    ) {
        addableDrivesTask?.cancel()
        guard !suppressVolumeAccess else {
            addablePhysicalDrives = []
            isLoadingAddableDrives = false
            return
        }
        isLoadingAddableDrives = true
        let existingPaths = Set(registeredDrives.map { DiskEjectionController.standardizedPath($0.path) })
        let existingRoots = Set(registeredDrives.compactMap { ExternalDriveRegistry.externalVolumeRoot(from: $0.path) })
        addableDrivesTask = Task {
            let candidates = await ExternalVolumeCatalog.available()
            guard !Task.isCancelled else { return }
            let filtered = candidates.filter { candidate in
                let candidatePath = DiskEjectionController.standardizedPath(candidate.url.path)
                if existingPaths.contains(candidatePath) { return false }
                if let root = ExternalDriveRegistry.externalVolumeRoot(from: candidatePath),
                   existingRoots.contains(root) {
                    return false
                }
                return true
            }
            self.addablePhysicalDrives = filtered
            self.isLoadingAddableDrives = false
        }
    }

    private func cancelActiveAppsProbe() {
        activeAppsProbeTask?.cancel()
        activeAppsProbeTask = nil
        activeAppsProbeGeneration &+= 1
    }

    func refresh(
        externalDriveURL: URL?,
        localApps: [AppItem] = [],
        externalApps: [AppItem],
        legacyImageRecord: AppLibraryImageService.Record?,
        suppressVolumeAccess: Bool = false,
        registeredDrives: [RegisteredExternalDrive] = [],
        suppressedDriveIDs: Set<String> = [],
        debounceNanoseconds: UInt64 = 0
    ) {
        refreshTask?.cancel()
        isRefreshing = true
        let store = self.store
        let localAppsSnapshot = localApps
        let appsSnapshot = externalApps
        let imageRecord = legacyImageRecord
        let discoverer = self.liveAPFSVolumeDiscoverer
        let symlinkDiscoverer = self.liveSymlinkDiscoverer
        let presenceProvider = self.appPresenceProvider
        let transferInventoryProvider = self.appTransferInventoryProvider
        let updateAttentionProvider = self.updateRecoveryAttentionProvider
        let pendingReplacementsProvider = self.pendingLocalReplacementsProvider
        let updateBackupsProvider = self.updateRetainedBackupsProvider
        let signatureBackupsProvider = self.signatureMaterialsProvider
        let orphanArtifactsProvider = self.orphanRetainedArtifactsProvider
        let mountPointCheck = self.isMountPoint
        let targetKey = externalDriveURL.map { $0.standardizedFileURL.path }
        if targetKey != lastAppliedTargetKey,
           let key = targetKey,
           let cached = cachedSnapshotsByTarget[key] {
            drive = cached.drive
            categories = cached.categories
            totalAppsCount = cached.totalAppsCount
            totalDataItemsCount = cached.totalDataItemsCount
            storageBreakdown = cachedBreakdownsByTarget[key]
            otherDrivesAssetCount = cached.otherDrivesAssetCount
            otherDriveAttentionIDs = cached.otherDriveAttentionIDs
            driveStatusesByID = cached.driveStatusesByID
            leftoverVolumes = cached.leftoverVolumes
            selectedDriveVolumeUUID = cached.selectedDriveVolumeUUID
            hasSearchExclusionLibrary = cached.hasSearchExclusionLibrary
            attentionItems = cachedAttentionItemsByTarget[key] ?? []
            lastAppliedTargetKey = key
        }
        let previousDrive = self.drive
        let knownNetworkFlag = targetKey.flatMap { Self.loadNetworkFlags(from: defaults)[$0] } ?? false
        let inputs = RefreshInputs(
            externalDriveURL: externalDriveURL,
            localApps: localAppsSnapshot,
            externalApps: appsSnapshot,
            legacyImageRecord: imageRecord,
            suppressVolumeAccess: suppressVolumeAccess,
            registeredDrives: registeredDrives,
            suppressedDriveIDs: suppressedDriveIDs
        )
        lastRefreshInputs = inputs

        refreshTask = Task {
            if debounceNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: debounceNanoseconds)
                guard !Task.isCancelled else { return }
            }
            let computed = await Task.detached(priority: .utility) {
                Self.buildSnapshot(
                    store: store,
                    externalDriveURL: externalDriveURL,
                    localApps: localAppsSnapshot,
                    externalApps: appsSnapshot,
                    legacyImageRecord: imageRecord,
                    suppressVolumeAccess: suppressVolumeAccess,
                    previousDrive: previousDrive,
                    knownNetworkFlag: knownNetworkFlag,
                    registeredDrives: registeredDrives,
                    suppressedDriveIDs: suppressedDriveIDs,
                    isMountPoint: mountPointCheck,
                    liveAPFSVolumeDiscoverer: discoverer,
                    liveSymlinkDiscoverer: symlinkDiscoverer,
                    appPresenceProvider: presenceProvider,
                    appTransferInventoryProvider: transferInventoryProvider,
                    updateRecoveryAttentionProvider: updateAttentionProvider,
                    pendingLocalReplacementsProvider: pendingReplacementsProvider,
                    updateRetainedBackupsProvider: updateBackupsProvider,
                    signatureMaterialsProvider: signatureBackupsProvider,
                    orphanRetainedArtifactsProvider: orphanArtifactsProvider
                )
            }.value
            guard !Task.isCancelled else { return }
            self.apply(computed, inputs: inputs, targetKey: targetKey)
        }
    }

    func runSpeedBenchmark(at externalDriveURL: URL?, sampleBytes: Int64? = nil) {
        guard !isBenchmarking, let externalDriveURL else { return }
        benchmarkGeneration &+= 1
        let generation = benchmarkGeneration
        isBenchmarking = true
        errorMessage = nil
        statusNotice = nil
        let cacheKey = benchmarkCacheKey(for: externalDriveURL)
        let pathKey = externalDriveURL.standardizedFileURL.path
        let benchmark = self.benchmark

        benchmarkTask?.cancel()
        benchmarkTask = Task {
            defer {
                if self.benchmarkGeneration == generation {
                    self.isBenchmarking = false
                    self.benchmarkTask = nil
                }
            }
            do {
                let result = try await benchmark.measure(in: externalDriveURL, sampleBytes: sampleBytes)
                guard !Task.isCancelled, self.benchmarkGeneration == generation else { return }
                if let cacheKey {
                    self.benchmarkResultsByTarget[cacheKey] = result
                }
                self.benchmarkResultsByTarget[pathKey] = result
                Self.saveBenchmarks(self.benchmarkResultsByTarget, to: self.defaults)
                self.statusNotice = "测速完成，临时测试文件已清理".localized
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.benchmarkGeneration == generation else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private static func loadBenchmarks(from defaults: UserDefaults) -> [String: ExternalDriveSpeedBenchmark.Result] {
        guard let data = defaults.data(forKey: benchmarkDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: ExternalDriveSpeedBenchmark.Result].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func saveBenchmarks(
        _ results: [String: ExternalDriveSpeedBenchmark.Result],
        to defaults: UserDefaults
    ) {
        var trimmed = results
        if trimmed.count > maxPersistedBenchmarks {
            let sorted = trimmed.sorted { $0.value.measuredAt > $1.value.measuredAt }
            trimmed = Dictionary(uniqueKeysWithValues: sorted.prefix(maxPersistedBenchmarks).map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(trimmed) {
            defaults.set(data, forKey: benchmarkDefaultsKey)
        }
    }

    func cancelBenchmark() {
        benchmarkGeneration &+= 1
        benchmarkTask?.cancel()
        benchmarkTask = nil
        isBenchmarking = false
    }

    // MARK: - Running apps on external storage

    /// Computes active apps from in-memory `NSWorkspace` immediately and, when online and not
    /// suppressed, schedules a single cancellable `lsof +f` probe covering the external volume
    /// root plus all currently mounted APFS subvolumes so apps holding open files (e.g. VS Code,
    /// T3 Code, Antigravity) also show up in the Overview "使用中" bar.
    func refreshActiveExternalApps(
        externalDriveURL: URL?,
        legacyImageRecord: AppLibraryImageService.Record?,
        suppressVolumeAccess: Bool = false,
        includeOpenFileProbe: Bool = true,
        debounceNanoseconds: UInt64 = 0
    ) {
        cancelActiveAppsProbe()
        guard !suppressVolumeAccess, drive?.isOnline == true else {
            activeExternalApps = []
            return
        }
        let workspaceMatches = collectWorkspaceActiveExternalApps(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: legacyImageRecord
        )
        guard includeOpenFileProbe else {
            activeExternalApps = workspaceMatches
            return
        }
        let targetRoots = openFileProbeRoots(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: legacyImageRecord
        )
        guard !targetRoots.isEmpty else {
            activeExternalApps = workspaceMatches
            return
        }

        let runningDescriptors = Self.snapshotRunningProcessDescriptors()
        // Keep still-alive previously detected open-file holders during the ~90ms probe
        // so unrelated app launches/exits do not cause a brief "3 -> 2 -> 3" flicker.
        var provisionalByPID = Dictionary(uniqueKeysWithValues: workspaceMatches.map { ($0.pid, $0) })
        for existing in activeExternalApps where provisionalByPID[existing.pid] == nil {
            if runningDescriptors[existing.pid] != nil
                || (existing.isBackgroundProcess && Self.defaultIsKernelAlive(existing.pid)) {
                provisionalByPID[existing.pid] = existing
            }
        }
        activeExternalApps = provisionalByPID.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        let generation = activeAppsProbeGeneration
        let runner = openFileProbeRunner
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier
        activeAppsProbeTask = Task { [weak self] in
            if debounceNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: debounceNanoseconds)
            }
            guard let self, !Task.isCancelled, self.activeAppsProbeGeneration == generation else { return }
            let freshWorkspaceMatches = self.collectWorkspaceActiveExternalApps(
                externalDriveURL: externalDriveURL,
                legacyImageRecord: legacyImageRecord
            )
            let freshDescriptors = Self.snapshotRunningProcessDescriptors()
            let freshRoots = self.openFileProbeRoots(
                externalDriveURL: externalDriveURL,
                legacyImageRecord: legacyImageRecord
            )
            guard !freshRoots.isEmpty else {
                if self.activeAppsProbeGeneration == generation {
                    self.activeExternalApps = freshWorkspaceMatches
                }
                return
            }
            let resolved = await Self.probeOpenFileHoldingApps(
                targetRoots: freshRoots,
                runningDescriptors: freshDescriptors,
                existingApps: freshWorkspaceMatches,
                runner: runner,
                timeout: 2.5,
                ownPID: ownPID,
                ownBundleID: ownBundleID
            )
            guard !Task.isCancelled,
                  self.activeAppsProbeGeneration == generation,
                  self.drive?.isOnline == true else { return }
            self.activeExternalApps = resolved
        }
    }

    private func collectWorkspaceActiveExternalApps(
        externalDriveURL: URL?,
        legacyImageRecord: AppLibraryImageService.Record?
    ) -> [ActiveExternalApp] {
        Self.collectWorkspaceActiveExternalApps(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: legacyImageRecord,
            mountedVolumes: offlineVolumes.filter(\.isMounted)
        )
    }

    private static func collectWorkspaceActiveExternalApps(
        externalDriveURL: URL?,
        legacyImageRecord: AppLibraryImageService.Record?,
        mountedVolumes: [OfflineVolumeEntry]
    ) -> [ActiveExternalApp] {
        let roots: [String] = [
            externalDriveURL.flatMap { DiskEjectionController.mountedExternalVolumeRoot(for: $0) },
            externalDriveURL?.standardizedFileURL.path,
            legacyImageRecord.map { $0.libraryPath ?? $0.mountPath }
        ].compactMap { $0 }

        var mountedDirectoriesByBundleID: [String: [String]] = [:]
        for entry in mountedVolumes where entry.isMounted {
            guard let identifier = entry.bundleIdentifier, !identifier.isEmpty else { continue }
            let key = identifier.lowercased()
            if !mountedDirectoriesByBundleID[key, default: []].contains(entry.directoryName) {
                mountedDirectoriesByBundleID[key, default: []].append(entry.directoryName)
            }
        }

        var matched: [pid_t: ActiveExternalApp] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let bundleURL = app.bundleURL,
               roots.contains(where: { PortalImageLaunchPreparation.contains(bundleURL.path, in: $0) }) {
                if let hostAppURL = Self.hostApplicationBundleURL(for: bundleURL) {
                    let hostName = FileManager.default.displayName(atPath: hostAppURL.path)
                        .replacingOccurrences(of: ".app", with: "")
                    let extensionName = app.localizedName ?? bundleURL.deletingPathExtension().lastPathComponent
                    matched[app.processIdentifier] = ActiveExternalApp(
                        pid: app.processIdentifier,
                        name: hostName.isEmpty ? extensionName : hostName,
                        bundleIdentifier: Bundle(url: hostAppURL)?.bundleIdentifier ?? app.bundleIdentifier,
                        bundlePath: hostAppURL.standardizedFileURL.path,
                        detail: String(format: "后台扩展正在从外置存储运行（%@）".localized, extensionName)
                    )
                } else {
                    matched[app.processIdentifier] = ActiveExternalApp(
                        pid: app.processIdentifier,
                        name: app.localizedName ?? bundleURL.deletingPathExtension().lastPathComponent,
                        bundleIdentifier: app.bundleIdentifier,
                        bundlePath: bundleURL.standardizedFileURL.path,
                        detail: "正在从外置存储运行".localized
                    )
                }
            } else if let identifier = app.bundleIdentifier?.lowercased(),
                      let directories = mountedDirectoriesByBundleID[identifier],
                      !directories.isEmpty {
                let joined = directories.prefix(3).localizedListJoined
                matched[app.processIdentifier] = ActiveExternalApp(
                    pid: app.processIdentifier,
                    name: app.localizedName ?? identifier,
                    bundleIdentifier: app.bundleIdentifier,
                    bundlePath: app.bundleURL?.standardizedFileURL.path,
                    detail: String(format: "正在使用外置数据目录「%@」".localized, joined)
                )
            }
        }
        return matched.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func openFileProbeRoots(
        externalDriveURL: URL?,
        legacyImageRecord: AppLibraryImageService.Record?
    ) -> [String] {
        Self.collectOpenFileProbeRoots(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: legacyImageRecord,
            mountedVolumePaths: offlineVolumes.filter(\.isMounted).map(\.mountPointPath),
            isMountPoint: isMountPoint,
            kernelMountTable: kernelMountTableProvider()
        )
    }

    nonisolated static func collectOpenFileProbeRoots(
        externalDriveURL: URL?,
        legacyImageRecord: AppLibraryImageService.Record?,
        mountedVolumePaths: [String],
        isMountPoint: (URL) -> Bool,
        kernelMountTable: [String: String]
    ) -> [String] {
        var targetRoots: [String] = []
        var seen: Set<String> = []
        func appendIfSafe(_ rawPath: String?) {
            guard let rawPath, !rawPath.isEmpty else { return }
            let normalized = DiskEjectionController.standardizedPath(rawPath)
            guard normalized != "/", normalized != "/System/Volumes/Data" else { return }
            if seen.insert(normalized).inserted {
                targetRoots.append(normalized)
            }
        }
        let driveMountRoot = externalDriveURL.flatMap { DiskEjectionController.mountedExternalVolumeRoot(for: $0) }
        appendIfSafe(driveMountRoot)
        if let legacyRoot = legacyImageRecord.map({ $0.libraryPath ?? $0.mountPath }) {
            appendIfSafe(legacyRoot)
        }
        // Include every mounted volume sharing the same physical disk / APFS container
        // (even unrecorded sibling partitions or auto-mounted volumes) so ejection checks
        // match the whole-disk scope of Finder ejection.
        for mountPath in containerSiblingMountPaths(
            for: driveMountRoot,
            in: kernelMountTable
        ) {
            appendIfSafe(mountPath)
        }
        for mountPath in mountedVolumePaths {
            let normalized = DiskEjectionController.standardizedPath(mountPath)
            guard normalized != "/", normalized != "/System/Volumes/Data" else { continue }
            if isMountPoint(URL(fileURLWithPath: normalized)) {
                appendIfSafe(normalized)
            }
        }
        return targetRoots
    }

    nonisolated static func containerSiblingMountPaths(
        for driveMountRoot: String?,
        in mountTable: [String: String]
    ) -> [String] {
        guard let driveMountRoot, !driveMountRoot.isEmpty else { return [] }
        let normalizedRoot = DiskEjectionController.standardizedPath(driveMountRoot)
        guard let rootDevice = mountTable.first(where: {
            DiskEjectionController.standardizedPath($0.value) == normalizedRoot
        })?.key,
              let containerPrefix = apfsContainerDevicePrefix(for: rootDevice) else {
            return []
        }
        return mountTable
            .filter { $0.key.hasPrefix(containerPrefix) }
            .map { DiskEjectionController.standardizedPath($0.value) }
            .filter { !$0.isEmpty && $0 != "/" && $0 != "/System/Volumes/Data" }
            .sorted()
    }

    static func snapshotRunningProcessDescriptors() -> [pid_t: RunningProcessDescriptor] {
        var runningDescriptors: [pid_t: RunningProcessDescriptor] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            let pid = app.processIdentifier
            let bundlePath = app.bundleURL?.standardizedFileURL.path
            let isUserFacing = app.activationPolicy == .regular || app.activationPolicy == .accessory
            runningDescriptors[pid] = RunningProcessDescriptor(
                pid: pid,
                name: app.localizedName
                    ?? app.bundleURL?.deletingPathExtension().lastPathComponent
                    ?? String(pid),
                bundleIdentifier: app.bundleIdentifier,
                bundlePath: bundlePath,
                isUserFacing: isUserFacing
            )
        }
        return runningDescriptors
    }

    /// Shared standalone blocker probe used by both the sidebar `DiskEjectionControls`
    /// and any entry point that does not hold a live `OverviewDashboardModel` instance.
    static func inspectAppsBlockingEjection(
        externalDriveURL: URL,
        legacyImageRecord: AppLibraryImageService.Record?,
        store: ContainerMountStore = .shared,
        isMountPoint: @escaping @Sendable (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        liveAPFSVolumeDiscoverer: @escaping @Sendable (URL) -> [LiveMountedAPFSVolume] = {
            OverviewDashboardModel.discoverLiveAppPortsAPFSVolumes(for: $0)
        },
        kernelMountTableProvider: @escaping @Sendable () -> [String: String] = {
            (try? DiskUtility.kernelMountTable()) ?? [:]
        },
        runner: any ShellCommandRunning = ProcessCommandRunner(),
        timeout: TimeInterval = 3
    ) async -> [ActiveExternalApp] {
        let allMounts = (try? store.recordsForInspection().mounts) ?? []
        let targetRoot = DiskEjectionController.mountedExternalVolumeRoot(for: externalDriveURL)
            ?? ExternalDriveRegistry.externalVolumeRoot(from: externalDriveURL.path)
        let targetUUID = DiskUtility.mountedVolumeUUID(at: externalDriveURL)?.uppercased()
        let mounts = allMounts.filter { mount in
            ExternalDriveRegistry.belongsToDrive(
                recordPath: mount.imagePath ?? mount.externalRootPath,
                recordVolumeUUID: mount.backingVolumeUUID,
                targetURL: externalDriveURL,
                targetVolumeRoot: targetRoot,
                targetVolumeUUID: targetUUID
            )
        }
        let liveVolumes = liveAPFSVolumeDiscoverer(externalDriveURL).filter { !$0.isMisplacedAutoMount }
        let mountedVolumes = makeOfflineVolumes(
            from: mounts,
            extraLiveVolumes: liveVolumes,
            isMountPoint: isMountPoint
        ).filter(\.isMounted)
        let existing = collectWorkspaceActiveExternalApps(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: legacyImageRecord,
            mountedVolumes: mountedVolumes
        )
        let targetRoots = collectOpenFileProbeRoots(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: legacyImageRecord,
            mountedVolumePaths: mountedVolumes.map(\.mountPointPath),
            isMountPoint: isMountPoint,
            kernelMountTable: kernelMountTableProvider()
        )
        guard !targetRoots.isEmpty else { return existing }
        let runningDescriptors = snapshotRunningProcessDescriptors()
        return await probeOpenFileHoldingApps(
            targetRoots: targetRoots,
            runningDescriptors: runningDescriptors,
            existingApps: existing,
            runner: runner,
            timeout: timeout,
            ownPID: ProcessInfo.processInfo.processIdentifier,
            ownBundleID: Bundle.main.bundleIdentifier
        )
    }

    /// On-demand check executed when the user clicks Safe Eject.
    /// Runs a single bounded `lsof +f` across the external volume root and all mounted APFS
    /// subvolumes so local apps holding open files on any external mount are included in the
    /// graceful-quit prompt.
    func inspectAppsBlockingEjection(
        externalDriveURL: URL,
        legacyImageRecord: AppLibraryImageService.Record?,
        runner: (any ShellCommandRunning)? = nil,
        timeout: TimeInterval = 3
    ) async -> [ActiveExternalApp] {
        refreshActiveExternalApps(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: legacyImageRecord,
            suppressVolumeAccess: false,
            includeOpenFileProbe: false
        )
        let existing = activeExternalApps
        let targetRoots = openFileProbeRoots(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: legacyImageRecord
        )
        guard !targetRoots.isEmpty else { return existing }

        let runningDescriptors = Self.snapshotRunningProcessDescriptors()
        let effectiveRunner = runner ?? openFileProbeRunner
        let resolved = await Self.probeOpenFileHoldingApps(
            targetRoots: targetRoots,
            runningDescriptors: runningDescriptors,
            existingApps: existing,
            runner: effectiveRunner,
            timeout: timeout,
            ownPID: ProcessInfo.processInfo.processIdentifier,
            ownBundleID: Bundle.main.bundleIdentifier
        )
        if drive?.isOnline == true {
            activeExternalApps = resolved
        }
        return resolved
    }

    nonisolated static func probeOpenFileHoldingApps(
        targetRoots: [String],
        runningDescriptors: [pid_t: RunningProcessDescriptor],
        existingApps: [ActiveExternalApp],
        runner: any ShellCommandRunning,
        timeout: TimeInterval,
        ownPID: pid_t,
        ownBundleID: String?
    ) async -> [ActiveExternalApp] {
        guard !targetRoots.isEmpty else { return existingApps }
        return await Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return existingApps }
            guard let result = try? await runner.run(
                executable: "/usr/sbin/lsof",
                arguments: ["-nP", "-F", "pc", "+f", "--"] + targetRoots,
                timeout: timeout
            ), !result.timedOut, [0, 1].contains(result.status) else {
                return existingApps
            }
            let entries = Self.parseLsofEntries(from: result.stdoutText, excludingPID: ownPID)
            guard !entries.isEmpty else { return existingApps }
            let commandNames = Dictionary(uniqueKeysWithValues: entries.map { ($0.pid, $0.command) })
            return Self.resolveHoldingApps(
                lsofPIDs: entries.map(\.pid),
                runningApps: runningDescriptors,
                parentLookup: Self.parentPID(of:),
                existingApps: existingApps,
                ownPID: ownPID,
                ownBundleIdentifier: ownBundleID,
                commandNames: commandNames,
                executablePathLookup: Self.executablePath(of:)
            )
        }.value
    }

    nonisolated static func parseLsofEntries(
        from stdout: String,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [LsofProcessEntry] {
        var entries: [LsofProcessEntry] = []
        var indexByPID: [pid_t: Int] = [:]
        var currentPID: pid_t?
        for rawLine in stdout.split(whereSeparator: \.isNewline) {
            guard let tag = rawLine.first else { continue }
            if tag == "p" {
                if let pid = pid_t(rawLine.dropFirst()), pid > 0, pid != excludingPID {
                    currentPID = pid
                    if indexByPID[pid] == nil {
                        indexByPID[pid] = entries.count
                        entries.append(LsofProcessEntry(pid: pid, command: ""))
                    }
                } else {
                    currentPID = nil
                }
            } else if tag == "c", let pid = currentPID, let idx = indexByPID[pid] {
                if entries[idx].command.isEmpty {
                    entries[idx] = LsofProcessEntry(pid: pid, command: String(rawLine.dropFirst()))
                }
            }
        }
        return entries
    }

    nonisolated static func parseLsofPIDs(
        from stdout: String,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [pid_t] {
        parseLsofEntries(from: stdout, excludingPID: excludingPID).map(\.pid)
    }

    nonisolated static func parentPID(of pid: pid_t) -> pid_t? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let ppid = pid_t(info.pbi_ppid)
        return ppid > 0 && ppid != pid ? ppid : nil
    }

    nonisolated static func executablePath(of pid: pid_t) -> String? {
        guard pid > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    nonisolated static func isTrackableBackgroundProcess(
        pid: pid_t,
        command: String?,
        executablePath: String?,
        runningDescriptor: RunningProcessDescriptor?
    ) -> Bool {
        guard pid > 1 else { return false }
        let ignoredCommands: Set<String> = [
            "lsof", "mds", "mds_stores", "mdworker", "mdworker_shared", "mdimport",
            "fseventsd", "revisiond", "quicklookd", "qlmanage", "fileproviderd",
            "bird", "cloudd", "cfprefsd", "distnoted", "secd", "lsd", "coreservicesd"
        ]
        if let command, !command.isEmpty, ignoredCommands.contains(command.lowercased()) {
            return false
        }
        if let executablePath, !executablePath.isEmpty {
            let normalized = DiskEjectionController.standardizedPath(executablePath)
            let ignoredPrefixes = [
                "/System/Library/",
                "/usr/libexec/",
                "/sbin/",
                "/usr/sbin/"
            ]
            if ignoredPrefixes.contains(where: { normalized.hasPrefix($0) }) {
                return false
            }
            let base = URL(fileURLWithPath: normalized).lastPathComponent.lowercased()
            if ignoredCommands.contains(base) {
                return false
            }
        }
        if let descriptor = runningDescriptor {
            if let bid = descriptor.bundleIdentifier?.lowercased(),
               bid.hasPrefix("com.apple."),
               let path = descriptor.bundlePath,
               (path.hasPrefix("/System/") || path.hasPrefix("/Library/Apple/")) {
                return false
            }
        }
        let hasName = !(command ?? "").isEmpty || !(executablePath ?? "").isEmpty
        return hasName
    }

    nonisolated static func outermostAppBundlePath(for path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let normalized = DiskEjectionController.standardizedPath(path)
        if let range = normalized.range(of: ".app/Contents/", options: .caseInsensitive) {
            return String(normalized[normalized.startIndex..<range.lowerBound]) + ".app"
        }
        if normalized.lowercased().hasSuffix(".app") {
            return normalized
        }
        return nil
    }

    nonisolated static func resolveHoldingApps(
        lsofPIDs: [pid_t],
        runningApps: [pid_t: RunningProcessDescriptor],
        parentLookup: (pid_t) -> pid_t?,
        existingApps: [ActiveExternalApp],
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        commandNames: [pid_t: String] = [:],
        executablePathLookup: (pid_t) -> String? = { _ in nil }
    ) -> [ActiveExternalApp] {
        let ignoredBundleIDs: Set<String> = [
            "com.apple.finder",
            "com.apple.dock",
            "com.apple.systemuiserver",
            "com.apple.windowserver",
            "com.apple.loginwindow",
            "com.apple.spotlight"
        ]
        let ownBundleLower = ownBundleIdentifier?.lowercased()

        func isExcludedSystemOrSelf(_ app: RunningProcessDescriptor) -> Bool {
            if app.pid == ownPID { return true }
            if let bid = app.bundleIdentifier?.lowercased(),
               bid == ownBundleLower || ignoredBundleIDs.contains(bid) {
                return true
            }
            if let path = app.bundlePath, path.hasPrefix("/System/Library/CoreServices/") {
                return true
            }
            return false
        }

        func isEligible(_ app: RunningProcessDescriptor) -> Bool {
            guard app.isUserFacing, !isExcludedSystemOrSelf(app) else { return false }
            return true
        }

        var mergedByPID: [pid_t: ActiveExternalApp] = [:]
        var coveredOuterBundles: Set<String> = []
        for app in existingApps {
            mergedByPID[app.pid] = app
            if let outer = outermostAppBundlePath(for: app.bundlePath)?.lowercased() {
                coveredOuterBundles.insert(outer)
            }
        }

        for rawPID in lsofPIDs {
            var current: pid_t? = rawPID
            var visited: Set<pid_t> = []
            var chosen: RunningProcessDescriptor?
            var chosenOuterBundle: String?
            var excludedByAncestor = false

            for _ in 0..<16 {
                guard let pid = current, pid > 1, visited.insert(pid).inserted else { break }
                if pid == ownPID {
                    chosen = nil
                    excludedByAncestor = true
                    break
                }
                if let candidate = runningApps[pid] {
                    if isExcludedSystemOrSelf(candidate) {
                        chosen = nil
                        excludedByAncestor = true
                        break
                    }
                    let candidateOuter = outermostAppBundlePath(for: candidate.bundlePath)?.lowercased()
                    if let existingOuter = chosenOuterBundle {
                        if candidateOuter == existingOuter, isEligible(candidate) {
                            chosen = candidate
                        } else if candidateOuter != nil {
                            break
                        }
                    } else if isEligible(candidate) {
                        chosen = candidate
                        chosenOuterBundle = candidateOuter
                        if candidateOuter == nil { break }
                    }
                }
                current = parentLookup(pid)
            }

            if excludedByAncestor { continue }

            if let app = chosen {
                if mergedByPID[app.pid] != nil { continue }
                if let outer = outermostAppBundlePath(for: app.bundlePath)?.lowercased(),
                   coveredOuterBundles.contains(outer) {
                    continue
                }
                mergedByPID[app.pid] = ActiveExternalApp(
                    pid: app.pid,
                    name: app.name,
                    bundleIdentifier: app.bundleIdentifier,
                    bundlePath: app.bundlePath,
                    detail: "正在打开外置存储中的文件".localized
                )
                if let outer = outermostAppBundlePath(for: app.bundlePath)?.lowercased() {
                    coveredOuterBundles.insert(outer)
                }
            } else {
                guard mergedByPID[rawPID] == nil else { continue }
                let execPath = executablePathLookup(rawPID)
                let command = commandNames[rawPID]
                guard isTrackableBackgroundProcess(
                    pid: rawPID,
                    command: command,
                    executablePath: execPath,
                    runningDescriptor: runningApps[rawPID]
                ) else { continue }
                let displayName: String = {
                    if let execPath, !execPath.isEmpty {
                        return URL(fileURLWithPath: execPath).lastPathComponent
                    }
                    if let command, !command.isEmpty {
                        return command
                    }
                    return String(rawPID)
                }()
                mergedByPID[rawPID] = ActiveExternalApp(
                    pid: rawPID,
                    name: displayName,
                    bundleIdentifier: nil,
                    bundlePath: execPath,
                    detail: String(format: "后台进程（PID %d）正在占用外置存储".localized, rawPID),
                    isBackgroundProcess: true
                )
            }
        }

        return mergedByPID.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    nonisolated static func prioritizedOfflineClusterEntries(
        apps: [OfflineAppEntry],
        volumes: [OfflineVolumeEntry],
        limit: Int = 7
    ) -> [OfflineClusterEntry] {
        guard limit > 0 else { return [] }
        var result: [OfflineClusterEntry] = []
        var seenBundleIDs: Set<String> = []
        var seenAppPaths: Set<String> = []

        for app in apps {
            guard result.count < limit else { return result }
            if let bid = app.bundleIdentifier?.lowercased(), !bid.isEmpty {
                guard seenBundleIDs.insert(bid).inserted else { continue }
            } else {
                guard seenAppPaths.insert(app.appPath).inserted else { continue }
            }
            result.append(.app(app))
        }

        for volume in volumes {
            guard result.count < limit else { return result }
            guard let bid = volume.bundleIdentifier?.lowercased(), !bid.isEmpty else { continue }
            guard seenBundleIDs.insert(bid).inserted else { continue }
            result.append(.volume(volume))
        }

        if result.count < limit,
           let genericVolume = volumes.first(where: { ($0.bundleIdentifier ?? "").isEmpty }) {
            result.append(.volume(genericVolume))
        }

        return result
    }

    nonisolated static func prioritizedOnlineVolumes(
        volumes: [OfflineVolumeEntry],
        activeApps: [ActiveExternalApp]
    ) -> [OfflineVolumeEntry] {
        let activeBundleIDs = Set(
            activeApps.compactMap { app -> String? in
                guard let bid = app.bundleIdentifier?.lowercased(), !bid.isEmpty else { return nil }
                return bid
            }
        )
        return volumes
            .filter(\.isMounted)
            .sorted { lhs, rhs in
                let lhsActive = lhs.bundleIdentifier.map { activeBundleIDs.contains($0.lowercased()) } ?? false
                let rhsActive = rhs.bundleIdentifier.map { activeBundleIDs.contains($0.lowercased()) } ?? false
                if lhsActive != rhsActive { return lhsActive }
                let appOrder = lhs.appName.localizedCaseInsensitiveCompare(rhs.appName)
                if appOrder != .orderedSame { return appOrder == .orderedAscending }
                return lhs.directoryName.localizedCaseInsensitiveCompare(rhs.directoryName) == .orderedAscending
            }
    }

    nonisolated static func prioritizedOnlineClusterEntries(
        apps: [ActiveExternalApp],
        volumes: [OfflineVolumeEntry],
        limit: Int = 6
    ) -> [OnlineClusterEntry] {
        guard limit > 0 else { return [] }
        var result: [OnlineClusterEntry] = []
        var seenBundleIDs: Set<String> = []
        var seenAppKeys: Set<String> = []

        for app in apps {
            guard result.count < limit else { return result }
            if let bid = app.bundleIdentifier?.lowercased(), !bid.isEmpty {
                guard seenBundleIDs.insert(bid).inserted else { continue }
            } else {
                let key = app.bundlePath?.lowercased() ?? "pid:\(app.pid)"
                guard seenAppKeys.insert(key).inserted else { continue }
            }
            result.append(.app(app))
        }

        for volume in volumes where volume.isMounted {
            guard result.count < limit else { return result }
            guard let bid = volume.bundleIdentifier?.lowercased(), !bid.isEmpty else { continue }
            guard seenBundleIDs.insert(bid).inserted else { continue }
            result.append(.volume(volume))
        }

        if result.count < limit,
           let genericVolume = volumes.first(where: { $0.isMounted && ($0.bundleIdentifier ?? "").isEmpty }) {
            result.append(.volume(genericVolume))
        }

        return result
    }

    nonisolated static func hostApplicationBundleURL(for url: URL) -> URL? {
        let standardized = url.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "appex"
                || standardized.path.contains(".app/Contents/") else {
            return nil
        }
        var current = standardized.deletingLastPathComponent()
        while current.path != "/" && !current.path.isEmpty {
            if current.pathExtension.lowercased() == "app" {
                return current
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    /// Returns true only for stateless headless `.appex` system extensions (e.g. QuickLook
    /// thumbnailers, Finder integrations) that ignore AppleEvent `NSRunningApplication.terminate()`.
    nonisolated static func isHeadlessAppExtension(
        bundlePath: String?,
        activationPolicy: NSApplication.ActivationPolicy
    ) -> Bool {
        guard activationPolicy == .prohibited, let bundlePath, !bundlePath.isEmpty else {
            return false
        }
        let lower = bundlePath.lowercased()
        return lower.hasSuffix(".appex") || lower.contains(".appex/")
    }

    private nonisolated static func defaultIsKernelAlive(_ pid: pid_t) -> Bool {
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    private static func snapshotTerminableProcesses() -> [TerminableProcess] {
        NSWorkspace.shared.runningApplications
            .filter { !$0.isTerminated }
            .map { app in
                TerminableProcess(
                    pid: app.processIdentifier,
                    name: app.localizedName
                        ?? app.bundleURL?.deletingPathExtension().lastPathComponent
                        ?? String(app.processIdentifier),
                    bundlePath: app.bundleURL?.standardizedFileURL.path,
                    activationPolicy: app.activationPolicy
                )
            }
    }

    /// Requests graceful termination and waits briefly.
    /// - Regular GUI apps strictly receive `NSRunningApplication.terminate()` only (never force-killed)
    ///   so unsaved user work is never lost.
    /// - Non-GUI background CLI processes (`backgroundProcessNames`) strictly receive POSIX `SIGTERM`
    ///   only (never `SIGKILL`) so running tools/scripts can shut down cleanly.
    /// - Stateless headless `.appex` extensions (`.prohibited`) ignore AppleEvent `terminate()`, so they
    ///   receive `SIGTERM` first and only escalate to `forceTerminate()` if still alive after
    ///   `extensionForceGracePeriod`.
    static func terminateApplicationsGracefully(
        targetPIDs: Set<pid_t>,
        backgroundProcessNames: [pid_t: String] = [:],
        timeout: TimeInterval = 10,
        extensionForceGracePeriod: TimeInterval = 2,
        pollIntervalNanoseconds: UInt64 = 200_000_000,
        runningSnapshot: @MainActor () -> [TerminableProcess] = OverviewDashboardModel.snapshotTerminableProcesses,
        sendTerminate: (pid_t) -> Void = { pid in
            _ = NSRunningApplication(processIdentifier: pid)?.terminate()
        },
        sendSigterm: (pid_t) -> Void = { pid in
            _ = Darwin.kill(pid, SIGTERM)
        },
        sendForceTerminate: (pid_t) -> Void = { pid in
            if let app = NSRunningApplication(processIdentifier: pid) {
                if !app.forceTerminate() {
                    _ = Darwin.kill(pid, SIGKILL)
                }
            } else {
                _ = Darwin.kill(pid, SIGKILL)
            }
        },
        isKernelAlive: (pid_t) -> Bool = OverviewDashboardModel.defaultIsKernelAlive
    ) async throws {
        guard !targetPIDs.isEmpty else { return }
        let snapshotByPID = Dictionary(uniqueKeysWithValues: runningSnapshot().map { ($0.pid, $0) })

        var activeTargetPIDs: Set<pid_t> = []
        var extensionPIDs: Set<pid_t> = []
        for pid in targetPIDs where isKernelAlive(pid) {
            if let proc = snapshotByPID[pid] {
                activeTargetPIDs.insert(pid)
                if isHeadlessAppExtension(bundlePath: proc.bundlePath, activationPolicy: proc.activationPolicy) {
                    extensionPIDs.insert(pid)
                    sendSigterm(pid)
                } else if backgroundProcessNames[pid] != nil {
                    sendSigterm(pid)
                } else {
                    sendTerminate(pid)
                }
            } else if backgroundProcessNames[pid] != nil {
                activeTargetPIDs.insert(pid)
                sendSigterm(pid)
            }
        }
        guard !activeTargetPIDs.isEmpty else { return }

        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        let extensionForceDeadline = start.addingTimeInterval(min(timeout, extensionForceGracePeriod))
        var escalatedExtensions = false

        func remainingAliveTargets() -> [(pid: pid_t, name: String)] {
            let currentSnapshot = Dictionary(uniqueKeysWithValues: runningSnapshot().map { ($0.pid, $0) })
            var alive: [(pid: pid_t, name: String)] = []
            for pid in activeTargetPIDs.sorted() where isKernelAlive(pid) {
                if let proc = currentSnapshot[pid] {
                    alive.append((pid, proc.name))
                } else if let bgName = backgroundProcessNames[pid] {
                    alive.append((pid, bgName))
                }
            }
            return alive
        }

        while Date() < deadline {
            try Task.checkCancellation()
            let stillAlive = remainingAliveTargets()
            if stillAlive.isEmpty { return }
            if !escalatedExtensions, !extensionPIDs.isEmpty, Date() >= extensionForceDeadline {
                escalatedExtensions = true
                for item in stillAlive where extensionPIDs.contains(item.pid) {
                    sendForceTerminate(item.pid)
                }
            }
            try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }

        let remaining = remainingAliveTargets().map(\.name)
        if !remaining.isEmpty {
            throw ManualSparseCompactService.CompactError.appsStillRunning(remaining)
        }
    }

    /// Requests graceful termination and waits briefly. Never force-kills an app
    /// or background CLI process that may still hold unsaved work.
    static func requestGracefulQuit(for apps: [ActiveExternalApp], timeout: TimeInterval = 10) async throws {
        guard !apps.isEmpty else { return }
        let bgNames = Dictionary(
            uniqueKeysWithValues: apps.filter(\.isBackgroundProcess).map { ($0.pid, $0.name) }
        )
        try await terminateApplicationsGracefully(
            targetPIDs: Set(apps.map(\.pid)),
            backgroundProcessNames: bgNames,
            timeout: timeout
        )
    }

    func requestGracefulQuit(for apps: [ActiveExternalApp], timeout: TimeInterval = 10) async throws {
        try await Self.requestGracefulQuit(for: apps, timeout: timeout)
    }

    func quitSingleApp(_ app: ActiveExternalApp) {
        if app.isBackgroundProcess {
            let pid = app.pid
            let name = app.name
            Task { [weak self] in
                try? await Self.terminateApplicationsGracefully(
                    targetPIDs: [pid],
                    backgroundProcessNames: [pid: name],
                    timeout: 3
                )
                guard let self, let inputs = self.lastRefreshInputs else { return }
                self.refreshActiveExternalApps(
                    externalDriveURL: inputs.externalDriveURL,
                    legacyImageRecord: inputs.legacyImageRecord,
                    suppressVolumeAccess: inputs.suppressVolumeAccess
                )
            }
            return
        }
        guard let running = NSRunningApplication(processIdentifier: app.pid), !running.isTerminated else { return }
        let realBundlePath = running.bundleURL?.standardizedFileURL.path
        if Self.isHeadlessAppExtension(bundlePath: realBundlePath, activationPolicy: running.activationPolicy) {
            let pid = running.processIdentifier
            Task { [weak self] in
                try? await Self.terminateApplicationsGracefully(
                    targetPIDs: [pid],
                    timeout: 3,
                    extensionForceGracePeriod: 1.5
                )
                guard let self, let inputs = self.lastRefreshInputs else { return }
                self.refreshActiveExternalApps(
                    externalDriveURL: inputs.externalDriveURL,
                    legacyImageRecord: inputs.legacyImageRecord,
                    suppressVolumeAccess: inputs.suppressVolumeAccess
                )
            }
        } else {
            _ = running.terminate()
        }
    }

    func dismissReconnectNotice() {
        reconnectNoticeTask?.cancel()
        reconnectNoticeTask = nil
        reconnectNotice = nil
    }

    // MARK: - Snapshot application (MainActor)

    private func apply(_ computed: ComputedSnapshot, inputs: RefreshInputs, targetKey: String?) {
        drive = computed.drive
        categories = computed.categories
        totalAppsCount = computed.totalAppsCount
        totalDataItemsCount = computed.totalDataItemsCount
        leftoverVolumes = computed.leftoverVolumes
        isRefreshing = false

        let isOnline = computed.drive?.isOnline == true
        let effectiveLiveExtra: [LiveMountedAPFSVolume]
        if isOnline && !inputs.suppressVolumeAccess {
            effectiveLiveExtra = computed.liveExtraAPFSVolumes
            persistLiveAPFSVolumes(effectiveLiveExtra, for: targetKey)
        } else if let targetKey {
            effectiveLiveExtra = Self.loadLiveAPFSVolumes(from: defaults)[targetKey] ?? []
        } else {
            effectiveLiveExtra = []
        }
        offlineVolumes = Self.makeOfflineVolumes(
            from: computed.inspection.mounts,
            extraLiveVolumes: effectiveLiveExtra,
            isMountPoint: isMountPoint
        )
        updateOfflineApps(
            targetKey: targetKey,
            isOnline: isOnline,
            suppressVolumeAccess: inputs.suppressVolumeAccess,
            externalApps: inputs.externalApps
        )
        if isOnline && !inputs.suppressVolumeAccess {
            persistNetworkFlag(computed.detectedNetworkShare, for: targetKey)
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
               let url = inputs.externalDriveURL,
               let drive = computed.drive {
                ExternalDriveRegistry.shared.updateMetadata(
                    for: url,
                    volumeUUID: computed.selectedDriveVolumeUUID,
                    formatHint: drive.fileSystem?.displayName ?? drive.formatBadge,
                    isNetworkShare: drive.isNetworkShare
                )
            }
        }
        otherDrivesAssetCount = computed.otherDrivesAssetCount
        otherDriveAttentionIDs = computed.otherDriveAttentionIDs
        driveStatusesByID = computed.driveStatusesByID
        selectedDriveVolumeUUID = computed.selectedDriveVolumeUUID
        hasSearchExclusionLibrary = computed.hasSearchExclusionLibrary
        let interventionUUIDs = Set(computed.inspection.remountInterventions.keys.map { $0.uppercased() })
        let excludedReconnectIDs = Set(
            computed.inspection.mounts
                .filter { record in
                    if record.imageHealth == .maintenance { return true }
                    guard !isMountPoint(record.mountPointURL) else { return false }
                    if interventionUUIDs.contains(record.volumeUUID.uppercased()) { return true }
                    if record.effectiveBackingEngine == .apfsSubvolume,
                       record.isEncrypted == true,
                       (try? store.isManuallyUnmounted(record)) != true,
                       !hasStoredAPFSPassphrase(record.volumeUUID) {
                        return true
                    }
                    return false
                }
                .map(\.id)
        )
        let reconnectCandidates = offlineVolumes.filter { !excludedReconnectIDs.contains($0.id) }
        updateReconnectWindow(
            targetKey: targetKey,
            isOnline: isOnline,
            suppressVolumeAccess: inputs.suppressVolumeAccess,
            volumes: reconnectCandidates
        )
        refreshActiveExternalApps(
            externalDriveURL: inputs.externalDriveURL,
            legacyImageRecord: inputs.legacyImageRecord,
            suppressVolumeAccess: inputs.suppressVolumeAccess,
            includeOpenFileProbe: reconnectProgress == nil
        )
        attentionItems = makeAttentionItems(
            inspection: computed.inspection,
            appTransferInventory: computed.appTransferInventory,
            updateRecoveryAttentions: computed.updateRecoveryAttentions,
            pendingMoveOutApps: computed.pendingMoveOutApps,
            drive: computed.drive,
            externalDriveURL: inputs.externalDriveURL,
            categories: computed.categories,
            externalApps: inputs.externalApps,
            suppressVolumeAccess: inputs.suppressVolumeAccess,
            activeLegacyImage: computed.activeLegacyImage,
            liveExtraAPFSVolumes: effectiveLiveExtra,
            misplacedOrphanVolumes: computed.misplacedOrphanVolumes,
            leftoverVolumes: computed.leftoverVolumes
        )
        updateStorageBreakdown(
            computed: computed,
            inputs: inputs,
            targetKey: targetKey,
            liveExtraAPFSVolumes: effectiveLiveExtra
        )
        lastAppliedTargetKey = targetKey
        if let targetKey {
            cachedSnapshotsByTarget[targetKey] = computed
            cachedAttentionItemsByTarget[targetKey] = attentionItems
        }
    }

    // MARK: - Segmented External Storage Breakdown

    /// Pure clamped breakdown calculator: `appMigrationBytes + dataMigrationBytes + otherBytes == space.used`.
    nonisolated static func makeStorageBreakdown(
        space: StorageSpaceSnapshot,
        appMigrationBytes: Int64,
        apfsVolumeDataBytes: Int64,
        sparseImageDataBytes: Int64,
        symlinkDataBytes: Int64,
        appCount: Int
    ) -> StorageBreakdown {
        let clampedUsed = max(0, space.used)
        let clampedApps = min(max(0, appMigrationBytes), clampedUsed)
        let remainingAfterApps = max(0, clampedUsed - clampedApps)
        let rawAPFS = max(0, apfsVolumeDataBytes)
        let rawSparse = max(0, sparseImageDataBytes)
        let rawSymlink = max(0, symlinkDataBytes)

        let effectiveAPFS = min(rawAPFS, remainingAfterApps)
        let effectiveSparse = min(rawSparse, max(0, remainingAfterApps - effectiveAPFS))
        let effectiveSymlink = min(rawSymlink, max(0, remainingAfterApps - effectiveAPFS - effectiveSparse))
        let effectiveData = effectiveAPFS + effectiveSparse + effectiveSymlink
        let other = max(0, clampedUsed - clampedApps - effectiveData)

        return StorageBreakdown(
            totalBytes: max(0, space.total),
            usedBytes: clampedUsed,
            availableBytes: max(0, space.available),
            appMigrationBytes: clampedApps,
            dataMigrationBytes: effectiveData,
            apfsVolumeDataBytes: effectiveAPFS,
            sparseImageDataBytes: effectiveSparse,
            symlinkDataBytes: effectiveSymlink,
            otherBytes: other,
            appCount: max(0, appCount)
        )
    }

    /// Parses `diskutil apfs list -plist` output into `[UPPERCASED_VOLUME_UUID: capacityInUseBytes]`.
    nonisolated static func parseAPFSVolumeCapacityMap(fromPlistData data: Data) -> [String: Int64] {
        guard let plist = SparseBundleCommandSet.propertyList(data),
              let containers = plist["Containers"] as? [[String: Any]] else {
            return [:]
        }
        var result: [String: Int64] = [:]
        for container in containers {
            guard let volumes = container["Volumes"] as? [[String: Any]] else { continue }
            for volume in volumes {
                guard let uuid = volume["APFSVolumeUUID"] as? String, !uuid.isEmpty else { continue }
                let used = (volume["CapacityInUse"] as? NSNumber)?.int64Value
                    ?? (volume["CapacityUsed"] as? NSNumber)?.int64Value
                if let used, used >= 0 {
                    result[uuid.uppercased()] = used
                }
            }
        }
        return result
    }

    private func updateStorageBreakdown(
        computed: ComputedSnapshot,
        inputs: RefreshInputs,
        targetKey: String?,
        liveExtraAPFSVolumes: [LiveMountedAPFSVolume]
    ) {
        storageBreakdownTask?.cancel()
        storageBreakdownTask = nil
        storageBreakdownGeneration &+= 1

        guard let drive = computed.drive, let space = drive.space else {
            storageBreakdown = nil
            return
        }

        let appBytes = inputs.externalApps.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
        let appCount = inputs.externalApps.count
        let volumeRoot = DiskEjectionController.standardizedPath(drive.displayPath)
        let selectedRoot = inputs.externalDriveURL.map { DiskEjectionController.standardizedPath($0.path) }
        let belongsToCurrentDrive: (String) -> Bool = { rawPath in
            let normalized = DiskEjectionController.standardizedPath(rawPath)
            guard !normalized.isEmpty else { return false }
            if !volumeRoot.isEmpty, DiskEjectionController.path(normalized, isWithin: volumeRoot) {
                return true
            }
            if let selectedRoot, !selectedRoot.isEmpty,
               DiskEjectionController.path(normalized, isWithin: selectedRoot) {
                return true
            }
            return volumeRoot.isEmpty && selectedRoot == nil
        }

        // When the target is inside a mounted legacy App Library Image, apps and child volumes
        // live inside that image's own APFS container; do not add outer bandsBytes again.
        let sparseBytes: Int64
        if computed.activeLegacyImage != nil {
            sparseBytes = 0
        } else {
            let sparseEntries = computed.categories.first(where: { $0.kind == .sparseImages })?.sparseImages ?? []
            sparseBytes = sparseEntries.reduce(Int64(0)) { acc, entry in
                acc + (belongsToCurrentDrive(entry.imagePath) ? max(0, entry.bandsBytes) : 0)
            }
        }

        let legacyRoot = computed.activeLegacyImage.map { $0.libraryPath ?? $0.mountPath }
        let apfsTargetUUIDs: Set<String> = {
            var uuids: Set<String> = []
            if let legacyRoot {
                for rec in computed.inspection.mounts where PortalImageLaunchPreparation.contains(rec.externalRootPath, in: legacyRoot) {
                    uuids.insert(rec.volumeUUID.uppercased())
                }
            } else {
                for rec in computed.inspection.mounts where rec.effectiveBackingEngine == .apfsSubvolume {
                    if belongsToCurrentDrive(rec.externalRootPath) {
                        uuids.insert(rec.volumeUUID.uppercased())
                    }
                }
            }
            for live in liveExtraAPFSVolumes {
                uuids.insert(live.volumeUUID.uppercased())
            }
            return uuids
        }()

        let symlinkPathsOnDrive: [String] = {
            var seen: Set<String> = []
            var paths: [String] = []
            for link in computed.inspection.managedLinks {
                let normalized = DiskEjectionController.standardizedPath(link.destinationPath)
                guard !normalized.isEmpty,
                      belongsToCurrentDrive(normalized),
                      seen.insert(normalized).inserted else { continue }
                paths.append(normalized)
            }
            for live in computed.liveExtraSymlinks {
                let normalized = DiskEjectionController.standardizedPath(live.destinationPath)
                guard !normalized.isEmpty,
                      belongsToCurrentDrive(normalized),
                      seen.insert(normalized).inserted else { continue }
                paths.append(normalized)
            }
            return paths
        }()

        let updateBackupPathsOnDrive: [String] = {
            guard let items = computed.categories.first(where: { $0.kind == .updateBackups })?.items else { return [] }
            var seen: Set<String> = []
            var paths: [String] = []
            for item in items {
                let raw = item.copyPath ?? item.revealURL?.path ?? ""
                let normalized = DiskEjectionController.standardizedPath(raw)
                guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
                paths.append(normalized)
            }
            return paths
        }()

        let retainedBackupPathsToMeasure: [String] = {
            guard let items = computed.categories.first(where: { $0.kind == .retainedBackups })?.items else { return [] }
            var seen: Set<String> = []
            var paths: [String] = []
            for item in items where item.sizeBytes == nil {
                let raw = item.copyPath ?? item.revealURL?.path ?? ""
                let normalized = DiskEjectionController.standardizedPath(raw)
                guard !normalized.isEmpty,
                      FileManager.default.fileExists(atPath: normalized),
                      seen.insert(normalized).inserted else { continue }
                paths.append(normalized)
            }
            return paths
        }()

        let cachedAPFS = apfsTargetUUIDs.isEmpty ? 0 : (targetKey.flatMap { cachedAPFSBytesByTarget[$0] } ?? 0)
        let cachedAPFSMap = apfsTargetUUIDs.isEmpty ? [:] : (targetKey.flatMap { cachedAPFSUsageMapByTarget[$0] } ?? [:])
        let cachedSymlink = symlinkPathsOnDrive.isEmpty ? 0 : (targetKey.flatMap { cachedSymlinkBytesByTarget[$0] } ?? 0)
        let cachedSymlinkMap = symlinkPathsOnDrive.isEmpty ? [:] : (targetKey.flatMap { cachedSymlinkSizeMapByTarget[$0] } ?? [:])
        let cachedUpdateBackup = updateBackupPathsOnDrive.isEmpty ? 0 : (targetKey.flatMap { cachedUpdateBackupBytesByTarget[$0] } ?? 0)
        let cachedUpdateBackupMap = updateBackupPathsOnDrive.isEmpty ? [:] : (targetKey.flatMap { cachedUpdateBackupSizeMapByTarget[$0] } ?? [:])
        let cachedRetainedBackup = retainedBackupPathsToMeasure.isEmpty ? 0 : (targetKey.flatMap { cachedRetainedBackupBytesByTarget[$0] } ?? 0)
        let cachedRetainedBackupMap = retainedBackupPathsToMeasure.isEmpty ? [:] : (targetKey.flatMap { cachedRetainedBackupSizeMapByTarget[$0] } ?? [:])

        storageBreakdown = Self.makeStorageBreakdown(
            space: space,
            appMigrationBytes: appBytes,
            apfsVolumeDataBytes: cachedAPFS,
            sparseImageDataBytes: sparseBytes,
            symlinkDataBytes: cachedSymlink,
            appCount: appCount
        )
        if let targetKey, let breakdown = storageBreakdown {
            cachedBreakdownsByTarget[targetKey] = breakdown
        }
        applyCategoryDataSizes(
            apfsBytes: cachedAPFS,
            apfsUsageByUUID: cachedAPFSMap,
            symlinkBytes: cachedSymlink,
            symlinkSizeByPath: cachedSymlinkMap,
            updateBackupBytes: cachedUpdateBackup,
            updateBackupSizeByPath: cachedUpdateBackupMap,
            retainedBackupBytes: cachedRetainedBackup,
            retainedBackupSizeByPath: cachedRetainedBackupMap
        )

        guard drive.isOnline,
              !inputs.suppressVolumeAccess,
              let externalDriveURL = inputs.externalDriveURL,
              !apfsTargetUUIDs.isEmpty || !symlinkPathsOnDrive.isEmpty || !updateBackupPathsOnDrive.isEmpty || !retainedBackupPathsToMeasure.isEmpty else {
            return
        }

        let generation = storageBreakdownGeneration
        let legacyAPFSReader = self.apfsVolumeUsageProvider
        let apfsMapReader = self.apfsVolumeUsageMapProvider
        let legacyDirReader = self.directorySizeProvider
        let dirMapReader = self.directorySizeMapProvider

        storageBreakdownTask = Task { [weak self] in
            let measuredAPFSMap: [String: Int64]?
            let measuredAPFSTotal: Int64?
            if !apfsTargetUUIDs.isEmpty {
                if let legacyAPFSReader {
                    measuredAPFSTotal = await legacyAPFSReader(externalDriveURL, apfsTargetUUIDs)
                    measuredAPFSMap = nil
                } else {
                    let map = await apfsMapReader(externalDriveURL, apfsTargetUUIDs)
                    measuredAPFSMap = map
                    measuredAPFSTotal = map.map { values in
                        apfsTargetUUIDs.reduce(Int64(0)) { acc, uuid in
                            acc + max(0, values[uuid.uppercased()] ?? 0)
                        }
                    }
                }
            } else {
                measuredAPFSMap = [:]
                measuredAPFSTotal = 0
            }
            guard !Task.isCancelled else { return }

            let measuredSymlinkMap: [String: Int64]
            let measuredSymlinkTotal: Int64
            if !symlinkPathsOnDrive.isEmpty {
                if let legacyDirReader {
                    measuredSymlinkTotal = await legacyDirReader(symlinkPathsOnDrive)
                    measuredSymlinkMap = [:]
                } else {
                    let map = await dirMapReader(symlinkPathsOnDrive)
                    measuredSymlinkMap = map
                    measuredSymlinkTotal = map.values.reduce(Int64(0)) { $0 + max(0, $1) }
                }
            } else {
                measuredSymlinkMap = [:]
                measuredSymlinkTotal = 0
            }
            guard !Task.isCancelled else { return }

            let measuredUpdateBackupMap: [String: Int64]
            let measuredUpdateBackupTotal: Int64
            if !updateBackupPathsOnDrive.isEmpty {
                let map = await dirMapReader(updateBackupPathsOnDrive)
                measuredUpdateBackupMap = map
                measuredUpdateBackupTotal = map.values.reduce(Int64(0)) { $0 + max(0, $1) }
            } else {
                measuredUpdateBackupMap = [:]
                measuredUpdateBackupTotal = 0
            }
            guard !Task.isCancelled else { return }

            let measuredRetainedBackupMap: [String: Int64]
            let measuredRetainedBackupTotal: Int64
            if !retainedBackupPathsToMeasure.isEmpty {
                let map = await dirMapReader(retainedBackupPathsToMeasure)
                measuredRetainedBackupMap = map
                measuredRetainedBackupTotal = map.values.reduce(Int64(0)) { $0 + max(0, $1) }
            } else {
                measuredRetainedBackupMap = [:]
                measuredRetainedBackupTotal = 0
            }
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self, self.storageBreakdownGeneration == generation else { return }
                let finalAPFS = measuredAPFSTotal ?? cachedAPFS
                let finalAPFSMap = measuredAPFSMap ?? cachedAPFSMap
                let finalSymlinkMap = measuredSymlinkMap.isEmpty ? cachedSymlinkMap : measuredSymlinkMap
                let finalUpdateBackupMap = measuredUpdateBackupMap.isEmpty ? cachedUpdateBackupMap : measuredUpdateBackupMap
                let finalRetainedBackupMap = measuredRetainedBackupMap.isEmpty ? cachedRetainedBackupMap : measuredRetainedBackupMap
                if let targetKey {
                    if let measuredAPFSTotal {
                        self.cachedAPFSBytesByTarget[targetKey] = measuredAPFSTotal
                    }
                    if let measuredAPFSMap {
                        self.cachedAPFSUsageMapByTarget[targetKey] = measuredAPFSMap
                    }
                    self.cachedSymlinkBytesByTarget[targetKey] = measuredSymlinkTotal
                    if !measuredSymlinkMap.isEmpty {
                        self.cachedSymlinkSizeMapByTarget[targetKey] = measuredSymlinkMap
                    }
                    self.cachedUpdateBackupBytesByTarget[targetKey] = measuredUpdateBackupTotal
                    if !measuredUpdateBackupMap.isEmpty {
                        self.cachedUpdateBackupSizeMapByTarget[targetKey] = measuredUpdateBackupMap
                    }
                    self.cachedRetainedBackupBytesByTarget[targetKey] = measuredRetainedBackupTotal
                    if !measuredRetainedBackupMap.isEmpty {
                        self.cachedRetainedBackupSizeMapByTarget[targetKey] = measuredRetainedBackupMap
                    }
                }
                self.storageBreakdown = Self.makeStorageBreakdown(
                    space: space,
                    appMigrationBytes: appBytes,
                    apfsVolumeDataBytes: finalAPFS,
                    sparseImageDataBytes: sparseBytes,
                    symlinkDataBytes: measuredSymlinkTotal,
                    appCount: appCount
                )
                if let targetKey, let breakdown = self.storageBreakdown {
                    self.cachedBreakdownsByTarget[targetKey] = breakdown
                }
                self.applyCategoryDataSizes(
                    apfsBytes: finalAPFS,
                    apfsUsageByUUID: finalAPFSMap,
                    symlinkBytes: measuredSymlinkTotal,
                    symlinkSizeByPath: finalSymlinkMap,
                    updateBackupBytes: measuredUpdateBackupTotal,
                    updateBackupSizeByPath: finalUpdateBackupMap,
                    retainedBackupBytes: measuredRetainedBackupTotal,
                    retainedBackupSizeByPath: finalRetainedBackupMap
                )
            }
        }
    }

    private func applyCategoryDataSizes(
        apfsBytes: Int64,
        apfsUsageByUUID: [String: Int64],
        symlinkBytes: Int64,
        symlinkSizeByPath: [String: Int64],
        updateBackupBytes: Int64 = 0,
        updateBackupSizeByPath: [String: Int64] = [:],
        retainedBackupBytes: Int64 = 0,
        retainedBackupSizeByPath: [String: Int64] = [:]
    ) {
        guard apfsBytes > 0 || !apfsUsageByUUID.isEmpty
                || symlinkBytes > 0 || !symlinkSizeByPath.isEmpty
                || updateBackupBytes > 0 || !updateBackupSizeByPath.isEmpty
                || retainedBackupBytes > 0 || !retainedBackupSizeByPath.isEmpty else {
            return
        }
        categories = categories.map { category in
            switch category.kind {
            case .apfsVolumes where apfsBytes > 0 || !apfsUsageByUUID.isEmpty:
                let updatedItems: [DetailItem] = category.items.map { item in
                    guard let uuid = item.volumeUUID?.uppercased(),
                          let bytes = apfsUsageByUUID[uuid], bytes > 0 else {
                        return item
                    }
                    var copy = item
                    copy.sizeBytes = bytes
                    return copy
                }.sorted { lhs, rhs in
                    let lSize = lhs.sizeBytes ?? -1
                    let rSize = rhs.sizeBytes ?? -1
                    if lSize != rSize { return lSize > rSize }
                    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
                return CategorySummary(
                    kind: category.kind,
                    title: category.title,
                    badge: category.badge,
                    detail: category.detail,
                    count: category.count,
                    countText: category.countText,
                    sizeText: apfsBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: apfsBytes) : category.sizeText,
                    compactTarget: category.compactTarget,
                    sparseImages: category.sparseImages,
                    revealURL: category.revealURL,
                    items: updatedItems,
                    overflowCount: category.overflowCount,
                    retainedCleanupOperationIDs: category.retainedCleanupOperationIDs
                )
            case .symlinks where symlinkBytes > 0 || !symlinkSizeByPath.isEmpty:
                let updatedItems: [DetailItem] = category.items.map { item in
                    let rawPath = item.copyPath ?? item.revealURL?.path ?? item.subtitle
                    let normalized = DiskEjectionController.standardizedPath(rawPath)
                    guard let bytes = symlinkSizeByPath[normalized], bytes > 0 else {
                        return item
                    }
                    var copy = item
                    copy.sizeBytes = bytes
                    return copy
                }.sorted { lhs, rhs in
                    let lSize = lhs.sizeBytes ?? -1
                    let rSize = rhs.sizeBytes ?? -1
                    if lSize != rSize { return lSize > rSize }
                    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
                return CategorySummary(
                    kind: category.kind,
                    title: category.title,
                    badge: category.badge,
                    detail: category.detail,
                    count: category.count,
                    countText: category.countText,
                    sizeText: symlinkBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: symlinkBytes) : category.sizeText,
                    compactTarget: category.compactTarget,
                    sparseImages: category.sparseImages,
                    revealURL: category.revealURL,
                    items: updatedItems,
                    overflowCount: category.overflowCount,
                    retainedCleanupOperationIDs: category.retainedCleanupOperationIDs,
                    retainedUpdateBackupKeys: category.retainedUpdateBackupKeys
                )
            case .retainedBackups where retainedBackupBytes > 0 || !retainedBackupSizeByPath.isEmpty:
                let updatedItems: [DetailItem] = category.items.map { item in
                    let rawPath = item.copyPath ?? item.revealURL?.path ?? ""
                    let normalized = DiskEjectionController.standardizedPath(rawPath)
                    guard let bytes = retainedBackupSizeByPath[normalized], bytes > 0 else {
                        return item
                    }
                    var copy = item
                    copy.sizeBytes = bytes
                    return copy
                }.sorted { lhs, rhs in
                    let lSize = lhs.sizeBytes ?? -1
                    let rSize = rhs.sizeBytes ?? -1
                    if lSize != rSize { return lSize > rSize }
                    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
                let combinedTotal = updatedItems.compactMap(\.sizeBytes).filter { $0 > 0 }.reduce(Int64(0), +)
                let finalTotal = combinedTotal > 0 ? combinedTotal : retainedBackupBytes
                return CategorySummary(
                    kind: category.kind,
                    title: category.title,
                    badge: category.badge,
                    detail: category.detail,
                    count: category.count,
                    countText: category.countText,
                    sizeText: finalTotal > 0 ? LocalizedByteCountFormatter.string(fromByteCount: finalTotal) : category.sizeText,
                    compactTarget: category.compactTarget,
                    sparseImages: category.sparseImages,
                    revealURL: category.revealURL,
                    items: updatedItems,
                    overflowCount: category.overflowCount,
                    retainedCleanupOperationIDs: category.retainedCleanupOperationIDs,
                    retainedUpdateBackupKeys: category.retainedUpdateBackupKeys,
                    hasManageableDataRetainedCopies: category.hasManageableDataRetainedCopies
                )
            case .updateBackups where updateBackupBytes > 0 || !updateBackupSizeByPath.isEmpty:
                let updatedItems: [DetailItem] = category.items.map { item in
                    let rawPath = item.copyPath ?? item.revealURL?.path ?? ""
                    let normalized = DiskEjectionController.standardizedPath(rawPath)
                    guard let bytes = updateBackupSizeByPath[normalized], bytes > 0 else {
                        return item
                    }
                    var copy = item
                    copy.sizeBytes = bytes
                    return copy
                }.sorted { lhs, rhs in
                    let lSize = lhs.sizeBytes ?? -1
                    let rSize = rhs.sizeBytes ?? -1
                    if lSize != rSize { return lSize > rSize }
                    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
                return CategorySummary(
                    kind: category.kind,
                    title: category.title,
                    badge: category.badge,
                    detail: category.detail,
                    count: category.count,
                    countText: category.countText,
                    sizeText: updateBackupBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: updateBackupBytes) : category.sizeText,
                    compactTarget: category.compactTarget,
                    sparseImages: category.sparseImages,
                    revealURL: category.revealURL,
                    items: updatedItems,
                    overflowCount: category.overflowCount,
                    retainedCleanupOperationIDs: category.retainedCleanupOperationIDs,
                    retainedUpdateBackupKeys: category.retainedUpdateBackupKeys
                )
            default:
                return category
            }
        }
    }

    nonisolated static func measureAPFSVolumesCapacityMap(
        externalDriveURL: URL,
        volumeUUIDs: Set<String>,
        runner: any ShellCommandRunning = ProcessCommandRunner()
    ) async -> [String: Int64]? {
        guard !volumeUUIDs.isEmpty,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return nil
        }
        var arguments = ["apfs", "list", "-plist"]
        if let rawMountRoot = DiskEjectionController.mountedExternalVolumeRoot(for: externalDriveURL),
           let mountTable = try? DiskUtility.kernelMountTable() {
            let targetRoot = DiskEjectionController.standardizedPath(rawMountRoot)
            if let device = mountTable.first(where: {
                DiskEjectionController.standardizedPath($0.value) == targetRoot
            })?.key,
               let container = apfsContainerIdentifier(for: device) {
                arguments.append(container)
            }
        }
        guard let result = try? await runner.run(
            executable: SparseBundleCommandSet.diskutilPath,
            arguments: arguments,
            timeout: 8
        ),
              result.status == 0,
              !result.timedOut else {
            return nil
        }
        let map = parseAPFSVolumeCapacityMap(fromPlistData: result.standardOutput)
        var filtered: [String: Int64] = [:]
        for uuid in volumeUUIDs {
            let key = uuid.uppercased()
            if let used = map[key] {
                filtered[key] = max(0, used)
            }
        }
        return filtered
    }

    nonisolated static func measureAPFSVolumesCapacityInUse(
        externalDriveURL: URL,
        volumeUUIDs: Set<String>,
        runner: any ShellCommandRunning = ProcessCommandRunner()
    ) async -> Int64? {
        guard let map = await measureAPFSVolumesCapacityMap(
            externalDriveURL: externalDriveURL,
            volumeUUIDs: volumeUUIDs,
            runner: runner
        ) else {
            return nil
        }
        return map.values.reduce(Int64(0), +)
    }

    nonisolated static func apfsContainerIdentifier(for devicePath: String) -> String? {
        guard let prefix = apfsContainerDevicePrefix(for: devicePath) else { return nil }
        // "/dev/disk5s" -> "disk5"
        let trimmed = prefix.dropFirst("/dev/".count).dropLast()
        return trimmed.isEmpty ? nil : String(trimmed)
    }

    nonisolated static func measureDirectoryPathsSizeMap(_ paths: [String]) async -> [String: Int64] {
        guard !paths.isEmpty else { return [:] }
        return await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
            var result: [String: Int64] = [:]
            for rawPath in paths {
                if Task.isCancelled { return [:] }
                let normalized = DiskEjectionController.standardizedPath(rawPath)
                let url = URL(fileURLWithPath: rawPath)
                guard fm.fileExists(atPath: url.path) else { continue }
                if let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                   vals.isDirectory != true {
                    result[normalized] = Int64(max(0, vals.totalFileAllocatedSize ?? vals.fileSize ?? 0))
                    continue
                }
                guard let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: Array(keys),
                    options: [],
                    errorHandler: { _, _ in true }
                ) else { continue }
                var dirTotal: Int64 = 0
                while let next = enumerator.nextObject() as? URL {
                    if Task.isCancelled { return [:] }
                    guard let values = try? next.resourceValues(forKeys: keys),
                          values.isRegularFile == true else { continue }
                    let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
                    dirTotal += Int64(max(0, bytes))
                }
                result[normalized] = dirTotal
            }
            return result
        }.value
    }

    nonisolated static func measureDirectoryPathsBytes(_ paths: [String]) async -> Int64 {
        let map = await measureDirectoryPathsSizeMap(paths)
        return map.values.reduce(Int64(0), +)
    }

    private static func makeOfflineVolumes(
        from mounts: [ContainerMountRecord],
        extraLiveVolumes: [LiveMountedAPFSVolume] = [],
        isMountPoint: @Sendable (URL) -> Bool
    ) -> [OfflineVolumeEntry] {
        var entries = mounts.map { record in
            OfflineVolumeEntry(
                id: record.id,
                appName: record.appName,
                bundleIdentifier: record.bundleIdentifier,
                directoryName: record.mountPointURL.lastPathComponent,
                mountPointPath: record.mountPointPath,
                engineLabel: record.effectiveBackingEngine == .sparseBundle
                    ? "稀疏映像".localized
                    : "物理 APFS".localized,
                isMounted: isMountPoint(record.mountPointURL)
            )
        }
        let knownPaths = Set(mounts.map { DiskEjectionController.standardizedPath($0.mountPointPath) })
        let knownUUIDs = Set(mounts.map { $0.volumeUUID.uppercased() })
        for live in extraLiveVolumes {
            let normalizedPath = DiskEjectionController.standardizedPath(live.mountPointPath)
            guard !knownPaths.contains(normalizedPath),
                  !knownUUIDs.contains(live.volumeUUID.uppercased()) else { continue }
            entries.append(OfflineVolumeEntry(
                id: "live-\(live.volumeUUID.uppercased())",
                appName: live.appName,
                bundleIdentifier: live.bundleIdentifier,
                directoryName: live.directoryName,
                mountPointPath: live.mountPointPath,
                engineLabel: "物理 APFS".localized,
                isMounted: isMountPoint(URL(fileURLWithPath: live.mountPointPath))
            ))
        }
        return entries.sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }

    private func persistLiveAPFSVolumes(_ volumes: [LiveMountedAPFSVolume], for targetKey: String?) {
        guard let targetKey else { return }
        var map = Self.loadLiveAPFSVolumes(from: defaults)
        if volumes.isEmpty {
            map.removeValue(forKey: targetKey)
        } else {
            map[targetKey] = volumes
        }
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: Self.offlineLiveVolumesKey)
        }
    }

    private static func loadLiveAPFSVolumes(from defaults: UserDefaults) -> [String: [LiveMountedAPFSVolume]] {
        guard let data = defaults.data(forKey: offlineLiveVolumesKey),
              let decoded = try? JSONDecoder().decode([String: [LiveMountedAPFSVolume]].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func updateOfflineApps(
        targetKey: String?,
        isOnline: Bool,
        suppressVolumeAccess: Bool,
        externalApps: [AppItem]
    ) {
        guard let targetKey else {
            offlineApps = []
            return
        }
        guard isOnline, !suppressVolumeAccess else {
            // The drive is gone: replay the last online snapshot instead of
            // reaching for a path that would wake the disk or stall on SMB.
            offlineApps = Self.loadOfflineAppSnapshots(from: defaults)[targetKey] ?? []
            return
        }
        offlineApps = []
        guard !externalApps.isEmpty else { return }
        let entries = externalApps.prefix(Self.maxOfflineAppsPerDrive).map { app in
            OfflineAppEntry(
                id: app.id,
                name: app.name,
                appPath: app.displayURL.standardizedFileURL.path,
                bundleIdentifier: Bundle(url: app.displayURL)?.bundleIdentifier
            )
        }
        var book = Self.loadOfflineAppSnapshotBook(from: defaults)
        book.update(Array(entries), for: targetKey, maxDrives: Self.maxOfflineDriveSnapshots)
        if let data = try? JSONEncoder().encode(book) {
            defaults.set(data, forKey: Self.offlineAppSnapshotsKey)
        }
        iconCache.cacheOnlineIcons(for: externalApps)
    }

    private func persistNetworkFlag(_ isNetworkShare: Bool, for targetKey: String?) {
        guard let targetKey else { return }
        var flags = Self.loadNetworkFlags(from: defaults)
        flags[targetKey] = isNetworkShare
        if let data = try? JSONEncoder().encode(flags) {
            defaults.set(data, forKey: Self.driveNetworkFlagsKey)
        }
    }

    private static func loadOfflineAppSnapshotBook(from defaults: UserDefaults) -> OfflineAppSnapshotBook {
        guard let data = defaults.data(forKey: offlineAppSnapshotsKey),
              let decoded = try? JSONDecoder().decode(OfflineAppSnapshotBook.self, from: data) else {
            return OfflineAppSnapshotBook()
        }
        return decoded
    }

    private static func loadOfflineAppSnapshots(from defaults: UserDefaults) -> [String: [OfflineAppEntry]] {
        loadOfflineAppSnapshotBook(from: defaults).drives
    }

    private static func loadNetworkFlags(from defaults: UserDefaults) -> [String: Bool] {
        guard let data = defaults.data(forKey: driveNetworkFlagsKey),
              let decoded = try? JSONDecoder().decode([String: Bool].self, from: data) else {
            return [:]
        }
        return decoded
    }

    // MARK: - Reconnect window

    /// Called when the user explicitly clicks "立即重挂载" so the Overview switches straight
    /// into the reconnect progress state while `OperationMaintenance` acquires `operation.lock`.
    func beginManualReconnectWatch(for externalDriveURL: URL?) {
        guard let externalDriveURL, drive?.isOnline == true, reconnectProgress == nil else { return }
        let targetKey = externalDriveURL.standardizedFileURL.path
        let inspection = try? store.recordsForInspection()
        let interventionUUIDs = Set((inspection?.remountInterventions.keys ?? Dictionary<String, String>().keys).map { $0.uppercased() })
        let excludedIDs = Set(
            (inspection?.mounts ?? [])
                .filter {
                    $0.imageHealth == .maintenance
                        || (!isMountPoint($0.mountPointURL) && interventionUUIDs.contains($0.volumeUUID.uppercased()))
                }
                .map(\.id)
        )
        let candidates = offlineVolumes.filter { !excludedIDs.contains($0.id) }
        let mountedCount = candidates.filter(\.isMounted).count
        guard !candidates.isEmpty, mountedCount < candidates.count else { return }
        reconnectNotice = nil
        initialProbeAttemptedTargets.insert(targetKey)
        startReconnectWindow(
            targetKey: targetKey,
            volumes: candidates,
            mountedCount: mountedCount,
            initialGrace: min(reconnectGraceDuration, max(initialReconnectProbeDuration, 5)),
            didTransitionOnline: false,
            startedWithActivity: true,
            startedWithLockHeld: remountActiveProvider()
        )
    }

    private func updateReconnectWindow(
        targetKey: String?,
        isOnline: Bool,
        suppressVolumeAccess: Bool,
        volumes: [OfflineVolumeEntry]
    ) {
        guard let targetKey else {
            cancelReconnectWindow()
            return
        }
        if let activeTarget = reconnectTargetKey, activeTarget != targetKey {
            cancelReconnectWindow()
        }

        let previous = lastKnownOnlineByTarget[targetKey]
        lastKnownOnlineByTarget[targetKey] = isOnline

        guard isOnline, !suppressVolumeAccess else {
            cancelReconnectWindow()
            if !isOnline {
                lastObservedMountedCountByTarget.removeValue(forKey: targetKey)
                initialProbeAttemptedTargets.remove(targetKey)
            }
            return
        }

        let totalCount = volumes.count
        let mountedCount = volumes.filter(\.isMounted).count
        let previousMountedCount = lastObservedMountedCountByTarget[targetKey]
        lastObservedMountedCountByTarget[targetKey] = mountedCount

        if reconnectProgress != nil {
            if totalCount == 0 {
                cancelReconnectWindow()
            } else if mountedCount == totalCount {
                finishReconnectWindow(totalCount: totalCount, mountedCount: mountedCount, isPartial: false)
            } else {
                reconnectProgress = Self.makeReconnectProgress(volumes: volumes, mountedCount: mountedCount)
            }
            return
        }

        guard totalCount > 0, mountedCount < totalCount else { return }

        let didTransitionOnline = (previous == false)
        let remountActive = remountActiveProvider()
        let mountedCountIncreased = previousMountedCount.map { mountedCount > $0 } ?? false
        let shouldProbeOnFirstOpen = (previous == nil
            && agentReadyProvider()
            && !initialProbeAttemptedTargets.contains(targetKey))

        if didTransitionOnline || remountActive || mountedCountIncreased {
            initialProbeAttemptedTargets.insert(targetKey)
            startReconnectWindow(
                targetKey: targetKey,
                volumes: volumes,
                mountedCount: mountedCount,
                initialGrace: reconnectGraceDuration,
                didTransitionOnline: didTransitionOnline,
                startedWithActivity: remountActive || mountedCountIncreased,
                startedWithLockHeld: remountActive
            )
        } else if shouldProbeOnFirstOpen {
            initialProbeAttemptedTargets.insert(targetKey)
            startReconnectWindow(
                targetKey: targetKey,
                volumes: volumes,
                mountedCount: mountedCount,
                initialGrace: min(reconnectGraceDuration, initialReconnectProbeDuration),
                didTransitionOnline: false,
                startedWithActivity: false,
                startedWithLockHeld: false
            )
        }
    }

    private func startReconnectWindow(
        targetKey: String,
        volumes: [OfflineVolumeEntry],
        mountedCount: Int,
        initialGrace: TimeInterval,
        didTransitionOnline: Bool,
        startedWithActivity: Bool,
        startedWithLockHeld: Bool
    ) {
        reconnectGraceTask?.cancel()
        reconnectTargetKey = targetKey
        reconnectProgress = Self.makeReconnectProgress(volumes: volumes, mountedCount: mountedCount)

        let entries = volumes
        let pollNanoseconds = UInt64(max(0, reconnectPollInterval) * 1_000_000_000)
        let startedAt = Date()
        let maxDeadline = startedAt.addingTimeInterval(max(reconnectMaxDuration, reconnectGraceDuration))
        let postLockGrace = min(reconnectGraceDuration, reconnectPostLockGraceDuration)

        reconnectGraceTask = Task { [weak self] in
            guard let self else { return }
            var lastMountedCount = mountedCount
            var lastActivityAt = startedAt
            var observedProgress = startedWithActivity
            var everSawLockHeld = startedWithLockHeld

            while Date() < maxDeadline {
                try? await Task.sleep(nanoseconds: pollNanoseconds)
                if Task.isCancelled { return }
                let now = Date()
                let current = self.reevaluated(entries)
                let mounted = current.filter(\.isMounted).count
                self.lastObservedMountedCountByTarget[targetKey] = mounted
                if mounted == current.count {
                    self.finishReconnectWindow(totalCount: current.count, mountedCount: mounted, isPartial: false)
                    return
                }
                self.reconnectProgress = Self.makeReconnectProgress(volumes: current, mountedCount: mounted)

                let lockHeldNow = self.remountActiveProvider()
                if mounted > lastMountedCount {
                    lastMountedCount = mounted
                    lastActivityAt = now
                    observedProgress = true
                }
                if lockHeldNow {
                    lastActivityAt = now
                    observedProgress = true
                    everSawLockHeld = true
                    continue
                }

                let stallBudget: TimeInterval
                if everSawLockHeld {
                    stallBudget = postLockGrace
                } else if observedProgress {
                    stallBudget = self.reconnectGraceDuration
                } else {
                    stallBudget = initialGrace
                }
                if now.timeIntervalSince(lastActivityAt) >= stallBudget {
                    break
                }
            }
            let current = self.reevaluated(entries)
            let mounted = current.filter(\.isMounted).count
            self.lastObservedMountedCountByTarget[targetKey] = mounted
            let isPartial = mounted < current.count
            let showNotice = !isPartial || didTransitionOnline || observedProgress || everSawLockHeld
            self.finishReconnectWindow(
                totalCount: current.count,
                mountedCount: mounted,
                isPartial: isPartial,
                showNotice: showNotice
            )
        }
    }

    /// Re-reads only the kernel mount state of already-known local mount points.
    private func reevaluated(_ entries: [OfflineVolumeEntry]) -> [OfflineVolumeEntry] {
        entries.map { entry in
            OfflineVolumeEntry(
                id: entry.id,
                appName: entry.appName,
                bundleIdentifier: entry.bundleIdentifier,
                directoryName: entry.directoryName,
                mountPointPath: entry.mountPointPath,
                engineLabel: entry.engineLabel,
                isMounted: isMountPoint(URL(fileURLWithPath: entry.mountPointPath))
            )
        }
    }

    private static func makeReconnectProgress(
        volumes: [OfflineVolumeEntry],
        mountedCount: Int
    ) -> ReconnectProgress {
        let nextVolume = volumes.first { !$0.isMounted }
        return ReconnectProgress(
            mountedCount: mountedCount,
            totalCount: volumes.count,
            volumes: volumes,
            currentMountingName: nextVolume.map { localizedMountDisplayName(appName: $0.appName, mountPointPath: $0.mountPointPath) },
            currentMountingVolumeID: nextVolume?.id
        )
    }

    private func finishReconnectWindow(
        totalCount: Int,
        mountedCount: Int,
        isPartial: Bool,
        showNotice: Bool = true
    ) {
        let runningTask = reconnectGraceTask
        reconnectGraceTask = nil
        runningTask?.cancel()
        reconnectTargetKey = nil
        reconnectProgress = nil
        if showNotice {
            if isPartial {
                reconnectNotice = ReconnectNotice(
                    text: String(
                        format: "已接回 %d/%d 项，%d 项待处理".localized,
                        mountedCount,
                        totalCount,
                        totalCount - mountedCount
                    ),
                    isPartial: true
                )
            } else {
                reconnectNotice = ReconnectNotice(
                    text: "已全部接回（共 %d 项）".localizedFormat(totalCount),
                    isPartial: false
                )
                scheduleReconnectNoticeDismiss()
            }
        }
        if let inputs = lastRefreshInputs {
            refresh(
                externalDriveURL: inputs.externalDriveURL,
                localApps: inputs.localApps,
                externalApps: inputs.externalApps,
                legacyImageRecord: inputs.legacyImageRecord,
                suppressVolumeAccess: inputs.suppressVolumeAccess,
                registeredDrives: inputs.registeredDrives,
                suppressedDriveIDs: inputs.suppressedDriveIDs
            )
        }
    }

    private func scheduleReconnectNoticeDismiss() {
        reconnectNoticeTask?.cancel()
        reconnectNoticeTask = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(Self.reconnectNoticeDisplayDuration * 1_000_000_000)
            )
            guard !Task.isCancelled else { return }
            self?.reconnectNotice = nil
        }
    }

    private func cancelReconnectWindow() {
        reconnectGraceTask?.cancel()
        reconnectGraceTask = nil
        reconnectTargetKey = nil
        reconnectProgress = nil
    }

    // MARK: - Attention items

    private func makeAttentionItems(
        inspection: ContainerMountStore.Inspection,
        appTransferInventory: AppTransferStore.Inventory = AppTransferStore.Inventory(records: [], issues: []),
        updateRecoveryAttentions: [ShipItUpdateRecovery.AttentionSummary] = [],
        pendingMoveOutApps: [PendingMoveOutItem] = [],
        drive: DriveSnapshot?,
        externalDriveURL: URL? = nil,
        categories: [CategorySummary],
        externalApps: [AppItem],
        suppressVolumeAccess: Bool,
        activeLegacyImage: AppLibraryImageService.Record?,
        liveExtraAPFSVolumes: [LiveMountedAPFSVolume] = [],
        misplacedOrphanVolumes: [LiveMountedAPFSVolume] = [],
        leftoverVolumes: [LeftoverDataVolumeItem] = []
    ) -> [AttentionItem] {
        var items: [AttentionItem] = []
        let canTouchVolume = drive?.isOnline == true && !suppressVolumeAccess

        // 0. Pending application transfers (uncleaned old copies or interrupted moves).
        let pendingAppCount = appTransferInventory.records.count + appTransferInventory.issues.count
        if pendingAppCount > 0 {
            let names = appTransferInventory.records.map { Self.stripAppSuffix($0.appName) }
                + appTransferInventory.issues.map { Self.stripAppSuffix($0.appName) }
            let preview = Array(NSOrderedSet(array: names).compactMap { $0 as? String })
                .prefix(3)
                .localizedListJoined
            let allSwitchComplete = !appTransferInventory.records.isEmpty
                && appTransferInventory.issues.isEmpty
                && appTransferInventory.records.allSatisfy(\.isSwitchComplete)
            let allUnclaimedOnly = allSwitchComplete
                && appTransferInventory.records.allSatisfy(\.hasOnlyUnclaimedArtifactsRemaining)
            let uniqueUnclaimedPaths = Array(
                NSOrderedSet(array: appTransferInventory.records.flatMap(\.unclaimedPaths))
                    .compactMap { $0 as? String }
            )
            if allUnclaimedOnly, uniqueUnclaimedPaths.count == 1, let targetPath = uniqueUnclaimedPaths.first {
                let title = "有 %d 项应用迁移待收尾或恢复".localizedFormat(pendingAppCount)
                let baseDetail = "暂存对象归属无法确认，已保留。".localized
                let detail = preview.isEmpty ? baseDetail : "\(preview) · \(baseDetail)"
                items.append(AttentionItem(
                    kind: .appTransferPending,
                    iconName: "folder.badge.questionmark",
                    title: title,
                    detail: detail,
                    actionTitle: "在访达中查看".localized,
                    action: .revealInFinder(URL(fileURLWithPath: targetPath)),
                    isActionEnabled: true,
                    isProminent: true,
                    secondaryActionTitle: "查看详情".localized,
                    secondaryAction: .openAppTransferRecoverySheet
                ))
            } else if allSwitchComplete {
                let ids = appTransferInventory.records.map(\.operationID)
                let title = "有 %d 项应用迁移旧副本待清理".localizedFormat(pendingAppCount)
                let detail = preview.isEmpty
                    ? "应用已完成切换，旧副本或暂存目录待清理；点击可一键安全清理并释放空间".localized
                    : String(format: "%@ · 应用已完成切换，旧副本或暂存目录待清理；点击可一键安全清理并释放空间".localized, preview)
                items.append(AttentionItem(
                    kind: .appTransferPending,
                    iconName: "arrow.triangle.2.circlepath.circle",
                    title: title,
                    detail: detail,
                    actionTitle: "一键清理".localized,
                    action: .cleanupAllAppTransfers(ids),
                    isActionEnabled: true,
                    isProminent: true,
                    secondaryActionTitle: "查看详情".localized,
                    secondaryAction: .openAppTransferRecoverySheet
                ))
            } else {
                let title = "有 %d 项应用迁移待收尾或恢复".localizedFormat(pendingAppCount)
                let detail = preview.isEmpty
                    ? "上次应用迁出未完成或旧副本待清理；点击可重试收尾、强制回迁或归档".localized
                    : String(format: "%@ · 上次应用迁出未完成或旧副本待清理；点击可重试收尾、强制回迁或归档".localized, preview)
                items.append(AttentionItem(
                    kind: .appTransferPending,
                    iconName: "arrow.triangle.2.circlepath.circle",
                    title: title,
                    detail: detail,
                    actionTitle: "处理异常".localized,
                    action: .openAppTransferRecoverySheet,
                    isActionEnabled: true,
                    isProminent: true
                ))
            }
        }

        // 0b. Pending update-guardian recovery failures or incomplete rollbacks (local-only, offline-safe).
        if !updateRecoveryAttentions.isEmpty {
            if updateRecoveryAttentions.count == 1, let single = updateRecoveryAttentions.first {
                let appName = Self.stripAppSuffix(single.appName)
                let title = single.isPendingRollback
                    ? String(format: "「%@」的更新回退尚未完成".localized, appName)
                    : String(format: "「%@」的自动更新接手需要处理".localized, appName)
                let detail = UpdateGuardianNotificationService.summarizeDetail(single.message)
                    ?? "可查看失败原因或回退到更新前版本".localized
                items.append(AttentionItem(
                    kind: .updateRecoveryAttention,
                    iconName: "arrow.uturn.backward.circle",
                    title: title,
                    detail: detail,
                    actionTitle: "查看详情".localized,
                    action: .openUpdateRecoveryTask(single.observedKey),
                    isActionEnabled: true,
                    isProminent: true
                ))
            } else {
                let preview = updateRecoveryAttentions.prefix(3)
                    .map { Self.stripAppSuffix($0.appName) }
                    .localizedListJoined
                let title = "有 %d 项应用更新恢复需要处理".localizedFormat(updateRecoveryAttentions.count)
                let detail = preview.isEmpty
                    ? "可查看失败原因或回退到更新前版本".localized
                    : String(format: "%@ · 可查看失败原因或回退到更新前版本".localized, preview)
                items.append(AttentionItem(
                    kind: .updateRecoveryAttention,
                    iconName: "arrow.uturn.backward.circle",
                    title: title,
                    detail: detail,
                    actionTitle: "查看任务".localized,
                    action: .openUpdateRecoveryTask(nil),
                    isActionEnabled: true,
                    isProminent: true
                ))
            }
        }

        // 0c. Newer real applications installed back into local `/Applications` (`待迁出`) while old copy stays external.
        if !pendingMoveOutApps.isEmpty {
            if pendingMoveOutApps.count == 1, let single = pendingMoveOutApps.first {
                let appName = Self.stripAppSuffix(single.appName)
                let title = String(format: "「%@」的新版本已安装在本机".localized, appName)
                let detail = "外置盘仍保留旧版本，可前往应用页重新迁出以释放本机空间".localized
                items.append(AttentionItem(
                    kind: .pendingMoveOutApps,
                    iconName: "arrow.up.right.circle",
                    title: title,
                    detail: detail,
                    actionTitle: "前往迁出".localized,
                    action: .openApps,
                    isActionEnabled: true,
                    isProminent: false
                ))
            } else {
                let preview = pendingMoveOutApps.prefix(3)
                    .map { Self.stripAppSuffix($0.appName) }
                    .localizedListJoined
                let title = String(format: "有 %d 个应用的新版本已安装在本机".localized, pendingMoveOutApps.count)
                let detail = preview.isEmpty
                    ? "外置盘仍保留旧版本，可前往应用页重新迁出以释放本机空间".localized
                    : String(format: "%@ · 外置盘仍保留旧版本，可前往应用页重新迁出以释放本机空间".localized, preview)
                items.append(AttentionItem(
                    kind: .pendingMoveOutApps,
                    iconName: "arrow.up.right.circle",
                    title: title,
                    detail: detail,
                    actionTitle: "前往应用页".localized,
                    action: .openApps,
                    isActionEnabled: true,
                    isProminent: false
                ))
            }
        }

        let passphraseAdviceMessage = SparseBundleRecoveryAdvisor.advice(
            for: BackingVolumeError.passphraseRequired(volumeUUID: "")
        )?.message
        let dirtyBlockedAdviceMessage = SparseBundleRecoveryAdvisor.advice(
            for: BackingVolumeError.dirtyImageBlocked(volumeUUID: "", summary: "")
        )?.message

        // Identify unmounted encrypted APFS volumes and sparsebundles that specifically require
        // an interactive unlock or confirmed filesystem repair so Overview surfaces direct actions
        // without double-reporting.
        let apfsPassphraseBlockedMounts = inspection.mounts.filter { record in
            guard record.effectiveBackingEngine == .apfsSubvolume,
                  record.isEncrypted == true,
                  !isMountPoint(record.mountPointURL),
                  (try? store.isManuallyUnmounted(record)) != true else { return false }
            return !hasStoredAPFSPassphrase(record.volumeUUID)
        }
        let apfsPassphraseBlockedIDs = Set(apfsPassphraseBlockedMounts.map(\.id))

        let passphraseBlockedMounts = inspection.mounts.filter { record in
            guard record.effectiveBackingEngine == .sparseBundle,
                  record.isEncrypted == true,
                  !isMountPoint(record.mountPointURL) else { return false }
            let intervention = inspection.remountInterventions[record.volumeUUID.uppercased()]
            if let intervention, let passphraseAdviceMessage, intervention == passphraseAdviceMessage {
                return true
            }
            return !hasStoredPassphrase(record.volumeUUID)
        }
        let passphraseBlockedIDs = Set(passphraseBlockedMounts.map(\.id))
        let passphraseBlockedUUIDs = Set(passphraseBlockedMounts.map { $0.volumeUUID.uppercased() })

        let repairNeededMounts = inspection.mounts.filter { record in
            guard record.effectiveBackingEngine == .sparseBundle,
                  !passphraseBlockedIDs.contains(record.id),
                  !isMountPoint(record.mountPointURL) else { return false }
            guard let intervention = inspection.remountInterventions[record.volumeUUID.uppercased()],
                  let dirtyBlockedAdviceMessage else { return false }
            return intervention == dirtyBlockedAdviceMessage
        }
        let repairNeededIDs = Set(repairNeededMounts.map(\.id))
        let repairNeededUUIDs = Set(repairNeededMounts.map { $0.volumeUUID.uppercased() })
        let dedicatedInterventionUUIDs = passphraseBlockedUUIDs.union(repairNeededUUIDs)

        // 1. Migration ledger still needs a decision.
        let unremoved = inspection.transfers.filter { $0.retainedCopyRemovedAt == nil }
        let attentionTransfers = unremoved.filter(\.needsAttention)
        let cleanableRetainedIDs = attentionTransfers.filter(\.isDataSwitchComplete).map(\.id)
        let remainingInterventionCount = inspection.remountInterventions.keys.filter {
            !dedicatedInterventionUUIDs.contains($0.uppercased())
        }.count
        let attentionCount = attentionTransfers.count
            + inspection.cleanups.count
            + inspection.preservedMaterials.count
            + remainingInterventionCount
        if inspection.validationError != nil || attentionCount > 0 {
            let pureRetainedCleanup = inspection.validationError == nil
                && !cleanableRetainedIDs.isEmpty
                && cleanableRetainedIDs.count == attentionCount
            let title: String
            if inspection.validationError != nil {
                title = "迁移记录存在待核对冲突".localized
            } else if pureRetainedCleanup {
                title = "有 %d 项数据旧副本待清理".localizedFormat(cleanableRetainedIDs.count)
            } else {
                title = "有 %d 项数据迁移待收尾或清理旧副本".localizedFormat(attentionCount)
            }
            if pureRetainedCleanup {
                items.append(AttentionItem(
                    kind: .pendingLedger,
                    iconName: "exclamationmark.triangle",
                    title: title,
                    detail: "数据已安全切换，旧副本尚未清理完；一键清理会先核对一致性，不会强制删除有差异的文件".localized,
                    actionTitle: "一键清理".localized,
                    action: .cleanupPendingDataTransfers(cleanableRetainedIDs),
                    isActionEnabled: true,
                    isProminent: true,
                    secondaryActionTitle: "查看详情".localized,
                    secondaryAction: .openPendingRecoverySheet
                ))
            } else {
                items.append(AttentionItem(
                    kind: .pendingLedger,
                    iconName: "exclamationmark.triangle",
                    title: title,
                    detail: "旧副本尚未清理完成，或上次迁移中断未收尾；点击可重新尝试清理释放空间或保留副本".localized,
                    actionTitle: "查看待处理项".localized,
                    action: .openPendingRecoverySheet,
                    isActionEnabled: true,
                    isProminent: true,
                    secondaryActionTitle: (inspection.validationError == nil && !cleanableRetainedIDs.isEmpty) ? "一键清理旧副本".localized : nil,
                    secondaryAction: (inspection.validationError == nil && !cleanableRetainedIDs.isEmpty) ? .cleanupPendingDataTransfers(cleanableRetainedIDs) : nil
                ))
            }
        }

        // 1a. Encrypted physical APFS volumes whose passphrase cannot be read non-interactively
        // from this Mac's Keychain (e.g., after switching app builds/certificates or not yet saved).
        if !apfsPassphraseBlockedMounts.isEmpty {
            let uniqueApps = Array(
                NSOrderedSet(array: apfsPassphraseBlockedMounts.map {
                    Self.localizedMountDisplayName(appName: $0.appName, mountPointPath: $0.mountPointPath)
                })
                    .compactMap { $0 as? String }
            )
            let preview = uniqueApps.prefix(3).localizedListJoined
            items.append(AttentionItem(
                kind: .apfsPassphraseRequired,
                iconName: "lock.shield",
                title: "%d 个加密数据卷需要输入密码解锁".localizedFormat(apfsPassphraseBlockedMounts.count),
                detail: String(
                    format: "%@ · 未能从本机钥匙串自动解锁，输入一次密码后将重新记住并自动挂载".localized,
                    preview
                ),
                actionTitle: canTouchVolume ? "输入密码解锁".localized : "等待连接外置盘".localized,
                action: .unlockAPFSVolumes(apfsPassphraseBlockedMounts),
                isActionEnabled: canTouchVolume,
                isProminent: true
            ))
        }

        // 1b. Encrypted sparsebundles whose passphrase is not in this Mac's Keychain.
        if let firstLocked = passphraseBlockedMounts.first {
            let preview = passphraseBlockedMounts.prefix(3)
                .map { Self.localizedMountDisplayName(appName: $0.appName, mountPointPath: $0.mountPointPath) }
                .localizedListJoined
            items.append(AttentionItem(
                kind: .sparsePassphraseRequired,
                iconName: "lock.shield",
                title: "%d 个加密稀疏映像需要输入密码解锁".localizedFormat(passphraseBlockedMounts.count),
                detail: String(format: "%@ · 本机钥匙串未保存口令，输入一次后将自动记住".localized, preview),
                actionTitle: canTouchVolume ? "输入密码解锁".localized : "等待连接外置盘".localized,
                action: .unlockSparseImage(firstLocked),
                isActionEnabled: canTouchVolume,
                isProminent: true
            ))
        }

        // 1c. Sparsebundles that failed read-only fsck_apfs and require confirmed repair.
        if let firstCorrupt = repairNeededMounts.first {
            let imageLabel = firstCorrupt.imagePath
                .map { URL(fileURLWithPath: $0).lastPathComponent } ?? Self.stripAppSuffix(firstCorrupt.appName)
            items.append(AttentionItem(
                kind: .sparseRepairNeeded,
                iconName: "wrench.and.screwdriver",
                title: "%d 个稀疏磁盘映像完整性检查未通过".localizedFormat(repairNeededMounts.count),
                detail: String(format: "%@ · 为防数据损坏已阻止挂载，建议先备份映像再执行修复".localized, imageLabel),
                actionTitle: canTouchVolume ? "修复数据镜像".localized : "等待连接外置盘".localized,
                action: .repairSparseImage(firstCorrupt),
                isActionEnabled: canTouchVolume,
                isProminent: true
            ))
        }

        // 2. Sparse images that were not detached cleanly (only while currently unmounted;
        // a mounted sparsebundle holds `.dirty` as its normal active-write flag until cleanly detached).
        let dirtyMounts = inspection.mounts.filter { record in
            guard record.effectiveBackingEngine == .sparseBundle,
                  record.imageHealth == .dirty,
                  !passphraseBlockedIDs.contains(record.id),
                  !repairNeededIDs.contains(record.id),
                  !isMountPoint(record.mountPointURL) else {
                return false
            }
            if canTouchVolume && reconnectProgress != nil {
                return inspection.remountInterventions[record.volumeUUID.uppercased()] != nil
            }
            return true
        }
        var dirtyIDs = Set<String>()
        if !dirtyMounts.isEmpty {
            dirtyIDs = Set(dirtyMounts.map(\.id))
            let imageCount = max(1, Set(dirtyMounts.compactMap(\.imagePath)).count)
            let imageLabel = dirtyMounts.compactMap(\.imagePath).first
                .map { URL(fileURLWithPath: $0).lastPathComponent } ?? "AppPorts.sparsebundle"
            items.append(AttentionItem(
                kind: .dirtySparseImage,
                iconName: "externaldrive.badge.exclamationmark",
                title: "%d 个稀疏磁盘映像上次未正常断开".localizedFormat(imageCount),
                detail: String(format: "%@ · 重新挂载前将自动执行只读检查".localized, imageLabel),
                actionTitle: canTouchVolume ? "检查并重挂载".localized : "等待连接外置盘".localized,
                action: .recheckAndRemount,
                isActionEnabled: canTouchVolume,
                isProminent: false
            ))
        }

        // 2b. Sparse images approaching their virtual capacity ceiling (>= 85%).
        let nearLimitImages = categories
            .first(where: { $0.kind == .sparseImages })?
            .sparseImages
            .filter(\.isNearCapacityCeiling) ?? []
        if canTouchVolume, let firstNearLimit = nearLimitImages.first,
           let ceilingBytes = firstNearLimit.virtualCapacityBytes {
            let ceilingText = LocalizedByteCountFormatter.string(fromByteCount: ceilingBytes)
            let usedText = LocalizedByteCountFormatter.string(fromByteCount: firstNearLimit.usedBytesForCeiling)
            items.append(AttentionItem(
                kind: .sparseCapacityNearLimit,
                iconName: "externaldrive.badge.plus",
                title: nearLimitImages.count == 1
                    ? "稀疏磁盘映像即将达到容量上限".localized
                    : "%d 个稀疏磁盘映像即将达到容量上限".localizedFormat(nearLimitImages.count),
                detail: String(
                    format: "%@ · 已用约 %@ / 上限 %@，建议扩大上限以免写入失败".localized,
                    firstNearLimit.displayName,
                    usedText,
                    ceilingText
                ),
                actionTitle: "扩大上限".localized,
                action: .expandSparseImage(firstNearLimit),
                isActionEnabled: true,
                isProminent: false
            ))
        }

        // 2c. External drive free space is getting low (< 10 GiB, or < 10% and < 50 GiB).
        let hasDriveAssets = !externalApps.isEmpty
            || !inspection.mounts.isEmpty
            || !liveExtraAPFSVolumes.isEmpty
            || !inspection.managedLinks.isEmpty
            || categories.contains(where: { $0.kind != .retainedBackups })
            || activeLegacyImage != nil
        if canTouchVolume,
           hasDriveAssets,
           let space = drive?.space,
           lowSpaceEvaluator(space) {
            let availText = LocalizedByteCountFormatter.string(fromByteCount: space.available)
            let largestSparse = categories
                .first(where: { $0.kind == .sparseImages })?
                .sparseImages
                .max(by: { $0.bandsBytes < $1.bandsBytes })
            let actionTitle: String
            let action: AttentionAction
            let actionEnabled: Bool
            if !leftoverVolumes.isEmpty {
                actionTitle = "清理遗留卷".localized
                action = .openLeftoverVolumesSheet
                actionEnabled = true
            } else if let largestSparse {
                actionTitle = "回收空间".localized
                action = .compactSparseImage(largestSparse.compactTarget)
                actionEnabled = true
            } else if let externalDriveURL {
                actionTitle = "在 Finder 中查看".localized
                action = .revealInFinder(externalDriveURL)
                actionEnabled = true
            } else {
                actionTitle = "管理应用".localized
                action = .openApps
                actionEnabled = true
            }
            items.append(AttentionItem(
                kind: .lowExternalSpace,
                iconName: "externaldrive.badge.exclamationmark",
                title: String(format: "外置盘剩余空间较低（仅剩 %@）".localized, availText),
                detail: "可用空间偏低，可能影响外置应用更新或稀疏映像扩容；建议清理遗留卷、回收映像空间或整理无用文件".localized,
                actionTitle: actionTitle,
                action: action,
                isActionEnabled: actionEnabled,
                isProminent: false
            ))
        }

        // 3. Volumes that stayed unmounted while the drive is connected.
        if canTouchVolume && reconnectProgress == nil {
            let unmounted = inspection.mounts.filter { record in
                !dirtyIDs.contains(record.id)
                    && !apfsPassphraseBlockedIDs.contains(record.id)
                    && !passphraseBlockedIDs.contains(record.id)
                    && !repairNeededIDs.contains(record.id)
                    && !(record.effectiveBackingEngine == .sparseBundle && record.imageHealth == .dirty)
                    && record.imageHealth != .maintenance
                    && !isMountPoint(record.mountPointURL)
            }
            if !unmounted.isEmpty {
                let preview = unmounted.prefix(3)
                    .map { Self.localizedMountDisplayName(appName: $0.appName, mountPointPath: $0.mountPointPath) }
                    .localizedListJoined
                items.append(AttentionItem(
                    kind: .unmountedVolumes,
                    iconName: "externaldrive.connected.to.line.below",
                    title: "外置盘已连接，但有 %d 个数据卷未挂载".localizedFormat(unmounted.count),
                    detail: String(format: "%@ 等数据卷当前处于离线状态".localized, preview),
                    actionTitle: "立即重挂载".localized,
                    action: .recheckAndRemount,
                    isActionEnabled: true,
                    isProminent: false
                ))
            }
        }

        // 3b. Unrecorded AppPorts APFS volumes stranded at `/Volumes/AppPorts-*`.
        if canTouchVolume && reconnectProgress == nil && !misplacedOrphanVolumes.isEmpty {
            let conflicted = misplacedOrphanVolumes.filter { $0.blockReason == "not_empty" }
            let preview = misplacedOrphanVolumes.prefix(3)
                .map { Self.localizedMountDisplayName(appName: $0.appName, mountPointPath: $0.targetMountPointPath ?? $0.mountPointPath) }
                .localizedListJoined
            let title = "有 %d 个数据卷滞留在 /Volumes 未接回".localizedFormat(misplacedOrphanVolumes.count)
            let detail: String
            let actionTitle: String
            let action: AttentionAction
            if !conflicted.isEmpty {
                let first = conflicted[0]
                let rawTarget = first.targetMountPointPath ?? first.mountPointPath
                let shortTarget = rawTarget.replacingOccurrences(of: NSHomeDirectory(), with: "~")
                if conflicted.count == 1 {
                    detail = String(
                        format: "%@ · 原路径 %@ 已有本地文件，暂未自动覆盖".localized,
                        Self.localizedMountDisplayName(appName: first.appName, mountPointPath: first.targetMountPointPath ?? first.mountPointPath),
                        shortTarget
                    )
                } else {
                    detail = String(
                        format: "%@ 等 · 原路径已有本地文件，请先清理或移走后再重新检查".localized,
                        preview
                    )
                }
                if conflicted.count == misplacedOrphanVolumes.count {
                    actionTitle = "查看冲突目录".localized
                    action = .revealInFinder(URL(fileURLWithPath: rawTarget))
                } else {
                    actionTitle = "尝试认领并接回".localized
                    action = .recheckAndRemount
                }
            } else {
                detail = String(
                    format: "%@ 等 · 台账中暂无记录，点击可尝试认领并接回原位置".localized,
                    preview
                )
                actionTitle = "尝试认领并接回".localized
                action = .recheckAndRemount
            }
            items.append(AttentionItem(
                kind: .orphanedVolumes,
                iconName: "externaldrive.badge.exclamationmark",
                title: title,
                detail: detail,
                actionTitle: actionTitle,
                action: action,
                isActionEnabled: true,
                isProminent: true
            ))
        }

        // 3c. Leftover migrated volumes whose host applications have been uninstalled.
        if canTouchVolume && reconnectProgress == nil && !leftoverVolumes.isEmpty {
            let preview = leftoverVolumes.prefix(3).map(\.displayAppName).localizedListJoined
            let totalSize = leftoverVolumes.compactMap(\.sizeBytes).reduce(Int64(0), +)
            let title = leftoverVolumes.count == 1
                ? "发现 1 个遗留数据卷（应用已卸载）".localized
                : "发现 %d 个已卸载应用的遗留数据卷".localizedFormat(leftoverVolumes.count)
            let detail: String
            if totalSize > 0 {
                let sizeText = LocalizedByteCountFormatter.string(fromByteCount: totalSize)
                detail = leftoverVolumes.count == 1
                    ? String(format: "%@ · 对应应用已卸载，共占用 %@，可查看并选择删除".localized, preview, sizeText)
                    : String(format: "%@ 等 · 对应应用已卸载，共占用 %@，可查看并选择删除".localized, preview, sizeText)
            } else {
                detail = leftoverVolumes.count == 1
                    ? String(format: "%@ · 对应应用已卸载，可查看并选择删除".localized, preview)
                    : String(format: "%@ 等 · 对应应用已卸载，可查看并选择删除".localized, preview)
            }
            items.append(AttentionItem(
                kind: .leftoverVolumes,
                iconName: "externaldrive.badge.minus",
                title: title,
                detail: detail,
                actionTitle: "选择删除".localized,
                action: .openLeftoverVolumesSheet,
                isActionEnabled: true,
                isProminent: false
            ))
        }

        // 4. Background maintenance agent is required but not active.
        if (!inspection.mounts.isEmpty || !liveExtraAPFSVolumes.isEmpty || !misplacedOrphanVolumes.isEmpty || activeLegacyImage != nil)
            && !agentReadyProvider() {
            items.append(AttentionItem(
                kind: .agentDisabled,
                iconName: "gearshape.2",
                title: "自动挂载代理未启用".localized,
                detail: "重新连接外置盘或重启后，数据卷可能无法自动恢复".localized,
                actionTitle: "前往设置".localized,
                action: .openSettings,
                isActionEnabled: true,
                isProminent: false
            ))
        }

        // 4b. Background update guardian is enabled for external apps but not ready or failed to sync.
        if !externalApps.isEmpty, let guardianIssue = updateGuardianIssueProvider() {
            let detail: String
            switch guardianIssue {
            case .notReady:
                detail = "已开启更新守护但当前未检测到后台进程，外置应用自动更新失败时可能无法及时接手".localized
            case .syncError(let message):
                detail = String(format: "后台代理同步异常：%@".localized, message)
            }
            items.append(AttentionItem(
                kind: .updateGuardianNotReady,
                iconName: "shield.slash",
                title: "后台更新守护未就绪".localized,
                detail: detail,
                actionTitle: "前往设置".localized,
                action: .openSettings,
                isActionEnabled: true,
                isProminent: false
            ))
        }

        // 5. Signature facts already known from the caller's scan; never rescan here.
        let affected = externalApps.filter(\.needsSignatureAttention)
        if !affected.isEmpty {
            let isSingle = affected.count == 1
            items.append(AttentionItem(
                kind: .signatureIssue,
                iconName: "checkmark.seal",
                title: "%d 个外置应用需要检查签名".localizedFormat(affected.count),
                detail: isSingle
                    ? String(format: "%@ · 检测到签名状态异常".localized, affected[0].name)
                    : affected.prefix(3).map(\.name).localizedListJoined,
                actionTitle: isSingle ? "修复签名".localized : "前往处理".localized,
                action: isSingle ? .repairSingleApp(affected[0]) : .openApps,
                isActionEnabled: true,
                isProminent: false
            ))
        }

        return items
    }

    private nonisolated static func stripAppSuffix(_ raw: String) -> String {
        raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
    }

    private nonisolated static let knownDotFolderNameByRelativePath: [String: String] = Dictionary(
        uniqueKeysWithValues: DataDirScanner.knownDotFolders.map { ($0.relativePath, $0.name) }
    )
    private nonisolated static let knownDotFolderNames: Set<String> = Set(
        DataDirScanner.knownDotFolders.map(\.name)
    )

    /// 内置工具目录挂载记录在账本中保存的是迁移当时的目录名；展示时按路径或内置目录键名实时本地化，
    /// 让切换界面语言后总览摘要与明细行同步切换，同时保持普通应用名原样不变。
    nonisolated static func localizedMountDisplayName(
        appName: String,
        mountPointPath: String? = nil,
        homePath: String = NSHomeDirectory()
    ) -> String {
        if let mountPointPath {
            let normalizedHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
            let prefix = normalizedHome + "/"
            if mountPointPath.hasPrefix(prefix) {
                let relative = String(mountPointPath.dropFirst(prefix.count))
                if let canonicalName = knownDotFolderNameByRelativePath[relative] {
                    return canonicalName.localized
                }
            }
        }
        let stripped = stripAppSuffix(appName)
        if knownDotFolderNames.contains(stripped) {
            return stripped.localized
        }
        return stripped
    }

    // MARK: - Pure Snapshot Builder (off MainActor)

    private struct PendingMoveOutItem: Equatable, Sendable {
        let appName: String
        let localPath: String
        let externalPath: String?
        let volumeUUID: String?
    }

    private struct ComputedSnapshot {
        let drive: DriveSnapshot?
        let categories: [CategorySummary]
        let totalAppsCount: Int
        let totalDataItemsCount: Int
        let inspection: ContainerMountStore.Inspection
        let appTransferInventory: AppTransferStore.Inventory
        let updateRecoveryAttentions: [ShipItUpdateRecovery.AttentionSummary]
        let pendingMoveOutApps: [PendingMoveOutItem]
        let activeLegacyImage: AppLibraryImageService.Record?
        let detectedNetworkShare: Bool
        let liveExtraAPFSVolumes: [LiveMountedAPFSVolume]
        let liveExtraSymlinks: [LiveExternalSymlink]
        let misplacedOrphanVolumes: [LiveMountedAPFSVolume]
        let leftoverVolumes: [LeftoverDataVolumeItem]
        let selectedDriveVolumeUUID: String?
        let hasSearchExclusionLibrary: Bool?
        let otherDrivesAssetCount: Int
        let otherDriveAttentionIDs: Set<String>
        let driveStatusesByID: [String: ExternalDriveLiveStatus]
    }

    private nonisolated static func buildSnapshot(
        store: ContainerMountStore,
        externalDriveURL: URL?,
        localApps: [AppItem] = [],
        externalApps: [AppItem],
        legacyImageRecord: AppLibraryImageService.Record?,
        suppressVolumeAccess: Bool,
        previousDrive: DriveSnapshot? = nil,
        knownNetworkFlag: Bool = false,
        registeredDrives: [RegisteredExternalDrive] = [],
        suppressedDriveIDs: Set<String> = [],
        isMountPoint: @Sendable (URL) -> Bool = { DiskUtility.isMountPoint($0) },
        liveAPFSVolumeDiscoverer: @Sendable (URL) -> [LiveMountedAPFSVolume] = {
            OverviewDashboardModel.discoverLiveAppPortsAPFSVolumes(for: $0)
        },
        liveSymlinkDiscoverer: @Sendable (URL, String?) -> [LiveExternalSymlink] = { _, _ in [] },
        appPresenceProvider: (@Sendable ([AppItem], [AppItem]) -> InstalledAppPresenceSnapshot)? = nil,
        appTransferInventoryProvider: @Sendable () -> AppTransferStore.Inventory = {
            AppTransferStore.Inventory(records: [], issues: [])
        },
        updateRecoveryAttentionProvider: @Sendable () -> [ShipItUpdateRecovery.AttentionSummary] = { [] },
        pendingLocalReplacementsProvider: @Sendable () -> [UpdateGuardianMaintenance.PendingLocalReplacement] = { [] },
        updateRetainedBackupsProvider: @Sendable () -> [ShipItUpdateRecovery.RetainedBackup] = { [] },
        signatureMaterialsProvider: @Sendable () -> [SignatureMaterial] = { [] },
        orphanRetainedArtifactsProvider: @Sendable ([URL], Set<String>) -> [OrphanRetainedArtifact] = { _, _ in [] }
    ) -> ComputedSnapshot {
        let localSpace = StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/System/Volumes/Data"))
            ?? StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/"))
        let fullInspection = (try? store.recordsForInspection()) ?? ContainerMountStore.Inspection(
            mounts: [],
            cleanups: [],
            transfers: [],
            managedLinks: [],
            remountInterventions: [:],
            preservedMaterials: [],
            pools: [],
            validationError: nil
        )
        let fullAppTransfers = appTransferInventoryProvider()
        let fullUpdateAttentions = updateRecoveryAttentionProvider()
        let fullSavedReplacements = pendingLocalReplacementsProvider()
        let activeLegacyImage: AppLibraryImageService.Record? = {
            guard let externalDriveURL, let legacyImageRecord else { return nil }
            let root = legacyImageRecord.libraryPath ?? legacyImageRecord.mountPath
            return PortalImageLaunchPreparation.contains(externalDriveURL.path, in: root) ? legacyImageRecord : nil
        }()

        var detectedNetworkShare = false

        let driveSnapshot: DriveSnapshot? = externalDriveURL.map { url in
            let mountedRoot = DiskEjectionController.mountedExternalVolumeRoot(for: url)
            let isOnline = suppressVolumeAccess
                ? (mountedRoot != nil)
                : (FileManager.default.fileExists(atPath: url.path) && StorageSpaceSnapshot.read(at: url) != nil)
            let displayPath: String
            let formatBadge: String
            let statusText: String
            let detectedFS: BackingDestinationFileSystem?
            let space: StorageSpaceSnapshot?

            if let legacy = activeLegacyImage {
                displayPath = legacy.libraryPath ?? legacy.mountPath
                let canReusePrevious = suppressVolumeAccess && isOnline && previousDrive?.displayPath == displayPath
                space = canReusePrevious ? previousDrive?.space : (suppressVolumeAccess ? nil : StorageSpaceSnapshot.read(at: url))
                detectedFS = canReusePrevious ? previousDrive?.fileSystem : ((!suppressVolumeAccess && isOnline) ? BackingEngineRouter.detectFileSystem(at: url) : nil)
                let isNetworkShare = legacy.networkShareURL != nil
                    || detectedFS?.isNetworkFileSystem == true
                    || knownNetworkFlag
                formatBadge = isNetworkShare ? "SMB · 已有映像".localized : "已有映像".localized
                if isOnline {
                    statusText = "正常在线 · 复用已有映像".localized
                } else {
                    statusText = isNetworkShare ? "网络共享不可达".localized : "已离线".localized
                }
                detectedNetworkShare = isNetworkShare
                return DriveSnapshot(
                    displayPath: displayPath,
                    formatBadge: formatBadge,
                    isOnline: isOnline,
                    statusText: statusText,
                    fileSystem: detectedFS,
                    space: space,
                    localSpace: localSpace,
                    legacyImageRecord: activeLegacyImage,
                    isNetworkShare: isNetworkShare
                )
            }

            displayPath = mountedRoot ?? (suppressVolumeAccess ? url.path : (DiskUtility.mountedVolumePath(containing: url) ?? url.path))
            let canReusePrevious = suppressVolumeAccess && isOnline && previousDrive?.displayPath == displayPath
            space = canReusePrevious ? previousDrive?.space : (suppressVolumeAccess ? nil : StorageSpaceSnapshot.read(at: url))
            detectedFS = canReusePrevious ? previousDrive?.fileSystem : ((!suppressVolumeAccess && isOnline) ? BackingEngineRouter.detectFileSystem(at: url) : nil)
            formatBadge = detectedFS?.displayName ?? (canReusePrevious ? (previousDrive?.formatBadge ?? "外置盘".localized) : "未知格式".localized)
            let isNetworkShare = detectedFS?.isNetworkFileSystem == true || knownNetworkFlag
            if isOnline {
                statusText = "正常在线".localized
            } else {
                statusText = isNetworkShare ? "网络共享不可达".localized : "已离线".localized
            }
            detectedNetworkShare = isNetworkShare

            return DriveSnapshot(
                displayPath: displayPath,
                formatBadge: formatBadge,
                isOnline: isOnline,
                statusText: statusText,
                fileSystem: detectedFS,
                space: space,
                localSpace: localSpace,
                legacyImageRecord: nil,
                isNetworkShare: isNetworkShare
            )
        }

        // Multi-drive scoping: when >= 2 drives are registered, scope mounts, links,
        // and drive-bound transfers/cleanups to the currently selected drive while
        // summarizing remaining drives' asset count and pending attention indicators.
        let selectedDriveVolumeRoot = externalDriveURL.flatMap { url in
            driveSnapshot.map { DiskEjectionController.standardizedPath($0.displayPath) }
                ?? ExternalDriveRegistry.externalVolumeRoot(from: url.path)
        }
        let selectedDriveVolumeUUID: String? = {
            guard let externalDriveURL, !suppressVolumeAccess, driveSnapshot?.isOnline == true else {
                return externalDriveURL.flatMap { url in
                    let std = DiskEjectionController.standardizedPath(url.path)
                    return registeredDrives.first(where: { $0.path == std })?.volumeUUID
                }
            }
            return DiskUtility.mountedVolumeUUID(at: externalDriveURL)?.uppercased()
                ?? registeredDrives.first(where: { $0.path == DiskEjectionController.standardizedPath(externalDriveURL.path) })?.volumeUUID
        }()

        var driveStatusesByID: [String: ExternalDriveLiveStatus] = [:]
        if registeredDrives.count >= 2 {
            for candidate in registeredDrives {
                let suppressed = suppressedDriveIDs.contains(candidate.id)
                driveStatusesByID[candidate.id] = ExternalDriveRegistry.liveStatus(
                    for: candidate,
                    suppressed: suppressed
                )
            }
        }

        let isMultiDriveActive = registeredDrives.count >= 2 && externalDriveURL != nil
        let fullPendingMoveOuts: [PendingMoveOutItem] = {
            var itemsByLocalPath: [String: PendingMoveOutItem] = [:]
            for notice in fullSavedReplacements {
                let key = DiskEjectionController.standardizedPath(notice.localPath)
                itemsByLocalPath[key] = PendingMoveOutItem(
                    appName: notice.appName,
                    localPath: key,
                    externalPath: notice.externalPath,
                    volumeUUID: notice.volumeUUID
                )
            }
            for app in localApps where app.status == AppStatus.pendingMoveOut {
                let key = DiskEjectionController.standardizedPath(app.path.path)
                if itemsByLocalPath[key] == nil {
                    itemsByLocalPath[key] = PendingMoveOutItem(
                        appName: app.name,
                        localPath: key,
                        externalPath: externalDriveURL?.appendingPathComponent(app.name).path,
                        volumeUUID: selectedDriveVolumeUUID
                    )
                }
            }
            return itemsByLocalPath.values.sorted { lhs, rhs in
                let order = lhs.appName.localizedCaseInsensitiveCompare(rhs.appName)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.localPath < rhs.localPath
            }
        }()
        let inspection: ContainerMountStore.Inspection
        let appTransferInventory: AppTransferStore.Inventory
        let updateRecoveryAttentions: [ShipItUpdateRecovery.AttentionSummary]
        let pendingMoveOutApps: [PendingMoveOutItem]
        let otherDrivesAssetCount: Int
        let otherDriveAttentionIDs: Set<String>

        if isMultiDriveActive, let targetURL = externalDriveURL {
            let matchesSelected: (String?, String?) -> Bool = { path, uuid in
                ExternalDriveRegistry.belongsToDrive(
                    recordPath: path,
                    recordVolumeUUID: uuid,
                    targetURL: targetURL,
                    targetVolumeRoot: selectedDriveVolumeRoot,
                    targetVolumeUUID: selectedDriveVolumeUUID
                )
            }
            let scopedAppRecords = fullAppTransfers.records.filter { rec in
                matchesSelected(rec.destinationPath, nil) || matchesSelected(rec.sourcePath, nil)
            }
            let scopedAppIssues = fullAppTransfers.issues.filter { issue in
                issue.knownPaths.isEmpty || issue.knownPaths.contains { matchesSelected($0, nil) }
            }
            appTransferInventory = AppTransferStore.Inventory(records: scopedAppRecords, issues: scopedAppIssues)
            updateRecoveryAttentions = fullUpdateAttentions.filter { item in
                matchesSelected(item.externalPath, item.volumeUUID)
            }
            pendingMoveOutApps = fullPendingMoveOuts.filter { item in
                matchesSelected(item.externalPath, item.volumeUUID)
            }
            let scopedMounts = fullInspection.mounts.filter { rec in
                matchesSelected(rec.imagePath ?? rec.externalRootPath, rec.backingVolumeUUID)
            }
            let scopedMountUUIDs = Set(scopedMounts.map { $0.volumeUUID.uppercased() })
            let scopedLinks = fullInspection.managedLinks.filter { link in
                matchesSelected(link.destinationPath, nil)
            }
            let scopedCleanups = fullInspection.cleanups.filter { cleanup in
                scopedMountUUIDs.contains(cleanup.mountRecord.volumeUUID.uppercased())
                    || matchesSelected(cleanup.mountRecord.imagePath ?? cleanup.mountRecord.externalRootPath, cleanup.mountRecord.backingVolumeUUID)
            }
            func externalVolumeUUID(for path: String?, candidate: String?) -> String? {
                guard let path, ExternalDriveRegistry.externalVolumeRoot(from: path) != nil else { return nil }
                return candidate
            }
            func transferMatchesDrive(
                _ transfer: DataTransferRecord,
                matcher: (String?, String?) -> Bool
            ) -> Bool {
                if let rec = transfer.recoveryMountRecord,
                   matcher(rec.imagePath ?? rec.externalRootPath, rec.backingVolumeUUID) {
                    return true
                }
                return matcher(transfer.destinationPath, externalVolumeUUID(for: transfer.destinationPath, candidate: transfer.destinationVolumeUUID))
                    || matcher(transfer.backupPath, externalVolumeUUID(for: transfer.backupPath, candidate: transfer.backupIdentity?.volumeUUID))
                    || matcher(transfer.activePath, externalVolumeUUID(for: transfer.activePath, candidate: transfer.sourceIdentity.volumeUUID))
            }
            let scopedTransfers = fullInspection.transfers.filter { transfer in
                transferMatchesDrive(transfer, matcher: matchesSelected)
            }
            let scopedInterventions = fullInspection.remountInterventions.filter { key, _ in
                scopedMountUUIDs.contains(key.uppercased())
            }
            let scopedPreserved = fullInspection.preservedMaterials.filter { material in
                if let rec = material.recoveryRecord {
                    return transferMatchesDrive(rec, matcher: matchesSelected)
                        || material.paths.contains { matchesSelected($0, nil) }
                }
                return true
            }
            let scopedPools = fullInspection.pools.filter { pool in
                matchesSelected(pool.imagePath, pool.backingVolumeUUID)
            }

            inspection = ContainerMountStore.Inspection(
                mounts: scopedMounts,
                cleanups: scopedCleanups,
                transfers: scopedTransfers,
                managedLinks: scopedLinks,
                remountInterventions: scopedInterventions,
                preservedMaterials: scopedPreserved,
                pools: scopedPools,
                validationError: fullInspection.validationError
            )
            otherDrivesAssetCount = max(0, (fullInspection.mounts.count - scopedMounts.count) + (fullInspection.managedLinks.count - scopedLinks.count))

            let currentStdPath = DiskEjectionController.standardizedPath(targetURL.path)
            var attentionDriveIDs: Set<String> = []
            for other in registeredDrives where other.path != currentStdPath {
                let otherRoot = ExternalDriveRegistry.externalVolumeRoot(from: other.path)
                let otherOnline = driveStatusesByID[other.id]?.isOnline ?? false
                let otherMounts = fullInspection.mounts.filter { rec in
                    ExternalDriveRegistry.belongsToDrive(
                        recordPath: rec.imagePath ?? rec.externalRootPath,
                        recordVolumeUUID: rec.backingVolumeUUID,
                        targetURL: other.url,
                        targetVolumeRoot: otherRoot,
                        targetVolumeUUID: other.volumeUUID
                    )
                }
                let otherTransfers = fullInspection.transfers.filter { transfer in
                    guard transfer.cleanupDisposition != .keep, transfer.retainedCopyRemovedAt == nil else { return false }
                    return transferMatchesDrive(transfer) { path, uuid in
                        ExternalDriveRegistry.belongsToDrive(
                            recordPath: path,
                            recordVolumeUUID: uuid,
                            targetURL: other.url,
                            targetVolumeRoot: otherRoot,
                            targetVolumeUUID: other.volumeUUID
                        )
                    }
                }
                let hasOtherAppTransfers = fullAppTransfers.records.contains { rec in
                    ExternalDriveRegistry.belongsToDrive(
                        recordPath: rec.destinationPath,
                        recordVolumeUUID: nil,
                        targetURL: other.url,
                        targetVolumeRoot: otherRoot,
                        targetVolumeUUID: other.volumeUUID
                    ) || ExternalDriveRegistry.belongsToDrive(
                        recordPath: rec.sourcePath,
                        recordVolumeUUID: nil,
                        targetURL: other.url,
                        targetVolumeRoot: otherRoot,
                        targetVolumeUUID: other.volumeUUID
                    )
                } || fullAppTransfers.issues.contains { issue in
                    issue.knownPaths.contains { path in
                        ExternalDriveRegistry.belongsToDrive(
                            recordPath: path,
                            recordVolumeUUID: nil,
                            targetURL: other.url,
                            targetVolumeRoot: otherRoot,
                            targetVolumeUUID: other.volumeUUID
                        )
                    }
                }
                let hasDirtyOrIntervention = otherMounts.contains { rec in
                    let mounted = isMountPoint(rec.mountPointURL)
                    if !mounted && rec.imageHealth == .dirty { return true }
                    if fullInspection.remountInterventions[rec.volumeUUID.uppercased()] != nil { return true }
                    if otherOnline && !mounted && rec.imageHealth != .maintenance { return true }
                    return false
                }
                let hasOtherUpdateAttentions = fullUpdateAttentions.contains { item in
                    ExternalDriveRegistry.belongsToDrive(
                        recordPath: item.externalPath,
                        recordVolumeUUID: item.volumeUUID,
                        targetURL: other.url,
                        targetVolumeRoot: otherRoot,
                        targetVolumeUUID: other.volumeUUID
                    )
                }
                let hasOtherPendingMoveOut = fullPendingMoveOuts.contains { item in
                    ExternalDriveRegistry.belongsToDrive(
                        recordPath: item.externalPath,
                        recordVolumeUUID: item.volumeUUID,
                        targetURL: other.url,
                        targetVolumeRoot: otherRoot,
                        targetVolumeUUID: other.volumeUUID
                    )
                }
                if hasDirtyOrIntervention || !otherTransfers.isEmpty || hasOtherAppTransfers || hasOtherUpdateAttentions || hasOtherPendingMoveOut {
                    attentionDriveIDs.insert(other.id)
                }
            }
            otherDriveAttentionIDs = attentionDriveIDs
        } else {
            inspection = fullInspection
            appTransferInventory = fullAppTransfers
            updateRecoveryAttentions = fullUpdateAttentions
            pendingMoveOutApps = fullPendingMoveOuts
            otherDrivesAssetCount = 0
            otherDriveAttentionIDs = []
        }

        // Partition mount records cleanly so zero-count rows are auto-hidden.
        let legacyRoot = activeLegacyImage.map { $0.libraryPath ?? $0.mountPath }
        let legacyChildMounts = legacyRoot.map { root in
            inspection.mounts.filter { PortalImageLaunchPreparation.contains($0.externalRootPath, in: root) }
        } ?? []
        let legacyChildIDs = Set(legacyChildMounts.map(\.id))

        let physicalMounts = inspection.mounts.filter {
            $0.effectiveBackingEngine == .apfsSubvolume && !legacyChildIDs.contains($0.id)
        }
        let sparseMounts = inspection.mounts.filter { $0.effectiveBackingEngine == .sparseBundle }
        let managedLinks = inspection.managedLinks

        let (liveExtraAPFSVolumes, misplacedOrphanVolumes): ([LiveMountedAPFSVolume], [LiveMountedAPFSVolume]) = {
            guard driveSnapshot?.isOnline == true,
                  !suppressVolumeAccess,
                  let externalDriveURL else { return ([], []) }
            let knownPaths = Set(inspection.mounts.map { DiskEjectionController.standardizedPath($0.mountPointPath) })
            let knownUUIDs = Set(inspection.mounts.map { $0.volumeUUID.uppercased() })
            var healthy: [LiveMountedAPFSVolume] = []
            var misplaced: [LiveMountedAPFSVolume] = []
            for live in liveAPFSVolumeDiscoverer(externalDriveURL) {
                let normalized = DiskEjectionController.standardizedPath(live.mountPointPath)
                let uuidUpper = live.volumeUUID.uppercased()
                let isMisplaced = live.isMisplacedAutoMount
                    || DiskEjectionController.path(normalized, isWithin: ContainerVolumeMigrator.autoMountRoot)
                if isMisplaced {
                    // Recorded volumes stranded in `/Volumes/AppPorts-*` are already surfaced by `.unmountedVolumes`.
                    if !knownUUIDs.contains(uuidUpper) {
                        misplaced.append(live)
                    }
                } else if !knownPaths.contains(normalized) && !knownUUIDs.contains(uuidUpper) {
                    healthy.append(live)
                }
            }
            return (healthy, misplaced)
        }()

        let liveExtraSymlinks: [LiveExternalSymlink] = {
            guard let externalDriveURL else { return [] }
            let knownOriginals = Set(managedLinks.map { DiskEjectionController.standardizedPath($0.originalPath) })
            return liveSymlinkDiscoverer(externalDriveURL, selectedDriveVolumeRoot).filter { live in
                !knownOriginals.contains(DiskEjectionController.standardizedPath(live.originalPath))
            }
        }()

        var categories: [CategorySummary] = []

        // 1. External Apps (only if > 0; sorted by size descending, top 5 shown + overflow link)
        if !externalApps.isEmpty {
            let totalBytes = externalApps.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
            let sizeText = totalBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: totalBytes) : nil
            let detail = activeLegacyImage != nil
                ? String(format: "存放于原有应用库映像 %@".localized, legacyRoot ?? "")
                : "已从本机迁往外置存储，桌面启动无感".localized
            let sortedApps = externalApps.sorted { lhs, rhs in
                if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            let driveIsOnline = driveSnapshot?.isOnline == true && !suppressVolumeAccess
            let items = sortedApps.prefix(Self.maxPreviewAppsCount).map { app in
                let bundleID = driveIsOnline ? Bundle(url: app.displayURL)?.bundleIdentifier : nil
                return DetailItem(
                    id: app.id,
                    title: app.name,
                    subtitle: app.path.path,
                    status: app.status == "已链接" ? "已链接".localized : "外置".localized,
                    sizeBytes: app.sizeBytes > 0 ? app.sizeBytes : nil,
                    volumeUUID: nil,
                    iconKind: .app,
                    iconPath: app.displayURL.standardizedFileURL.path,
                    bundleIdentifier: bundleID,
                    launchURL: app.displayURL,
                    revealURL: app.path,
                    copyPath: app.path.path,
                    isOnline: driveIsOnline
                )
            }
            categories.append(CategorySummary(
                kind: .apps,
                title: "外置应用".localized,
                badge: nil,
                detail: detail,
                count: externalApps.count,
                countText: "%d 个".localizedFormat(externalApps.count),
                sizeText: sizeText,
                compactTarget: nil,
                revealURL: externalDriveURL,
                items: items,
                overflowCount: max(0, externalApps.count - Self.maxPreviewAppsCount)
            ))
        }

        // 2. Physical APFS Data Volumes (ledger records + live mounted AppPorts-* APFS volumes on same container)
        let totalPhysicalCount = physicalMounts.count + liveExtraAPFSVolumes.count
        if totalPhysicalCount > 0 {
            let ledgerOnlineCount = physicalMounts.filter { isMountPoint($0.mountPointURL) }.count
            let onlineCount = ledgerOnlineCount + liveExtraAPFSVolumes.count
            let combinedNames = physicalMounts.map {
                Self.localizedMountDisplayName(appName: $0.appName, mountPointPath: $0.mountPointPath)
            } + liveExtraAPFSVolumes.map {
                Self.localizedMountDisplayName(appName: $0.appName, mountPointPath: $0.mountPointPath)
            }
            let appNames = Array(NSOrderedSet(array: combinedNames).compactMap { $0 as? String })
            let previewNames = appNames.prefix(4).localizedListJoined
            let detail: String
            if onlineCount == totalPhysicalCount {
                detail = previewNames.isEmpty
                    ? "原生 APFS 卷直接挂载".localized
                    : String(format: "%@ 等 · 性能无损".localized, previewNames)
            } else {
                detail = String(format: "在线 %d/%d 项 · 原生 APFS 卷直接挂载".localized, onlineCount, totalPhysicalCount)
            }
            let ledgerItems = physicalMounts.map { rec in
                let mounted = isMountPoint(rec.mountPointURL)
                let displayName = Self.localizedMountDisplayName(appName: rec.appName, mountPointPath: rec.mountPointPath)
                return DetailItem(
                    id: rec.id,
                    title: "\(displayName) · \(rec.mountPointURL.lastPathComponent)",
                    subtitle: rec.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: mounted ? "在线".localized : "离线".localized,
                    sizeBytes: nil,
                    volumeUUID: rec.volumeUUID.uppercased(),
                    iconKind: .volume,
                    iconPath: nil,
                    bundleIdentifier: rec.bundleIdentifier,
                    launchURL: nil,
                    revealURL: rec.mountPointURL,
                    copyPath: rec.mountPointPath,
                    isOnline: mounted
                )
            }
            let liveItems = liveExtraAPFSVolumes.map { live in
                let displayName = Self.localizedMountDisplayName(appName: live.appName, mountPointPath: live.mountPointPath)
                return DetailItem(
                    id: "live-\(live.volumeUUID.uppercased())",
                    title: "\(displayName) · \(live.directoryName)",
                    subtitle: live.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: "在线".localized,
                    sizeBytes: nil,
                    volumeUUID: live.volumeUUID.uppercased(),
                    iconKind: .volume,
                    iconPath: nil,
                    bundleIdentifier: live.bundleIdentifier,
                    launchURL: nil,
                    revealURL: URL(fileURLWithPath: live.mountPointPath),
                    copyPath: live.mountPointPath,
                    isOnline: true
                )
            }
            categories.append(CategorySummary(
                kind: .apfsVolumes,
                title: "直连数据卷".localized,
                badge: "物理 APFS".localized,
                detail: detail,
                count: totalPhysicalCount,
                countText: "%d 项".localizedFormat(totalPhysicalCount),
                sizeText: nil,
                compactTarget: nil,
                revealURL: nil,
                items: ledgerItems + liveItems
            ))
        }

        // 3. Sparse Disk Image OR Legacy App Library Image (only if active legacy image or sparse mounts > 0)
        let allowVolumeIO = !suppressVolumeAccess && driveSnapshot?.isOnline == true
        if let legacy = activeLegacyImage {
            let resolvedLegacy = allowVolumeIO ? ((try? AppLibraryImageRecovery.resolveLocalImage(legacy)) ?? legacy) : legacy
            let imageURL = URL(fileURLWithPath: resolvedLegacy.imagePath)
            let bandsBytes = allowVolumeIO ? SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL) : 0
            let virtualCapacityBytes = allowVolumeIO ? SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: imageURL) : nil
            let capacityStatus = virtualCapacityBytes.map {
                SparseBundleCommandSet.VirtualCapacityStatus(virtualCapacityBytes: $0, usedBytes: bandsBytes)
            }
            let sizeText = bandsBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: bandsBytes) : nil
            let imageName = imageURL.lastPathComponent
            let detail = legacyChildMounts.isEmpty
                ? String(format: "%@ · 复用原有应用库映像".localized, imageName)
                : "%@ · 含 %d 个数据卷，共用原映像不嵌套".localizedFormat(imageName, legacyChildMounts.count)
            let items = legacyChildMounts.map { rec in
                let mounted = isMountPoint(rec.mountPointURL)
                return DetailItem(
                    id: rec.id,
                    title: "\(Self.localizedMountDisplayName(appName: rec.appName, mountPointPath: rec.mountPointPath)) · \(rec.mountPointURL.lastPathComponent)",
                    subtitle: rec.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: mounted ? "在线".localized : "离线".localized,
                    sizeBytes: nil,
                    volumeUUID: rec.volumeUUID.uppercased(),
                    iconKind: .volume,
                    iconPath: nil,
                    bundleIdentifier: rec.bundleIdentifier,
                    launchURL: nil,
                    revealURL: rec.mountPointURL,
                    copyPath: rec.mountPointPath,
                    isOnline: mounted
                )
            }
            let hostCapacity = allowVolumeIO ? SparseBundleCommandSet.hostStorageCapacity(for: imageURL) : nil
            let legacyActionItem = SparseImageActionItem(
                id: "library:\(imageURL.path)",
                displayName: imageName,
                imagePath: imageURL.path,
                bandsBytes: bandsBytes,
                virtualCapacityBytes: virtualCapacityBytes,
                usedBytesForCeiling: bandsBytes,
                isNearCapacityCeiling: capacityStatus?.isNearCeiling == true,
                recommendedExpandedGiB: virtualCapacityBytes.map {
                    SparseBundleCommandSet.recommendedExpandedCapacityGiB(
                        currentCapacityBytes: $0,
                        usedBytes: bandsBytes,
                        bandsPhysicalBytes: bandsBytes,
                        host: hostCapacity
                    )
                },
                memberCount: max(1, legacyChildMounts.count),
                isEncrypted: false,
                compactTarget: .appLibraryImage(resolvedLegacy),
                revealURL: imageURL
            )
            categories.append(CategorySummary(
                kind: .sparseImages,
                title: "应用库映像".localized,
                badge: "已兼容复用".localized,
                detail: detail,
                count: max(1, legacyChildMounts.count),
                countText: legacyChildMounts.isEmpty
                    ? "1 个映像".localized
                    : "%d 项".localizedFormat(legacyChildMounts.count),
                sizeText: sizeText,
                compactTarget: legacyActionItem.compactTarget,
                sparseImages: [legacyActionItem],
                revealURL: imageURL,
                items: items
            ))
        } else if !sparseMounts.isEmpty {
            let poolsByID = Dictionary(uniqueKeysWithValues: inspection.pools.map { ($0.id, $0) })
            var membersByPath: [String: [ContainerMountRecord]] = [:]
            for rec in sparseMounts {
                let effectivePath: String?
                if allowVolumeIO {
                    effectivePath = SparseBundleBackend.resolveLocalImageURL(
                        imagePath: rec.imagePath,
                        backingVolumeUUID: rec.backingVolumeUUID,
                        imageRelativePath: rec.imageRelativePath
                    )?.path ?? rec.imagePath
                } else {
                    effectivePath = rec.imagePath
                }
                guard let effectivePath, !effectivePath.isEmpty else { continue }
                membersByPath[effectivePath, default: []].append(rec)
            }
            let groupedPaths = membersByPath.keys.sorted()
            let sparseImageEntries: [SparseImageActionItem] = groupedPaths.compactMap { path in
                guard let members = membersByPath[path], !members.isEmpty else { return nil }
                let imageURL = URL(fileURLWithPath: path)
                let bandsBytes = allowVolumeIO ? SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL) : 0
                let virtualCapacityBytes = allowVolumeIO ? SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: imageURL) : nil
                let poolID = members.first?.poolID
                let hostCapacity = allowVolumeIO ? SparseBundleCommandSet.hostStorageCapacity(for: imageURL) : nil
                let liveMountedUsed: Int64? = allowVolumeIO
                    ? members.first(where: { isMountPoint($0.mountPointURL) }).flatMap { mountedMember in
                        guard let values = try? mountedMember.mountPointURL.resourceValues(
                            forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
                        ),
                              let total = values.volumeTotalCapacity,
                              let avail = values.volumeAvailableCapacity,
                              total > 0 else { return nil }
                        return Int64(max(0, total - avail))
                    }
                    : nil
                let logicalUsed: Int64
                if let poolID, let pool = poolsByID[poolID] {
                    logicalUsed = pool.lastKnownLogicalUsedBytes ?? 0
                } else {
                    logicalUsed = members.reduce(Int64(0)) { $0 + ($1.lastKnownLogicalUsedBytes ?? 0) }
                }
                // Prefer live APFS container usage when mounted, then last measured logical usage
                // when detached (so unreclaimed dead bands trigger compact, not false expand),
                // falling back to physical bands only when no logical usage has been recorded.
                let usedForCeiling = liveMountedUsed ?? (logicalUsed > 0 ? logicalUsed : bandsBytes)
                let capacityStatus = virtualCapacityBytes.map {
                    SparseBundleCommandSet.VirtualCapacityStatus(virtualCapacityBytes: $0, usedBytes: usedForCeiling)
                }
                let encrypted = members.contains { $0.isEncrypted == true }
                return SparseImageActionItem(
                    id: "data:\(path)",
                    displayName: imageURL.lastPathComponent,
                    imagePath: path,
                    bandsBytes: bandsBytes,
                    virtualCapacityBytes: virtualCapacityBytes,
                    usedBytesForCeiling: usedForCeiling,
                    isNearCapacityCeiling: capacityStatus?.isNearCeiling == true,
                    recommendedExpandedGiB: virtualCapacityBytes.map {
                        SparseBundleCommandSet.recommendedExpandedCapacityGiB(
                            currentCapacityBytes: $0,
                            usedBytes: usedForCeiling,
                            bandsPhysicalBytes: bandsBytes,
                            host: hostCapacity
                        )
                    },
                    memberCount: members.count,
                    isEncrypted: encrypted,
                    compactTarget: .managedDataImage(
                        imagePath: path,
                        poolID: poolID,
                        volumeUUIDs: members.map(\.volumeUUID),
                        isEncrypted: encrypted
                    ),
                    revealURL: imageURL
                )
            }

            let primaryImage = sparseImageEntries.first
            let totalBandsBytes = sparseImageEntries.reduce(Int64(0)) { $0 + $1.bandsBytes }
            let totalLogical = inspection.pools.reduce(Int64(0)) { acc, pool in
                acc + (pool.lastKnownLogicalUsedBytes ?? 0)
            } + sparseMounts.filter { $0.poolID == nil }.reduce(Int64(0)) { acc, rec in
                acc + (rec.lastKnownLogicalUsedBytes ?? 0)
            }
            let reclaimable = totalLogical > 0 ? max(0, totalBandsBytes - totalLogical) : 0
            let hasDirty = sparseMounts.contains { $0.imageHealth == .dirty && !isMountPoint($0.mountPointURL) }
            let hasNearLimit = sparseImageEntries.contains(where: \.isNearCapacityCeiling)
            let imageLabel: String
            if sparseImageEntries.count > 1 {
                imageLabel = "%d 个稀疏映像".localizedFormat(sparseImageEntries.count)
            } else {
                imageLabel = primaryImage?.displayName ?? "AppPorts.sparsebundle"
            }

            let detail: String
            if hasDirty {
                detail = String(format: "%@ · 检测到异常断开，挂载前会自动只读检查".localized, imageLabel)
            } else if hasNearLimit {
                detail = String(format: "%@ · 容量接近虚拟上限，建议扩容".localized, imageLabel)
            } else if reclaimable >= 512 * 1024 * 1024 {
                detail = String(
                    format: "%@ · 可回收约 %@".localized,
                    imageLabel,
                    LocalizedByteCountFormatter.string(fromByteCount: reclaimable)
                )
            } else {
                detail = String(format: "%@ · 按实际写入占用空间".localized, imageLabel)
            }

            let items = sparseMounts.map { rec in
                let mounted = isMountPoint(rec.mountPointURL)
                let status: String
                if rec.imageHealth == .maintenance {
                    status = "维护中".localized
                } else if mounted {
                    status = "在线".localized
                } else if rec.imageHealth == .dirty {
                    status = "待检查".localized
                } else {
                    status = "离线".localized
                }
                return DetailItem(
                    id: rec.id,
                    title: "\(Self.localizedMountDisplayName(appName: rec.appName, mountPointPath: rec.mountPointPath)) · \(rec.mountPointURL.lastPathComponent)",
                    subtitle: rec.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: status,
                    sizeBytes: rec.lastKnownLogicalUsedBytes,
                    volumeUUID: rec.volumeUUID.uppercased(),
                    iconKind: .volume,
                    iconPath: nil,
                    bundleIdentifier: rec.bundleIdentifier,
                    launchURL: nil,
                    revealURL: rec.mountPointURL,
                    copyPath: rec.mountPointPath,
                    isOnline: mounted
                )
            }
            categories.append(CategorySummary(
                kind: .sparseImages,
                title: "稀疏磁盘映像".localized,
                badge: hasDirty ? "待检查".localized : (hasNearLimit ? "接近上限".localized : nil),
                detail: detail,
                count: sparseMounts.count,
                countText: "%d 项".localizedFormat(sparseMounts.count),
                sizeText: totalBandsBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: totalBandsBytes) : nil,
                compactTarget: primaryImage?.compactTarget,
                sparseImages: sparseImageEntries,
                revealURL: primaryImage?.revealURL,
                items: items
            ))
        }

        // 4. Managed + Live-discovered Symlinks (only if > 0)
        let totalSymlinkCount = managedLinks.count + liveExtraSymlinks.count
        if totalSymlinkCount > 0 {
            let allNames = managedLinks.map { URL(fileURLWithPath: $0.originalPath).lastPathComponent }
                + liveExtraSymlinks.map(\.displayName)
            let previewNames = Array(NSOrderedSet(array: allNames).compactMap { $0 as? String })
                .prefix(4)
                .localizedListJoined
            let detail = previewNames.isEmpty
                ? "非沙盒目录符号链接映射".localized
                : String(format: "%@ 等非沙盒目录映射".localized, previewNames)
            let driveIsOnline = driveSnapshot?.isOnline == true && !suppressVolumeAccess
            let ledgerItems = managedLinks.map { link in
                DetailItem(
                    id: link.id,
                    title: URL(fileURLWithPath: link.originalPath).lastPathComponent,
                    subtitle: link.destinationPath,
                    status: "符号链接".localized,
                    sizeBytes: nil,
                    volumeUUID: nil,
                    iconKind: .symlink,
                    iconPath: nil,
                    bundleIdentifier: nil,
                    launchURL: nil,
                    revealURL: URL(fileURLWithPath: link.destinationPath),
                    localEntryURL: URL(fileURLWithPath: link.originalPath),
                    copyPath: link.destinationPath,
                    isOnline: driveIsOnline
                )
            }
            let liveItems = liveExtraSymlinks.map { live in
                DetailItem(
                    id: "live-link-\(DiskEjectionController.standardizedPath(live.originalPath))",
                    title: live.displayName,
                    subtitle: live.destinationPath,
                    status: "符号链接".localized,
                    sizeBytes: nil,
                    volumeUUID: nil,
                    iconKind: .symlink,
                    iconPath: nil,
                    bundleIdentifier: nil,
                    launchURL: nil,
                    revealURL: URL(fileURLWithPath: live.destinationPath),
                    localEntryURL: URL(fileURLWithPath: live.originalPath),
                    copyPath: live.destinationPath,
                    isOnline: driveIsOnline
                )
            }
            categories.append(CategorySummary(
                kind: .symlinks,
                title: "快捷链接".localized,
                badge: "符号链接".localized,
                detail: detail,
                count: totalSymlinkCount,
                countText: "%d 项".localizedFormat(totalSymlinkCount),
                sizeText: nil,
                compactTarget: nil,
                revealURL: externalDriveURL,
                items: ledgerItems + liveItems
            ))
        }

        // Prepare ShipIt retained backups first so their paths are excluded from
        // unowned orphan disk artifact discovery below (rendered as category #6).
        let updateBackups: [ShipItUpdateRecovery.RetainedBackup] = {
            guard driveSnapshot?.isOnline == true, !suppressVolumeAccess else { return [] }
            let all = updateRetainedBackupsProvider()
            guard let targetURL = externalDriveURL else { return all }
            return all.filter { backup in
                ExternalDriveRegistry.belongsToDrive(
                    recordPath: backup.backupURL.path,
                    recordVolumeUUID: backup.volumeUUID,
                    targetURL: targetURL,
                    targetVolumeRoot: selectedDriveVolumeRoot,
                    targetVolumeUUID: selectedDriveVolumeUUID
                )
            }
        }()

        // 5. Retained unused copies & backups: user-kept local copies, preserved
        //    historical data materials, signature original snapshots, and unowned
        //    hidden `.appports-*` backup/staging leftovers discovered read-only on disk.
        let keptTransfers = inspection.transfers.filter {
            $0.retainedCopyRemovedAt == nil && $0.cleanupDisposition == .keep
        }
        var retainedItems: [DetailItem] = keptTransfers.map { transfer in
            let rawPath = transfer.backupPath ?? transfer.originalPath
            return DetailItem(
                id: transfer.id.uuidString,
                title: transfer.appName,
                subtitle: rawPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                status: "已保留旧副本".localized,
                sizeBytes: nil,
                volumeUUID: nil,
                iconKind: .retainedBackup,
                iconPath: nil,
                bundleIdentifier: nil,
                launchURL: nil,
                revealURL: URL(fileURLWithPath: rawPath),
                copyPath: rawPath,
                isOnline: true
            )
        }
        let retainedSignatureMaterials: [SignatureMaterial] = {
            guard !suppressVolumeAccess else { return [] }
            let allowedKinds: Set<SignatureMaterial.Kind> = [
                .historicalSnapshot, .retiredSnapshot, .orphanSnapshot, .unclaimedTemporary
            ]
            return signatureMaterialsProvider().filter { material in
                guard allowedKinds.contains(material.kind),
                      FileManager.default.fileExists(atPath: material.url.path) else {
                    return false
                }
                guard let targetURL = externalDriveURL, registeredDrives.count >= 2 else { return true }
                // Local backups under ~/Library or /Applications stay visible on every drive;
                // external-volume backups follow multi-drive scoping.
                if !material.url.path.hasPrefix("/Volumes/") { return true }
                return ExternalDriveRegistry.belongsToDrive(
                    recordPath: material.url.path,
                    recordVolumeUUID: nil,
                    targetURL: targetURL,
                    targetVolumeRoot: selectedDriveVolumeRoot,
                    targetVolumeUUID: selectedDriveVolumeUUID
                )
            }
        }()
        for material in inspection.preservedMaterials {
            let candidatePath = material.paths.first(where: { path in
                path != material.originalPath && FileManager.default.fileExists(atPath: path)
            }) ?? material.paths.first(where: { FileManager.default.fileExists(atPath: $0) })
                ?? material.paths.first
                ?? material.originalPath
            retainedItems.append(DetailItem(
                id: "preserved-material:" + material.id.uuidString,
                title: material.appName,
                subtitle: candidatePath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                status: "已保留".localized,
                sizeBytes: nil,
                volumeUUID: material.volumeUUID,
                iconKind: .retainedBackup,
                iconPath: nil,
                bundleIdentifier: nil,
                launchURL: nil,
                revealURL: URL(fileURLWithPath: candidatePath),
                copyPath: candidatePath,
                isOnline: FileManager.default.fileExists(atPath: candidatePath)
            ))
        }
        for material in retainedSignatureMaterials {
            retainedItems.append(DetailItem(
                id: "signature-material:" + material.id,
                title: Self.stripAppSuffix(material.appName),
                subtitle: material.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                status: material.canDelete ? "可放心删除".localized : "已保留".localized,
                sizeBytes: material.sizeBytes,
                volumeUUID: nil,
                iconKind: .retainedBackup,
                iconPath: nil,
                bundleIdentifier: material.bundleIdentifier,
                launchURL: nil,
                revealURL: material.url,
                copyPath: material.url.path,
                isOnline: true,
                retainedDeletionTarget: material.canDelete ? .signatureMaterial(material.id) : nil
            ))
        }
        let orphanRetainedArtifacts: [OrphanRetainedArtifact] = {
            guard !suppressVolumeAccess else { return [] }
            let claimed = Self.collectClaimedRetainedPaths(
                appTransfers: fullAppTransfers,
                inspection: fullInspection,
                updateBackups: updateBackups,
                updateAttentions: fullUpdateAttentions,
                signatureMaterials: retainedSignatureMaterials
            )
            let externalScanDirs: [URL] = {
                guard driveSnapshot?.isOnline == true, let externalDriveURL else { return [] }
                return [externalDriveURL, AppSearchExclusionService.library(in: externalDriveURL)]
            }()
            return orphanRetainedArtifactsProvider(externalScanDirs, claimed)
        }()
        for artifact in orphanRetainedArtifacts {
            let normalized = DiskEjectionController.standardizedPath(artifact.url.path)
            retainedItems.append(DetailItem(
                id: "orphan-artifact:" + normalized,
                title: artifact.displayTitle,
                subtitle: artifact.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                status: "可放心删除".localized,
                sizeBytes: nil,
                volumeUUID: nil,
                iconKind: .retainedBackup,
                iconPath: nil,
                bundleIdentifier: nil,
                launchURL: nil,
                revealURL: artifact.url,
                copyPath: artifact.url.path,
                isOnline: true,
                retainedDeletionTarget: .orphanArtifact(artifact.url)
            ))
        }
        if !retainedItems.isEmpty {
            let initialRetainedBytes = retainedItems.compactMap(\.sizeBytes).filter { $0 > 0 }.reduce(Int64(0), +)
            let hasManageableDataCopies = !keptTransfers.isEmpty || !inspection.preservedMaterials.isEmpty
            let retainedDetail = hasManageableDataCopies
                ? "当前正在使用的应用和数据不依赖这些旧副本，确认一切正常后可一键清理或在访达中放心删除以释放空间".localized
                : "当前正在使用的应用和数据都不会读取这些历史备份，确认日常使用正常后可放心删除以释放空间".localized
            categories.append(CategorySummary(
                kind: .retainedBackups,
                title: "历史旧副本".localized,
                badge: "当前未使用".localized,
                detail: retainedDetail,
                count: retainedItems.count,
                countText: "%d 项".localizedFormat(retainedItems.count),
                sizeText: initialRetainedBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: initialRetainedBytes) : nil,
                compactTarget: nil,
                revealURL: nil,
                items: retainedItems,
                overflowCount: 0,
                retainedCleanupOperationIDs: keptTransfers.filter(\.isDataSwitchComplete).map(\.id),
                hasManageableDataRetainedCopies: hasManageableDataCopies
            ))
        }

        // 6. Retained ShipIt old-version backups on the external volume (only inspected while online and not yielding).
        if !updateBackups.isEmpty {
            let items = updateBackups.map { backup in
                let subtitle: String
                if let version = backup.version, !version.isEmpty {
                    subtitle = "\(String(format: "Version %@".localized, version)) · \(backup.backupURL.lastPathComponent)"
                } else {
                    subtitle = backup.backupURL.lastPathComponent
                }
                return DetailItem(
                    id: backup.receiptKey,
                    title: Self.stripAppSuffix(backup.appName),
                    subtitle: subtitle,
                    status: "已保留旧版".localized,
                    sizeBytes: nil,
                    volumeUUID: backup.volumeUUID,
                    iconKind: .retainedBackup,
                    iconPath: nil,
                    bundleIdentifier: backup.bundleIdentifier,
                    launchURL: nil,
                    revealURL: backup.backupURL,
                    copyPath: backup.backupURL.path,
                    isOnline: true,
                    updateBackupReceiptKey: backup.receiptKey
                )
            }
            categories.append(CategorySummary(
                kind: .updateBackups,
                title: "更新旧版备份".localized,
                badge: "已保留".localized,
                detail: "应用通过更新守护完成升级后保留的旧版本；确认新版正常后可清理释放外置盘空间".localized,
                count: updateBackups.count,
                countText: "%d 项".localizedFormat(updateBackups.count),
                sizeText: nil,
                compactTarget: nil,
                revealURL: externalDriveURL,
                items: items,
                overflowCount: 0,
                retainedUpdateBackupKeys: updateBackups.map(\.receiptKey)
            ))
        }

        let leftoverVolumes: [LeftoverDataVolumeItem] = {
            guard driveSnapshot?.isOnline == true,
                  !suppressVolumeAccess,
                  let appPresenceProvider else { return [] }
            let presence = appPresenceProvider(localApps, externalApps)
            return LeftoverDataVolumeService.detectLeftoverVolumes(
                mounts: inspection.mounts,
                transfers: inspection.transfers,
                cleanups: inspection.cleanups,
                preservedMaterials: inspection.preservedMaterials,
                presence: presence,
                isMountPoint: isMountPoint
            )
        }()

        let hasSearchExclusionLibrary: Bool? = {
            guard driveSnapshot?.isOnline == true,
                  !suppressVolumeAccess,
                  let externalDriveURL else { return nil }
            let libraryURL = AppSearchExclusionService.library(in: externalDriveURL)
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: libraryURL.path, isDirectory: &isDir) && isDir.boolValue
        }()

        let totalDataItems = inspection.mounts.count + liveExtraAPFSVolumes.count + totalSymlinkCount
        return ComputedSnapshot(
            drive: driveSnapshot,
            categories: categories,
            totalAppsCount: externalApps.count,
            totalDataItemsCount: totalDataItems,
            inspection: inspection,
            appTransferInventory: appTransferInventory,
            updateRecoveryAttentions: updateRecoveryAttentions,
            pendingMoveOutApps: pendingMoveOutApps,
            activeLegacyImage: activeLegacyImage,
            detectedNetworkShare: detectedNetworkShare,
            liveExtraAPFSVolumes: liveExtraAPFSVolumes,
            liveExtraSymlinks: liveExtraSymlinks,
            misplacedOrphanVolumes: misplacedOrphanVolumes,
            leftoverVolumes: leftoverVolumes,
            selectedDriveVolumeUUID: selectedDriveVolumeUUID,
            hasSearchExclusionLibrary: hasSearchExclusionLibrary,
            otherDrivesAssetCount: otherDrivesAssetCount,
            otherDriveAttentionIDs: otherDriveAttentionIDs,
            driveStatusesByID: driveStatusesByID
        )
    }

    // MARK: - Live APFS volume discovery (pure kernel mount table, zero diskutil)

    nonisolated static func discoverLiveAppPortsAPFSVolumes(for externalDriveURL: URL) -> [LiveMountedAPFSVolume] {
        guard let rawMountRoot = DiskEjectionController.mountedExternalVolumeRoot(for: externalDriveURL),
              let mountTable = try? DiskUtility.kernelMountTable() else {
            return []
        }
        let targetMountRoot = DiskEjectionController.standardizedPath(rawMountRoot)
        guard let targetDevice = mountTable.first(where: {
            DiskEjectionController.standardizedPath($0.value) == targetMountRoot
        })?.key,
              let containerPrefix = apfsContainerDevicePrefix(for: targetDevice) else {
            return []
        }

        var discovered: [LiveMountedAPFSVolume] = []
        for (device, rawPath) in mountTable where device.hasPrefix(containerPrefix) {
            let path = DiskEjectionController.standardizedPath(rawPath)
            if path == "/" || path == "/System/Volumes/Data" || path == targetMountRoot { continue }
            if path.contains("/.Trash/") || path.hasSuffix("/.Trash") { continue }
            let url = URL(fileURLWithPath: path)
            guard let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey]),
                  let volumeName = values.volumeName,
                  volumeName.hasPrefix("AppPorts-") else { continue }
            let uuid = (values.volumeUUIDString ?? path).uppercased()
            let isMisplaced = DiskEjectionController.path(path, isWithin: ContainerVolumeMigrator.autoMountRoot)
            if isMisplaced {
                let home = URL(fileURLWithPath: NSHomeDirectory())
                if let marker = OrphanedVolumeAdoption.readMarker(at: url) {
                    let targetURL = URL(fileURLWithPath: marker.mountPointPath)
                    let bundleID = OrphanedVolumeAdoption.containerIdentifier(
                        forMountPointPath: marker.mountPointPath,
                        homeDirectory: home
                    )
                    let blockReason: String?
                    if case .rejected(let reason) = OrphanedVolumeAdoption.inspectMountPoint(targetURL) {
                        blockReason = reason
                    } else {
                        blockReason = nil
                    }
                    discovered.append(LiveMountedAPFSVolume(
                        volumeUUID: uuid,
                        volumeName: volumeName,
                        mountPointPath: path,
                        appName: marker.appName,
                        bundleIdentifier: bundleID,
                        directoryName: targetURL.lastPathComponent,
                        isMisplacedAutoMount: true,
                        targetMountPointPath: marker.mountPointPath,
                        blockReason: blockReason
                    ))
                } else {
                    let parsed = parseAppPortsVolumeMetadata(volumeName: volumeName, mountPointPath: path)
                    discovered.append(LiveMountedAPFSVolume(
                        volumeUUID: uuid,
                        volumeName: volumeName,
                        mountPointPath: path,
                        appName: parsed.appName,
                        bundleIdentifier: parsed.bundleIdentifier,
                        directoryName: parsed.directoryName,
                        isMisplacedAutoMount: true
                    ))
                }
            } else {
                let parsed = parseAppPortsVolumeMetadata(volumeName: volumeName, mountPointPath: path)
                discovered.append(LiveMountedAPFSVolume(
                    volumeUUID: uuid,
                    volumeName: volumeName,
                    mountPointPath: path,
                    appName: parsed.appName,
                    bundleIdentifier: parsed.bundleIdentifier,
                    directoryName: parsed.directoryName,
                    isMisplacedAutoMount: false
                ))
            }
        }
        return discovered.sorted { lhs, rhs in
            let order = lhs.appName.localizedCaseInsensitiveCompare(rhs.appName)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.directoryName.localizedCaseInsensitiveCompare(rhs.directoryName) == .orderedAscending
        }
    }

    nonisolated static func parseAppPortsVolumeMetadata(
        volumeName: String,
        mountPointPath: String
    ) -> (appName: String, bundleIdentifier: String?, directoryName: String) {
        let mountURL = URL(fileURLWithPath: mountPointPath)
        let directoryName = mountURL.lastPathComponent

        var bundleIdentifier: String?
        let components = mountURL.standardizedFileURL.pathComponents
        if let containersIndex = components.firstIndex(of: "Containers"),
           containersIndex + 1 < components.count {
            let candidate = components[containersIndex + 1]
            if candidate.contains(".") {
                bundleIdentifier = candidate
            }
        }

        var body = volumeName
        if body.hasPrefix("AppPorts-") {
            body = String(body.dropFirst("AppPorts-".count))
        }
        let parts = body.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        var coreParts = parts
        if let last = coreParts.last, last.count == 6, last.allSatisfy({ $0.isHexDigit }) {
            coreParts.removeLast()
        }
        let ownerSegment = coreParts.first ?? body

        if bundleIdentifier == nil, ownerSegment.contains(".") {
            bundleIdentifier = ownerSegment
        }

        let resolvedAppName: String
        if let bundleIdentifier,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
           !appURL.standardizedFileURL.path.hasPrefix("/Volumes/") {
            let display = FileManager.default.displayName(atPath: appURL.path)
            resolvedAppName = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
        } else {
            resolvedAppName = ownerSegment.replacingOccurrences(of: "_", with: " ")
        }

        return (resolvedAppName, bundleIdentifier, directoryName)
    }

    nonisolated static func apfsContainerDevicePrefix(for devicePath: String) -> String? {
        guard devicePath.hasPrefix("/dev/disk") else { return nil }
        let suffix = devicePath.dropFirst("/dev/disk".count)
        guard let sliceIndex = suffix.firstIndex(of: "s") else { return nil }
        let diskNumber = suffix[..<sliceIndex]
        guard !diskNumber.isEmpty, diskNumber.allSatisfy(\.isNumber) else { return nil }
        return "/dev/disk\(diskNumber)s"
    }

    // MARK: - Live local symlink discovery (pure local lstat + readlink, zero external-volume I/O)

    /// Discovers legacy or pre-index AppPorts symlinks under local `~/Library/*`, known dot-folders,
    /// and saved custom directories pointing to `externalDriveURL` (or its volume root).
    /// Strictly uses `lstat` + `readlink` on local paths only — never follows symlinks and never
    /// touches `/Volumes/...`, so it is safe while offline or yielding for ejection.
    nonisolated static func discoverLiveExternalSymlinks(
        for externalDriveURL: URL,
        targetVolumeRoot: String? = nil,
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        customLocalPaths: [String]? = nil
    ) -> [LiveExternalSymlink] {
        let fm = FileManager.default
        let resolvedRoot = targetVolumeRoot ?? ExternalDriveRegistry.externalVolumeRoot(from: externalDriveURL.path)
        var seenOriginals: Set<String> = []
        var discovered: [LiveExternalSymlink] = []

        func inspectCandidate(at candidateURL: URL) {
            let localPath = DiskEjectionController.standardizedPath(candidateURL.path)
            guard !localPath.isEmpty, !seenOriginals.contains(localPath) else { return }
            var info = stat()
            guard lstat(localPath, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK else { return }
            guard let rawTarget = try? fm.destinationOfSymbolicLink(atPath: localPath), !rawTarget.isEmpty else { return }
            let resolvedTarget: String
            if rawTarget.hasPrefix("/") {
                resolvedTarget = DiskEjectionController.standardizedPath(rawTarget)
            } else {
                let parent = URL(fileURLWithPath: localPath).deletingLastPathComponent()
                resolvedTarget = DiskEjectionController.standardizedPath(
                    URL(fileURLWithPath: rawTarget, relativeTo: parent).path
                )
            }
            guard resolvedTarget.hasPrefix("/Volumes/"),
                  !resolvedTarget.contains("/.Trash/"),
                  !resolvedTarget.hasSuffix("/.Trash"),
                  !resolvedTarget.contains("/.Trashes/") else { return }
            guard ExternalDriveRegistry.belongsToDrive(
                recordPath: resolvedTarget,
                recordVolumeUUID: nil,
                targetURL: externalDriveURL,
                targetVolumeRoot: resolvedRoot,
                targetVolumeUUID: nil
            ) else { return }
            seenOriginals.insert(localPath)
            discovered.append(LiveExternalSymlink(
                originalPath: localPath,
                destinationPath: resolvedTarget,
                displayName: URL(fileURLWithPath: localPath).lastPathComponent
            ))
        }

        let libraryBase = homeDirectory.appendingPathComponent("Library", isDirectory: true)
        let librarySubdirs = [
            "Application Support",
            "Caches",
            "Containers",
            "Group Containers",
            "WebKit",
            "HTTPStorages",
            "Application Scripts",
            "Logs",
            "Saved Application State",
            "Preferences"
        ]
        for subdir in librarySubdirs {
            let parentURL = libraryBase.appendingPathComponent(subdir, isDirectory: true)
            guard let names = try? fm.contentsOfDirectory(atPath: parentURL.path) else { continue }
            for name in names {
                inspectCandidate(at: parentURL.appendingPathComponent(name))
            }
        }

        for folder in DataDirScanner.allKnownDotFoldersForMetadata {
            inspectCandidate(at: homeDirectory.appendingPathComponent(folder.relativePath))
        }

        let customPaths = customLocalPaths ?? CustomDirConfig.loadSavedConfigs().map(\.localPath)
        for path in customPaths where !path.isEmpty {
            inspectCandidate(at: URL(fileURLWithPath: path))
        }

        return discovered.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    // MARK: - Read-only orphan `.appports-*` retained artifact discovery & safe Trash cleanup

    private nonisolated static let orphanArtifactPrefixes = [
        ".appports-force-restore-",
        ".appports-entry-",
        ".appports-transfer-",
        ".appports-shipit-backup-",
        ".appports-migration-backup-",
        ".appports-restore-",
        ".appports-deleting-",
        ".appports-cleanup-",
        ".appports-link-backup-"
    ]

    private nonisolated static let orphanArtifactExactNames: Set<String> = [
        ".appports-app-backups"
    ]

    nonisolated static func matchesOrphanArtifactName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return false }
        return orphanArtifactExactNames.contains(name)
            || orphanArtifactPrefixes.contains(where: { name.hasPrefix($0) })
    }

    nonisolated static func collectClaimedRetainedPaths(
        appTransfers: AppTransferStore.Inventory,
        inspection: ContainerMountStore.Inspection,
        updateBackups: [ShipItUpdateRecovery.RetainedBackup],
        updateAttentions: [ShipItUpdateRecovery.AttentionSummary],
        signatureMaterials: [SignatureMaterial]
    ) -> Set<String> {
        var claimed: Set<String> = []
        func claim(_ rawPath: String?) {
            guard let rawPath, !rawPath.isEmpty else { return }
            let normalized = DiskEjectionController.standardizedPath(rawPath)
            if !normalized.isEmpty {
                claimed.insert(normalized)
            }
        }
        for record in appTransfers.records {
            claim(record.stagePath)
            claim(record.portalStagePath)
            claim(record.sourcePath)
            claim(record.destinationPath)
            for path in record.unclaimedPaths { claim(path) }
            for item in record.cleanupItems { claim(item.path) }
        }
        for issue in appTransfers.issues {
            for path in issue.knownPaths { claim(path) }
        }
        for backup in updateBackups {
            claim(backup.backupURL.path)
            claim(backup.targetBundleURL.path)
        }
        for attention in updateAttentions {
            claim(attention.externalPath)
        }
        for transfer in inspection.transfers {
            claim(transfer.originalPath)
            claim(transfer.activePath)
            claim(transfer.destinationPath)
            claim(transfer.backupPath)
            claim(transfer.stagingPath)
            claim(transfer.preparationPath)
        }
        for cleanup in inspection.cleanups {
            claim(cleanup.localPath)
            claim(cleanup.restoreStagingPath)
        }
        for material in inspection.preservedMaterials {
            claim(material.originalPath)
            for path in material.paths { claim(path) }
        }
        for material in signatureMaterials {
            claim(material.url.path)
        }
        return claimed
    }

    /// Scans top-level local and online external directories (never recursing or following
    /// symlinks, and never deleting anything) for unowned historical `.appports-*` backup or
    /// staging leftovers that are no longer tracked by any active transfer/recovery ledger.
    /// Active runtime markers (`.appports-tmp-*` Tauri updater dirs, `.appports-exclusion-*`
    /// journals/stages, `.appports-recovery-archive`, portal/mount/alias plists, `.appports-brew`)
    /// are strictly ignored.
    nonisolated static func discoverOrphanRetainedArtifacts(
        localDirectories: [URL] = [URL(fileURLWithPath: "/Applications")],
        externalDirectories: [URL] = [],
        claimedPaths: Set<String> = []
    ) -> [OrphanRetainedArtifact] {
        let fm = FileManager.default
        let normalizedClaimed = Set(claimedPaths.map { DiskEjectionController.standardizedPath($0) })
        var seenDirs: Set<String> = []
        var seenArtifacts: Set<String> = []
        var discovered: [OrphanRetainedArtifact] = []

        func isClaimed(_ normalizedPath: String) -> Bool {
            if normalizedClaimed.contains(normalizedPath) { return true }
            let prefix = normalizedPath + "/"
            return normalizedClaimed.contains(where: { $0.hasPrefix(prefix) })
        }

        func bundleDisplayName(at bundleURL: URL) -> String? {
            let infoURL = bundleURL.appendingPathComponent("Contents/Info.plist")
            guard let dict = NSDictionary(contentsOf: infoURL) else { return nil }
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let value = (dict[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty {
                    return Self.stripAppSuffix(value)
                }
            }
            return nil
        }

        func scan(directory: URL, isExternal: Bool) {
            let normalizedDir = DiskEjectionController.standardizedPath(directory.path)
            guard !normalizedDir.isEmpty, seenDirs.insert(normalizedDir).inserted else { return }
            var dirStat = stat()
            guard lstat(normalizedDir, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else { return }
            guard let entries = try? fm.contentsOfDirectory(atPath: normalizedDir) else { return }

            for name in entries {
                guard Self.matchesOrphanArtifactName(name) else { continue }

                let candidateURL = URL(fileURLWithPath: normalizedDir, isDirectory: true)
                    .appendingPathComponent(name)
                let normalizedCandidate = DiskEjectionController.standardizedPath(candidateURL.path)
                guard !normalizedCandidate.isEmpty,
                      !isClaimed(normalizedCandidate),
                      seenArtifacts.insert(normalizedCandidate).inserted else { continue }

                var info = stat()
                guard lstat(normalizedCandidate, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                    continue
                }

                let displayTitle: String
                if name.lowercased().hasSuffix(".app") {
                    displayTitle = bundleDisplayName(at: candidateURL) ?? Self.stripAppSuffix(name)
                } else if let children = try? fm.contentsOfDirectory(atPath: normalizedCandidate) {
                    var ignorable: Set<String> = [".DS_Store", "._.DS_Store"]
                    if name.hasPrefix(".appports-force-restore-") {
                        ignorable.insert("recovery.plist")
                    }
                    let meaningful = children.filter { !ignorable.contains($0) }
                    guard !meaningful.isEmpty else { continue }
                    if meaningful.count == 1,
                       meaningful[0].lowercased().hasSuffix(".app") {
                        let childURL = candidateURL.appendingPathComponent(meaningful[0])
                        displayTitle = bundleDisplayName(at: childURL) ?? Self.stripAppSuffix(meaningful[0])
                    } else {
                        displayTitle = name
                    }
                } else {
                    displayTitle = name
                }

                discovered.append(OrphanRetainedArtifact(
                    url: candidateURL,
                    displayTitle: displayTitle,
                    isExternal: isExternal
                ))
            }
        }

        for dir in localDirectories {
            scan(directory: dir, isExternal: false)
        }
        for dir in externalDirectories {
            scan(directory: dir, isExternal: true)
        }

        return discovered.sorted { lhs, rhs in
            let order = lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.url.path < rhs.url.path
        }
    }

    /// Safely moves a single unowned historical `.appports-*` backup/staging directory to macOS Trash
    /// (reversible; never performs irreversible recursive deletion). Verifies:
    /// 1. Parent directory is in `allowedParentDirectories`
    /// 2. Leaf name strictly matches `matchesOrphanArtifactName`
    /// 3. Live `lstat` confirms a real directory (never follows symlinks); returns `false` if already gone
    /// 4. Path is not claimed by any active ledger in `claimedPaths`
    /// 5. No running application bundle lives inside `targetURL`
    @discardableResult
    nonisolated static func trashOrphanRetainedArtifact(
        at targetURL: URL,
        allowedParentDirectories: [URL],
        claimedPaths: Set<String>,
        runningBundlePaths: [String] = [],
        trashHandler: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> Bool {
        let standardized = targetURL.standardizedFileURL
        let normalizedPath = DiskEjectionController.standardizedPath(standardized.path)
        let parentPath = DiskEjectionController.standardizedPath(standardized.deletingLastPathComponent().path)
        let name = standardized.lastPathComponent

        let allowedParents = Set(allowedParentDirectories.map { DiskEjectionController.standardizedPath($0.path) })
        guard !normalizedPath.isEmpty,
              allowedParents.contains(parentPath),
              Self.matchesOrphanArtifactName(name) else {
            throw OrphanArtifactTrashError.invalidLocation
        }

        var info = stat()
        if lstat(normalizedPath, &info) != 0 {
            if errno == ENOENT { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            throw OrphanArtifactTrashError.invalidLocation
        }

        let normalizedClaimed = Set(claimedPaths.map { DiskEjectionController.standardizedPath($0) })
        let prefix = normalizedPath + "/"
        if normalizedClaimed.contains(normalizedPath)
            || normalizedClaimed.contains(where: { $0.hasPrefix(prefix) }) {
            throw OrphanArtifactTrashError.stillClaimed
        }

        for bundlePath in runningBundlePaths {
            let normalizedBundle = DiskEjectionController.standardizedPath(bundlePath)
            if normalizedBundle == normalizedPath || normalizedBundle.hasPrefix(prefix) {
                throw OrphanArtifactTrashError.runningApplicationInside
            }
        }

        try trashHandler(URL(fileURLWithPath: normalizedPath, isDirectory: true))
        return true
    }
}
