import AppKit
import SwiftUI

@MainActor
struct MigrationTaskDetail: View {
    @State private var showsAppRecovery = false
    @State private var showsDataRecovery = false
    @State private var hasPendingDataRecovery = false
    @ObservedObject var job: MigrationJob
    @ObservedObject private var center: MigrationTaskCenter

    init(job: MigrationJob, center: MigrationTaskCenter? = nil) {
        self.job = job
        self.center = center ?? .shared
    }

    var body: some View {
        Group {
            if job.status.isFinished {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: job.displayTitle).font(AppDialogTypography.title)
                    Label(job.stateTitle, systemImage: resultIcon)
                        .foregroundStyle(job.status == .attention ? AppPalette.warning : Color.primary)
                    if job.observedKey == nil { MigrationOverallProgress(fraction: job.fraction) }
                    ScrollView {
                        Text(verbatim: job.message)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text("处理时间：%@".localizedFormat(formatMigrationTaskDuration(job.elapsed)))
                        .font(AppDialogTypography.body)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("任务列表".localized) { center.detailID = nil; center.showsList = true }
                        if job.status == .attention, job.observedKey != nil, let action = job.recoveryAction {
                            Button("回退更新".localized) { action() }
                        } else if job.status == .attention, let block = job.blockedAppStart, let retry = job.recoveryAction {
                            BlockedAppMigrationButton(block: block, canRetry: { center.canRetry(job.retryToken) }, retry: retry)
                                .id(ObjectIdentifier(job))
                        } else if job.status == .attention, job.observedKey == nil, showsRecoveryButton {
                            Button("处理异常".localized) {
                                if job.category == .apps { showsAppRecovery = true }
                                else if job.recoveryAction == nil { showsDataRecovery = true }
                                else { center.recoveryJobID = job.id }
                            }
                        }
                        Spacer()
                        Button("关闭".localized) { center.detailID = nil }
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(AppMetrics.dialogPadding)
                .frame(width: 460, height: 450)
                .appDialogTypography()
                .background(AppSurfaceColors.content, in: RoundedRectangle(cornerRadius: AppMetrics.dialogCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppMetrics.dialogCornerRadius, style: .continuous)
                        .strokeBorder(AppPalette.hairline, lineWidth: 1)
                )
            } else if job.observedKey != nil {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: job.displayTitle).font(AppDialogTypography.title)
                    Text(verbatim: job.stateTitle).foregroundStyle(.secondary)
                    Text(verbatim: job.message).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    if let action = job.recoveryAction { Button("回退更新".localized) { action() } }
                    Spacer()
                    HStack {
                        Button("任务列表".localized) { center.detailID = nil; center.showsList = true }
                        Spacer()
                        Button("关闭".localized) { center.detailID = nil }
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(AppMetrics.dialogPadding)
                .frame(width: 460, height: 300)
                .appDialogTypography()
                .background(AppSurfaceColors.content, in: RoundedRectangle(cornerRadius: AppMetrics.dialogCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppMetrics.dialogCornerRadius, style: .continuous)
                        .strokeBorder(AppPalette.hairline, lineWidth: 1)
                )
            } else {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    DataDirProgressContent(title: job.displayTitle, snapshot: job.progress.snapshot(),
                        overallProgress: job.fraction, actions: AnyView(actions))
                }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: AppMetrics.dialogCornerRadius, style: .continuous))
        .sheet(isPresented: $showsAppRecovery) {
            AppMigrationTaskRecoveryView(job: job)
        }
        .sheet(isPresented: $showsDataRecovery) {
            DataMigrationTaskRecoveryView(job: job)
        }
        .task(id: "\(job.id.uuidString)-\(job.status.rawValue)-\(job.recoveryAction != nil)") {
            await refreshPendingDataRecovery()
        }
    }

    private var showsRecoveryButton: Bool {
        if job.category == .apps { return true }
        if job.recoveryAction != nil { return true }
        return hasPendingDataRecovery
    }

    /// 自动回滚干净、账本里没有残留待处理记录的失败任务不展示「处理异常」，
    /// 避免用户点进去只看到“没有可确认属于此任务的待处理记录”。
    private func refreshPendingDataRecovery() async {
        guard job.status == .attention,
              job.observedKey == nil,
              job.category != .apps,
              job.recoveryAction == nil else {
            hasPendingDataRecovery = false
            return
        }
        let scope = DataTaskRecoveryScope(jobID: job.id, resources: job.resources,
                                          startedAt: job.startedAt, elapsed: job.elapsed)
        let hasRecords = await Task.detached(priority: .utility) {
            do {
                let inventory = try ContainerMountStore.shared.recordsForInspection()
                if inventory.validationError != nil { return true }
                let ids = scope.operationIDs(transfers: inventory.transfers, materials: inventory.preservedMaterials)
                let hasTransfer = inventory.transfers.contains { $0.retainedCopyRemovedAt == nil && ids.contains($0.id) }
                let hasMaterial = inventory.preservedMaterials.contains { ids.contains($0.id) }
                return hasTransfer || hasMaterial
            } catch {
                return true
            }
        }.value
        guard !Task.isCancelled else { return }
        hasPendingDataRecovery = hasRecords
    }

    private var resultIcon: String {
        switch job.status {
        case .attention: return "exclamationmark.circle.fill"
        case .incomplete: return "archivebox"
        case .cancelled: return job.guardianPaused ? "pause.circle" : "xmark.circle"
        default: return "checkmark.circle"
        }
    }

    private var actions: some View {
        let controlState = job.control.snapshot()
        return VStack(alignment: .leading, spacing: 10) {
            if controlState.pauseRequested || controlState.cancelled {
                Text(verbatim: job.stateTitle).font(AppTypography.meta).foregroundStyle(.secondary)
            } else if controlState.criticalSection {
                Text("当前处于切换关键阶段，暂不支持暂停；如需中止请点击「取消任务」。".localized)
                    .font(AppTypography.meta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("取消任务".localized) { center.cancel([job.id]) }
                    .disabled(controlState.cancelled)
                let paused = controlState.pauseRequested
                Button(paused ? "继续".localized : "暂停".localized) {
                    if paused { center.resume([job.id]) } else { center.pause([job.id]) }
                }
                .disabled(controlState.cancelled || controlState.criticalSection)
                .help(controlState.criticalSection ? "当前处于切换关键阶段，暂不支持暂停".localized : "")
                Spacer()
                Button("加入后台".localized) { center.detailID = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .font(AppTypography.secondary)
    }
}

@MainActor
private struct BlockedAppMigrationButton: View {
    let block: AppMigrationStartBlock
    let canRetry: () -> Bool
    let retry: () -> Void
    @State private var waiting = false
    @State private var running = true

    var body: some View {
        Button(waiting ? "等待应用退出".localized : (running ? "退出应用并继续".localized : "继续迁移".localized)) {
            guard canRetry() else { return }
            if block.runningApplications().isEmpty { retry(); return }
            waiting = true
        }
        .disabled(waiting)
        .onReceive(NSWorkspace.shared.publisher(for: \.runningApplications)) { _ in
            running = !block.runningApplications().isEmpty
        }
        .task(id: waiting) {
            guard waiting, canRetry() else { return }
            do {
                let didQuit = try await block.quitAndWait()
                if didQuit, canRetry() { retry() }
                else { waiting = false }
            } catch { waiting = false }
        }
    }
}
