//
//  OverviewDashboardView.swift
//  AppPorts
//
//  Restrained macOS-native Overview dashboard: external storage health,
//  on-demand speed test, safe ejection, and zero-count-hidden migration overview.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct OverviewDashboardView: View {
    enum DemoSlice: Equatable {
        case full
        case externalStorage(showCapacity: Bool, showSpeed: Bool)
        case dualEngine
        case dropCanvas
    }

    let externalDriveURL: URL?
    let externalApps: [AppItem]
    let localApps: [AppItem]
    let onSelectExternalDrive: () -> Void
    let onOpenAppsTab: () -> Void
    var onOpenDataDirsTab: () -> Void = {}
    let onOpenSettingsTab: () -> Void
    var onOpenTasksTab: () -> Void = {}
    var onOpenSearchExclusion: () -> Void = {}
    let onRemountLibraryImage: () -> Void
    let onRefreshAll: () -> Void
    var onRepairSignature: (AppItem) -> Void = { _ in }
    var onSwitchExternalDrive: (URL) -> Void = { _ in }
    var onRemoveRegisteredDrive: (RegisteredExternalDrive) -> Void = { _ in }
    var onDropApplications: ([URL]) -> Void = { _ in }
    private let skipAutoRefresh: Bool
    private let hidePermissionReminder: Bool
    private let forcedDropTargeted: Bool?
    private let forcedExpandedCategories: Set<OverviewDashboardModel.CategoryKind>?
    private let demoSlice: DemoSlice

    @StateObject private var model: OverviewDashboardModel
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var diskEjection: DiskEjectionController
    @ObservedObject private var libraryImages = AppLibraryImageController.shared
    @ObservedObject private var permissionReadiness = PermissionReadiness.shared
    @ObservedObject private var driveRegistry: ExternalDriveRegistry
    @ObservedObject private var agentSync = AppLibraryAgentSync.shared
    @ObservedObject private var taskCenter = MigrationTaskCenter.shared
    @ObservedObject private var appStoreInstall = AppStoreExternalInstallSettings.shared
    @ObservedObject private var pendingFinderStore = PendingFinderMigrationStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var expandedCategories: Set<OverviewDashboardModel.CategoryKind>
    @State private var fullyExpandedCategories: Set<OverviewDashboardModel.CategoryKind> = []
    private static let defaultExpandedDetailLimit = 6

    init(
        externalDriveURL: URL?,
        externalApps: [AppItem],
        localApps: [AppItem] = [],
        onSelectExternalDrive: @escaping () -> Void,
        onOpenAppsTab: @escaping () -> Void,
        onOpenDataDirsTab: @escaping () -> Void = {},
        onOpenSettingsTab: @escaping () -> Void,
        onOpenTasksTab: @escaping () -> Void = {},
        onOpenSearchExclusion: @escaping () -> Void = {},
        onRemountLibraryImage: @escaping () -> Void,
        onRefreshAll: @escaping () -> Void,
        onRepairSignature: @escaping (AppItem) -> Void = { _ in },
        onSwitchExternalDrive: @escaping (URL) -> Void = { _ in },
        onRemoveRegisteredDrive: @escaping (RegisteredExternalDrive) -> Void = { _ in },
        onDropApplications: @escaping ([URL]) -> Void = { _ in },
        model: OverviewDashboardModel? = nil,
        diskEjection: DiskEjectionController? = nil,
        driveRegistry: ExternalDriveRegistry? = nil,
        initialExpandedCategories: Set<OverviewDashboardModel.CategoryKind> = [],
        initialDropTargeted: Bool = false,
        skipAutoRefresh: Bool = false,
        hidePermissionReminder: Bool = false,
        forcedDropTargeted: Bool? = nil,
        forcedExpandedCategories: Set<OverviewDashboardModel.CategoryKind>? = nil,
        demoSlice: DemoSlice = .full
    ) {
        self.externalDriveURL = externalDriveURL
        self.externalApps = externalApps
        self.localApps = localApps
        self.onSelectExternalDrive = onSelectExternalDrive
        self.onOpenAppsTab = onOpenAppsTab
        self.onOpenDataDirsTab = onOpenDataDirsTab
        self.onOpenSettingsTab = onOpenSettingsTab
        self.onOpenTasksTab = onOpenTasksTab
        self.onOpenSearchExclusion = onOpenSearchExclusion
        self.onRemountLibraryImage = onRemountLibraryImage
        self.onRefreshAll = onRefreshAll
        self.onRepairSignature = onRepairSignature
        self.onSwitchExternalDrive = onSwitchExternalDrive
        self.onRemoveRegisteredDrive = onRemoveRegisteredDrive
        self.onDropApplications = onDropApplications
        self.skipAutoRefresh = skipAutoRefresh
        self.hidePermissionReminder = hidePermissionReminder
        self.forcedDropTargeted = forcedDropTargeted
        self.forcedExpandedCategories = forcedExpandedCategories
        self.demoSlice = demoSlice
        _model = StateObject(wrappedValue: model ?? OverviewDashboardModel())
        _diskEjection = ObservedObject(wrappedValue: diskEjection ?? .shared)
        _driveRegistry = ObservedObject(wrappedValue: driveRegistry ?? .shared)
        _expandedCategories = State(initialValue: initialExpandedCategories)
        _isDropTargeted = State(initialValue: initialDropTargeted)
    }
    @State private var activeSheet: OverviewSheet?
    @State private var leftoverDeleteRequest: WarningSheetRequest?
    @State private var isQuittingAppsForCompact = false
    @State private var isQuittingAppsForEject = false
    @State private var isCheckingEjectBlockers = false
    @State private var isCheckingMaintenanceBlockers = false
    @State private var showsReconnectVolumesPopover = false
    @State private var showsActiveExternalAppsPopover = false
    @State private var showsOfflineContentPopover = false
    @State private var showsAddDrivePopover = false
    @State private var showsDriveInfoPopover = false
    @State private var recentFinishedTask: RecentFinishedTaskNotice?
    @State private var observedActiveTaskIDs: Set<UUID> = []
    @State private var recentFinishedTaskDismissWork: Task<Void, Never>?
    @State private var isDropTargeted: Bool
    @State private var allowsLayoutAnimations = false
    @State private var enableAnimationsTask: Task<Void, Never>?
    @State private var lastRefreshedDrivePath: String?

    private enum OverviewSheet: Identifiable {
        case appTransferRecovery
        case pendingRecovery
        case leftoverVolumes
        case eject(EjectGracefulQuitPrompt)
        case compact(CompactPrompt)
        case expand(ExpandPrompt)
        case repairSparse(ContainerMountRecord)
        case unlockAPFS([ContainerMountRecord])
        case dropFolders(DropFoldersPrompt)

        var id: String {
            switch self {
            case .appTransferRecovery: return "app-transfer-recovery"
            case .pendingRecovery: return "pending-recovery"
            case .leftoverVolumes: return "leftover-volumes"
            case .eject(let prompt): return "eject-\(prompt.id.uuidString)"
            case .compact(let prompt): return "compact-\(prompt.id.uuidString)"
            case .expand(let prompt): return "expand-\(prompt.id.uuidString)"
            case .repairSparse(let record): return "repair-\(record.volumeUUID)"
            case .unlockAPFS(let records): return "unlock-apfs-\(records.map(\.volumeUUID).joined(separator: "-"))"
            case .dropFolders(let prompt): return "drop-folders-\(prompt.id.uuidString)"
            }
        }
    }

    private struct DropFoldersPrompt: Identifiable {
        let id = UUID()
        let folders: [URL]
        let rejectedNotice: String?
    }

    private struct CompactPrompt: Identifiable {
        let id = UUID()
        let target: ManualSparseCompactService.Target
        let blockingApps: [OverviewDashboardModel.ActiveExternalApp]
    }

    private struct ExpandPrompt: Identifiable {
        let id = UUID()
        let image: OverviewDashboardModel.SparseImageActionItem
        let initialCapacityGiB: Int
        let blockingApps: [OverviewDashboardModel.ActiveExternalApp]
    }

    private struct EjectGracefulQuitPrompt: Identifiable {
        let id = UUID()
        let driveURL: URL
        let apps: [OverviewDashboardModel.ActiveExternalApp]
        let retryingPauseID: UUID?
    }

    private var isAttentionActionBusy: Bool {
        operations.isBusy || diskEjection.isRequestingEjection
    }

    private var isTargetSuppressed: Bool {
        diskEjection.suppressesVolumeAccess(at: externalDriveURL)
    }

    private var activeDiskPause: DiskEjectionPauseStore.Pause? {
        guard let externalDriveURL else { return nil }
        let candidate = DiskEjectionController.standardizedPath(externalDriveURL.path)
        return diskEjection.pauses.first { pause in
            pause.mountPaths.contains { DiskEjectionController.path(candidate, isWithin: $0) }
        }
    }

    private var isLegacyImagePaused: Bool {
        guard let record = model.drive?.legacyImageRecord else { return false }
        let uuid = record.volumeUUID?.uppercased() ?? ""
        return diskEjection.imagePauses.contains { pause in
            pause.imagePath == record.imagePath || (!uuid.isEmpty && pause.volumeUUIDs.contains(uuid))
        }
    }

    private var isManagedImagePaused: Bool {
        !isLegacyImagePaused && diskEjection.hasManagedImagePause(at: externalDriveURL)
    }

    private var refreshSignature: String {
        let pauseIDs = diskEjection.pauses.map(\.id.uuidString).joined(separator: ",")
        let imagePausePaths = diskEjection.imagePauses.map(\.imagePath).joined(separator: ",")
        let appsTotalBytes = externalApps.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
        let driveIDs = driveRegistry.drives.map { "\($0.id):\($0.path)" }.joined(separator: ",")
        let guardianState = "\(agentSync.guardianReady)-\(agentSync.guardianRetrying)-\(agentSync.isSynchronizing)-\(agentSync.errorMessage ?? "")"
        let observedUpdateTasks = taskCenter.jobs
            .filter { $0.observedKey != nil }
            .map { "\($0.observedKey ?? ""):\($0.status.rawValue):\($0.observedResult?.rawValue ?? "")" }
            .joined(separator: ",")
        return "\(externalDriveURL?.path ?? "")-\(localApps.count)-\(externalApps.count)-\(appsTotalBytes)-\(operations.recordsRevision)-\(libraryImages.record?.imagePath ?? "")-\(pauseIDs)-\(imagePausePaths)-\(isTargetSuppressed)-\(driveIDs)-\(guardianState)-\(observedUpdateTasks)"
    }

    private func refreshActiveExternalApps(debounceNanoseconds: UInt64 = 120_000_000) {
        guard !skipAutoRefresh else { return }
        model.refreshActiveExternalApps(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: libraryImages.record,
            suppressVolumeAccess: isTargetSuppressed,
            debounceNanoseconds: debounceNanoseconds
        )
    }

    private func triggerModelRefresh(immediateOnSwitch: Bool = false) {
        guard !skipAutoRefresh else { return }
        let currentDrivePath = externalDriveURL?.standardizedFileURL.path
        let didSwitchDrive = currentDrivePath != lastRefreshedDrivePath
        if didSwitchDrive {
            enableAnimationsTask?.cancel()
            enableAnimationsTask = nil
            allowsLayoutAnimations = false
        }
        lastRefreshedDrivePath = currentDrivePath
        let debounce: UInt64 = (didSwitchDrive || immediateOnSwitch) ? 0 : 140_000_000

        let registered = driveRegistry.drives
        let suppressedIDs = Set(registered.compactMap {
            diskEjection.suppressesVolumeAccess(at: $0.url) ? $0.id : nil
        })
        model.refresh(
            externalDriveURL: externalDriveURL,
            localApps: localApps,
            externalApps: externalApps,
            legacyImageRecord: libraryImages.record,
            suppressVolumeAccess: isTargetSuppressed,
            registeredDrives: registered,
            suppressedDriveIDs: suppressedIDs,
            debounceNanoseconds: debounce
        )
    }

    private var overviewAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.88)
    }

    private var sectionTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .move(edge: .top)),
            removal: .opacity.combined(with: .scale(scale: 0.985, anchor: .top))
        )
    }

    private var rowTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .move(edge: .top)),
            removal: .opacity
        )
    }

    private enum StatusBarPhase: Equatable {
        case none
        case reconnecting
        case inUse
        case offline
    }

    private var currentStatusBarPhase: StatusBarPhase {
        guard let drive = model.drive else { return .none }
        if model.reconnectProgress != nil { return .reconnecting }
        if drive.isOnline, !model.activeExternalApps.isEmpty { return .inUse }
        if !drive.isOnline, !model.offlineApps.isEmpty || !model.offlineVolumes.isEmpty { return .offline }
        return .none
    }

    private struct RecentFinishedTaskNotice: Equatable {
        let id: UUID
        let title: String
        let detail: String?
    }

    private var activeInlineTask: (job: MigrationJob, queuedExtras: Int)? {
        let unfinished = taskCenter.jobs.filter { !$0.status.isFinished }
        guard !unfinished.isEmpty else { return nil }
        let primary = unfinished.first(where: { $0.status == .running }) ?? unfinished[0]
        return (primary, max(0, unfinished.count - 1))
    }

    private var taskTrackingSignature: String {
        taskCenter.jobs.map { "\($0.id.uuidString):\($0.status.rawValue):\($0.message)" }.joined(separator: "|")
    }

    private struct OverviewLayoutAnimationKey: Equatable {
        let showsPermission: Bool
        let hasInlineTask: Bool
        let statusBarPhase: StatusBarPhase
        let driveOnline: Bool
        let hasSpace: Bool
        let attentionKinds: [OverviewDashboardModel.AttentionKind]
        let categoryKinds: [OverviewDashboardModel.CategoryKind]
        let hasReconnectNotice: Bool
        let hasStatusNotice: Bool
    }

    private var overviewLayoutAnimationKey: OverviewLayoutAnimationKey {
        OverviewLayoutAnimationKey(
            showsPermission: permissionReadiness.level == .failed || permissionReadiness.level == .warning,
            hasInlineTask: activeInlineTask != nil || recentFinishedTask != nil,
            statusBarPhase: currentStatusBarPhase,
            driveOnline: model.drive?.isOnline == true,
            hasSpace: model.drive?.space != nil,
            attentionKinds: model.attentionItems.map(\.kind),
            categoryKinds: model.categories.map(\.kind),
            hasReconnectNotice: model.reconnectNotice != nil,
            hasStatusNotice: model.statusNotice != nil
        )
    }

    var body: some View {
        Group {
            switch demoSlice {
            case .full:
                ZStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            headerRow
                            if !skipAutoRefresh { PortableAssetCard(onRefresh: onRefreshAll) }
                            if !hidePermissionReminder && (permissionReadiness.level == .failed || permissionReadiness.level == .warning) {
                                permissionReminderSection
                                    .transition(sectionTransition)
                            }
                            if let active = activeInlineTask {
                                OverviewInlineActiveTaskBanner(
                                    job: active.job,
                                    queuedExtrasCount: active.queuedExtras,
                                    onOpenTasksTab: onOpenTasksTab
                                )
                                .transition(sectionTransition)
                            } else if let finished = recentFinishedTask {
                                recentFinishedTaskBanner(finished)
                                    .transition(sectionTransition)
                            }
                            externalStorageSection
                            if !model.attentionItems.isEmpty {
                                attentionSection
                                    .transition(sectionTransition)
                            }
                            if !skipAutoRefresh {
                                DetachedCacheCard {
                                    onRefreshAll()
                                    triggerModelRefresh(immediateOnSwitch: true)
                                }
                            }
                            if !model.categories.isEmpty {
                                migratedContentSection
                                    .transition(sectionTransition)
                            } else if externalDriveURL != nil {
                                emptyMigratedNotice
                                    .transition(sectionTransition)
                            }
                        }
                        .animation(allowsLayoutAnimations ? overviewAnimation : nil, value: overviewLayoutAnimationKey)
                        .padding(.horizontal, AppSettingsStyle.contentInset)
                        .padding(.vertical, 22)
                        .frame(maxWidth: 820, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .background(AppSurfaceColors.canvas)

                    if forcedDropTargeted ?? isDropTargeted {
                        overviewDropOverlay
                            .transition(.opacity)
                    }
                }
            case let .externalStorage(showCapacity, showSpeed):
                externalStorageCard(showCapacity: showCapacity, showSpeed: showSpeed)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .background(AppSurfaceColors.canvas)
            case .dualEngine:
                VStack(alignment: .leading, spacing: 12) {
                    externalStorageCard(showCapacity: false, showSpeed: false)
                    if !model.categories.isEmpty {
                        migratedContentSection
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(AppSurfaceColors.canvas)
            case .dropCanvas:
                ZStack {
                    externalStorageCard(showCapacity: true, showSpeed: false)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .background(AppSurfaceColors.canvas)

                    if forcedDropTargeted ?? isDropTargeted {
                        overviewDropOverlay
                            .transition(.opacity)
                    }
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .onChange(of: externalDriveURL) { _ in
            enableAnimationsTask?.cancel()
            enableAnimationsTask = nil
            allowsLayoutAnimations = false
            fullyExpandedCategories.removeAll()
        }
        .task(id: refreshSignature) {
            triggerModelRefresh()
        }
        .onChange(of: model.isRefreshing) { refreshing in
            guard !refreshing, !allowsLayoutAnimations else { return }
            enableAnimationsTask?.cancel()
            enableAnimationsTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                allowsLayoutAnimations = true
            }
        }
        .onDisappear {
            enableAnimationsTask?.cancel()
            enableAnimationsTask = nil
            recentFinishedTaskDismissWork?.cancel()
            recentFinishedTaskDismissWork = nil
            allowsLayoutAnimations = false
        }
        .onChange(of: taskTrackingSignature) { _ in
            syncInlineTaskCompletionState()
        }
        .onAppear {
            observedActiveTaskIDs = Set(taskCenter.jobs.filter { !$0.status.isFinished }.map(\.id))
            consumePendingFolderPrompt()
        }
        .onChange(of: pendingFinderStore.folderPromptRevision) { _ in
            consumePendingFolderPrompt()
        }
        .onChange(of: diskEjection.yieldRevision) { _ in
            guard isTargetSuppressed else { return }
            model.yieldForEjection()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .appPortsRecordsDidChange)
                .receive(on: RunLoop.main)
        ) { _ in
            triggerModelRefresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)) { notification in
            guard !skipAutoRefresh else { return }
            let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            guard OverviewDashboardModel.shouldYieldForWillUnmount(
                unmountingVolumeURL: volumeURL,
                externalDriveURL: externalDriveURL
            ) else { return }
            model.yieldForEjection()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { notification in
            let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            guard !GitHubUpdatePackage.isUpdateStagingMount(volumeURL) else { return }
            triggerModelRefresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { notification in
            let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            guard !GitHubUpdatePackage.isUpdateStagingMount(volumeURL) else { return }
            triggerModelRefresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            refreshActiveExternalApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            refreshActiveExternalApps()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshActiveExternalApps()
            guard !skipAutoRefresh,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
                  !operations.isBusy,
                  !isTargetSuppressed else { return }
            let hasRetainedBackups = model.categories.contains(where: { $0.kind == .retainedBackups })
            Task {
                let hasUnclaimedOnly = await Task.detached(priority: .utility) {
                    ((try? AppTransferStore.shared.inventory().records) ?? [])
                        .contains(where: \.hasOnlyUnclaimedArtifactsRemaining)
                }.value
                if hasUnclaimedOnly {
                    _ = await OperationMaintenance.shared.run(
                        minimumInterval: 0,
                        ignoresAppTransferBackoff: true
                    )
                    triggerModelRefresh()
                } else if hasRetainedBackups {
                    triggerModelRefresh()
                }
            }
        }
        .sheet(item: $activeSheet, onDismiss: { triggerModelRefresh() }) { sheet in
            switch sheet {
            case .appTransferRecovery:
                AppMigrationTaskRecoveryView(
                    job: nil,
                    scopeDriveURL: driveRegistry.drives.count >= 2 ? externalDriveURL : nil,
                    onCompleted: {
                        onRefreshAll()
                        triggerModelRefresh()
                    }
                )
            case .pendingRecovery:
                DataMigrationTaskRecoveryView()
            case .leftoverVolumes:
                LeftoverVolumesSheet(
                    items: model.leftoverVolumes,
                    onCancel: { activeSheet = nil },
                    onDeleteSelected: { selected in
                        presentLeftoverDeleteWarning(for: selected)
                    }
                )
            case .eject(let prompt):
                EjectGracefulQuitConfirmationSheet(
                    apps: prompt.apps,
                    isSubmitting: isQuittingAppsForEject,
                    onCancel: { activeSheet = nil },
                    onConfirm: { confirmEjectAfterGracefulQuit(prompt) }
                )
            case .compact(let prompt):
                SparseCompactConfirmationSheet(
                    imageName: prompt.target.displayName,
                    blockingApps: prompt.blockingApps,
                    isSubmitting: isQuittingAppsForCompact,
                    onCancel: { activeSheet = nil },
                    onConfirm: { startCompact(prompt) }
                )
            case .expand(let prompt):
                SparseExpandConfirmationSheet(
                    imageName: prompt.image.displayName,
                    currentCapacityBytes: prompt.image.virtualCapacityBytes ?? 0,
                    recommendedCapacityGiB: prompt.initialCapacityGiB,
                    blockingApps: prompt.blockingApps,
                    isSubmitting: isQuittingAppsForCompact,
                    onCancel: { activeSheet = nil },
                    onConfirm: { newCapacityGiB in startExpand(prompt, newCapacityGiB: newCapacityGiB) }
                )
            case .repairSparse(let record):
                SparseRepairConfirmationSheet(
                    record: record,
                    onCancel: { activeSheet = nil },
                    onConfirm: { startSparseRepair(record) }
                )
            case .unlockAPFS(let records):
                APFSVolumePasswordSheet(isCreating: false) { credentials in
                    try await unlockAPFSVolumes(records, credentials: credentials)
                }
            case .dropFolders(let prompt):
                OverviewDropFolderConfirmationSheet(
                    folders: prompt.folders,
                    rejectedNotice: prompt.rejectedNotice,
                    activeDriveURL: externalDriveURL,
                    onCancel: { activeSheet = nil },
                    onConfirm: { targetDrive, carrier in
                        activeSheet = nil
                        startDroppedFolderMigration(
                            folders: prompt.folders,
                            targetDrive: targetDrive,
                            carrier: carrier
                        )
                    }
                )
            }
        }
        .warningSheet($leftoverDeleteRequest)
        .alert(
            "总览".localized,
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("好".localized, role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("总览".localized)
                    .font(.system(size: 20, weight: .semibold))
                Text(headerSubtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            if let notice = model.reconnectNotice {
                reconnectNoticeCapsule(notice)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
            } else if let notice = model.statusNotice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
    }

    private func reconnectNoticeCapsule(_ notice: OverviewDashboardModel.ReconnectNotice) -> some View {
        let tint: Color = notice.isPartial ? .orange : .green
        return HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(notice.text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.10), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.22), lineWidth: 1))
        .contentShape(Capsule())
        .onTapGesture { model.dismissReconnectNotice() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(notice.text)
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
    }

    private var localSpace: StorageSpaceSnapshot? {
        model.drive?.localSpace ?? StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/System/Volumes/Data"))
            ?? StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/"))
    }

    private var headerSubtitle: String {
        let localAvail: String
        if let local = localSpace {
            localAvail = LocalizedByteCountFormatter.string(fromByteCount: local.available)
        } else {
            localAvail = "—"
        }
        if let freedBytes = model.storageBreakdown?.appPortsTotalBytes, freedBytes > 0 {
            let freedText = LocalizedByteCountFormatter.string(fromByteCount: freedBytes)
            return "已迁移 %d 个应用、%d 项数据 · 已为本机释放约 %@ · 本机剩余 %@".localizedFormat(
                model.totalAppsCount,
                model.totalDataItemsCount,
                freedText,
                localAvail
            )
        }
        return "已迁移 %d 个应用、%d 项数据 · 本机剩余 %@".localizedFormat(
            model.totalAppsCount,
            model.totalDataItemsCount,
            localAvail
        )
    }

    private func syncInlineTaskCompletionState() {
        let currentUnfinishedIDs = Set(taskCenter.jobs.filter { !$0.status.isFinished }.map(\.id))
        let newlyCompleted = taskCenter.jobs.filter { job in
            observedActiveTaskIDs.contains(job.id) && job.status == .completed
        }
        observedActiveTaskIDs = currentUnfinishedIDs
        guard let latest = newlyCompleted.last else { return }
        let trimmedMessage = latest.message.trimmingCharacters(in: .whitespacesAndNewlines)
        recentFinishedTask = RecentFinishedTaskNotice(
            id: latest.id,
            title: latest.displayTitle,
            detail: trimmedMessage.isEmpty ? nil : trimmedMessage
        )
        recentFinishedTaskDismissWork?.cancel()
        recentFinishedTaskDismissWork = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            if recentFinishedTask?.id == latest.id {
                recentFinishedTask = nil
            }
        }
    }

    private func recentFinishedTaskBanner(_ notice: RecentFinishedTaskNotice) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.green)
                .accessibilityHidden(true)

            Text(String(format: "%@ 已完成".localized, notice.title))
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)

            if let detail = notice.detail {
                Text(verbatim: detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            Button("任务记录".localized, action: onOpenTasksTab)
                .buttonStyle(.bordered)
                .controlSize(.small)

            Button {
                recentFinishedTaskDismissWork?.cancel()
                recentFinishedTaskDismissWork = nil
                recentFinishedTask = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("关闭".localized)
            .accessibilityLabel("关闭".localized)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9.5)
        .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.green.opacity(0.22), lineWidth: 1)
        )
    }

    // MARK: - Permission Reminder Section

    private var permissionReminderSection: some View {
        let isFailed = permissionReadiness.level == .failed
        let detailText = permissionReadiness.attentionText.isEmpty
            ? "部分迁移或挂载功能需要授予系统权限后才能正常工作。".localized
            : permissionReadiness.attentionText

        return AppSettingsGroup(title: "权限提醒".localized) {
            HStack(alignment: .center, spacing: 12) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill((isFailed ? Color.orange : Color.secondary).opacity(0.12))
                    .frame(width: 36, height: 36)
                    .overlay(
                        Image(systemName: isFailed ? "exclamationmark.shield" : "checkmark.shield")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isFailed ? Color.orange : Color.secondary)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(isFailed ? "尚未获得所需系统权限".localized : "建议核对系统授权状态".localized)
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(detailText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    Button("重新检查".localized) {
                        permissionReadiness.refresh()
                    }
                    .buttonStyle(.bordered)

                    Button("前往授权".localized, action: onOpenSettingsTab)
                        .buttonStyle(.borderedProminent)
                }
                .fixedSize()
            }
            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
            .padding(.vertical, 13)
        }
    }

    // MARK: - Attention Section

    private var attentionSection: some View {
        AppSettingsGroup(
            title: "需要处理".localized,
            headerAccessory: {
                Text("%d 项".localizedFormat(model.attentionItems.count))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        ) {
            let firstID = model.attentionItems.first?.id
            ForEach(model.attentionItems) { item in
                VStack(alignment: .leading, spacing: 0) {
                    if item.id != firstID { Divider() }
                    attentionRow(item)
                }
                .transition(rowTransition)
            }
        }
        .clipped()
    }

    private func attentionRow(_ item: OverviewDashboardModel.AttentionItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.orange.opacity(0.12))
                .frame(width: 36, height: 36)
                .overlay(
                    Image(systemName: item.iconName)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.orange)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(item.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            attentionActionButton(item)
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 13)
    }

    @ViewBuilder
    private func attentionActionButton(_ item: OverviewDashboardModel.AttentionItem) -> some View {
        let isDisabled = !item.isActionEnabled || isAttentionActionBusy
        HStack(spacing: 8) {
            if let secondaryTitle = item.secondaryActionTitle, let secondary = item.secondaryAction {
                Button(secondaryTitle) { perform(secondary) }
                    .buttonStyle(.bordered)
                    .disabled(isAttentionActionBusy)
            }
            if item.isProminent {
                Button(item.actionTitle) { perform(item.action) }
                    .buttonStyle(.borderedProminent)
                    .disabled(isDisabled)
            } else {
                Button(item.actionTitle) { perform(item.action) }
                    .buttonStyle(.bordered)
                    .disabled(isDisabled)
            }
        }
        .fixedSize()
    }

    private func perform(_ action: OverviewDashboardModel.AttentionAction) {
        switch action {
        case .openAppTransferRecoverySheet:
            activeSheet = .appTransferRecovery
        case .cleanupAllAppTransfers(let operationIDs):
            startOneClickAppTransferCleanup(operationIDs: operationIDs)
        case .openUpdateRecoveryTask(let observedKey):
            ShipItTaskObserver.shared.refresh()
            if let observedKey,
               let job = taskCenter.jobs.first(where: { $0.observedKey == observedKey }) {
                taskCenter.openJobDetail(job)
            } else {
                onOpenTasksTab()
            }
        case .openPendingRecoverySheet:
            activeSheet = .pendingRecovery
        case .cleanupPendingDataTransfers(let operationIDs):
            startOneClickDataCleanup(operationIDs: operationIDs)
        case .unlockAPFSVolumes(let records):
            guard !records.isEmpty else { return }
            activeSheet = .unlockAPFS(records)
        case .unlockSparseImage(let record):
            presentPassphraseUnlock(for: record)
        case .repairSparseImage(let record):
            activeSheet = .repairSparse(record)
        case .expandSparseImage(let item):
            prepareExpandPrompt(for: item)
        case .compactSparseImage(let target):
            prepareCompactPrompt(for: target)
        case .openLeftoverVolumesSheet:
            activeSheet = .leftoverVolumes
        case .recheckAndRemount:
            model.beginManualReconnectWatch(for: externalDriveURL)
            onRefreshAll()
            triggerModelRefresh()
        case .revealInFinder(let url):
            revealURLInFinder(url)
        case .openSettings:
            onOpenSettingsTab()
        case .openApps:
            onOpenAppsTab()
        case .repairSingleApp(let app):
            onRepairSignature(app)
        }
    }

    private func startOneClickAppTransferCleanup(operationIDs: [UUID]) {
        guard !operationIDs.isEmpty else { return }
        let title = operationIDs.count > 1 ? "一键清理全部旧副本".localized : "一键清理旧副本".localized
        MigrationTaskCenter.shared.submit(
            title: title,
            category: .apps,
            resources: MigrationResources(paths: [], keys: ["all-file-operations"], dataOperationIDs: Set(operationIDs)),
            operation: { _ in
                var warnings: [String] = []
                let service = AppMigrationService()
                for id in operationIDs {
                    try Task.checkCancellation()
                    do {
                        let result = try await service.retryTransfer(
                            operationID: id,
                            allowsAdministratorPrompt: true
                        )
                        if let pending = result.pendingMessage, !pending.isEmpty {
                            warnings.append(pending)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        warnings.append(error.localizedDescription)
                    }
                }
                return warnings.isEmpty ? nil : warnings.joined(separator: "\n\n")
            },
            completion: {
                onRefreshAll()
                triggerModelRefresh()
            }
        )
    }

    private func startShipItBackupCleanup(receiptKeys: [String]) {
        guard !receiptKeys.isEmpty else { return }
        let title = receiptKeys.count > 1 ? "一键清理全部更新旧版备份".localized : "清理更新旧版备份".localized
        MigrationTaskCenter.shared.submit(
            title: title,
            category: .apps,
            resources: MigrationResources(paths: [], keys: ["all-file-operations"]),
            operation: { _ in
                var warnings: [String] = []
                let recovery = ShipItUpdateRecovery()
                for key in receiptKeys {
                    try Task.checkCancellation()
                    do {
                        _ = try recovery.removeRetainedBackup(receiptKey: key)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        warnings.append(error.localizedDescription)
                    }
                }
                guard warnings.isEmpty else {
                    throw NSError(
                        domain: "AppPorts.RetainedCleanup",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: warnings.joined(separator: "\n\n")]
                    )
                }
                return nil
            },
            completion: {
                onRefreshAll()
                triggerModelRefresh()
            }
        )
    }

    private func startOneClickDataCleanup(operationIDs: [UUID]) {
        guard !operationIDs.isEmpty else { return }
        let title = operationIDs.count > 1 ? "一键清理全部旧副本".localized : "一键清理旧副本".localized
        MigrationTaskCenter.shared.submit(
            title: title,
            category: .appData,
            resources: MigrationResources(paths: [], keys: ["all-file-operations"], dataOperationIDs: Set(operationIDs)),
            operation: { _ in
                var warnings: [String] = []
                for id in operationIDs {
                    try Task.checkCancellation()
                    warnings += await OperationMaintenance.shared.runManagedDataOperations(retryOperationID: id)
                }
                return warnings.isEmpty ? nil : warnings.joined(separator: "\n\n")
            },
            completion: {
                onRefreshAll()
                triggerModelRefresh()
            }
        )
    }

    private func startRetainedArtifactDeletion(
        targets: [OverviewDashboardModel.RetainedDeletionTarget],
        displayTitle: String?
    ) {
        guard !targets.isEmpty else { return }
        let title: String = {
            if targets.count == 1, let displayTitle, !displayTitle.isEmpty {
                return String(format: "移到废纸篓 · %@".localized, displayTitle)
            }
            return "批量移到废纸篓（%d 项）".localizedFormat(targets.count)
        }()
        let targetPaths: [URL] = targets.compactMap { target in
            if case .orphanArtifact(let url) = target { return url }
            return nil
        }
        let runningBundlePaths = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard !app.isTerminated else { return nil }
            return app.bundleURL?.standardizedFileURL.path
        }
        var allowedParents: [URL] = [URL(fileURLWithPath: "/Applications", isDirectory: true)]
        if let externalDriveURL {
            allowedParents.append(externalDriveURL)
            allowedParents.append(AppSearchExclusionService.library(in: externalDriveURL))
        }
        for drive in driveRegistry.drives {
            allowedParents.append(drive.url)
            allowedParents.append(AppSearchExclusionService.library(in: drive.url))
        }
        let dashboardModel = model
        MigrationTaskCenter.shared.submit(
            title: title,
            category: .apps,
            resources: MigrationResources(paths: targetPaths, keys: ["all-file-operations"]),
            operation: { _ in
                var warnings: [String] = []
                var trashedCount = 0
                for target in targets {
                    try Task.checkCancellation()
                    switch target {
                    case .orphanArtifact(let url):
                        let lock = OperationLock()
                        guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else {
                            warnings.append(lock.admissionFailureReason ?? "其他操作正在进行，请稍后重试。".localized)
                            continue
                        }
                        do {
                            defer { lock.release() }
                            try AppTransferStore.shared.recheckWriterAdmission()
                            let appTransfers = try AppTransferStore.shared.inventory()
                            let inspection = try ContainerMountStore.shared.recordsForInspection()
                            let updateBackups = try ShipItUpdateRecovery().retainedBackups(requireOnlinePresence: false)
                            let updateAttentions = try ShipItUpdateRecovery().attentionSummaries()
                            let sigMaterials = try SignatureHistoryStore(backupDirectoryURL: CodeSigner.defaultBackupDirectoryURL).materials()
                            let claimed = OverviewDashboardModel.collectClaimedRetainedPaths(
                                appTransfers: appTransfers,
                                inspection: inspection,
                                updateBackups: updateBackups,
                                updateAttentions: updateAttentions,
                                signatureMaterials: sigMaterials
                            )
                            let didTrash = try OverviewDashboardModel.trashOrphanRetainedArtifact(
                                at: url,
                                allowedParentDirectories: allowedParents,
                                claimedPaths: claimed,
                                runningBundlePaths: runningBundlePaths
                            )
                            if didTrash { trashedCount += 1 }
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            AppLogger.shared.logError("将历史旧副本移到废纸篓失败", error: error, context: [("path", url.path)])
                            warnings.append("\(url.lastPathComponent): \(error.localizedDescription)")
                        }
                    case .signatureMaterial(let materialID):
                        do {
                            _ = try await CodeSigner().deleteSignatureMaterial(id: materialID, moveToTrash: true)
                            trashedCount += 1
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            AppLogger.shared.logError("将历史签名备份移到废纸篓失败", error: error, context: [("material_id", materialID)])
                            warnings.append(error.localizedDescription)
                        }
                    }
                }
                await MainActor.run {
                    if trashedCount > 0 {
                        dashboardModel.statusNotice = "已移到废纸篓，可在废纸篓中还原或清倒以释放空间".localized
                    }
                    if !warnings.isEmpty {
                        dashboardModel.errorMessage = warnings.joined(separator: "\n")
                    }
                }
                guard warnings.isEmpty else {
                    throw NSError(
                        domain: "AppPorts.RetainedCleanup",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: warnings.joined(separator: "\n\n")]
                    )
                }
                return nil
            },
            completion: {
                onRefreshAll()
                triggerModelRefresh(immediateOnSwitch: true)
            }
        )
    }

    private func revealURLInFinder(_ url: URL) {
        AppTransferFinderReveal.openInFinder(url)
    }

    private func openExternalApp(at url: URL) {
        guard !isTargetSuppressed, model.drive?.isOnline == true else { return }
        NSWorkspace.shared.openApplication(
            at: url,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            if let error {
                Task { @MainActor in
                    AppLogger.shared.logError("从总览启动外置应用失败", error: error, context: [("app_path", url.path)])
                    model.errorMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: - External Storage Section

    private var externalStorageSection: some View {
        externalStorageCard(showCapacity: true, showSpeed: true)
    }

    private func externalStorageCard(showCapacity: Bool, showSpeed: Bool) -> some View {
        AppSettingsGroup(
            title: "外置存储".localized,
            headerAccessory: {
                if externalDriveURL != nil {
                    Button {
                        showsAddDrivePopover.toggle()
                        if showsAddDrivePopover {
                            model.loadAddablePhysicalDrives(
                                registeredDrives: driveRegistry.drives,
                                suppressVolumeAccess: isTargetSuppressed
                            )
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("添加存储".localized)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(operations.blocksInteraction || diskEjection.isRequestingEjection)
                    .popover(isPresented: $showsAddDrivePopover, arrowEdge: .bottom) {
                        addExternalDrivePopover
                    }
                }
            }
        ) {
            if driveRegistry.drives.count >= 2 {
                driveSwitcherStrip
                Divider()
            }
            if let drive = model.drive, let driveURL = externalDriveURL {
                driveIdentityRow(drive: drive, driveURL: driveURL)
                driveStatusBar(drive: drive)
                if showCapacity, let space = drive.space {
                    VStack(alignment: .leading, spacing: 0) {
                        Divider()
                        capacityRow(space: space)
                    }
                    .transition(rowTransition)
                }
                if showSpeed, drive.isOnline {
                    VStack(alignment: .leading, spacing: 0) {
                        Divider()
                        speedBenchmarkRow(drive: drive, driveURL: driveURL)
                    }
                    .transition(rowTransition)
                }
            } else {
                emptyDriveRow
                    .transition(.opacity)
            }
        }
        .clipped()
    }

    private var driveSwitcherStrip: some View {
        let activePath = externalDriveURL.map { DiskEjectionController.standardizedPath($0.path) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(driveRegistry.drives) { item in
                    driveSwitcherPill(item, isActive: activePath == item.path)
                }
            }
            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
            .padding(.vertical, 9)
        }
        .background(Color.primary.opacity(0.02))
    }

    private func driveSwitcherPill(_ item: RegisteredExternalDrive, isActive: Bool) -> some View {
        let live = model.driveStatusesByID[item.id]
        let isOnline: Bool = {
            if isActive, let current = model.drive {
                return current.isOnline
            }
            return live?.isOnline ?? false
        }()
        let badgeText: String = {
            if !isOnline { return "离线".localized }
            if isActive, let current = model.drive {
                return current.formatBadge
            }
            return live?.formatLabel ?? item.formatHint ?? "外置盘".localized
        }()
        let hasOtherAttention = !isActive && model.otherDriveAttentionIDs.contains(item.id)
        let dotColor: Color = {
            if isActive, model.reconnectProgress != nil { return .yellow }
            return isOnline ? .green : Color.secondary.opacity(0.45)
        }()

        return Button {
            guard !isActive, !operations.blocksInteraction else { return }
            onSwitchExternalDrive(item.url)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)
                Text(verbatim: item.displayName)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)
                Text(badgeText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                if hasOtherAttention {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5.5, height: 5.5)
                        .help("该外置存储存在待处理事项".localized)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? AppSurfaceColors.content : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isActive ? Color.primary.opacity(0.11) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .demoPointerTarget("overview-drive-\(item.displayName)")
        .help(item.path)
        .contextMenu {
            if isOnline {
                Button("在 Finder 中显示".localized) {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                }
            }
            Button("复制路径".localized) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            }
            Divider()
            Button("从列表移除".localized, role: .destructive) {
                onRemoveRegisteredDrive(item)
            }
            .disabled(operations.blocksInteraction)
        }
    }

    var addExternalDrivePopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("已连接但未接入的外置盘".localized)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 4)

            if model.isLoadingAddableDrives {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取已连接的物理磁盘…".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            } else if model.addablePhysicalDrives.isEmpty {
                Text("暂无其他可一键接入的物理外置盘".localized)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else {
                ForEach(model.addablePhysicalDrives) { candidate in
                    Button {
                        showsAddDrivePopover = false
                        onSwitchExternalDrive(candidate.url)
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(candidate.isEncrypted ? Color.orange : Color.green)
                                .frame(width: 6.5, height: 6.5)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(verbatim: candidate.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(
                                    candidate.isEncrypted
                                        ? "已加密 · 暂不支持创建卷迁移".localized
                                        : String(
                                            format: "可用 %@ / %@".localized,
                                            LocalizedByteCountFormatter.string(fromByteCount: candidate.availableBytes),
                                            LocalizedByteCountFormatter.string(fromByteCount: candidate.totalBytes)
                                        )
                                )
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            }
                            Spacer(minLength: 6)
                            monochromeBadge(candidate.isEncrypted ? "加密".localized : "接入".localized)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()
                .padding(.vertical, 2)

            Button {
                showsAddDrivePopover = false
                onSelectExternalDrive()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Text("选择其他文件夹或 SMB 共享…".localized)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .frame(width: 300)
    }

    // MARK: - Drag & Drop Overlay & Handlers

    private var canAcceptDropNow: Bool {
        guard let externalDriveURL,
              !operations.blocksInteraction,
              !isTargetSuppressed else {
            return false
        }
        return model.drive?.isOnline == true
            || (model.drive == nil && FileManager.default.fileExists(atPath: externalDriveURL.path))
    }

    private var overviewDropOverlay: some View {
        let ready = canAcceptDropNow
        let driveName = externalDriveURL.flatMap { driveRegistry.drive(matching: $0)?.displayName ?? $0.lastPathComponent }
        let hasMultiOnline: Bool = {
            if !model.driveStatusesByID.isEmpty {
                return model.driveStatusesByID.values.filter(\.isOnline).count >= 2
            }
            return driveRegistry.hasMultipleOnlineDrives { diskEjection.suppressesVolumeAccess(at: $0) }
        }()
        let title: String = {
            if !ready {
                if operations.blocksInteraction { return "当前有任务正在处理，暂不支持拖放".localized }
                if externalDriveURL == nil { return "请先选择外置存储后再拖入".localized }
                return "当前外置存储未在线，请先连接外置盘".localized
            }
            if hasMultiOnline {
                return "松开以选择目标外置盘并迁移".localized
            }
            if let driveName {
                return String(format: "松开以迁往「%@」".localized, driveName)
            }
            return "松开以迁往外置存储".localized
        }()

        return ZStack {
            Rectangle()
                .fill(AppSurfaceColors.canvas.opacity(0.88))
                .background(.regularMaterial)

            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    ready ? Color.accentColor : Color.secondary.opacity(0.45),
                    style: StrokeStyle(lineWidth: 2, dash: [7, 5])
                )
                .padding(14)

            VStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill((ready ? Color.accentColor : Color.secondary).opacity(0.14))
                    .frame(width: 48, height: 48)
                    .overlay(
                        Image(systemName: ready ? "arrow.down.doc" : "externaldrive.badge.xmark")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(ready ? Color.accentColor : .secondary)
                    )
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("支持拖入 .app 应用或本机用户目录下的文件夹".localized)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AppSurfaceColors.content)
                    .shadow(color: Color.black.opacity(0.10), radius: 14, x: 0, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .allowsHitTesting(false)
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        guard ensureCanAcceptIncomingMigration() else { return false }

        Task {
            let urls = await Self.extractDroppedFileURLs(from: fileProviders)
            guard !urls.isEmpty else { return }
            await MainActor.run {
                handleIncomingFileURLs(urls)
            }
        }
        return true
    }

    @MainActor
    private func ensureCanAcceptIncomingMigration() -> Bool {
        guard canAcceptDropNow else {
            if externalDriveURL == nil {
                model.errorMessage = "请先选择外置存储，再拖入应用或文件夹。".localized
            } else if operations.blocksInteraction {
                model.errorMessage = "其他操作正在进行，请等待完成后再拖入。".localized
            } else {
                model.errorMessage = "当前外置存储未连接或正在弹出，请稍后重试。".localized
            }
            return false
        }
        return true
    }

    @MainActor
    private func consumePendingFolderPrompt() {
        guard let prompt = pendingFinderStore.consumeFolderPrompt() else { return }
        activeSheet = .dropFolders(DropFoldersPrompt(
            folders: prompt.folders,
            rejectedNotice: prompt.rejectedNotice
        ))
    }

    @MainActor
    private func handleIncomingFileURLs(_ urls: [URL]) {
        guard !urls.isEmpty, ensureCanAcceptIncomingMigration() else { return }
        let result = OverviewDropClassifier.classify(
            urls: urls,
            externalDriveURL: externalDriveURL,
            existingCustomDirConfigs: CustomDirConfigStore.shared.configs
        )
        let rejectedNotice = result.rejected.isEmpty
            ? nil
            : OverviewDropClassifier.rejectedSummary(result.rejected)
        if !result.applications.isEmpty {
            onDropApplications(result.applications)
            if !result.folders.isEmpty {
                activeSheet = .dropFolders(DropFoldersPrompt(
                    folders: result.folders,
                    rejectedNotice: rejectedNotice
                ))
            } else if rejectedNotice != nil {
                model.statusNotice = "已跳过 %d 项不支持的对象".localizedFormat(result.rejected.count)
            }
        } else if !result.folders.isEmpty {
            activeSheet = .dropFolders(DropFoldersPrompt(
                folders: result.folders,
                rejectedNotice: rejectedNotice
            ))
        } else if let rejectedNotice {
            model.errorMessage = rejectedNotice
        }
    }

    private static func extractDroppedFileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var collected: [URL] = []
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data,
                       let resolved = URL(dataRepresentation: data, relativeTo: nil) {
                        continuation.resume(returning: resolved)
                    } else if let direct = item as? URL {
                        continuation.resume(returning: direct)
                    } else if let string = item as? String, let resolved = URL(string: string) {
                        continuation.resume(returning: resolved)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let url { collected.append(url) }
        }
        return collected
    }

    private func startDroppedFolderMigration(
        folders: [URL],
        targetDrive: RegisteredExternalDrive,
        carrier: DirectoryCarrier
    ) {
        guard !folders.isEmpty else { return }
        if externalDriveURL.map({ DiskEjectionController.standardizedPath($0.path) }) != targetDrive.path {
            onSwitchExternalDrive(targetDrive.url)
        }

        Task { @MainActor in
            let effectiveBaseURL: URL
            let volumeTargetURL: URL?
            if carrier == .volume {
                let catalog = await ExternalVolumeCatalog.available()
                switch ExternalVolumeCatalog.resolveTarget(
                    recordedBaseURL: targetDrive.url,
                    catalog: catalog,
                    fallbackURL: targetDrive.url
                ) {
                case .encrypted:
                    model.errorMessage = "加密磁盘暂不支持创建卷".localized
                    return
                case .ready(let volumeURL):
                    effectiveBaseURL = volumeURL
                    volumeTargetURL = volumeURL
                case .unavailable:
                    // Non-APFS / SMB / sparsebundle backing: fall back directly to targetDrive.url.
                    effectiveBaseURL = targetDrive.url
                    volumeTargetURL = targetDrive.url
                }
            } else {
                effectiveBaseURL = targetDrive.url
                volumeTargetURL = nil
            }

            // Pre-validate the entire dropped batch before persisting anything so
            // basename collisions or writer cancellation never leave orphan configs.
            var plannedConfigs: [CustomDirConfig] = []
            var simulatedConfigs = CustomDirConfigStore.shared.configs
            for folder in folders {
                let config = CustomDirConfig(
                    localPath: folder.standardizedFileURL.path,
                    externalBasePath: effectiveBaseURL.standardizedFileURL.path,
                    carrier: carrier
                )
                do {
                    try CustomDirValidator.validate(
                        localURL: config.localURL,
                        externalBaseURL: config.externalBaseURL,
                        existingConfigs: simulatedConfigs
                    )
                } catch {
                    model.errorMessage = error.localizedDescription
                    return
                }
                simulatedConfigs.append(config)
                plannedConfigs.append(config)
            }

            for config in plannedConfigs {
                let writers: [WriterProcess]
                do {
                    writers = try await DataOperationSafety().detectWriterProcessesForOperation(at: config.localURL)
                } catch {
                    AppLogger.shared.logError(
                        "总览拖放目录迁移前占用探测失败",
                        error: error,
                        context: [("local_path", config.localPath)]
                    )
                    model.errorMessage = "无法检查目录是否被占用，已停止操作：".localized + config.localPath
                    return
                }
                if !writers.isEmpty {
                    let allowed = await WriterInterventionPanel.shared.present(
                        targetPath: config.localPath,
                        processes: writers
                    )
                    guard allowed else { return }
                }
            }

            var insertedPairs: [CustomDirPair] = []
            var insertedIDs: [UUID] = []
            var resolvedTargets: [UUID: URL] = [:]
            for config in plannedConfigs {
                do {
                    try CustomDirConfigStore.shared.insert(config)
                    insertedIDs.append(config.id)
                    let scanned = await CustomDirScanner().scan(configs: [config], mountRecords: [])
                    if let pair = scanned.first {
                        insertedPairs.append(pair)
                        if let volumeTargetURL {
                            resolvedTargets[config.id] = volumeTargetURL
                        }
                    }
                } catch {
                    for id in insertedIDs {
                        try? CustomDirConfigStore.shared.remove(id: id)
                    }
                    model.errorMessage = error.localizedDescription
                    return
                }
            }

            guard !insertedPairs.isEmpty else { return }

            for (index, pair) in insertedPairs.enumerated() {
                let targetVolume = resolvedTargets[pair.config.id]
                let keys: Set<String> = carrier == .volume ? ["apfs-layout"] : []
                MigrationTaskCenter.shared.submit(
                    title: "迁移目录".localized + " · " + pair.config.displayName,
                    category: .directories,
                    resources: MigrationResources(paths: [pair.config.localURL, pair.config.externalDestinationURL], keys: keys),
                    presentDetails: index == 0,
                    operation: { progress in
                        try await MigrationExecution.control?.checkpointAsync()
                        progress.setDirectory(pair.config.localURL)
                        return try await CustomDirsView.migratePair(
                            pair,
                            carrier: carrier,
                            resolvedVolumeTarget: targetVolume,
                            progressHandler: { progress.update($0) }
                        )
                    },
                    completion: {
                        triggerModelRefresh()
                    }
                )
            }
        }
    }

    private var emptyDriveRow: some View {
        HStack(alignment: .center, spacing: 12) {
            iconTile(systemName: "externaldrive")
            VStack(alignment: .leading, spacing: 2) {
                Text("尚未选择外置存储".localized)
                    .font(.system(size: 13.5, weight: .semibold))
                Text("选择外置硬盘或网络共享后，可查看存储状态、读写速度与已迁移内容".localized)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button("选择外部存储".localized, action: onSelectExternalDrive)
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 14)
    }

    private func driveIdentityRow(drive: OverviewDashboardModel.DriveSnapshot, driveURL: URL) -> some View {
        let pause = activeDiskPause
        let pauseState = pause.map { diskEjection.state(for: $0) }
        let managedPauseState = isManagedImagePaused ? diskEjection.managedImagePauseState(at: driveURL) : nil
        let isEjecting = diskEjection.isRequestingEjection && isTargetSuppressed
        let isPaused = pause != nil || isLegacyImagePaused || isManagedImagePaused
        let isReconnecting = model.reconnectProgress != nil

        let dotColor: Color = {
            if isEjecting { return .orange }
            if managedPauseState == .offline { return Color.secondary.opacity(0.5) }
            if isPaused { return .orange }
            if isReconnecting { return .yellow }
            return drive.isOnline ? .green : Color.secondary.opacity(0.5)
        }()

        let resolvedStatusText: String = {
            if isEjecting {
                return "正在请求弹出，自动挂载已暂停。".localized
            }
            if isReconnecting {
                return "已连接 · 正在接回数据卷".localized
            }
            if let pauseState {
                return pauseState.statusText
            }
            if isManagedImagePaused {
                switch managedPauseState {
                case .sameSessionOnline:
                    return "共享尚未断开，自动挂载已暂停".localized
                case .offline:
                    return "已断开 · 暂停自动重连（在访达重新连接共享后将自动接回）".localized
                default:
                    return "已暂停自动处理".localized
                }
            }
            if isLegacyImagePaused {
                return "已暂停自动处理".localized
            }
            return drive.statusText
        }()

        return HStack(alignment: .center, spacing: 12) {
            iconTile(systemName: drive.fileSystem?.isNetworkFileSystem == true ? "externaldrive.connected.to.line.below" : "externaldrive")
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 7) {
                    Text(verbatim: drive.displayPath)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    monochromeBadge(drive.formatBadge)
                    Button {
                        if !showsDriveInfoPopover, !isTargetSuppressed, drive.isOnline {
                            appStoreInstall.refresh(
                                for: driveURL,
                                registeredDriveUUIDs: driveRegistry.registeredVolumeUUIDs
                            )
                        }
                        showsDriveInfoPopover.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("查看存储详情".localized)
                    .accessibilityLabel("查看存储详情".localized)
                    .popover(isPresented: $showsDriveInfoPopover, arrowEdge: .bottom) {
                        DriveDetailsPopover(
                            drive: drive,
                            driveURL: driveURL,
                            volumeUUID: model.selectedDriveVolumeUUID,
                            breakdown: model.storageBreakdown,
                            categories: model.categories,
                            appStoreState: appStoreInstall.state,
                            appStoreTargetEligible: appStoreInstall.isTargetVolumeEligible,
                            hasSearchExclusionLibrary: model.hasSearchExclusionLibrary,
                            isSuppressed: isTargetSuppressed,
                            onOpenSettings: {
                                showsDriveInfoPopover = false
                                onOpenSettingsTab()
                            },
                            onOpenSearchExclusion: {
                                showsDriveInfoPopover = false
                                onOpenSearchExclusion()
                            }
                        )
                    }
                }
                HStack(alignment: .center, spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                    Text(resolvedStatusText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(isEjecting || isReconnecting || (isPaused && managedPauseState != .offline) ? .primary : .secondary)
                        .lineLimit(2)
                }
                if let ejectionError = diskEjection.errorMessage, !ejectionError.isEmpty {
                    Text(ejectionError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.orange)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button("重新检查".localized) {
                    model.statusNotice = nil
                    permissionReadiness.refresh()
                    Task { await diskEjection.refresh() }
                    if !isTargetSuppressed {
                        onRefreshAll()
                    }
                    triggerModelRefresh()
                }
                .buttonStyle(.bordered)
                .disabled(model.isRefreshing || operations.isBusy || diskEjection.isRequestingEjection || isReconnecting || isCheckingEjectBlockers)

                ejectionActionButton(
                    drive: drive,
                    driveURL: driveURL,
                    pause: pause,
                    pauseState: pauseState,
                    managedPauseState: managedPauseState,
                    isEjecting: isEjecting
                )
            }
            .fixedSize()
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func ejectionActionButton(
        drive: OverviewDashboardModel.DriveSnapshot,
        driveURL: URL,
        pause: DiskEjectionPauseStore.Pause?,
        pauseState: PhysicalDiskState?,
        managedPauseState: DiskEjectionPauseStore.NetworkSharePauseState?,
        isEjecting: Bool
    ) -> some View {
        if isEjecting {
            Button("正在推出…".localized) {}
                .buttonStyle(.bordered)
                .disabled(true)
        } else if isCheckingEjectBlockers {
            Button("检查占用…".localized) {}
                .buttonStyle(.bordered)
                .disabled(true)
        } else if let pause {
            if pauseState == .online {
                Button("重试弹出".localized) {
                    requestSafeEjection(driveURL: driveURL, retryingPauseID: pause.id)
                }
                .buttonStyle(.borderedProminent)
                .disabled(operations.isBusy || diskEjection.isWorking)
            } else {
                Button("自动挂载已暂停".localized) {}
                    .buttonStyle(.bordered)
                    .disabled(true)
            }
        } else if isLegacyImagePaused {
            Button("重新挂载映像".localized, action: onRemountLibraryImage)
                .buttonStyle(.borderedProminent)
                .disabled(operations.isBusy || diskEjection.isWorking)
        } else if isManagedImagePaused {
            if managedPauseState == .sameSessionOnline {
                Button("恢复自动挂载".localized) {
                    diskEjection.resumePausedImages(under: driveURL) {
                        model.beginManualReconnectWatch(for: driveURL)
                        onRefreshAll()
                        triggerModelRefresh()
                    }
                }
                .buttonStyle(.bordered)
                .disabled(operations.isBusy || diskEjection.isWorking)

                Button("重试断开".localized) {
                    requestSafeEjection(driveURL: driveURL)
                }
                .buttonStyle(.borderedProminent)
                .disabled(operations.isBusy || diskEjection.isWorking)
            } else {
                Button("恢复自动挂载".localized) {
                    diskEjection.resumePausedImages(under: driveURL) {
                        model.beginManualReconnectWatch(for: driveURL)
                        onRefreshAll()
                        triggerModelRefresh()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(operations.isBusy || diskEjection.isWorking)
            }
        } else {
            let ejectTitle: String = {
                if drive.legacyImageRecord != nil { return "卸载映像".localized }
                if drive.isNetworkShare { return "安全断开".localized }
                return "安全拔盘".localized
            }()
            Button(ejectTitle) {
                requestSafeEjection(driveURL: driveURL)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!drive.isOnline || operations.isBusy || diskEjection.isWorking || model.reconnectProgress != nil)
            .demoPointerTarget("overview-eject-btn")
        }
    }

    private func requestSafeEjection(driveURL: URL, retryingPauseID: UUID? = nil) {
        guard !isCheckingEjectBlockers else { return }
        isCheckingEjectBlockers = true
        let legacy = libraryImages.record
        Task {
            defer { isCheckingEjectBlockers = false }
            let blockers = await model.inspectAppsBlockingEjection(
                externalDriveURL: driveURL,
                legacyImageRecord: legacy
            )
            guard !Task.isCancelled else { return }
            if blockers.isEmpty {
                model.yieldForEjection()
                diskEjection.eject(
                    at: retryingPauseID == nil ? driveURL : nil,
                    retrying: retryingPauseID
                )
            } else {
                activeSheet = .eject(EjectGracefulQuitPrompt(
                    driveURL: driveURL,
                    apps: blockers,
                    retryingPauseID: retryingPauseID
                ))
            }
        }
    }

    private func confirmEjectAfterGracefulQuit(_ prompt: EjectGracefulQuitPrompt) {
        guard !isQuittingAppsForEject else { return }
        isQuittingAppsForEject = true
        Task {
            defer { isQuittingAppsForEject = false }
            do {
                try await model.requestGracefulQuit(for: prompt.apps)
            } catch ManualSparseCompactService.CompactError.appsStillRunning(let names) {
                activeSheet = nil
                model.errorMessage = String(
                    format: "以下应用未能退出，已取消拔盘（不会强制关闭未保存的工作）：%@".localized,
                    names.localizedListJoined
                )
                return
            } catch {
                activeSheet = nil
                model.errorMessage = error.localizedDescription
                return
            }
            activeSheet = nil
            model.yieldForEjection()
            diskEjection.eject(
                at: prompt.retryingPauseID == nil ? prompt.driveURL : nil,
                retrying: prompt.retryingPauseID
            )
        }
    }

    // MARK: - Drive Status Bar

    @ViewBuilder
    private func driveStatusBar(drive: OverviewDashboardModel.DriveSnapshot) -> some View {
        if let progress = model.reconnectProgress {
            reconnectStatusBar(progress: progress)
                .id(StatusBarPhase.reconnecting)
                .transition(rowTransition)
        } else if drive.isOnline, !model.activeExternalApps.isEmpty {
            inUseStatusBar
                .id(StatusBarPhase.inUse)
                .transition(rowTransition)
        } else if !drive.isOnline, !model.offlineApps.isEmpty || !model.offlineVolumes.isEmpty {
            offlineStatusBar(drive: drive)
                .id(StatusBarPhase.offline)
                .transition(rowTransition)
        }
    }

    private var statusBarPadding: EdgeInsets {
        EdgeInsets(top: 9, leading: AppSettingsStyle.rowHorizontalPadding, bottom: 9, trailing: AppSettingsStyle.rowHorizontalPadding)
    }

    private func reconnectStatusBar(progress: OverviewDashboardModel.ReconnectProgress) -> some View {
        let volumes = Array(progress.volumes.sorted { $0.isMounted && !$1.isMounted }.prefix(6))
        let summary: String = {
            if let name = progress.currentMountingName {
                return String(format: "已接回 %d/%d 项 · 正在挂载 %@".localized, progress.mountedCount, progress.totalCount, name)
            }
            return String(format: "已接回 %d/%d 项".localized, progress.mountedCount, progress.totalCount)
        }()

        return HStack(alignment: .center, spacing: 10) {
            statusLabel(dot: BreathingStatusDot(color: .yellow), text: "接回中".localized)
            iconCluster(volumes, image: { OverviewAppIconCache.shared.icon(forVolume: $0) }, isEmphasized: \.isMounted)
            Text(summary)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("查看".localized) { showsReconnectVolumesPopover = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showsReconnectVolumesPopover, arrowEdge: .bottom) {
                    ReconnectVolumesPopover(model: model)
                }
        }
        .padding(statusBarPadding)
    }

    private var inUseStatusBar: some View {
        let appCount = model.activeExternalApps.count
        let volumeCount = model.mountedVolumes.count
        let summary: String = {
            if appCount > 0, volumeCount > 0 {
                return "%d 个应用、%d 项数据卷".localizedFormat(appCount, volumeCount)
            }
            return "%d 个应用正在访问外置内容".localizedFormat(appCount)
        }()

        return HStack(alignment: .center, spacing: 10) {
            statusLabel(dot: BreathingStatusDot(color: .green), text: "使用中".localized)
            iconCluster(
                Array(model.activeExternalApps.prefix(6)),
                image: { OverviewAppIconCache.shared.icon(forRunningApp: $0) },
                isEmphasized: { _ in true }
            )
            Text(summary)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("查看".localized) { showsActiveExternalAppsPopover = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showsActiveExternalAppsPopover, arrowEdge: .bottom) {
                    ActiveExternalAppsPopover(model: model)
                }
        }
        .padding(statusBarPadding)
    }

    private func offlineStatusBar(drive: OverviewDashboardModel.DriveSnapshot) -> some View {
        let appCount = model.offlineApps.count
        let volumeCount = model.offlineVolumes.count
        let summary: String = {
            if appCount > 0, volumeCount > 0 {
                return "%d 个外置应用、%d 项数据卷".localizedFormat(appCount, volumeCount)
            }
            if appCount > 0 {
                return "%d 个外置应用".localizedFormat(appCount)
            }
            return "%d 项数据卷".localizedFormat(volumeCount)
        }()
        let isNetworkShare = drive.isNetworkShare

        return HStack(alignment: .center, spacing: 10) {
            statusLabel(
                dot: Circle().fill(Color.secondary.opacity(0.5)).frame(width: 7, height: 7),
                text: "暂不可用".localized,
                isSecondary: true
            )
            iconCluster(
                offlineClusterImages,
                image: { $0 },
                isEmphasized: { _ in false },
                dimmedSaturation: 0.28,
                dimmedOpacity: 0.76
            )
            Text(summary)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("查看".localized) { showsOfflineContentPopover = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showsOfflineContentPopover, arrowEdge: .bottom) {
                    OfflineContentPopover(model: model, isNetworkShare: isNetworkShare)
                }
        }
        .padding(statusBarPadding)
    }

    private var offlineClusterImages: [NSImage] {
        OverviewDashboardModel.prioritizedOfflineClusterEntries(
            apps: model.offlineApps,
            volumes: model.offlineVolumes,
            limit: 7
        ).map { entry in
            switch entry {
            case .app(let app):
                return OverviewAppIconCache.shared.offlineIcon(for: app)
            case .volume(let volume):
                return OverviewAppIconCache.shared.icon(forVolume: volume)
            }
        }
    }

    private func statusLabel<Dot: View>(dot: Dot, text: String, isSecondary: Bool = false) -> some View {
        HStack(spacing: 7) {
            dot
            Text(text)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isSecondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        }
        .fixedSize()
    }

    private func iconCluster<Item>(
        _ items: [Item],
        image: (Item) -> NSImage,
        isEmphasized: (Item) -> Bool,
        dimmedSaturation: Double = 0.18,
        dimmedOpacity: Double = 0.48
    ) -> some View {
        let rendered = items.map { (icon: image($0), emphasized: isEmphasized($0)) }
        return HStack(spacing: -10) {
            ForEach(Array(rendered.enumerated()), id: \.offset) { index, entry in
                Image(nsImage: entry.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                    .saturation(entry.emphasized ? 1.0 : dimmedSaturation)
                    .opacity(entry.emphasized ? 1.0 : dimmedOpacity)
                    .shadow(color: .black.opacity(entry.emphasized ? 0.18 : 0.08), radius: 1.5, x: 0.5, y: 0.5)
                    .zIndex(Double(rendered.count - index))
            }
        }
        .accessibilityHidden(true)
    }

    private var dataSegmentColor: Color {
        AppSemanticColors.externalStorage
    }

    private var otherSegmentColor: Color {
        Color.primary.opacity(0.22)
    }

    private func capacityRow(space: StorageSpaceSnapshot) -> some View {
        let breakdown = model.storageBreakdown ?? OverviewDashboardModel.makeStorageBreakdown(
            space: space,
            appMigrationBytes: 0,
            apfsVolumeDataBytes: 0,
            sparseImageDataBytes: 0,
            symlinkDataBytes: 0,
            appCount: externalApps.count
        )
        let activeSegments: [(id: String, label: String, bytes: Int64, color: Color)] = {
            var segs: [(String, String, Int64, Color)] = []
            if breakdown.appMigrationBytes > 0 {
                segs.append(("apps", "应用迁移".localized, breakdown.appMigrationBytes, Color.accentColor))
            }
            if breakdown.dataMigrationBytes > 0 {
                segs.append(("data", "数据迁移".localized, breakdown.dataMigrationBytes, dataSegmentColor))
            }
            if breakdown.otherBytes > 0 {
                segs.append(("other", "其他数据".localized, breakdown.otherBytes, otherSegmentColor))
            }
            return segs
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(
                    String(
                        format: "外置盘已用 %@ / %@".localized,
                        LocalizedByteCountFormatter.string(fromByteCount: space.used),
                        LocalizedByteCountFormatter.string(fromByteCount: space.total)
                    )
                )
                .font(.system(size: 12.5, weight: .semibold))
                .monospacedDigit()
                Spacer()
                Text(
                    String(
                        format: "可用 %@".localized,
                        LocalizedByteCountFormatter.string(fromByteCount: space.available)
                    )
                )
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }

            GeometryReader { proxy in
                let total = max(1, Double(space.total))
                let gapWidth: CGFloat = activeSegments.count > 1 ? 1.5 : 0
                let totalGap = gapWidth * CGFloat(max(0, activeSegments.count - 1))
                let usableWidth = max(0, proxy.size.width - totalGap)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.07))

                    if breakdown.hasAppPortsUsage && !activeSegments.isEmpty {
                        HStack(spacing: gapWidth) {
                            ForEach(activeSegments, id: \.id) { seg in
                                let rawWidth = usableWidth * CGFloat(min(1, max(0, Double(seg.bytes) / total)))
                                let width = max(4, rawWidth)
                                Rectangle()
                                    .fill(seg.color)
                                    .frame(width: width)
                            }
                        }
                        .frame(maxWidth: proxy.size.width, alignment: .leading)
                        .clipShape(Capsule())
                    } else {
                        let fraction = min(1, max(0, space.usedFraction))
                        Capsule()
                            .fill(otherSegmentColor)
                            .frame(width: max(4, proxy.size.width * fraction))
                    }
                }
            }
            .frame(height: 8)

            if breakdown.hasAppPortsUsage {
                HStack(alignment: .center, spacing: 12) {
                    HStack(spacing: 14) {
                        ForEach(activeSegments, id: \.id) { seg in
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(seg.color)
                                    .frame(width: 7.5, height: 7.5)
                                Text(seg.label)
                                    .foregroundStyle(.primary)
                                Text(LocalizedByteCountFormatter.string(fromByteCount: seg.bytes))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .font(.system(size: 11.5, weight: .medium))
                        }
                    }

                    Spacer(minLength: 8)

                    Text(
                        String(
                            format: "共迁出 %@".localized,
                            LocalizedByteCountFormatter.string(fromByteCount: breakdown.appPortsTotalBytes)
                        )
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 13)
    }

    private func speedBenchmarkRow(drive: OverviewDashboardModel.DriveSnapshot, driveURL: URL) -> some View {
        let sampleLabel = ExternalDriveSpeedBenchmark.sampleSizeLabel(for: drive.fileSystem)
        let cached = model.currentBenchmarkResult(for: driveURL, suppressVolumeAccess: isTargetSuppressed)
        let rating = cached?.speedRating(isNetworkFileSystem: drive.fileSystem?.isNetworkFileSystem == true)
        let detailText: String = {
            if let cached, let rating {
                return String(
                    format: "%@ · 上次测速：%@".localized,
                    rating.summary,
                    cached.formattedRelativeAge()
                )
            }
            return String(format: "按需测速（%@ 临时文件），不后台占用硬盘".localized, sampleLabel)
        }()

        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("读写速度".localized)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(detailText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                if model.isBenchmarking {
                    ProgressView()
                        .controlSize(.small)
                    Text("测速中…".localized)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Button("取消".localized) {
                        model.cancelBenchmark()
                    }
                    .buttonStyle(.bordered)
                } else {
                    if let rating {
                        let tint: Color = {
                            switch rating.tier {
                            case .veryFast: return .green
                            case .fast: return .accentColor
                            case .moderate: return .secondary
                            case .slow: return .orange
                            }
                        }()
                        Text(rating.badgeTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tint.opacity(0.12), in: Capsule())
                    }
                    Text(cached?.formattedSummary ?? "尚未测试".localized)
                        .font(.system(size: 13, weight: cached == nil ? .regular : .medium))
                        .foregroundStyle(cached == nil ? .secondary : .primary)
                        .monospacedDigit()
                    Button("测速".localized) {
                        model.runSpeedBenchmark(at: driveURL)
                    }
                    .buttonStyle(.bordered)
                    .disabled(operations.isBusy || diskEjection.isWorking || isTargetSuppressed)
                    .demoPointerTarget("overview-speed-btn")
                }
            }
            .demoPointerTarget("overview-speed-row")
            .fixedSize()
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 13)
    }

    // MARK: - Migrated Content Section

    private var migratedContentSection: some View {
        AppSettingsGroup(
            title: "已迁移内容".localized,
            headerAccessory: {
                if model.otherDrivesAssetCount > 0 {
                    Text("其他盘上另有 %d 项".localizedFormat(model.otherDrivesAssetCount))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Text("点击行可展开明细，点击按钮直接打开对应工具或位置".localized)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        ) {
            let firstID = model.categories.first?.id
            ForEach(model.categories) { category in
                VStack(alignment: .leading, spacing: 0) {
                    if category.id != firstID { Divider() }
                    categoryRow(category)
                }
                .transition(rowTransition)
            }
        }
        .clipped()
    }

    private var emptyMigratedNotice: some View {
        AppSettingsGroup(title: "已迁移内容".localized) {
            HStack(spacing: 12) {
                iconTile(systemName: "tray")
                VStack(alignment: .leading, spacing: 2) {
                    Text("尚未迁移任何应用或数据".localized)
                        .font(.system(size: 13.5, weight: .medium))
                    Text("在左侧切换「应用迁移」或「应用数据」即可开始迁移".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("管理应用".localized, action: onOpenAppsTab)
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
            .padding(.vertical, 14)
        }
    }

    /// 为总览「已迁移内容」里的单按钮行与体积列计算一致的最小内容宽度，
    /// 避免英文等不同长度按钮文案（如 Manage Apps / Disk Utility）导致按钮和右侧体积列错位。
    private var unifiedCategoryActionLabelWidth: CGFloat? {
        let labels = model.categories.compactMap { category -> String? in
            switch category.kind {
            case .apps: return "管理应用".localized
            case .apfsVolumes: return "磁盘工具".localized
            case .symlinks: return "管理数据".localized
            case .updateBackups: return "一键清理".localized
            case .sparseImages, .retainedBackups: return nil
            }
        }
        guard labels.count > 1 else { return nil }
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .regular))
        return labels
            .map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
            .max()
    }

    private var unifiedCategorySizeTextWidth: CGFloat? {
        let sizes = model.categories.compactMap(\.sizeText)
        guard sizes.count > 1 else { return nil }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        return sizes
            .map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
            .max()
    }

    private func categoryRow(_ category: OverviewDashboardModel.CategorySummary) -> some View {
        let isExpanded = (forcedExpandedCategories ?? expandedCategories).contains(category.kind)
        let isExpandable = !category.items.isEmpty || !category.sparseImages.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                iconTile(systemName: iconName(for: category.kind))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .center, spacing: 7) {
                        Text(category.title)
                            .font(.system(size: 14, weight: .semibold))
                        if let badge = category.badge {
                            monochromeBadge(badge)
                        }
                        if isExpandable {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    Text(category.detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Text(category.countText)
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                        if let sizeText = category.sizeText {
                            Text(verbatim: "·")
                                .foregroundStyle(.tertiary)
                            Text(sizeText)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(minWidth: unifiedCategorySizeTextWidth, alignment: .trailing)
                        }
                    }

                    categoryActions(for: category)
                }
                .fixedSize()
            }
            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
            .demoPointerTarget("overview-category-\(category.kind.rawValue)")
            .onTapGesture {
                guard isExpandable else { return }
                withAnimation(overviewAnimation) {
                    if isExpanded { expandedCategories.remove(category.kind) }
                    else { expandedCategories.insert(category.kind) }
                }
            }

            if isExpanded, isExpandable {
                VStack(alignment: .leading, spacing: 0) {
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        if category.kind == .sparseImages && !category.sparseImages.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(category.sparseImages) { image in
                                    sparseImageEntryRow(image)
                                }
                            }
                            .padding(.vertical, 4)
                            if !category.items.isEmpty {
                                Divider()
                                    .padding(.vertical, 4)
                            }
                        }
                        let isFullyExpanded = fullyExpandedCategories.contains(category.kind)
                        let shouldFoldDetails = category.kind != .apps
                            && category.items.count > Self.defaultExpandedDetailLimit
                        let visibleItems = (shouldFoldDetails && !isFullyExpanded)
                            ? Array(category.items.prefix(Self.defaultExpandedDetailLimit))
                            : category.items
                        ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Divider()
                                    .padding(.leading, 32)
                            }
                            detailItemRow(item, categoryKind: category.kind)
                        }
                        if shouldFoldDetails {
                            let hiddenCount = max(0, category.items.count - Self.defaultExpandedDetailLimit)
                            Divider()
                            HStack(spacing: 8) {
                                Text(
                                    isFullyExpanded
                                        ? "已显示全部 %d 项".localizedFormat(category.items.count)
                                        : "还有 %d 项未展开".localizedFormat(hiddenCount)
                                )
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                Spacer(minLength: 8)
                                Button {
                                    withAnimation(overviewAnimation) {
                                        if isFullyExpanded {
                                            fullyExpandedCategories.remove(category.kind)
                                        } else {
                                            fullyExpandedCategories.insert(category.kind)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Text(
                                            isFullyExpanded
                                                ? "收起".localized
                                                : "展开全部 %d 项".localizedFormat(category.items.count)
                                        )
                                        .font(.system(size: 11.5, weight: .medium))
                                        Image(systemName: isFullyExpanded ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 9.5, weight: .semibold))
                                    }
                                    .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.top, 9)
                            .padding(.bottom, 2)
                        }
                        if category.kind == .apps && category.overflowCount > 0 {
                            Divider()
                            HStack(spacing: 8) {
                                Text("还有 %d 个外置应用".localizedFormat(category.overflowCount))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                Spacer(minLength: 8)
                                Button(action: onOpenAppsTab) {
                                    HStack(spacing: 3) {
                                        Text("前往应用页查看全部".localized)
                                            .font(.system(size: 11.5, weight: .medium))
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9.5, weight: .semibold))
                                    }
                                    .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.top, 9)
                            .padding(.bottom, 2)
                        }
                    }
                    .padding(.leading, 64)
                    .padding(.trailing, AppSettingsStyle.rowHorizontalPadding)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(0.02))
                }
                .transition(rowTransition)
            }
        }
        .clipped()
    }

    private func detailItemRow(
        _ item: OverviewDashboardModel.DetailItem,
        categoryKind: OverviewDashboardModel.CategoryKind
    ) -> some View {
        let canAccessTarget: Bool = {
            if categoryKind == .retainedBackups {
                if isTargetSuppressed, let path = item.revealURL?.path, path.hasPrefix("/Volumes/") {
                    return false
                }
                return true
            }
            return item.isOnline && !isTargetSuppressed
        }()
        let canLaunchApp = categoryKind == .apps && canAccessTarget && item.launchURL != nil
        let canReveal = canAccessTarget && item.revealURL != nil
        let copyText = item.copyPath ?? item.revealURL?.path ?? item.subtitle

        return HStack(alignment: .center, spacing: 10) {
            detailItemIcon(for: item)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(alignment: .center, spacing: 6) {
                    Text(verbatim: item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if categoryKind == .apps, !item.status.isEmpty {
                        monochromeBadge(item.status)
                    }
                }
                Text(verbatim: item.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if let sizeText = item.formattedSize {
                    Text(verbatim: sizeText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(categoryKind == .apps ? Color.secondary : Color.primary.opacity(0.82))
                        .monospacedDigit()
                }

                if categoryKind == .apfsVolumes || categoryKind == .sparseImages {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(item.isOnline ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(item.status)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                } else if categoryKind == .retainedBackups || categoryKind == .updateBackups {
                    Text(item.status)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                if categoryKind == .updateBackups, let receiptKey = item.updateBackupReceiptKey {
                    Button("清理".localized) {
                        startShipItBackupCleanup(receiptKeys: [receiptKey])
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isAttentionActionBusy || !canAccessTarget)
                }

                if categoryKind == .retainedBackups, let deletionTarget = item.retainedDeletionTarget {
                    Button("删除".localized) {
                        startRetainedArtifactDeletion(targets: [deletionTarget], displayTitle: item.title)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isAttentionActionBusy || !canAccessTarget)
                    .help("移到废纸篓，可在废纸篓中还原".localized)
                }

                if categoryKind == .apps, let launchURL = item.launchURL {
                    Button {
                        openExternalApp(at: launchURL)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9.5, weight: .medium))
                            Text("打开".localized)
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!canLaunchApp)
                }

                if let revealURL = item.revealURL {
                    Button {
                        revealURLInFinder(revealURL)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!canReveal)
                    .help("在 Finder 中显示".localized)
                    .accessibilityLabel("在 Finder 中显示".localized)
                }
            }
            .fixedSize()
        }
        .padding(.vertical, 6.5)
        .contextMenu {
            if canAccessTarget {
                if categoryKind == .apps, let app = externalApps.first(where: { $0.id == item.id }),
                   app.status == AppStatus.linked, !app.isSystemApp {
                    ExternalTransferAction(subject: .application(app))
                } else if categoryKind == .symlinks, let entry = item.localEntryURL, entry.path == item.id {
                    ExternalTransferAction(subject: .directory(entry))
                } else if categoryKind == .apfsVolumes || categoryKind == .sparseImages,
                          let entry = item.revealURL, entry.path == item.id {
                    ExternalTransferAction(subject: .directory(entry))
                }
            }
            if canLaunchApp, let launchURL = item.launchURL {
                Button("打开应用".localized) {
                    openExternalApp(at: launchURL)
                }
            }
            if categoryKind == .symlinks {
                if canReveal, let revealURL = item.revealURL {
                    Button("在 Finder 中显示外置目录".localized) {
                        revealURLInFinder(revealURL)
                    }
                }
                if let localEntryURL = item.localEntryURL {
                    Button("在 Finder 中显示本地入口".localized) {
                        revealURLInFinder(localEntryURL)
                    }
                }
            } else if canReveal, let revealURL = item.revealURL {
                Button("在 Finder 中显示".localized) {
                    revealURLInFinder(revealURL)
                }
            }
            if categoryKind == .retainedBackups, let deletionTarget = item.retainedDeletionTarget, canAccessTarget {
                Button("移到废纸篓".localized) {
                    startRetainedArtifactDeletion(targets: [deletionTarget], displayTitle: item.title)
                }
                .disabled(isAttentionActionBusy)
            }
            Button("复制路径".localized) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copyText, forType: .string)
            }
        }
    }

    @ViewBuilder
    private func detailItemIcon(for item: OverviewDashboardModel.DetailItem) -> some View {
        switch item.iconKind {
        case .symlink:
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(width: 22, height: 22)
                .overlay(
                    Image(systemName: "link")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                )
        case .retainedBackup:
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(width: 22, height: 22)
                .overlay(
                    Image(systemName: "archivebox")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                )
        case .app, .volume:
            PopoverAppIcon(
                image: OverviewAppIconCache.shared.icon(forDetailItem: item),
                side: 22
            )
            .saturation(item.isOnline ? 1.0 : 0.35)
            .opacity(item.isOnline ? 1.0 : 0.72)
        }
    }

    @ViewBuilder
    private func categoryActions(for category: OverviewDashboardModel.CategorySummary) -> some View {
        let uniformLabelWidth = unifiedCategoryActionLabelWidth
        switch category.kind {
        case .apps:
            Button(action: onOpenAppsTab) {
                Text("管理应用".localized)
                    .frame(minWidth: uniformLabelWidth)
            }
            .buttonStyle(.bordered)
        case .apfsVolumes:
            Button {
                openDiskUtility()
            } label: {
                Text("磁盘工具".localized)
                    .frame(minWidth: uniformLabelWidth)
            }
            .buttonStyle(.bordered)
        case .sparseImages:
            let images = category.sparseImages
            let sparseActionsBlocked = model.drive?.isOnline != true || isTargetSuppressed
            let actionDisabled = operations.isBusy || diskEjection.isWorking || isCheckingMaintenanceBlockers || sparseActionsBlocked
            HStack(spacing: 8) {
                if images.count > 1 {
                    Menu("回收空间".localized) {
                        ForEach(images) { image in
                            Button(sparseImageMenuLabel(image)) {
                                prepareCompactPrompt(for: image.compactTarget)
                            }
                        }
                    }
                    .fixedSize()
                    .disabled(actionDisabled)

                    Menu("扩容".localized) {
                        ForEach(images) { image in
                            Button(sparseImageCapacityMenuLabel(image)) {
                                prepareExpandPrompt(for: image)
                            }
                        }
                    }
                    .fixedSize()
                    .disabled(actionDisabled)

                    Menu {
                        ForEach(images) { image in
                            Button(image.displayName) {
                                NSWorkspace.shared.activateFileViewerSelecting([image.revealURL])
                            }
                        }
                    } label: {
                        Text(verbatim: "Finder")
                    }
                    .fixedSize()
                    .disabled(sparseActionsBlocked)
                } else if let single = images.first {
                    Button("回收空间".localized) {
                        prepareCompactPrompt(for: single.compactTarget)
                    }
                    .buttonStyle(.bordered)
                    .disabled(actionDisabled)

                    if single.virtualCapacityBytes != nil {
                        Button("扩容".localized) {
                            prepareExpandPrompt(for: single)
                        }
                        .buttonStyle(.bordered)
                        .disabled(actionDisabled)
                    }

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([single.revealURL])
                    } label: {
                        Text(verbatim: "Finder")
                    }
                    .buttonStyle(.bordered)
                    .disabled(sparseActionsBlocked)
                } else {
                    if let target = category.compactTarget {
                        Button("回收空间".localized) {
                            prepareCompactPrompt(for: target)
                        }
                        .buttonStyle(.bordered)
                        .disabled(actionDisabled)
                    }
                    if let url = category.revealURL {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } label: {
                            Text(verbatim: "Finder")
                        }
                        .buttonStyle(.bordered)
                        .disabled(sparseActionsBlocked)
                    }
                }
            }
        case .retainedBackups:
            let trashableTargets = category.items.compactMap(\.retainedDeletionTarget)
            let trashBlocked = isAttentionActionBusy
                || (isTargetSuppressed && trashableTargets.contains(where: {
                    if case .orphanArtifact(let url) = $0 { return url.path.hasPrefix("/Volumes/") }
                    return false
                }))
            HStack(spacing: 8) {
                if !category.retainedCleanupOperationIDs.isEmpty {
                    Button("一键清理".localized) {
                        startOneClickDataCleanup(operationIDs: category.retainedCleanupOperationIDs)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isAttentionActionBusy)
                } else if !trashableTargets.isEmpty {
                    Button("一键移到废纸篓".localized) {
                        startRetainedArtifactDeletion(targets: trashableTargets, displayTitle: nil)
                    }
                    .buttonStyle(.bordered)
                    .disabled(trashBlocked)
                }
                if category.hasManageableDataRetainedCopies {
                    Button("管理旧副本".localized) { activeSheet = .pendingRecovery }
                        .buttonStyle(.bordered)
                } else {
                    let isExpanded = (forcedExpandedCategories ?? expandedCategories).contains(category.kind)
                    Button(isExpanded ? "收起".localized : "查看详情".localized) {
                        withAnimation(overviewAnimation) {
                            if isExpanded {
                                expandedCategories.remove(category.kind)
                            } else {
                                expandedCategories.insert(category.kind)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .updateBackups:
            let backupActionsBlocked = model.drive?.isOnline != true || isTargetSuppressed
            Button {
                startShipItBackupCleanup(receiptKeys: category.retainedUpdateBackupKeys)
            } label: {
                Text("一键清理".localized)
                    .frame(minWidth: uniformLabelWidth)
            }
            .buttonStyle(.bordered)
            .disabled(isAttentionActionBusy || backupActionsBlocked || category.retainedUpdateBackupKeys.isEmpty)
        case .symlinks:
            Button(action: onOpenDataDirsTab) {
                Text("管理数据".localized)
                    .frame(minWidth: uniformLabelWidth)
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - Sparse Image Per-Bundle Row & Maintenance Flows

    private func sparseImageMenuLabel(_ image: OverviewDashboardModel.SparseImageActionItem) -> String {
        guard image.bandsBytes > 0 else { return image.displayName }
        return "\(image.displayName) · \(LocalizedByteCountFormatter.string(fromByteCount: image.bandsBytes))"
    }

    private func sparseImageCapacityMenuLabel(_ image: OverviewDashboardModel.SparseImageActionItem) -> String {
        guard let ceiling = image.virtualCapacityBytes, ceiling > 0 else { return image.displayName }
        let usedText = LocalizedByteCountFormatter.string(fromByteCount: image.usedBytesForCeiling)
        let ceilingText = LocalizedByteCountFormatter.string(fromByteCount: ceiling)
        return "\(image.displayName) · \(usedText) / \(ceilingText)"
    }

    private func sparseImageEntryRow(_ image: OverviewDashboardModel.SparseImageActionItem) -> some View {
        let sparseActionsBlocked = model.drive?.isOnline != true || isTargetSuppressed
        let actionDisabled = operations.isBusy || diskEjection.isWorking || isCheckingMaintenanceBlockers || sparseActionsBlocked
        let sizeDetail: String = {
            let physical = LocalizedByteCountFormatter.string(fromByteCount: image.bandsBytes)
            if let ceiling = image.virtualCapacityBytes, ceiling > 0 {
                let ceilingText = LocalizedByteCountFormatter.string(fromByteCount: ceiling)
                return String(format: "实占 %@ · 虚拟上限 %@".localized, physical, ceilingText)
            }
            return String(format: "实占 %@".localized, physical)
        }()

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: image.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if image.isEncrypted {
                        monochromeBadge("加密".localized)
                    }
                    if image.isNearCapacityCeiling {
                        monochromeBadge("接近上限".localized)
                    }
                }
                Text(sizeDetail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(image.isNearCapacityCeiling ? Color.orange : .secondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Button("回收空间".localized) {
                    prepareCompactPrompt(for: image.compactTarget)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(actionDisabled)

                if image.virtualCapacityBytes != nil {
                    Button("扩容".localized) {
                        prepareExpandPrompt(for: image)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(actionDisabled)
                }

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([image.revealURL])
                } label: {
                    Text(verbatim: "Finder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(sparseActionsBlocked)
            }
            .fixedSize()
        }
    }

    private func prepareCompactPrompt(for target: ManualSparseCompactService.Target) {
        guard !isCheckingMaintenanceBlockers else { return }
        isCheckingMaintenanceBlockers = true
        let service = ManualSparseCompactService()
        Task {
            defer { isCheckingMaintenanceBlockers = false }
            let blockers = await service.inspectBlockingApps(for: target)
            guard !Task.isCancelled else { return }
            activeSheet = .compact(CompactPrompt(target: target, blockingApps: blockers))
        }
    }

    private func prepareExpandPrompt(for image: OverviewDashboardModel.SparseImageActionItem) {
        guard !isCheckingMaintenanceBlockers else { return }
        isCheckingMaintenanceBlockers = true
        let service = ManualSparseCompactService()
        let recommended = image.recommendedExpandedGiB
            ?? SparseBundleCommandSet.recommendedExpandedCapacityGiB(currentCapacityBytes: image.virtualCapacityBytes ?? 0)
        Task {
            defer { isCheckingMaintenanceBlockers = false }
            let blockers = await service.inspectBlockingApps(for: image.compactTarget)
            guard !Task.isCancelled else { return }
            activeSheet = .expand(ExpandPrompt(
                image: image,
                initialCapacityGiB: recommended,
                blockingApps: blockers
            ))
        }
    }

    private func unlockAPFSVolumes(
        _ records: [ContainerMountRecord],
        credentials: APFSVolumeEncryption.Credentials
    ) async throws {
        let inspection = try ContainerMountStore.shared.recordsForInspection()
        if let error = inspection.validationError { throw error }
        let knownUUIDs = Set(
            (inspection.mounts + inspection.transfers.compactMap(\.recoveryMountRecord))
                .map { $0.volumeUUID.uppercased() }
        )
        let candidateUUIDs = records
            .map(\.volumeUUID)
            .filter { knownUUIDs.contains($0.uppercased()) }
        guard !candidateUUIDs.isEmpty else {
            activeSheet = nil
            triggerModelRefresh()
            return
        }
        let disk = DiskUtility()
        let unlocked = try await APFSVolumeEncryption.unlockMatchingVolumes(
            volumeUUIDs: candidateUUIDs,
            credentials: credentials,
            fetchInfo: { try? await disk.volumeInfo(for: $0) },
            unlock: { try await disk.unlockVolume($0, passphrase: $1) },
            verify: { try await disk.verifyPassphrase($0, passphrase: $1) }
        )
        for uuid in unlocked {
            try? ContainerMountStore.shared.setRemountIntervention(volumeUUID: uuid, reason: nil)
        }
        activeSheet = nil
        model.beginManualReconnectWatch(for: externalDriveURL)
        onRefreshAll()
        triggerModelRefresh()
    }

    private func presentPassphraseUnlock(for record: ContainerMountRecord) {
        SparseBundleRecoveryAdvisor.presentPassphraseSheet(purpose: .unlock) { result in
            guard case .passphrase(let passphrase) = result else { return }
            do {
                try SparseBundleEncryptionService.shared.savePassphrase(
                    passphrase,
                    forVolumeUUID: record.volumeUUID,
                    saveToKeychain: true
                )
                try? ContainerMountStore.shared.setRemountIntervention(volumeUUID: record.volumeUUID, reason: nil)
                model.beginManualReconnectWatch(for: externalDriveURL)
                onRefreshAll()
                triggerModelRefresh()
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }

    private func startSparseRepair(_ record: ContainerMountRecord) {
        activeSheet = nil
        let targetPath = record.imagePath ?? record.mountPointPath
        let resources = MigrationResources(
            paths: [URL(fileURLWithPath: targetPath)],
            keys: ["all-file-operations"]
        )
        let title = String(
            format: "修复数据镜像「%@」".localized,
            record.mountPointURL.lastPathComponent
        )
        let dashboardModel = model
        MigrationTaskCenter.shared.submit(
            title: title,
            category: .directories,
            resources: resources,
            operation: { _ in
                let store = ContainerMountStore.shared
                let report = try await SparseBundleRecoveryAdvisor.repair(
                    record: record,
                    engine: SparseBundleBackend(store: store, disk: DiskUtility()),
                    store: store,
                    passphraseProvider: SparseBundleEncryptionService.shared
                )
                guard report.status == .clean else {
                    throw DataOperationSafety.Failure.inspection(
                        SparseBundleRecoveryAdvisor.advice(for: report).message
                    )
                }
                try? store.setRemountIntervention(volumeUUID: record.volumeUUID, reason: nil)
                let notice = SparseBundleRecoveryAdvisor.advice(for: report).message
                await MainActor.run {
                    dashboardModel.statusNotice = notice
                }
                return nil
            },
            completion: {
                model.beginManualReconnectWatch(for: externalDriveURL)
                onRefreshAll()
                triggerModelRefresh()
            }
        )
    }

    private func startCompact(_ prompt: CompactPrompt) {
        guard !isQuittingAppsForCompact else { return }
        let service = ManualSparseCompactService()
        let target = prompt.target
        let blockingApps = prompt.blockingApps

        isQuittingAppsForCompact = true
        Task {
            defer { isQuittingAppsForCompact = false }
            if !blockingApps.isEmpty {
                do {
                    try await service.requestGracefulQuit(for: blockingApps)
                } catch {
                    activeSheet = nil
                    model.errorMessage = error.localizedDescription
                    return
                }
            }
            activeSheet = nil
            let resources = MigrationResources(
                paths: [URL(fileURLWithPath: target.imagePath)],
                keys: ["all-file-operations"]
            )
            let title = String(format: "回收空间 · %@".localized, target.displayName)
            let dashboardModel = model
            MigrationTaskCenter.shared.submit(
                title: title,
                category: .directories,
                resources: resources,
                operation: { progress in
                    let outcome = try await service.compact(target, progress: progress)
                    let notice: String
                    if outcome.reclaimedBytes > 0 {
                        notice = String(
                            format: "已回收 %@ 空间，相关数据卷已自动挂回".localized,
                            LocalizedByteCountFormatter.string(fromByteCount: outcome.reclaimedBytes)
                        )
                    } else {
                        notice = "稀疏磁盘映像整理完成，相关数据卷已自动挂回".localized
                    }
                    await MainActor.run {
                        dashboardModel.statusNotice = notice
                    }
                    return nil
                },
                completion: {
                    triggerModelRefresh()
                }
            )
        }
    }

    private func startExpand(_ prompt: ExpandPrompt, newCapacityGiB: Int) {
        guard !isQuittingAppsForCompact else { return }
        let service = ManualSparseCompactService()
        let target = prompt.image.compactTarget
        let blockingApps = prompt.blockingApps

        isQuittingAppsForCompact = true
        Task {
            defer { isQuittingAppsForCompact = false }
            if !blockingApps.isEmpty {
                do {
                    try await service.requestGracefulQuit(for: blockingApps)
                } catch {
                    activeSheet = nil
                    model.errorMessage = error.localizedDescription
                    return
                }
            }
            activeSheet = nil
            let resources = MigrationResources(
                paths: [URL(fileURLWithPath: target.imagePath)],
                keys: ["all-file-operations"]
            )
            let title = String(format: "扩大上限 · %@".localized, target.displayName)
            let dashboardModel = model
            MigrationTaskCenter.shared.submit(
                title: title,
                category: .directories,
                resources: resources,
                operation: { progress in
                    let outcome = try await service.expand(
                        target,
                        newCapacityGiB: newCapacityGiB,
                        progress: progress
                    )
                    let notice = String(
                        format: "容量上限已扩大至 %@，相关数据卷已自动挂回".localized,
                        LocalizedByteCountFormatter.string(fromByteCount: outcome.afterCapacityBytes)
                    )
                    await MainActor.run {
                        dashboardModel.statusNotice = notice
                    }
                    return nil
                },
                completion: {
                    triggerModelRefresh()
                }
            )
        }
    }

    private func presentLeftoverDeleteWarning(for items: [LeftoverDataVolumeItem]) {
        guard !items.isEmpty else { return }
        activeSheet = nil
        DispatchQueue.main.async {
            leftoverDeleteRequest = Self.makeLeftoverDeleteWarningRequest(
                for: items,
                onCancel: {
                    DispatchQueue.main.async {
                        if activeSheet == nil && !model.leftoverVolumes.isEmpty {
                            activeSheet = .leftoverVolumes
                        }
                    }
                },
                onConfirm: {
                    startDeletingLeftoverVolumes(items)
                }
            )
        }
    }

    static func makeLeftoverDeleteWarningRequest(
        for items: [LeftoverDataVolumeItem],
        onCancel: @escaping () -> Void = {},
        onConfirm: @escaping () -> Void = {}
    ) -> WarningSheetRequest {
        let title = items.count == 1
            ? "永久删除遗留数据卷？".localized
            : "永久删除 %d 个遗留数据卷？".localizedFormat(items.count)

        let totalSizeBytes = items.compactMap(\.sizeBytes).reduce(0, +)
        var bullets: [WarningBullet] = []
        for item in items.prefix(3) {
            let sizePart = item.formattedSize.map { " (\($0))" } ?? ""
            let line = "\(item.displayAppName) · \(item.record.volumeName)\(sizePart)\n\(item.shortMountPointPath)"
            bullets.append(WarningBullet("externaldrive.badge.xmark", line))
        }
        if items.count > 3 {
            if totalSizeBytes > 0 {
                let totalText = LocalizedByteCountFormatter.string(fromByteCount: totalSizeBytes)
                bullets.append(WarningBullet(
                    "ellipsis.circle",
                    "共 %d 个遗留数据卷，合计约 %@".localizedFormat(items.count, totalText)
                ))
            } else {
                bullets.append(WarningBullet(
                    "ellipsis.circle",
                    "共 %d 个遗留数据卷".localizedFormat(items.count)
                ))
            }
        }
        bullets.append(WarningBullet(
            "trash.slash.fill",
            "不会将数据迁回本机；外置卷与其中全部数据将立即永久销毁，删完后没有任何备份也无法恢复。".localized
        ))
        bullets.append(WarningBullet(
            "checklist",
            "同时清理 AppPorts 挂载记录、外置快捷方式与自动挂载配置；若本地路径仍有残余文件不会被删除。".localized
        ))

        return WarningSheetRequest(
            title: title,
            icon: "exclamationmark.triangle.fill",
            tint: .red,
            intro: "删完就没有了！请确认你不再需要以下遗留数据卷中的任何历史数据：".localized,
            bullets: bullets,
            acknowledgementTitle: "我已了解数据将被永久删除且无法恢复".localized,
            cancelTitle: "取消".localized,
            onCancel: onCancel,
            actions: [
                WarningAction(
                    "永久删除".localized,
                    style: .destructive,
                    isDefault: false,
                    requiresAcknowledgement: true,
                    handler: onConfirm
                )
            ]
        )
    }

    private func startDeletingLeftoverVolumes(_ items: [LeftoverDataVolumeItem]) {
        guard !items.isEmpty else { return }
        Task { @MainActor in
            let safety = DataOperationSafety()
            for item in items where DiskUtility.isMountPoint(item.record.mountPointURL) {
                do {
                    let writers = try await safety.detectWriterProcessesForOperation(at: item.record.mountPointURL)
                    if !writers.isEmpty {
                        let allowed = await WriterInterventionPanel.shared.present(
                            targetPath: item.record.mountPointPath,
                            processes: writers
                        )
                        guard allowed else { return }
                    }
                } catch {
                    model.errorMessage = "无法检查目录是否被占用，已停止操作：".localized + item.record.mountPointPath
                    return
                }
            }

            let paths = items.flatMap { item -> [URL] in
                var urls = [item.record.mountPointURL, URL(fileURLWithPath: item.record.externalRootPath)]
                if let imagePath = item.record.imagePath {
                    urls.append(URL(fileURLWithPath: imagePath))
                }
                return urls
            }
            let resources = MigrationResources(paths: paths, keys: ["all-file-operations"])
            let title = items.count == 1
                ? String(format: "删除遗留数据卷 · %@".localized, items[0].displayAppName)
                : "删除 %d 个遗留数据卷".localizedFormat(items.count)

            let successMessage = items.count == 1
                ? String(format: "已永久删除「%@」的遗留数据卷".localized, items[0].displayAppName)
                : "已永久删除 %d 个遗留数据卷".localizedFormat(items.count)

            let dashboardModel = model
            MigrationTaskCenter.shared.submit(
                title: title,
                category: .directories,
                resources: resources,
                operation: { progress in
                    let migrator = BackingEngineWiring.migrator()
                    for (index, item) in items.enumerated() {
                        progress.update(FileCopier.Progress(
                            copiedBytes: Int64(index),
                            totalBytes: Int64(items.count),
                            currentFile: String(
                                format: "正在删除「%@」(%d/%d)…".localized,
                                item.displayAppName,
                                index + 1,
                                items.count
                            ),
                            showsByteProgress: false,
                            stage: .cleaning
                        ))
                        try await migrator.deleteLeftoverVolume(record: item.record)
                    }
                    await MainActor.run {
                        dashboardModel.statusNotice = successMessage
                    }
                    return nil
                },
                completion: {
                    onRefreshAll()
                    triggerModelRefresh(immediateOnSwitch: true)
                }
            )
        }
    }

    private func openDiskUtility() {
        let appURL = URL(fileURLWithPath: "/System/Applications/Utilities/Disk Utility.app")
        NSWorkspace.shared.openApplication(
            at: appURL,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            if let error {
                Task { @MainActor in
                    AppLogger.shared.logError("打开磁盘工具失败", error: error)
                }
            }
        }
    }

    private func iconName(for kind: OverviewDashboardModel.CategoryKind) -> String {
        switch kind {
        case .apps: return "square.grid.2x2"
        case .apfsVolumes: return "cylinder"
        case .sparseImages: return "square.3.layers.3d"
        case .retainedBackups: return "archivebox"
        case .updateBackups: return "clock.arrow.circlepath"
        case .symlinks: return "link"
        }
    }

    private func iconTile(systemName: String) -> some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.primary.opacity(0.055))
            .frame(width: 36, height: 36)
            .overlay(
                Image(systemName: systemName)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
            )
    }

    private func monochromeBadge(_ text: String) -> some View {
        OverviewMonochromeBadge(text: text)
    }
}

private struct OverviewMonochromeBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
    }
}

// MARK: - Confirmation Sheets for Manual Compact, Expand, and Repair

struct SparseCompactConfirmationSheet: View {
    let imageName: String
    let blockingApps: [OverviewDashboardModel.ActiveExternalApp]
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(blockingApps.isEmpty ? "确认回收映像空间".localized : "需要先关闭相关应用再回收空间".localized)
                    .font(.system(size: 15, weight: .semibold))
                Text(
                    blockingApps.isEmpty
                        ? String(format: "整理「%@」期间会暂时卸载映像内的数据卷，完成后自动重新挂载。整理期间请不要打开相关应用。".localized, imageName)
                        : "回收空间会暂时卸载该映像内的数据卷，整理完成后会自动挂回。请先退出以下正在运行的应用或进程（不会强制结束未保存工作）：".localized
                )
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if !blockingApps.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(blockingApps.enumerated()), id: \.element.id) { idx, app in
                        if idx > 0 { Divider() }
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: app.name)
                                    .font(.system(size: 13, weight: .medium))
                                Text(app.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(app.isBackgroundProcess ? "后台进程".localized : "运行中".localized)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    }
                }
                .background(Color.primary.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }

            HStack {
                Spacer()
                Button("取消".localized, action: onCancel)
                    .buttonStyle(.bordered)
                    .disabled(isSubmitting)
                Button(blockingApps.isEmpty ? "开始回收".localized : "退出应用并回收".localized, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(isSubmitting)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

struct SparseExpandConfirmationSheet: View {
    let imageName: String
    let currentCapacityBytes: Int64
    let recommendedCapacityGiB: Int
    let blockingApps: [OverviewDashboardModel.ActiveExternalApp]
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onConfirm: (Int) -> Void

    @State private var targetGiBText: String
    @State private var validationMessage: String?

    init(
        imageName: String,
        currentCapacityBytes: Int64,
        recommendedCapacityGiB: Int,
        blockingApps: [OverviewDashboardModel.ActiveExternalApp],
        isSubmitting: Bool,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (Int) -> Void
    ) {
        self.imageName = imageName
        self.currentCapacityBytes = currentCapacityBytes
        self.recommendedCapacityGiB = recommendedCapacityGiB
        self.blockingApps = blockingApps
        self.isSubmitting = isSubmitting
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        _targetGiBText = State(initialValue: String(recommendedCapacityGiB))
    }

    private var currentCapacityGiB: Int {
        Int((Double(max(0, currentCapacityBytes)) / 1_073_741_824.0).rounded(.up))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("扩大稀疏映像容量上限".localized)
                    .font(.system(size: 15, weight: .semibold))
                Text(
                    String(
                        format: "扩大「%@」的虚拟上限不会立刻占用额外磁盘空间，仍按实际写入增长；扩容期间会暂时卸载映像内的数据卷，完成后自动挂回。".localized,
                        imageName
                    )
                )
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前上限".localized)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text(verbatim: "\(currentCapacityGiB) GiB")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                }
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("新的上限（GiB）".localized)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField("GiB", text: $targetGiBText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                }
            }

            if let validationMessage {
                Text(validationMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
            }

            if !blockingApps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("扩容前将先优雅退出以下占用中的程序（不会强杀未保存工作）：".localized)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(blockingApps.enumerated()), id: \.element.id) { idx, app in
                            if idx > 0 { Divider() }
                            HStack(spacing: 10) {
                                Text(verbatim: app.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                Spacer()
                                Text(app.isBackgroundProcess ? "后台进程".localized : "运行中".localized)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                        }
                    }
                    .background(Color.primary.opacity(0.035))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            HStack {
                Spacer()
                Button("取消".localized, action: onCancel)
                    .buttonStyle(.bordered)
                    .disabled(isSubmitting)
                Button(blockingApps.isEmpty ? "开始扩容".localized : "退出应用并扩容".localized) {
                    guard let value = Int(targetGiBText.trimmingCharacters(in: .whitespacesAndNewlines)),
                          value > currentCapacityGiB,
                          value <= 65536 else {
                        validationMessage = String(
                            format: "请输入大于 %d 且不超过 65536 的整数（GiB）。".localized,
                            currentCapacityGiB
                        )
                        return
                    }
                    validationMessage = nil
                    onConfirm(value)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting)
            }
        }
        .foregroundStyle(.primary)
        .padding(20)
        .frame(width: 440)
    }
}

struct SparseRepairConfirmationSheet: View {
    let record: ContainerMountRecord
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var imageName: String {
        record.imagePath.map { URL(fileURLWithPath: $0).lastPathComponent }
            ?? record.mountPointURL.lastPathComponent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("修复数据镜像".localized)
                    .font(.system(size: 15, weight: .semibold))
                Text(
                    String(
                        format: "完整性检查未通过，已阻止挂载「%@」。建议先备份外部存储上的镜像文件再执行修复。修复期间目录保持离线，请先结束正在使用它的应用。".localized,
                        imageName
                    )
                )
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("取消".localized, action: onCancel)
                    .buttonStyle(.bordered)
                Button("修复数据镜像".localized, action: onConfirm)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

// MARK: - Drive Status Bar Pieces

private struct BreathingStatusDot: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isGlowing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(isGlowing ? 0.32 : 0.10))
                .frame(width: isGlowing ? 14 : 8, height: isGlowing ? 14 : 8)
                .blur(radius: 1.5)
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
        }
        .frame(width: 14, height: 14)
        .onAppear { syncGlow() }
        .onChange(of: reduceMotion) { _ in syncGlow() }
        .accessibilityHidden(true)
    }

    private func syncGlow() {
        if reduceMotion {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { isGlowing = false }
        } else {
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { isGlowing = true }
        }
    }
}

private struct PopoverAppIcon: View {
    let image: NSImage
    let side: CGFloat

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
    }
}

private struct ReconnectVolumesPopover: View {
    @ObservedObject var model: OverviewDashboardModel

    private enum VolumeStatus {
        case mounted, mounting, waiting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let progress = model.reconnectProgress {
                HStack(alignment: .firstTextBaseline) {
                    Text("正在接回数据卷".localized)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 12)
                    Text(verbatim: "\(progress.mountedCount) / \(progress.totalCount)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Divider()
                let rows = VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(progress.volumes.enumerated()), id: \.offset) { index, volume in
                        if index > 0 { Divider() }
                        row(volume, status: status(of: volume, in: progress))
                    }
                }
                if progress.volumes.count > 6 {
                    ScrollView { rows }
                        .frame(height: 280)
                } else {
                    rows
                }
            }
        }
        .padding(14)
        .frame(width: 400)
    }

    private func status(of volume: OverviewDashboardModel.OfflineVolumeEntry, in progress: OverviewDashboardModel.ReconnectProgress) -> VolumeStatus {
        if volume.isMounted { return .mounted }
        if let activeID = progress.currentMountingVolumeID {
            return activeID == volume.id ? .mounting : .waiting
        }
        if let name = progress.currentMountingName,
           name == volume.directoryName
            || name == volume.appName
            || name == (volume.appName.hasSuffix(".app") ? String(volume.appName.dropLast(4)) : volume.appName)
            || name == volume.mountPointPath {
            return .mounting
        }
        return .waiting
    }

    private func row(_ volume: OverviewDashboardModel.OfflineVolumeEntry, status: VolumeStatus) -> some View {
        HStack(spacing: 10) {
            PopoverAppIcon(image: OverviewAppIconCache.shared.icon(forVolume: volume), side: 20)
            Text(verbatim: "\(volume.appName) · \(volume.directoryName)")
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Text((volume.mountPointPath as NSString).abbreviatingWithTildeInPath)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            statusLabel(status)
        }
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private func statusLabel(_ status: VolumeStatus) -> some View {
        switch status {
        case .mounted:
            Label("已接回".localized, systemImage: "checkmark.circle.fill")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.green)
                .labelStyle(.titleAndIcon)
        case .mounting:
            HStack(spacing: 5) {
                Circle().fill(Color.yellow).frame(width: 6, height: 6)
                Text("挂载中…".localized)
                    .foregroundStyle(.primary)
            }
            .font(.system(size: 11.5, weight: .medium))
        case .waiting:
            Text("等待中".localized)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }
}

private struct OverviewMarqueeText: View {
    let text: String
    let font: Font
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var containerWidth: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var isScrolling = false

    private let gap: CGFloat = 32
    private let speedPointsPerSecond: Double = 30
    private let pauseDurationNanoseconds: UInt64 = 1_200_000_000

    private struct ContainerWidthKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = nextValue()
        }
    }

    private struct TextWidthKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = nextValue()
        }
    }

    private var shouldScroll: Bool {
        !reduceMotion && containerWidth > 0 && textWidth > containerWidth + 2
    }

    private var scrollTaskID: String {
        "\(text)|\(shouldScroll)|\(Int(textWidth.rounded()))|\(Int(containerWidth.rounded()))"
    }

    var body: some View {
        Text(verbatim: text)
            .font(font)
            .lineLimit(1)
            .opacity(0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: ContainerWidthKey.self, value: proxy.size.width)
                }
            )
            .background(
                Text(verbatim: text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .hidden()
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: TextWidthKey.self, value: proxy.size.width)
                        }
                    )
            )
            .overlay(alignment: .leading) {
                if shouldScroll {
                    HStack(spacing: gap) {
                        marqueeLabel
                        marqueeLabel
                    }
                    .offset(x: offset)
                    .frame(width: containerWidth, alignment: .leading)
                    .clipped()
                    .mask(edgeFadeMask)
                } else {
                    Text(verbatim: text)
                        .font(font)
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .onPreferenceChange(ContainerWidthKey.self) { width in
                if abs(width - containerWidth) > 0.5 {
                    containerWidth = width
                }
            }
            .onPreferenceChange(TextWidthKey.self) { width in
                if abs(width - textWidth) > 0.5 {
                    textWidth = width
                }
            }
            .task(id: scrollTaskID) {
                resetOffsetImmediately()
                guard shouldScroll else { return }
                let distance = textWidth + gap
                let duration = max(2.0, Double(distance) / speedPointsPerSecond)
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: pauseDurationNanoseconds)
                    guard !Task.isCancelled else { break }
                    isScrolling = true
                    withAnimation(.linear(duration: duration)) {
                        offset = -distance
                    }
                    try? await Task.sleep(nanoseconds: UInt64((duration + 0.05) * 1_000_000_000))
                    guard !Task.isCancelled else { break }
                    resetOffsetImmediately()
                }
            }
            .help(text)
    }

    private var marqueeLabel: some View {
        Text(verbatim: text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var edgeFadeMask: some View {
        let leadingFraction = isScrolling && containerWidth > 0 ? min(0.08, 8 / containerWidth) : 0
        let trailingFraction = containerWidth > 0 ? max(0.84, 1 - 14 / containerWidth) : 1
        return LinearGradient(
            stops: [
                .init(color: isScrolling ? .clear : .black, location: 0),
                .init(color: .black, location: leadingFraction),
                .init(color: .black, location: trailingFraction),
                .init(color: .clear, location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private func resetOffsetImmediately() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            offset = 0
            isScrolling = false
        }
    }
}

private struct ActiveExternalAppsPopover: View {
    @ObservedObject var model: OverviewDashboardModel

    var body: some View {
        let apps = model.activeExternalApps
        let volumes = model.mountedVolumes

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                HStack(spacing: 7) {
                    BreathingStatusDot(color: .green)
                    Text(headerTitle(appCount: apps.count, volumeCount: volumes.count))
                        .font(.system(size: 13, weight: .semibold))
                }
                Spacer(minLength: 12)
                if !apps.isEmpty {
                    Text("退出不会强制关闭未保存文件".localized)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else if !volumes.isEmpty {
                    Text("%d 项".localizedFormat(volumes.count))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            let contentStack = VStack(alignment: .leading, spacing: 12) {
                if !apps.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        if !volumes.isEmpty {
                            sectionHeader("活跃应用".localized, countText: "%d 个".localizedFormat(apps.count))
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            let firstPID = apps.first?.pid
                            ForEach(apps) { app in
                                VStack(alignment: .leading, spacing: 0) {
                                    if app.pid != firstPID { Divider() }
                                    appRow(app)
                                }
                                .transition(.opacity)
                            }
                        }
                        .animation(.easeInOut(duration: 0.2), value: apps.map(\.pid))
                    }
                }

                if !volumes.isEmpty {
                    if !apps.isEmpty { Divider() }
                    VStack(alignment: .leading, spacing: 6) {
                        if !apps.isEmpty {
                            sectionHeader("在线数据卷".localized, countText: "%d 项".localizedFormat(volumes.count))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(volumes.enumerated()), id: \.offset) { _, volume in
                                volumeRow(volume)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            let estimatedHeight = apps.count * 48 + volumes.count * 44 + (!apps.isEmpty && !volumes.isEmpty ? 48 : 0)
            if estimatedHeight > 380 {
                ScrollView { contentStack }
                    .frame(height: 380)
            } else {
                contentStack
            }
        }
        .padding(14)
        .frame(width: 440)
    }

    private func headerTitle(appCount: Int, volumeCount: Int) -> String {
        if appCount > 0, volumeCount > 0 {
            return "正在使用外置内容".localized
        }
        if appCount > 0 {
            return String(format: "正在使用外置内容（%d）".localized, appCount)
        }
        return "在线数据卷".localized
    }

    private func sectionHeader(_ title: String, countText: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            Text(countText)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func appRow(_ app: OverviewDashboardModel.ActiveExternalApp) -> some View {
        HStack(spacing: 10) {
            PopoverAppIcon(image: OverviewAppIconCache.shared.icon(forRunningApp: app), side: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: app.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                OverviewMarqueeText(
                    text: app.detail,
                    font: .system(size: 11.5),
                    color: .secondary
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("退出".localized) { model.quitSingleApp(app) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.vertical, 6)
    }

    private func volumeRow(_ volume: OverviewDashboardModel.OfflineVolumeEntry) -> some View {
        HStack(spacing: 10) {
            PopoverAppIcon(image: OverviewAppIconCache.shared.icon(forVolume: volume), side: 24)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    OverviewMarqueeText(
                        text: "\(volume.appName) · \(volume.directoryName)",
                        font: .system(size: 12, weight: .medium),
                        color: .primary
                    )
                }
                OverviewMarqueeText(
                    text: (volume.mountPointPath as NSString).abbreviatingWithTildeInPath,
                    font: .system(size: 11),
                    color: .secondary
                )
                .padding(.leading, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            OverviewMonochromeBadge(text: volume.engineLabel)
        }
        .padding(.vertical, 4)
    }
}

private struct OfflineContentPopover: View {
    @ObservedObject var model: OverviewDashboardModel
    let isNetworkShare: Bool

    private let appGridColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 5)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("暂不可用的外置内容".localized)
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 12)
                Text(isNetworkShare ? "恢复网络后可重新挂载".localized : "插回外置盘后自动恢复".localized)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            let contentStack = VStack(alignment: .leading, spacing: 14) {
                if !model.offlineApps.isEmpty {
                    sectionHeader("外置应用".localized, countText: "%d 个".localizedFormat(model.offlineApps.count))
                    LazyVGrid(columns: appGridColumns, alignment: .leading, spacing: 12) {
                        ForEach(Array(model.offlineApps.enumerated()), id: \.offset) { _, app in
                            appCell(app)
                        }
                    }
                }
                if !model.offlineVolumes.isEmpty {
                    if !model.offlineApps.isEmpty { Divider() }
                    sectionHeader("数据卷".localized, countText: "%d 项".localizedFormat(model.offlineVolumes.count))
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(model.offlineVolumes.enumerated()), id: \.offset) { _, volume in
                            volumeRow(volume)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            let estimatedRows = (model.offlineApps.count + 4) / 5
            let needsScroll = estimatedRows * 68 + model.offlineVolumes.count * 44 > 380
            if needsScroll {
                ScrollView { contentStack }
                    .frame(height: 380)
            } else {
                contentStack
            }
        }
        .padding(14)
        .frame(width: 440)
    }

    private func sectionHeader(_ title: String, countText: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            Text(countText)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func appCell(_ app: OverviewDashboardModel.OfflineAppEntry) -> some View {
        VStack(spacing: 5) {
            PopoverAppIcon(image: OverviewAppIconCache.shared.offlineIcon(for: app), side: 38)
                .saturation(0.35)
            Text(verbatim: app.name)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity)
        .help(app.name)
    }

    private func volumeRow(_ volume: OverviewDashboardModel.OfflineVolumeEntry) -> some View {
        HStack(spacing: 10) {
            PopoverAppIcon(image: OverviewAppIconCache.shared.icon(forVolume: volume), side: 24)
                .saturation(0.5)
            VStack(alignment: .leading, spacing: 1) {
                OverviewMarqueeText(
                    text: "\(volume.appName) · \(volume.directoryName)",
                    font: .system(size: 12, weight: .medium),
                    color: .primary
                )
                OverviewMarqueeText(
                    text: (volume.mountPointPath as NSString).abbreviatingWithTildeInPath,
                    font: .system(size: 11),
                    color: .secondary
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            OverviewMonochromeBadge(text: volume.engineLabel)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Confirmation Sheet for Safe Ejection

struct EjectGracefulQuitConfirmationSheet: View {
    let apps: [OverviewDashboardModel.ActiveExternalApp]
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("拔盘前需要先退出应用".localized)
                    .font(.system(size: 15, weight: .semibold))
                Text("以下应用正在使用外置盘上的内容。退出不会强制关闭未保存的工作，全部退出后将立即拔盘。".localized)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            let listRows = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(apps.enumerated()), id: \.offset) { idx, app in
                    if idx > 0 { Divider() }
                    HStack(spacing: 10) {
                        PopoverAppIcon(image: OverviewAppIconCache.shared.icon(forRunningApp: app), side: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: app.name)
                                .font(.system(size: 13, weight: .medium))
                            OverviewMarqueeText(
                                text: app.detail,
                                font: .system(size: 11.5),
                                color: .secondary
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text("运行中".localized)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
            Group {
                if apps.count > 4 {
                    ScrollView { listRows }
                        .frame(height: 220)
                } else {
                    listRows
                }
            }
            .background(Color.primary.opacity(0.035))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

            HStack {
                if isSubmitting {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("取消".localized, action: onCancel)
                    .buttonStyle(.bordered)
                    .disabled(isSubmitting)
                Button("退出应用并拔盘".localized, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(isSubmitting)
                    .demoPointerTarget("eject-confirm-btn")
            }
        }
        .foregroundStyle(.primary)
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Inline Active Task Banner

@MainActor
private struct OverviewInlineActiveTaskBanner: View {
    @ObservedObject var job: MigrationJob
    let queuedExtrasCount: Int
    let onOpenTasksTab: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let fraction = min(1, max(0, job.fraction))
            let percentText = fraction.formatted(
                .percent.precision(.fractionLength(0)).locale(LanguageManager.shared.formattingLocale)
            )
            HStack(alignment: .center, spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 32, height: 32)
                    .overlay(
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    )

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: job.displayTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if queuedExtrasCount > 0 {
                            OverviewMonochromeBadge(
                                text: String(format: "+%d 项排队".localized, queuedExtrasCount)
                            )
                        }
                        Spacer(minLength: 8)
                        Text(job.status == .queued ? job.stateTitle : percentText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(width: max(fraction > 0 ? 4 : 0, proxy.size.width * fraction))
                        }
                    }
                    .frame(height: 4.5)
                }

                Button("查看任务".localized, action: onOpenTasksTab)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(AppSurfaceColors.content, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 1)
            )
        }
    }
}

// MARK: - Drive Details Popover

@MainActor
private struct DriveDetailsPopover: View {
    let drive: OverviewDashboardModel.DriveSnapshot
    let driveURL: URL
    let volumeUUID: String?
    let breakdown: OverviewDashboardModel.StorageBreakdown?
    let categories: [OverviewDashboardModel.CategorySummary]
    let appStoreState: AppStoreExternalInstallSettings.State
    let appStoreTargetEligible: Bool
    let hasSearchExclusionLibrary: Bool?
    let isSuppressed: Bool
    let onOpenSettings: () -> Void
    let onOpenSearchExclusion: () -> Void

    @State private var copiedUUID = false

    private var driveDisplayName: String {
        let rootName = URL(fileURLWithPath: drive.displayPath).lastPathComponent
        return rootName.isEmpty ? driveURL.lastPathComponent : rootName
    }

    private var backingModeDescription: String {
        if drive.legacyImageRecord != nil {
            return "兼容复用旧版应用库映像".localized
        }
        if drive.isNetworkShare || drive.fileSystem?.isNetworkFileSystem == true {
            return "网络共享自动采用 64 MiB 稀疏磁盘映像".localized
        }
        if drive.fileSystem == .apfs {
            return "原生 APFS 子卷直挂（性能无损）".localized
        }
        return "自动采用 64 MiB 稀疏磁盘映像免格盘挂载".localized
    }

    private var assetSummaryText: String {
        let appCount = categories.first(where: { $0.kind == .apps })?.count ?? 0
        let apfsCount = categories.first(where: { $0.kind == .apfsVolumes })?.count ?? 0
        let sparseCount = categories.first(where: { $0.kind == .sparseImages })?.count ?? 0
        let linkCount = categories.first(where: { $0.kind == .symlinks })?.count ?? 0
        var parts: [String] = []
        if appCount > 0 { parts.append("%d 应用".localizedFormat(appCount)) }
        if apfsCount > 0 { parts.append("%d 数据卷".localizedFormat(apfsCount)) }
        if sparseCount > 0 { parts.append("%d 映像卷".localizedFormat(sparseCount)) }
        if linkCount > 0 { parts.append("%d 软链".localizedFormat(linkCount)) }
        let base = parts.isEmpty ? "暂无已迁移内容".localized : parts.joined(separator: " · ")
        if let breakdown, breakdown.totalBytes > 0, breakdown.appPortsTotalBytes > 0 {
            let ratio = Double(breakdown.appPortsTotalBytes) / Double(breakdown.totalBytes)
            let pct = ratio.formatted(.percent.precision(.fractionLength(1)).locale(LanguageManager.shared.formattingLocale))
            return String(format: "%@（占 %@）".localized, base, pct)
        }
        return base
    }

    private var appStoreStatusInfo: (icon: String, tint: Color, subtitle: String) {
        guard drive.isOnline && !isSuppressed && appStoreTargetEligible else {
            return ("bag", .secondary, "仅支持本地 APFS 外置盘，在线后可检测".localized)
        }
        switch appStoreState {
        case .ready:
            return ("checkmark.seal.fill", .green, "已指向当前外置盘（大型应用直装外盘）".localized)
        case .differentVolume(let name):
            return ("arrow.left.arrow.right.circle", .secondary, String(format: "当前指向另一块外置盘「%@」".localized, name))
        case .notConfigured:
            return ("bag", .secondary, "未开启外部安装，可在设置中一键引导开启".localized)
        case .unsupported:
            return ("bag", .secondary, "需要 macOS 15.1 及以上版本".localized)
        case .unavailable, .unknown, .notSelected:
            return ("bag", .secondary, "仅支持本地 APFS 外置盘，在线后可检测".localized)
        }
    }

    private var searchExclusionSubtitle: String {
        guard drive.isOnline && !isSuppressed else {
            return "外置盘离线或正在弹出，暂不可检测".localized
        }
        if hasSearchExclusionLibrary == true {
            return "已启用 AppPorts.noindex 排除库".localized
        }
        return "尚未启用，可避免聚焦搜索重复显示外置应用".localized
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
                    .frame(width: 36, height: 36)
                    .overlay(
                        Image(systemName: drive.isNetworkShare ? "externaldrive.connected.to.line.below" : "externaldrive")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: driveDisplayName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        OverviewMonochromeBadge(text: drive.formatBadge)
                    }
                    Text(verbatim: driveURL.path)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                infoRow(label: "承载方式".localized, value: backingModeDescription)
                if let uuid = volumeUUID, !uuid.isEmpty {
                    HStack(alignment: .center, spacing: 8) {
                        Text("卷 UUID".localized)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .leading)
                        Text(verbatim: uuid)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(uuid, forType: .string)
                            copiedUUID = true
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                copiedUUID = false
                            }
                        } label: {
                            Image(systemName: copiedUUID ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11))
                                .foregroundStyle(copiedUUID ? Color.green : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help("复制卷 UUID".localized)
                        .accessibilityLabel("复制卷 UUID".localized)
                    }
                }
                infoRow(label: "已迁移资产".localized, value: assetSummaryText)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                let mas = appStoreStatusInfo
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: mas.icon)
                        .font(.system(size: 13))
                        .foregroundStyle(mas.tint)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("App Store 应用外部安装".localized)
                            .font(.system(size: 12.5, weight: .medium))
                        Text(mas.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button("设置".localized, action: onOpenSettings)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                }

                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: hasSearchExclusionLibrary == true ? "checkmark.circle.fill" : "magnifyingglass.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(hasSearchExclusionLibrary == true ? Color.green : .secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("聚焦搜索排除重复应用".localized)
                            .font(.system(size: 12.5, weight: .medium))
                        Text(searchExclusionSubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button("管理".localized, action: onOpenSearchExclusion)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!drive.isOnline || isSuppressed)
                        .fixedSize()
                }
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Text(verbatim: value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }
}
