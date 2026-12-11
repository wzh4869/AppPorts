import SwiftUI
import AppKit

/// 工具目录与应用数据共用的行内操作按钮组（统一圆角高度与克制语义配色）
struct DataDirOperationButtons: View {
    let item: DataDirItem
    let onMigrate: (DataDirItem) -> Void
    let onRestore: (DataDirItem) -> Void
    let onManageExistingLink: (DataDirItem) -> Void
    let onNormalizeManagedLink: (DataDirItem) -> Void
    let onRelinkExternalData: (DataDirItem) -> Void
    var onMountMigrate: ((DataDirItem) -> Void)? = nil
    var onMount: ((DataDirItem) -> Void)? = nil
    var onUnmount: ((DataDirItem) -> Void)? = nil
    var onMountRestore: ((DataDirItem) -> Void)? = nil
    var classicModeActive: Bool = false
    var prefersMountMigration: Bool = false
    private let anchorBox = PopupAnchorBox()
    var inline = false
    var onViewTask: (() -> Void)? = nil

    enum LocalMigrationControl: Equatable {
        case containerMountOnly, containerClassicDual, containerBlocked, splitButton, symlinkOnly
        case nonMigratable(reason: String), mountOnly(reason: String), symlinkBlocked(reason: String)
    }

    var localMigrationControl: LocalMigrationControl {
        if item.requiresMountMigration {
            if onMountMigrate != nil {
                return classicModeActive ? .containerClassicDual : .containerMountOnly
            }
            return .containerBlocked
        }
        if !item.isMigratable {
            return .nonMigratable(reason: item.nonMigratableReason ?? "此目录不支持迁移".localized)
        }
        if let blockedReason = item.symlinkMigrationBlockedReason {
            return onMountMigrate != nil ? .mountOnly(reason: blockedReason) : .symlinkBlocked(reason: blockedReason)
        }
        return onMountMigrate != nil ? .splitButton : .symlinkOnly
    }

    private var existingContainerRecovery: Bool {
        !classicModeActive && (item.type == .containers || item.type == .groupContainers)
    }

    @ViewBuilder
    var body: some View {
        if let onViewTask {
            AppRowActionButton(
                title: "查看进度".localized,
                icon: "clock.arrow.circlepath",
                role: .primary,
                helpText: "查看进度".localized,
                action: onViewTask
            )
        } else if item.status == DataDirStatus.restored, let onMountRestore {
            HStack(spacing: 6) {
                if item.isMigratable {
                    AppRowActionButton(
                        title: "迁移".localized,
                        icon: "arrow.right",
                        role: .primary
                    ) {
                        onMigrate(item)
                    }
                }
                AppRowActionButton(
                    title: "查看旧副本".localized,
                    icon: "doc.on.doc",
                    role: .secondary
                ) {
                    onMountRestore(item)
                }
            }
        } else if !item.weChatSplitMembers.isEmpty {
            HStack(spacing: 6) {
                if item.autoMountPaused, let onMount {
                    AppRowActionButton(
                        title: item.status == DataDirStatus.mounted ? "恢复自动挂载".localized : "挂载".localized,
                        icon: "play.circle",
                        role: .secondary,
                        compact: inline
                    ) {
                        onMount(item)
                    }
                } else if item.status == DataDirStatus.waitingForUnlock, let onMount {
                    AppRowActionButton(
                        title: "解锁".localized,
                        icon: "lock.open",
                        role: .primary
                    ) {
                        onMount(item)
                    }
                } else if item.weChatSplitMembers.count < item.weChatExpectedMemberCount
                    || item.weChatSplitMembers.contains(where: { $0.status != DataDirStatus.mounted }) {
                    AppRowActionButton(
                        title: item.status == DataDirStatus.local ? "迁移".localized : "继续".localized,
                        icon: "arrow.right",
                        role: .primary
                    ) {
                        onMigrate(item)
                    }
                }
                if item.weChatSplitMembers.contains(where: { $0.canRestore || $0.recoveryOperationID != nil }),
                   let onMountRestore {
                    restoreActionButton(
                        compact: inline && (
                            item.weChatSplitMembers.count < item.weChatExpectedMemberCount
                                || item.weChatSplitMembers.contains { $0.status != DataDirStatus.mounted }
                        ),
                        action: onMountRestore
                    )
                }
            }
        } else if DataDirStatus.mountStatuses.contains(item.status) {
            mountOperationButtons
        } else if !item.isMigratable, item.hasMountTransferRecord, let onMountRestore {
            restoreActionButton(compact: inline, action: onMountRestore)
        } else if item.canRestore && (!item.isMigratable || item.status != DataDirStatus.needsNormalization) {
            restoreActionButton(action: onRestore)
        } else if item.status == DataDirStatus.parentRestricted {
            EmptyView()
        } else if item.status == "现有软链" && !item.isUserDirectoryLink {
            if item.linkedDestination != nil {
                AppRowActionButton(
                    title: existingContainerRecovery ? "还原".localized : "查看位置".localized,
                    icon: existingContainerRecovery ? "arrow.uturn.backward" : "link",
                    role: .secondary,
                    helpText: existingContainerRecovery
                        ? "将数据目录还原到本地".localized
                        : "检测到此文件夹原本就指向其他位置，并非由 AppPorts 迁出".localized
                ) {
                    onManageExistingLink(item)
                }
            } else {
                Image(systemName: "questionmark.circle")
                    .font(AppIconMetrics.toolbar)
                    .foregroundColor(.secondary)
                    .help("检测到此文件夹原本就指向其他位置，并非由 AppPorts 迁出".localized)
            }
        } else if !item.isMigratable {
            Image(systemName: "lock")
                .font(AppIconMetrics.toolbar)
                .foregroundColor(.secondary.opacity(0.55))
                .help((item.nonMigratableReason ?? "此目录不支持迁移").localized)
        } else if item.status == "待规范" {
            HStack(spacing: 6) {
                if item.linkedDestination != nil {
                    AppRowActionButton(
                        title: "整理".localized,
                        icon: "arrow.triangle.2.circlepath",
                        role: .secondary,
                        helpText: "将已接管的链接整理到 AppPorts 规范路径".localized
                    ) {
                        onNormalizeManagedLink(item)
                    }
                }
                if item.canRestore {
                    restoreActionButton(compact: inline, action: onRestore)
                }
            }
        } else if item.status == "待接回" {
            if item.linkedDestination != nil {
                AppRowActionButton(
                    title: "恢复连接".localized,
                    icon: "link.badge.plus",
                    role: .primary,
                    helpText: "外置盘里已有迁出的数据，点此重新连回原位置".localized
                ) {
                    onRelinkExternalData(item)
                }
            }
        } else if item.status == "本地" {
            switch localMigrationControl {
            case .containerClassicDual:
                HStack(spacing: 6) {
                    AppRowActionButton(
                        title: "快捷方式模式".localized,
                        icon: "link",
                        role: .secondary,
                        compact: inline,
                        helpText: "旧版快捷方式兼容模式（不推荐）".localized
                    ) {
                        onMigrate(item)
                    }
                    AppRowActionButton(
                        title: inline ? "迁移".localized : "迁移到外部".localized,
                        icon: "arrow.right",
                        role: .primary,
                        helpText: "直接用外置盘空间接管原文件夹，微信、App Store 等所有软件都无感可用（需苹果 APFS 格式外置盘）".localized
                    ) {
                        onMountMigrate?(item)
                    }
                }
            case .containerMountOnly:
                AppRowActionButton(
                    title: inline ? "迁移".localized : "迁移到外部".localized,
                    icon: "arrow.right",
                    role: .primary,
                    helpText: "直接用外置盘空间接管原文件夹，微信、App Store 等所有软件都无感可用（需苹果 APFS 格式外置盘）".localized
                ) {
                    onMountMigrate?(item)
                }
            case .containerBlocked:
                Image(systemName: "lock")
                    .font(AppIconMetrics.toolbar)
                    .foregroundColor(.secondary.opacity(0.55))
                    .help("受保护应用数据：仅支持标准无缝模式迁出，快捷方式会被系统拒绝".localized)
            case .nonMigratable(let reason), .symlinkBlocked(let reason):
                Image(systemName: "lock")
                    .font(AppIconMetrics.toolbar)
                    .foregroundColor(.secondary.opacity(0.55))
                    .help(reason)
            case .mountOnly(let reason):
                AppRowActionButton(
                    title: inline ? "迁移".localized : "迁移到外部".localized,
                    icon: "arrow.right",
                    role: .primary,
                    compact: inline,
                    helpText: reason
                ) {
                    onMountMigrate?(item)
                }
            case .splitButton:
                splitMigrationButton()
            case .symlinkOnly:
                AppRowActionButton(
                    title: inline ? "迁移".localized : "迁移到外部".localized,
                    icon: "arrow.right",
                    role: .primary,
                    helpText: "将数据目录迁移到外部存储".localized
                ) {
                    onMigrate(item)
                }
            }
        }
    }

    @State private var isSplitPrimaryHovered = false
    @State private var isSplitMenuHovered = false

    private func splitMigrationButton(compact: Bool = false) -> some View {
        let primaryTitle = inline ? "迁移".localized : "迁移到外部".localized
        let primaryHelp = prefersMountMigration
            ? "标准无缝模式（推荐）".localized + "：" + "直接用外置盘空间接管原文件夹，微信、App Store 等所有软件都无感可用（需苹果 APFS 格式外置盘）".localized
            : "快捷方式模式".localized + "：" + "把文件夹搬到外置盘并在原处留一个快捷指向，轻量、不挑硬盘格式，但部分受保护软件不支持（符号链接）".localized
        let secondaryHelp = "选择迁移方式".localized
        let highlighted = isSplitPrimaryHovered || isSplitMenuHovered

        return HStack(spacing: 0) {
            Button {
                if prefersMountMigration, let onMountMigrate {
                    onMountMigrate(item)
                } else {
                    onMigrate(item)
                }
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "arrow.right")
                        .font(AppIconMetrics.action)
                    if !compact {
                        Text(primaryTitle)
                            .font(AppTypography.secondaryMedium)
                            .lineLimit(1)
                    }
                }
                .foregroundColor(isSplitPrimaryHovered ? .white : .accentColor)
                .padding(.leading, 9.5)
                .padding(.trailing, 7)
                .frame(height: AppMetrics.rowActionHeight)
                .background(isSplitPrimaryHovered ? Color.accentColor : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isSplitPrimaryHovered = $0 }
            .accessibilityLabel(primaryTitle)
            .help(primaryHelp)

            Rectangle()
                .fill(highlighted ? Color.white.opacity(0.35) : Color.accentColor.opacity(0.24))
                .frame(width: 1, height: 14)

            Button(action: presentAlternateMigrationMenu) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(isSplitMenuHovered ? .white : .accentColor)
                    .frame(width: 21, height: AppMetrics.rowActionHeight)
                    .background(isSplitMenuHovered ? Color.accentColor : Color.clear)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isSplitMenuHovered = $0 }
            .accessibilityLabel("迁移方式".localized)
            .help(secondaryHelp)
            .background(PopupMenuAnchor(box: anchorBox))
        }
        .fixedSize()
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                .fill(Color.accentColor.opacity(0.11))
        )
        .clipShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                .strokeBorder(highlighted ? Color.accentColor : Color.accentColor.opacity(0.28), lineWidth: 1)
        )
    }

    private func presentAlternateMigrationMenu() {
        if PopupMenuPanel.shared.isPresenting {
            PopupMenuPanel.shared.dismiss()
            return
        }
        guard onMountMigrate != nil, let anchorView = anchorBox.view else { return }
        let item = self.item
        let card: MountMenuCard
        if prefersMountMigration {
            card = MountMenuCard(
                icon: "link",
                title: "快捷方式模式".localized,
                subtitle: "把文件夹搬到外置盘并在原处留一个快捷指向，轻量、不挑硬盘格式，但部分受保护软件不支持（符号链接）".localized
            ) {
                PopupMenuPanel.shared.dismiss()
                onMigrate(item)
            }
        } else {
            card = MountMenuCard(
                icon: "externaldrive.badge.checkmark",
                title: "标准无缝模式（推荐）".localized,
                subtitle: "直接用外置盘空间接管原文件夹，微信、App Store 等所有软件都无感可用（需苹果 APFS 格式外置盘）".localized
            ) {
                PopupMenuPanel.shared.dismiss()
                onMountMigrate?(item)
            }
        }
        PopupMenuPanel.shared.present(card, below: anchorView)
    }

    private func restoreActionButton(compact: Bool = false, action: @escaping (DataDirItem) -> Void) -> some View {
        AppRowActionButton(
            title: "还原".localized,
            icon: "arrow.uturn.backward",
            role: .secondary,
            compact: compact,
            helpText: "将数据目录还原到本地".localized
        ) {
            action(item)
        }
    }

    @ViewBuilder
    private var mountOperationButtons: some View {
        HStack(spacing: 6) {
            if item.status == DataDirStatus.mounted, item.autoMountPaused, let onMount {
                AppRowActionButton(
                    title: "恢复自动挂载".localized,
                    icon: "play.circle",
                    role: .secondary,
                    compact: inline
                ) {
                    onMount(item)
                }
            } else if item.status == DataDirStatus.mounted, let onUnmount {
                AppRowActionButton(
                    title: "卸载".localized,
                    icon: "eject",
                    role: .secondary,
                    compact: inline,
                    helpText: "卸载外置卷。卸载后应用会看到空目录，请在拔盘前先退出应用".localized
                ) {
                    onUnmount(item)
                }
            } else if [DataDirStatus.pendingMount, DataDirStatus.waitingForUnlock].contains(item.status), let onMount {
                AppRowActionButton(
                    title: item.status == DataDirStatus.waitingForUnlock ? "解锁".localized : "挂载".localized,
                    icon: item.status == DataDirStatus.waitingForUnlock ? "lock.open" : "externaldrive.badge.checkmark",
                    role: .primary,
                    compact: inline,
                    helpText: "把外置卷重新挂载到此目录".localized
                ) {
                    onMount(item)
                }
            }

            if item.status == DataDirStatus.volumeMissing {
                Image(systemName: "externaldrive.badge.xmark")
                    .font(AppIconMetrics.toolbar)
                    .foregroundColor(AppPalette.danger)
                    .help(item.autoMountPaused
                    ? "请连接保存数据的外部存储。".localized + "\n" + ManualMountPauseError.paused.localizedDescription
                    : "外置盘未连接。连接这块外部存储后会自动接回；如果已经连接仍显示此状态，数据卷可能被改名或删除，请查看挂载迁移文档里的排查步骤".localized)
            }
            if let onMountRestore {
                restoreActionButton(compact: inline && item.status != DataDirStatus.mounted, action: onMountRestore)
            }
        }
    }
}

private struct MountMenuCard: View {
    let icon: String
    let title: String
    let subtitle: String
    let onSelect: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(AppIconMetrics.toolbar)
                    .foregroundColor(.accentColor)
                    .frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(AppTypography.rowTitle)
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(AppTypography.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(width: 304, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                    .fill(isHovered ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .fill(AppSurfaceColors.content)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(AppPalette.controlBorder, lineWidth: 1)
        )
    }
}
