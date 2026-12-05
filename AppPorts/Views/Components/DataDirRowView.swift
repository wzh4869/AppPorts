//
//  DataDirRowView.swift
//  AppPorts
//
//  Created by shimoko.com on 2026/3/4.
//

import SwiftUI

/// 数据目录列表行视图
struct DataDirRowView: View {
    let item: DataDirItem
    let isSelected: Bool
    var level: Int = 0
    let onMigrate: (DataDirItem) -> Void
    let onRestore: (DataDirItem) -> Void
    let onManageExistingLink: (DataDirItem) -> Void
    let onNormalizeManagedLink: (DataDirItem) -> Void
    let onRelinkExternalData: (DataDirItem) -> Void
    /// 挂载迁移相关操作（仅应用数据页的沙盒应用容器项使用）
    var onMountMigrate: ((DataDirItem) -> Void)? = nil
    var onMount: ((DataDirItem) -> Void)? = nil
    var onUnmount: ((DataDirItem) -> Void)? = nil
    var onMountRestore: ((DataDirItem) -> Void)? = nil
    /// 经典模式：容器目录同时提供符号链接「迁移」
    var classicModeActive: Bool = false
    /// 目标外部存储在线且为 APFS 时，非容器目录主按钮优先走「挂载迁移」，下拉切换「符号链接迁移」。
    var prefersMountMigration: Bool = false
    var activeStatus: String? = nil
    var onViewTask: (() -> Void)? = nil

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content.onDisappear { PopupMenuPanel.shared.dismiss() }
    }

    private var content: some View {
        HStack(spacing: 12) {
            // 树形缩进指示
            if level > 0 {
                HStack(spacing: 0) {
                    ForEach(0..<level, id: \.self) { _ in
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 1)
                            .frame(height: 16)
                            .padding(.leading, 8)
                            .padding(.trailing, 8)
                    }
                }
                .fixedSize()
            }
            // 图标
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(iconColor.opacity(0.12))
                    .frame(width: 38, height: 38)
                Image(systemName: item.type.icon)
                    .font(.system(size: 16))
                    .foregroundColor(iconColor)
            }

            // 名称 + 路径 + 标签
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    // 优先级标签
                    PriorityBadge(priority: item.priority)

                    if item.requiresMountMigration {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 10))
                            .foregroundColor(.purple.opacity(0.8))
                            .help("沙盒应用：容器数据只能通过挂载迁移放到外部存储，符号链接会被系统拒绝".localized)
                    }
                }

                Text(item.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                // 说明文字
                let parentRestriction = item.status == DataDirStatus.parentRestricted ? item.nonMigratableReason : nil
                Text(parentRestriction ?? item.description)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary.opacity(parentRestriction == nil ? 0.7 : 1))
                    .lineLimit(1)
                    .help(parentRestriction ?? "")
            }

            Spacer()

            // 大小与状态徽章分列横向排布，避免「—」与多枚徽章竖向叠高
            HStack(spacing: 10) {
                Group {
                    if let size = item.size {
                        Text(size)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(size == "—" ? .secondary : .primary)
                            .monospacedDigit()
                    } else {
                        Text("计算中...".localized)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary.opacity(0.5))
                    }
                }
                .lineLimit(1)
                .frame(minWidth: 56, alignment: .trailing)

                HStack(spacing: 6) {
                    if activeStatus == nil, item.autoMountPaused {
                        DataDirStatusBadge(status: DataDirStatus.mountPaused)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .help(ManualMountPauseError.paused.localizedDescription)
                    }
                    DataDirStatusBadge(status: activeStatus ?? item.displayedStatus)
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            // 操作按钮
            operationButtons
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected
                      ? Color.accentColor.opacity(0.15)
                      : (isHovered ? Color(nsColor: .controlBackgroundColor) : .clear))
                .shadow(color: isHovered && !isSelected ? Color.black.opacity(0.04) : .clear, radius: 4, y: 2)
                .animation(reduceMotion ? nil : AppMotion.interaction, value: isHovered)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isHovered && !isSelected ? Color.primary.opacity(0.05) : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("在 Finder 中显示".localized) {
                NSWorkspace.shared.activateFileViewerSelecting([item.linkedDestination ?? item.path])
            }
        }
    }

    private var operationButtons: some View {
        DataDirOperationButtons(
            item: item,
            onMigrate: onMigrate,
            onRestore: onRestore,
            onManageExistingLink: onManageExistingLink,
            onNormalizeManagedLink: onNormalizeManagedLink,
            onRelinkExternalData: onRelinkExternalData,
            onMountMigrate: onMountMigrate,
            onMount: onMount,
            onUnmount: onUnmount,
            onMountRestore: onMountRestore,
            classicModeActive: classicModeActive,
            prefersMountMigration: prefersMountMigration,
            onViewTask: onViewTask
        )
    }

    private var iconColor: Color {
        switch item.priority {
        case .critical:    return .red
        case .recommended: return .orange
        case .optional:    return .blue
        }
    }
}

/// Shared by tool rows and the selected application directory's detail area.
struct DataDirOperationButtons: View {
    let item: DataDirItem
    let onMigrate: (DataDirItem) -> Void
    let onRestore: (DataDirItem) -> Void
    let onManageExistingLink: (DataDirItem) -> Void
    let onNormalizeManagedLink: (DataDirItem) -> Void
    let onRelinkExternalData: (DataDirItem) -> Void
    /// 挂载迁移相关操作（仅应用数据页的沙盒应用容器项使用）
    var onMountMigrate: ((DataDirItem) -> Void)? = nil
    var onMount: ((DataDirItem) -> Void)? = nil
    var onUnmount: ((DataDirItem) -> Void)? = nil
    var onMountRestore: ((DataDirItem) -> Void)? = nil
    /// 经典模式：容器目录同时提供符号链接「迁移」
    var classicModeActive: Bool = false
    /// 目标外部存储在线且为 APFS 时，非容器目录主按钮优先走「挂载迁移」，下拉切换「符号链接迁移」。
    var prefersMountMigration: Bool = false
    /// 箭头按钮的真实 NSView，把浮层定位到它下方。下拉用独立面板绘制：
    /// SwiftUI 的 overlay 溢出区域无法命中点击，popover 的尖角与间距又改不了。
    @State private var anchorView: NSView?
    /// 行内保留全部直接操作，次要操作使用图标以节省名称空间。
    var inline = false
    var onViewTask: (() -> Void)? = nil

    enum LocalMigrationControl: Equatable {
        case containerMountOnly
        case containerClassicDual
        case containerBlocked
        case nonMigratable(reason: String)
        case mountOnly(reason: String)
        case symlinkBlocked(reason: String)
        case splitButton
        case symlinkOnly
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
            migrationButton(title: "查看进度".localized, icon: "clock.arrow.circlepath") {
                onViewTask()
            }
        } else if item.status == DataDirStatus.restored, let onMountRestore {
            HStack(spacing: 6) {
                if item.isMigratable {
                    migrationButton(title: "迁移".localized, icon: "externaldrive.fill.badge.plus") { onMigrate(item) }
                }
                migrationButton(title: "查看旧副本".localized, icon: "externaldrive") { onMountRestore(item) }
            }
        } else if !item.weChatSplitMembers.isEmpty {
            HStack(spacing: 6) {
                if item.autoMountPaused, let onMount {
                    migrationButton(title: item.status == DataDirStatus.mounted ? "恢复自动挂载".localized : "挂载".localized, icon: "externaldrive.fill.badge.checkmark", compact: inline) { onMount(item) }
                } else if item.status == DataDirStatus.waitingForUnlock, let onMount {
                    migrationButton(title: "解锁".localized, icon: "lock.open") { onMount(item) }
                } else if item.weChatSplitMembers.count < item.weChatExpectedMemberCount
                    || item.weChatSplitMembers.contains(where: { $0.status != DataDirStatus.mounted }) {
                    migrationButton(title: (item.status == DataDirStatus.local ? "迁移" : "继续").localized,
                                    icon: "externaldrive.fill.badge.plus") { onMigrate(item) }
                }
                if item.weChatSplitMembers.contains(where: { $0.canRestore || $0.recoveryOperationID != nil }),
                   let onMountRestore {
                    mountRestoreButton(action: onMountRestore, compact: inline && (
                        item.weChatSplitMembers.count < item.weChatExpectedMemberCount
                            || item.weChatSplitMembers.contains { $0.status != DataDirStatus.mounted }
                    ))
                }
            }
        } else if DataDirStatus.mountStatuses.contains(item.status) {
            mountOperationButtons
        } else if !item.isMigratable, item.hasMountTransferRecord, let onMountRestore {
            mountRestoreButton(action: onMountRestore, compact: inline)
        } else if item.canRestore && (!item.isMigratable || item.status != DataDirStatus.needsNormalization) {
            restoreButton()
        } else if item.status == DataDirStatus.parentRestricted {
            EmptyView()
        } else if item.status == "现有软链" && !item.isUserDirectoryLink {
            if item.linkedDestination != nil {
                Button(action: { onManageExistingLink(item) }) {
                    HStack(spacing: 5) {
                        Image(systemName: existingContainerRecovery ? "arrow.uturn.backward.circle.fill" : "slider.horizontal.3")
                        Text(existingContainerRecovery ? "还原".localized : "链接详情".localized)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, inline ? 8 : 10)
                    .padding(.vertical, inline ? 7 : 5)
                    .background(
                        Capsule().fill(Color.teal)
                    )
                }
                .buttonStyle(.plain)
                .help(existingContainerRecovery ? "将数据目录还原到本地".localized : "查看现有软链路径，并可将其纳入 AppPorts 管理".localized)
            } else {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 13))
                    .foregroundColor(.teal.opacity(0.85))
                    .help("检测到已有符号链接，非 AppPorts 迁移结果".localized)
            }
        } else if !item.isMigratable {
            // 不可迁移的目录：显示禁用按钮 + tooltip
            Image(systemName: "lock.fill")
                .font(.system(size: 13))
                .foregroundColor(.secondary.opacity(0.5))
                .help((item.nonMigratableReason ?? "此目录不支持迁移").localized)
        } else if item.status == "待规范" {
            if item.linkedDestination != nil {
                Button(action: { onNormalizeManagedLink(item) }) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("整理".localized)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, inline ? 8 : 10)
                    .padding(.vertical, inline ? 7 : 5)
                    .background(
                        Capsule().fill(Color.mint)
                    )
                }
                .buttonStyle(.plain)
                .help("将已接管的链接整理到 AppPorts 规范路径".localized)
            }
            // A legacy managed link can always be restored without first normalizing it.
            // Keep the secondary action compact inside the browser's fixed-width column.
            if item.canRestore { restoreButton(compact: inline) }
        } else if item.status == "待接回" {
            if item.linkedDestination != nil {
                Button(action: { onRelinkExternalData(item) }) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch")
                        Text("接回".localized)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, inline ? 8 : 10)
                    .padding(.vertical, inline ? 7 : 5)
                    .background(
                        Capsule().fill(Color.indigo)
                    )
                }
                .buttonStyle(.plain)
                .help("外部目录已存在，在原路径补建符号链接".localized)
            }
        } else if item.status == "本地" {
            switch localMigrationControl {
            case .containerClassicDual:
                // 容器数据：挂载迁移；经典模式下额外提供符号链接迁移
                Button(action: { onMigrate(item) }) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.right.circle")
                        if !inline { Text("迁移".localized) }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, inline ? 8 : 10)
                    .padding(.vertical, inline ? 7 : 5)
                    .background(Capsule().stroke(Color.accentColor.opacity(0.6), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("迁移".localized)
                .help("经典模式：用符号链接迁移（不推荐）".localized)
                migrationButton(title: "挂载迁移".localized,
                                icon: "externaldrive.fill.badge.plus") { onMountMigrate?(item) }
                .help("在外部存储上创建 APFS 卷并挂载到此目录（实验性）".localized)
            case .containerMountOnly:
                migrationButton(title: "迁移".localized,
                                icon: "externaldrive.fill.badge.plus") { onMountMigrate?(item) }
                .help("在外部存储上创建 APFS 卷并挂载到此目录（实验性）".localized)
            case .containerBlocked:
                Image(systemName: "lock.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary.opacity(0.5))
                    .help("沙盒应用的容器数据不支持符号链接迁移".localized)
            case .nonMigratable(let reason):
                // 结构性不可迁移：显示原因，不提供会立刻失败的按钮
                Image(systemName: "lock.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary.opacity(0.5))
                    .help(reason)
            case .mountOnly(let reason):
                migrationButton(title: "挂载迁移".localized,
                                icon: "externaldrive.fill.badge.plus",
                                compact: inline) { onMountMigrate?(item) }
                .help(reason)
            case .symlinkBlocked(let reason):
                Image(systemName: "lock.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary.opacity(0.5))
                    .help(reason)
            case .splitButton:
                splitMigrationButton()
            case .symlinkOnly:
                migrationButton(title: "迁移".localized, icon: "arrow.right.circle.fill") { onMigrate(item) }
                    .help("将数据目录迁移到外部存储".localized)
            }
        }
    }

    private func migrationButton(title: String, icon: String, compact: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                if !compact { Text(title).lineLimit(1) }
            }
            .fixedSize(horizontal: true, vertical: true)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white)
            .padding(.horizontal, inline ? 8 : 10)
            .padding(.vertical, inline ? 7 : 5)
            .background(Capsule().fill(Color.accentColor))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    /// 「迁移」与「挂载迁移」合成一个按钮：
    /// 目标盘为 APFS 时主按钮一键走「挂载迁移」，下拉提供「符号链接迁移」；
    /// 目标盘非 APFS 或未连接时主按钮走「迁移」（符号链接），下拉保留「挂载迁移」。
    ///
    /// 两段热区用一条 1pt 分隔线隔开。下拉用独立面板绘制——SwiftUI 的 overlay
    /// 溢出父视图 bounds 的部分能画、能 hover，但不参与点击命中，点下去会穿透到
    /// 背后的行；popover 能点，但尖角、间距、空间不足时自动翻到上方都改不了。
    private func splitMigrationButton(compact: Bool = false) -> some View {
        let primaryTitle = prefersMountMigration ? "挂载迁移".localized : "迁移".localized
        let primaryIcon = prefersMountMigration ? "externaldrive.fill.badge.plus" : "arrow.right.circle.fill"
        let primaryHelp = prefersMountMigration
            ? "推荐：在外置存储上创建 APFS 卷并挂载到此目录，路径保持唯一".localized
            : "将数据目录迁移到外部存储".localized
        let secondaryHelp = prefersMountMigration
            ? "不新建 APFS 卷，以符号链接指向外置存储；适合需与外盘项目同卷硬链接等场景".localized
            : "在外置存储上创建 APFS 卷并挂载到此目录，路径保持唯一".localized

        return HStack(spacing: 0) {
            Button(action: {
                if prefersMountMigration, let onMountMigrate {
                    onMountMigrate(item)
                } else {
                    onMigrate(item)
                }
            }) {
                HStack(spacing: 5) {
                    Image(systemName: primaryIcon)
                    if !compact { Text(primaryTitle).lineLimit(1) }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .padding(.leading, inline ? 9 : 11)
                .padding(.trailing, inline ? 5 : 6)
                .padding(.vertical, inline ? 7 : 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(primaryTitle)
            .help(primaryHelp)

            Rectangle()
                .fill(Color.white.opacity(0.4))
                .frame(width: 1, height: inline ? 16 : 14)

            Button(action: presentAlternateMigrationMenu) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: inline ? 24 : 20)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("迁移方式".localized)
            .help(secondaryHelp)
            .background(PopupMenuAnchor { anchorView = $0 })
        }
        .fixedSize()
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func presentAlternateMigrationMenu() {
        if PopupMenuPanel.shared.isPresenting {
            PopupMenuPanel.shared.dismiss()
            return
        }
        guard onMountMigrate != nil, let anchorView else { return }
        let item = self.item
        let card: MountMenuCard
        if prefersMountMigration {
            card = MountMenuCard(
                icon: "link",
                title: "符号链接迁移".localized,
                subtitle: "不新建 APFS 卷，以符号链接指向外置存储；适合需与外盘项目同卷硬链接等场景".localized
            ) {
                PopupMenuPanel.shared.dismiss()
                onMigrate(item)
            }
        } else {
            card = MountMenuCard(
                icon: "externaldrive.fill.badge.plus",
                title: "挂载迁移".localized,
                subtitle: "在外置存储上创建 APFS 卷并挂载到此目录，路径保持唯一".localized
            ) {
                PopupMenuPanel.shared.dismiss()
                onMountMigrate?(item)
            }
        }
        PopupMenuPanel.shared.present(card, below: anchorView)
    }

    private func restoreButton(compact: Bool = false) -> some View {
        Button(action: { onRestore(item) }) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                if !compact { Text("还原".localized) }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white)
            .padding(.horizontal, inline ? 8 : 10)
            .padding(.vertical, inline ? 7 : 5)
            .background(Capsule().fill(Color.orange))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("还原".localized)
        .help("将数据目录还原到本地".localized)
    }

    private func mountRestoreButton(action: @escaping (DataDirItem) -> Void, compact: Bool = false) -> some View {
        Button(action: { action(item) }) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                if !compact { Text("还原".localized).lineLimit(1) }
            }
                .fixedSize(horizontal: true, vertical: true)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .padding(.horizontal, inline ? 8 : 10)
                .padding(.vertical, inline ? 7 : 5)
                .background(Capsule().fill(Color.orange))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("还原".localized)
        .help("将数据目录还原到本地".localized)
    }

    /// Keep restore/retrieval reachable even when the source is currently offline.
    @ViewBuilder
    private var mountOperationButtons: some View {
        HStack(spacing: 6) {
            if item.status == DataDirStatus.mounted, item.autoMountPaused, let onMount {
                migrationButton(title: "恢复自动挂载".localized, icon: "play.circle", compact: inline) { onMount(item) }
            } else if item.status == DataDirStatus.mounted, let onUnmount {
                Button(action: { onUnmount(item) }) {
                    HStack(spacing: 5) {
                        Image(systemName: "eject.fill")
                            .font(.system(size: inline ? 14 : 12))
                        if !inline { Text("卸载".localized) }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, inline ? 8 : 10)
                    .padding(.vertical, inline ? 7 : 5)
                    .background(Capsule().fill(Color.gray))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("卸载".localized)
                .help("卸载外置卷。卸载后应用会看到空目录，请在拔盘前先退出应用".localized)
            } else if [DataDirStatus.pendingMount, DataDirStatus.waitingForUnlock].contains(item.status), let onMount {
                Button(action: { onMount(item) }) {
                    HStack(spacing: 5) {
                        Image(systemName: "externaldrive.fill.badge.checkmark")
                            .font(.system(size: inline ? 14 : 12))
                        if !inline { Text(item.status == DataDirStatus.waitingForUnlock ? "解锁".localized : "挂载".localized) }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, inline ? 8 : 10)
                    .padding(.vertical, inline ? 7 : 5)
                    .background(Capsule().fill(Color.purple))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.status == DataDirStatus.waitingForUnlock ? "解锁".localized : "挂载".localized)
                .help("把外置卷重新挂载到此目录".localized)
            }

            if item.status == DataDirStatus.volumeMissing {
                Image(systemName: "externaldrive.badge.xmark")
                    .font(.system(size: 13))
                    .foregroundColor(.red.opacity(0.8))
                    .help(item.autoMountPaused
                    ? "请连接保存数据的外部存储。".localized + "\n" + ManualMountPauseError.paused.localizedDescription
                    : "外置盘未连接。连接这块外部存储后会自动接回；如果已经连接仍显示此状态，数据卷可能被改名或删除，请查看挂载迁移文档里的排查步骤".localized)
            }
            if let onMountRestore {
                mountRestoreButton(action: onMountRestore, compact: inline && item.status != DataDirStatus.mounted)
            }
        }
    }

}

// MARK: - 优先级标签

struct PriorityBadge: View {
    let priority: DataDirPriority

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(priority.localizedTitle)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(color)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.1))
        .clipShape(Capsule())
    }

    private var color: Color {
        switch priority {
        case .critical:    return .red
        case .recommended: return .orange
        case .optional:    return .blue
        }
    }
}

// MARK: - 状态徽章

struct DataDirStatusBadge: View {
    let status: String
    var compact = true
    var isEmphasized = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: statusIcon)
                .font(.system(size: compact ? 8 : 10))
            Text(DataDirStatus.localized(status))
                .font(.system(size: compact ? 10 : 11, weight: .medium))
        }
        .foregroundColor(isEmphasized ? .white : foregroundColor)
        .padding(.horizontal, compact ? 7 : 8)
        .padding(.vertical, compact ? 3 : 4)
        .background(isEmphasized ? Color.white.opacity(0.16) : backgroundColor)
        .clipShape(Capsule())
    }

    private var statusIcon: String {
        switch status {
        case "已链接": return "link"
        case "待规范": return "arrow.triangle.2.circlepath"
        case "现有软链": return "questionmark.circle"
        case "用户目录入口": return "link"
        case "待接回": return "arrow.triangle.branch"
        case DataDirStatus.parentRestricted: return "lock"
        case "本地", DataDirStatus.restored: return "internaldrive"
        case "已挂载": return "externaldrive.fill.badge.checkmark"
        case "待挂载": return "externaldrive.badge.plus"
        case DataDirStatus.mountPaused: return "pause.circle"
        case "卷丢失": return "externaldrive.badge.xmark"
        case "处理中": return "arrow.triangle.2.circlepath"
        case "等待中": return "clock"
        case "已暂停": return "pause.circle"
        default:       return "questionmark"
        }
    }

    private var foregroundColor: Color {
        switch status {
        case "已链接": return .green
        case "待规范": return .mint
        case "现有软链": return .teal
        case "待接回": return .indigo
        case "本地", DataDirStatus.restored: return .secondary
        case "已挂载": return .purple
        case "待挂载", DataDirStatus.mountPaused, "已暂停": return .orange
        case "卷丢失": return .red
        case "处理中": return .blue
        case "等待中": return .secondary
        default:       return .gray
        }
    }

    private var backgroundColor: Color {
        switch status {
        case "已链接": return .green.opacity(0.12)
        case "待规范": return .mint.opacity(0.14)
        case "现有软链": return .teal.opacity(0.14)
        case "待接回": return .indigo.opacity(0.14)
        case "本地", DataDirStatus.restored: return Color.primary.opacity(0.05)
        case "已挂载": return .purple.opacity(0.12)
        case "待挂载", DataDirStatus.mountPaused, "已暂停": return .orange.opacity(0.14)
        case "卷丢失": return .red.opacity(0.12)
        case "处理中": return .blue.opacity(0.12)
        case "等待中": return Color.primary.opacity(0.06)
        default:       return .gray.opacity(0.08)
        }
    }
}

/// 下拉卡片。
///
/// 独立成 View 有两个原因：hover 状态必须活在面板自己的 hosting 视图里
/// （挂在外部 @State 上时，面板内容是一次性快照，悬停不会刷新画面）；
/// 卡片是独立窗口里的根视图，本来也不该依赖行的状态。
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
                    .font(.system(size: 13))
                    .foregroundColor(.accentColor)
                    .frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(width: 296, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.accentColor.opacity(0.22) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.accentColor.opacity(0.5), lineWidth: 1)
        )
    }
}
