//
//  ProgressOverlay.swift
//  AppPorts
//
//  Created by shimoko.com on 2026/2/6.
//

import SwiftUI

/// 应用迁移进度弹窗（与 DataDirProgressOverlay 统一卡片表层、描边与字号层级）
struct ProgressOverlay: View {
    let title: String
    let current: Int
    let total: Int
    let appName: String
    let copiedBytes: Int64
    let totalBytes: Int64
    let currentFile: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(AppDialogTypography.title)
                Spacer(minLength: 8)
                if total > 1 {
                    Text(String(format: "应用 %lld / %lld".localized, Int64(current), Int64(total)))
                        .font(AppTypography.meta)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }

            Text(appName)
                .font(AppTypography.rowTitle)
                .foregroundColor(.primary)

            ProgressView(value: totalBytes > 0 ? min(Double(copiedBytes) / Double(totalBytes), 1) : nil)
                .progressViewStyle(.linear)
                .frame(width: 312)

            if let byteProgressText = Self.formatProgress(copiedBytes: copiedBytes, totalBytes: totalBytes) {
                Text(byteProgressText)
                    .font(AppTypography.meta)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }

            if !currentFile.isEmpty {
                Text(verbatim: currentFile)
                    .font(AppTypography.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 312, alignment: .leading)
            }
        }
        .padding(AppMetrics.dialogPadding)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.dialogCornerRadius, style: .continuous)
                .fill(AppSurfaceColors.content)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppMetrics.dialogCornerRadius, style: .continuous)
                .strokeBorder(AppPalette.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 20, x: 0, y: 8)
    }

    static func formatProgress(copiedBytes: Int64, totalBytes: Int64) -> String? {
        guard copiedBytes > 0 || totalBytes > 0 else { return nil }
        if totalBytes == 0 {
            return LocalizedByteCountFormatter.string(fromByteCount: copiedBytes)
        }
        return "\(LocalizedByteCountFormatter.string(fromByteCount: copiedBytes, allowedUnits: [.mb, .gb])) / \(LocalizedByteCountFormatter.string(fromByteCount: totalBytes, allowedUnits: [.mb, .gb]))"
    }
}
