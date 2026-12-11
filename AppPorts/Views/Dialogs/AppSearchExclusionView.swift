import SwiftUI

struct AppSearchExclusionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var isProcessing = false
    @State private var isLoading = true
    @State private var report: AppSearchExclusionReport?
    let load: @MainActor () async -> AppSearchExclusionReport
    let process: @MainActor () async -> AppSearchExclusionReport

    var body: some View {
        AppSearchExclusionPanel(report: report, isProcessing: isProcessing, isLoading: isLoading,
            close: { dismiss() }, process: {
                guard !isLoading, !isProcessing else { return }
                isProcessing = true
                Task { @MainActor in
                    report = await process()
                    isProcessing = false
                }
            })
            .interactiveDismissDisabled(isProcessing)
            .task {
                isLoading = true
                let current = await load()
                guard !Task.isCancelled else { return }
                report = current
                isLoading = false
            }
    }
}

/// Read-only presentation is shared by the live sheet and rendered previews.
struct AppSearchExclusionPanel: View {
    let report: AppSearchExclusionReport?
    let isProcessing: Bool
    var isLoading = false
    let close: () -> Void
    let process: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Divider()

            Text("普通独立应用会移入专用应用库，本地入口仍可使用。外盘文档和照片的搜索不受影响。".localized)
                .font(AppTypography.secondary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isLoading || isProcessing {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(isLoading ? "正在检查…".localized : "正在处理外盘应用…".localized)
                }
                .font(AppTypography.secondary)
            } else if let error = report?.operationError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(AppTypography.secondary)
                    .foregroundStyle(AppPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let report, report.entries.isEmpty {
                Label("没有可处理的外盘应用。".localized, systemImage: "tray")
                    .font(AppTypography.secondary)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 14) {
                ExclusionColumn(completed: true, entries: report?.completed ?? [],
                    hasResults: report != nil, isProcessing: isProcessing || isLoading,
                    allCompleted: false)
                ExclusionColumn(completed: false, entries: report?.incomplete ?? [],
                    hasResults: report != nil, isProcessing: isProcessing || isLoading,
                    allCompleted: report?.operationError == nil && !(report?.entries.isEmpty ?? true))
            }
            .frame(height: 340)

            Divider()
            footer
        }
        .padding(AppMetrics.dialogPadding)
        .frame(width: 820)
        .background(AppSurfaceColors.content)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass.circle.fill")
                .font(.system(size: AppIconMetrics.dialogHeader))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("避免搜索出现重复应用".localized)
                    .font(AppDialogTypography.title)
                Text("防止聚焦搜索（Spotlight）同时显示电脑和外置盘里的同一个应用。".localized)
                    .font(AppTypography.secondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let report {
                Text("共 %d 个应用".localizedFormat(report.entries.count))
                    .font(AppTypography.secondary)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(report == nil
                 ? "App Store、iOS 应用和套件目录暂不处理，以保留安装更新路径和文档搜索。".localized
                 : "存储位置已排除后，Spotlight 仍可能需要时间更新结果。".localized)
                .font(AppTypography.meta)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer()
                Button("关闭".localized, action: close)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isProcessing)
                Button("自动处理".localized, action: process)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isProcessing || isLoading || report?.entries.contains(where: { $0.outcome != .completed && $0.outcome != .unsupported }) != true)
            }
        }
    }
}

private struct ExclusionColumn: View {
    let completed: Bool
    let entries: [AppSearchExclusionReport.Entry]
    let hasResults: Bool
    let isProcessing: Bool
    let allCompleted: Bool

    private var tone: AppSemanticTone { completed ? .success : .warning }
    private var title: String { completed ? "已完成".localized : "未完成".localized }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: completed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: AppIconMetrics.sectionHeader))
                    .foregroundStyle(tone.foreground)
                    .accessibilityHidden(true)
                Text(title)
                    .font(AppTypography.cardTitle)
                AppTagBadge(
                    text: entries.count.formatted(.number.locale(LanguageManager.shared.formattingLocale)),
                    tone: tone
                )
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .accessibilityElement(children: .combine)
            Divider()
            if entries.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(entries) { entry in
                            ExclusionResultCard(entry: entry)
                        }
                    }
                    .padding(10)
                }
                .accessibilityLabel(title)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .fill(AppSurfaceColors.canvas)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(AppPalette.hairline, lineWidth: 1)
        )
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: hasResults && !completed && allCompleted ? "checkmark.seal" : "tray")
                .font(.system(size: AppIconMetrics.emptyState, weight: .light))
                .foregroundStyle(.secondary.opacity(0.65))
                .accessibilityHidden(true)
            Text(emptyTitle)
                .font(AppTypography.rowTitle)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(20)
    }

    private var emptyTitle: String {
        if isProcessing { return "正在整理结果…".localized }
        if !hasResults { return "等待处理".localized }
        if completed { return "暂无已完成应用".localized }
        return allCompleted ? "全部处理完成".localized : "暂无未完成应用".localized
    }
}

private struct ExclusionResultCard: View {
    let entry: AppSearchExclusionReport.Entry

    private var tint: Color {
        switch entry.outcome {
        case .completed: return AppPalette.success
        case .failed: return AppPalette.danger
        case .pending, .unsupported, .dockWarning: return AppPalette.warning
        }
    }

    private var status: String {
        switch entry.outcome {
        case .completed: return "已排除索引".localized
        case .pending: return "等待处理".localized
        case .unsupported: return "暂不支持".localized
        case .failed: return "处理失败".localized
        case .dockWarning: return "Dock 待同步".localized
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                AppIconView(url: entry.iconURL, size: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.displayName)
                        .font(AppTypography.rowTitle)
                        .fixedSize(horizontal: false, vertical: true)
                    Label(status, systemImage: entry.outcome.isCompleted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(AppTypography.meta)
                        .foregroundStyle(tint)
                }
                Spacer(minLength: 0)
            }
            if !entry.outcome.isCompleted {
                Text(entry.message)
                    .font(AppTypography.meta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppSurfaceColors.content)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(AppPalette.hairline, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}
