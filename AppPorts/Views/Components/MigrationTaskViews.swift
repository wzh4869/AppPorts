import SwiftUI

struct MigrationOverallProgress: View {
    let fraction: Double

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text("总体进度（估算）".localized)
                Spacer()
                Text(fraction.formatted(.percent.precision(.fractionLength(0)).locale(LanguageManager.shared.formattingLocale)))
                    .monospacedDigit()
            }
            .font(.caption)
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .accessibilityLabel("总体进度".localized)
        }
        .help("总体进度包含准备、扫描、复制、磁盘写入、各轮校验、切换及收尾，按阶段估算；全部完成后才达到 100%。".localized)
    }
}

/// Each step belongs to the directory named above it, not the grouped task bar.
struct MigrationDirectorySteps: View {
    let snapshot: DataTransferProgress.Snapshot
    private var stages: [String] {
        ["准备".localized, "扫描".localized, "复制".localized,
         "校验".localized, "切换".localized, "收尾".localized]
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(stages.indices, id: \.self) { index in
                VStack(spacing: 5) {
                    Capsule()
                        .fill(index == snapshot.directoryStep ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(height: 3)
                    Text(stages[index])
                        .font(.system(size: 10, weight: index == snapshot.directoryStep ? .semibold : .regular))
                        .foregroundStyle(index == snapshot.directoryStep ? Color.accentColor : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(index == snapshot.directoryStep ? .isSelected : [])
            }
        }
    }
}

private struct MigrationTaskListHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

@MainActor
struct MigrationTaskList: View {
    @ObservedObject private var center: MigrationTaskCenter
    @ObservedObject private var operationState = AppOperationState.shared
    @State private var selection: Set<UUID> = []
    @State private var contentHeight: CGFloat = 90
    @State private var showsAllPendingItems = false
    @State private var pendingCleanupCount = 0
    @State private var hasAttentionCleanup = false
    private let isEmbedded: Bool

    init(center: MigrationTaskCenter? = nil, isEmbedded: Bool = false) {
        self.center = center ?? .shared
        self.isEmbedded = isEmbedded
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: isEmbedded ? 8 : 12) {
                if !isEmbedded {
                    Text("任务中心".localized)
                        .font(.system(size: 14, weight: .semibold))
                }
                Spacer()
                if isEmbedded {
                    Button {
                        showsAllPendingItems = true
                    } label: {
                        HStack(spacing: 5) {
                            if hasAttentionCleanup {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                            }
                            Text("查看全部待处理项".localized)
                            if pendingCleanupCount > 0 {
                                Text(pendingCleanupCount, format: .number)
                                    .font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background((hasAttentionCleanup ? Color.orange : Color.secondary).opacity(0.18), in: Capsule())
                            }
                        }
                    }
                    .buttonStyle(EmbeddedTaskToolbarCapsuleButtonStyle())
                    .help("查看全部待处理项".localized)

                    Button(selection.count == center.jobs.count ? "取消全选".localized : "全选".localized) {
                        selection = selection.count == center.jobs.count ? [] : Set(center.jobs.map(\.id))
                    }
                    .buttonStyle(EmbeddedTaskToolbarCapsuleButtonStyle())
                    .disabled(center.jobs.isEmpty)

                    Button("清空已完成".localized) { center.clearCompleted() }
                        .buttonStyle(EmbeddedTaskToolbarCapsuleButtonStyle())
                        .disabled(!center.jobs.contains { $0.status.isClearableFinished })
                        .help("只清空已完成的任务记录，不删除文件".localized)
                } else {
                    Button(selection.count == center.jobs.count ? "取消全选".localized : "全选".localized) {
                        selection = selection.count == center.jobs.count ? [] : Set(center.jobs.map(\.id))
                    }
                    .disabled(center.jobs.isEmpty)
                    Button("清空已完成".localized) { center.clearCompleted() }
                        .disabled(!center.jobs.contains { $0.status.isClearableFinished })
                        .help("只清空已完成的任务记录，不删除文件".localized)
                    Button("关闭".localized) { center.showsList = false }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: isEmbedded ? 48 : nil)
            .padding(.vertical, isEmbedded ? 0 : 10)
            if isEmbedded {
                taskPanelBody
                    .modifier(AppListPanelStyle())
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .padding(.top, 2)
            } else {
                Divider()
                taskPanelBody
            }
        }
        .onChange(of: center.jobs.map(\.id)) { ids in
            selection.formIntersection(Set(ids))
        }
        .task(id: "\(center.jobs.count)-\(operationState.recordsRevision)-\(showsAllPendingItems)") {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                await center.reconcileAttentionHistory()
            }
            guard isEmbedded else { return }
            await refreshPendingCleanupSummary()
        }
        .sheet(isPresented: $showsAllPendingItems) {
            DataMigrationTaskRecoveryView()
        }
        .controlSize(.small)
        .frame(width: isEmbedded ? nil : 420)
        .frame(maxWidth: isEmbedded ? .infinity : nil, maxHeight: isEmbedded ? .infinity : nil)
        .background(isEmbedded ? AppSurfaceColors.canvas : AppSurfaceColors.content)
    }

    private var taskPanelBody: some View {
        VStack(spacing: 0) {
            Group {
                if center.jobs.isEmpty {
                    Text("暂无迁移任务".localized)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 60, maxHeight: isEmbedded ? .infinity : 60)
                } else {
                    ScrollView {
                        LazyVStack(spacing: isEmbedded ? 0 : 6) {
                            ForEach(Array(center.jobs.reversed())) { job in
                                MigrationTaskRow(job: job, center: center, selected: Binding(
                                    get: { selection.contains(job.id) },
                                    set: { value in
                                        if value { selection.insert(job.id) } else { selection.remove(job.id) }
                                    }), isEmbedded: isEmbedded)
                                if isEmbedded { Divider() }
                            }
                        }
                        .padding(10)
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: MigrationTaskListHeightKey.self, value: geometry.size.height)
                        })
                    }
                    .frame(maxHeight: isEmbedded ? .infinity : min(contentHeight, 300))
                    .onPreferenceChange(MigrationTaskListHeightKey.self) { contentHeight = $0 }
                }
            }
            .background(AppSurfaceColors.content)
            Divider()
            HStack(spacing: 8) {
                let selectedControllable = center.jobs.filter {
                    selection.contains($0.id) && $0.supportsExecutionControls && !$0.status.isFinished
                }
                let canPauseOrResume = selectedControllable.contains { !$0.control.snapshot().criticalSection }
                HStack(spacing: 8) {
                    Button("暂停".localized) { center.pause(selection) }
                        .disabled(!canPauseOrResume)
                    Button("继续".localized) { center.resume(selection) }
                        .disabled(!canPauseOrResume)
                    Button("取消任务".localized) { center.cancel(selection) }
                        .disabled(selectedControllable.isEmpty)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
        }
    }

    private func refreshPendingCleanupSummary() async {
        let summary = await Task.detached(priority: .utility) { () -> (Int, Bool) in
            guard let inspection = try? ContainerMountStore.shared.recordsForInspection(),
                  inspection.validationError == nil else { return (0, false) }
            let unremoved = inspection.transfers.filter { $0.retainedCopyRemovedAt == nil }
            let attention = unremoved.filter(\.needsAttention).count
                + inspection.cleanups.count
                + inspection.preservedMaterials.count
                + inspection.remountInterventions.count
            let kept = unremoved.filter { $0.cleanupDisposition == .keep }.count
            return (attention + kept, attention > 0)
        }.value
        guard !Task.isCancelled else { return }
        pendingCleanupCount = summary.0
        hasAttentionCleanup = summary.1
    }
}

@MainActor
private struct MigrationTaskRow: View {
    @Environment(\.locale) private var locale
    @ObservedObject var job: MigrationJob
    @ObservedObject var center: MigrationTaskCenter
    @State private var isDetailHovered = false
    @Binding var selected: Bool
    var isEmbedded = false

    private var appIconURL: URL? {
        guard job.category == .apps || job.category == .appData else { return nil }
        return job.resources.paths.sorted().map { URL(fileURLWithPath: $0) }
            .first { $0.pathExtension.lowercased() == "app" }
    }

    private var fallbackIcon: String {
        switch job.category {
        case .apps: return "cube"
        case .appData: return "cylinder"
        case .tools: return "wrench.and.screwdriver"
        case .directories: return "folder.badge.gearshape"
        }
    }

    var body: some View {
        if job.status.isFinished {
            rowContent
        } else {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                rowContent
            }
        }
    }

    @ViewBuilder
    private var rowContent: some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                selected.toggle()
            } label: {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择任务".localized)
            .accessibilityValue(selected ? "已选择".localized : "未选择".localized)

            Button {
                center.openJobDetail(job)
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            if let appIconURL {
                                AppIconView(url: appIconURL, size: 20)
                            } else {
                                Image(systemName: fallbackIcon)
                                    .font(.system(size: 16))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20, height: 20)
                                    .accessibilityHidden(true)
                            }
                            Text(verbatim: job.displayTitle)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(verbatim: job.stateTitle)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        if job.status.isFinished || job.observedKey != nil {
                            if !job.message.isEmpty {
                                Text(verbatim: job.message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        } else {
                            HStack(spacing: 8) {
                                ProgressView(value: job.fraction)
                                    .progressViewStyle(.linear)
                                    .accessibilityLabel("总体进度".localized)
                                Text(job.fraction.formatted(.percent.precision(.fractionLength(0)).locale(LanguageManager.shared.formattingLocale)))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 32, alignment: .trailing)
                            }
                        }
                        HStack {
                            let formattingLocale = LanguageManager.shared.formattingLocale
                            if let startedAt = job.startedAt {
                                Text("开始：%@".localizedFormat(startedAt.formatted(.dateTime.hour().minute().second().locale(formattingLocale))))
                                    .help(startedAt.formatted(Date.FormatStyle(date: .numeric, time: .standard).locale(formattingLocale)))
                            } else {
                                Text("尚未开始".localized)
                            }
                            Spacer(minLength: 4)
                            Text("处理时间：%@".localizedFormat(taskDuration(job.elapsed)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: job.status == .attention ? "exclamationmark.circle.fill" : "chevron.right")
                        .font(.system(size: 16))
                        .foregroundStyle(job.status == .attention ? Color.orange : Color.secondary)
                        .frame(width: 28, height: 28)
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isDetailHovered = $0 }
            .help(job.displayTitle + " — " + "查看任务详情".localized)
            .accessibilityLabel("查看任务详情".localized)

            if !job.status.isFinished && job.supportsExecutionControls {
                let controlState = job.control.snapshot()
                let paused = controlState.pauseRequested
                Button {
                    if paused { center.resume([job.id]) } else { center.pause([job.id]) }
                } label: {
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(controlState.cancelled || controlState.criticalSection)
                .help(controlState.criticalSection ? "当前处于切换关键阶段，暂不支持暂停".localized : "")
                .accessibilityLabel(paused ? "继续".localized : "暂停".localized)
            } else if job.status.isFinished {
                Button {
                    center.removeFinished([job.id])
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("移除任务记录，不删除文件".localized)
                .accessibilityLabel("移除任务记录".localized)
            }
        }
        .padding(10)
        .background(
            job.status == .attention
                ? Color.orange.opacity(isDetailHovered ? 0.17 : 0.12)
                : Color.primary.opacity(isDetailHovered ? (isEmbedded ? 0.04 : 0.07) : (isEmbedded ? 0 : 0.04)),
            in: RoundedRectangle(cornerRadius: isEmbedded ? 0 : 10)
        )
    }
}

@MainActor
struct MigrationTaskDetail: View {
    @State private var showsAppRecovery = false
    @State private var showsDataRecovery = false
    @State private var hasPendingRecovery = false
    @Environment(\.colorScheme) private var colorScheme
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
                        .foregroundStyle(job.status == .attention ? Color.orange : Color.primary)
                    ScrollView {
                        Text(verbatim: job.message)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text("处理时间：%@".localizedFormat(taskDuration(job.elapsed))).font(AppDialogTypography.body).foregroundStyle(.secondary)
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
                .padding(24)
                .frame(width: 460, height: 450)
                .appDialogTypography()
                .background(colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color.white,
                            in: RoundedRectangle(cornerRadius: 16))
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
                .padding(24)
                .frame(width: 460, height: 300)
                .appDialogTypography()
                .background(colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color.white,
                            in: RoundedRectangle(cornerRadius: 16))
            } else {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    DataDirProgressContent(
                        title: job.displayTitle,
                        snapshot: job.progress.snapshot(),
                        overallProgress: job.fraction,
                        actions: AnyView(actions),
                        isPreventingSystemSleep: center.isPreventingSystemSleep && job.status == .running && !job.control.snapshot().paused
                    )
                }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .sheet(isPresented: $showsAppRecovery) {
            AppMigrationTaskRecoveryView(job: job)
        }
        .sheet(isPresented: $showsDataRecovery) {
            DataMigrationTaskRecoveryView(job: job)
        }
        .task(id: "\(job.id.uuidString)-\(job.status.rawValue)-\(job.recoveryAction != nil)") {
            await refreshPendingRecovery()
        }
    }

    private var showsRecoveryButton: Bool {
        job.recoveryAction != nil || hasPendingRecovery
    }

    /// 账本里没有残留待处理记录的失败任务不展示「处理异常」，
    /// 避免用户点进去只看到“未找到待处理的迁移记录”。
    private func refreshPendingRecovery() async {
        guard job.status == .attention,
              job.observedKey == nil,
              job.recoveryAction == nil else {
            hasPendingRecovery = false
            return
        }
        let scope = MigrationTaskCenter.PendingLedgerScope(
            jobID: job.id,
            category: job.category,
            resources: job.resources,
            startedAt: job.startedAt,
            elapsed: job.elapsed
        )
        let hasRecords = await MigrationTaskCenter.livePendingLedgerCheck(scope)
        guard !Task.isCancelled else { return }
        hasPendingRecovery = hasRecords
        if !hasRecords,
           job.blockedAppStart == nil,
           job.recoveryAction == nil {
            await center.reconcileAttentionHistory()
        }
    }

    private var resultIcon: String {
        switch job.status {
        case .attention: return "exclamationmark.circle.fill"
        case .failed: return "info.circle"
        case .incomplete: return "archivebox"
        case .cancelled: return job.guardianPaused ? "pause.circle" : "xmark.circle"
        default: return "checkmark.circle"
        }
    }

    private var actions: some View {
        let controlState = job.control.snapshot()
        return VStack(alignment: .leading, spacing: 10) {
            if controlState.pauseRequested || controlState.cancelled {
                Text(verbatim: job.stateTitle).font(.caption).foregroundStyle(.secondary)
            } else if controlState.criticalSection {
                Text("当前处于切换关键阶段，暂不支持暂停；如需中止请点击「取消任务」。".localized)
                    .font(.caption)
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
        .font(.system(size: 12))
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

private struct EmbeddedTaskToolbarCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration)
    }

    private struct BodyView: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isEnabled ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.45))
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(
                    Capsule()
                        .fill(isHovered && isEnabled ? Color.primary.opacity(0.05) : AppSurfaceColors.content)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(isEnabled ? 0.08 : 0.05), lineWidth: 0.75)
                )
                .contentShape(Capsule())
                .opacity(isEnabled && configuration.isPressed ? 0.78 : 1)
                .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.97 : 1)
                .animation(reduceMotion ? nil : AppMotion.interaction, value: configuration.isPressed)
                .onHover { isHovered = $0 }
        }
    }
}

private func taskDuration(_ seconds: TimeInterval) -> String {
    let value = Int(max(0, seconds))
    if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
    return String(format: "%d:%02d", value / 60, value % 60)
}
