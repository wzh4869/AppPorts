//
//  ReadinessCheckView.swift
//  AppPorts
//
//  迁移前的准备情况：权限是否齐全、外部存储格式是否满足要求。
//

import AppKit
import SwiftUI

@MainActor
struct ReadinessCheckView: View {
    enum RefreshPlacement {
        case top
        case bottom
        case hidden
    }

    var refreshPlacement: RefreshPlacement = .top
    var footnote: String?
    var onOpenSettings: (() -> Void)?
    var isEmbedded: Bool
    var showsLegacyPermissionReset: Bool
    @StateObject private var model: ReadinessCheckModel
    @State private var isResettingLegacyPermissions = false
    @State private var legacyResetFeedback: String?
    @State private var legacyResetFeedbackIsError = false

    init(refreshPlacement: RefreshPlacement = .top, footnote: String? = nil,
         onOpenSettings: (() -> Void)? = nil, isEmbedded: Bool = false,
         showsLegacyPermissionReset: Bool = true,
         model: ReadinessCheckModel? = nil) {
        self.refreshPlacement = refreshPlacement
        self.footnote = footnote
        self.onOpenSettings = onOpenSettings
        self.isEmbedded = isEmbedded
        self.showsLegacyPermissionReset = showsLegacyPermissionReset
        _model = StateObject(wrappedValue: model ?? ReadinessCheckModel())
    }

    private var resettablePermissions: [LegacyPermissionResetter.PermissionKind] {
        var result: [LegacyPermissionResetter.PermissionKind] = []
        if let item = model.items.first(where: { $0.id == LaunchReadinessChecker.ItemID.appManagement }),
           item.level != .ok {
            result.append(.appManagement)
        }
        if let item = model.items.first(where: { $0.id == LaunchReadinessChecker.ItemID.fullDiskAccess }),
           item.level == .failed {
            result.append(.fullDiskAccess)
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isEmbedded ? 0 : 12) {
            if refreshPlacement == .top {
                refreshRow
            }

            if model.items.isEmpty {
                loadingCard
            } else {
                ForEach(model.items) { item in
                    ReadinessCard(item: item, isEmbedded: isEmbedded) { action in
                        openSettings(for: action)
                    }
                    if isEmbedded, item.id != model.items.last?.id { Divider() }
                }

                if showsLegacyPermissionReset && !resettablePermissions.isEmpty {
                    if isEmbedded { Divider() }
                    legacyResetCard
                }
            }

            if refreshPlacement == .bottom {
                refreshRow
            }
        }
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
        .onChange(of: resettablePermissions) { current in
            if current.isEmpty {
                legacyResetFeedback = nil
                legacyResetFeedbackIsError = false
            }
        }
    }

    private var refreshRow: some View {
        HStack(spacing: 8) {
            if let footnote {
                Text(footnote)
                    .font(AppDialogTypography.body)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if model.isChecking {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
            }

            Button(action: model.refresh) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                    Text("重新检查".localized)
                }
                .font(AppDialogTypography.body)
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .disabled(model.isChecking)
        }
        .padding(.top, refreshPlacement == .bottom ? 2 : 0)
    }

    @ViewBuilder
    private var loadingCard: some View {
        if isEmbedded {
            loadingContent
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, AppSettingsStyle.rowVerticalPadding)
                .frame(maxWidth: .infinity, minHeight: AppSettingsStyle.minimumRowHeight, alignment: .leading)
        } else {
            loadingContent.settingsCardBackground()
        }
    }

    private var loadingContent: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("正在检查…".localized)
                .font(AppDialogTypography.body)
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private var legacyResetCard: some View {
        if isEmbedded {
            legacyResetContent
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, AppSettingsStyle.rowVerticalPadding)
        } else {
            legacyResetContent.settingsCardBackground()
        }
    }

    private var legacyResetContent: some View {
        VStack(alignment: .leading, spacing: isEmbedded ? AppSettingsStyle.relatedGap : 8) {
            HStack(alignment: .center, spacing: 12) {
                Text("若系统设置中 AppPorts 开关已开但仍未生效，可能是旧版本证书残留，可先清理旧记录再重新授权。".localized)
                    .font(isEmbedded ? AppSettingsStyle.secondaryFont : AppDialogTypography.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: resetLegacyPermissions) {
                    HStack(spacing: 5) {
                        if isResettingLegacyPermissions {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.7)
                        }
                        Text("清理旧版授权记录".localized)
                    }
                    .font(isEmbedded ? AppSettingsStyle.bodyFont : AppDialogTypography.body.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(isEmbedded ? AppSettingsStyle.controlSize : .small)
                .disabled(isResettingLegacyPermissions)
                .fixedSize(horizontal: true, vertical: false)
                .help("清理旧证书留下的系统权限记录；清理完全磁盘访问权限时可能会请求管理员授权。".localized)
            }

            if let legacyResetFeedback {
                Text(legacyResetFeedback)
                    .font(isEmbedded ? AppSettingsStyle.secondaryFont : AppDialogTypography.body)
                    .foregroundStyle(legacyResetFeedbackIsError ? AppSettingsStyle.error : AppSettingsStyle.success)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func resetLegacyPermissions() {
        let targets = resettablePermissions
        guard !targets.isEmpty, !isResettingLegacyPermissions else { return }
        guard AppInstallationLocation.confirmIfNeeded() else { return }

        isResettingLegacyPermissions = true
        legacyResetFeedback = nil
        legacyResetFeedbackIsError = false

        Task {
            defer { isResettingLegacyPermissions = false }
            do {
                let outcome = try await LegacyPermissionResetter.shared.resetManually(permissions: targets)
                model.refresh()
                if outcome.allSucceeded {
                    legacyResetFeedback = "已清理旧版授权记录，请点击上方“打开系统设置”重新添加并开启开关。".localized
                    legacyResetFeedbackIsError = false
                } else {
                    legacyResetFeedback = "未能自动清理部分旧版授权记录，请在系统设置中选中旧的 AppPorts 后点“-”移除再重新添加。".localized
                    legacyResetFeedbackIsError = true
                }
            } catch is CancellationError {
                return
            } catch {
                legacyResetFeedback = error.localizedDescription
                legacyResetFeedbackIsError = true
            }
        }
    }

    private func openSettings(for action: LaunchReadinessChecker.Item.Action) {
        FullDiskAccessGuide.shared.openSettings(for: action, dismiss: onOpenSettings)
    }
}

/// 主界面其他入口使用的独立准备情况面板。
struct ReadinessCheckSheet: View {
    var onOpenSettings: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: AppIconMetrics.dialogHeader))
                    .foregroundColor(.accentColor)

                Text("准备情况".localized)
                    .font(AppDialogTypography.title)

                Spacer()

                Button(action: { dismiss() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("关闭".localized)
                .accessibilityLabel("关闭".localized)
            }
            .padding(.bottom, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    RunningApplicationCard()
                    ReadinessCheckView(onOpenSettings: {
                        dismiss()
                        onOpenSettings?()
                    })
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(AppMetrics.dialogPadding)
        .appDialogTypography()
        .frame(width: 560, height: 600)
        .background(AppSurfaceColors.content)
    }
}
