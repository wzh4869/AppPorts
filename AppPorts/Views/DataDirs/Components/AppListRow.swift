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
            "已迁移".localized + " " + sizeText(summary?.migratedBytes),
            "本地".localized + " " + sizeText(summary?.localBytes)
        )
    }

    static func accessibilitySizeDescription(for sizeSummary: AppDataRowSizeSummary?, hasMigratedData: Bool) -> String {
        guard let sizeSummary else { return "" }
        var text: String
        if hasMigratedData || sizeSummary.hasMigratedItems {
            let labels = breakdownLabels(for: sizeSummary)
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
        let sizeDescription = Self.accessibilitySizeDescription(for: sizeSummary, hasMigratedData: hasMigratedData)

        HStack(spacing: 8) {
            AppIconView(url: app.displayURL, size: 32)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(app.displayName)
                        .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    // 已重签名标记
                    if app.isResigned {
                        Image(systemName: "seal")
                            .font(.system(size: 9))
                            .foregroundColor(AppSemanticColors.highlight)
                            .help("此应用已被 Ad-hoc 重签名".localized)
                    }

                    Spacer(minLength: 4)

                    if let totalSizeText {
                        HStack(spacing: 3) {
                            if sizeSummary?.isIncomplete == true {
                                Image(systemName: "exclamationmark.circle")
                                    .font(.system(size: 10))
                                    .foregroundColor(.orange)
                            }
                            Text(totalSizeText)
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundColor(sizeSummary?.isIncomplete == true ? .orange : .secondary)
                                .lineLimit(1)
                        }
                        .fixedSize()
                    }
                }

                if let migratedBreakdown {
                    breakdownView(migrated: migratedBreakdown.migrated, local: migratedBreakdown.local)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(selectionFillColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .help(sizeDescription.isEmpty ? app.displayName : sizeDescription)
        .onHover { isHovered = $0 }
    }

    private var selectionFillColor: Color {
        if isSelected {
            Color.accentColor.opacity(0.12)
        } else if isHovered {
            Color.primary.opacity(0.04)
        } else {
            .clear
        }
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
