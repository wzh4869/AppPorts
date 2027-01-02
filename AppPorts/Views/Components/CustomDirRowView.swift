//
//  CustomDirRowView.swift
//  AppPorts
//
//  Created by Codex on 2026/6/26.
//

import SwiftUI
import AppKit

struct CustomDirRowView: View {
    let entry: CustomDirEntry
    let isSelected: Bool
    let onDeleteLink: (CustomDirEntry) -> Void
    let onRemove: (CustomDirConfig) -> Void
    /// 卷挂载：本地项本身就是外置卷的挂载点，由挂载账本管理。
    var onMount: ((CustomDirEntry) -> Void)? = nil
    var onUnmount: ((CustomDirEntry) -> Void)? = nil
    /// 还原：卸载卷并把数据搬回本地。与「卸载卷」不同，后者会把数据留在外置盘上。
    var onRestore: ((CustomDirEntry) -> Void)? = nil
    var onDeleteExternal: ((CustomDirEntry) -> Void)? = nil
    var activeStatus: String? = nil
    var onViewTask: (() -> Void)? = nil

    private var showsDeleteLinkButton: Bool {
        entry.kind == .local
            && (entry.status == CustomDirStatus.linked || entry.status == CustomDirStatus.orphanedLink)
    }

    var body: some View {
        AppListColumns {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.11))
                    .frame(width: 32, height: 32)
                    .overlay(
                        Image(systemName: entry.kind == .local ? "folder" : "externaldrive")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    )
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(entry.name)
                    Text(entry.url.path)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(entry.url.path)
                    HStack(spacing: 6) {
                        CustomDirStatusBadge(status: activeStatus ?? entry.status)
                        if let onViewTask {
                            Button(action: onViewTask) {
                                Label("查看进度".localized, systemImage: "clock.arrow.circlepath")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.accentColor)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                                    .background(Color.accentColor.opacity(0.08))
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 0.75)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("查看进度".localized)
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        } size: {
            VStack(alignment: .trailing, spacing: 2) {
                Text(entry.size ?? (entry.status == CustomDirStatus.missing ? "—" : "计算中...".localized))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                if let allocatedSubtitle = entry.allocatedSizeSubtitle {
                    Text(allocatedSubtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary.opacity(0.85))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
        } actions: {
            Menu { menuItems } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("更多操作".localized)
            .help("更多操作".localized)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(AppListSelectionAppearance())
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .contextMenu { menuItems }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("在 Finder 中显示".localized) {
            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
        }
        if let onViewTask {
            Divider()
            Button("查看进度".localized, action: onViewTask)
        } else {
            if entry.status == CustomDirStatus.linked || entry.status == CustomDirStatus.mounted {
                ExternalTransferAction(subject: .directory(entry.config.localURL))
            }
            if entry.kind == .local, entry.status == CustomDirStatus.mounted {
                if let onUnmount {
                    Divider()
                    Button("卸载卷".localized) { onUnmount(entry) }
                }
                if let onRestore {
                    Button("还原到本地".localized) { onRestore(entry) }
                }
            } else if entry.kind == .local,
                      [CustomDirStatus.pendingMount, CustomDirStatus.volumeMissing,
                       CustomDirStatus.waitingForUnlock].contains(entry.status),
                      let onMount {
                Divider()
                Button(entry.status == CustomDirStatus.waitingForUnlock ? "解锁卷".localized : "挂载卷".localized) {
                    onMount(entry)
                }
            }
            if showsDeleteLinkButton {
                Divider()
                Button("断开链接".localized) { onDeleteLink(entry) }
            }
            Divider()
            // 只要这条记录还挂在挂载账本上（已挂载、待挂载、卷丢失、等待解锁），
            // 移除配置都会留下 ContainerMountRecord：行消失后卸载/还原/解锁入口
            // 也跟着消失，只能从账本里手动收拾。所以按状态集合禁用，而不是只看已挂载。
            Button("移除记录".localized) { onRemove(entry.config) }
                .disabled(CustomDirStatus.mountStatuses.contains(entry.status))
            if let onDeleteExternal {
                Divider()
                Button("删除外部数据并移除记录".localized, role: .destructive) { onDeleteExternal(entry) }
            }
        }
    }
}

private struct CustomDirStatusBadge: View {
    let status: String

    private var color: Color {
        switch status {
        case CustomDirStatus.local:
            return AppSemanticColors.neutral
        case "处理中":
            return AppSemanticColors.info
        case CustomDirStatus.linked:
            return AppSemanticColors.positive
        case CustomDirStatus.mounted:
            return AppSemanticColors.externalStorage
        case CustomDirStatus.pendingRelink, "已暂停", CustomDirStatus.pendingMount, CustomDirStatus.waitingForUnlock:
            return AppSemanticColors.caution
        case CustomDirStatus.orphanedLink, CustomDirStatus.destinationConflict, CustomDirStatus.volumeMissing:
            return AppSemanticColors.danger
        default:
            return AppSemanticColors.neutral
        }
    }

    var body: some View {
        Text(CustomDirStatus.localized(status))
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundColor(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.1))
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(color.opacity(0.2), lineWidth: 0.5)
            )
    }
}
