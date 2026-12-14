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

    struct CategorySummary: Identifiable {
        let kind: CategoryKind
        let title: String
        let badge: String?
        let detail: String
        let count: Int
        let countText: String
        let sizeText: String?
        let compactTarget: ManualSparseCompactService.Target?
        let revealURL: URL?
        let items: [DetailItem]

        var id: CategoryKind { kind }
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
        case dirtySparseImage
        case unmountedVolumes
        case orphanedVolumes
        case agentDisabled
        case signatureIssue

        var id: String { rawValue }
    }

    enum AttentionAction: Equatable {
        case openPendingRecoverySheet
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

        var id: pid_t { pid }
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
    @Published private(set) var reconnectProgress: ReconnectProgress? = nil
    @Published private(set) var reconnectNotice: ReconnectNotice? = nil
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
    private let liveAPFSVolumeDiscoverer: @Sendable (URL) -> [LiveMountedAPFSVolume]
    private let openFileProbeRunner: any ShellCommandRunning
    private let reconnectGraceDuration: TimeInterval
    private let reconnectPollInterval: TimeInterval

    private var refreshTask: Task<Void, Never>?
    private var benchmarkTask: Task<Void, Never>?
    private var activeAppsProbeTask: Task<Void, Never>?
    private var activeAppsProbeGeneration: UInt64 = 0
    private var reconnectGraceTask: Task<Void, Never>?
    private var reconnectNoticeTask: Task<Void, Never>?
    private var reconnectTargetKey: String?
    private var lastKnownOnlineByTarget: [String: Bool] = [:]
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
        liveAPFSVolumeDiscoverer: @escaping @Sendable (URL) -> [LiveMountedAPFSVolume] = OverviewDashboardModel.discoverLiveAppPortsAPFSVolumes(for:),
        openFileProbeRunner: any ShellCommandRunning = ProcessCommandRunner(),
        reconnectGraceDuration: TimeInterval = 15,
        reconnectPollInterval: TimeInterval = 0.8
    ) {
        self.store = store
        self.benchmark = benchmark
        self.defaults = defaults
        self.iconCache = iconCache
        self.isMountPoint = isMountPoint
        self.agentReadyProvider = agentReadyProvider
        self.liveAPFSVolumeDiscoverer = liveAPFSVolumeDiscoverer
        self.openFileProbeRunner = openFileProbeRunner
        self.reconnectGraceDuration = reconnectGraceDuration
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

    /// Cancels any in-flight volume probe or speed test immediately so Finder ejection
    /// is never blocked by AppPorts holding a descriptor on the external volume.
    func yieldForEjection() {
        refreshTask?.cancel()
        refreshTask = nil
        benchmarkTask?.cancel()
        benchmarkTask = nil
        cancelActiveAppsProbe()
        isRefreshing = false
        isBenchmarking = false
        cancelReconnectWindow()
    }

    private func cancelActiveAppsProbe() {
        activeAppsProbeTask?.cancel()
        activeAppsProbeTask = nil
        activeAppsProbeGeneration &+= 1
    }

    func refresh(
        externalDriveURL: URL?,
        externalApps: [AppItem],
        legacyImageRecord: AppLibraryImageService.Record?,
        suppressVolumeAccess: Bool = false
    ) {
        refreshTask?.cancel()
        isRefreshing = true
        let store = self.store
        let appsSnapshot = externalApps
        let imageRecord = legacyImageRecord
        let previousDrive = self.drive
        let discoverer = self.liveAPFSVolumeDiscoverer
        let targetKey = externalDriveURL.map { $0.standardizedFileURL.path }
        let knownNetworkFlag = targetKey.flatMap { Self.loadNetworkFlags(from: defaults)[$0] } ?? false
        let inputs = RefreshInputs(
            externalDriveURL: externalDriveURL,
            externalApps: appsSnapshot,
            legacyImageRecord: imageRecord,
            suppressVolumeAccess: suppressVolumeAccess
        )
        lastRefreshInputs = inputs

        refreshTask = Task {
            let computed = await Task.detached(priority: .utility) {
                Self.buildSnapshot(
                    store: store,
                    externalDriveURL: externalDriveURL,
                    externalApps: appsSnapshot,
                    legacyImageRecord: imageRecord,
                    suppressVolumeAccess: suppressVolumeAccess,
                    previousDrive: previousDrive,
                    knownNetworkFlag: knownNetworkFlag,
                    liveAPFSVolumeDiscoverer: discoverer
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
            if runningDescriptors[existing.pid] != nil {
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
        let roots: [String] = [
            externalDriveURL.flatMap { DiskEjectionController.mountedExternalVolumeRoot(for: $0) },
            externalDriveURL?.standardizedFileURL.path,
            legacyImageRecord.map { $0.libraryPath ?? $0.mountPath }
        ].compactMap { $0 }

        var mountedDirectoriesByBundleID: [String: [String]] = [:]
        for entry in offlineVolumes where entry.isMounted {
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
        if let externalDriveURL {
            appendIfSafe(DiskEjectionController.mountedExternalVolumeRoot(for: externalDriveURL))
        }
        if let legacyRoot = legacyImageRecord.map({ $0.libraryPath ?? $0.mountPath }) {
            appendIfSafe(legacyRoot)
        }
        for volume in offlineVolumes where volume.isMounted {
            let normalized = DiskEjectionController.standardizedPath(volume.mountPointPath)
            guard normalized != "/", normalized != "/System/Volumes/Data" else { continue }
            if isMountPoint(URL(fileURLWithPath: normalized)) {
                appendIfSafe(normalized)
            }
        }
        return targetRoots
    }

    private static func snapshotRunningProcessDescriptors() -> [pid_t: RunningProcessDescriptor] {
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

    private nonisolated static func probeOpenFileHoldingApps(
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
            let collectedPIDs = Self.parseLsofPIDs(from: result.stdoutText, excludingPID: ownPID)
            guard !collectedPIDs.isEmpty else { return existingApps }
            return Self.resolveHoldingApps(
                lsofPIDs: collectedPIDs,
                runningApps: runningDescriptors,
                parentLookup: Self.parentPID(of:),
                existingApps: existingApps,
                ownPID: ownPID,
                ownBundleIdentifier: ownBundleID
            )
        }.value
    }

    nonisolated static func parseLsofPIDs(
        from stdout: String,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [pid_t] {
        var pids: [pid_t] = []
        var seen: Set<pid_t> = []
        for rawLine in stdout.split(whereSeparator: \.isNewline) {
            guard rawLine.first == "p" else { continue }
            guard let pid = pid_t(rawLine.dropFirst()), pid > 0, pid != excludingPID else { continue }
            if seen.insert(pid).inserted {
                pids.append(pid)
            }
        }
        return pids
    }

    nonisolated static func parentPID(of pid: pid_t) -> pid_t? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let ppid = pid_t(info.pbi_ppid)
        return ppid > 0 && ppid != pid ? ppid : nil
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
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier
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

        func isEligible(_ app: RunningProcessDescriptor) -> Bool {
            guard app.isUserFacing, app.pid != ownPID else { return false }
            if let bid = app.bundleIdentifier?.lowercased() {
                if bid == ownBundleLower || ignoredBundleIDs.contains(bid) { return false }
            }
            if let path = app.bundlePath, path.hasPrefix("/System/Library/CoreServices/") {
                return false
            }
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

            for _ in 0..<16 {
                guard let pid = current, pid > 1, visited.insert(pid).inserted else { break }
                if let candidate = runningApps[pid] {
                    if candidate.pid == ownPID || candidate.bundleIdentifier?.lowercased() == ownBundleLower {
                        chosen = nil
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

            guard let app = chosen else { continue }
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
    /// Regular GUI apps strictly receive `NSRunningApplication.terminate()` only (never force-killed)
    /// so unsaved user work is never lost. Headless `.appex` extensions (`.prohibited`) ignore
    /// AppleEvent `terminate()`, so they receive `SIGTERM` first and only escalate to
    /// `forceTerminate()` if still alive after `extensionForceGracePeriod`.
    static func terminateApplicationsGracefully(
        targetPIDs: Set<pid_t>,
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
        let initialTargets = runningSnapshot().filter { targetPIDs.contains($0.pid) && isKernelAlive($0.pid) }
        guard !initialTargets.isEmpty else { return }

        var extensionPIDs: Set<pid_t> = []
        for proc in initialTargets {
            if isHeadlessAppExtension(bundlePath: proc.bundlePath, activationPolicy: proc.activationPolicy) {
                extensionPIDs.insert(proc.pid)
                sendSigterm(proc.pid)
            } else {
                sendTerminate(proc.pid)
            }
        }

        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        let extensionForceDeadline = start.addingTimeInterval(min(timeout, extensionForceGracePeriod))
        var escalatedExtensions = false

        while Date() < deadline {
            try Task.checkCancellation()
            let stillAlive = runningSnapshot().filter { targetPIDs.contains($0.pid) && isKernelAlive($0.pid) }
            if stillAlive.isEmpty { return }
            if !escalatedExtensions, !extensionPIDs.isEmpty, Date() >= extensionForceDeadline {
                escalatedExtensions = true
                for proc in stillAlive where extensionPIDs.contains(proc.pid) {
                    sendForceTerminate(proc.pid)
                }
            }
            try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }

        let remaining = runningSnapshot()
            .filter { targetPIDs.contains($0.pid) && isKernelAlive($0.pid) }
            .map(\.name)
        if !remaining.isEmpty {
            throw ManualSparseCompactService.CompactError.appsStillRunning(remaining)
        }
    }

    /// Requests graceful termination and waits briefly. Never force-kills an app
    /// that may still hold unsaved work.
    func requestGracefulQuit(for apps: [ActiveExternalApp], timeout: TimeInterval = 10) async throws {
        guard !apps.isEmpty else { return }
        try await Self.terminateApplicationsGracefully(
            targetPIDs: Set(apps.map(\.pid)),
            timeout: timeout
        )
    }

    func quitSingleApp(_ app: ActiveExternalApp) {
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
        }
        refreshActiveExternalApps(
            externalDriveURL: inputs.externalDriveURL,
            legacyImageRecord: inputs.legacyImageRecord,
            suppressVolumeAccess: inputs.suppressVolumeAccess
        )
        updateReconnectWindow(
            targetKey: targetKey,
            isOnline: isOnline,
            suppressVolumeAccess: inputs.suppressVolumeAccess,
            volumes: offlineVolumes
        )
        attentionItems = makeAttentionItems(
            inspection: computed.inspection,
            drive: computed.drive,
            externalApps: inputs.externalApps,
            suppressVolumeAccess: inputs.suppressVolumeAccess,
            activeLegacyImage: computed.activeLegacyImage,
            liveExtraAPFSVolumes: effectiveLiveExtra,
            misplacedOrphanVolumes: computed.misplacedOrphanVolumes
        )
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
        if reconnectTargetKey != targetKey {
            cancelReconnectWindow()
        }
        let previous = lastKnownOnlineByTarget[targetKey]
        lastKnownOnlineByTarget[targetKey] = isOnline
        // A first observation has no transition to react to.
        guard previous == false, isOnline, !suppressVolumeAccess, reconnectProgress == nil else { return }
        let totalCount = volumes.count
        let mountedCount = volumes.filter(\.isMounted).count
        guard totalCount > 0, mountedCount < totalCount else { return }
        startReconnectWindow(targetKey: targetKey, volumes: volumes, mountedCount: mountedCount)
    }

    private func startReconnectWindow(
        targetKey: String,
        volumes: [OfflineVolumeEntry],
        mountedCount: Int
    ) {
        reconnectGraceTask?.cancel()
        reconnectTargetKey = targetKey
        reconnectProgress = Self.makeReconnectProgress(volumes: volumes, mountedCount: mountedCount)

        let entries = volumes
        let pollNanoseconds = UInt64(max(0, reconnectPollInterval) * 1_000_000_000)
        let deadline = Date().addingTimeInterval(reconnectGraceDuration)
        reconnectGraceTask = Task { [weak self] in
            guard let self else { return }
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: pollNanoseconds)
                if Task.isCancelled { return }
                let current = self.reevaluated(entries)
                let mounted = current.filter(\.isMounted).count
                if mounted == current.count {
                    self.finishReconnectWindow(totalCount: current.count, mountedCount: mounted, isPartial: false)
                    return
                }
                self.reconnectProgress = Self.makeReconnectProgress(volumes: current, mountedCount: mounted)
            }
            let current = self.reevaluated(entries)
            self.finishReconnectWindow(
                totalCount: current.count,
                mountedCount: current.filter(\.isMounted).count,
                isPartial: true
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

    private func finishReconnectWindow(totalCount: Int, mountedCount: Int, isPartial: Bool) {
        reconnectGraceTask = nil
        reconnectTargetKey = nil
        reconnectProgress = nil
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
        if let inputs = lastRefreshInputs {
            refresh(
                externalDriveURL: inputs.externalDriveURL,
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
        externalApps: [AppItem],
        suppressVolumeAccess: Bool,
        activeLegacyImage: AppLibraryImageService.Record?,
        liveExtraAPFSVolumes: [LiveMountedAPFSVolume] = [],
        misplacedOrphanVolumes: [LiveMountedAPFSVolume] = []
    ) -> [AttentionItem] {
        var items: [AttentionItem] = []
        let canTouchVolume = drive?.isOnline == true && !suppressVolumeAccess

        // 1. Migration ledger still needs a decision.
        let unremoved = inspection.transfers.filter { $0.retainedCopyRemovedAt == nil }
        let attentionCount = unremoved.filter(\.needsAttention).count
            + inspection.cleanups.count
            + inspection.preservedMaterials.count
            + inspection.remountInterventions.count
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

        // 2. Sparse images that were not detached cleanly.
        let dirtyMounts = inspection.mounts.filter {
            $0.effectiveBackingEngine == .sparseBundle && $0.imageHealth == .dirty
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

        // 3. Volumes that stayed unmounted while the drive is connected.
        if canTouchVolume && reconnectProgress == nil {
            let unmounted = inspection.mounts.filter { record in
                !dirtyIDs.contains(record.id)
                    && record.imageHealth != .dirty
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
    }

    private nonisolated static func buildSnapshot(
        store: ContainerMountStore,
        externalDriveURL: URL?,
        externalApps: [AppItem],
        legacyImageRecord: AppLibraryImageService.Record?,
        suppressVolumeAccess: Bool,
        previousDrive: DriveSnapshot? = nil,
        knownNetworkFlag: Bool = false,
        liveAPFSVolumeDiscoverer: @Sendable (URL) -> [LiveMountedAPFSVolume] = OverviewDashboardModel.discoverLiveAppPortsAPFSVolumes(for:)
    ) -> ComputedSnapshot {
        let localSpace = StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/System/Volumes/Data"))
            ?? StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/"))
        let inspection = (try? store.recordsForInspection()) ?? ContainerMountStore.Inspection(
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
            let ledgerOnlineCount = physicalMounts.filter { DiskUtility.isMountPoint($0.mountPointURL) }.count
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
                    ? "原生 APFS 卷直接挂载，删除文件即刻腾出空间".localized
                    : String(format: "%@ 等 · 性能无损，删文件即刻腾出空间".localized, previewNames)
            } else {
                detail = String(format: "在线 %d/%d 项 · 原生 APFS 卷直接挂载".localized, onlineCount, totalPhysicalCount)
            }
            let ledgerItems = physicalMounts.map { rec in
                let mounted = DiskUtility.isMountPoint(rec.mountPointURL)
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
            let imageURL = URL(fileURLWithPath: legacy.imagePath)
            let bandsBytes = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL)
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
                    status: DiskUtility.isMountPoint(rec.mountPointURL) ? "在线".localized : "离线".localized
                )
            }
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
                compactTarget: .appLibraryImage(legacy),
                revealURL: imageURL,
                items: items
            ))
        } else if !sparseMounts.isEmpty {
            let groupedPaths = Array(Set(sparseMounts.compactMap(\.imagePath))).sorted()
            let primaryImagePath = groupedPaths.first
            let totalBandsBytes = groupedPaths.reduce(Int64(0)) { acc, path in
                acc + SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: URL(fileURLWithPath: path))
            }
            let totalLogical = inspection.pools.reduce(Int64(0)) { acc, pool in
                acc + (pool.lastKnownLogicalUsedBytes ?? 0)
            } + sparseMounts.filter { $0.poolID == nil }.reduce(Int64(0)) { acc, rec in
                acc + (rec.lastKnownLogicalUsedBytes ?? 0)
            }
            let reclaimable = totalLogical > 0 ? max(0, totalBandsBytes - totalLogical) : 0
            let hasDirty = sparseMounts.contains { $0.imageHealth == .dirty }
            let imageLabel = primaryImagePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "AppPorts.sparsebundle"

            let detail: String
            if hasDirty {
                detail = String(format: "%@ · 检测到异常断开，挂载前会自动只读检查".localized, imageLabel)
            } else if reclaimable >= 512 * 1024 * 1024 {
                detail = String(
                    format: "%@ · 可回收约 %@".localized,
                    imageLabel,
                    LocalizedByteCountFormatter.string(fromByteCount: reclaimable)
                )
            } else {
                detail = String(format: "%@ · 按实际写入占用空间".localized, imageLabel)
            }

            let compactTarget: ManualSparseCompactService.Target? = primaryImagePath.map { path in
                let members = sparseMounts.filter { $0.imagePath == path }
                let poolID = members.first?.poolID
                let encrypted = members.first?.isEncrypted == true
                return .managedDataImage(
                    imagePath: path,
                    poolID: poolID,
                    volumeUUIDs: members.map(\.volumeUUID),
                    isEncrypted: encrypted
                )
            }

            let items = sparseMounts.map { rec in
                let status: String
                if rec.imageHealth == .maintenance {
                    status = "维护中".localized
                } else if rec.imageHealth == .dirty {
                    status = "待检查".localized
                } else {
                    status = DiskUtility.isMountPoint(rec.mountPointURL) ? "在线".localized : "离线".localized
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
                badge: hasDirty ? "待检查".localized : nil,
                detail: detail,
                count: sparseMounts.count,
                countText: String(format: "%d 项".localized, sparseMounts.count),
                sizeText: totalBandsBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: totalBandsBytes) : nil,
                compactTarget: compactTarget,
                revealURL: primaryImagePath.map { URL(fileURLWithPath: $0) },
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
            misplacedOrphanVolumes: misplacedOrphanVolumes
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
