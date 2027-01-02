import SwiftUI

private extension DataDirPriority {
    var badgeTint: Color {
        switch self {
        case .critical: AppSemanticColors.danger
        case .recommended: AppSemanticColors.caution
        case .optional: AppSemanticColors.info
        }
    }
}

/// Shared column track layout for the Tool Directories header and rows.
struct DataDirListColumns<Name: View, Size: View, Status: View, Actions: View>: View {
    static var columnSpacing: CGFloat { 12 }
    static var horizontalPadding: CGFloat { 12 }
    static var sizeColumnWidth: CGFloat { 76 }
    static var statusColumnWidth: CGFloat { 104 }
    static var actionColumnWidth: CGFloat { 176 }

    @ViewBuilder var name: Name
    @ViewBuilder var size: Size
    @ViewBuilder var status: Status
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: Self.columnSpacing) {
            name
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            size
                .frame(width: Self.sizeColumnWidth, alignment: .trailing)
            status
                .frame(width: Self.statusColumnWidth, alignment: .leading)
            ZStack(alignment: .trailing) {
                Color.clear.frame(width: Self.actionColumnWidth, height: 1)
                actions
            }
            .frame(width: Self.actionColumnWidth, alignment: .trailing)
        }
        .padding(.horizontal, Self.horizontalPadding)
    }
}

/// Shared column header aligned to `DataDirListColumns`.
struct DataDirListColumnHeader: View {
    var body: some View {
        DataDirListColumns {
            Text("名称".localized)
                .lineLimit(1)
        } size: {
            Text("大小".localized)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        } status: {
            Text("状态".localized)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        } actions: {
            Text("操作".localized)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(height: 30)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 12)
    }
}

/// 工具目录与通用数据目录列表行。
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

    @State private var isRowHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        rowContent.onDisappear { PopupMenuPanel.shared.dismiss() }
    }

    private var rowContent: some View {
        DataDirListColumns {
            HStack(spacing: 12) {
                treeIndentGuides
                directoryIconBadge
                directorySummaryColumn
            }
        } size: {
            sizeColumn
        } status: {
            statusColumn
        } actions: {
            actionControls
        }
        .padding(.vertical, 10)
        .background(rowCardBackground)
        .overlay(rowCardBorder)
        .contentShape(Rectangle())
        .onHover { isRowHovered = $0 }
        .accessibilityElement(children: .combine)
        .contextMenu {
            if onViewTask == nil, !item.isUserDirectoryLink,
               item.status == DataDirStatus.mounted || (item.hasManagedLinkRecord && item.linkedDestination != nil) {
                ExternalTransferAction(subject: .directory(item.path))
            }
            Button("在 Finder 中显示".localized) {
                NSWorkspace.shared.activateFileViewerSelecting([item.linkedDestination ?? item.path])
            }
        }
    }

    @ViewBuilder
    private var treeIndentGuides: some View {
        if level > 0 {
            HStack(spacing: 0) {
                ForEach(0..<level, id: \.self) { _ in
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 1, height: 16)
                        .padding(.horizontal, 8)
                }
            }
            .fixedSize()
        }
    }

    private var directoryIconBadge: some View {
        let tint = item.priority.badgeTint
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.12))
                .frame(width: 38, height: 38)
            Image(systemName: item.type.icon)
                .font(.system(size: 16))
                .foregroundStyle(tint)
        }
    }

    private var directorySummaryColumn: some View {
        let restrictionNotice = item.status == DataDirStatus.parentRestricted ? item.nonMigratableReason : nil
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(item.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                PriorityBadge(priority: item.priority)

                if item.requiresMountMigration {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 10))
                        .foregroundStyle(AppSemanticColors.externalStorage.opacity(0.85))
                        .help("沙盒应用：容器数据只能通过挂载迁移放到外部存储，符号链接会被系统拒绝".localized)
                }
            }

            Text(abbreviatedDisplayPath)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(restrictionNotice ?? item.description)
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary.opacity(restrictionNotice == nil && !item.isUsageOnlyTool ? 0.7 : 1))
                .lineLimit(item.isUsageOnlyTool ? 2 : 1)
                .help(restrictionNotice ?? item.description)
        }
    }

    private var sizeColumn: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let formattedSize = item.size {
                Text(formattedSize)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(formattedSize == "—" ? Color.secondary : Color.primary)
                    .monospacedDigit()
            } else {
                Text("计算中...".localized)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary.opacity(0.5))
            }
            if let allocatedSubtitle = item.allocatedSizeSubtitle {
                Text(allocatedSubtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }

    private var statusColumn: some View {
        let primaryStatus = activeStatus ?? item.displayedStatus
        return VStack(alignment: .leading, spacing: 3) {
            DataDirStatusBadge(status: primaryStatus)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .help(DataDirStatus.localized(primaryStatus))
            if activeStatus == nil, item.autoMountPaused {
                DataDirStatusBadge(status: DataDirStatus.mountPaused)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .help(ManualMountPauseError.paused.localizedDescription)
            }
        }
    }

    private var rowCardBackground: some View {
        let fillColor: Color = if isSelected {
            Color.accentColor.opacity(0.15)
        } else if isRowHovered {
            Color(nsColor: .controlBackgroundColor)
        } else {
            .clear
        }
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(fillColor)
            .shadow(color: isRowHovered && !isSelected ? Color.black.opacity(0.04) : .clear, radius: 4, y: 2)
            .animation(reduceMotion ? nil : AppMotion.interaction, value: isRowHovered)
    }

    private var rowCardBorder: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(isRowHovered && !isSelected ? Color.primary.opacity(0.05) : .clear, lineWidth: 1)
    }

    private var abbreviatedDisplayPath: String {
        item.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private var actionControls: some View {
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
                    migrationButton(title: "迁移".localized, icon: "externaldrive.badge.plus") { onMigrate(item) }
                }
                migrationButton(title: "查看旧副本".localized, icon: "externaldrive") { onMountRestore(item) }
            }
        } else if !item.weChatSplitMembers.isEmpty {
            HStack(spacing: 6) {
                if item.autoMountPaused, let onMount {
                    migrationButton(title: item.status == DataDirStatus.mounted ? "恢复自动挂载".localized : "挂载".localized, icon: "externaldrive.badge.checkmark", compact: inline) { onMount(item) }
                } else if item.status == DataDirStatus.waitingForUnlock, let onMount {
                    migrationButton(title: "解锁".localized, icon: "lock.open") { onMount(item) }
                } else if item.weChatSplitMembers.count < item.weChatExpectedMemberCount
                    || item.weChatSplitMembers.contains(where: { $0.status != DataDirStatus.mounted }) {
                    migrationButton(title: (item.status == DataDirStatus.local ? "迁移" : "继续").localized,
                                    icon: "externaldrive.badge.plus") { onMigrate(item) }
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
                        Image(systemName: existingContainerRecovery ? "arrow.uturn.backward.circle" : "slider.horizontal.3")
                        Text(existingContainerRecovery ? "还原".localized : "链接详情".localized)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, inline ? 8 : 10)
                    .padding(.vertical, inline ? 7 : 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(existingContainerRecovery ? AppSemanticColors.caution : AppSemanticColors.accent)
                    )
                }
                .buttonStyle(.plain)
                .help(existingContainerRecovery ? "将数据目录还原到本地".localized : "查看现有软链路径，并可将其纳入 AppPorts 管理".localized)
            } else {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 13))
                    .foregroundColor(AppSemanticColors.highlight.opacity(0.85))
                    .help("检测到已有符号链接，非 AppPorts 迁移结果".localized)
            }
        } else if !item.isMigratable {
            lockedIndicator(tooltip: (item.nonMigratableReason ?? "此目录不支持迁移").localized)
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
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(AppSemanticColors.accent)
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
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(AppSemanticColors.accent)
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
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("迁移".localized)
                .help("经典模式：用符号链接迁移（不推荐）".localized)
                migrationButton(title: "挂载迁移".localized,
                                icon: "externaldrive.badge.plus") { onMountMigrate?(item) }
                .help("在外部存储上创建 APFS 卷并挂载到此目录（实验性）".localized)
            case .containerMountOnly:
                migrationButton(title: "迁移".localized,
                                icon: "externaldrive.badge.plus") { onMountMigrate?(item) }
                .help("在外部存储上创建 APFS 卷并挂载到此目录（实验性）".localized)
            case .containerBlocked:
                lockedIndicator(tooltip: "沙盒应用的容器数据不支持符号链接迁移".localized)
            case .nonMigratable(let reason):
                lockedIndicator(tooltip: reason)
            case .mountOnly(let reason):
                migrationButton(title: "挂载迁移".localized,
                                icon: "externaldrive.badge.plus",
                                compact: inline) { onMountMigrate?(item) }
                .help(reason)
            case .symlinkBlocked(let reason):
                lockedIndicator(tooltip: reason)
            case .splitButton:
                splitMigrationButton()
            case .symlinkOnly:
                migrationButton(title: "迁移".localized, icon: "arrow.right.circle") { onMigrate(item) }
                    .help("将数据目录迁移到外部存储".localized)
            }
        }
    }

    private func lockedIndicator(tooltip: String) -> some View {
        Image(systemName: "lock")
            .font(.system(size: 13))
            .foregroundStyle(Color.secondary.opacity(0.5))
            .help(tooltip)
    }

    private func migrationButton(title: String, icon: String, compact: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                if !compact {
                    Text(title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .truncationMode(.tail)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white)
            .padding(.horizontal, inline ? 8 : 10)
            .padding(.vertical, inline ? 7 : 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.accentColor)
            )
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
        let primaryIcon = prefersMountMigration ? "externaldrive.badge.plus" : "arrow.right.circle"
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
                    if !compact {
                        Text(primaryTitle)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .truncationMode(.tail)
                    }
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
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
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
                icon: "externaldrive.badge.plus",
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
                Image(systemName: "arrow.uturn.backward.circle")
                if !compact {
                    Text("还原".localized)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .truncationMode(.tail)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white)
            .padding(.horizontal, inline ? 8 : 10)
            .padding(.vertical, inline ? 7 : 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(AppSemanticColors.caution)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("还原".localized)
        .help("将数据目录还原到本地".localized)
    }

    private func mountRestoreButton(action: @escaping (DataDirItem) -> Void, compact: Bool = false) -> some View {
        Button(action: { action(item) }) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.uturn.backward.circle")
                if !compact {
                    Text("还原".localized)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .truncationMode(.tail)
                }
            }
                .fixedSize(horizontal: false, vertical: true)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .padding(.horizontal, inline ? 8 : 10)
                .padding(.vertical, inline ? 7 : 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(AppSemanticColors.caution)
                )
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
                        Image(systemName: "eject")
                            .font(.system(size: inline ? 14 : 12))
                        if !inline {
                            Text("卸载".localized)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                                .truncationMode(.tail)
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .padding(.horizontal, inline ? 8 : 10)
                    .padding(.vertical, inline ? 7 : 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("卸载".localized)
                .help("卸载外置卷。卸载后应用会看到空目录，请在拔盘前先退出应用".localized)
            } else if [DataDirStatus.pendingMount, DataDirStatus.waitingForUnlock].contains(item.status), let onMount {
                Button(action: { onMount(item) }) {
                    HStack(spacing: 5) {
                        Image(systemName: "externaldrive.badge.checkmark")
                            .font(.system(size: inline ? 14 : 12))
                        if !inline {
                            Text(item.status == DataDirStatus.waitingForUnlock ? "解锁".localized : "挂载".localized)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                                .truncationMode(.tail)
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, inline ? 8 : 10)
                    .padding(.vertical, inline ? 7 : 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(AppSemanticColors.accent)
                    )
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

/// 迁移优先级胶囊标签。
struct PriorityBadge: View {
    let priority: DataDirPriority

    var body: some View {
        let tint = priority.badgeTint
        HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(priority.localizedTitle)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(tint.opacity(0.1), in: Capsule())
    }
}

/// 数据目录状态胶囊徽章。
struct DataDirStatusBadge: View {
    private struct Appearance {
        let symbol: String
        let tint: Color
        let fill: Color
    }

    let status: String
    var compact = true
    var isEmphasized = false

    var body: some View {
        let style = resolvedAppearance
        HStack(spacing: 4) {
            Image(systemName: style.symbol)
                .font(.system(size: compact ? 8 : 10))
            Text(DataDirStatus.localized(status))
                .font(.system(size: compact ? 10 : 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(isEmphasized ? Color.white : style.tint)
        .padding(.horizontal, compact ? 7 : 8)
        .padding(.vertical, compact ? 3 : 4)
        .background(isEmphasized ? Color.white.opacity(0.16) : style.fill, in: Capsule())
    }

    private var resolvedAppearance: Appearance {
        switch status {
        case DataDirStatus.linked:
            Appearance(symbol: "link", tint: AppSemanticColors.positive, fill: AppSemanticColors.positive.opacity(0.12))
        case DataDirStatus.needsNormalization:
            Appearance(symbol: "arrow.triangle.2.circlepath", tint: AppSemanticColors.caution, fill: AppSemanticColors.caution.opacity(0.14))
        case DataDirStatus.existingSymlink:
            Appearance(symbol: "questionmark.circle", tint: AppSemanticColors.highlight, fill: AppSemanticColors.highlight.opacity(0.12))
        case "用户目录入口":
            Appearance(symbol: "link", tint: AppSemanticColors.neutral, fill: Color.primary.opacity(0.06))
        case DataDirStatus.pendingRelink:
            Appearance(symbol: "arrow.triangle.branch", tint: AppSemanticColors.caution, fill: AppSemanticColors.caution.opacity(0.14))
        case DataDirStatus.parentRestricted:
            Appearance(symbol: "lock", tint: AppSemanticColors.neutral, fill: Color.primary.opacity(0.06))
        case DataDirStatus.local, DataDirStatus.restored:
            Appearance(symbol: "internaldrive", tint: AppSemanticColors.neutral, fill: Color.primary.opacity(0.06))
        case DataDirStatus.mounted:
            Appearance(symbol: "externaldrive.badge.checkmark", tint: AppSemanticColors.externalStorage, fill: AppSemanticColors.externalStorage.opacity(0.12))
        case DataDirStatus.pendingMount:
            Appearance(symbol: "externaldrive.badge.plus", tint: AppSemanticColors.caution, fill: AppSemanticColors.caution.opacity(0.14))
        case DataDirStatus.mountPaused, DataDirStatus.taskPaused:
            Appearance(symbol: "pause.circle", tint: AppSemanticColors.caution, fill: AppSemanticColors.caution.opacity(0.14))
        case DataDirStatus.volumeMissing:
            Appearance(symbol: "externaldrive.badge.xmark", tint: AppSemanticColors.danger, fill: AppSemanticColors.danger.opacity(0.12))
        case DataDirStatus.processing:
            Appearance(symbol: "arrow.triangle.2.circlepath", tint: AppSemanticColors.info, fill: AppSemanticColors.info.opacity(0.12))
        case DataDirStatus.queued:
            Appearance(symbol: "clock", tint: AppSemanticColors.neutral, fill: Color.primary.opacity(0.06))
        default:
            Appearance(symbol: "questionmark", tint: AppSemanticColors.neutral, fill: Color.primary.opacity(0.06))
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
