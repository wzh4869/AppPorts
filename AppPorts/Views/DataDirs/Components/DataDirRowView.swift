//
//  DataDirRowView.swift
//  AppPorts
//

import SwiftUI
import AppKit

/// 工具目录与通用数据目录列表行视图（分类线性 SF Symbols + 极简中性徽章 + 克制操作按钮）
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

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content.onDisappear { PopupMenuPanel.shared.dismiss() }
    }

    private var content: some View {
        Group {
            if level == 0 {
                ToolDirListColumns {
                    leadingNameColumn
                } size: {
                    sizeColumn
                } status: {
                    statusColumn
                } actions: {
                    operationButtons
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
                    statusColumn
                    operationButtons
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.14)
                        : (isHovered ? Color.primary.opacity(0.04) : .clear)
                )
                .animation(reduceMotion ? nil : AppMotion.interaction, value: isHovered)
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

    private var leadingNameColumn: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppPalette.subtleFill)
                .frame(width: 32, height: 32)
                .overlay {
                    Image(systemName: ToolDirectorySymbolCatalog.symbol(for: item))
                        .font(AppIconMetrics.row)
                        .foregroundColor(.secondary)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(AppPalette.hairline, lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(AppTypography.rowTitle)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    PriorityBadge(priority: item.priority)

                    if item.requiresMountMigration {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.secondary)
                            .help("受保护应用数据：仅支持标准无缝模式迁出，快捷方式会被系统拒绝".localized)
                    }
                }

                HStack(spacing: 6) {
                    Text(item.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    let parentRestriction = item.status == DataDirStatus.parentRestricted ? item.nonMigratableReason : nil
                    let detail = parentRestriction ?? item.description
                    if !detail.isEmpty {
                        Text(verbatim: "·")
                            .foregroundColor(.secondary.opacity(0.45))
                        Text(detail)
                            .foregroundColor(.secondary.opacity(parentRestriction == nil ? 0.78 : 1))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(detail)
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
                    .font(AppTypography.secondaryMedium)
                    .foregroundColor(size == "—" ? .secondary : .primary)
                    .monospacedDigit()
            } else {
                Text("计算中...".localized)
                    .font(AppTypography.caption)
                    .foregroundColor(.secondary.opacity(0.6))
            }
        }
        .lineLimit(1)
    }

    private var statusColumn: some View {
        VStack(alignment: .trailing, spacing: 3) {
            DataDirStatusBadge(status: activeStatus ?? item.displayedStatus)
                .lineLimit(1)
            if activeStatus == nil, item.autoMountPaused {
                DataDirStatusBadge(status: DataDirStatus.mountPaused)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .help(ManualMountPauseError.paused.localizedDescription)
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
        AppTagBadge(
            text: priority.localizedTitle,
            tone: tone,
            showsDot: priority == .critical
        )
    }
}

// MARK: - 数据目录状态徽章（零杂色，复用 `AppTagBadge`）

struct DataDirStatusBadge: View {
    let status: String
    var compact = true
    var isEmphasized = false

    var body: some View {
        AppTagBadge(
            icon: statusIcon,
            text: DataDirStatus.localized(status),
            tone: tone,
            isEmphasized: isEmphasized
        )
    }

    private var statusIcon: String {
        switch status {
        case "已链接": return "link"
        case "待规范": return "arrow.triangle.2.circlepath"
        case "现有软链": return "link"
        case "用户目录入口": return "link"
        case "待接回": return "link.badge.plus"
        case DataDirStatus.parentRestricted: return "lock"
        case "本地": return "laptopcomputer"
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
        case "已链接", "已挂载":
            return .success
        case "待规范", "待接回", "待挂载", DataDirStatus.mountPaused, "已暂停", "等待解锁":
            return .warning
        case "卷丢失":
            return .danger
        case "处理中":
            return .accent
        case "现有软链", "用户目录入口", "本地", DataDirStatus.restored, "等待中":
            return .neutral
        default:
            return .neutral
        }
    }
}
