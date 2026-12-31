import AppKit
import SwiftUI

/// Volume capacity is display-only; it does not authorize a migration or cleanup.
struct StorageSpaceSnapshot: Sendable {
    let total: Int64
    let available: Int64
    var used: Int64 { total - available }
    var usedFraction: Double { Double(used) / Double(total) }

    static func read(at directory: URL) -> Self? {
        var fresh = URL(fileURLWithPath: directory.path)
        fresh.removeAllCachedResourceValues()
        if directory.path.hasPrefix("/Volumes/") {
            guard let mount = DiskUtility.mountedVolumePath(containing: directory),
                  mount.hasPrefix("/Volumes/") else { return nil }
        }
        guard let values = try? fresh.resourceValues(forKeys: [.isDirectoryKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              values.isDirectory == true,
              let total = values.volumeTotalCapacity, total > 0,
              let available = values.volumeAvailableCapacity, available >= 0 else { return nil }
        return Self(total: Int64(total), available: min(Int64(available), Int64(total)))
    }
}

@MainActor
struct SidebarTargetSection: View {
    let directory: URL?
    let showsTarget: Bool
    let onChoose: () -> Void
    let onImageReady: (URL) -> Void
    var onUseDirectory: ((URL) -> Void)? = nil
    var onRemoveDrive: ((RegisteredExternalDrive) -> Void)? = nil
    @ObservedObject private var images = AppLibraryImageController.shared
    @ObservedObject private var registry: ExternalDriveRegistry
    @ObservedObject private var diskEjection: DiskEjectionController
    @ObservedObject private var operations = AppOperationState.shared
    @State private var isChooseHovered = false
    @State private var hoveredDriveID: String?
    @State private var liveStatusByID: [String: ExternalDriveLiveStatus]
    @State private var mountRevision = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let skipLiveProbe: Bool

    init(
        directory: URL?,
        showsTarget: Bool,
        onChoose: @escaping () -> Void,
        onImageReady: @escaping (URL) -> Void,
        onUseDirectory: ((URL) -> Void)? = nil,
        onRemoveDrive: ((RegisteredExternalDrive) -> Void)? = nil,
        registry: ExternalDriveRegistry? = nil,
        diskEjection: DiskEjectionController? = nil,
        initialLiveStatuses: [String: ExternalDriveLiveStatus]? = nil
    ) {
        self.directory = directory
        self.showsTarget = showsTarget
        self.onChoose = onChoose
        self.onImageReady = onImageReady
        self.onUseDirectory = onUseDirectory
        self.onRemoveDrive = onRemoveDrive
        _registry = ObservedObject(wrappedValue: registry ?? .shared)
        _diskEjection = ObservedObject(wrappedValue: diskEjection ?? .shared)
        _liveStatusByID = State(initialValue: initialLiveStatuses ?? [:])
        self.skipLiveProbe = initialLiveStatuses != nil
    }

    private var selectedImage: AppLibraryImageService.Record? {
        guard let directory, let record = images.record,
              directory.path == record.libraryPath || directory.path == record.mountPath else { return nil }
        return record
    }

    private var displayName: String {
        if let image = selectedImage {
            return URL(fileURLWithPath: image.imagePath).deletingPathExtension().lastPathComponent
        }
        return directory?.lastPathComponent ?? "未选择".localized
    }

    private var activeStandardizedPath: String? {
        directory.map { DiskEjectionController.standardizedPath($0.path) }
    }

    private var liveRefreshSignature: String {
        let driveIDs = registry.drives.map { "\($0.id):\($0.path)" }.joined(separator: ",")
        let suppressed = registry.drives
            .filter { diskEjection.suppressesVolumeAccess(at: $0.url) }
            .map(\.id)
            .joined(separator: ",")
        return "\(driveIDs)-\(suppressed)-\(mountRevision)-\(operations.recordsRevision)"
    }

    private var showsMultiDriveList: Bool {
        registry.drives.count >= 2
    }

    var body: some View {
        if showsTarget {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text("目标存储".localized)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if directory != nil {
                        Button(action: onChoose) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("添加外置存储".localized)
                        .accessibilityLabel("添加外置存储".localized)
                        .disabled(operations.blocksInteraction)
                    } else {
                        AppLibraryImageControls(onReady: onImageReady,
                                                onChooseLocation: onChoose,
                                                onUseDirectory: onUseDirectory,
                                                hasLocation: false)
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 6)
                if showsMultiDriveList {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(registry.drives) { drive in
                            sidebarDriveRow(drive)
                        }
                    }
                } else if let directory {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .center, spacing: 6) {
                            Text(verbatim: displayName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            HStack(spacing: 2) {
                                DiskEjectionControls(externalURL: directory, compact: true)
                                AppLibraryImageControls(onReady: onImageReady,
                                                        onChooseLocation: onChoose,
                                                        onUseDirectory: onUseDirectory,
                                                        hasLocation: true)
                            }
                            .controlSize(.small)
                        }
                        Text(verbatim: directory.path)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(directory.path)
                            .textSelection(.enabled)
                            .contextMenu {
                                Button("复制路径".localized) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(directory.path, forType: .string)
                                }
                            }
                    }
                    .padding(.horizontal, 6)
                } else {
                    Button(action: onChoose) {
                        HStack(spacing: 5) {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 11, weight: .medium))
                            Text("选择文件夹".localized)
                                .font(.system(size: 12, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(isChooseHovered ? 0.09 : 0.055))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .onHover { isChooseHovered = $0 }
                    .padding(.horizontal, 6)
                }
            }
            .task(id: liveRefreshSignature) {
                guard showsMultiDriveList, !skipLiveProbe else { return }
                let snapshotDrives = registry.drives
                let suppressedIDs = Set(snapshotDrives.compactMap {
                    diskEjection.suppressesVolumeAccess(at: $0.url) ? $0.id : nil
                })
                let computed = await Task.detached(priority: .utility) {
                    var result: [String: ExternalDriveLiveStatus] = [:]
                    for drive in snapshotDrives {
                        result[drive.id] = ExternalDriveRegistry.liveStatus(
                            for: drive,
                            suppressed: suppressedIDs.contains(drive.id)
                        )
                    }
                    return result
                }.value
                guard !Task.isCancelled else { return }
                liveStatusByID = computed
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
                mountRevision += 1
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
                mountRevision += 1
            }
        }
    }

    @ViewBuilder
    private func sidebarDriveRow(_ drive: RegisteredExternalDrive) -> some View {
        let isActive = activeStandardizedPath == drive.path
        let isHovered = hoveredDriveID == drive.id
        let live = liveStatusByID[drive.id]
        let isOnline = live?.isOnline ?? false
        let iconName: String = {
            if drive.isNetworkShare {
                return "externaldrive.connected.to.line.below"
            }
            if live != nil && !isOnline {
                return "externaldrive.badge.xmark"
            }
            return isActive ? "externaldrive.fill" : "externaldrive"
        }()
        let tooltipText: String = {
            var lines = [drive.path]
            if let live {
                if !live.isOnline {
                    lines.append("已离线".localized)
                } else if let avail = live.availableBytes {
                    let free = LocalizedByteCountFormatter.string(fromByteCount: avail)
                    lines.append("\(live.formatLabel) · " + String(format: "余 %@".localized, free))
                } else {
                    lines.append(live.formatLabel)
                }
            } else if let hint = drive.formatHint {
                lines.append(hint)
            }
            return lines.joined(separator: "\n")
        }()

        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 20)
                Text(verbatim: drive.displayName)
                    .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(
                isActive
                    ? Color.accentColor
                    : ((live != nil && !isOnline) ? Color.secondary.opacity(0.65) : Color.secondary)
            )
            Spacer(minLength: 4)
            if isActive {
                HStack(spacing: 2) {
                    DiskEjectionControls(externalURL: drive.url, compact: true)
                    AppLibraryImageControls(onReady: onImageReady,
                                            onChooseLocation: onChoose,
                                            onUseDirectory: onUseDirectory,
                                            hasLocation: true)
                }
                .controlSize(.small)
                .foregroundStyle(.secondary)
            } else if live != nil && !isOnline {
                Text("离线".localized)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 30)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isActive
                        ? Color.accentColor.opacity(0.12)
                        : (isHovered ? Color.primary.opacity(0.04) : .clear)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { inside in
            hoveredDriveID = inside ? drive.id : nil
        }
        .animation(reduceMotion ? nil : AppMotion.interaction, value: isHovered)
        .onTapGesture {
            guard !isActive, !operations.blocksInteraction else { return }
            onUseDirectory?(drive.url)
        }
        .help(tooltipText)
        .contextMenu {
            if isOnline {
                Button("在 Finder 中显示".localized) {
                    NSWorkspace.shared.activateFileViewerSelecting([drive.url])
                }
            }
            Button("复制路径".localized) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(drive.path, forType: .string)
            }
            Divider()
            Button("从列表移除".localized, role: .destructive) {
                if let onRemoveDrive {
                    onRemoveDrive(drive)
                } else {
                    registry.remove(id: drive.id)
                }
            }
            .disabled(operations.blocksInteraction)
        }
    }
}

@MainActor
struct SidebarStorageSection: View {
    let directory: URL?
    let showsTarget: Bool
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var diskEjection = DiskEjectionController.shared
    @State private var localSpace: StorageSpaceSnapshot?
    @State private var targetSpace: StorageSpaceSnapshot?
    @State private var cachedTargetSpaceByPath: [String: StorageSpaceSnapshot] = [:]
    @State private var hasReadLocal = false
    @State private var hasReadTarget = false
    @State private var volumeRevision = 0
    @State private var unmountingVolumePaths: Set<String> = []
    @State private var unmountGraceTasks: [String: Task<Void, Never>] = [:]

    private var isTargetSuppressed: Bool {
        guard let directory else { return false }
        if diskEjection.suppressesVolumeAccess(at: directory) { return true }
        return unmountingVolumePaths.contains { DiskEjectionController.path(directory.path, isWithin: $0) }
    }

    private var storageTaskID: String {
        "\(showsTarget)-\(directory?.path ?? "")-\(operations.recordsRevision)-\(volumeRevision)-\(isTargetSuppressed)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            spaceUsage(title: "本机磁盘".localized, snapshot: localSpace,
                       hasRead: hasReadLocal)
            if showsTarget, let directory {
                let targetTitle = ExternalDriveRegistry.shared.drives.count >= 2
                    ? (ExternalDriveRegistry.shared.drive(matching: directory)?.displayName ?? directory.lastPathComponent)
                    : "目标存储".localized
                spaceUsage(title: targetTitle, snapshot: targetSpace, hasRead: hasReadTarget)
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 6)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)) { notification in
            guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            let volumePath = DiskEjectionController.standardizedPath(volumeURL.path)
            unmountingVolumePaths.insert(volumePath)
            unmountGraceTasks[volumePath]?.cancel()
            unmountGraceTasks[volumePath] = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                unmountingVolumePaths.remove(volumePath)
                unmountGraceTasks.removeValue(forKey: volumePath)
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { notification in
            if let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                let volumePath = DiskEjectionController.standardizedPath(volumeURL.path)
                unmountingVolumePaths.remove(volumePath)
                unmountGraceTasks.removeValue(forKey: volumePath)?.cancel()
            } else {
                unmountingVolumePaths.removeAll()
                unmountGraceTasks.values.forEach { $0.cancel() }
                unmountGraceTasks.removeAll()
            }
            volumeRevision += 1
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { notification in
            if let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                let volumePath = DiskEjectionController.standardizedPath(volumeURL.path)
                unmountingVolumePaths.remove(volumePath)
                unmountGraceTasks.removeValue(forKey: volumePath)?.cancel()
            } else {
                unmountingVolumePaths.removeAll()
                unmountGraceTasks.values.forEach { $0.cancel() }
                unmountGraceTasks.removeAll()
            }
            volumeRevision += 1
        }
        .onDisappear {
            unmountGraceTasks.values.forEach { $0.cancel() }
            unmountGraceTasks.removeAll()
            unmountingVolumePaths.removeAll()
        }
        .task(id: storageTaskID) {
            let target = showsTarget ? directory : nil
            let targetKey = target.map { DiskEjectionController.standardizedPath($0.path) }
            let suppressed = isTargetSuppressed
            if let targetKey, let cached = cachedTargetSpaceByPath[targetKey] {
                targetSpace = cached
                hasReadTarget = true
            } else if !suppressed || target == nil {
                hasReadTarget = false
                targetSpace = nil
            }
            while !Task.isCancelled {
                let local = await Task.detached(priority: .utility) {
                    let dataVolume = URL(fileURLWithPath: "/System/Volumes/Data")
                    return StorageSpaceSnapshot.read(at: dataVolume)
                        ?? StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/"))
                }.value
                guard !Task.isCancelled else { return }
                localSpace = local
                hasReadLocal = true
                if suppressed {
                    if let target, DiskEjectionController.mountedExternalVolumeRoot(for: target) == nil {
                        targetSpace = nil
                        hasReadTarget = true
                    }
                } else {
                    let external = await Task.detached(priority: .utility) {
                        target.flatMap { StorageSpaceSnapshot.read(at: $0) }
                    }.value
                    guard !Task.isCancelled else { return }
                    targetSpace = external
                    hasReadTarget = true
                    if let targetKey, let external {
                        cachedTargetSpaceByPath[targetKey] = external
                    }
                }
                do { try await Task.sleep(nanoseconds: 5_000_000_000) }
                catch { return }
            }
        }
    }

    private func spaceUsage(title: String, snapshot: StorageSpaceSnapshot?, hasRead: Bool) -> some View {
        let formattingLocale = LanguageManager.shared.formattingLocale
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer(minLength: 4)
                if let snapshot {
                    Text(snapshot.usedFraction.formatted(.percent.precision(.fractionLength(0)).locale(formattingLocale)))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let snapshot {
                capacityBar(fraction: snapshot.usedFraction, label: title, locale: formattingLocale)
                capacitySummary(for: snapshot)
            } else {
                Text(hasRead ? "无法读取".localized : "正在检查…".localized).foregroundStyle(.secondary)
            }
        }
    }

    private func capacityBar(fraction: Double, label: String, locale: Locale) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Rectangle().fill(Color.accentColor)
                    .frame(width: geometry.size.width * fraction)
            }
            .clipShape(Capsule())
        }
        .frame(height: 5)
        .accessibilityLabel(label + " · " + "使用率".localized)
        .accessibilityValue(fraction.formatted(.percent.locale(locale)))
    }

    private func usedAndTotalHelpText(for snapshot: StorageSpaceSnapshot) -> String {
        let usedSize = LocalizedByteCountFormatter.string(fromByteCount: snapshot.used)
        let totalSize = LocalizedByteCountFormatter.string(fromByteCount: snapshot.total)
        return "已用".localized + " " + usedSize + " · " + "总容量".localized + " " + totalSize
    }

    private func capacitySummary(for snapshot: StorageSpaceSnapshot) -> some View {
        let availableSize = LocalizedByteCountFormatter.string(fromByteCount: snapshot.available)
        return HStack(spacing: 4) {
            Text("空余".localized)
            Text(availableSize).monospacedDigit()
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .help(usedAndTotalHelpText(for: snapshot))
    }
}
