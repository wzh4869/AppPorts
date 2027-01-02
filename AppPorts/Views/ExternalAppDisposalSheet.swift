import AppKit
import SwiftUI

/// Sheet session bound to a pre-flight `ExternalAppDisposalPlan` so background rescans
/// cannot redirect a confirmed disposal action.
struct ExternalAppDisposalSheetSession: Identifiable, Sendable {
    let id = UUID()
    let plan: ExternalAppDisposalPlan
    let perform: @MainActor (Set<String>, @escaping @MainActor (ExternalAppDisposalProgress) -> Void) async throws -> ExternalAppDisposalReport
    let onDismiss: @MainActor () -> Void
}

/// Large, breathable confirmation sheet for disposing an unlinked external app along with
/// user-reviewed local remnants, AppPorts managed links, and live in-sheet deletion progress.
struct ExternalAppDisposalSheet: View {
    private struct ExecutionRow: Identifiable, Equatable {
        let id: String
        let title: String
        let sizeText: String?
    }

    private enum Phase {
        case review
        case executing(rows: [ExecutionRow], progress: ExternalAppDisposalProgress)
        case completed(rows: [ExecutionRow], outcomes: [String: ExternalAppDisposalProgress.ItemOutcome], report: ExternalAppDisposalReport)
        case failed(message: String)
    }

    let plan: ExternalAppDisposalPlan
    let onCancel: () -> Void
    let perform: @MainActor (Set<String>, @escaping @MainActor (ExternalAppDisposalProgress) -> Void) async throws -> ExternalAppDisposalReport
    let onDismissAfterCompletion: () -> Void

    @State private var selectedIDs: Set<String>
    @State private var collapsedSections: Set<AppRemnantCandidate.Section> = [.systemReadOnly]
    @State private var phase: Phase = .review

    private let sheetWidth: CGFloat = 780
    private let sheetHeight: CGFloat = 640

    init(
        plan: ExternalAppDisposalPlan,
        onCancel: @escaping () -> Void,
        perform: @escaping @MainActor (Set<String>, @escaping @MainActor (ExternalAppDisposalProgress) -> Void) async throws -> ExternalAppDisposalReport,
        onDismissAfterCompletion: @escaping () -> Void
    ) {
        self.plan = plan
        self.onCancel = onCancel
        self.perform = perform
        self.onDismissAfterCompletion = onDismissAfterCompletion
        _selectedIDs = State(initialValue: plan.defaultSelectedIDs)
    }

    private var isExecuting: Bool {
        if case .executing = phase { return true }
        return false
    }

    private var isReview: Bool {
        if case .review = phase { return true }
        return false
    }

    private var presentSections: [AppRemnantCandidate.Section] {
        AppRemnantCandidate.Section.allCases.filter { section in
            if section == .managedExternal {
                return !items(in: section).isEmpty || !plan.mountedVolumes.isEmpty
            }
            return !items(in: section).isEmpty
        }
    }

    private var usesCompactLayout: Bool {
        if case .sameBundleInstalled = plan.survivingCopy { return true }
        return !plan.hasDisplayableRemnants
    }

    private var selectedCandidates: [AppRemnantCandidate] {
        plan.selectableCandidates.filter { selectedIDs.contains($0.id) }
    }

    private var selectedLocalBytes: Int64 {
        selectedCandidates.compactMap(\.sizeBytes).reduce(0, +)
    }

    private var totalBytes: Int64 {
        max(0, plan.app.sizeBytes) + plan.totalLocalPortalBytes + selectedLocalBytes
    }

    private var totalItemCount: Int {
        1 + plan.localPortalURLs.count + selectedCandidates.count
    }

    private var statusBadgeTint: Color {
        switch plan.kind {
        case .unlinkedExternal: return .orange
        case .linkedApp: return .accentColor
        case .localApp: return .secondary
        }
    }

    private var primaryBundleLabel: String {
        switch plan.kind {
        case .unlinkedExternal, .linkedApp:
            return String(format: "外部本体 %@".localized, plan.app.size ?? "未知大小".localized)
        case .localApp:
            return String(format: "应用本体 %@".localized, plan.app.size ?? "未知大小".localized)
        }
    }

    private var primaryTargetSectionTitle: String {
        switch plan.kind {
        case .unlinkedExternal:
            return "待移入废纸篓的外部副本".localized
        case .linkedApp:
            return "待移入废纸篓的应用本体".localized
        case .localApp:
            return "待移入废纸篓的本地应用".localized
        }
    }

    private var secondaryOnlyButtonTitle: String {
        switch plan.kind {
        case .unlinkedExternal: return "仅删除外部应用".localized
        case .linkedApp: return "仅删除应用和入口".localized
        case .localApp: return "仅删除应用本体".localized
        }
    }

    private var completionIssueTitle: String {
        switch plan.kind {
        case .unlinkedExternal: return "外部应用已移入废纸篓，但部分项目未能清理".localized
        case .linkedApp: return "应用已移入废纸篓，但部分入口或残留未能清理".localized
        case .localApp: return "应用已移入废纸篓，但部分残留未能清理".localized
        }
    }

    private var allSectionsCollapsed: Bool {
        !presentSections.isEmpty && presentSections.allSatisfy { collapsedSections.contains($0) }
    }

    private var sheetTargetHeight: CGFloat? {
        switch phase {
        case .review:
            return usesCompactLayout ? nil : sheetHeight
        case .executing, .completed:
            return 500
        case .failed:
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            switch phase {
            case .review:
                reviewContent
            case .executing(let rows, let progress):
                executionContent(rows: rows, progress: progress)
            case .completed(let rows, let outcomes, let report):
                completedContent(rows: rows, outcomes: outcomes, report: report)
            case .failed(let message):
                failedContent(message: message)
            }

            Divider()
            footer
        }
        .frame(width: sheetWidth, height: sheetTargetHeight)
        .appDialogTypography()
        .interactiveDismissDisabled(isExecuting)
    }

    // MARK: - Execution Trigger

    private func startDisposal(with chosenIDs: Set<String>) {
        let chosenCandidates = plan.selectableCandidates.filter { chosenIDs.contains($0.id) }
        var rows: [ExecutionRow] = [
            ExecutionRow(
                id: ExternalAppDisposalProgress.externalAppKey,
                title: plan.app.path.path,
                sizeText: plan.app.size
            )
        ]
        rows.append(contentsOf: plan.localPortalURLs.map { url in
            ExecutionRow(
                id: ExternalAppDisposalProgress.localPortalKey(for: url),
                title: String(format: "本地入口：%@".localized, (url.path as NSString).abbreviatingWithTildeInPath),
                sizeText: plan.formattedLocalPortalSize(for: url)
            )
        })
        rows.append(contentsOf: chosenCandidates.map { candidate in
            ExecutionRow(
                id: candidate.id,
                title: candidate.displayPath,
                sizeText: candidate.formattedSize
            )
        })

        var initialOutcomes: [String: ExternalAppDisposalProgress.ItemOutcome] = [:]
        for row in rows { initialOutcomes[row.id] = .pending }
        let initialProgress = ExternalAppDisposalProgress(
            stage: .verifying,
            completedUnits: 0,
            totalUnits: rows.count,
            itemOutcomes: initialOutcomes
        )

        withAnimation(.easeInOut(duration: 0.2)) {
            phase = .executing(rows: rows, progress: initialProgress)
        }

        Task { @MainActor in
            var latestOutcomes = initialOutcomes
            do {
                let report = try await perform(chosenIDs) { update in
                    latestOutcomes = update.itemOutcomes
                    withAnimation(.easeInOut(duration: 0.16)) {
                        phase = .executing(rows: rows, progress: update)
                    }
                }
                for row in rows where latestOutcomes[row.id] == nil || latestOutcomes[row.id] == .pending || latestOutcomes[row.id] == .inProgress {
                    if row.id == ExternalAppDisposalProgress.externalAppKey {
                        latestOutcomes[row.id] = report.trashedExternalApp ? .succeeded : .failed("操作失败".localized)
                    } else if let portalFailure = report.failedLocalPortals.first(where: { ExternalAppDisposalProgress.localPortalKey(for: $0.path) == row.id }) {
                        latestOutcomes[row.id] = .failed(portalFailure.reason)
                    } else if let failure = report.failedRemnants.first(where: { $0.path.standardizedFileURL.path == row.id }) {
                        latestOutcomes[row.id] = .failed(failure.reason)
                    } else {
                        latestOutcomes[row.id] = .succeeded
                    }
                }
                withAnimation(.easeInOut(duration: 0.2)) {
                    phase = .completed(rows: rows, outcomes: latestOutcomes, report: report)
                }
            } catch {
                withAnimation(.easeInOut(duration: 0.2)) {
                    phase = .failed(message: error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Header

    private var headerTitle: String {
        switch phase {
        case .review:
            switch plan.kind {
            case .unlinkedExternal: return "删除外部应用".localized
            case .linkedApp: return "删除应用及入口".localized
            case .localApp: return "删除应用".localized
            }
        case .executing:
            switch plan.kind {
            case .unlinkedExternal: return "正在删除外部应用…".localized
            case .linkedApp: return "正在删除应用及入口…".localized
            case .localApp: return "正在删除应用…".localized
            }
        case .completed(_, _, let report):
            return (report.failedLocalPortals.isEmpty && report.failedRemnants.isEmpty && report.ledgerWarning == nil)
                ? "已移入废纸篓".localized
                : "部分残留未清理".localized
        case .failed: return "操作失败".localized
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            AppIconView(url: plan.app.displayURL, size: 48)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(headerTitle)
                        .font(.system(size: 16, weight: .semibold))
                    if isReview {
                        Text(AppStatus.localized(plan.app.status))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(statusBadgeTint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(statusBadgeTint.opacity(0.14))
                            .clipShape(Capsule())
                        Text(primaryBundleLabel)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Text(verbatim: plan.app.path.path)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(plan.app.path.path)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if isReview {
                Text(String(format: "预计移入废纸篓：%@".localized, formattedTotalSize))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.red)
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .fixedSize()
            } else if case .executing(_, let progress) = phase {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(String(format: "%lld / %lld".localized, Int64(progress.completedUnits), Int64(progress.totalUnits)))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .fixedSize()
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }

    private var formattedTotalSize: String {
        if totalBytes > 0 {
            return LocalizedByteCountFormatter.string(fromByteCount: totalBytes)
        }
        return plan.app.size ?? "未知大小".localized
    }

    // MARK: - Review State

    @ViewBuilder
    private var reviewContent: some View {
        if usesCompactLayout {
            VStack(alignment: .leading, spacing: 16) {
                if let vendor = plan.officialUninstallerVendor {
                    officialUninstallerBanner(vendor: vendor)
                }
                compactBody
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
        } else {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    if let vendor = plan.officialUninstallerVendor {
                        officialUninstallerBanner(vendor: vendor)
                    }
                    if case .familySiblingInstalled(let baseName, let survivingURL) = plan.survivingCopy {
                        familySiblingBanner(baseName: baseName, url: survivingURL)
                    }
                    if !plan.localPortalURLs.isEmpty {
                        linkedPortalsCard
                    }
                    summaryBar
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(presentSections, id: \.self) { section in
                            sectionCard(section)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var linkedPortalsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("将一并移入废纸篓的本地入口".localized)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
            ForEach(plan.localPortalURLs, id: \.path) { portalURL in
                HStack(spacing: 12) {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(verbatim: (portalURL.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(portalURL.path)
                    Spacer(minLength: 8)
                    if let sizeText = plan.formattedLocalPortalSize(for: portalURL) {
                        Text(sizeText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(minWidth: 68, alignment: .trailing)
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([portalURL])
                    } label: {
                        Label("访达".localized, systemImage: "folder")
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.accentColor.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.02))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Execution / Completed / Failed States

    private func stageDescription(_ stage: ExternalAppDisposalProgress.Stage) -> (title: String, detail: String?) {
        switch stage {
        case .verifying:
            return ("正在复核应用状态与文件占用…".localized, nil)
        case .trashingExternalApp:
            return ("正在解除更新保护并将外部应用移入废纸篓…".localized, plan.app.path.lastPathComponent)
        case .trashingLocalApp:
            return ("正在将应用移入废纸篓…".localized, plan.app.path.lastPathComponent)
        case .trashingLocalPortal(let path, let index, let total):
            return (
                String(format: "正在移除本地应用入口（%lld / %lld）…".localized, Int64(index), Int64(total)),
                (path as NSString).abbreviatingWithTildeInPath
            )
        case .trashingRemnant(_, let displayName, let index, let total):
            return (String(format: "正在移入废纸篓（%lld / %lld）…".localized, Int64(index), Int64(total)), displayName)
        case .finalizing:
            return ("正在清理关联记录…".localized, nil)
        }
    }

    private func executionContent(rows: [ExecutionRow], progress: ExternalAppDisposalProgress) -> some View {
        let stageInfo = stageDescription(progress.stage)
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(stageInfo.title)
                        .font(.system(size: 13, weight: .semibold))
                }
                ProgressView(value: Double(progress.completedUnits), total: Double(max(1, progress.totalUnits)))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                if let detail = stageInfo.detail {
                    Text(verbatim: detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(rows) { row in
                        executionRowView(row, outcome: progress.itemOutcomes[row.id] ?? .pending)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func completedContent(
        rows: [ExecutionRow],
        outcomes: [String: ExternalAppDisposalProgress.ItemOutcome],
        report: ExternalAppDisposalReport
    ) -> some View {
        let hasIssues = !report.failedLocalPortals.isEmpty || !report.failedRemnants.isEmpty || report.ledgerWarning != nil
        let trashedCount = (report.trashedExternalApp ? 1 : 0) + report.trashedLocalPortalPaths.count + report.trashedRemnantPaths.count

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: hasIssues ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(hasIssues ? Color.orange : Color.green)
                VStack(alignment: .leading, spacing: 4) {
                    Text(hasIssues
                         ? completionIssueTitle
                         : String(format: "已将 %lld 项移入废纸篓（约 %@）".localized, Int64(trashedCount), formattedTotalSize))
                        .font(.system(size: 13.5, weight: .semibold))
                    if let warning = report.ledgerWarning {
                        Text(warning)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else if !hasIssues {
                        Text("可随时前往废纸篓「放回原处」恢复文件。".localized)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((hasIssues ? Color.orange : Color.green).opacity(0.10))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder((hasIssues ? Color.orange : Color.green).opacity(0.30), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 28)
            .padding(.top, 20)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(rows) { row in
                        executionRowView(row, outcome: outcomes[row.id] ?? .succeeded)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func failedContent(message: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 6) {
                Text("未能完成删除操作".localized)
                    .font(.system(size: 14, weight: .semibold))
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.09))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.red.opacity(0.30), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
    }

    private func executionRowView(_ row: ExecutionRow, outcome: ExternalAppDisposalProgress.ItemOutcome) -> some View {
        let errorReason: String?
        if case .failed(let reason) = outcome { errorReason = reason }
        else { errorReason = nil }

        return HStack(spacing: 12) {
            Group {
                switch outcome {
                case .pending:
                    Image(systemName: "circle")
                        .foregroundStyle(.tertiary)
                case .inProgress:
                    ProgressView()
                        .controlSize(.small)
                case .succeeded:
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .failed:
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }
            .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: row.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.title)
                if let errorReason {
                    Text(errorReason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if let sizeText = row.sizeText {
                Text(sizeText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(outcome == .inProgress ? 0.06 : 0.03))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(errorReason != nil ? Color.red.opacity(0.32) : Color.primary.opacity(0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Compact & Warning States

    @ViewBuilder
    private var compactBody: some View {
        if case .sameBundleInstalled(let survivingURL) = plan.survivingCopy {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("检测到本机仍安装有同款应用，已禁用本机数据清理".localized)
                            .font(.system(size: 14, weight: .semibold))
                        Text(String(format: "当前本机存在 %@。为避免误删正在使用的配置和个人数据，本次仅将当前选中的应用移入废纸篓。".localized, survivingURL.path))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([survivingURL])
                        } label: {
                            Label("在访达中查看本机应用".localized, systemImage: "folder")
                        }
                        .controlSize(.small)
                        .padding(.top, 4)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.09))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: plan.isMultiAppFolderSkipped ? "info.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(plan.isMultiAppFolderSkipped ? Color.accentColor : Color.green)
                VStack(alignment: .leading, spacing: 6) {
                    Text(plan.isMultiAppFolderSkipped
                         ? "多应用合集文件夹仅删除外部文件".localized
                         : "未发现本机残留数据".localized)
                        .font(.system(size: 14, weight: .semibold))
                    Text(compactNoRemnantsMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((plan.isMultiAppFolderSkipped ? Color.accentColor : Color.green).opacity(0.09))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder((plan.isMultiAppFolderSkipped ? Color.accentColor : Color.green).opacity(0.28), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }

        externalTargetSummaryRow
        if !plan.localPortalURLs.isEmpty {
            linkedPortalsCard
        }
    }

    private var compactNoRemnantsMessage: String {
        if plan.isMultiAppFolderSkipped {
            return "首版不对多软件合集目录自动扫描本机数据。确认后仅将该外部目录移入废纸篓。".localized
        }
        switch plan.kind {
        case .unlinkedExternal:
            return "该外部应用未在本机留下缓存、配置或自启动记录。确认后仅将外部应用本体移入废纸篓。".localized
        case .linkedApp:
            return "该应用未在本机留下缓存、配置或自启动记录。确认后将外部应用本体与本地入口一并移入废纸篓。".localized
        case .localApp:
            return "该应用未在本机留下缓存、配置或自启动记录。确认后仅将应用本体移入废纸篓。".localized
        }
    }

    private var externalTargetSummaryRow: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(primaryTargetSectionTitle)
                    .font(.system(size: 12, weight: .medium))
                Text(verbatim: plan.app.path.path)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(plan.app.size ?? "未知大小".localized)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.primary.opacity(0.035))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func officialUninstallerBanner(vendor: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "shield.lefthalf.filled")
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(String(format: "检测到该应用属于 %@，建议优先使用官方卸载程序移除底层服务。".localized, vendor))
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.30), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func familySiblingBanner(baseName: String, url: URL) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Color.accentColor)
                .padding(.top, 1)
            Text(String(format: "检测到同系列应用「%@」仍在安装中（%@），已自动跳过共用目录。".localized, baseName, url.lastPathComponent))
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Collapsible Sections

    private var summaryBar: some View {
        let totalDiscovered = plan.candidates.count + plan.mountedVolumes.count
        return HStack(spacing: 12) {
            Text(String(format: "共发现 %lld 项关联残留，已勾选 %lld 项".localized, Int64(totalDiscovered), Int64(selectedCandidates.count)))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button(allSectionsCollapsed ? "全部展开".localized : "全部折叠".localized) {
                if allSectionsCollapsed {
                    collapsedSections.removeAll()
                } else {
                    collapsedSections = Set(presentSections)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func items(in section: AppRemnantCandidate.Section) -> [AppRemnantCandidate] {
        plan.candidates.filter { $0.section == section }
    }

    private func sectionTitle(_ section: AppRemnantCandidate.Section) -> String {
        switch section {
        case .safeAuto: return "缓存与自有数据（默认勾选）".localized
        case .personalHoldback: return "个人数据与工具目录（默认保留，按需勾选）".localized
        case .managedExternal: return "AppPorts 受管外置数据".localized
        case .systemReadOnly: return "系统公共目录残留（仅供核对，不自动删除）".localized
        }
    }

    private func sectionSummary(_ section: AppRemnantCandidate.Section) -> String {
        let sectionItems = items(in: section)
        let totalSectionBytes = sectionItems.compactMap(\.sizeBytes).reduce(0, +)
        switch section {
        case .safeAuto, .personalHoldback:
            let selectable = sectionItems.filter { $0.selectionPolicy.isSelectable }
            let checked = selectable.filter { selectedIDs.contains($0.id) }
            let checkedBytes = checked.compactMap(\.sizeBytes).reduce(0, +)
            return String(
                format: "已选 %lld / %lld 项 · %@ / %@".localized,
                Int64(checked.count),
                Int64(selectable.count),
                LocalizedByteCountFormatter.string(fromByteCount: checkedBytes),
                LocalizedByteCountFormatter.string(fromByteCount: totalSectionBytes)
            )
        case .managedExternal:
            let linkCount = sectionItems.filter { $0.itemKind == .managedLink }.count
            return String(
                format: "%lld 条软链 · %lld 个挂载卷".localized,
                Int64(linkCount),
                Int64(plan.mountedVolumes.count)
            )
        case .systemReadOnly:
            return String(
                format: "%lld 项只读 · %@".localized,
                Int64(sectionItems.count),
                LocalizedByteCountFormatter.string(fromByteCount: totalSectionBytes)
            )
        }
    }

    private func sectionCard(_ section: AppRemnantCandidate.Section) -> some View {
        let sectionItems = items(in: section)
        let isCollapsed = collapsedSections.contains(section)
        let selectable = sectionItems.filter { $0.selectionPolicy.isSelectable }
        let isToggleable = (section == .safeAuto || section == .personalHoldback) && !selectable.isEmpty
        let allChecked = isToggleable && selectable.allSatisfy { selectedIDs.contains($0.id) }

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if isCollapsed {
                            collapsedSections.remove(section)
                        } else {
                            collapsedSections.insert(section)
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                            .frame(width: 12)
                        Text(sectionTitle(section))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(sectionSummary(section))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                            .lineLimit(1)
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isToggleable {
                    Button(allChecked ? "取消全选".localized : "全选".localized) {
                        if allChecked {
                            for item in selectable { selectedIDs.remove(item.id) }
                        } else {
                            for item in selectable { selectedIDs.insert(item.id) }
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                }

                Text(isCollapsed ? "展开".localized : "收起".localized)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if !isCollapsed {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(sectionItems) { item in
                        candidateRow(item)
                    }
                    if section == .managedExternal && !plan.mountedVolumes.isEmpty {
                        mountedVolumesBanner
                    }
                }
                .padding(16)
            }
        }
        .background(Color.primary.opacity(0.02))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func candidateRow(_ item: AppRemnantCandidate) -> some View {
        let isSelectable = item.selectionPolicy.isSelectable
        let isSelected = isSelectable && selectedIDs.contains(item.id)

        return HStack(spacing: 14) {
            if isSelectable {
                Toggle(
                    isOn: Binding(
                        get: { isSelected },
                        set: { checked in
                            if checked { selectedIDs.insert(item.id) }
                            else { selectedIDs.remove(item.id) }
                        }
                    )
                ) {
                    EmptyView()
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: item.displayPath)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.displayPath)
                if let note = item.detailNote {
                    Text(note)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Text(item.formattedSize ?? "未知大小".localized)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(minWidth: 68, alignment: .trailing)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Label("访达".localized, systemImage: "folder")
            }
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.red.opacity(0.07) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Color.red.opacity(0.32) : Color.primary.opacity(0.07), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard isSelectable else { return }
            if isSelected { selectedIDs.remove(item.id) }
            else { selectedIDs.insert(item.id) }
        }
    }

    private var mountedVolumesBanner: some View {
        let names = plan.mountedVolumes.map(\.volumeName).joined(separator: "、")
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Color.accentColor)
                .padding(.top, 1)
            Text(String(format: "检测到 %lld 个已挂载外置数据卷（%@）。此弹窗仅执行可从废纸篓恢复的清理；删除应用后，请前往「总览 → 遗留数据卷」单独确认永久销毁。".localized, Int64(plan.mountedVolumes.count), names))
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 12) {
            switch phase {
            case .review:
                Text("所选项目均移入废纸篓，可随时放回原处".localized)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("取消".localized) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                if !usesCompactLayout && !selectedCandidates.isEmpty {
                    Button(secondaryOnlyButtonTitle) {
                        startDisposal(with: [])
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    startDisposal(with: selectedIDs)
                } label: {
                    if totalItemCount <= 1 {
                        Text("移入废纸篓".localized)
                    } else {
                        Text(String(format: "移入废纸篓（共 %lld 项，约 %@）".localized, Int64(totalItemCount), formattedTotalSize))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)

            case .executing:
                Text("正在处理，请勿关闭窗口或断开外置存储…".localized)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)

            case .completed:
                Spacer(minLength: 12)
                Button("完成".localized) {
                    onDismissAfterCompletion()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

            case .failed:
                Spacer(minLength: 12)
                Button("关闭".localized) {
                    onCancel()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 16)
    }
}
