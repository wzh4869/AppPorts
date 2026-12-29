//
//  ExternalDirectoryNamingSettingsView.swift
//  AppPorts
//

import SwiftUI

/// 设置页里的「外置存储目录」区域：
/// - 支持自定义 3 类专属外置目录名（工具目录、应用数据快捷方式、其他应用数据）；
/// - 保存改名立即对后续新迁移生效并按需生成双语 `README.md`；
/// - 若外置盘上已有旧目录数据，支持先预检再通过任务中心逐项安全归并。
@MainActor
struct ExternalDirectoryNamingSettingsView: View {
    let externalDrivePath: String

    @ObservedObject private var operationState = AppOperationState.shared
    @State private var drafts: [ExternalDirectorySlot: String] = [:]
    @State private var savedNotice: String?
    @State private var consolidationPlan: ExternalDirectoryConsolidationService.ConsolidationPlan?
    @State private var isInspectingConsolidation = false
    @State private var isConsolidating = false
    @State private var showConsolidationConfirm = false
    @State private var consolidationNotice: String?
    @State private var consolidationInspectionTask: Task<Void, Never>?
    @State private var consolidationInspectionGeneration = 0

    private var plannedNames: [ExternalDirectorySlot: String] {
        var result: [ExternalDirectorySlot: String] = [:]
        for slot in ExternalDirectorySlot.allCases {
            result[slot] = drafts[slot] ?? ExternalDirectoryNaming.displayName(for: slot)
        }
        return result
    }

    private var invalidSlots: [ExternalDirectorySlot] {
        let names = plannedNames
        return ExternalDirectorySlot.allCases.filter { slot in
            guard let draft = drafts[slot] else { return false }
            return ExternalDirectoryNaming.validationMessage(
                for: draft,
                slot: slot,
                plannedNames: names
            ) != nil
        }
    }

    private var hasChanges: Bool {
        ExternalDirectorySlot.allCases.contains { slot in
            let draft = drafts[slot] ?? ""
            return draft != ExternalDirectoryNaming.displayName(for: slot)
        }
    }

    private var hasAnyCustomized: Bool {
        ExternalDirectorySlot.allCases.contains { ExternalDirectoryNaming.isCustomized($0) }
    }

    var body: some View {
        AppSettingsGroup(title: "外置存储目录".localized) {
            ForEach(ExternalDirectorySlot.allCases) { slot in
                row(for: slot)
                if slot != ExternalDirectorySlot.allCases.last {
                    Divider()
                }
            }

            Divider()

            HStack(alignment: .center, spacing: AppSettingsStyle.gap) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("新迁移立即使用以下名称并生成双语 README.md，已有数据原地兼容不受影响。".localized)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("AppPorts.noindex 与 ~/Library 下的原生英文目录保持原名，不影响「目录迁移」页。".localized)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: AppSettingsStyle.rowGap) {
                    if let savedNotice {
                        Text(savedNotice)
                            .font(AppSettingsStyle.secondaryFont)
                            .foregroundStyle(.secondary)
                    }
                    Button("保存".localized) { save() }
                        .disabled(!hasChanges || !invalidSlots.isEmpty)
                        .fixedSize()
                    Button("全部恢复默认".localized) { resetAll() }
                        .disabled(!hasAnyCustomized)
                        .fixedSize()
                }
            }
            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
            .padding(.vertical, AppSettingsStyle.rowVerticalPadding)

            if shouldShowConsolidationBlock {
                Divider()
                consolidationSection
                    .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                    .padding(.vertical, AppSettingsStyle.rowVerticalPadding)
            }
        }
        .onAppear {
            loadDrafts()
            refreshConsolidationPlan()
        }
        .onChange(of: externalDrivePath) { _ in
            consolidationNotice = nil
            refreshConsolidationPlan()
        }
        .onDisappear {
            consolidationInspectionTask?.cancel()
            consolidationInspectionTask = nil
        }
        .alert("确认整理旧外置目录".localized, isPresented: $showConsolidationConfirm) {
            Button("取消".localized, role: .cancel) {}
            Button("开始整理".localized) {
                startConsolidation()
            }
        } message: {
            Text(consolidationConfirmationMessage)
        }
    }

    private var shouldShowConsolidationBlock: Bool {
        (consolidationPlan?.hasWork == true) || isInspectingConsolidation || consolidationNotice != nil
    }

    @ViewBuilder
    private var consolidationSection: some View {
        VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
            HStack(alignment: .center, spacing: AppSettingsStyle.rowGap) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(consolidationStatusSummary)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if hasChanges {
                        Text("请先保存目录名称更改，再整理旧目录。".localized)
                            .font(AppSettingsStyle.secondaryFont)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("整理旧目录到新名称…".localized) {
                    showConsolidationConfirm = true
                }
                .fixedSize()
                .disabled(
                    operationState.isBusy
                        || isConsolidating
                        || isInspectingConsolidation
                        || hasChanges
                        || consolidationPlan?.hasWork != true
                )
            }

            if let consolidationNotice {
                Text(consolidationNotice)
                    .font(AppSettingsStyle.secondaryFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var consolidationStatusSummary: String {
        guard let plan = consolidationPlan else {
            return "正在检查外置盘上的旧目录…".localized
        }
        guard plan.hasWork else {
            return "外置盘上的专属目录已与当前配置一致。".localized
        }
        let linkCount = plan.allLinks.count
        let shortcutCount = plan.shortcutItemCount
        if linkCount > 0 || shortcutCount > 0 {
            return "检测到旧目录下有 %lld 个数据目录和 %lld 个快捷方式可整理到新名称。".localizedFormat(
                Int64(linkCount),
                Int64(shortcutCount)
            )
        }
        return "检测到 %lld 个可清理的空旧目录。".localizedFormat(Int64(plan.emptyLegacyDirectories.count))
    }

    private var consolidationConfirmationMessage: String {
        guard let plan = consolidationPlan else {
            return ""
        }
        var lines: [String] = []
        if !plan.readyLinks.isEmpty {
            lines.append("将安全迁移 %lld 个已链接目录并更新本地软链接。".localizedFormat(Int64(plan.readyLinks.count)))
        }
        if plan.shortcutItemCount > 0 {
            lines.append("将迁移 %lld 个应用数据快捷方式（无需关闭对应应用）。".localizedFormat(Int64(plan.shortcutItemCount)))
        }
        if !plan.runningLinks.isEmpty {
            let names = plan.runningLinks.map { $0.runningAppName ?? $0.displayName }.localizedListJoined
            lines.append(String(format: "以下关联应用正在运行，本次将自动跳过：%@".localized, names))
        }
        if !plan.emptyLegacyDirectories.isEmpty {
            lines.append("将清理 %lld 个已搬空的旧目录。".localizedFormat(Int64(plan.emptyLegacyDirectories.count)))
        }
        if plan.allLinks.contains(where: { $0.slot == .tools }) {
            lines.append("命令行工具目录归并前，请先停止相关构建或终端任务。".localized)
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func row(for slot: ExternalDirectorySlot) -> some View {
        let draft = drafts[slot] ?? ""
        let message = ExternalDirectoryNaming.validationMessage(
            for: draft,
            slot: slot,
            plannedNames: plannedNames
        )

        HStack(alignment: .center, spacing: AppSettingsStyle.gap) {
            VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
                Text(slot.localizedTitle)
                    .font(AppSettingsStyle.rowFont)

                Text(slot.localizedDescription)
                    .font(AppSettingsStyle.secondaryFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let message {
                    Text(message)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(AppSettingsStyle.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: AppSettingsStyle.rowGap) {
                if ExternalDirectoryNaming.isCustomized(slot) {
                    Button("恢复默认".localized) {
                        ExternalDirectoryNaming.reset(slot)
                        loadDrafts()
                        savedNotice = "已保存".localized
                        refreshConsolidationPlan()
                    }
                    .buttonStyle(.link)
                    .fixedSize()
                }

                TextField(slot.defaultName, text: binding(for: slot))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .help("不能包含斜杠或冒号，不能以点开头，首尾不能有空白，且不能与保留目录重名。".localized)
            }
            .fixedSize()
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, AppSettingsStyle.rowVerticalPadding)
        .frame(minHeight: AppSettingsStyle.minimumRowHeight)
    }

    private func binding(for slot: ExternalDirectorySlot) -> Binding<String> {
        Binding(
            get: { drafts[slot] ?? ExternalDirectoryNaming.displayName(for: slot) },
            set: { drafts[slot] = $0 }
        )
    }

    private func loadDrafts() {
        var values: [ExternalDirectorySlot: String] = [:]
        for slot in ExternalDirectorySlot.allCases {
            values[slot] = ExternalDirectoryNaming.displayName(for: slot)
        }
        drafts = values
        savedNotice = nil
    }

    private func save() {
        var updates: [ExternalDirectorySlot: String?] = [:]
        for slot in ExternalDirectorySlot.allCases {
            updates[slot] = drafts[slot]
        }
        guard ExternalDirectoryNaming.setDirectoryNames(updates) else {
            return
        }
        loadDrafts()
        savedNotice = "已保存".localized
        refreshConsolidationPlan()
    }

    private func resetAll() {
        ExternalDirectoryNaming.resetAll()
        loadDrafts()
        savedNotice = "已保存".localized
        refreshConsolidationPlan()
    }

    private func refreshConsolidationPlan() {
        consolidationInspectionTask?.cancel()
        consolidationInspectionTask = nil
        consolidationInspectionGeneration += 1
        let generation = consolidationInspectionGeneration

        let trimmedPath = externalDrivePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            consolidationPlan = nil
            isInspectingConsolidation = false
            return
        }

        let rootURL = URL(fileURLWithPath: trimmedPath)
        let token = ExternalDirectoryConsolidationService.InspectionToken.capture(
            generation: generation,
            externalRootPath: trimmedPath
        )
        consolidationPlan = nil
        isInspectingConsolidation = true
        consolidationInspectionTask = Task {
            let plan = await ExternalDirectoryConsolidationService().inspect(externalRoot: rootURL)
            await MainActor.run {
                guard !Task.isCancelled,
                      token.isCurrent(
                          generation: self.consolidationInspectionGeneration,
                          externalRootPath: self.externalDrivePath.trimmingCharacters(in: .whitespacesAndNewlines)
                      ) else {
                    return
                }
                self.consolidationPlan = plan
                self.isInspectingConsolidation = false
                self.consolidationInspectionTask = nil
            }
        }
    }

    private func startConsolidation() {
        guard !isInspectingConsolidation, let plan = consolidationPlan, plan.hasWork else { return }
        let urls = plan.readyLinks.flatMap { [$0.localPath, $0.currentExternalPath, $0.targetExternalPath] }
            + plan.legacyDirectories
            + plan.emptyLegacyDirectories
        let resources = MigrationResources(paths: urls, keys: ["all-file-operations"])
        let existingJobIDs = Set(MigrationTaskCenter.shared.jobs.map(\.id))
        consolidationNotice = nil

        let submittedJobID = MigrationTaskCenter.shared.submit(
            title: "整理外置目录".localized,
            category: .appData,
            resources: resources,
            operation: { progress in
                let report = await ExternalDirectoryConsolidationService().consolidate(
                    plan: plan,
                    progressHandler: { progress.update($0) }
                )
                await MainActor.run {
                    consolidationNotice = report.summaryMessage
                }
                if report.failedItems.isEmpty && report.skippedRunning.isEmpty {
                    return nil
                }
                throw NSError(
                    domain: "AppPorts.ExternalDirectoryConsolidation",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: report.summaryMessage]
                )
            },
            completion: {
                isConsolidating = false
                refreshConsolidationPlan()
            }
        )
        if !existingJobIDs.contains(submittedJobID) {
            isConsolidating = true
        }
    }
}
