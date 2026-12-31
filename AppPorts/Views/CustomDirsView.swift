//
//  CustomDirsView.swift
//  AppPorts
//
//  Created by Codex on 2026/6/26.
//

import SwiftUI
import AppKit
import Darwin

enum CustomDirRecoveryEligibility {
    static func isRetainedExternalCopy(config: CustomDirConfig, groups: [DataTransferGroup]) -> Bool {
        groups.contains { group in
            group.state == .restored
                && URL(fileURLWithPath: group.originalPath).standardizedFileURL == config.localURL
                && group.retainedCopies.contains { copy in
                    copy.path.map { URL(fileURLWithPath: $0).standardizedFileURL == config.externalDestinationURL } == true
                }
        }
    }

    static func canRestoreMissingSource(config: CustomDirConfig, managedLinks: [ManagedDataLinkRecord]) -> Bool {
        var localEntry = stat()
        guard lstat(config.localURL.path, &localEntry) != 0, errno == ENOENT,
              let indexed = managedLinks.first(where: {
                  URL(fileURLWithPath: $0.originalPath).standardizedFileURL.path == config.localURL.path
              }),
              DataPathTopology.relationship(indexed.destinationPath, config.externalDestinationURL.path) == .same,
              let actual = try? DataPathIdentity.capture(config.externalDestinationURL),
              indexed.destinationIdentity.matchesFilesystemObject(actual) else { return false }
        return true
    }
}

@MainActor
struct CustomDirsView: View {
    var isActive: Bool = true
    var externalDriveURL: URL? = nil
    var refreshTrigger: Int = 0
    var addTrigger: Int = 0
    @Binding var searchText: String
    var onScanningChanged: ((Bool) -> Void)? = nil
    var onSwitchExternalDrive: ((URL) -> Void)? = nil
    @Environment(\.locale) private var locale
    @ObservedObject private var operationState = AppOperationState.shared
    @ObservedObject private var migrationTasks = MigrationTaskCenter.shared
    @ObservedObject private var configStore = CustomDirConfigStore.shared
    @ObservedObject private var diskEjection = DiskEjectionController.shared
    @ObservedObject private var driveRegistry = ExternalDriveRegistry.shared
    private var configs: [CustomDirConfig] { configStore.configs }
    @State private var pairs: [CustomDirPair] = []
    @State private var selectedLocalIDs: Set<String> = []
    @State private var selectedExternalIDs: Set<String> = []
    @State private var isScanning = false
    @State private var areMigrationRecordsReady = false
    @State private var refreshRequestID: UUID?
    @State private var directoryRefreshTask: Task<Void, Never>?
    @State private var isVisible = false
    @State private var showAddSheet = false
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var retainedTransfers: [DataTransferRecord] = []
    @State private var managedLinks: [ManagedDataLinkRecord] = []
    @State private var mountRecords: [ContainerMountRecord] = []
    /// 迁移前先让用户选承载方式，再走对应的执行路径。
    @State private var carrierChoiceRequest: WarningSheetRequest?
    @State private var externalDisposalRequest: WarningSheetRequest?
    @State private var pendingCarrierPairs: [CustomDirPair] = []
    @State private var unlockRequest: CustomDirUnlockRequest?
    private var transferGroups: [DataTransferGroup] { DataTransferGroup.groups(from: retainedTransfers) }

    private struct CustomDirUnlockRequest: Identifiable {
        let id = UUID()
        let mountPointPath: String
        let volumeUUID: String
        var retryToken: MigrationJob.RetryToken? = nil
        let retry: @MainActor () -> Void
    }

    init(
        isActive: Bool = true,
        externalDriveURL: URL? = nil,
        refreshTrigger: Int = 0,
        addTrigger: Int = 0,
        searchText: Binding<String> = .constant(""),
        onScanningChanged: ((Bool) -> Void)? = nil,
        onSwitchExternalDrive: ((URL) -> Void)? = nil
    ) {
        self.isActive = isActive
        self.externalDriveURL = externalDriveURL
        self.refreshTrigger = refreshTrigger
        self.addTrigger = addTrigger
        self._searchText = searchText
        self.onScanningChanged = onScanningChanged
        self.onSwitchExternalDrive = onSwitchExternalDrive
    }

    /// 目标盘存不住文件所有者时的确认框；没有提示就保持 nil，不打扰用户。
    @State private var ownershipAdvisoryRequest: WarningSheetRequest?

    private var filteredPairs: [CustomDirPair] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return pairs }
        return pairs.filter {
            $0.config.displayName.localizedCaseInsensitiveContains(query)
                || $0.config.localURL.path.localizedCaseInsensitiveContains(query)
                || $0.config.externalDestinationURL.path.localizedCaseInsensitiveContains(query)
        }
    }

    /// 该记录当前是否真的由 APFS 卷承载。
    ///
    /// 只看 `isVolumeCarrier` 不够：还原之后配置里的载体仍然是「卷挂载」，
    /// 但数据已经搬回本地，此时它就是一个普通本地文件夹，应该回到「本地」列。
    /// `DataDirStatus.mountStatuses` 正是「卷还在承载」的几个状态。
    private func isVolumeBacked(_ pair: CustomDirPair) -> Bool {
        pair.config.isVolumeCarrier && DataDirStatus.mountStatuses.contains(pair.local.status)
    }

    private var localEntries: [CustomDirEntry] {
        // 由卷承载的记录归到「外部」列；本地列只放普通文件夹。
        filteredPairs.filter { !isVolumeBacked($0) }.map(\.local)
    }

    private var isMultiDriveScoped: Bool {
        driveRegistry.drives.count >= 2 && externalDriveURL != nil
    }

    private func belongsToSelectedDrive(_ config: CustomDirConfig) -> Bool {
        guard isMultiDriveScoped, let targetURL = externalDriveURL else { return true }
        let targetRoot = DiskEjectionController.mountedExternalVolumeRoot(for: targetURL)
            ?? ExternalDriveRegistry.externalVolumeRoot(from: targetURL.path)
        let targetUUID = driveRegistry.drive(matching: targetURL)?.volumeUUID
        if let mountRecord = mountRecords.first(where: {
            DataPathTopology.relationship($0.mountPointPath, config.localURL.path) == .same
        }) {
            return ExternalDriveRegistry.belongsToDrive(
                recordPath: mountRecord.imagePath ?? mountRecord.externalRootPath,
                recordVolumeUUID: mountRecord.backingVolumeUUID ?? mountRecord.volumeUUID,
                targetURL: targetURL,
                targetVolumeRoot: targetRoot,
                targetVolumeUUID: targetUUID
            )
        }
        return ExternalDriveRegistry.belongsToDrive(
            recordPath: config.externalBasePath,
            targetURL: targetURL,
            targetVolumeRoot: targetRoot,
            targetVolumeUUID: targetUUID
        )
    }

    private var externalEntries: [CustomDirEntry] {
        filteredPairs.compactMap { pair -> CustomDirEntry? in
            guard belongsToSelectedDrive(pair.config) else { return nil }
            if pair.config.isVolumeCarrier {
                // 卷挂载没有「/Volumes/盘/目录名」这种外部文件夹路径——载体是 APFS 卷，
                // 挂载点就是本地原路径。由卷承载时用本地条目展示；已经还原的目录
                // 就是普通本地文件夹，只出现在左侧，不在外部列留一条「未找到」的残影。
                return isVolumeBacked(pair) ? pair.local : nil
            }
            var entry = pair.external
            if pair.local.status == CustomDirStatus.local,
               CustomDirRecoveryEligibility.isRetainedExternalCopy(config: pair.config, groups: transferGroups) {
                entry.status = CustomDirStatus.retainedCopy
            }
            return entry
        }
    }

    private var selectedLocalPairs: [CustomDirPair] {
        filteredPairs.filter { !isVolumeBacked($0) && selectedLocalIDs.contains($0.local.id) }
    }

    private var selectedExternalPairs: [CustomDirPair] {
        filteredPairs.filter { pair in
            guard belongsToSelectedDrive(pair.config) else { return false }
            if pair.config.isVolumeCarrier {
                // 卷挂载在「外部」列展示的是本地条目（载体是卷本身，没有单独的外部路径），
                // 因此选中集合里记录的是 local.id 而不是 external.id。
                return isVolumeBacked(pair) && selectedExternalIDs.contains(pair.local.id)
            }
            return selectedExternalIDs.contains(pair.external.id)
        }
    }

    private func pruneHiddenSelections() {
        selectedLocalIDs.formIntersection(Set(localEntries.map(\.id)))
        selectedExternalIDs.formIntersection(Set(externalEntries.map(\.id)))
    }

    private func activeJob(for config: CustomDirConfig) -> MigrationJob? {
        migrationTasks.activeJob(overlappingSubject: [config.localURL, config.externalDestinationURL])
    }

    private var migratablePairs: [CustomDirPair] {
        selectedLocalPairs.filter { $0.local.status == CustomDirStatus.local && activeJob(for: $0.config) == nil }
    }

    private var relinkablePairs: [CustomDirPair] {
        selectedExternalPairs.filter {
            activeJob(for: $0.config) == nil &&
            // 「接回」只针对符号链接载体；卷挂载的接回语义是挂载，走另一条路径。
            !$0.config.isVolumeCarrier &&
            $0.external.status == CustomDirStatus.pendingRelink
                && !CustomDirRecoveryEligibility.isRetainedExternalCopy(config: $0.config, groups: transferGroups)
        }
    }

    /// 已挂载的卷挂载目录：可以直接还原（卸载卷 + 数据回迁）。
    ///
    /// 卷挂载记录归在「外部文件夹/卷」列，但展示的是本地条目——载体是卷本身，
    /// 没有单独的「/Volumes/盘/目录名」外部路径。`selectedExternalPairs` 为此
    /// 同时认 `local.id`，这里按 `isVolumeCarrier` 挑出来。
    private var volumeRestorablePairs: [CustomDirPair] {
        selectedExternalPairs.filter {
            activeJob(for: $0.config) == nil
                && $0.config.isVolumeCarrier
                && $0.local.status == CustomDirStatus.mounted
        }
    }

    /// 两种载体都能还原，按钮文案与可用状态统一按这个集合算。
    private var allRestorablePairs: [CustomDirPair] {
        volumeRestorablePairs + restorablePairs
    }

    private var restorablePairs: [CustomDirPair] {
        selectedExternalPairs.filter {
            activeJob(for: $0.config) == nil &&
            // 卷挂载的还原由 volumeRestorablePairs 负责，两者不能重叠。
            !$0.config.isVolumeCarrier && (
                $0.external.status == CustomDirStatus.linked
                    || ($0.external.status == CustomDirStatus.pendingRelink
                        && CustomDirRecoveryEligibility.canRestoreMissingSource(config: $0.config, managedLinks: managedLinks))
            )
        }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    localPane
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                        .modifier(AppListPanelStyle())

                    externalPane
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                        .modifier(AppListPanelStyle())
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                .padding(.top, 2)
            }
            .disabled(operationState.blocksInteraction || !areMigrationRecordsReady)


        }
        .onAppear {
            isVisible = isActive
            refresh()
        }
        .onChange(of: isActive) { active in
            isVisible = active
            if active { refresh() } else { invalidateRefresh() }
        }
        .onChange(of: refreshTrigger) { _ in
            guard isActive, !isScanning, !operationState.blocksInteraction else { return }
            refresh(forceSizeRefresh: true)
        }
        .onChange(of: addTrigger) { _ in
            guard isActive, !operationState.blocksInteraction else { return }
            showAddSheet = true
        }
        .onChange(of: isScanning) { scanning in
            onScanningChanged?(scanning)
        }
        .onChange(of: diskEjection.yieldRevision) { _ in
            guard configs.contains(where: {
                diskEjection.suppressesVolumeAccess(at: $0.externalBaseURL)
                    || diskEjection.suppressesVolumeAccess(at: $0.externalDestinationURL)
            }) else { return }
            invalidateRefresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)) { notification in
            guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            let volumePath = DiskEjectionController.standardizedPath(volumeURL.path)
            guard configs.contains(where: {
                DiskEjectionController.path($0.externalBaseURL.path, isWithin: volumePath)
                    || DiskEjectionController.path($0.externalDestinationURL.path, isWithin: volumePath)
            }) else { return }
            invalidateRefresh()
        }
        .onChange(of: searchText) { _ in
            pruneHiddenSelections()
        }
        .onChange(of: externalDriveURL) { _ in
            pruneHiddenSelections()
        }
        .onChange(of: operationState.recordsRevision) { _ in
            areMigrationRecordsReady = false
            refresh()
        }
        .onChange(of: configStore.configs) { _ in
            areMigrationRecordsReady = false
            refresh()
        }
        .onDisappear {
            isVisible = false
            invalidateRefresh()
            onScanningChanged?(false)
        }
        .sheet(isPresented: $showAddSheet) {
            AddCustomDirSheet(
                existingConfigs: configs,
                activeDriveURL: externalDriveURL,
                onSwitchExternalDrive: onSwitchExternalDrive
            ) { config, carrier in
                addAndMigrateConfig(config, carrier: carrier)
            }
        }
        .sheet(item: $unlockRequest) { request in
            APFSVolumePasswordSheet(isCreating: false) { credentials in
                let isCurrent = { request.retryToken.map { MigrationTaskCenter.shared.canRetry($0) } ?? true }
                guard isCurrent() else { unlockRequest = nil; return }
                let inspection = try ContainerMountStore.shared.recordsForInspection()
                if let error = inspection.validationError { throw error }
                let records = inspection.mounts + inspection.transfers.compactMap(\.recoveryMountRecord)
                guard records.contains(where: { $0.volumeUUID.caseInsensitiveCompare(request.volumeUUID) == .orderedSame }) else {
                    throw DataOperationSafety.Failure.conflict(request.mountPointPath)
                }
                let disk = DiskUtility()
                let info = try await disk.volumeInfo(for: request.volumeUUID)
                guard isCurrent() else { unlockRequest = nil; return }
                if info.isLocked {
                    try await disk.unlockVolume(request.volumeUUID, passphrase: credentials.passphrase)
                } else {
                    try await disk.verifyPassphrase(request.volumeUUID, passphrase: credentials.passphrase)
                }
                guard isCurrent() else { unlockRequest = nil; return }
                try APFSVolumeEncryption.save(credentials, for: request.volumeUUID)
                unlockRequest = nil
                DispatchQueue.main.async { request.retry() }
            }
        }

        .alert("操作失败".localized, isPresented: $showError) {
            Button("好的".localized, role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .warningSheet($carrierChoiceRequest)
        .warningSheet($externalDisposalRequest)
        .warningSheet($ownershipAdvisoryRequest)
    }

    private var localPane: some View {
        VStack(spacing: 0) {
            ContentView.HeaderView(
                title: "本地文件夹".localized,
                subtitle: "%lld 个目录".localizedFormat(Int64(configs.count)),
                icon: "folder",
                iconColumnWidth: 40
            )

            directoryColumnHeader

            ZStack {
                AppSurfaceColors.content.ignoresSafeArea()

                if isScanning && localEntries.isEmpty {
                    ContentView.EmptyStateView(icon: "magnifyingglass", text: "正在扫描...".localized)
                } else if localEntries.isEmpty {
                    ContentView.EmptyStateView(icon: "folder.badge.plus", text: "未添加目录迁移".localized)
                } else {
                    List(selection: $selectedLocalIDs) {
                        ForEach(Array(localEntries.enumerated()), id: \.element.id) { indexed in
                        let entry = indexed.element
                        let activeJob = activeJob(for: entry.config)
                        CustomDirRowView(
                            entry: entry,
                            isSelected: selectedLocalIDs.contains(entry.id),
                            onDeleteLink: deleteLocalLink,
                            onRemove: removeConfig,
                            onMount: { mountEntry($0) },
                            onUnmount: unmountEntry,
                            onRestore: { restoreVolumeEntry($0) },
                            activeStatus: activeJob?.badgeStatus,
                            onViewTask: activeJob.map { job in { migrationTasks.openJobDetail(job) } }
                        )
                        .tag(entry.id)
                        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                        .modifier(AppListRowAppearance(isSelected: selectedLocalIDs.contains(entry.id), index: indexed.offset))
                        .modifier(ContentView.RowSeparatorVisibility())
                        }
                        Color.clear.frame(height: 48)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .modifier(ContentView.RowSeparatorVisibility())
                            .accessibilityHidden(true)
                    }
                    .listStyle(.plain)
                    .modifier(ContentView.TransparentListBackground())
                }
            }


        }
        .overlay(alignment: .bottomTrailing) {
            ContentView.ActionFooter(
                title: migrateButtonTitle,
                icon: "arrow.right",
                isEnabled: !migratablePairs.isEmpty,
                action: migrateSelected
            )
        }
    }

    private var externalPane: some View {
        let activeDriveName = isMultiDriveScoped
            ? externalDriveURL.flatMap { driveRegistry.drive(matching: $0)?.displayName ?? $0.lastPathComponent }
            : nil
        let externalTitle = activeDriveName.map { "外部文件夹/卷".localized + " · " + $0 } ?? "外部文件夹/卷".localized
        let externalCount = isMultiDriveScoped ? externalEntries.count : configs.count
        return VStack(spacing: 0) {
            ContentView.HeaderView(
                title: externalTitle,
                subtitle: "%lld 个目录".localizedFormat(Int64(externalCount)),
                icon: "externaldrive",
                iconColumnWidth: 40
            )

            directoryColumnHeader

            ZStack {
                AppSurfaceColors.content.ignoresSafeArea()

                if externalEntries.isEmpty {
                    ContentView.EmptyStateView(icon: "externaldrive.badge.plus", text: "未添加目录迁移".localized)
                } else {
                    List(selection: $selectedExternalIDs) {
                        ForEach(Array(externalEntries.enumerated()), id: \.element.id) { indexed in
                        let entry = indexed.element
                        let activeJob = activeJob(for: entry.config)
                        CustomDirRowView(
                            entry: entry,
                            isSelected: selectedExternalIDs.contains(entry.id),
                            onDeleteLink: deleteLocalLink,
                            onRemove: removeConfig,
                            onMount: { mountEntry($0) },
                            onUnmount: unmountEntry,
                            onRestore: { restoreVolumeEntry($0) },
                            onDeleteExternal: disposalAction(for: entry),
                            activeStatus: activeJob?.badgeStatus,
                            onViewTask: activeJob.map { job in { migrationTasks.openJobDetail(job) } }
                        )
                        .tag(entry.id)
                        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                        .modifier(AppListRowAppearance(isSelected: selectedExternalIDs.contains(entry.id), index: indexed.offset))
                        .modifier(ContentView.RowSeparatorVisibility())
                        }
                        Color.clear.frame(height: 48)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .modifier(ContentView.RowSeparatorVisibility())
                            .accessibilityHidden(true)
                    }
                    .listStyle(.plain)
                    .modifier(ContentView.TransparentListBackground())
                }
            }

        }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 8) {
                Button(action: restoreSelected) {
                    Label(restoreButtonTitle, systemImage: "arrow.turn.up.left")
                        .frame(minWidth: 100, minHeight: 22)
                }
                .buttonStyle(AppListPrimaryButtonStyle(isSecondary: true))
                .disabled(allRestorablePairs.isEmpty)

                Button(action: relinkSelected) {
                    Label(relinkButtonTitle, systemImage: "link")
                        .frame(minWidth: 100, minHeight: 22)
                }
                .buttonStyle(AppListPrimaryButtonStyle())
                .disabled(relinkablePairs.isEmpty)
            }
            .modifier(AppListFooterStyle())

        }
    }

    private var directoryColumnHeader: some View {
        AppListColumns {
            Text("名称".localized)
        } size: {
            Text("大小".localized)
        } actions: {
            Color.clear.frame(height: 1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundColor(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    private var migrateButtonTitle: String {
        if migratablePairs.isEmpty {
            return "迁移文件夹".localized
        }
        return "迁移 %lld 个文件夹".localizedFormat(Int64(migratablePairs.count))
    }

    private var relinkButtonTitle: String {
        if relinkablePairs.isEmpty {
            return "接回文件夹".localized
        }
        return "接回 %lld 个文件夹".localizedFormat(Int64(relinkablePairs.count))
    }

    private var restoreButtonTitle: String {
        let count = allRestorablePairs.count
        if count == 0 {
            return "还原文件夹".localized
        }
        return "还原 %lld 个文件夹".localizedFormat(Int64(count))
    }

    private func addConfig(_ config: CustomDirConfig) -> String? {
        do { try configStore.insert(config); return nil }
        catch { return error.localizedDescription }
    }

    private func addAndMigrateConfig(_ config: CustomDirConfig, carrier: DirectoryCarrier) -> String? {
        if let errorMessage = addConfig(config) { return errorMessage }
        submitDirectoryTasks(title: "迁移目录".localized,
                             pairs: [CustomDirPair.pendingMigration(for: config)]) { pair, handler in
            try await Self.migratePair(pair, carrier: carrier, progressHandler: handler)
        }
        return nil
    }

    private func disposalAction(for entry: CustomDirEntry) -> ((CustomDirEntry) -> Void)? {
        if entry.config.isVolumeCarrier {
            guard entry.status == CustomDirStatus.mounted else { return nil }
        } else {
            guard entry.status == CustomDirStatus.pendingRelink,
                  pairs.contains(where: { $0.config == entry.config && $0.local.status == CustomDirStatus.missing }),
                  managedLinks.contains(where: { $0.originalPath == entry.config.localPath && $0.destinationPath == entry.url.path }),
                  !CustomDirRecoveryEligibility.isRetainedExternalCopy(config: entry.config, groups: transferGroups) else { return nil }
        }
        return requestExternalDisposal
    }

    private func requestExternalDisposal(_ entry: CustomDirEntry) {
        let config = entry.config
        ExternalDisposalPrompt.present(
            prepare: { try await .directory(entry) },
            isCurrent: {
                isVisible && configs.contains(config) && activeJob(for: config) == nil
                    && !diskEjection.suppressesVolumeAccess(at: config.externalBaseURL)
            },
            show: { externalDisposalRequest = $0 },
            onSuccess: { try configStore.remove(id: config.id, matching: config) },
            onFailure: {
                errorMessage = $0
                showError = true
            }
        )
    }

    private func removeConfig(_ config: CustomDirConfig) {
        if let job = activeJob(for: config) { migrationTasks.openJobDetail(job); return }
        guard !operationState.isBusy else { return }
        do { try configStore.remove(id: config.id) }
        catch { errorMessage = error.localizedDescription; showError = true; return }
        pairs.removeAll { $0.config.id == config.id }
        let localID = "\(config.id.uuidString)-\(CustomDirEntryKind.local.rawValue)"
        selectedLocalIDs.remove(localID)
        selectedExternalIDs.remove("\(config.id.uuidString)-\(CustomDirEntryKind.external.rawValue)")
        selectedExternalIDs.remove(localID)
        refresh()
    }

    private func refresh(forceSizeRefresh: Bool = false) {
        guard isVisible else { return }
        directoryRefreshTask?.cancel()
        areMigrationRecordsReady = false
        let requestID = UUID()
        let requestedConfigs = configs
        refreshRequestID = requestID
        isScanning = true

        guard !requestedConfigs.isEmpty else {
            pairs = []
            managedLinks = []
            retainedTransfers = []
            areMigrationRecordsReady = true
            isScanning = false
            return
        }

        directoryRefreshTask = Task.detached(priority: .userInitiated) {
            let scanner = CustomDirScanner()
            let inspectionTask = Task.detached(priority: .utility) {
                () -> (ContainerMountStore.Inspection?, String?) in
                do {
                    let loaded = try ContainerMountStore.shared.recordsForInspection()
                    if let validationError = loaded.validationError { throw validationError }
                    return (loaded, nil)
                } catch {
                    return (nil, error.localizedDescription)
                }
            }

            let initialResult = await scanner.scan(configs: requestedConfigs, mountRecords: [])
            guard !Task.isCancelled else {
                inspectionTask.cancel()
                return
            }
            await MainActor.run {
                guard isVisible, refreshRequestID == requestID, configs == requestedConfigs else { return }
                pairs = initialResult
                pruneHiddenSelections()
            }
            let (inspection, inspectionError) = await withTaskCancellationHandler {
                await inspectionTask.value
            } onCancel: {
                inspectionTask.cancel()
            }
            guard !Task.isCancelled else { return }
            let links = inspection?.managedLinks.filter { link in
                requestedConfigs.contains {
                    DataPathTopology.relationship($0.localURL.path, link.originalPath) == .same
                }
            } ?? []
            let transfers = inspection?.transfers.filter { transfer in
                requestedConfigs.contains {
                    DataPathTopology.relationship($0.localURL.path, transfer.originalPath) == .same
                }
            } ?? []
            let relevantMountRecords = inspection?.mounts.filter { record in
                requestedConfigs.contains {
                    DataPathTopology.relationship(record.mountPointPath, $0.localURL.path) == .same
                }
            } ?? []
            let statusResult: [CustomDirPair]
            if relevantMountRecords.isEmpty {
                statusResult = initialResult
            } else {
                statusResult = await scanner.scan(configs: requestedConfigs, mountRecords: relevantMountRecords)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard isVisible, refreshRequestID == requestID, configs == requestedConfigs else { return }
                pairs = statusResult
                pruneHiddenSelections()
                if inspection != nil {
                    managedLinks = links
                    retainedTransfers = transfers
                    mountRecords = relevantMountRecords
                    areMigrationRecordsReady = true
                } else {
                    managedLinks = []
                    retainedTransfers = []
                    mountRecords = []
                    areMigrationRecordsReady = false
                    errorMessage = inspectionError ?? "迁移记录无法读取，数据和记录已保留，未继续更改。".localized
                    showError = true
                }
            }

            let sizedResult = await scanner.measureSizes(for: statusResult, forceRefresh: forceSizeRefresh)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard isVisible, refreshRequestID == requestID, configs == requestedConfigs else { return }
                pairs = sizedResult
                isScanning = false
            }
        }
    }

    private func invalidateRefresh() {
        directoryRefreshTask?.cancel()
        refreshRequestID = nil
        isScanning = false
    }

    private func beginOperation() -> UUID? {
        guard let operationID = operationState.begin() else { return nil }
        invalidateRefresh()
        return operationID
    }

    static func makeCarrierChoiceRequest(
        onLink: @escaping () -> Void,
        onVolume: @escaping () -> Void,
        onCancel: @escaping () -> Void = {}
    ) -> WarningSheetRequest {
        WarningSheetRequest(
            title: "选择迁移方式".localized,
            icon: "externaldrive.badge.plus",
            tint: .accentColor,
            intro: "为选中的目录选择迁移承载方式。".localized,
            bullets: [
                WarningBullet("link", "符号链接：轻量且无卷数限制，但同一份数据会有两个路径".localized),
                WarningBullet("externaldrive.fill.badge.plus", "卷挂载：在外置盘上创建按需扩容的 APFS 卷，路径保持唯一".localized),
                WarningBullet("info.circle", "卷挂载仅支持 APFS 格式外部存储，可在事后随时卸载还原".localized)
            ],
            documentationURL: DocumentationLink.url(page: "datamigrae/baseinfo"),
            onCancel: onCancel,
            actions: [
                WarningAction("符号链接".localized, handler: onLink),
                WarningAction("卷挂载".localized, style: .preferred, isDefault: true, handler: onVolume)
            ]
        )
    }

    private func migrateSelected() {
        let selectedPairs = migratablePairs
        guard !selectedPairs.isEmpty else { return }
        pendingCarrierPairs = selectedPairs
        carrierChoiceRequest = Self.makeCarrierChoiceRequest(
            onLink: {
                DispatchQueue.main.async { beginMigration(with: .link) }
            },
            onVolume: {
                DispatchQueue.main.async { beginMigration(with: .volume) }
            },
            onCancel: {
                pendingCarrierPairs = []
            }
        )
    }

    private func beginMigration(with carrier: DirectoryCarrier) {
        let selectedPairs = pendingCarrierPairs
        pendingCarrierPairs = []
        carrierChoiceRequest = nil
        guard !selectedPairs.isEmpty else { return }

        if selectedPairs.contains(where: { CustomDirValidator.isSystemProtectedDirectory($0.config.localURL) }) {
            errorMessage = CustomDirValidationError.localProtectedBySystem.localizedDescription
            showError = true
            return
        }

        if carrier == .volume {
            Task { @MainActor in
                let catalog = await ExternalVolumeCatalog.available()
                let fallbackURL = UserDefaults.standard.string(forKey: LaunchReadinessChecker.externalDrivePathKey)
                    .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                var resolvedTargets: [UUID: URL] = [:]
                for pair in selectedPairs {
                    switch Self.resolveVolumeMigrationTarget(
                        recordedBaseURL: pair.config.externalBaseURL,
                        catalog: catalog,
                        fallbackURL: fallbackURL
                    ) {
                    case .ready(let url):
                        resolvedTargets[pair.config.id] = url
                    case .encrypted:
                        errorMessage = "加密磁盘暂不支持创建卷".localized
                        showError = true
                        return
                    case .unavailable:
                        errorMessage = "尚未选择目标存储，请先在侧栏的目标存储里选一块外置盘。".localized
                        showError = true
                        return
                    }
                }
                if presentOwnershipAdvisoryIfNeeded(for: selectedPairs, carrier: carrier, resolvedTargets: resolvedTargets) {
                    return
                }
                startMigration(of: selectedPairs, carrier: carrier, resolvedTargets: resolvedTargets)
            }
            return
        }

        if presentOwnershipAdvisoryIfNeeded(for: selectedPairs, carrier: carrier) { return }
        startMigration(of: selectedPairs, carrier: carrier)
    }

    /// 目标盘存不住文件所有者时先说明一次；用户确认后照常迁移，不改变能否迁移的判定。
    /// - Returns: 是否已改为展示提示（此时不开始迁移）。
    private func presentOwnershipAdvisoryIfNeeded(for selectedPairs: [CustomDirPair],
                                                  carrier: DirectoryCarrier,
                                                  resolvedTargets: [UUID: URL] = [:]) -> Bool {
        let advisory = OwnershipStorageAdvisory()
        let drives = Set(selectedPairs.compactMap { pair -> String? in
            let destination: URL
            if carrier == .volume {
                // 卷挂载检查实际落盘的目标卷本身，而不是旧配置里不存在的子目录。
                destination = resolvedTargets[pair.config.id] ?? pair.config.externalBaseURL
            } else {
                destination = pair.config.externalDestinationURL
            }
            guard let limitation = advisory.limitation(for: destination) else { return nil }
            let driveName = MountMigrationGuidance.driveName(for: destination.path)
            AppLogger.shared.logContext(
                "目录迁移目标盘不保存文件所有者",
                details: [
                    ("destination", destination.path),
                    ("drive_name", driveName),
                    ("carrier", carrier.rawValue),
                    ("limitation", String(describing: limitation))
                ],
                level: "WARN"
            )
            return limitation.advisoryMessage(driveName: driveName)
        })
        guard !drives.isEmpty else { return false }
        ownershipAdvisoryRequest = WarningSheetRequest(
            title: "这块磁盘不保存文件所有者".localized,
            tint: .orange,
            intro: drives.sorted().joined(separator: "\n\n"),
            actions: [
                WarningAction("继续迁移".localized, style: .preferred) {
                    startMigration(of: selectedPairs, carrier: carrier, resolvedTargets: resolvedTargets)
                }
            ]
        )
        return true
    }

    private func startMigration(of selectedPairs: [CustomDirPair], carrier: DirectoryCarrier,
                                resolvedTargets: [UUID: URL] = [:]) {
        submitDirectoryTasks(
            title: "迁移目录".localized,
            pairs: selectedPairs,
            mount: carrier == .volume,
            onBeforeSubmit: { pair in
                // 只写回已经通过自身探测并真正开始的条目；批量中仍在探测、
                // 失败或取消的条目不提前改写承载方式。
                Self.recordCarrierForStartedMigration(
                    pair: pair,
                    carrier: carrier,
                    resolvedTarget: resolvedTargets[pair.config.id],
                    configStore: configStore
                )
            }
        ) { pair, handler in
            try await Self.migratePair(pair, carrier: carrier,
                                       resolvedVolumeTarget: resolvedTargets[pair.config.id],
                                       progressHandler: handler)
        }
    }

    @MainActor
    static func recordCarrierForStartedMigration(
        pair: CustomDirPair,
        carrier: DirectoryCarrier,
        resolvedTarget: URL?,
        configStore: CustomDirConfigStore
    ) {
        let updatedBasePath: String?
        if carrier == .volume, let resolved = resolvedTarget {
            let resolvedStd = resolved.standardizedFileURL.path
            let recordedRoot = ExternalDriveRegistry.externalVolumeRoot(from: pair.config.externalBasePath)
            let resolvedRoot = ExternalDriveRegistry.externalVolumeRoot(from: resolvedStd)
            let switchedDrive = (recordedRoot != nil || resolvedRoot != nil)
                ? (recordedRoot != resolvedRoot)
                : (pair.config.externalBaseURL.path != resolvedStd)
            updatedBasePath = switchedDrive ? resolvedStd : nil
        } else {
            updatedBasePath = nil
        }
        do {
            try configStore.updateCarrier(carrier, externalBasePath: updatedBasePath, for: pair.config.id)
        } catch {
            AppLogger.shared.logError("记录承载方式失败", error: error,
                                      context: [("local_path", pair.config.localPath)])
        }
    }

    /// Resolves a volume-backed custom directory target across both physical APFS
    /// volumes (via `ExternalVolumeCatalog`) and online non-APFS / SMB destinations
    /// backed by sparsebundle images, never silently redirecting past an online recorded drive.
    nonisolated static func resolveVolumeMigrationTarget(
        recordedBaseURL: URL,
        catalog: [ExternalVolumeCatalog.Candidate],
        fallbackURL: URL?,
        isOnlineExternal: (URL) -> Bool = { url in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                return false
            }
            return DiskEjectionController.mountedExternalVolumeRoot(for: url) != nil
        }
    ) -> ExternalVolumeCatalog.TargetResolution {
        switch ExternalVolumeCatalog.resolveTarget(recordedBaseURL: recordedBaseURL, catalog: catalog, fallbackURL: nil) {
        case .ready(let url):
            return .ready(url)
        case .encrypted(let candidate):
            return .encrypted(candidate)
        case .unavailable:
            break
        }
        if isOnlineExternal(recordedBaseURL) {
            return .ready(recordedBaseURL)
        }
        if let fallbackURL {
            switch ExternalVolumeCatalog.resolveTarget(recordedBaseURL: fallbackURL, catalog: catalog, fallbackURL: nil) {
            case .ready(let url):
                return .ready(url)
            case .encrypted(let candidate):
                return .encrypted(candidate)
            case .unavailable:
                if isOnlineExternal(fallbackURL) {
                    return .ready(fallbackURL)
                }
            }
        }
        return .unavailable
    }

    nonisolated static func migratePair(_ pair: CustomDirPair, carrier: DirectoryCarrier,
                                                resolvedVolumeTarget: URL? = nil,
                                                progressHandler: FileCopier.ProgressHandler?) async throws -> String? {
        let item = pair.local.dataDirItem
        switch carrier {
        case .link:
            let result = try await DataDirMover().migrateAndComplete(
                item: item,
                to: pair.config.externalBaseURL,
                progressHandler: progressHandler
            )
            return result.cleanupWarning
        case .volume:
            // 复用容器数据的同一套建卷/挂载/切换流程：不设容量上限，挂载点即原路径。
            // 优先按卷根前缀匹配配置里记录的那块盘（兼容旧配置里的子目录路径），
            // 掉线时才回退到当前目标存储。
            let target: URL
            if let resolvedVolumeTarget {
                target = resolvedVolumeTarget
            } else {
                let catalog = await ExternalVolumeCatalog.available()
                let fallbackURL = UserDefaults.standard.string(forKey: LaunchReadinessChecker.externalDrivePathKey)
                    .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                switch Self.resolveVolumeMigrationTarget(
                    recordedBaseURL: pair.config.externalBaseURL,
                    catalog: catalog,
                    fallbackURL: fallbackURL
                ) {
                case .ready(let url):
                    target = url
                case .encrypted:
                    throw ContainerVolumeMigrator.MigrationError.encryptedDestination
                case .unavailable:
                    target = pair.config.externalBaseURL
                }
            }
            // 存储方式交给迁移器按目标盘格式自动路由：APFS 盘使用 APFS 卷，非 APFS 盘与网络存储使用稀疏磁盘映像。
            let result = try await BackingEngineWiring.migrator().migrateAndComplete(
                item: item,
                externalRootURL: target,
                appName: item.name,
                bundleIdentifier: nil,
                progressHandler: progressHandler
            )
            return result.cleanupWarning?.message
        }
    }

    private func relinkSelected() {
        submitDirectoryTasks(title: "接回目录".localized, pairs: relinkablePairs) { pair, _ in
            try await DataDirMover().createLink(localPath: pair.config.localURL,
                                               externalPath: pair.config.externalDestinationURL)
            return nil
        }
    }

    private func restoreSelected() {
        let linkPairs = restorablePairs
        if !linkPairs.isEmpty {
            submitDirectoryTasks(title: "还原目录".localized, pairs: linkPairs) { pair, handler in
                let result = try await DataDirMover().restoreAndComplete(item: pair.local.dataDirItem,
                                                                        progressHandler: handler)
                return result.cleanupWarning
            }
        }
        // 卷挂载走容器迁移的同一份账本与还原实现，不另写一套复制/清理逻辑。
        for pair in volumeRestorablePairs {
            restoreVolumeEntry(pair.local)
        }
    }

    private func deleteLocalLink(_ entry: CustomDirEntry) {
        if let job = activeJob(for: entry.config) { migrationTasks.openJobDetail(job); return }
        guard entry.kind == .local, let operationID = beginOperation() else { return }

        AppLogger.shared.logContext(
            "用户请求断开目录迁移链接",
            details: [
                ("item_name", entry.name),
                ("local_path", entry.url.path),
                ("external_path", entry.counterpartURL.path),
                ("status", entry.status)
            ]
        )

        operationState.startTask(for: operationID) { @MainActor in
            let lock = OperationLock()
            let acquired = await lock.acquire(timeout: OperationLock.appWaitTimeout)
            defer {
                if acquired { lock.release() }
                operationState.finish(operationID)
            }
            do {
                guard acquired else { throw DataOperationSafety.Failure.occupied(entry.url.path) }
                try await DataDirMover().deleteLink(localPath: entry.url)
                await MainActor.run {
                    selectedLocalIDs.remove(entry.id)
                    refresh()
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    showError = true
                    refresh()
                }
            }
        }
    }

    /// 卷挂载的本地项：挂载/解锁/卸载直接走容器迁移的同一份账本与挂载校验。
    private func mountEntry(_ entry: CustomDirEntry,
                            retrying: MigrationJob.RetryToken? = nil,
                            skipUnlockPrompt: Bool = false) {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
        guard entry.kind == .local else { return }
        guard let record = ContainerMountStore.shared.record(forMountPoint: entry.url) else {
            errorMessage = "找不到该目录的挂载记录".localized
            showError = true
            return
        }
        guard let pair = pairs.first(where: { $0.config.id == entry.config.id }) else { return }
        if retrying == nil, !skipUnlockPrompt, entry.status == CustomDirStatus.waitingForUnlock {
            unlockRequest = CustomDirUnlockRequest(
                mountPointPath: entry.url.path,
                volumeUUID: record.volumeUUID,
                retry: { mountEntry(entry, skipUnlockPrompt: true) }
            )
            return
        }
        submitDirectoryTasks(
            title: "挂载卷".localized,
            pairs: [pair],
            mount: true,
            retrying: retrying,
            recovery: { error, retry in
                handleMountRecovery(error, mountPointPath: entry.url.path, retryToken: retry) {
                    mountEntry(entry, retrying: retry)
                }
            }
        ) { _, _ in
            try await BackingEngineWiring.migrator().mount(record: record, resumingManualPause: true)
            return nil
        }
    }

    private func handleMountRecovery(_ error: Error, mountPointPath: String,
                                     retryToken: MigrationJob.RetryToken,
                                     retry: @escaping @MainActor () -> Void) {
        guard MigrationTaskCenter.shared.canRetry(retryToken) else { return }
        if case APFSVolumeEncryption.Failure.waitingForUnlock(let uuid) = error {
            unlockRequest = CustomDirUnlockRequest(
                mountPointPath: mountPointPath,
                volumeUUID: uuid,
                retryToken: retryToken,
                retry: retry
            )
        } else {
            errorMessage = SparseBundleRecoveryAdvisor.message(for: error)
            showError = true
        }
    }

    /// 卷挂载目录的还原：卸载卷并把数据搬回本地。
    ///
    /// 与「卸载卷」的区别是数据处理：卸载只是把卷摘下去，外置盘上的数据原样保留；
    /// 还原会走容器迁移的同一套校验与清理，把数据真正搬回本地。
    private func restoreVolumeEntry(_ entry: CustomDirEntry, retrying: MigrationJob.RetryToken? = nil) {
        if let retrying, !MigrationTaskCenter.shared.canRetry(retrying) { return }
        guard entry.kind == .local else { return }
        guard let record = ContainerMountStore.shared.record(forMountPoint: entry.url) else {
            errorMessage = "找不到该目录的挂载记录".localized
            showError = true
            return
        }
        guard let pair = pairs.first(where: { $0.config.id == entry.config.id }) else { return }
        submitDirectoryTasks(
            title: "还原目录".localized,
            pairs: [pair],
            mount: true,
            retrying: retrying,
            recovery: { error, retry in
                handleMountRecovery(error, mountPointPath: entry.url.path, retryToken: retry) {
                    restoreVolumeEntry(entry, retrying: retry)
                }
            }
        ) { _, handler in
            try await BackingEngineWiring.migrator().restoreAndComplete(
                record: record,
                estimatedTotalBytes: pair.local.sizeBytes,
                progressHandler: handler
            )?.message
        }
    }

    private func unmountEntry(_ entry: CustomDirEntry) {
        guard entry.kind == .local else { return }
        guard let record = ContainerMountStore.shared.record(forMountPoint: entry.url) else {
            errorMessage = "找不到该目录的挂载记录".localized
            showError = true
            return
        }
        guard let pair = pairs.first(where: { $0.config.id == entry.config.id }) else { return }
        submitDirectoryTasks(title: "卸载卷".localized, pairs: [pair], mount: true) { _, _ in
            try await BackingEngineWiring.migrator().unmount(record: record)
            return nil
        }
    }

    /// 所有目录操作的统一提交点。
    ///
    /// 任务必须立即创建并显示进度详情；占用探测在任务执行器里进行。
    /// 超大目录或需要用户处理占用进程时，任务框和进度框已经可见；重复点击也会
    /// 复用已有未完成任务，而不会再次启动一轮递归扫描。
    private func submitDirectoryTasks(
        title: String, pairs selectedPairs: [CustomDirPair],
        mount: Bool = false,
        retrying: MigrationJob.RetryToken? = nil,
        recovery: (@MainActor (Error, MigrationJob.RetryToken) -> Void)? = nil,
        onBeforeSubmit: (@MainActor (CustomDirPair) -> Void)? = nil,
        operation: @escaping @Sendable (CustomDirPair, FileCopier.ProgressHandler?) async throws -> String?
    ) {
        for (index, pair) in selectedPairs.enumerated() {
            let hooks = DirectoryTaskSubmissionHooks {
                onBeforeSubmit?(pair)
            }
            let keys: Set<String> = (mount || pair.config.isVolumeCarrier) ? ["apfs-layout"] : []
            let source = pair.config.localURL
            MigrationTaskCenter.shared.submit(title: title + " · " + pair.config.displayName,
                category: .directories,
                resources: MigrationResources(paths: [pair.config.localURL, pair.config.externalDestinationURL], keys: keys),
                presentDetails: index == 0,
                retrying: index == 0 ? retrying : nil,
                recovery: recovery,
                preflight: { progress in
                    try await MigrationExecution.control?.checkpointAsync()
                    progress.setDirectory(source)
                    progress.begin(.preparing,
                                   detail: "正在检查…".localized,
                                   title: "正在准备数据操作".localized)
                    AppLogger.shared.logContext("目录任务开始占用检查", details: [("path", source.path)])
                    let writers: [WriterProcess]
                    do {
                        writers = try await DataOperationSafety().detectWriterProcessesForOperation(at: source)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try Task.checkCancellation()
                        AppLogger.shared.logError("目录操作前占用探测失败", error: error,
                                                  context: [("local_path", source.path)])
                        throw NSError(domain: "AppPorts.DirectoryOperation", code: 1, userInfo: [
                            NSLocalizedDescriptionKey: "无法检查目录是否被占用，已停止操作：".localized + source.path,
                            NSUnderlyingErrorKey: error
                        ])
                    }
                    AppLogger.shared.logContext("提交目录任务前的写入者检查", details: [
                        ("path", source.path), ("detected", String(writers.count))
                    ])
                    if !writers.isEmpty {
                        let allowed = await WriterInterventionPanel.shared.present(
                            targetPath: source.path, processes: writers)
                        guard allowed else {
                            AppLogger.shared.logContext("用户取消了目录操作：目录仍被占用",
                                details: [("path", source.path)])
                            throw CancellationError()
                        }
                    }
                },
                operation: { progress in
                    try await MigrationExecution.control?.checkpointAsync()
                    progress.setDirectory(source)
                    await hooks.runIfNeeded()
                    return try await operation(pair, { progress.update($0) })
                }, completion: {
                    selectedLocalIDs.remove(pair.local.id)
                    selectedExternalIDs.remove(pair.external.id)
                    selectedExternalIDs.remove(pair.local.id)
                    refresh(forceSizeRefresh: true)
                })
        }
    }
}

/// 任务在后台执行占用探测；配置写回等 UI 绑定动作仍回到主线程执行。
@MainActor
private final class DirectoryTaskSubmissionHooks {
    private let onBeforeSubmit: (@MainActor () -> Void)?
    private var didRun = false

    init(onBeforeSubmit: (@MainActor () -> Void)?) {
        self.onBeforeSubmit = onBeforeSubmit
    }

    func runIfNeeded() {
        guard !didRun else { return }
        didRun = true
        onBeforeSubmit?()
    }
}

private final class CustomDirLocalOpenPanelDelegate: NSObject, NSOpenSavePanelDelegate {
    private let guardrail: CustomDirLocalOpenPanelGuard

    init(guardrail: CustomDirLocalOpenPanelGuard) {
        self.guardrail = guardrail
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        guardrail.shouldEnable(url)
    }

    func panel(_ sender: Any, validate url: URL) throws {
        if let error = guardrail.validationError(for: url) {
            throw error
        }
    }
}

/// All windows share one published snapshot. Mutations reload the persisted state,
/// so even a second client cannot overwrite another client's completed edit.
@MainActor
final class CustomDirConfigStore: ObservableObject {
    static let shared = CustomDirConfigStore()
    private static let key = CustomDirConfig.userDefaultsKey
    private let defaults: UserDefaults
    @Published private(set) var configs: [CustomDirConfig]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        configs = Self.load(defaults)
    }

    private static func load(_ defaults: UserDefaults) -> [CustomDirConfig] {
        CustomDirConfig.loadSavedConfigs(defaults: defaults)
    }

    func insert(_ config: CustomDirConfig, homeURL: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        var current = Self.load(defaults)
        try CustomDirValidator.validate(localURL: config.localURL, externalBaseURL: config.externalBaseURL,
                                        existingConfigs: current, homeURL: homeURL)
        current.append(config)
        try save(current)
    }

    func remove(id: UUID, matching expected: CustomDirConfig? = nil) throws {
        var current = Self.load(defaults)
        if let expected, current.contains(where: { $0.id == id && $0 != expected }) {
            throw ExternalDisposalError.unsafeTarget
        }
        current.removeAll { $0.id == id }
        try save(current)
    }

    /// 从列表发起迁移时记录用户选的承载方式（以及跨盘回退时同步外部基准路径）：
    /// 卷挂载的条目没有外部文件夹，不写回就会在外部栏一直挂一条永远「未找到」的路径。
    func updateCarrier(_ carrier: DirectoryCarrier, externalBasePath: String? = nil, for id: UUID) throws {
        var current = Self.load(defaults)
        guard let index = current.firstIndex(where: { $0.id == id }) else { return }
        let nextBasePath = externalBasePath ?? current[index].externalBasePath
        guard current[index].carrier != carrier || current[index].externalBasePath != nextBasePath else { return }
        current[index].carrier = carrier
        current[index].externalBasePath = nextBasePath
        try save(current)
    }

    private func save(_ current: [CustomDirConfig]) throws {
        defaults.set(try JSONEncoder().encode(current), forKey: Self.key)
        configs = current
    }
}

@MainActor
private struct AddCustomDirSheet: View {
    let existingConfigs: [CustomDirConfig]
    var activeDriveURL: URL? = nil
    var onSwitchExternalDrive: ((URL) -> Void)? = nil
    let onMigrate: (CustomDirConfig, DirectoryCarrier) -> String?

    @ObservedObject private var operationState = AppOperationState.shared
    @ObservedObject private var driveRegistry = ExternalDriveRegistry.shared
    @ObservedObject private var diskEjection = DiskEjectionController.shared
    @Environment(\.dismiss) private var dismiss
    @State private var localURL: URL?
    @State private var externalBaseURL: URL?
    @State private var errorMessage: String?
    /// 添加时就确定承载方式，避免先按符号链接建好再回列表里改。
    @State private var carrier: DirectoryCarrier = .link
    @State private var volumeCandidates: [ExternalVolumeCatalog.Candidate] = []
    /// 选中的外置盘 UUID；为空时跟随「目标存储」。
    @State private var selectedVolumeUUID: String?
    /// 鼠标悬停的磁盘，只影响外观，不影响选择。
    @State private var hoveredDeviceID: String?

    private var finalDestinationURL: URL? {
        guard let localURL, let externalBaseURL else { return nil }
        return externalBaseURL.appendingPathComponent(localURL.lastPathComponent).standardizedFileURL
    }

    /// 卷挂载不需要外部文件夹：卷建在外置盘的 APFS 容器里。
    /// 默认跟随「目标存储」，多块盘时可以在本页直接换一块，不必先回侧栏切换。
    private var volumeTarget: ExternalVolumeCatalog.Candidate? {
        // 加密盘不作为目标：这条流程不收密码，选中只会在迁移中途失败。
        let usable = volumeCandidates.filter { !$0.isEncrypted }
        if let selectedVolumeUUID,
           let picked = usable.first(where: { $0.deviceIdentifier == selectedVolumeUUID }) {
            return picked
        }
        guard let path = UserDefaults.standard.string(forKey: LaunchReadinessChecker.externalDrivePathKey),
              !path.isEmpty else { return usable.first }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return usable.first {
            $0.url.standardizedFileURL.path == standardized
                || standardized.hasPrefix($0.url.standardizedFileURL.path + "/")
        } ?? usable.first
    }

    private var volumeTargetPath: String? { volumeTarget?.url.path }

    /// 两种承载方式需要的输入不同：符号链接要目标文件夹，卷挂载只要一块盘。
    private var canSubmit: Bool {
        switch carrier {
        case .link: return externalBaseURL != nil
        case .volume: return volumeTarget != nil
        }
    }

    /// 一块盘一行：选中态用强调色边框加勾选图标表示，点整行即可切换。
    @ViewBuilder
    private func volumeCandidateRow(_ candidate: ExternalVolumeCatalog.Candidate) -> some View {
        let selected = volumeTarget?.deviceIdentifier == candidate.deviceIdentifier
        // 加密盘不能选：这条流程不收密码，选中只会在迁移中途失败。
        let selectable = volumeCandidates.count > 1 && !candidate.isEncrypted
        let hovered = selectable && hoveredDeviceID == candidate.deviceIdentifier
        Button {
            guard selectable else { return }
            selectedVolumeUUID = candidate.deviceIdentifier
        } label: {
            HStack(alignment: .center, spacing: 9) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundColor(selected ? .white : .secondary.opacity(0.45))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: Self.label(for: candidate))
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundColor(selected ? .white : .primary)
                    Text(verbatim: Self.detail(for: candidate))
                        .font(.system(size: 11))
                        .foregroundColor(selected ? .white.opacity(0.85) : .secondary)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    // 选中用实心强调色：半透明叠在深色底上会发灰，暗色和亮色下
                    // 都容易被读成「禁用」或「没选」。
                    .fill(selected ? Color.accentColor
                          : (hovered ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(selected ? Color.accentColor
                            : (hovered ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.12)),
                            lineWidth: selected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!selectable)
        .onHover { inside in
            guard selectable else { return }
            hoveredDeviceID = inside ? candidate.deviceIdentifier : nil
        }
        .help(selectable ? "点击切换到这块磁盘".localized : Self.detail(for: candidate))
    }

    /// 主行：磁盘型号 + 物理容量。
    private static func label(for candidate: ExternalVolumeCatalog.Candidate) -> String {
        candidate.name + "  " + capacityText(candidate.totalBytes)
    }

    /// 次行：容器里还能用的空间，也就是新建卷的上限；加密盘说明为何不可选。
    private static func detail(for candidate: ExternalVolumeCatalog.Candidate) -> String {
        guard !candidate.isEncrypted else { return "加密磁盘暂不支持创建卷".localized }
        return String(format: "新建卷可用 %@".localized, capacityText(candidate.availableBytes))
    }

    private static func capacityText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    /// 目标盘存不住文件所有者时直接写在本页：这里点「迁移」就开始，弹窗会和
    /// 本页的关闭动画抢显示，反而容易漏看。
    private var ownershipNotice: String? {
        guard let finalDestinationURL,
              let limitation = OwnershipStorageAdvisory().limitation(for: finalDestinationURL) else { return nil }
        let driveName = MountMigrationGuidance.driveName(for: finalDestinationURL.path)
        return limitation.advisoryMessage(driveName: driveName)
    }

    var body: some View {
        content
            .task { await reloadVolumeCandidates() }
            .onChange(of: carrier) { newValue in
                guard newValue == .volume else { return }
                Task { await reloadVolumeCandidates() }
            }
    }

    private func reloadVolumeCandidates() async {
        volumeCandidates = await ExternalVolumeCatalog.available()
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("添加目录迁移".localized)
                .font(.title3.weight(.semibold))

            // 先定承载方式：卷挂载不需要选外部文件夹，只挑外置盘。
            VStack(alignment: .leading, spacing: 6) {
                Text("承载方式".localized)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
                Picker("", selection: $carrier) {
                    Text("符号链接".localized).tag(DirectoryCarrier.link)
                    Text("卷挂载".localized).tag(DirectoryCarrier.volume)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(carrier == .volume
                     ? "在外置盘上创建不限容量的 APFS 卷并挂载到此目录，路径保持唯一。".localized
                     : "在原路径留下符号链接，轻量但同一份数据会有两个路径。".localized)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            directoryPickerRow(
                title: "本地目录 - 只支持迁移用户目录下的文件夹".localized,
                value: localURL?.path ?? "未选择".localized,
                buttonTitle: "选择本地目录".localized,
                buttonIcon: "folder.badge.plus",
                action: chooseLocalDirectory
            )

            if carrier == .link {
                if !driveRegistry.drives.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("快速选择已接入外置盘".localized)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(driveRegistry.drives) { drive in
                                    let isSelected = externalBaseURL.map {
                                        DiskEjectionController.standardizedPath($0.path) == drive.path
                                    } ?? false
                                    let online = ExternalDriveRegistry.isDriveOnline(
                                        drive,
                                        suppressed: diskEjection.suppressesVolumeAccess(at: drive.url)
                                    )
                                    Button {
                                        guard online else { return }
                                        externalBaseURL = drive.url
                                        errorMessage = nil
                                    } label: {
                                        HStack(spacing: 5) {
                                            Circle()
                                                .fill(online ? Color.green : Color.secondary.opacity(0.45))
                                                .frame(width: 6, height: 6)
                                            Text(verbatim: drive.displayName)
                                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                                .foregroundColor(isSelected ? .white : .primary)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.06))
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!online)
                                    .opacity(online ? 1.0 : 0.45)
                                    .help(drive.path)
                                }
                            }
                        }
                    }
                }

                directoryPickerRow(
                    title: "外部目标文件夹".localized,
                    value: externalBaseURL?.path ?? "未选择".localized,
                    buttonTitle: "选择外部目标文件夹".localized,
                    buttonIcon: "externaldrive.badge.plus",
                    action: chooseExternalBaseDirectory
                )

                if let finalDestinationURL {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("最终位置".localized)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                        Text(finalDestinationURL.path)
                            .font(.system(size: 12))
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .help(finalDestinationURL.path)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05))
                    .cornerRadius(8)
                }
            } else {
                // 与工具目录的「挂载迁移」一致：卷建在外置盘容器里，只需要那块盘。
                // 用带勾选的卡片而不是 Picker：菜单式选择在表单里看不出「当前选的是哪块」。
                VStack(alignment: .leading, spacing: 6) {
                    Text("外置磁盘".localized)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                    if volumeCandidates.isEmpty {
                        Text("尚未选择目标存储，请先在侧栏的目标存储里选一块外置盘。".localized)
                            .font(.system(size: 12))
                            .foregroundColor(.orange)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(volumeCandidates) { candidate in
                                volumeCandidateRow(candidate)
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05))
                .cornerRadius(8)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundColor(.red)
            }

            if let ownershipNotice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                    Text(ownershipNotice)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08))
                .cornerRadius(8)
            }

            HStack {
                Spacer()
                Button(action: {
                    dismiss()
                }) {
                    sheetFooterLabel(title: "取消".localized, icon: "xmark")
                }
                .buttonStyle(.bordered)

                Button(action: {
                    add()
                }) {
                    sheetFooterLabel(title: "迁移".localized, icon: "arrow.right")
                }
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
                // 卷挂载不需要外部文件夹，用 externalBaseURL 判断会把它永久禁用。
                .disabled(operationState.blocksInteraction || localURL == nil || !canSubmit)
            }
        }
        .padding(24)
        .frame(width: 640)
    }

    private func directoryPickerRow(
        title: String,
        value: String,
        buttonTitle: String,
        buttonIcon: String,
        action: @escaping () -> Void
    ) -> some View {
        let placeholder = "未选择".localized

        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)

            HStack(spacing: 10) {
                Text(value)
                    .font(.system(size: 13))
                    .foregroundColor(value == placeholder ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.72))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.09), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .help(value)

                Button(action: action) {
                    HStack(spacing: 6) {
                        Image(systemName: buttonIcon)
                            .font(.system(size: 13, weight: .semibold))
                        Text(buttonTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .frame(minWidth: 154)
                    .background(Color.accentColor.opacity(0.09))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.18), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(buttonTitle)
            }
        }
    }

    private func sheetFooterLabel(title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
            Text(title)
                .fontWeight(.medium)
                .font(.system(size: 13))
        }
        .frame(minWidth: 82)
        .frame(height: 28)
    }

    private func chooseLocalDirectory() {
        let panelGuard = CustomDirLocalOpenPanelGuard(existingConfigs: existingConfigs)
        if let url = chooseDirectory(
            message: "选择要迁移的本地文件夹".localized,
            startingAt: FileManager.default.homeDirectoryForCurrentUser,
            localPanelGuard: panelGuard
        ) {
            do {
                try CustomDirValidator.validateLocalDirectory(
                    url,
                    existingConfigs: existingConfigs
                )
            } catch {
                localURL = nil
                errorMessage = error.localizedDescription
                return
            }

            localURL = url
            errorMessage = nil
        }
    }

    private func chooseExternalBaseDirectory() {
        if let url = chooseDirectory(message: "选择外部目标父文件夹".localized) {
            do {
                try CustomDirValidator.validateExternalBaseDirectory(url)
                if let localURL {
                    try CustomDirValidator.validate(
                        localURL: localURL,
                        externalBaseURL: url,
                        existingConfigs: existingConfigs
                    )
                }
            } catch {
                externalBaseURL = nil
                errorMessage = error.localizedDescription
                return
            }

            externalBaseURL = url
            errorMessage = nil
        }
    }

    private func chooseDirectory(
        message: String,
        startingAt directoryURL: URL? = nil,
        localPanelGuard: CustomDirLocalOpenPanelGuard? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.prompt = "选择文件夹".localized
        panel.message = message
        panel.directoryURL = directoryURL
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false

        let panelDelegate = localPanelGuard.map(CustomDirLocalOpenPanelDelegate.init)
        panel.delegate = panelDelegate
        let response = withExtendedLifetime(panelDelegate) {
            panel.runModal()
        }
        return response == .OK ? panel.url : nil
    }

    private func add() {
        // 忙碌时不能静默返回：按钮看起来能点却没反应，用户只会以为功能坏了。
        guard !operationState.blocksInteraction else {
            errorMessage = "其他操作正在进行，请稍后重试。".localized
            return
        }
        guard let localURL else {
            errorMessage = "请选择本地目录".localized
            return
        }

        // 卷挂载只需要一块外置盘；符号链接才需要外部目标文件夹。
        let baseURL: URL
        switch carrier {
        case .volume:
            guard let target = volumeTarget else {
                errorMessage = "尚未选择目标存储，请先在侧栏的目标存储里选一块外置盘。".localized
                return
            }
            baseURL = target.url.standardizedFileURL
        case .link:
            guard let externalBaseURL else {
                errorMessage = "请选择本地目录和外部目标文件夹".localized
                return
            }
            baseURL = externalBaseURL
        }

        do {
            try CustomDirValidator.validate(
                localURL: localURL,
                externalBaseURL: baseURL,
                existingConfigs: existingConfigs
            )
            let config = CustomDirConfig(localPath: localURL.path, externalBasePath: baseURL.path, carrier: carrier)
            if let callbackError = onMigrate(config, carrier) {
                errorMessage = callbackError
                return
            }
            if let matchedDrive = driveRegistry.drive(matching: baseURL),
               activeDriveURL.map({ DiskEjectionController.standardizedPath($0.path) }) != matchedDrive.path {
                onSwitchExternalDrive?(matchedDrive.url)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
