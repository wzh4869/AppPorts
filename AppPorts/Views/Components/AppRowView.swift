//
//  AppRowView.swift
//  AppPorts
//
//  Created by shimoko.com on 2026/2/6.
//

import SwiftUI
import AppKit

/// 应用列表行视图（统一字号层级、行内克制操作按钮与 WarningSheet 确认弹窗）
struct AppRowView: View {
    let app: AppItem
    var pane: ContentView.AppsPaneMode = .local
    var nameLineLimit = 1
    var showsStatus = true
    let showDeleteLinkButton: Bool
    let onDeleteLink: (AppItem) -> Void
    let onResign: ((AppItem) -> Void)?
    let onRestoreSignature: ((AppItem) -> Void)?
    var onMoveOutWholeSymlink: ((AppItem) -> Void)? = nil
    var onRepairDock: ((AppItem) -> Void)? = nil
    var onRepairSignature: ((AppItem) -> Void)? = nil
    var activeTaskStatus: String? = nil
    var onViewTask: (() -> Void)? = nil

    @State private var deleteConfirmationRequest: WarningSheetRequest?

    var body: some View {
        AppMigrationListColumns {
            HStack(spacing: 11) {
                AppIconView(url: app.displayURL, size: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.displayName)
                        .font(AppTypography.rowTitle)
                        .foregroundColor(.primary)
                        .lineLimit(nameLineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                        .truncationMode(.tail)
                        .help(app.displayName)
                    StatusBadge(
                        app: app,
                        onRepairSignature: onRepairSignature,
                        showsCachedBadges: !showsStatus
                    )
                    .allowsHitTesting(showsStatus)
                    if showsStatus && onViewTask == nil {
                        signatureRepairButton
                    }
                    if showsStatus {
                        viewTaskButton
                    } else {
                        viewTaskButton.hidden()
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } status: {
            AppRowStatusBadge(
                app: app,
                pane: pane,
                showsInteractive: showsStatus,
                activeTaskStatus: activeTaskStatus,
                onViewTask: onViewTask
            )
            .allowsHitTesting(showsStatus)
        } size: {
            Text(app.size ?? "计算中...".localized)
                .font(AppTypography.secondary)
                .foregroundColor(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        } actions: {
            rowActions
        }
        .appMeasureTableColumns()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .contextMenu { if showsStatus { appMenuItems } }
        .warningSheet($deleteConfirmationRequest)
    }

    private var canDeleteLink: Bool {
        (showDeleteLinkButton && app.status == AppStatus.linked) || app.status == AppStatus.orphanedLink
    }

    private var deleteActionTitle: String {
        app.status == AppStatus.orphanedLink ? "清理失效本地入口".localized : "删除本地入口".localized
    }

    private func presentDeleteConfirmation() {
        deleteConfirmationRequest = WarningSheetRequest(
            title: deleteActionTitle,
            icon: "trash",
            tint: AppPalette.danger,
            intro: String(format: "确定删除「%@」的本地入口吗？外部应用文件会保留。".localized, app.displayName),
            actions: [
                WarningAction("直接删除".localized, style: .destructive) {
                    onDeleteLink(app)
                }
            ]
        )
    }

    @ViewBuilder
    private var appMenuItems: some View {
        Button("在 Finder 中显示".localized) {
            NSWorkspace.shared.activateFileViewerSelecting([app.path])
        }

        if let onViewTask {
            Divider()
            Button("查看进度".localized, action: onViewTask)
        } else {
            if app.status == AppStatus.linked || app.status == AppStatus.partialLinked,
               let onRepairDock {
                Divider()
                Button("修复 Dock 图标".localized) {
                    onRepairDock(app)
                }
            }

            if (app.status == AppStatus.local || app.status == AppStatus.pendingMoveOut) && !app.isSystemApp, let onMoveOutWholeSymlink {
                Divider()
                Button("改用快捷方式迁出".localized) {
                    onMoveOutWholeSymlink(app)
                }
            }

            if app.needsSignatureAttention, let onRepairSignature {
                Divider()
                Button(signatureActionTitle) {
                    onRepairSignature(app)
                }
            }

            if !app.isResigned,
               !app.isFolder,
               !app.isSystemApp,
               app.status != AppStatus.orphanedLink,
               app.displayURL.pathExtension.lowercased() == "app",
               let onResign {
                Divider()
                Button("重签名此应用".localized) {
                    onResign(app)
                }
                .disabled(app.isRunning)
            }

            if let onRestoreSignature, app.isResigned || app.signatureCheckUnavailable {
                Divider()
                Button("恢复原始签名".localized) {
                    onRestoreSignature(app)
                }
            }

            if canDeleteLink {
                Divider()
                Button(role: .destructive) { presentDeleteConfirmation() } label: {
                    Text(deleteActionTitle)
                }
            }
        }
    }

    @ViewBuilder
    private var viewTaskButton: some View {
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

    private var signatureActionTitle: String {
        app.signatureCheckUnavailable ? "检查签名".localized : "查看修复步骤".localized
    }

    @ViewBuilder
    private var signatureRepairButton: some View {
        if app.needsSignatureAttention, let onRepairSignature {
            AppRowActionButton(
                title: app.signatureCheckUnavailable ? "检查签名".localized : "修复".localized,
                icon: app.signatureCheckUnavailable ? "arrow.clockwise" : "wrench.and.screwdriver",
                role: .secondary,
                helpText: signatureActionTitle
            ) {
                onRepairSignature(app)
            }
        }
    }

    private var rowActions: some View {
        Button {
            guard showsStatus else { return }
            presentRowActionMenu()
        } label: {
            Image(systemName: "ellipsis")
                .font(AppIconMetrics.toolbar)
                .foregroundColor(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!showsStatus)
        .accessibilityLabel("更多操作".localized)
        .help("更多操作".localized)
    }

    @MainActor
    private func presentRowActionMenu() {
        var items: [AppRowActionMenu.Item] = [
            .action(title: "在 Finder 中显示".localized) {
                NSWorkspace.shared.activateFileViewerSelecting([app.path])
            }
        ]

        if let onViewTask {
            items.append(.divider)
            items.append(.action(title: "查看进度".localized, handler: onViewTask))
        } else {
            if app.status == AppStatus.linked || app.status == AppStatus.partialLinked,
               let onRepairDock {
                items.append(.divider)
                items.append(.action(title: "修复 Dock 图标".localized) {
                    onRepairDock(app)
                })
            }

            if (app.status == AppStatus.local || app.status == AppStatus.pendingMoveOut) && !app.isSystemApp,
               let onMoveOutWholeSymlink {
                items.append(.divider)
                items.append(.action(title: "改用快捷方式迁出".localized) {
                    onMoveOutWholeSymlink(app)
                })
            }

            if app.needsSignatureAttention, let onRepairSignature {
                items.append(.divider)
                items.append(.action(title: signatureActionTitle) {
                    onRepairSignature(app)
                })
            }

            if !app.isResigned,
               !app.isFolder,
               !app.isSystemApp,
               app.status != AppStatus.orphanedLink,
               app.displayURL.pathExtension.lowercased() == "app",
               let onResign {
                items.append(.divider)
                items.append(.action(title: "重签名此应用".localized, isEnabled: !app.isRunning) {
                    onResign(app)
                })
            }

            if let onRestoreSignature, app.isResigned || app.signatureCheckUnavailable {
                items.append(.divider)
                items.append(.action(title: "恢复原始签名".localized) {
                    onRestoreSignature(app)
                })
            }

            if canDeleteLink {
                items.append(.divider)
                items.append(.action(title: deleteActionTitle, isDestructive: true) {
                    presentDeleteConfirmation()
                })
            }
        }

        AppRowActionMenu.present(items)
    }
}
