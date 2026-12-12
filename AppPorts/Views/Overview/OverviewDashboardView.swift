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

    @StateObject private var model = OverviewDashboardModel()
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var diskEjection = DiskEjectionController.shared
    @ObservedObject private var libraryImages = AppLibraryImageController.shared
    @ObservedObject private var permissionReadiness = PermissionReadiness.shared

    @State private var expandedCategories: Set<OverviewDashboardModel.CategoryKind> = []
    @State private var compactPrompt: CompactPrompt?
    @State private var isQuittingAppsForCompact = false

    private struct CompactPrompt: Identifiable {
        let id = UUID()
        let target: ManualSparseCompactService.Target
        let runningApps: [ManualSparseCompactService.RunningApp]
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
        .sheet(item: $compactPrompt) { prompt in
            SparseCompactConfirmationSheet(
                imageName: prompt.target.displayName,
                runningApps: prompt.runningApps,
                isSubmitting: isQuittingAppsForCompact,
                onCancel: { compactPrompt = nil },
                onConfirm: { startCompact(prompt) }
            )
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
            if let notice = model.statusNotice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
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

    // MARK: - External Storage Section

    private var externalStorageSection: some View {
        AppSettingsGroup(title: "外置存储".localized) {
            if let drive = model.drive, let driveURL = externalDriveURL {
                driveIdentityRow(drive: drive, driveURL: driveURL)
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

        let dotColor: Color = {
            if isEjecting || isPaused { return .orange }
            return drive.isOnline ? .green : Color.secondary.opacity(0.5)
        }()

        let resolvedStatusText: String = {
            if isEjecting {
                return "正在请求弹出，自动挂载已暂停。".localized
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
                        .foregroundStyle(isEjecting || isPaused ? .primary : .secondary)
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
                .disabled(model.isRefreshing || operations.isBusy || diskEjection.isRequestingEjection)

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
                model.yieldForEjection()
                diskEjection.eject(at: driveURL)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!drive.isOnline || operations.isBusy || diskEjection.isWorking)
        }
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
        compactPrompt = CompactPrompt(target: target, runningApps: running)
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
                    compactPrompt = nil
                    model.errorMessage = error.localizedDescription
                    return
                }
            }
            compactPrompt = nil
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
