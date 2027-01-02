//
//  MigrationTargetDrivePickerSheet.swift
//  AppPorts
//
//  Unified macOS-native target drive selector for multi-drive environments,
//  plus the Overview folder drop confirmation sheet.
//

import AppKit
import SwiftUI

/// Live option row rendered inside multi-drive migration pickers.
struct MigrationTargetDriveOption: Identifiable, Equatable, Sendable {
    let drive: RegisteredExternalDrive
    let isOnline: Bool
    let formatLabel: String
    let availableBytes: Int64?
    let isEncrypted: Bool
    let isCurrentActive: Bool

    var id: String { drive.id }

    func isSelectable(requireNonEncrypted: Bool) -> Bool {
        guard isOnline else { return false }
        if requireNonEncrypted && isEncrypted { return false }
        return true
    }

    func subtitle(forVolumeMigration: Bool) -> String {
        if !isOnline {
            return String(format: "%@ · 当前已离线".localized, drive.path)
        }
        if forVolumeMigration && isEncrypted {
            return String(format: "%@ · 加密磁盘暂不支持创建卷".localized, drive.path)
        }
        if let availableBytes {
            let free = LocalizedByteCountFormatter.string(fromByteCount: availableBytes)
            return String(format: "%@ · 可用 %@".localized, drive.path, free)
        }
        return drive.path
    }
}

enum MigrationTargetDriveLoader {
    /// Builds live options for all registered external drives off MainActor,
    /// strictly honoring `DiskEjectionController` suppression.
    @MainActor
    static func loadOptions(
        activeDriveURL: URL?,
        registry: ExternalDriveRegistry? = nil,
        diskEjection: DiskEjectionController? = nil,
        includeEncryptionProbe: Bool = false
    ) async -> [MigrationTargetDriveOption] {
        let resolvedRegistry = registry ?? .shared
        let resolvedDiskEjection = diskEjection ?? .shared
        let drives = resolvedRegistry.drives
        let activePath = activeDriveURL.map { DiskEjectionController.standardizedPath($0.path) }
        let suppressedIDs: Set<String> = Set(drives.compactMap { drive in
            resolvedDiskEjection.suppressesVolumeAccess(at: drive.url) ? drive.id : nil
        })

        return await Task.detached(priority: .userInitiated) {
            var encryptedRoots: Set<String> = []
            if includeEncryptionProbe {
                let catalog = await ExternalVolumeCatalog.available()
                for candidate in catalog where candidate.isEncrypted {
                    encryptedRoots.insert(DiskEjectionController.standardizedPath(candidate.url.path))
                }
            }
            return drives.map { drive in
                let suppressed = suppressedIDs.contains(drive.id)
                let live = ExternalDriveRegistry.liveStatus(
                    for: drive,
                    suppressed: suppressed,
                    encryptedVolumePaths: encryptedRoots
                )
                let isCurrent = activePath.map { $0 == drive.path } ?? false
                return MigrationTargetDriveOption(
                    drive: drive,
                    isOnline: live.isOnline,
                    formatLabel: live.formatLabel,
                    availableBytes: live.availableBytes,
                    isEncrypted: live.isEncrypted,
                    isCurrentActive: isCurrent
                )
            }
        }.value
    }
}

/// Borderless confirmation sheet shown when >= 2 registered drives are simultaneously online.
@MainActor
struct MigrationTargetDrivePickerSheet: View {
    let title: String
    let badge: String?
    let subtitle: String
    let activeDriveURL: URL?
    let requireNonEncryptedForVolume: Bool
    let confirmTitle: String
    let onCancel: () -> Void
    let onConfirm: (RegisteredExternalDrive) -> Void
    private let preloadedOptions: [MigrationTargetDriveOption]?
    private let forcedSelectedDriveID: String?

    @State private var options: [MigrationTargetDriveOption]
    @State private var selectedDriveID: String?
    @State private var isLoading: Bool

    init(
        title: String,
        badge: String? = nil,
        subtitle: String,
        activeDriveURL: URL?,
        requireNonEncryptedForVolume: Bool,
        confirmTitle: String,
        preloadedOptions: [MigrationTargetDriveOption]? = nil,
        forcedSelectedDriveID: String? = nil,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (RegisteredExternalDrive) -> Void
    ) {
        self.title = title
        self.badge = badge
        self.subtitle = subtitle
        self.activeDriveURL = activeDriveURL
        self.requireNonEncryptedForVolume = requireNonEncryptedForVolume
        self.confirmTitle = confirmTitle
        self.preloadedOptions = preloadedOptions
        self.forcedSelectedDriveID = forcedSelectedDriveID
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        let initial = preloadedOptions ?? []
        _options = State(initialValue: initial)
        _selectedDriveID = State(initialValue: initial.first(where: { $0.isCurrentActive && $0.isSelectable(requireNonEncrypted: requireNonEncryptedForVolume) })?.id
            ?? initial.first(where: { $0.isSelectable(requireNonEncrypted: requireNonEncryptedForVolume) })?.id)
        _isLoading = State(initialValue: preloadedOptions == nil)
    }

    private var selectedOption: MigrationTargetDriveOption? {
        let effectiveID = forcedSelectedDriveID ?? selectedDriveID
        if let effectiveID,
           let matched = options.first(where: { $0.id == effectiveID && $0.isSelectable(requireNonEncrypted: requireNonEncryptedForVolume) }) {
            return matched
        }
        return options.first(where: { $0.isCurrentActive && $0.isSelectable(requireNonEncrypted: requireNonEncryptedForVolume) })
            ?? options.first(where: { $0.isSelectable(requireNonEncrypted: requireNonEncryptedForVolume) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .semibold))
                    if let badge, !badge.isEmpty {
                        AppInlineBadge(text: badge)
                    }
                }
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在检查已接入的外置存储…".localized)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
            } else {
                VStack(spacing: 7) {
                    ForEach(options) { option in
                        driveRow(option)
                    }
                }
            }

            HStack {
                Spacer()
                Button("取消".localized, action: onCancel)
                    .buttonStyle(.bordered)
                Button(confirmTitle) {
                    guard let chosen = selectedOption else { return }
                    onConfirm(chosen.drive)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoading || selectedOption == nil)
                .demoPointerTarget("picker-confirm-btn")
            }
        }
        .padding(22)
        .frame(width: 450)
        .task {
            guard preloadedOptions == nil else { return }
            let loaded = await MigrationTargetDriveLoader.loadOptions(
                activeDriveURL: activeDriveURL,
                includeEncryptionProbe: requireNonEncryptedForVolume
            )
            options = loaded
            selectedDriveID = loaded.first(where: { $0.isCurrentActive && $0.isSelectable(requireNonEncrypted: requireNonEncryptedForVolume) })?.id
                ?? loaded.first(where: { $0.isSelectable(requireNonEncrypted: requireNonEncryptedForVolume) })?.id
            isLoading = false
        }
    }

    private func driveRow(_ option: MigrationTargetDriveOption) -> some View {
        let selectable = option.isSelectable(requireNonEncrypted: requireNonEncryptedForVolume)
        let isSelected = selectedOption?.id == option.id
        return Button {
            guard selectable else { return }
            selectedDriveID = option.id
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: option.drive.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        badge(option.formatLabel)
                        if option.isCurrentActive {
                            badge("当前查看".localized, highlighted: true)
                        }
                    }
                    Text(option.subtitle(forVolumeMigration: requireNonEncryptedForVolume))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!selectable)
        .opacity(selectable ? 1.0 : 0.5)
        .demoPointerTarget("picker-drive-\(option.drive.displayName)")
    }

    private func badge(_ text: String, highlighted: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(highlighted ? Color.accentColor : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(highlighted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Confirmation sheet shown when dropping one or more local folders onto the Overview dashboard.
@MainActor
struct OverviewDropFolderConfirmationSheet: View {
    let folders: [URL]
    let rejectedNotice: String?
    let activeDriveURL: URL?
    let onCancel: () -> Void
    let onConfirm: (_ targetDrive: RegisteredExternalDrive, _ carrier: DirectoryCarrier) -> Void
    private let preloadedOptions: [MigrationTargetDriveOption]?

    @State private var options: [MigrationTargetDriveOption]
    @State private var selectedDriveID: String?
    @State private var carrier: DirectoryCarrier = .volume
    @State private var isLoading: Bool

    init(
        folders: [URL],
        rejectedNotice: String?,
        activeDriveURL: URL?,
        preloadedOptions: [MigrationTargetDriveOption]? = nil,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (_ targetDrive: RegisteredExternalDrive, _ carrier: DirectoryCarrier) -> Void
    ) {
        self.folders = folders
        self.rejectedNotice = rejectedNotice
        self.activeDriveURL = activeDriveURL
        self.preloadedOptions = preloadedOptions
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        let initial = preloadedOptions ?? []
        _options = State(initialValue: initial)
        _selectedDriveID = State(initialValue: initial.first(where: { $0.isCurrentActive && $0.isSelectable(requireNonEncrypted: true) })?.id
            ?? initial.first(where: { $0.isSelectable(requireNonEncrypted: true) })?.id)
        _isLoading = State(initialValue: preloadedOptions == nil)
    }

    private var requireNonEncrypted: Bool {
        carrier == .volume
    }

    private var selectedOption: MigrationTargetDriveOption? {
        if let selectedDriveID,
           let matched = options.first(where: { $0.id == selectedDriveID && $0.isSelectable(requireNonEncrypted: requireNonEncrypted) }) {
            return matched
        }
        return options.first(where: { $0.isCurrentActive && $0.isSelectable(requireNonEncrypted: requireNonEncrypted) })
            ?? options.first(where: { $0.isSelectable(requireNonEncrypted: requireNonEncrypted) })
    }

    private var ownershipNotice: String? {
        guard let target = selectedOption?.drive.url,
              let limitation = OwnershipStorageAdvisory().limitation(for: target) else { return nil }
        let driveName = MountMigrationGuidance.driveName(for: target.path)
        return limitation.advisoryMessage(driveName: driveName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(folders.count == 1 ? "迁移本地文件夹".localized : "迁移 %d 个本地文件夹".localizedFormat(folders.count))
                    .font(.system(size: 15.5, weight: .semibold))
                Text(folderListSummary)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .truncationMode(.middle)
            }

            if let rejectedNotice, !rejectedNotice.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(rejectedNotice)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("目标外置存储".localized)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在检查已接入的外置存储…".localized)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    VStack(spacing: 6) {
                        ForEach(options) { option in
                            driveRow(option)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("承载方式".localized)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("", selection: $carrier) {
                    Text("卷挂载（推荐）".localized).tag(DirectoryCarrier.volume)
                    Text("符号链接".localized).tag(DirectoryCarrier.link)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(
                    carrier == .volume
                        ? "在外置盘上创建按需扩容的数据卷并挂载到此目录，路径保持唯一。".localized
                        : "在原路径留下符号链接，数据直接存放于外置存储目录中。".localized
                )
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                if let target = selectedOption?.drive, let first = folders.first {
                    let previewPath = carrier == .link
                        ? target.url.appendingPathComponent(first.lastPathComponent).path
                        : target.path
                    Text(
                        carrier == .link
                            ? String(format: "目标位置：%@（将自动登记至自定义目录）".localized, previewPath)
                            : String(format: "承载磁盘：%@（将自动登记至自定义目录）".localized, previewPath)
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                }
            }

            if let ownershipNotice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                    Text(ownershipNotice)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                Spacer()
                Button("取消".localized, action: onCancel)
                    .buttonStyle(.bordered)
                Button("加入配置并迁移".localized) {
                    guard let target = selectedOption?.drive else { return }
                    onConfirm(target, carrier)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoading || selectedOption == nil)
                .demoPointerTarget("drop-confirm-btn")
            }
        }
        .padding(22)
        .frame(width: 470)
        .task {
            guard preloadedOptions == nil else { return }
            let loaded = await MigrationTargetDriveLoader.loadOptions(
                activeDriveURL: activeDriveURL,
                includeEncryptionProbe: true
            )
            options = loaded
            selectedDriveID = loaded.first(where: { $0.isCurrentActive && $0.isSelectable(requireNonEncrypted: requireNonEncrypted) })?.id
                ?? loaded.first(where: { $0.isSelectable(requireNonEncrypted: requireNonEncrypted) })?.id
            isLoading = false
        }
    }

    private var folderListSummary: String {
        let home = NSHomeDirectory()
        let lines = folders.prefix(3).map { url in
            url.path.replacingOccurrences(of: home, with: "~")
        }
        if folders.count > 3 {
            return lines.localizedListJoined + " 等 %d 个目录".localizedFormat(folders.count)
        }
        return String(format: "源目录：%@".localized, lines.localizedListJoined)
    }

    private func driveRow(_ option: MigrationTargetDriveOption) -> some View {
        let selectable = option.isSelectable(requireNonEncrypted: requireNonEncrypted)
        let isSelected = selectedOption?.id == option.id
        return Button {
            guard selectable else { return }
            selectedDriveID = option.id
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text(verbatim: option.drive.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(option.formatLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    Text(option.subtitle(forVolumeMigration: requireNonEncrypted))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!selectable)
        .opacity(selectable ? 1.0 : 0.5)
        .demoPointerTarget("picker-drive-\(option.drive.displayName)")
    }
}
