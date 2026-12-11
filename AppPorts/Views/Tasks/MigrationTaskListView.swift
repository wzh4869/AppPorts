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
            .font(AppTypography.meta)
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
                        .font(AppTypography.sectionTitle)
                }
                Spacer()
                if isEmbedded {
                    AppLiquidGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            embeddedHeaderActions
                        }
                    }
                } else {
                    popoverHeaderActions
                }
            }
            .padding(.horizontal, isEmbedded ? AppMetrics.pageHorizontalInset : 10)
            .frame(height: isEmbedded ? AppMetrics.toolbarHeight : nil)
            .padding(.vertical, isEmbedded ? 0 : 10)
            if isEmbedded {
                taskPanelBody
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
            guard isEmbedded else { return }
            await refreshPendingCleanupSummary()
        }
        .sheet(isPresented: $showsAllPendingItems) {
            DataMigrationTaskRecoveryView()
        }
        .controlSize(isEmbedded ? .regular : .small)
        .frame(width: isEmbedded ? nil : 420)
        .frame(maxWidth: isEmbedded ? .infinity : nil, maxHeight: isEmbedded ? .infinity : nil)
        .background(isEmbedded ? AppSurfaceColors.canvas : AppSurfaceColors.content)
    }

    @ViewBuilder
    private var embeddedHeaderActions: some View {
        Button {
            showsAllPendingItems = true
        } label: {
            HStack(spacing: 5) {
                if hasAttentionCleanup {
                    Circle()
                        .fill(AppPalette.warning)
                        .frame(width: 6, height: 6)
                }
                Text("查看全部待处理项".localized)
                if pendingCleanupCount > 0 {
                    Text(pendingCleanupCount, format: .number)
                        .font(AppTypography.captionSemibold)
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background((hasAttentionCleanup ? AppPalette.warning : Color.secondary).opacity(0.16), in: Capsule())
                }
            }
        }
        .buttonStyle(AppToolbarCapsuleButtonStyle())
        .help("查看全部待处理项".localized)

        Button(selection.count == center.jobs.count ? "取消全选".localized : "全选".localized) {
            selection = selection.count == center.jobs.count ? [] : Set(center.jobs.map(\.id))
        }
        .buttonStyle(AppToolbarCapsuleButtonStyle())
        .disabled(center.jobs.isEmpty)

        Button("清空已完成".localized) { center.clearCompleted() }
            .buttonStyle(AppToolbarCapsuleButtonStyle())
            .disabled(!center.jobs.contains { $0.status == .completed })
            .help("只清空已完成的任务记录，不删除文件".localized)
    }

    @ViewBuilder
    private var popoverHeaderActions: some View {
        Button(selection.count == center.jobs.count ? "取消全选".localized : "全选".localized) {
            selection = selection.count == center.jobs.count ? [] : Set(center.jobs.map(\.id))
        }
        .disabled(center.jobs.isEmpty)
        Button("清空已完成".localized) { center.clearCompleted() }
            .disabled(!center.jobs.contains { $0.status == .completed })
            .help("只清空已完成的任务记录，不删除文件".localized)
        Button("关闭".localized) { center.showsList = false }
    }

    private var taskPanelBody: some View {
        let selectedControllable = center.jobs.filter {
            selection.contains($0.id) && $0.supportsExecutionControls && !$0.status.isFinished
        }
        let canPauseOrResume = selectedControllable.contains { !$0.control.snapshot().criticalSection }
        return VStack(spacing: 0) {
            Group {
                if center.jobs.isEmpty {
                    AppEmptyStateView(icon: "checkmark.circle", title: "暂无迁移任务".localized)
                        .frame(minHeight: 60, maxHeight: isEmbedded ? .infinity : 140)
                } else {
                    ScrollView {
                        LazyVStack(spacing: isEmbedded ? 4 : 6) {
                            ForEach(Array(center.jobs.reversed().enumerated()), id: \.element.id) { indexed in
                                let job = indexed.element
                                let isRowSelected = selection.contains(job.id)
                                MigrationTaskRow(job: job, center: center, selected: Binding(
                                    get: { isRowSelected },
                                    set: { value in
                                        withAnimation(AppMotion.rowSelection) {
                                            if value { selection.insert(job.id) } else { selection.remove(job.id) }
                                        }
                                    }), isEmbedded: isEmbedded)
                                if isEmbedded && indexed.offset < center.jobs.count - 1 && !isRowSelected {
                                    Divider().opacity(0.45).padding(.horizontal, 14)
                                }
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
            .background(isEmbedded ? Color.clear : AppSurfaceColors.content)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isEmbedded {
                    AppPaneActionBar(animationToken: selection.count) {
                        if !selection.isEmpty {
                            AppPaneSelectionChip(
                                text: "\(selection.count)",
                                onClear: { selection.removeAll() }
                            )
                        }
                    } trailing: {
                        Button("暂停".localized) { center.pause(selection) }
                            .buttonStyle(AppListPrimaryButtonStyle(isSecondary: true))
                            .disabled(!canPauseOrResume)
                        Button("继续".localized) { center.resume(selection) }
                            .buttonStyle(AppListPrimaryButtonStyle(isSecondary: true))
                            .disabled(!canPauseOrResume)
                        Button("取消任务".localized) { center.cancel(selection) }
                            .buttonStyle(AppListPrimaryButtonStyle(isSecondary: true))
                            .disabled(selectedControllable.isEmpty)
                    }
                }
            }
            if !isEmbedded {
                Divider()
                HStack(spacing: 8) {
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
    @ObservedObject var job: MigrationJob
    @ObservedObject var center: MigrationTaskCenter
    @Binding var selected: Bool
    var isEmbedded = false

    @State private var isHovered = false

    private var appIconURL: URL? {
        guard job.category == .apps || job.category == .appData else { return nil }
        return job.resources.paths.sorted().map { URL(fileURLWithPath: $0) }
            .first { $0.pathExtension.lowercased() == "app" }
    }

    private var fallbackIcon: String {
        switch job.category {
        case .apps: return "square.grid.2x2"
        case .appData: return "cylinder.split.1x2"
        case .tools: return "terminal"
        case .directories: return "folder"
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
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择任务".localized)
            .accessibilityValue(selected ? "已选择".localized : "未选择".localized)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    if let appIconURL {
                        AppIconView(url: appIconURL, size: 20)
                    } else {
                        Image(systemName: fallbackIcon)
                            .font(.system(size: AppIconMetrics.sectionHeader, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .accessibilityHidden(true)
                    }
                    Button {
                        center.showsList = false
                        center.detailID = job.id
                    } label: {
                        Text(verbatim: job.displayTitle)
                            .font(AppTypography.rowTitle)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                    .help(job.displayTitle + " — " + "查看任务详情".localized)
                    Spacer(minLength: 8)
                    Text(verbatim: job.stateTitle)
                        .font(AppTypography.metaMedium)
                        .foregroundStyle(job.status == .attention ? AppPalette.warning : Color.secondary)
                }
                if job.observedKey != nil {
                    Text(verbatim: job.message)
                        .font(AppTypography.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    HStack(spacing: 8) {
                        ProgressView(value: job.fraction)
                            .progressViewStyle(.linear)
                            .accessibilityLabel("总体进度".localized)
                        Text(job.fraction.formatted(.percent.precision(.fractionLength(0)).locale(LanguageManager.shared.formattingLocale)))
                            .font(AppTypography.meta)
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
                    Text("处理时间：%@".localizedFormat(formatMigrationTaskDuration(job.elapsed)))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .font(AppTypography.meta)
                .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                Button {
                    center.showsList = false
                    center.detailID = job.id
                } label: {
                    Image(systemName: job.status == .attention ? "exclamationmark.circle.fill" : "chevron.right")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(job.status == .attention ? AppPalette.warning : Color.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看任务详情".localized)

                if !job.status.isFinished && job.supportsExecutionControls {
                    let controlState = job.control.snapshot()
                    let paused = controlState.pauseRequested
                    Button {
                        if paused { center.resume([job.id]) } else { center.pause([job.id]) }
                    } label: {
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 12))
                            .frame(width: 24, height: 24)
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
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("移除任务记录，不删除文件".localized)
                    .accessibilityLabel("移除任务记录".localized)
                }
            }
        }
        .padding(10)
        .background {
            if job.status == .attention {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(AppPalette.warning.opacity(0.11))
            } else if isEmbedded {
                AppRowSelectionBackground(
                    isSelected: selected,
                    isHovered: isHovered,
                    cornerRadius: 11,
                    horizontalInset: 0,
                    verticalInset: 0
                )
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture {
            selected.toggle()
        }
        .onHover { isHovered = $0 }
    }
}

func formatMigrationTaskDuration(_ seconds: TimeInterval) -> String {
    let value = Int(max(0, seconds))
    if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
    return String(format: "%d:%02d", value / 60, value % 60)
}
