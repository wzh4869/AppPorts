import AppKit
import SwiftUI

/// 迁移前发现目录仍被进程占用时的处理界面。
///
/// 只负责「让目录安静下来」这一件事：列出占用者、由用户多选、结束它们，
/// 然后重新探测。没有重新探测通过就不能继续，因为 SIGTERM 之后进程可能
/// 只是延迟退出，也可能立刻有别的进程接手。
struct WriterResolutionSheet: View {
    let targetPath: String
    let processes: [WriterProcess]
    /// true 表示占用已清空、可以继续原操作；false 表示用户放弃。
    let onFinished: (Bool) -> Void

    @State private var selection: Set<Int32>
    @State private var busy = false
    @State private var remaining: [WriterProcess] = []
    @State private var errorMessage: String?
    /// 被杀掉后又被父应用拉起的进程，杀子进程解决不了，只能退出父应用。
    @State private var restarted = false

    init(targetPath: String, processes: [WriterProcess], onFinished: @escaping (Bool) -> Void) {
        self.targetPath = targetPath
        self.processes = processes
        self.onFinished = onFinished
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

            if all.isEmpty {
                Text("当前没有进程占用这个目录。".localized)
                    .font(AppDialogTypography.body)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(all) { process in
                            row(process)
                            if process.id != all.last?.id { Divider() }
                        }
                    }
                }
                .frame(maxHeight: 220)
            }

            if restarted, let parent = remaining.compactMap(\.parentName).first(where: { $0.isEmpty == false }) {
                Text(String(format: "进程被重新启动，请退出 %@ 后重试。".localized, parent))
                    .font(AppDialogTypography.body)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button(String(format: "退出 %@ 并继续".localized, parent)) {
                    Task { await quitParentAndRetry(named: parent) }
                }
                .disabled(busy)
            } else if !remaining.isEmpty {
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
                Button("取消".localized) { onFinished(false) }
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
                if let parent = process.parentName, process.isManagedByAnotherProcess {
                    Text(String(format: "由 %@ 启动".localized, parent))
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 6)
    }

    /// 退出父应用后再复检。只结束父进程本身，不再顺手杀它拉起的子进程。
    private func quitParentAndRetry(named parentName: String) async {
        busy = true
        errorMessage = nil
        let targets = remaining.filter { $0.parentName == parentName }.compactMap(\.parentPID)
        let unique = Array(Set(targets))
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: parentName)
        for pid in unique where pid != 1 {
            if kill(pid, SIGTERM) != 0, errno != ESRCH {
                AppLogger.shared.logContext("退出父应用失败", details: [
                    ("parent", parentName), ("pid", String(pid)), ("errno", String(errno))
                ], level: "WARN")
            }
        }
        if !apps.isEmpty {
            apps.forEach { $0.terminate() }
        }
        // 应用退出需要时间，轮询等待它真的释放目录。
        var still: [WriterProcess] = []
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let safety = DataOperationSafety()
            still = (try? await safety.detectWriterProcesses(at: URL(fileURLWithPath: targetPath))) ?? []
            if still.isEmpty { break }
        }
        busy = false
        guard still.isEmpty else {
            remaining = still
            selection = Set(still.map(\.pid))
            errorMessage = "退出后目录仍被占用，请手动确认相关应用已经关闭。".localized
            return
        }
        AppLogger.shared.logContext("退出父应用后目录已空闲", details: [
            ("path", targetPath), ("parent", parentName)
        ])
        onFinished(true)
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
        // 杀完必须重新探测：进程可能延迟退出，也可能有别的接手。
        let safety = DataOperationSafety()
        let still = (try? await safety.detectWriterProcesses(at: URL(fileURLWithPath: targetPath))) ?? []
        busy = false
        guard still.isEmpty else {
            remaining = still
            selection = Set(still.map(\.pid))
            // 出现新的 pid 说明是父应用重新拉起的，继续杀子进程不会有结果。
            let restartedNow = !Set(still.map(\.pid)).isSubset(of: Set(processes.map(\.pid)))
            restarted = restartedNow || still.contains { $0.isManagedByAnotherProcess }
            errorMessage = restartedNow ? nil : "仍有进程占用目录，请确认它们已经退出后再试。".localized
            return
        }
        AppLogger.shared.logContext("用户结束了占用进程，目录已空闲", details: [
            ("path", targetPath), ("killed", String(targets.count))
        ])
        onFinished(true)
    }
}

/// 承载 `WriterResolutionSheet` 的模态窗口。
///
/// 不用 SwiftUI 的 `.sheet`：`DataDirsView` 已经有五个 sheet 修饰符，
/// macOS 12 下同层多个 sheet 会互相抢占，实测表现为「状态被设置但窗口不出现」。
/// 模态窗口是 AppKit 自己的机制，不受这种层级冲突影响，而且天然保证
/// 「用户没处理完就不能开始迁移」。
@MainActor
final class WriterInterventionPanel {
    static let shared = WriterInterventionPanel()
    private var window: NSWindow?

    /// 同步模态：返回 true 表示占用已清空、可以继续原操作。
    func run(targetPath: String, processes: [WriterProcess]) -> Bool {
        let view = WriterResolutionSheet(targetPath: targetPath, processes: processes) { [weak self] proceed in
            guard let self else { return }
            NSApp.stopModal(withCode: proceed ? .OK : .cancel)
            self.window?.orderOut(nil)
            self.window = nil
        }
        let hosting = NSHostingView(rootView: view)
        // fittingSize 在首次布局前可能返回 0，给一组兜底尺寸避免窗口塌陷。
        var size = hosting.fittingSize
        if size.width < 480 { size.width = 560 }
        if size.height < 240 { size.height = 520 }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "目录仍被占用".localized
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.center()
        self.window = window
        let response = NSApp.runModal(for: window)
        window.orderOut(nil)
        self.window = nil
        return response == .OK
    }

    /// 取消不需要交互的遗留窗口（例如调用方提前退出）。
    func dismiss() {
        guard window != nil else { return }
        NSApp.stopModal(withCode: .cancel)
        window?.orderOut(nil)
        window = nil
    }
}
