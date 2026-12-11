import SwiftUI

/// 全应用统一的状态与属性标签组件。
///
/// 统一替代此前各自硬编码字号、圆角与彩虹配色的 `BadgeCapsuleLabel`、
/// `DataDirStatusBadge`、`CustomDirStatusBadge` 与 `PriorityBadge`。
struct AppTagBadge: View {
    var icon: String? = nil
    var prefix: String? = nil
    let text: String
    var tone: AppSemanticTone = .neutral
    var showsDot: Bool = false
    var isEmphasized: Bool = false

    private var foregroundColor: Color {
        isEmphasized ? .white : tone.foreground
    }

    private var backgroundColor: Color {
        isEmphasized ? Color.white.opacity(0.16) : tone.fill
    }

    private var borderColor: Color {
        isEmphasized ? Color.white.opacity(0.28) : tone.border
    }

    var body: some View {
        HStack(spacing: 4) {
            if showsDot {
                Circle()
                    .fill(foregroundColor)
                    .frame(width: 5, height: 5)
            } else if let icon, !icon.isEmpty {
                Image(systemName: icon)
                    .font(AppIconMetrics.badge)
            }

            if let prefix, !prefix.isEmpty {
                Text(prefix)
                    .font(AppTypography.captionMedium)
                    .lineLimit(1)
                Rectangle()
                    .fill(foregroundColor.opacity(0.32))
                    .frame(width: 0.75, height: 9)
            }

            Text(text)
                .font(AppTypography.captionMedium)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .foregroundColor(foregroundColor)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.badgeCornerRadius, style: .continuous)
                .fill(backgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppMetrics.badgeCornerRadius, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 0.5)
        )
    }
}
