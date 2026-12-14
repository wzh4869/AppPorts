//
//  OverviewDashboardView.swift
//  AppPorts
//
//  Restrained macOS-native Overview dashboard: external storage health,
//  on-demand speed test, safe ejection, and zero-count-hidden migration overview.
//

import AppKit
import SwiftUI

@MainActor
struct OverviewDashboardView: View {
    let externalDriveURL: URL?
    let externalApps: [AppItem]
    let onSelectExternalDrive: () -> Void
    let onOpenAppsTab: () -> Void
    let onOpenSettingsTab: () -> Void
    let onRemountLibraryImage: () -> Void
    let onRefreshAll: () -> Void
    var onRepairSignature: (AppItem) -> Void = { _ in }

    @StateObject private var model = OverviewDashboardModel()
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var diskEjection = DiskEjectionController.shared
    @ObservedObject private var libraryImages = AppLibraryImageController.shared
    @ObservedObject private var permissionReadiness = PermissionReadiness.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var expandedCategories: Set<OverviewDashboardModel.CategoryKind> = []
    @State private var activeSheet: OverviewSheet?
    @State private var isQuittingAppsForCompact = false
    @State private var isQuittingAppsForEject = false
    @State private var isCheckingEjectBlockers = false
    @State private var showsReconnectVolumesPopover = false
    @State private var showsActiveExternalAppsPopover = false
    @State private var showsOfflineContentPopover = false

    private enum OverviewSheet: Identifiable {
        case pendingRecovery
        case eject(EjectGracefulQuitPrompt)
        case compact(CompactPrompt)

        var id: String {
            switch self {
            case .pendingRecovery: return "pending-recovery"
            case .eject(let prompt): return "eject-\(prompt.id.uuidString)"
            case .compact(let prompt): return "compact-\(prompt.id.uuidString)"
            }
        }
    }

    private struct CompactPrompt: Identifiable {
        let id = UUID()
        let target: ManualSparseCompactService.Target
        let runningApps: [ManualSparseCompactService.RunningApp]
    }

    private struct EjectGracefulQuitPrompt: Identifiable {
        let id = UUID()
        let driveURL: URL
        let apps: [OverviewDashboardModel.ActiveExternalApp]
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

    private var refreshSignature: String {
        let pauseIDs = diskEjection.pauses.map(\.id.uuidString).joined(separator: ",")
        let imagePausePaths = diskEjection.imagePauses.map(\.imagePath).joined(separator: ",")
        return "\(externalDriveURL?.path ?? "")-\(externalApps.count)-\(operations.recordsRevision)-\(libraryImages.record?.imagePath ?? "")-\(pauseIDs)-\(imagePausePaths)-\(isTargetSuppressed)"
    }

    private func refreshActiveExternalApps(debounceNanoseconds: UInt64 = 120_000_000) {
        model.refreshActiveExternalApps(
            externalDriveURL: externalDriveURL,
            legacyImageRecord: libraryImages.record,
            suppressVolumeAccess: isTargetSuppressed,
            debounceNanoseconds: debounceNanoseconds
        )
    }

    private func triggerModelRefresh() {
        model.refresh(
            externalDriveURL: externalDriveURL,
            externalApps: externalApps,
            legacyImageRecord: libraryImages.record,
            suppressVolumeAccess: isTargetSuppressed
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                headerRow
                if permissionReadiness.level == .failed || permissionReadiness.level == .warning {
                    permissionReminderSection
                }
                externalStorageSection
                if !model.attentionItems.isEmpty {
                    attentionSection
                }
                if !model.categories.isEmpty {
                    migratedContentSection
                } else if externalDriveURL != nil {
                    emptyMigratedNotice
                }
            }
            .padding(.horizontal, AppSettingsStyle.contentInset)
            .padding(.vertical, 22)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(AppSurfaceColors.canvas)
        .task(id: refreshSignature) {
            triggerModelRefresh()
        }
        .onChange(of: diskEjection.yieldRevision) { _ in
            model.yieldForEjection()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appPortsRecordsDidChange)) { _ in
            triggerModelRefresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)) { _ in
            model.yieldForEjection()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            triggerModelRefresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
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
        }
        .sheet(item: $activeSheet, onDismiss: { triggerModelRefresh() }) { sheet in
            switch sheet {
            case .pendingRecovery:
                DataMigrationTaskRecoveryView()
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
                    runningApps: prompt.runningApps,
                    isSubmitting: isQuittingAppsForCompact,
                    onCancel: { activeSheet = nil },
                    onConfirm: { startCompact(prompt) }
                )
            }
        }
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
            } else if let notice = model.statusNotice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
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

    private var headerSubtitle: String {
        let localAvail: String
        let fallbackLocal = StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/System/Volumes/Data"))
            ?? StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/"))
        if let local = model.drive?.localSpace ?? fallbackLocal {
            localAvail = LocalizedByteCountFormatter.string(fromByteCount: local.available)
        } else {
            localAvail = "—"
        }
        return String(
            format: "已迁移 %d 个应用、%d 项数据 · 本机剩余 %@".localized,
            model.totalAppsCount,
            model.totalDataItemsCount,
            localAvail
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
                Text(String(format: "%d 项".localized, model.attentionItems.count))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        ) {
            ForEach(Array(model.attentionItems.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider() }
                attentionRow(item)
            }
        }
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

    private func perform(_ action: OverviewDashboardModel.AttentionAction) {
        switch action {
        case .openPendingRecoverySheet:
            activeSheet = .pendingRecovery
        case .recheckAndRemount:
            onRefreshAll()
            triggerModelRefresh()
        case .revealInFinder(let url):
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url.deletingLastPathComponent())
            }
        case .openSettings:
            onOpenSettingsTab()
        case .openApps:
            onOpenAppsTab()
        case .repairSingleApp(let app):
            onRepairSignature(app)
        }
    }

    // MARK: - External Storage Section

    private var externalStorageSection: some View {
        AppSettingsGroup(title: "外置存储".localized) {
            if let drive = model.drive, let driveURL = externalDriveURL {
                driveIdentityRow(drive: drive, driveURL: driveURL)
                driveStatusBar(drive: drive)
                if let space = drive.space {
                    Divider()
                    capacityRow(space: space)
                }
                if drive.isOnline {
                    Divider()
                    speedBenchmarkRow(drive: drive, driveURL: driveURL)
                }
            } else {
                emptyDriveRow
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
        let isEjecting = diskEjection.isRequestingEjection && isTargetSuppressed
        let isPaused = pause != nil || isLegacyImagePaused
        let isReconnecting = model.reconnectProgress != nil

        let dotColor: Color = {
            if isEjecting || isPaused { return .orange }
            if isReconnecting { return .accentColor }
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
                }
                HStack(alignment: .center, spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                    Text(resolvedStatusText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(isEjecting || isPaused || isReconnecting ? .primary : .secondary)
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
                    model.yieldForEjection()
                    diskEjection.eject(at: nil, retrying: pause.id)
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
        } else {
            Button(drive.legacyImageRecord == nil ? "安全拔盘".localized : "卸载映像".localized) {
                requestSafeEjection(driveURL: driveURL)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!drive.isOnline || operations.isBusy || diskEjection.isWorking || model.reconnectProgress != nil)
        }
    }

    private func requestSafeEjection(driveURL: URL) {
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
                diskEjection.eject(at: driveURL)
            } else {
                activeSheet = .eject(EjectGracefulQuitPrompt(driveURL: driveURL, apps: blockers))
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
                    names.joined(separator: "、")
                )
                return
            } catch {
                activeSheet = nil
                model.errorMessage = error.localizedDescription
                return
            }
            activeSheet = nil
            model.yieldForEjection()
            diskEjection.eject(at: prompt.driveURL)
        }
    }

    // MARK: - Drive Status Bar

    @ViewBuilder
    private func driveStatusBar(drive: OverviewDashboardModel.DriveSnapshot) -> some View {
        if let progress = model.reconnectProgress {
            reconnectStatusBar(progress: progress)
        } else if drive.isOnline, !model.activeExternalApps.isEmpty {
            inUseStatusBar
        } else if !drive.isOnline, !model.offlineApps.isEmpty || !model.offlineVolumes.isEmpty {
            offlineStatusBar(drive: drive)
        }
    }

    private var statusBarPadding: EdgeInsets {
        EdgeInsets(top: 9, leading: AppSettingsStyle.rowHorizontalPadding, bottom: 9, trailing: AppSettingsStyle.rowHorizontalPadding)
    }

    private func reconnectStatusBar(progress: OverviewDashboardModel.ReconnectProgress) -> some View {
        let volumes = Array(progress.volumes.sorted { $0.isMounted && !$1.isMounted }.prefix(7))
        let summary: String = {
            if let name = progress.currentMountingName {
                return String(format: "已接回 %d/%d 项 · 正在挂载 %@".localized, progress.mountedCount, progress.totalCount, name)
            }
            return String(format: "已接回 %d/%d 项".localized, progress.mountedCount, progress.totalCount)
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 10) {
                statusLabel(dot: BreathingStatusDot(color: .accentColor), text: "接回中".localized)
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
            GeometryReader { proxy in
                let fraction = min(1, max(0, progress.fraction))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.12))
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(3.5, proxy.size.width * fraction))
                }
            }
            .frame(height: 3.5)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: progress.fraction)
        }
        .padding(statusBarPadding)
    }

    private var inUseStatusBar: some View {
        HStack(alignment: .center, spacing: 10) {
            statusLabel(dot: BreathingStatusDot(color: .green), text: "使用中".localized)
            iconCluster(
                Array(model.activeExternalApps.prefix(6)),
                image: { OverviewAppIconCache.shared.icon(forRunningApp: $0) },
                isEmphasized: { _ in true }
            )
            Text(String(format: "%d 个应用正在访问外置内容".localized, model.activeExternalApps.count))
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
                return String(format: "%d 个外置应用、%d 项数据卷".localized, appCount, volumeCount)
            }
            if appCount > 0 {
                return String(format: "%d 个外置应用".localized, appCount)
            }
            return String(format: "%d 项数据卷".localized, volumeCount)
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

    private func capacityRow(space: StorageSpaceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(
                    String(
                        format: "外置盘已用 %@ / %@".localized,
                        LocalizedByteCountFormatter.string(fromByteCount: space.used),
                        LocalizedByteCountFormatter.string(fromByteCount: space.total)
                    )
                )
                .font(.system(size: 12.5, weight: .medium))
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
                let fraction = min(1, max(0, space.usedFraction))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(4, proxy.size.width * fraction))
                }
            }
            .frame(height: 6)
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 13)
    }

    private func speedBenchmarkRow(drive: OverviewDashboardModel.DriveSnapshot, driveURL: URL) -> some View {
        let sampleLabel = ExternalDriveSpeedBenchmark.sampleSizeLabel(for: drive.fileSystem)
        let cached = model.currentBenchmarkResult(for: driveURL, suppressVolumeAccess: isTargetSuppressed)

        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("读写速度".localized)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(String(format: "按需测速（%@ 临时文件），不后台占用硬盘".localized, sampleLabel))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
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
                    Text(cached?.formattedSummary ?? "尚未测试".localized)
                        .font(.system(size: 13, weight: cached == nil ? .regular : .medium))
                        .foregroundStyle(cached == nil ? .secondary : .primary)
                        .monospacedDigit()
                    Button("测速".localized) {
                        model.runSpeedBenchmark(at: driveURL)
                    }
                    .buttonStyle(.bordered)
                    .disabled(operations.isBusy || diskEjection.isWorking || isTargetSuppressed)
                }
            }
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
                Text("点击行可展开明细，点击按钮直接打开对应工具或位置".localized)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        ) {
            ForEach(Array(model.categories.enumerated()), id: \.element.id) { index, category in
                if index > 0 { Divider() }
                categoryRow(category)
            }
        }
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

    private func categoryRow(_ category: OverviewDashboardModel.CategorySummary) -> some View {
        let isExpanded = expandedCategories.contains(category.kind)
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
                        }
                    }

                    categoryActions(for: category)
                }
                .fixedSize()
            }
            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !category.items.isEmpty else { return }
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isExpanded { expandedCategories.remove(category.kind) }
                    else { expandedCategories.insert(category.kind) }
                }
            }

            if isExpanded, !category.items.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(category.items) { item in
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(item.subtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            Text(item.status)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, 64)
                .padding(.trailing, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.02))
            }
        }
    }

    @ViewBuilder
    private func categoryActions(for category: OverviewDashboardModel.CategorySummary) -> some View {
        switch category.kind {
        case .apps:
            Button("管理应用".localized, action: onOpenAppsTab)
                .buttonStyle(.bordered)
        case .apfsVolumes:
            Button("磁盘工具".localized) {
                openDiskUtility()
            }
            .buttonStyle(.bordered)
        case .sparseImages:
            HStack(spacing: 8) {
                if let target = category.compactTarget {
                    Button("回收空间".localized) {
                        prepareCompactPrompt(for: target)
                    }
                    .buttonStyle(.bordered)
                    .disabled(operations.isBusy || diskEjection.isWorking)
                }
                if let url = category.revealURL {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Text(verbatim: "Finder")
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .retainedBackups:
            Button("管理旧副本".localized) { activeSheet = .pendingRecovery }
                .buttonStyle(.bordered)
        case .symlinks:
            if let url = category.revealURL {
                Button("打开目录".localized) {
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    // MARK: - Compact Flow & Utilities

    private func prepareCompactPrompt(for target: ManualSparseCompactService.Target) {
        let service = ManualSparseCompactService()
        let running = service.runningApps(for: target)
        activeSheet = .compact(CompactPrompt(target: target, runningApps: running))
    }

    private func startCompact(_ prompt: CompactPrompt) {
        guard !isQuittingAppsForCompact else { return }
        let service = ManualSparseCompactService()
        let target = prompt.target
        let running = prompt.runningApps

        isQuittingAppsForCompact = true
        Task {
            defer { isQuittingAppsForCompact = false }
            if !running.isEmpty {
                do {
                    try await service.requestGracefulQuit(for: running)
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
            MigrationTaskCenter.shared.submit(
                title: title,
                category: .directories,
                resources: resources,
                operation: { progress in
                    let outcome = try await service.compact(target, progress: progress)
                    if outcome.reclaimedBytes > 0 {
                        return String(
                            format: "已回收 %@ 空间，相关数据卷已自动挂回".localized,
                            LocalizedByteCountFormatter.string(fromByteCount: outcome.reclaimedBytes)
                        )
                    }
                    return "稀疏磁盘映像整理完成，相关数据卷已自动挂回".localized
                },
                completion: {
                    triggerModelRefresh()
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
    }
}

// MARK: - Confirmation Sheet for Manual Compact

private struct SparseCompactConfirmationSheet: View {
    let imageName: String
    let runningApps: [ManualSparseCompactService.RunningApp]
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(runningApps.isEmpty ? "确认回收映像空间".localized : "需要先关闭相关应用再回收空间".localized)
                    .font(.system(size: 15, weight: .semibold))
                Text(
                    runningApps.isEmpty
                        ? String(format: "整理「%@」期间会暂时卸载映像内的数据卷，完成后自动重新挂载。整理期间请不要打开相关应用。".localized, imageName)
                        : "回收空间会暂时卸载该映像内的数据卷，整理完成后会自动挂回。请先退出以下正在运行的应用（不会强制结束未保存工作）：".localized
                )
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if !runningApps.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(runningApps.enumerated()), id: \.element.id) { idx, app in
                        if idx > 0 { Divider() }
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name)
                                    .font(.system(size: 13, weight: .medium))
                                Text(app.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("运行中".localized)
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
                Button(runningApps.isEmpty ? "开始回收".localized : "退出应用并回收".localized, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(isSubmitting)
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
        if let name = progress.currentMountingName,
           name == volume.directoryName || name == volume.appName || name == volume.mountPointPath {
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
                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                Text("挂载中…".localized)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.accentColor)
        case .waiting:
            Text("等待中".localized)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }
}

private struct ActiveExternalAppsPopover: View {
    @ObservedObject var model: OverviewDashboardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                HStack(spacing: 7) {
                    BreathingStatusDot(color: .green)
                    Text(String(format: "正在使用外置内容（%d）".localized, model.activeExternalApps.count))
                        .font(.system(size: 13, weight: .semibold))
                }
                Spacer(minLength: 12)
                Text("退出不会强制关闭未保存文件".localized)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            let rows = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(model.activeExternalApps.enumerated()), id: \.offset) { index, app in
                    if index > 0 { Divider() }
                    row(app)
                }
            }
            if model.activeExternalApps.count > 6 {
                ScrollView { rows }
                    .frame(height: 280)
            } else {
                rows
            }
        }
        .padding(14)
        .frame(width: 400)
    }

    private func row(_ app: OverviewDashboardModel.ActiveExternalApp) -> some View {
        HStack(spacing: 10) {
            PopoverAppIcon(image: OverviewAppIconCache.shared.icon(forRunningApp: app), side: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: app.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: app.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("退出".localized) { model.quitSingleApp(app) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.vertical, 7)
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
                    sectionHeader("外置应用".localized, countText: String(format: "%d 个".localized, model.offlineApps.count))
                    LazyVGrid(columns: appGridColumns, alignment: .leading, spacing: 12) {
                        ForEach(Array(model.offlineApps.enumerated()), id: \.offset) { _, app in
                            appCell(app)
                        }
                    }
                }
                if !model.offlineVolumes.isEmpty {
                    if !model.offlineApps.isEmpty { Divider() }
                    sectionHeader("数据卷".localized, countText: String(format: "%d 项".localized, model.offlineVolumes.count))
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
                Text(verbatim: "\(volume.appName) · \(volume.directoryName)")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text((volume.mountPointPath as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            OverviewMonochromeBadge(text: volume.engineLabel)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Confirmation Sheet for Safe Ejection

private struct EjectGracefulQuitConfirmationSheet: View {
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
                            Text(verbatim: app.detail)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("运行中".localized)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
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
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
