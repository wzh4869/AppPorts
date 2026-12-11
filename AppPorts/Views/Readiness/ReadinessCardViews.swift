import AppKit
import SwiftUI

/// 展示检查对应的实际应用，帮助用户在系统设置中添加正确的副本。
struct RunningApplicationCard: View {
    private let application = LaunchReadinessChecker.RunningApplication()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("当前运行的 AppPorts".localized, systemImage: "app.badge.checkmark")
                .font(AppTypography.cardTitle)
            Text(String(format: "版本 %@（构建 %@）".localized, application.version, application.build))
                .font(AppDialogTypography.body)
            Text(application.url.path)
                .font(AppTypography.monoPath)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("在 Finder 中显示".localized) {
                    NSWorkspace.shared.activateFileViewerSelecting([application.url])
                }
                Button("复制路径".localized) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(application.url.path, forType: .string)
                }
            }
            .controlSize(.small)
            Text("检查针对当前进程，无法直接比对系统授权列表中的版本。若已开启但仍被拒绝，请将此处的 AppPorts 重新添加到「完全磁盘访问权限」，退出重开后再检查。".localized)
                .font(AppDialogTypography.body)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsCardBackground()
    }
}

/// 准备情况里的一张卡片，缺权限时右侧是可点击的「去授权」。
struct ReadinessCard: View {
    let item: LaunchReadinessChecker.Item
    var isEmbedded = false
    let onAction: (LaunchReadinessChecker.Item.Action) -> Void

    @ViewBuilder
    var body: some View {
        if isEmbedded {
            HStack(alignment: item.level == .ok ? .center : .top, spacing: AppSettingsStyle.gap) {
                VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
                    Text(item.title).font(AppSettingsStyle.rowFont)
                    if item.level != .ok {
                        Text(item.detail)
                            .font(AppSettingsStyle.secondaryFont)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                accessory
            }
            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
            .padding(.vertical, AppSettingsStyle.rowVerticalPadding)
            .frame(minHeight: AppSettingsStyle.minimumRowHeight)
            .help(item.detail)
        } else {
            SettingsStyleCard(icon: symbolName, iconColor: statusColor,
                title: item.title, detail: item.detail) {
                accessory
            }
        }
    }

    @ViewBuilder
    private var accessory: some View {
        if let action = item.action {
            VStack(alignment: .trailing, spacing: 6) {
                if action == .appManagement {
                    Text(statusText)
                        .font(isEmbedded ? AppSettingsStyle.secondaryFont : AppDialogTypography.body)
                        .foregroundColor(isEmbedded ? .primary : statusColor)
                }
                Button(action: { onAction(action) }) {
                    HStack(spacing: 3) {
                        Text("打开系统设置".localized)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(isEmbedded ? AppSettingsStyle.bodyFont
                        : AppDialogTypography.body.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(isEmbedded ? AppSettingsStyle.controlSize : .small)
                .help("去设置授予权限".localized)
            }
            .fixedSize(horizontal: true, vertical: false)
        } else {
            if isEmbedded {
                Label {
                    Text(statusText)
                } icon: {
                    Image(systemName: symbolName).foregroundStyle(statusColor)
                }
                .font(AppSettingsStyle.secondaryFont)
                .fixedSize()
            } else {
                Text(statusText)
                    .font(AppDialogTypography.body.weight(.semibold))
                    .foregroundColor(statusColor)
            }
        }
    }

    private var symbolName: String {
        switch item.level {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        }
    }

    private var statusText: String {
        switch item.level {
        case .ok: return "已就绪".localized
        case .warning: return item.action == .appManagement ? "无法确认".localized : "注意".localized
        case .failed: return "需要授权".localized
        }
    }

    private var statusColor: Color {
        switch item.level {
        case .ok: return AppSettingsStyle.success
        case .warning: return AppSettingsStyle.warning
        case .failed: return AppSettingsStyle.error
        }
    }
}

// MARK: - 设置页风格的卡片

extension View {
    func settingsCardBackground(opacity: Double = 0.03) -> some View {
        self
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(opacity))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                    .strokeBorder(AppPalette.hairline, lineWidth: 1)
            )
    }
}

struct SettingsStyleCard<Accessory: View>: View {
    let icon: String
    let iconColor: Color
    let title: String
    let detail: String
    var isEmbedded: Bool
    let accessory: Accessory

    init(
        icon: String,
        iconColor: Color,
        title: String,
        detail: String,
        isEmbedded: Bool = false,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.detail = detail
        self.isEmbedded = isEmbedded
        self.accessory = accessory()
    }

    @ViewBuilder
    var body: some View {
        if isEmbedded { cardContent }
        else { cardContent.settingsCardBackground() }
    }

    private var cardContent: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: AppIconMetrics.sectionHeader))
                        .foregroundColor(iconColor)

                    Text(title)
                        .font(isEmbedded ? AppTypography.rowTitle : AppTypography.cardTitle)
                        .foregroundColor(.primary)
                }

                Text(detail)
                    .font(isEmbedded ? AppSettingsStyle.secondaryFont : AppDialogTypography.body)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            accessory
        }
    }
}
