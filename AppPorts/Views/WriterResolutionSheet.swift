import SwiftUI

/// 迁移前发现目录仍被进程占用时的处理界面。
///
/// 只负责「让目录安静下来」这一件事：列出占用者、由用户多选、结束它们，
/// 然后重新探测。没有重新探测通过就不能继续，因为 SIGTERM 之后进程可能
/// 只是延迟退出，也可能立刻有别的进程接手。
struct WriterResolutionSheet: View {
    let targetPath: String
    let processes: [WriterProcess]
    /// 用户确认后重新探测；返回仍然占用的进程，为空表示可以继续。
    let onRetry: ([WriterProcess]) async -> [WriterProcess]
    let onCancel: () -> Void

    @State private var selection: Set<Int32>
    @State private var busy = false
    @State private var remaining: [WriterProcess] = []
    @State private var errorMessage: String?

    init(targetPath: String, processes: [WriterProcess],
         onRetry: @escaping ([WriterProcess]) async -> [WriterProcess],
         onCancel: @escaping () -> Void) {
        self.targetPath = targetPath
        self.processes = processes
        self.onRetry = onRetry
        self.onCancel = onCancel
        // 默认全选：用户通常是「都关掉」的意图，逐个勾选反而更累。
        _selection = State(initialValue: Set(processes.map(\.pid)))
    }

    private var all: [WriterProcess] { remaining.isEmpty ? processes : remaining }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("以下进程正在使用这个目录".localized)
                .font(AppDialogTypography.title)
            Text(verbatim: targetPath)
                .font(AppDialogTypography.body)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
            Text("迁移要求目录在复制期间不被写入，否则迁移后的数据可能不完整。请结束这些进程后继续；结束前建议先保存它们的工作。".localized)
                .font(AppDialogTypography.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(all) { process in
                        row(process)
                        if process.id != all.last?.id { Divider() }
                    }
                }
            }
            .frame(maxHeight: 220)

            if !remaining.isEmpty {
                // 不带占位符：格式键要求 22 种语言全部补齐，这里的数量并非必要信息。
                Text("仍有进程在占用，可能刚刚重启或已被新进程接手。".localized)
                    .font(AppDialogTypography.body)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(AppDialogTypography.body)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Button("全选".localized) { selection = Set(all.map(\.pid)) }
                Button("全不选".localized) { selection.removeAll() }
                Spacer()
                Button("取消".localized) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(busy ? "正在结束…".localized : "结束所选并继续".localized) {
                    Task { await terminateSelected() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || selection.isEmpty)
            }
        }
        .padding(20)
        .appDialogTypography()
        .frame(width: 560)
        .interactiveDismissDisabled(busy)
    }

    private func row(_ process: WriterProcess) -> some View {
        Toggle(isOn: Binding(
            get: { selection.contains(process.pid) },
            set: { on in
                if on { selection.insert(process.pid) } else { selection.remove(process.pid) }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: process.displayName)
                    .font(AppDialogTypography.body)
                if let path = process.paths.first {
                    Text(verbatim: path)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 6)
    }

    private func terminateSelected() async {
        busy = true
        errorMessage = nil
        let targets = all.filter { selection.contains($0.pid) }
        let survivors = await DataOperationSafety.terminate(processes: targets)
        if !survivors.isEmpty {
            AppLogger.shared.logContext("结束进程后仍有存活", details: [
                ("path", targetPath), ("pids", survivors.map(String.init).joined(separator: ","))
            ], level: "WARN")
        }
        let still = await onRetry(targets)
        remaining = still
        // 保留下来的进程默认勾选，方便再试一次。
        selection = Set(still.map(\.pid))
        if still.isEmpty {
            busy = false
            return
        }
        busy = false
        errorMessage = "仍有进程占用目录，请确认它们已经退出后再试。".localized
    }
}

/// 一次占用拦截：弹窗结束后要么继续原操作，要么放弃。
struct WriterIntervention: Identifiable {
    let id = UUID()
    let path: URL
    let processes: [WriterProcess]
    let proceed: () -> Void
}
