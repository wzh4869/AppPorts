//
//  CustomDirRowView.swift
//  AppPorts
//

import SwiftUI
import AppKit

struct CustomDirRowView: View {
    let entry: CustomDirEntry
    let isSelected: Bool
    let onDeleteLink: (CustomDirEntry) -> Void
    let onRemove: (CustomDirConfig) -> Void
    var onMount: ((CustomDirEntry) -> Void)? = nil
    var onUnmount: ((CustomDirEntry) -> Void)? = nil
    var onRestore: ((CustomDirEntry) -> Void)? = nil
    var activeStatus: String? = nil
    var onViewTask: (() -> Void)? = nil

    private var showsDeleteLinkButton: Bool {
        entry.kind == .local
            && (entry.status == CustomDirStatus.linked || entry.status == CustomDirStatus.orphanedLink)
    }

    var body: some View {
        AppListColumns {
            HStack(spacing: 11) {
                RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                    .fill(AppPalette.subtleFill)
                    .frame(width: AppIconMetrics.rowLeadingContainerSize, height: AppIconMetrics.rowLeadingContainerSize)
                    .overlay {
                        Image(systemName: entry.kind == .local ? "folder" : "server.rack")
                            .font(AppIconMetrics.row)
                            .foregroundColor(.secondary)
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                            .strokeBorder(AppPalette.hairline, lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name)
                        .font(AppTypography.rowTitle)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(entry.name)
                    Text(entry.url.path)
                        .font(AppTypography.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(entry.url.path)
                    HStack(spacing: 6) {
                        CustomDirStatusBadge(status: activeStatus ?? entry.status)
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
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        } size: {
            Text(entry.size ?? (entry.status == CustomDirStatus.missing ? "—" : "计算中...".localized))
                .font(AppTypography.secondary)
                .foregroundColor(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        } actions: {
            Button(action: presentRowActionMenu) {
                Image(systemName: "ellipsis")
                    .font(AppIconMetrics.toolbar)
                    .foregroundColor(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多操作".localized)
            .help("更多操作".localized)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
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
            if entry.kind == .local, entry.status == CustomDirStatus.mounted {
                if let onUnmount {
                    Divider()
                    Button("卸载".localized) { onUnmount(entry) }
                }
                if let onRestore {
                    Button("还原到本地".localized) { onRestore(entry) }
                }
            } else if entry.kind == .local,
                      [CustomDirStatus.pendingMount, CustomDirStatus.volumeMissing,
                       CustomDirStatus.waitingForUnlock].contains(entry.status),
                      let onMount {
                Divider()
                Button(entry.status == CustomDirStatus.waitingForUnlock ? "解锁".localized : "挂载".localized) {
                    onMount(entry)
                }
            }
            if showsDeleteLinkButton {
                Divider()
                Button("删除本地入口".localized) { onDeleteLink(entry) }
            }
            Divider()
            Button("移除记录".localized) { onRemove(entry.config) }
                .disabled(CustomDirStatus.mountStatuses.contains(entry.status))
        }
    }

    @MainActor
    private func presentRowActionMenu() {
        var items: [AppRowActionMenu.Item] = [
            .action(title: "在 Finder 中显示".localized) {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
        ]

        if let onViewTask {
            items.append(.divider)
            items.append(.action(title: "查看进度".localized, handler: onViewTask))
        } else {
            if entry.kind == .local, entry.status == CustomDirStatus.mounted {
                if let onUnmount {
                    items.append(.divider)
                    items.append(.action(title: "卸载".localized) { onUnmount(entry) })
                }
                if let onRestore {
                    items.append(.action(title: "还原到本地".localized) { onRestore(entry) })
                }
            } else if entry.kind == .local,
                      [CustomDirStatus.pendingMount, CustomDirStatus.volumeMissing,
                       CustomDirStatus.waitingForUnlock].contains(entry.status),
                      let onMount {
                items.append(.divider)
                let title = entry.status == CustomDirStatus.waitingForUnlock ? "解锁".localized : "挂载".localized
                items.append(.action(title: title) { onMount(entry) })
            }
            if showsDeleteLinkButton {
                items.append(.divider)
                items.append(.action(title: "删除本地入口".localized) { onDeleteLink(entry) })
            }
            items.append(.divider)
            items.append(.action(
                title: "移除记录".localized,
                isEnabled: !CustomDirStatus.mountStatuses.contains(entry.status)
            ) {
                onRemove(entry.config)
            })
        }

        AppRowActionMenu.present(items)
    }
}

private struct CustomDirStatusBadge: View {
    let status: String

    private var tone: AppSemanticTone {
        switch status {
        case CustomDirStatus.linked, CustomDirStatus.mounted:
            return .success
        case CustomDirStatus.pendingRelink, CustomDirStatus.pendingMount,
             CustomDirStatus.waitingForUnlock, "已暂停":
            return .warning
        case CustomDirStatus.orphanedLink, CustomDirStatus.destinationConflict,
             CustomDirStatus.volumeMissing:
            return .danger
        case "处理中":
            return .accent
        default:
            return .neutral
        }
    }

    private var statusIcon: String {
        switch status {
        case CustomDirStatus.local:
            return "house"
        case CustomDirStatus.linked:
            return "link"
        case CustomDirStatus.mounted:
            return "externaldrive.badge.checkmark"
        case CustomDirStatus.external:
            return "server.rack"
        case CustomDirStatus.pendingRelink:
            return "link.badge.plus"
        case CustomDirStatus.pendingMount:
            return "externaldrive.badge.plus"
        case CustomDirStatus.waitingForUnlock:
            return "lock"
        case CustomDirStatus.orphanedLink, CustomDirStatus.destinationConflict:
            return "exclamationmark.triangle"
        case CustomDirStatus.volumeMissing:
            return "externaldrive.badge.xmark"
        case CustomDirStatus.retainedCopy:
            return "doc.on.doc"
        case CustomDirStatus.missing:
            return "questionmark.circle"
        case "处理中":
            return "arrow.triangle.2.circlepath"
        case "等待中":
            return "clock"
        case "已暂停":
            return "pause.circle"
        default:
            return "questionmark.circle"
        }
    }

    var body: some View {
        AppTagBadge(
            icon: statusIcon,
            text: CustomDirStatus.localized(status),
            tone: tone
        )
    }
}
