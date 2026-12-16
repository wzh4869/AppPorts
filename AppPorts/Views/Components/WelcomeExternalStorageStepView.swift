//
//  WelcomeExternalStorageStepView.swift
//  AppPorts
//
//  欢迎引导第 4 步「选择外部存储」：列出已连接的外置硬盘，选盘默认落到
//  `<卷根目录>/AppPorts`（方案 A），同时支持「更改文件夹…」自定义路径或直接跳过。
//

import AppKit
import SwiftUI

// MARK: - 欢迎页外部存储模型与纯逻辑

enum WelcomeExternalStorage {
    static let defaultFolderName = "AppPorts"

    struct VolumeOption: Identifiable, Equatable, Sendable {
        enum Format: Equatable, Sendable {
            case apfs
            case encryptedAPFS
            case exFAT
            case hfsPlus
            case ntfs
            case network(String)
            case other(String)

            var isNativeAPFS: Bool {
                self == .apfs || self == .encryptedAPFS
            }

            var displayName: String {
                switch self {
                case .apfs: return "APFS"
                case .encryptedAPFS: return "APFS（已加密）".localized
                case .exFAT: return "ExFAT"
                case .hfsPlus: return "HFS+"
                case .ntfs: return "NTFS"
                case .network(let raw):
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? "网络共享".localized : trimmed.uppercased()
                case .other(let raw):
                    return LaunchReadinessChecker.filesystemDisplayName(raw) ?? "未知格式".localized
                }
            }
        }

        let id: String
        let name: String
        let mountURL: URL
        let format: Format
        let availableBytes: Int64?
        let totalBytes: Int64?

        var defaultTargetURL: URL {
            WelcomeExternalStorage.defaultTargetURL(forVolumeAt: mountURL)
        }
    }

    struct Selection: Equatable, Sendable {
        let targetURL: URL
        let displayName: String
        let format: VolumeOption.Format
        let isCustomFolder: Bool

        var volumeID: String? {
            guard !isCustomFolder else { return nil }
            return targetURL.deletingLastPathComponent().standardizedFileURL.path
        }
    }

    /// 方案 A：选择某块外置硬盘时，默认指向该卷下的 `AppPorts` 专用文件夹，
    /// 避免把迁移的应用与配置散落在磁盘根目录。
    static func defaultTargetURL(forVolumeAt volumeURL: URL) -> URL {
        volumeURL.standardizedFileURL.appendingPathComponent(defaultFolderName, isDirectory: true)
    }

    /// 选中外置卷时构建方案 A 默认选择对象。
    static func selection(for volume: VolumeOption) -> Selection {
        Selection(
            targetURL: volume.defaultTargetURL,
            displayName: volume.name,
            format: volume.format,
            isCustomFolder: false
        )
    }

    /// 确认并写入用户选择到 `UserDefaults`。
    /// - 选中目录尚不存在时自动创建（例如首次选中 `<卷>/AppPorts`）；
    /// - 选择为 `nil`（跳过 / 暂不选择）时清除已保存键。
    static func prepareAndPersistSelection(
        _ selection: Selection?,
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard
    ) throws {
        guard let selection else {
            defaults.removeObject(forKey: LaunchReadinessChecker.externalDrivePathKey)
            return
        }

        let targetURL = selection.targetURL.standardizedFileURL
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: targetURL.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSFileWriteUnknownError,
                    userInfo: [
                        NSLocalizedDescriptionKey: String(
                            format: "目标路径不是文件夹：%@".localized,
                            targetURL.path
                        )
                    ]
                )
            }
        } else {
            try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
        }

        defaults.set(targetURL.path, forKey: LaunchReadinessChecker.externalDrivePathKey)
    }

    /// 探测当前已挂载的可写外置物理卷与网络共享卷。
    static func discoverVolumes(
        fileManager: FileManager = .default,
        disk: DiskUtility = DiskUtility()
    ) async -> [VolumeOption] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeLocalizedNameKey,
            .volumeIsInternalKey,
            .volumeIsLocalKey,
            .volumeIsReadOnlyKey,
            .volumeIsBrowsableKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey
        ]
        let roots = fileManager.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? []

        var options: [VolumeOption] = []
        for root in roots {
            let standardized = root.standardizedFileURL
            guard standardized.path != "/" else { continue }
            guard let values = try? standardized.resourceValues(forKeys: keys),
                  values.volumeIsReadOnly == false,
                  values.volumeIsBrowsable != false else { continue }

            let isLocal = values.volumeIsLocal ?? true
            if isLocal {
                guard values.volumeIsInternal == false,
                      SignatureBackupStorage.isPhysicalExternalVolume(standardized) else { continue }
            }

            let format = await detectFormat(at: standardized, disk: disk)
            let name = values.volumeLocalizedName ?? values.volumeName ?? standardized.lastPathComponent
            let available: Int64? = values.volumeAvailableCapacityForImportantUsage
                ?? values.volumeAvailableCapacity.map(Int64.init)
            let total: Int64? = values.volumeTotalCapacity.map(Int64.init)

            options.append(VolumeOption(
                id: standardized.path,
                name: name,
                mountURL: standardized,
                format: format,
                availableBytes: available,
                totalBytes: total
            ))
        }

        return options.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 识别任意路径所在卷的文件系统格式（含 APFS 加密检测）。
    static func detectFormat(at url: URL, disk: DiskUtility = DiskUtility()) async -> VolumeOption.Format {
        let detected = BackingEngineRouter.detectFileSystem(at: url)
        switch detected {
        case .apfs:
            let volumePath = DiskUtility.mountedVolumePath(containing: url) ?? url.path
            if let info = try? await disk.volumeInfo(for: volumePath), info.isEncrypted {
                return .encryptedAPFS
            }
            return .apfs
        case .exFAT:
            return .exFAT
        case .hfsPlus:
            return .hfsPlus
        case .ntfs:
            return .ntfs
        case .network(let raw):
            return .network(raw)
        case .other(let raw):
            return .other(raw)
        case nil:
            return .other("")
        }
    }

    /// 恢复此前已保存的外部存储选择（例如从第 5 步点「上一步」返回时）。
    static func restoreSavedSelection(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        volumes: [VolumeOption],
        disk: DiskUtility = DiskUtility()
    ) async -> Selection? {
        guard let savedPath = defaults.string(forKey: LaunchReadinessChecker.externalDrivePathKey),
              !savedPath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: savedPath).standardizedFileURL
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        if let matchedVolume = volumes.first(where: { $0.defaultTargetURL.standardizedFileURL == url }) {
            return selection(for: matchedVolume)
        }

        let format = await detectFormat(at: url, disk: disk)
        let volumeName = DiskUtility.mountedVolumePath(containing: url).map {
            URL(fileURLWithPath: $0).lastPathComponent
        }
        let displayName = url.lastPathComponent.isEmpty ? (volumeName ?? url.path) : url.lastPathComponent
        return Selection(
            targetURL: url,
            displayName: displayName,
            format: format,
            isCustomFolder: true
        )
    }
}

// MARK: - 欢迎页第 4 步视图

struct WelcomeExternalStorageStepView: View {
    @Binding var selection: WelcomeExternalStorage.Selection?
    @Binding var errorMessage: String?

    @State private var volumes: [WelcomeExternalStorage.VolumeOption] = []
    @State private var isLoading = true
    @State private var hasRestoredInitialSelection = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isLoading && volumes.isEmpty {
                loadingCard
            } else if volumes.isEmpty {
                emptyCard
            } else {
                volumeListCard
            }

            summaryRow

            if let errorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(AppSettingsStyle.error)
                        .padding(.top, 1)
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(AppSettingsStyle.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
            }

            footerControlRow
        }
        .task {
            await reloadVolumes(restoreSavedIfNeeded: !hasRestoredInitialSelection)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            Task { await reloadVolumes(restoreSavedIfNeeded: false) }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            Task { await reloadVolumes(restoreSavedIfNeeded: false) }
        }
    }

    private var loadingCard: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("正在检测外部存储…".localized)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private var emptyCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "externaldrive.badge.questionmark")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text("未检测到外置硬盘".localized)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("现在连接外置硬盘会自动刷新，或点击下方「更改文件夹…」指定位置，也可以直接跳过稍后设置。".localized)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private var volumeListCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(volumes.enumerated()), id: \.element.id) { idx, volume in
                volumeRow(volume)
                if idx < volumes.count - 1 {
                    Divider().padding(.leading, 46)
                }
            }
        }
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private func volumeRow(_ volume: WelcomeExternalStorage.VolumeOption) -> some View {
        let isSelected = selection?.volumeID == volume.id
        return Button {
            errorMessage = nil
            withAnimation(.easeInOut(duration: 0.15)) {
                selection = WelcomeExternalStorage.selection(for: volume)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: volumeIconName(for: volume.format))
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(volume.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(volume.format.displayName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }

                    if let capacityText = capacitySubtitle(for: volume) {
                        Text(capacityText)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.22))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .background(isSelected ? Color.accentColor.opacity(0.06) : Color.clear)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var summaryRow: some View {
        if let selection {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(selection.format.isNativeAPFS ? AppSettingsStyle.success : Color.accentColor)
                    .font(.system(size: 13))
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(summaryTitle(for: selection))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(summaryDetail(for: selection))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
        } else {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "externaldrive")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 12.5))
                    .padding(.top, 1)
                Text("未选择外部存储。可以直接点右下角「跳过」，进入主界面后再连接并选择硬盘。".localized)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
        }
    }

    private var footerControlRow: some View {
        HStack(spacing: 12) {
            Button(action: pickCustomFolder) {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                    Text("更改文件夹…".localized)
                }
                .font(.system(size: 12.5))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if selection != nil {
                Button("暂不选择".localized) {
                    errorMessage = nil
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selection = nil
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if let selection {
                Text(selection.targetURL.path)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(selection.targetURL.path)
            }
        }
        .padding(.top, 2)
    }

    private func volumeIconName(for format: WelcomeExternalStorage.VolumeOption.Format) -> String {
        switch format {
        case .encryptedAPFS:
            return "externaldrive.fill.badge.checkmark"
        case .network:
            return "externaldrive.connected.to.line.below.fill"
        default:
            return "externaldrive.fill"
        }
    }

    private func capacitySubtitle(for volume: WelcomeExternalStorage.VolumeOption) -> String? {
        switch (volume.availableBytes, volume.totalBytes) {
        case let (available?, total?):
            return String(
                format: "%@ 可用 · 共 %@".localized,
                LocalizedByteCountFormatter.string(fromByteCount: available),
                LocalizedByteCountFormatter.string(fromByteCount: total)
            )
        case let (available?, nil):
            return String(
                format: "可用 %@".localized,
                LocalizedByteCountFormatter.string(fromByteCount: available)
            )
        default:
            return nil
        }
    }

    private func summaryTitle(for selection: WelcomeExternalStorage.Selection) -> String {
        switch selection.format {
        case .apfs:
            return String(
                format: "已选「%@」（APFS）— 原生 APFS 卷，支持全部迁移".localized,
                selection.displayName
            )
        case .encryptedAPFS:
            return String(
                format: "已选「%@」（已加密 APFS）— 原生 APFS 卷，支持全部迁移".localized,
                selection.displayName
            )
        default:
            return String(
                format: "已选「%@」（%@）— 通过稀疏磁盘映像免格盘支持全部迁移".localized,
                selection.displayName,
                selection.format.displayName
            )
        }
    }

    private func summaryDetail(for selection: WelcomeExternalStorage.Selection) -> String {
        switch selection.format {
        case .apfs:
            return "应用本体、普通目录与沙盒容器（如聊天记录）均直接使用原生 APFS 卷，性能最佳。".localized
        case .encryptedAPFS:
            return "支持全部迁移方式；首次迁移容器时会为新建数据卷设置密码，可保存到本机钥匙串。".localized
        default:
            return "无需格式化这块盘。沙盒容器与卷挂载会自动通过 APFS 稀疏磁盘映像（.sparsebundle）完成；高频大体积应用建议优先选用原生 APFS 盘。".localized
        }
    }

    private func pickCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择".localized
        if let current = selection?.targetURL {
            panel.directoryURL = FileManager.default.fileExists(atPath: current.path)
                ? current
                : current.deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        errorMessage = nil
        let standardized = url.standardizedFileURL
        Task {
            let format = await WelcomeExternalStorage.detectFormat(at: standardized)
            let matched = volumes.first { $0.defaultTargetURL.standardizedFileURL == standardized }
            let next: WelcomeExternalStorage.Selection
            if let matched {
                next = WelcomeExternalStorage.selection(for: matched)
            } else {
                next = WelcomeExternalStorage.Selection(
                    targetURL: standardized,
                    displayName: standardized.lastPathComponent.isEmpty ? standardized.path : standardized.lastPathComponent,
                    format: format,
                    isCustomFolder: true
                )
            }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.15)) {
                    selection = next
                }
            }
        }
    }

    private func reloadVolumes(restoreSavedIfNeeded: Bool) async {
        let discovered = await WelcomeExternalStorage.discoverVolumes()
        var restored: WelcomeExternalStorage.Selection?
        if restoreSavedIfNeeded && selection == nil {
            restored = await WelcomeExternalStorage.restoreSavedSelection(volumes: discovered)
        }
        await MainActor.run {
            volumes = discovered
            isLoading = false
            if restoreSavedIfNeeded {
                hasRestoredInitialSelection = true
                if let restored {
                    selection = restored
                }
            } else if let current = selection, !current.isCustomFolder,
                      !discovered.contains(where: { $0.id == current.volumeID }) {
                selection = nil
            }
        }
    }
}
