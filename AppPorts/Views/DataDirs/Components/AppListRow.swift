import SwiftUI
import AppKit

// MARK: - 应用选择列表行

/// 左侧应用列表行视图（带 Hover、选中态及应用数据汇总大小）
struct AppListRow: View {
    let app: AppItem
    let isSelected: Bool
    let hasMigratedData: Bool
    let sizeSummary: AppDataRowSizeSummary?
    let isSizing: Bool

    @State var isHovered = false

    var showsMigratedBreakdown: Bool {
        hasMigratedData || (sizeSummary?.hasMigratedItems == true)
    }

    var totalSizeText: String? {
        guard let sizeSummary else {
            return isSizing ? "计算中...".localized : nil
        }
        if sizeSummary.isCalculating && sizeSummary.totalBytes == 0 {
            return "计算中...".localized
        }
        return LocalizedByteCountFormatter.string(fromByteCount: sizeSummary.totalBytes)
    }

    var migratedBreakdown: (migrated: String, local: String)? {
        guard showsMigratedBreakdown, sizeSummary != nil || isSizing else { return nil }
        return Self.breakdownLabels(for: sizeSummary)
    }

    static func breakdownLabels(for summary: AppDataRowSizeSummary?) -> (migrated: String, local: String) {
        func sizeText(_ bytes: Int64?) -> String {
            guard let bytes, bytes > 0 || summary?.isCalculating == false else {
                return "计算中...".localized
            }
            return LocalizedByteCountFormatter.string(fromByteCount: bytes)
        }
        return (
            "已迁出".localized + " " + sizeText(summary?.migratedBytes),
            "本地".localized + " " + sizeText(summary?.localBytes)
        )
    }

    static func accessibilitySizeDescription(
        for sizeSummary: AppDataRowSizeSummary?,
        hasMigratedData: Bool,
        breakdown: (migrated: String, local: String)? = nil
    ) -> String {
        guard let sizeSummary else { return "" }
        var text: String
        if hasMigratedData || sizeSummary.hasMigratedItems {
            let labels = breakdown ?? breakdownLabels(for: sizeSummary)
            text = labels.migrated + " · " + labels.local
        } else if sizeSummary.isCalculating && sizeSummary.totalBytes == 0 {
            text = "计算中...".localized
        } else {
            text = LocalizedByteCountFormatter.string(fromByteCount: sizeSummary.totalBytes)
        }
        if sizeSummary.isIncomplete {
            text += "（统计不完整）".localized
        } else if sizeSummary.isCalculating && sizeSummary.totalBytes > 0 {
            text += "（统计中）".localized
        }
        return text
    }

    var body: some View {
        let breakdown = migratedBreakdown
        let sizeDescription = Self.accessibilitySizeDescription(
            for: sizeSummary,
            hasMigratedData: hasMigratedData,
            breakdown: breakdown
        )

        HStack(spacing: 8) {
            AppIconView(url: app.displayURL, size: 32)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(app.displayName)
                        .font(isSelected ? AppTypography.rowTitle : AppTypography.body)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    // 已本地签名标记（统一去杂色）
                    if app.isResigned {
                        Image(systemName: "checkmark.seal")
                            .font(AppIconMetrics.badge)
                            .foregroundColor(.secondary)
                            .help("此应用已使用本地签名".localized)
                    }

                    Spacer(minLength: 4)

                    if let totalSizeText {
                        HStack(spacing: 3) {
                            if sizeSummary?.isIncomplete == true {
                                Image(systemName: "exclamationmark.circle")
                                    .font(AppIconMetrics.badge)
                                    .foregroundColor(AppPalette.warning)
                            }
                            Text(totalSizeText)
                                .font(AppTypography.captionMedium)
                                .monospacedDigit()
                                .foregroundColor(sizeSummary?.isIncomplete == true ? AppPalette.warning : .secondary)
                                .lineLimit(1)
                        }
                        .fixedSize()
                    }
                }

                if let breakdown {
                    breakdownView(migrated: breakdown.migrated, local: breakdown.local)
                        .font(AppTypography.caption)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                .fill(isSelected
                      ? Color.accentColor.opacity(0.12)
                      : (isHovered ? Color.primary.opacity(0.04) : .clear))
        )
        .contentShape(Rectangle())
        .help(sizeDescription.isEmpty ? app.displayName : sizeDescription)
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    func breakdownView(migrated: String, local: String) -> some View {
        let inlineText = Text(verbatim: migrated + " · " + local)
        if #available(macOS 13.0, *) {
            ViewThatFits(in: .horizontal) {
                inlineText.fixedSize()
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: migrated)
                    Text(verbatim: local)
                }
                .lineLimit(1)
            }
        } else {
            inlineText.lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
