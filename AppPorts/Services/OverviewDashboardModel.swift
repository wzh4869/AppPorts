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
    struct DetailItem: Identifiable, Equatable {
        let id: String
        let title: String
        let subtitle: String
        let status: String
    }

    enum CategoryKind: String, Identifiable {
        case apps
        case apfsVolumes
        case sparseImages
        case symlinks
        case retainedBackups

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
            items: [DetailItem]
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

    enum AttentionKind: String, Identifiable, Equatable, Sendable {
        case pendingLedger
        case sparsePassphraseRequired
        case sparseRepairNeeded
        case dirtySparseImage
        case sparseCapacityNearLimit
        case unmountedVolumes
        case orphanedVolumes
        case leftoverVolumes
        case agentDisabled
        case signatureIssue

        var id: String { rawValue }
    }

    enum AttentionAction: Equatable {
        case openPendingRecoverySheet
        case unlockSparseImage(ContainerMountRecord)
        case repairSparseImage(ContainerMountRecord)
        case expandSparseImage(SparseImageActionItem)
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

        var id: AttentionKind { kind }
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
    @Published var errorMessage: String?
    @Published var statusNotice: String?

    private static let benchmarkDefaultsKey = "externalDriveSpeedBenchmarks"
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
    private let appPresenceProvider: (@Sendable ([AppItem], [AppItem]) -> InstalledAppPresenceSnapshot)?
    private let apfsVolumeUsageProvider: @Sendable (URL, Set<String>) async -> Int64?
    private let directorySizeProvider: @Sendable ([String]) async -> Int64
    private let openFileProbeRunner: any ShellCommandRunning
    private let hasStoredPassphrase: @Sendable (String) -> Bool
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
    private var cachedSymlinkBytesByTarget: [String: Int64] = [:]
    private var cachedSnapshotsByTarget: [String: ComputedSnapshot] = [:]
    private var cachedBreakdownsByTarget: [String: StorageBreakdown] = [:]
    private var cachedAttentionItemsByTarget: [String: [AttentionItem]] = [:]
    private var lastAppliedTargetKey: String?
    private var benchmarkTask: Task<Void, Never>?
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
        iconCache: OverviewAppIconCache = .shared,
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
        liveAPFSVolumeDiscoverer: @escaping @Sendable (URL) -> [LiveMountedAPFSVolume] = OverviewDashboardModel.discoverLiveAppPortsAPFSVolumes(for:),
        appPresenceProvider: (@Sendable ([AppItem], [AppItem]) -> InstalledAppPresenceSnapshot)? = nil,
        apfsVolumeUsageProvider: (@Sendable (URL, Set<String>) async -> Int64?)? = nil,
        directorySizeProvider: (@Sendable ([String]) async -> Int64)? = nil,
        openFileProbeRunner: any ShellCommandRunning = ProcessCommandRunner(),
        hasStoredPassphrase: @escaping @Sendable (String) -> Bool = { uuid in
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
                return true
            }
            return (try? SparseBundleEncryptionService.shared.passphrase(forVolumeUUID: uuid, interactive: false))?.isEmpty == false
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
        self.iconCache = iconCache
        self.isMountPoint = isMountPoint
        self.agentReadyProvider = agentReadyProvider
        self.remountActiveProvider = remountActiveProvider
        self.kernelMountTableProvider = kernelMountTableProvider
        self.liveAPFSVolumeDiscoverer = liveAPFSVolumeDiscoverer
        self.appPresenceProvider = appPresenceProvider ?? (
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
                ? { localApps, externalApps in
                    InstalledAppPresenceSnapshot.capture(localApps: localApps, externalApps: externalApps)
                }
                : nil
        )
        let runnerForAPFS = openFileProbeRunner
        self.apfsVolumeUsageProvider = apfsVolumeUsageProvider ?? { externalURL, uuids in
            await OverviewDashboardModel.measureAPFSVolumesCapacityInUse(
                externalDriveURL: externalURL,
                volumeUUIDs: uuids,
                runner: runnerForAPFS
            )
        }
        self.directorySizeProvider = directorySizeProvider ?? { paths in
            await OverviewDashboardModel.measureDirectoryPathsBytes(paths)
        }
        self.openFileProbeRunner = openFileProbeRunner
        self.hasStoredPassphrase = hasStoredPassphrase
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
        reconnectNotice: ReconnectNotice? = nil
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
        benchmarkTask?.cancel()
        benchmarkTask = nil
        cancelActiveAppsProbe()
        isRefreshing = false
        isBenchmarking = false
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
        let presenceProvider = self.appPresenceProvider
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
            suppressVolumeAccess: suppressVolumeAccess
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
                    appPresenceProvider: presenceProvider
                )
            }.value
            guard !Task.isCancelled else { return }
            self.apply(computed, inputs: inputs, targetKey: targetKey)
        }
    }

    func runSpeedBenchmark(at externalDriveURL: URL?, sampleBytes: Int64? = nil) {
        guard !isBenchmarking, let externalDriveURL else { return }
        isBenchmarking = true
        errorMessage = nil
        statusNotice = nil
        let cacheKey = benchmarkCacheKey(for: externalDriveURL)
        let pathKey = externalDriveURL.standardizedFileURL.path
        let benchmark = self.benchmark

        benchmarkTask?.cancel()
        benchmarkTask = Task {
            defer { self.isBenchmarking = false }
            do {
                let result = try await benchmark.measure(in: externalDriveURL, sampleBytes: sampleBytes)
                guard !Task.isCancelled else { return }
                if let cacheKey {
                    self.benchmarkResultsByTarget[cacheKey] = result
                }
                self.benchmarkResultsByTarget[pathKey] = result
                Self.saveBenchmarks(self.benchmarkResultsByTarget, to: self.defaults)
                self.statusNotice = "测速完成，临时测试文件已清理".localized
            } catch is CancellationError {
                return
            } catch {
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
                let joined = directories.prefix(3).joined(separator: "、")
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
        liveAPFSVolumeDiscoverer: @escaping @Sendable (URL) -> [LiveMountedAPFSVolume] = OverviewDashboardModel.discoverLiveAppPortsAPFSVolumes(for:),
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
        runningSnapshot: () -> [TerminableProcess] = OverviewDashboardModel.snapshotTerminableProcesses,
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
        let interventionUUIDs = Set(computed.inspection.remountInterventions.keys.map { $0.uppercased() })
        let excludedReconnectIDs = Set(
            computed.inspection.mounts
                .filter {
                    $0.imageHealth == .maintenance
                        || (!isMountPoint($0.mountPointURL) && interventionUUIDs.contains($0.volumeUUID.uppercased()))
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
            drive: computed.drive,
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
            return paths
        }()

        let cachedAPFS = apfsTargetUUIDs.isEmpty ? 0 : (targetKey.flatMap { cachedAPFSBytesByTarget[$0] } ?? 0)
        let cachedSymlink = symlinkPathsOnDrive.isEmpty ? 0 : (targetKey.flatMap { cachedSymlinkBytesByTarget[$0] } ?? 0)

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
        applyCategoryDataSizes(apfsBytes: cachedAPFS, symlinkBytes: cachedSymlink)

        guard drive.isOnline,
              !inputs.suppressVolumeAccess,
              let externalDriveURL = inputs.externalDriveURL,
              !apfsTargetUUIDs.isEmpty || !symlinkPathsOnDrive.isEmpty else {
            return
        }

        let generation = storageBreakdownGeneration
        let apfsReader = self.apfsVolumeUsageProvider
        let dirReader = self.directorySizeProvider

        storageBreakdownTask = Task { [weak self] in
            let measuredAPFS: Int64?
            if !apfsTargetUUIDs.isEmpty {
                measuredAPFS = await apfsReader(externalDriveURL, apfsTargetUUIDs)
            } else {
                measuredAPFS = 0
            }
            guard !Task.isCancelled else { return }

            let measuredSymlink: Int64
            if !symlinkPathsOnDrive.isEmpty {
                measuredSymlink = await dirReader(symlinkPathsOnDrive)
            } else {
                measuredSymlink = 0
            }
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self, self.storageBreakdownGeneration == generation else { return }
                let finalAPFS = measuredAPFS ?? cachedAPFS
                if let targetKey {
                    if let measuredAPFS {
                        self.cachedAPFSBytesByTarget[targetKey] = measuredAPFS
                    }
                    self.cachedSymlinkBytesByTarget[targetKey] = measuredSymlink
                }
                self.storageBreakdown = Self.makeStorageBreakdown(
                    space: space,
                    appMigrationBytes: appBytes,
                    apfsVolumeDataBytes: finalAPFS,
                    sparseImageDataBytes: sparseBytes,
                    symlinkDataBytes: measuredSymlink,
                    appCount: appCount
                )
                if let targetKey, let breakdown = self.storageBreakdown {
                    self.cachedBreakdownsByTarget[targetKey] = breakdown
                }
                self.applyCategoryDataSizes(apfsBytes: finalAPFS, symlinkBytes: measuredSymlink)
            }
        }
    }

    private func applyCategoryDataSizes(apfsBytes: Int64, symlinkBytes: Int64) {
        guard apfsBytes > 0 || symlinkBytes > 0 else { return }
        categories = categories.map { category in
            switch category.kind {
            case .apfsVolumes where apfsBytes > 0:
                return CategorySummary(
                    kind: category.kind,
                    title: category.title,
                    badge: category.badge,
                    detail: category.detail,
                    count: category.count,
                    countText: category.countText,
                    sizeText: LocalizedByteCountFormatter.string(fromByteCount: apfsBytes),
                    compactTarget: category.compactTarget,
                    sparseImages: category.sparseImages,
                    revealURL: category.revealURL,
                    items: category.items
                )
            case .symlinks where symlinkBytes > 0:
                return CategorySummary(
                    kind: category.kind,
                    title: category.title,
                    badge: category.badge,
                    detail: category.detail,
                    count: category.count,
                    countText: category.countText,
                    sizeText: LocalizedByteCountFormatter.string(fromByteCount: symlinkBytes),
                    compactTarget: category.compactTarget,
                    sparseImages: category.sparseImages,
                    revealURL: category.revealURL,
                    items: category.items
                )
            default:
                return category
            }
        }
    }

    nonisolated static func measureAPFSVolumesCapacityInUse(
        externalDriveURL: URL,
        volumeUUIDs: Set<String>,
        runner: any ShellCommandRunning = ProcessCommandRunner()
    ) async -> Int64? {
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
        var total: Int64 = 0
        for uuid in volumeUUIDs {
            if let used = map[uuid.uppercased()] {
                total += max(0, used)
            }
        }
        return total
    }

    nonisolated static func apfsContainerIdentifier(for devicePath: String) -> String? {
        guard let prefix = apfsContainerDevicePrefix(for: devicePath) else { return nil }
        // "/dev/disk5s" -> "disk5"
        let trimmed = prefix.dropFirst("/dev/".count).dropLast()
        return trimmed.isEmpty ? nil : String(trimmed)
    }

    nonisolated static func measureDirectoryPathsBytes(_ paths: [String]) async -> Int64 {
        guard !paths.isEmpty else { return 0 }
        return await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
            var total: Int64 = 0
            for rawPath in paths {
                if Task.isCancelled { return 0 }
                let url = URL(fileURLWithPath: rawPath)
                guard fm.fileExists(atPath: url.path) else { continue }
                if let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                   vals.isDirectory != true {
                    total += Int64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
                    continue
                }
                guard let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: Array(keys),
                    options: [],
                    errorHandler: { _, _ in true }
                ) else { continue }
                while let next = enumerator.nextObject() as? URL {
                    if Task.isCancelled { return 0 }
                    guard let values = try? next.resourceValues(forKeys: keys),
                          values.isRegularFile == true else { continue }
                    let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
                    total += Int64(max(0, bytes))
                }
            }
            return total
        }.value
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
        let excludedIDs = Set(
            ((try? store.recordsForInspection().mounts) ?? [])
                .filter { $0.imageHealth == .maintenance }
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
        ReconnectProgress(
            mountedCount: mountedCount,
            totalCount: volumes.count,
            volumes: volumes,
            currentMountingName: volumes.first { !$0.isMounted }.map { stripAppSuffix($0.appName) }
        )
    }

    private func finishReconnectWindow(
        totalCount: Int,
        mountedCount: Int,
        isPartial: Bool,
        showNotice: Bool = true
    ) {
        reconnectGraceTask = nil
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
                    text: String(format: "已全部接回（共 %d 项）".localized, totalCount),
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
                suppressVolumeAccess: inputs.suppressVolumeAccess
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
        drive: DriveSnapshot?,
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

        let passphraseAdviceMessage = SparseBundleRecoveryAdvisor.advice(
            for: BackingVolumeError.passphraseRequired(volumeUUID: "")
        )?.message
        let dirtyBlockedAdviceMessage = SparseBundleRecoveryAdvisor.advice(
            for: BackingVolumeError.dirtyImageBlocked(volumeUUID: "", summary: "")
        )?.message

        // Identify unmounted sparsebundles that specifically require an interactive unlock
        // or confirmed filesystem repair so Overview surfaces direct actions without double-reporting.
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
        let remainingInterventionCount = inspection.remountInterventions.keys.filter {
            !dedicatedInterventionUUIDs.contains($0.uppercased())
        }.count
        let attentionCount = unremoved.filter(\.needsAttention).count
            + inspection.cleanups.count
            + inspection.preservedMaterials.count
            + remainingInterventionCount
        if inspection.validationError != nil || attentionCount > 0 {
            let title = inspection.validationError != nil
                ? "迁移记录存在待核对冲突".localized
                : String(format: "有 %d 项数据迁移待收尾或清理旧副本".localized, attentionCount)
            items.append(AttentionItem(
                kind: .pendingLedger,
                iconName: "exclamationmark.triangle",
                title: title,
                detail: "旧副本尚未清理完成，或上次迁移中断未收尾；点击可重新尝试清理释放空间或保留副本".localized,
                actionTitle: "查看待处理项".localized,
                action: .openPendingRecoverySheet,
                isActionEnabled: true,
                isProminent: true
            ))
        }

        // 1b. Encrypted sparsebundles whose passphrase is not in this Mac's Keychain.
        if let firstLocked = passphraseBlockedMounts.first {
            let preview = passphraseBlockedMounts.prefix(3)
                .map { Self.stripAppSuffix($0.appName) }
                .joined(separator: "、")
            items.append(AttentionItem(
                kind: .sparsePassphraseRequired,
                iconName: "lock.shield",
                title: String(format: "%d 个加密稀疏映像需要输入密码解锁".localized, passphraseBlockedMounts.count),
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
                title: String(format: "%d 个稀疏磁盘映像完整性检查未通过".localized, repairNeededMounts.count),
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
                title: String(format: "%d 个稀疏磁盘映像上次未正常断开".localized, imageCount),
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
                    : String(format: "%d 个稀疏磁盘映像即将达到容量上限".localized, nearLimitImages.count),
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

        // 3. Volumes that stayed unmounted while the drive is connected.
        if canTouchVolume && reconnectProgress == nil {
            let unmounted = inspection.mounts.filter { record in
                !dirtyIDs.contains(record.id)
                    && !passphraseBlockedIDs.contains(record.id)
                    && !repairNeededIDs.contains(record.id)
                    && !(record.effectiveBackingEngine == .sparseBundle && record.imageHealth == .dirty)
                    && record.imageHealth != .maintenance
                    && !isMountPoint(record.mountPointURL)
            }
            if !unmounted.isEmpty {
                let preview = unmounted.prefix(3).map { Self.stripAppSuffix($0.appName) }.joined(separator: "、")
                items.append(AttentionItem(
                    kind: .unmountedVolumes,
                    iconName: "externaldrive.connected.to.line.below",
                    title: String(format: "外置盘已连接，但有 %d 个数据卷未挂载".localized, unmounted.count),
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
                .map { Self.stripAppSuffix($0.appName) }
                .joined(separator: "、")
            let title = String(format: "有 %d 个数据卷滞留在 /Volumes 未接回".localized, misplacedOrphanVolumes.count)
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
                        Self.stripAppSuffix(first.appName),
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
            let preview = leftoverVolumes.prefix(3).map(\.displayAppName).joined(separator: "、")
            let totalSize = leftoverVolumes.compactMap(\.sizeBytes).reduce(Int64(0), +)
            let title = leftoverVolumes.count == 1
                ? "发现 1 个遗留数据卷（应用已卸载）".localized
                : String(format: "发现 %d 个已卸载应用的遗留数据卷".localized, leftoverVolumes.count)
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

        // 5. Signature facts already known from the caller's scan; never rescan here.
        let affected = externalApps.filter(\.needsSignatureAttention)
        if !affected.isEmpty {
            let isSingle = affected.count == 1
            items.append(AttentionItem(
                kind: .signatureIssue,
                iconName: "checkmark.seal",
                title: String(format: "%d 个外置应用需要检查签名".localized, affected.count),
                detail: isSingle
                    ? String(format: "%@ · 检测到签名状态异常".localized, affected[0].name)
                    : affected.prefix(3).map(\.name).joined(separator: "、"),
                actionTitle: isSingle ? "修复签名".localized : "前往处理".localized,
                action: isSingle ? .repairSingleApp(affected[0]) : .openApps,
                isActionEnabled: true,
                isProminent: false
            ))
        }

        return items
    }

    private static func stripAppSuffix(_ raw: String) -> String {
        raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
    }

    // MARK: - Pure Snapshot Builder (off MainActor)

    private struct ComputedSnapshot {
        let drive: DriveSnapshot?
        let categories: [CategorySummary]
        let totalAppsCount: Int
        let totalDataItemsCount: Int
        let inspection: ContainerMountStore.Inspection
        let activeLegacyImage: AppLibraryImageService.Record?
        let detectedNetworkShare: Bool
        let liveExtraAPFSVolumes: [LiveMountedAPFSVolume]
        let misplacedOrphanVolumes: [LiveMountedAPFSVolume]
        let leftoverVolumes: [LeftoverDataVolumeItem]
        let selectedDriveVolumeUUID: String?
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
        liveAPFSVolumeDiscoverer: @Sendable (URL) -> [LiveMountedAPFSVolume] = OverviewDashboardModel.discoverLiveAppPortsAPFSVolumes(for:),
        appPresenceProvider: (@Sendable ([AppItem], [AppItem]) -> InstalledAppPresenceSnapshot)? = nil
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
        let inspection: ContainerMountStore.Inspection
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
            let scopedTransfers = fullInspection.transfers.filter { transfer in
                if let rec = transfer.recoveryMountRecord {
                    return matchesSelected(rec.imagePath ?? rec.externalRootPath, rec.backingVolumeUUID)
                }
                return matchesSelected(transfer.destinationPath, nil)
            }
            let scopedInterventions = fullInspection.remountInterventions.filter { key, _ in
                scopedMountUUIDs.contains(key.uppercased())
            }
            let scopedPreserved = fullInspection.preservedMaterials.filter { material in
                if let rec = material.recoveryRecord {
                    return matchesSelected(rec.destinationPath, nil)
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
                    if let rec = transfer.recoveryMountRecord {
                        return ExternalDriveRegistry.belongsToDrive(
                            recordPath: rec.imagePath ?? rec.externalRootPath,
                            recordVolumeUUID: rec.backingVolumeUUID,
                            targetURL: other.url,
                            targetVolumeRoot: otherRoot,
                            targetVolumeUUID: other.volumeUUID
                        )
                    }
                    return ExternalDriveRegistry.belongsToDrive(
                        recordPath: transfer.destinationPath,
                        recordVolumeUUID: nil,
                        targetURL: other.url,
                        targetVolumeRoot: otherRoot,
                        targetVolumeUUID: other.volumeUUID
                    )
                }
                let hasDirtyOrIntervention = otherMounts.contains { rec in
                    let mounted = isMountPoint(rec.mountPointURL)
                    if !mounted && rec.imageHealth == .dirty { return true }
                    if fullInspection.remountInterventions[rec.volumeUUID.uppercased()] != nil { return true }
                    if otherOnline && !mounted && rec.imageHealth != .maintenance { return true }
                    return false
                }
                if hasDirtyOrIntervention || !otherTransfers.isEmpty {
                    attentionDriveIDs.insert(other.id)
                }
            }
            otherDriveAttentionIDs = attentionDriveIDs
        } else {
            inspection = fullInspection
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

        var categories: [CategorySummary] = []

        // 1. External Apps (only if > 0)
        if !externalApps.isEmpty {
            let totalBytes = externalApps.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
            let sizeText = totalBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: totalBytes) : nil
            let detail = activeLegacyImage != nil
                ? String(format: "存放于原有应用库映像 %@".localized, legacyRoot ?? "")
                : "已从本机迁往外置存储，桌面启动无感".localized
            let items = externalApps.prefix(12).map { app in
                DetailItem(
                    id: app.id,
                    title: app.name,
                    subtitle: app.path.path,
                    status: app.status == "已链接" ? "已链接".localized : "外置".localized
                )
            }
            categories.append(CategorySummary(
                kind: .apps,
                title: "外置应用".localized,
                badge: nil,
                detail: detail,
                count: externalApps.count,
                countText: String(format: "%d 个".localized, externalApps.count),
                sizeText: sizeText,
                compactTarget: nil,
                revealURL: externalDriveURL,
                items: items
            ))
        }

        // 2. Physical APFS Data Volumes (ledger records + live mounted AppPorts-* APFS volumes on same container)
        let totalPhysicalCount = physicalMounts.count + liveExtraAPFSVolumes.count
        if totalPhysicalCount > 0 {
            let ledgerOnlineCount = physicalMounts.filter { isMountPoint($0.mountPointURL) }.count
            let onlineCount = ledgerOnlineCount + liveExtraAPFSVolumes.count
            let cleanName: (String) -> String = { raw in
                raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
            }
            let combinedNames = physicalMounts.map { cleanName($0.appName) } + liveExtraAPFSVolumes.map { cleanName($0.appName) }
            let appNames = Array(NSOrderedSet(array: combinedNames).compactMap { $0 as? String })
            let previewNames = appNames.prefix(4).joined(separator: "、")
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
                return DetailItem(
                    id: rec.id,
                    title: "\(cleanName(rec.appName)) · \(rec.mountPointURL.lastPathComponent)",
                    subtitle: rec.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: mounted ? "在线".localized : "离线".localized
                )
            }
            let liveItems = liveExtraAPFSVolumes.map { live in
                DetailItem(
                    id: "live-\(live.volumeUUID.uppercased())",
                    title: "\(cleanName(live.appName)) · \(live.directoryName)",
                    subtitle: live.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: "在线".localized
                )
            }
            categories.append(CategorySummary(
                kind: .apfsVolumes,
                title: "直连数据卷".localized,
                badge: "物理 APFS".localized,
                detail: detail,
                count: totalPhysicalCount,
                countText: String(format: "%d 项".localized, totalPhysicalCount),
                sizeText: nil,
                compactTarget: nil,
                revealURL: nil,
                items: ledgerItems + liveItems
            ))
        }

        // 3. Sparse Disk Image OR Legacy App Library Image (only if active legacy image or sparse mounts > 0)
        if let legacy = activeLegacyImage {
            let resolvedLegacy = (try? AppLibraryImageRecovery.resolveLocalImage(legacy)) ?? legacy
            let imageURL = URL(fileURLWithPath: resolvedLegacy.imagePath)
            let bandsBytes = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL)
            let virtualCapacityBytes = SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: imageURL)
            let capacityStatus = virtualCapacityBytes.map {
                SparseBundleCommandSet.VirtualCapacityStatus(virtualCapacityBytes: $0, usedBytes: bandsBytes)
            }
            let sizeText = bandsBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: bandsBytes) : nil
            let imageName = imageURL.lastPathComponent
            let detail = legacyChildMounts.isEmpty
                ? String(format: "%@ · 复用原有应用库映像".localized, imageName)
                : String(format: "%@ · 含 %d 个数据卷，共用原映像不嵌套".localized, imageName, legacyChildMounts.count)
            let items = legacyChildMounts.map { rec in
                DetailItem(
                    id: rec.id,
                    title: "\(rec.appName) · \(rec.mountPointURL.lastPathComponent)",
                    subtitle: rec.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: isMountPoint(rec.mountPointURL) ? "在线".localized : "离线".localized
                )
            }
            let hostCapacity = SparseBundleCommandSet.hostStorageCapacity(for: imageURL)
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
                    : String(format: "%d 项".localized, legacyChildMounts.count),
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
                let effectivePath = SparseBundleBackend.resolveLocalImageURL(
                    imagePath: rec.imagePath,
                    backingVolumeUUID: rec.backingVolumeUUID,
                    imageRelativePath: rec.imageRelativePath
                )?.path ?? rec.imagePath
                guard let effectivePath, !effectivePath.isEmpty else { continue }
                membersByPath[effectivePath, default: []].append(rec)
            }
            let groupedPaths = membersByPath.keys.sorted()
            let sparseImageEntries: [SparseImageActionItem] = groupedPaths.compactMap { path in
                guard let members = membersByPath[path], !members.isEmpty else { return nil }
                let imageURL = URL(fileURLWithPath: path)
                let bandsBytes = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL)
                let virtualCapacityBytes = SparseBundleCommandSet.readVirtualCapacityBytes(bundleURL: imageURL)
                let poolID = members.first?.poolID
                let hostCapacity = SparseBundleCommandSet.hostStorageCapacity(for: imageURL)
                let liveMountedUsed: Int64? = members.first(where: { isMountPoint($0.mountPointURL) }).flatMap { mountedMember in
                    guard let values = try? mountedMember.mountPointURL.resourceValues(
                        forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
                    ),
                          let total = values.volumeTotalCapacity,
                          let avail = values.volumeAvailableCapacity,
                          total > 0 else { return nil }
                    return Int64(max(0, total - avail))
                }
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
                imageLabel = String(format: "%d 个稀疏映像".localized, sparseImageEntries.count)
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
                    title: "\(rec.appName) · \(rec.mountPointURL.lastPathComponent)",
                    subtitle: rec.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: status
                )
            }
            categories.append(CategorySummary(
                kind: .sparseImages,
                title: "稀疏磁盘映像".localized,
                badge: hasDirty ? "待检查".localized : (hasNearLimit ? "接近上限".localized : nil),
                detail: detail,
                count: sparseMounts.count,
                countText: String(format: "%d 项".localized, sparseMounts.count),
                sizeText: totalBandsBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: totalBandsBytes) : nil,
                compactTarget: primaryImage?.compactTarget,
                sparseImages: sparseImageEntries,
                revealURL: primaryImage?.revealURL,
                items: items
            ))
        }

        // 4. Managed Symlinks (only if > 0)
        if !managedLinks.isEmpty {
            let previewNames = managedLinks.prefix(4).map { URL(fileURLWithPath: $0.originalPath).lastPathComponent }.joined(separator: "、")
            let detail = previewNames.isEmpty
                ? "非沙盒目录符号链接映射".localized
                : String(format: "%@ 等非沙盒目录映射".localized, previewNames)
            let items = managedLinks.map { link in
                DetailItem(
                    id: link.id,
                    title: URL(fileURLWithPath: link.originalPath).lastPathComponent,
                    subtitle: link.destinationPath,
                    status: "符号链接".localized
                )
            }
            categories.append(CategorySummary(
                kind: .symlinks,
                title: "快捷链接".localized,
                badge: "符号链接".localized,
                detail: detail,
                count: managedLinks.count,
                countText: String(format: "%d 项".localized, managedLinks.count),
                sizeText: nil,
                compactTarget: nil,
                revealURL: externalDriveURL,
                items: items
            ))
        }

        // 5. Retained local copies the user explicitly decided to keep.
        let keptTransfers = inspection.transfers.filter {
            $0.retainedCopyRemovedAt == nil && $0.cleanupDisposition == .keep
        }
        if !keptTransfers.isEmpty {
            let items = keptTransfers.map { transfer in
                DetailItem(
                    id: transfer.id.uuidString,
                    title: transfer.appName,
                    subtitle: (transfer.backupPath ?? transfer.originalPath)
                        .replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: "已保留旧副本".localized
                )
            }
            categories.append(CategorySummary(
                kind: .retainedBackups,
                title: "本地旧副本".localized,
                badge: "已保留".localized,
                detail: "确认外置数据正常后，可重新尝试清理或打开查看以释放本机空间".localized,
                count: keptTransfers.count,
                countText: String(format: "%d 项".localized, keptTransfers.count),
                sizeText: nil,
                compactTarget: nil,
                revealURL: nil,
                items: items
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

        let totalDataItems = inspection.mounts.count + liveExtraAPFSVolumes.count + managedLinks.count
        return ComputedSnapshot(
            drive: driveSnapshot,
            categories: categories,
            totalAppsCount: externalApps.count,
            totalDataItemsCount: totalDataItems,
            inspection: inspection,
            activeLegacyImage: activeLegacyImage,
            detectedNetworkShare: detectedNetworkShare,
            liveExtraAPFSVolumes: liveExtraAPFSVolumes,
            misplacedOrphanVolumes: misplacedOrphanVolumes,
            leftoverVolumes: leftoverVolumes,
            selectedDriveVolumeUUID: selectedDriveVolumeUUID,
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
}
