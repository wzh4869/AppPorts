//
//  DataDirRowView.swift
//  AppPorts
//

import SwiftUI
import AppKit

/// 工具目录与通用数据目录列表行视图（分类线性 SF Symbols + 极简中性徽章 + 行尾更多菜单）
struct DataDirRowView: View {
    let item: DataDirItem
    let isSelected: Bool
    var level: Int = 0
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
    var activeStatus: String? = nil
    var onViewTask: (() -> Void)? = nil

    static func showsNotRecommendedBadge(for item: DataDirItem) -> Bool {
        item.isMigrationDiscouraged
    }

    var body: some View {
        Group {
            if level == 0 {
                ToolDirListColumns {
                    leadingNameColumn
                } size: {
                    sizeColumn
                } actions: {
                    trailingActionColumns
                }
            } else {
                HStack(spacing: 12) {
                    HStack(spacing: 0) {
                        ForEach(0..<level, id: \.self) { _ in
                            Rectangle()
                                .fill(AppPalette.hairline)
                                .frame(width: 1, height: 16)
                                .padding(.horizontal, 8)
                        }
                    }
                    .fixedSize()
                    leadingNameColumn
                    Spacer(minLength: 8)
                    sizeColumn
                    trailingActionColumns
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .contextMenu { contextMenuItems }
    }

    private var leadingNameColumn: some View {
        HStack(spacing: 12) {
            AppGlassIconTile(
                systemName: ToolDirectorySymbolCatalog.symbol(for: item),
                size: 32,
                cornerRadius: 8,
                iconFont: AppIconMetrics.row,
                foreground: .secondary
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(AppTypography.rowTitle)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if Self.showsNotRecommendedBadge(for: item) {
                        AppTagBadge(text: "不推荐".localized, tone: .danger, showsDot: true)
                    }

                    let effectiveStatus = activeStatus ?? item.displayedStatus
                    if effectiveStatus != DataDirStatus.local {
                        DataDirStatusBadge(status: effectiveStatus)
                            .lineLimit(1)
                    }
                    if activeStatus == nil, item.autoMountPaused {
                        DataDirStatusBadge(status: DataDirStatus.mountPaused)
                            .lineLimit(1)
                            .help(ManualMountPauseError.paused.localizedDescription)
                    }

                    if !item.isMigratable || item.status == DataDirStatus.parentRestricted {
                        Image(systemName: "lock")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.secondary.opacity(0.65))
                            .help((item.nonMigratableReason ?? "此目录不支持迁移").localized)
                    } else if item.requiresMountMigration {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.secondary)
                            .help("受保护应用数据：仅支持标准无缝模式迁出，快捷方式会被系统拒绝".localized)
                    }

                    if let onViewTask {
                        AppRowActionButton(
                            title: "查看进度".localized,
                            icon: "clock.arrow.circlepath",
                            role: .primary,
                            helpText: "查看进度".localized,
                            action: onViewTask
                        )
                    }
                }

                HStack(spacing: 6) {
                    Text(item.displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.path.path)

                    if item.status == DataDirStatus.parentRestricted,
                       let parentRestriction = item.nonMigratableReason,
                       !parentRestriction.isEmpty {
                        Text(verbatim: "·")
                            .foregroundColor(.secondary.opacity(0.45))
                        Text(parentRestriction)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(parentRestriction)
                    }
                }
                .font(AppTypography.caption)
                .foregroundColor(.secondary)
            }
        }
    }

    private var sizeColumn: some View {
        Group {
            if let size = item.size {
                Text(size)
                    .font(AppTypography.secondary)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            } else {
                Text("计算中...".localized)
                    .font(AppTypography.caption)
                    .foregroundColor(.secondary.opacity(0.6))
            }
        }
        .lineLimit(1)
    }

    private var trailingActionColumns: some View {
        HStack(spacing: 4) {
            if !item.description.isEmpty { DirectoryExplanationHelpIcon(explanation: item.description) }
            else { Color.clear.frame(width: 24, height: 28) }
            rowActionsButton
        }
    }

    private var rowActionsButton: some View {
        Button(action: presentRowActionMenu) {
            Image(systemName: "ellipsis").font(AppIconMetrics.toolbar)
                .foregroundColor(.secondary).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更多操作".localized)
        .help("更多操作".localized)
    }

    private struct ResolvedAction {
        let title: String
        let handler: @MainActor () -> Void
    }

    private var resolvedOperations: [ResolvedAction] {
        if let onViewTask {
            return [ResolvedAction(title: "查看进度".localized, handler: onViewTask)]
        }
        var ops: [ResolvedAction] = []
        if item.status == DataDirStatus.restored {
            if item.isMigratable {
                if prefersMountMigration, let onMountMigrate {
                    ops.append(ResolvedAction(title: "迁移到外部".localized) { onMountMigrate(item) })
                    if !item.requiresMountMigration && item.symlinkMigrationBlockedReason == nil {
                        ops.append(ResolvedAction(title: "改用快捷方式迁出".localized) { onMigrate(item) })
                    }
                } else {
                    ops.append(ResolvedAction(title: "迁移到外部".localized) { onMigrate(item) })
                    if let onMountMigrate {
                        ops.append(ResolvedAction(title: "改用标准无缝模式".localized) { onMountMigrate(item) })
                    }
                }
            }
            if let onMountRestore {
                ops.append(ResolvedAction(title: "查看旧副本".localized) { onMountRestore(item) })
            }
            return ops
        }
        if DataDirStatus.mountStatuses.contains(item.status) {
            if item.status == DataDirStatus.mounted, item.autoMountPaused, let onMount {
                ops.append(ResolvedAction(title: "恢复自动挂载".localized) { onMount(item) })
            } else if item.status == DataDirStatus.mounted, let onUnmount {
                ops.append(ResolvedAction(title: "卸载".localized) { onUnmount(item) })
            } else if [DataDirStatus.pendingMount, DataDirStatus.waitingForUnlock].contains(item.status), let onMount {
                let title = item.status == DataDirStatus.waitingForUnlock ? "解锁".localized : "挂载".localized
                ops.append(ResolvedAction(title: title) { onMount(item) })
            }
            if let onMountRestore {
                ops.append(ResolvedAction(title: "还原到本地".localized) { onMountRestore(item) })
            }
            return ops
        }
        if !item.isMigratable, item.hasMountTransferRecord, let onMountRestore {
            return [ResolvedAction(title: "还原到本地".localized) { onMountRestore(item) }]
        }
        if item.canRestore && (!item.isMigratable || item.status != DataDirStatus.needsNormalization) {
            return [ResolvedAction(title: "还原到本地".localized) { onRestore(item) }]
        }
        if item.status == DataDirStatus.parentRestricted { return [] }
        if item.status == "现有软链" && !item.isUserDirectoryLink {
            if item.linkedDestination != nil {
                ops.append(ResolvedAction(title: "查看位置".localized) { onManageExistingLink(item) })
            }
            return ops
        }
        guard item.isMigratable else { return [] }
        if item.status == "待规范" {
            if item.linkedDestination != nil {
                ops.append(ResolvedAction(title: "整理".localized) { onNormalizeManagedLink(item) })
            }
            if item.canRestore {
                ops.append(ResolvedAction(title: "还原到本地".localized) { onRestore(item) })
            }
            return ops
        }
        if item.status == "待接回", item.linkedDestination != nil {
            return [ResolvedAction(title: "恢复连接".localized) { onRelinkExternalData(item) }]
        }
        if item.status == "本地" {
            if item.requiresMountMigration {
                if let onMountMigrate {
                    ops.append(ResolvedAction(title: "迁移到外部".localized) { onMountMigrate(item) })
                    if classicModeActive {
                        ops.append(ResolvedAction(title: "改用快捷方式迁出".localized) { onMigrate(item) })
                    }
                }
            } else if item.symlinkMigrationBlockedReason != nil {
                if let onMountMigrate {
                    ops.append(ResolvedAction(title: "迁移到外部".localized) { onMountMigrate(item) })
                }
            } else if let onMountMigrate {
                if prefersMountMigration {
                    ops.append(ResolvedAction(title: "迁移到外部".localized) { onMountMigrate(item) })
                    ops.append(ResolvedAction(title: "改用快捷方式迁出".localized) { onMigrate(item) })
                } else {
                    ops.append(ResolvedAction(title: "迁移到外部".localized) { onMigrate(item) })
                    ops.append(ResolvedAction(title: "改用标准无缝模式".localized) { onMountMigrate(item) })
                }
            } else {
                ops.append(ResolvedAction(title: "迁移到外部".localized) { onMigrate(item) })
            }
        }
        return ops
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button("在 Finder 中显示".localized) {
            NSWorkspace.shared.activateFileViewerSelecting([item.linkedDestination ?? item.path])
        }
        Button("复制路径".localized) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.path.path, forType: .string)
        }
        let ops = resolvedOperations
        if !ops.isEmpty {
            Divider()
            ForEach(Array(ops.enumerated()), id: \.offset) { _, op in
                Button(op.title, action: op.handler)
            }
        }
    }

    @MainActor
    private func presentRowActionMenu() {
        var menuItems: [AppRowActionMenu.Item] = [
            .action(title: "在 Finder 中显示".localized) {
                NSWorkspace.shared.activateFileViewerSelecting([item.linkedDestination ?? item.path])
            },
            .action(title: "复制路径".localized) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path.path, forType: .string)
            }
        ]
        let ops = resolvedOperations
        if !ops.isEmpty {
            menuItems.append(.divider)
            for op in ops {
                menuItems.append(.action(title: op.title, handler: op.handler))
            }
        }
        AppRowActionMenu.present(menuItems)
    }
}

// MARK: - 目录用途悬停问号图标（懒挂载浮层，零滚动离屏开销）

private struct DirectoryExplanationHelpIcon: View {
    let explanation: String
    @Environment(\.isPageActive) private var isPageActive
    @State private var isPresented = false
    @State private var hoverPreview = false
    @State private var overIcon = false
    @State private var overPopover = false
    @State private var pendingHover: Task<Void, Never>?

    var body: some View {
        Button {
            pendingHover?.cancel()
            hoverPreview = false
            isPresented.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 13, weight: .regular))
                .foregroundColor((overIcon || isPresented) ? .primary.opacity(0.88) : .secondary.opacity(0.65))
                .frame(width: 24, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(explanation)
        .onScrollAwareHover { inside in
            guard isPageActive else { if overIcon { overIcon = false }; return }
            if overIcon != inside { overIcon = inside; updateHover() }
        }
        .background {
            if isPresented {
                Color.clear.popover(isPresented: $isPresented, arrowEdge: .top) {
                    Text(explanation)
                        .font(AppTypography.secondary)
                        .foregroundColor(.primary)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .frame(maxWidth: 280).fixedSize(horizontal: false, vertical: true)
                        .onHover { overPopover = $0; updateHover() }
                }
            }
        }
        .onChange(of: isPageActive) { if !$0 { resetHover() } }
        .onChange(of: isPresented) { if !$0 { pendingHover?.cancel(); hoverPreview = false; overPopover = false } }
        .onDisappear { resetHover() }
    }

    private func updateHover() {
        pendingHover?.cancel()
        if overIcon && !isPresented && isPageActive {
            pendingHover = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled, isPageActive, overIcon else { return }
                hoverPreview = true; isPresented = true
            }
        } else if hoverPreview && isPresented && !overIcon && !overPopover {
            pendingHover = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, !overIcon, !overPopover else { return }
                isPresented = false
            }
        }
    }

    private func resetHover() {
        pendingHover?.cancel(); overIcon = false; overPopover = false; hoverPreview = false; isPresented = false
    }
}

// MARK: - 优先级标签（统一收敛为低调中性/轻警示标签）

struct PriorityBadge: View {
    let priority: DataDirPriority

    private var tone: AppSemanticTone {
        switch priority {
        case .critical:    return .warning
        case .recommended: return .neutral
        case .optional:    return .neutral
        }
    }

    var body: some View {
        AppTagBadge(text: priority.localizedTitle, tone: tone, showsDot: priority == .critical)
    }
}

// MARK: - 数据目录状态徽章（零杂色，复用 `AppTagBadge`）

struct DataDirStatusBadge: View {
    let status: String
    var compact = true
    var isEmphasized = false

    var body: some View {
        AppTagBadge(icon: statusIcon, text: DataDirStatus.localized(status), tone: tone, isEmphasized: isEmphasized)
    }

    private var statusIcon: String {
        switch status {
        case "已链接": return "link"
        case "待规范": return "arrow.triangle.2.circlepath"
        case "现有软链": return "link"
        case "用户目录入口": return "link"
        case "待接回": return "link.badge.plus"
        case DataDirStatus.parentRestricted: return "lock"
        case "本地": return "internaldrive"
        case DataDirStatus.restored: return "arrow.uturn.backward.circle"
        case "已挂载": return "externaldrive.badge.checkmark"
        case "待挂载": return "externaldrive.badge.plus"
        case DataDirStatus.waitingForUnlock: return "lock"
        case DataDirStatus.mountPaused: return "pause.circle"
        case "卷丢失": return "externaldrive.badge.xmark"
        case "处理中": return "arrow.triangle.2.circlepath"
        case DataDirStatus.pendingCompletion: return "clock.arrow.circlepath"
        case "等待中": return "clock"
        case "已暂停": return "pause.circle"
        default:       return "questionmark.circle"
        }
    }

    private var tone: AppSemanticTone {
        switch status {
        case "已链接", "已挂载": return .success
        case "待规范", "待接回", "待挂载", DataDirStatus.mountPaused, "已暂停", "等待解锁": return .warning
        case "卷丢失": return .danger
        case "处理中": return .accent
        default: return .neutral
        }
    }
}
