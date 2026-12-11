import AppKit
import Darwin
import SwiftUI

@MainActor
enum DiagnosticTokenLookupDialog {
    enum PathPresence: Sendable, Equatable {
        case exists
        case permissionDenied
        case missing
    }

    struct DisplaySelection: Sendable, Equatable {
        let primaryPath: String
        let revealPath: String?
        let additionalPaths: [String]
        let showsMissingPathWarning: Bool
    }

    /// 使用 lstat 检测路径存在性，避免将悬空软链或无权限父目录下的真实文件误判为“不存在”。
    nonisolated static func inspectPathPresence(at path: String) -> PathPresence {
        var st = stat()
        if Darwin.lstat(path, &st) == 0 {
            return .exists
        }
        if errno == EACCES || errno == EPERM {
            return .permissionDenied
        }
        return .missing
    }

    nonisolated static func nearestAccessibleAncestor(
        of path: String,
        inspectPresence: (String) -> PathPresence
    ) -> String? {
        var current = URL(fileURLWithPath: path).deletingLastPathComponent().path
        while !current.isEmpty, current != "/" {
            if inspectPresence(current) == .exists {
                return current
            }
            let next = URL(fileURLWithPath: current).deletingLastPathComponent().path
            if next == current { break }
            current = next
        }
        return nil
    }

    nonisolated static func resolveDisplaySelection(
        result: DiagnosticTokenLookupResult,
        maxAdditionalPaths: Int = 4,
        inspectPresence: (String) -> PathPresence = DiagnosticTokenLookupDialog.inspectPathPresence(at:)
    ) -> DisplaySelection {
        let paths = result.resolvedPaths
        guard !paths.isEmpty else {
            return DisplaySelection(
                primaryPath: result.restoredText,
                revealPath: nil,
                additionalPaths: [],
                showsMissingPathWarning: false
            )
        }
        let evaluated = paths.map { ($0, inspectPresence($0)) }
        if let existing = evaluated.first(where: { $0.1 == .exists })?.0 {
            let remaining = paths.filter { $0 != existing }
            return DisplaySelection(
                primaryPath: existing,
                revealPath: existing,
                additionalPaths: Array(remaining.prefix(max(0, maxAdditionalPaths))),
                showsMissingPathWarning: false
            )
        }
        if let denied = evaluated.first(where: { $0.1 == .permissionDenied })?.0 {
            let remaining = paths.filter { $0 != denied }
            let fallbackReveal = nearestAccessibleAncestor(of: denied, inspectPresence: inspectPresence)
            return DisplaySelection(
                primaryPath: denied,
                revealPath: fallbackReveal,
                additionalPaths: Array(remaining.prefix(max(0, maxAdditionalPaths))),
                showsMissingPathWarning: false
            )
        }
        let primary = paths[0]
        let remaining = paths.filter { $0 != primary }
        return DisplaySelection(
            primaryPath: primary,
            revealPath: nil,
            additionalPaths: Array(remaining.prefix(max(0, maxAdditionalPaths))),
            showsMissingPathWarning: true
        )
    }

    static func makeClearRecordsRequest(onConfirm: @escaping () -> Void) -> WarningSheetRequest {
        WarningSheetRequest(
            title: "确定要清除所有本机脱敏对照记录吗？".localized,
            icon: "trash.fill",
            tint: AppPalette.danger,
            intro: "本机脱敏对照记录清除后无法恢复：".localized,
            bullets: [
                WarningBullet("magnifyingglass", "清除后将无法通过本机查找历史诊断包中的脱敏代号".localized),
                WarningBullet("doc.text", "不会影响已导出的诊断包，也不会删除本地日志文件".localized)
            ],
            actions: [
                WarningAction("清除本机对照记录".localized, style: .destructive, isDefault: false, handler: onConfirm)
            ]
        )
    }

    static func present(mapStore: DiagnosticRedactionMapStore) {
        AppModalPanel.present(
            title: "查看日志隐藏的真实路径".localized,
            width: 540,
            minHeight: 220,
            closeResponse: .OK
        ) { stopModal in
            DiagnosticTokenLookupSheetView(mapStore: mapStore) {
                stopModal(.OK)
            }
        }
    }
}

/// 「查看日志隐藏的真实路径」弹窗主视图，复用与导出诊断包、WarningSheet 一致的图标标题 + 要点 + 文档链接排版。
@MainActor
struct DiagnosticTokenLookupSheetView: View {
    let mapStore: DiagnosticRedactionMapStore
    let onClose: () -> Void

    @State private var records: [DiagnosticRedactionMapRecord] = []
    @State private var selectedExportID: String? = nil
    @State private var query = ""
    @State private var clearRecordsRequest: WarningSheetRequest?
    @ObservedObject private var languageManager = LanguageManager.shared

    private let sheetWidth: CGFloat = 540

    init(
        mapStore: DiagnosticRedactionMapStore,
        initialQuery: String = "",
        onClose: @escaping () -> Void = {}
    ) {
        self.mapStore = mapStore
        self._query = State(initialValue: initialQuery)
        self._records = State(initialValue: mapStore.listRecords())
        self.onClose = onClose
    }

    private var lookupOutcome: (
        status: String,
        selection: DiagnosticTokenLookupDialog.DisplaySelection?,
        matchedTokens: [DiagnosticTokenLookupResult.MatchedToken],
        isErrorStatus: Bool
    ) {
        guard !records.isEmpty else {
            return (
                "尚未找到本机脱敏对照记录。请先导出一次默认脱敏诊断包。".localized,
                nil,
                [],
                false
            )
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (
                "请输入诊断包中的代号或整行脱敏路径。".localized,
                nil,
                [],
                false
            )
        }
        guard let result = mapStore.lookup(query: trimmed, preferredExportID: selectedExportID) else {
            return (
                "未在本机对照记录中找到匹配的代号。请确认该诊断包是在当前设备导出的。".localized,
                nil,
                [],
                true
            )
        }
        let selection = DiagnosticTokenLookupDialog.resolveDisplaySelection(result: result)
        return (
            String(format: "匹配记录：%@（%@）".localized, result.exportID, result.createdAt),
            selection,
            result.matchedTokens,
            false
        )
    }

    var body: some View {
        let docsURL = DocumentationLink.url(page: "principles/logging", anchor: "token-lookup")
        let outcome = lookupOutcome

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass.circle.fill")
                    .font(.system(size: AppIconMetrics.dialogHeader))
                    .foregroundColor(.accentColor)
                Text("查看日志隐藏的真实路径".localized)
                    .font(AppDialogTypography.title)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 14)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                Text("粘贴诊断包里的代号（如 <item_3f8a>）或整行脱敏路径，对照本机记录还原真实路径。".localized)
                    .font(AppDialogTypography.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    bulletRow(
                        icon: "lock.shield",
                        text: "对照表仅以私有权限保存在本机，绝不包含在导出的诊断包中".localized
                    )
                    bulletRow(
                        icon: "clock.arrow.circlepath",
                        text: "默认优先匹配最新导出批次，本机最多保留最近 10 份默认脱敏记录".localized
                    )
                }

                Link(destination: docsURL) {
                    HStack(spacing: 4) {
                        Text("详情请参阅文档".localized)
                        Image(systemName: "arrow.up.right.square")
                    }
                    .font(AppDialogTypography.body)
                }
                .help(docsURL.absoluteString)

                Divider()
                    .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 10) {
                        Text("导出批次".localized)
                            .font(AppDialogTypography.body)
                            .frame(width: 96, alignment: .leading)

                        Picker("导出批次".localized, selection: $selectedExportID) {
                            Text("全部本机记录（优先匹配最新）".localized).tag(String?.none)
                            ForEach(records, id: \.exportID) { record in
                                Text(verbatim: "\(record.exportID) (\(record.createdAt))")
                                    .tag(Optional(record.exportID))
                            }
                        }
                        .labelsHidden()
                        .disabled(records.isEmpty)
                    }

                    HStack(alignment: .center, spacing: 10) {
                        Text("脱敏代号或路径".localized)
                            .font(AppDialogTypography.body)
                            .frame(width: 96, alignment: .leading)

                        TextField("粘贴代号或整行脱敏路径…".localized, text: $query)
                            .textFieldStyle(.roundedBorder)
                            .disabled(records.isEmpty)
                    }
                }

                resultCard(outcome: outcome)
            }
            .padding(.vertical, 16)

            Divider()

            HStack(spacing: 12) {
                Button("清除本机对照记录".localized) {
                    clearRecordsRequest = DiagnosticTokenLookupDialog.makeClearRecordsRequest {
                        mapStore.clearAll()
                        query = ""
                        selectedExportID = nil
                        records = mapStore.listRecords()
                    }
                }
                .buttonStyle(.bordered)
                .disabled(records.isEmpty)

                Spacer(minLength: 0)

                Button("关闭".localized, action: onClose)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 14)
        }
        .padding(AppMetrics.dialogPadding)
        .appDialogTypography()
        .frame(width: sheetWidth)
        .environment(\.layoutDirection, languageManager.layoutDirection)
        .warningSheet($clearRecordsRequest)
    }

    private func bulletRow(icon: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .frame(width: 16)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(AppDialogTypography.body)
        .foregroundColor(.secondary)
    }

    @ViewBuilder
    private func resultCard(
        outcome: (
            status: String,
            selection: DiagnosticTokenLookupDialog.DisplaySelection?,
            matchedTokens: [DiagnosticTokenLookupResult.MatchedToken],
            isErrorStatus: Bool
        )
    ) -> some View {
        let selection = outcome.selection
        let primaryPath = selection?.primaryPath ?? ""
        let revealPath = selection?.revealPath
        let detailLines: [String] = {
            var lines: [String] = []
            if !outcome.matchedTokens.isEmpty {
                lines.append(contentsOf: outcome.matchedTokens.map { "\($0.token) -> \($0.originalValue)" })
            }
            if let extra = selection?.additionalPaths, !extra.isEmpty {
                lines.append(contentsOf: extra)
            }
            return lines
        }()

        VStack(alignment: .leading, spacing: 8) {
            Text("还原结果".localized)
                .font(AppTypography.badge)
                .foregroundColor(.secondary)

            Text(outcome.status)
                .font(AppTypography.meta)
                .foregroundColor(outcome.isErrorStatus ? AppPalette.warning : .secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !primaryPath.isEmpty {
                Text(verbatim: primaryPath)
                    .font(AppTypography.monoPath)
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !detailLines.isEmpty {
                Text(verbatim: detailLines.joined(separator: "\n"))
                    .font(AppTypography.monoCaption)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if selection?.showsMissingPathWarning == true {
                Text("该路径当前不存在，文件可能已被移动或删除。".localized)
                    .font(AppTypography.meta)
                    .foregroundColor(AppPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("在 Finder 中显示".localized) {
                    guard let revealPath else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: revealPath)])
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(revealPath == nil)

                Button("复制".localized) {
                    guard !primaryPath.isEmpty else { return }
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(primaryPath, forType: .string)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(primaryPath.isEmpty)
            }
            .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(AppPalette.hairline, lineWidth: 1)
        )
    }
}
