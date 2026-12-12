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
    @ObservedObject private var images = AppLibraryImageController.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle
    @State private var isChooseHovered = false
    @State private var isCardHovered = false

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

    var body: some View {
        if showsTarget {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: selectedImage != nil ? "opticaldiscdrive" : "server.rack")
                            .font(AppIconMetrics.actionSemibold)
                            .foregroundStyle(glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle))
                        Text("目标存储".localized)
                            .fontWeight(.medium)
                            .lineLimit(1)
                    }
                    .font(AppTypography.caption)
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    HStack(spacing: 3) {
                        if let directory {
                            DiskEjectionControls(externalURL: directory, compact: true)
                        }
                        AppLibraryImageControls(
                            onReady: onImageReady,
                            onChooseLocation: onChoose,
                            onUseDirectory: onUseDirectory,
                            hasLocation: directory != nil
                        )
                    }
                    .controlSize(.small)
                }
                if let directory {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: displayName)
                            .font(AppTypography.cardTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: directory.path)
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary.opacity(0.88))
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
                } else {
                    Button(action: onChoose) {
                        HStack(spacing: 5) {
                            Image(systemName: "folder.badge.plus")
                                .font(AppIconMetrics.action)
                            Text("选择文件夹".localized)
                                .font(AppTypography.secondaryMedium)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .modifier(SidebarChooseButtonSurface(isClassic: visualStyle == .classic, isHovered: isChooseHovered))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(AppPressButtonStyle())
                    .foregroundStyle(
                        visualStyle == .classic
                            ? glassTheme.primaryCTAForeground(for: colorScheme, visualStyle: .classic)
                            : glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle)
                    )
                    .onHover { isChooseHovered = $0 }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .modifier(
                AppLiquidGlassShapeModifier(
                    shape: RoundedRectangle(cornerRadius: 13, style: .continuous),
                    tint: directory != nil ? .accentColor : nil,
                    interactive: true,
                    isHovered: isCardHovered,
                    isEnabled: true,
                    showsShadow: false
                )
            )
            .animation(reduceMotion ? nil : AppMotion.interaction, value: isCardHovered)
            .onHover { isCardHovered = $0 }
        }
    }
}

private struct SidebarChooseButtonSurface: ViewModifier {
    let isClassic: Bool
    let isHovered: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isClassic {
            content.appVectorGlassCapsule(tint: .accentColor, isProminent: true, isHovered: isHovered)
        } else {
            content.appLiquidGlassCapsule(tint: .accentColor, interactive: true, isHovered: isHovered)
        }
    }
}

/// 侧边栏卡片标题栏独立紧凑图标控件修饰器（无胶囊外框，悬停时仅高亮单个图标）。
struct SidebarCompactIconControlModifier: ViewModifier {
    let isHovered: Bool
    let isDisabled: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var foregroundColor: Color {
        if isDisabled { return .secondary.opacity(0.42) }
        return isHovered ? .primary : .secondary
    }

    private var hoverFill: Color {
        guard isHovered, !isDisabled else { return .clear }
        return colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.06)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        content
            .foregroundColor(foregroundColor)
            .tint(foregroundColor)
            .background(shape.fill(hoverFill))
            .contentShape(shape)
    }
}

extension View {
    func sidebarCompactIconControl(isHovered: Bool, isDisabled: Bool) -> some View {
        modifier(SidebarCompactIconControlModifier(isHovered: isHovered, isDisabled: isDisabled))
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
    @State private var hasReadLocal = false
    @State private var hasReadTarget = false
    @State private var volumeRevision = 0
    @State private var unmountingVolumePaths: Set<String> = []
    @State private var unmountGraceTask: Task<Void, Never>?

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
            spaceUsage(title: "本机磁盘".localized, icon: "internaldrive", snapshot: localSpace,
                       hasRead: hasReadLocal)
            if showsTarget, directory != nil {
                spaceUsage(title: "目标存储".localized, icon: "server.rack", snapshot: targetSpace, hasRead: hasReadTarget)
            }
        }
        .font(AppTypography.caption)
        .padding(.horizontal, 3)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)) { notification in
            guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            let volumePath = DiskEjectionController.standardizedPath(volumeURL.path)
            unmountingVolumePaths.insert(volumePath)
            unmountGraceTask?.cancel()
            unmountGraceTask = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                unmountingVolumePaths.remove(volumePath)
                unmountGraceTask = nil
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { notification in
            if let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                unmountingVolumePaths.remove(DiskEjectionController.standardizedPath(volumeURL.path))
            } else {
                unmountingVolumePaths.removeAll()
            }
            if unmountingVolumePaths.isEmpty {
                unmountGraceTask?.cancel()
                unmountGraceTask = nil
            }
            volumeRevision += 1
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { notification in
            if let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                unmountingVolumePaths.remove(DiskEjectionController.standardizedPath(volumeURL.path))
            } else {
                unmountingVolumePaths.removeAll()
            }
            if unmountingVolumePaths.isEmpty {
                unmountGraceTask?.cancel()
                unmountGraceTask = nil
            }
            volumeRevision += 1
        }
        .onDisappear {
            unmountGraceTask?.cancel()
            unmountGraceTask = nil
            unmountingVolumePaths.removeAll()
        }
        .task(id: storageTaskID) {
            let target = showsTarget ? directory : nil
            let suppressed = isTargetSuppressed
            if !suppressed || target == nil {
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
                }
                do { try await Task.sleep(nanoseconds: 5_000_000_000) }
                catch { return }
            }
        }
    }

    private func spaceUsage(title: String, icon: String, snapshot: StorageSpaceSnapshot?, hasRead: Bool) -> some View {
        let formattingLocale = LanguageManager.shared.formattingLocale
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(AppIconMetrics.badge)
                    .foregroundStyle(.secondary)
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
        AppLiquidGlassProgressBar(fraction: fraction, height: 6)
            .accessibilityElement()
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
