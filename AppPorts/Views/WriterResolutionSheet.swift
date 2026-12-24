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
    @State private var actionTask: Task<Void, Never>?

    init(targetPath: String, processes: [WriterProcess], onFinished: @escaping (Bool) -> Void) {
        self.targetPath = targetPath
        self.processes = processes
        self.onFinished = onFinished
        // 默认全选：用户通常是「都关掉」的意图，逐个勾选反而更累。
        _selection = State(initialValue: Set(processes.map(\.pid)))
    }

    private var all: [WriterProcess] { remaining.isEmpty ? processes : remaining }

    /// 首次弹窗即可直接正常退出的顶层 `.app` 应用，或在子进程被重启后可退出的父进程。
    private var manageableParentApps: [String] {
        Self.quitCandidateParents(in: all, includeNonApplicationParents: restarted)
    }

    /// 当全部占用进程都归属同一个顶层 `.app` 应用（或刚被该父进程重启）时，
    /// 优先将正常退出主应用设为默认操作，避免先对子进程走强制结束流程。
    private var prefersQuittingSingleParentApp: Bool {
        Self.prefersQuittingSingleParent(in: all, includeNonApplicationParents: restarted)
    }

    /// 存在多个顶层父应用，或同时混有顶层父应用与独立后台进程（如 detached `pac-rpc`）时，
    /// 提供一键退出全部的默认操作，避免用户需要分批处理。
    private var prefersQuittingAll: Bool {
        Self.needsQuitAllAction(in: all, includeNonApplicationParents: restarted)
    }

    static func prefersQuittingSingleParent(in processes: [WriterProcess],
                                            includeNonApplicationParents: Bool) -> Bool {
        let parents = quitCandidateParents(in: processes, includeNonApplicationParents: includeNonApplicationParents)
        return parents.count == 1
            && (includeNonApplicationParents
                || processes.allSatisfy { $0.isManagedByAnotherProcess && $0.parentIsApplication })
    }

    static func needsQuitAllAction(in processes: [WriterProcess],
                                   includeNonApplicationParents: Bool) -> Bool {
        let parents = quitCandidateParents(in: processes, includeNonApplicationParents: includeNonApplicationParents)
        guard !parents.isEmpty else { return false }
        return !prefersQuittingSingleParent(in: processes, includeNonApplicationParents: includeNonApplicationParents)
    }

    static func quitCandidateParents(in processes: [WriterProcess],
                                     includeNonApplicationParents: Bool) -> [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for process in processes where process.isManagedByAnotherProcess {
            guard process.parentIsApplication || includeNonApplicationParents,
                  let name = process.parentName, !name.isEmpty,
                  seen.insert(name).inserted else { continue }
            names.append(name)
        }
        return names
    }

    static func parentPIDsToQuit(named parentName: String, in processes: [WriterProcess]) -> [Int32] {
        var seen: Set<Int32> = []
        var pids: [Int32] = []
        for process in processes where process.isManagedByAnotherProcess && process.parentName == parentName {
            guard let pid = process.parentPID, pid != 1, seen.insert(pid).inserted else { continue }
            pids.append(pid)
        }
        return pids
    }

    /// 有父进程说明的行走两行半，比普通行高一些。
    private var listHeight: CGFloat {
        let rowHeight: CGFloat = all.contains { $0.isManagedByAnotherProcess } ? 58 : 42
        let separators = CGFloat(max(all.count - 1, 0))
        return min(CGFloat(all.count) * rowHeight + separators, 220)
    }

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
                // 按内容定高：ScrollView 给 maxHeight 会在 VStack 里被拉满，
                // 只有一两个进程时下半屏全是空白。
                .frame(height: listHeight)
            }

            if restarted, let parent = manageableParentApps.first {
                Text(String(format: "进程被重新启动，请退出 %@ 后重试。".localized, parent))
                    .font(AppDialogTypography.body)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !remaining.isEmpty {
                // 不带占位符：格式键要求 22 种语言全部补齐，这里的数量并非必要信息。
                Text("仍有进程在占用，可能刚刚重启或已被新进程接手。".localized)
                    .font(AppDialogTypography.body)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !manageableParentApps.isEmpty {
                HStack(spacing: 8) {
                    if prefersQuittingAll {
                        quitAllButton
                    }
                    ForEach(manageableParentApps, id: \.self) { parent in
                        quitParentButton(named: parent, isDefault: prefersQuittingSingleParentApp)
                    }
                }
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
                Button("取消".localized) {
                    actionTask?.cancel()
                    actionTask = nil
                    onFinished(false)
                }
                    .keyboardShortcut(.cancelAction)
                terminateSelectedButton
            }
        }
        .padding(20)
        .appDialogTypography()
        .frame(width: 560)
        .onDisappear {
            actionTask?.cancel()
            actionTask = nil
        }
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

    @ViewBuilder
    private func quitParentButton(named parent: String, isDefault: Bool) -> some View {
        let button = Button(String(format: "退出 %@ 并继续".localized, parent)) {
            actionTask?.cancel()
            actionTask = Task { await quitParentAndRetry(named: parent) }
        }
        .disabled(busy)
        if isDefault {
            button.keyboardShortcut(.defaultAction)
        } else {
            button
        }
    }

    private var quitAllButton: some View {
        Button("一键退出全部并继续".localized) {
            actionTask?.cancel()
            actionTask = Task { await quitAllAndRetry() }
        }
        .disabled(busy)
        .keyboardShortcut(.defaultAction)
    }

    @ViewBuilder
    private var terminateSelectedButton: some View {
        let button = Button(busy ? "正在结束…".localized : "结束所选并继续".localized) {
            actionTask?.cancel()
            actionTask = Task { await terminateSelected() }
        }
        .disabled(busy || selection.isEmpty)
        if prefersQuittingSingleParentApp || prefersQuittingAll {
            button
        } else {
            button.keyboardShortcut(.defaultAction)
        }
    }

    /// 混合占用场景（多应用或 `.app` + 独立后台进程）的一键清理：
    /// 先请所有顶层父应用正常退出（保留未保存文档确认），同时结束不归属这些父应用的独立进程，再轮询复检。
    private func quitAllAndRetry() async {
        busy = true
        errorMessage = nil
        defer {
            busy = false
            actionTask = nil
        }
        let previousPIDs = Set(all.map(\.pid))
        let parentNames = manageableParentApps
        var signaledParentPIDs: Set<Int32> = []
        for parentName in parentNames {
            for pid in Self.parentPIDsToQuit(named: parentName, in: all) where pid != 1 && signaledParentPIDs.insert(pid).inserted {
                if let app = NSRunningApplication(processIdentifier: pid), app.terminate() {
                    continue
                }
                if kill(pid, SIGTERM) != 0, errno != ESRCH {
                    AppLogger.shared.logContext("一键退出父应用失败", details: [
                        ("parent", parentName), ("pid", String(pid)), ("errno", String(errno))
                    ], level: "WARN")
                }
            }
        }
        let standaloneTargets = all.filter { process in
            guard let parentPID = process.parentPID, signaledParentPIDs.contains(parentPID) else { return true }
            return false
        }
        if !standaloneTargets.isEmpty {
            _ = await DataOperationSafety.terminate(processes: standaloneTargets)
            guard !Task.isCancelled else { return }
        }
        var still: [WriterProcess] = []
        for _ in 0..<10 {
            guard !Task.isCancelled else { return }
            let safety = DataOperationSafety()
            do {
                still = try await safety.detectWriterProcessesForOperation(at: URL(fileURLWithPath: targetPath))
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "无法检查目录是否被占用，已停止操作：".localized + targetPath
                return
            }
            guard !Task.isCancelled else { return }
            if still.isEmpty { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard !Task.isCancelled else { return }
        guard still.isEmpty else {
            remaining = still
            selection = Set(still.map(\.pid))
            let restartedNow = !Set(still.map(\.pid)).isSubset(of: previousPIDs)
            restarted = restartedNow
            errorMessage = restartedNow ? nil : "退出后目录仍被占用，请手动确认相关应用已经关闭。".localized
            return
        }
        AppLogger.shared.logContext("一键退出全部占用进程后目录已空闲", details: [
            ("path", targetPath),
            ("parents", parentNames.joined(separator: ",")),
            ("standalone_killed", String(standaloneTargets.count))
        ])
        onFinished(true)
    }

    /// 退出父应用后再复检。只结束父进程本身，不再顺手杀它拉起的子进程。
    private func quitParentAndRetry(named parentName: String) async {
        busy = true
        errorMessage = nil
        defer {
            busy = false
            actionTask = nil
        }
        let unique = Self.parentPIDsToQuit(named: parentName, in: all)
        for pid in unique where pid != 1 {
            // 先按 PID 拿到应用并请求正常退出：GUI 应用会走自己的「保存并退出」流程。
            // 直接发信号会跳过未保存文档确认，用户选「退出父应用」反而丢掉编辑内容。
            if let app = NSRunningApplication(processIdentifier: pid), app.terminate() {
                continue
            }
            if kill(pid, SIGTERM) != 0, errno != ESRCH {
                AppLogger.shared.logContext("退出父应用失败", details: [
                    ("parent", parentName), ("pid", String(pid)), ("errno", String(errno))
                ], level: "WARN")
            }
        }
        // 应用退出需要时间，轮询等待它真的释放目录。
        var still: [WriterProcess] = []
        for _ in 0..<10 {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            let safety = DataOperationSafety()
            do {
                still = try await safety.detectWriterProcessesForOperation(at: URL(fileURLWithPath: targetPath))
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "无法检查目录是否被占用，已停止操作：".localized + targetPath
                return
            }
            guard !Task.isCancelled else { return }
            if still.isEmpty { break }
        }
        guard !Task.isCancelled else { return }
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
        defer {
            busy = false
            actionTask = nil
        }
        let previousPIDs = Set(all.map(\.pid))
        let targets = all.filter { selection.contains($0.pid) }
        let survivors = await DataOperationSafety.terminate(processes: targets)
        guard !Task.isCancelled else { return }
        if !survivors.isEmpty {
            AppLogger.shared.logContext("结束进程后仍有存活", details: [
                ("path", targetPath), ("pids", survivors.map(String.init).joined(separator: ","))
            ], level: "WARN")
        }
        // 杀完必须重新探测：进程可能延迟退出，也可能有别的接手。
        let safety = DataOperationSafety()
        let still: [WriterProcess]
        do {
            still = try await safety.detectWriterProcessesForOperation(at: URL(fileURLWithPath: targetPath))
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = "无法检查目录是否被占用，已停止操作：".localized + targetPath
            return
        }
        guard !Task.isCancelled else { return }
        guard still.isEmpty else {
            remaining = still
            selection = Set(still.map(\.pid))
            // 只看 pid 差集：出现原来没有的 pid 才是被重新拉起。
            // 「有父进程」不是重启证据——原来的进程本来就可能由应用启动。
            let restartedNow = !Set(still.map(\.pid)).isSubset(of: previousPIDs)
            restarted = restartedNow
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

    private struct PendingRequest {
        let id: UUID
        let targetPath: String
        let processes: [WriterProcess]
        let continuation: CheckedContinuation<Bool, Never>
    }

    typealias PromptPresenter = @MainActor (
        _ targetPath: String,
        _ processes: [WriterProcess],
        _ complete: @escaping @MainActor (Bool) -> Void
    ) -> @MainActor () -> Void

    private var activeDismiss: (@MainActor () -> Void)?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var activeRequestID: UUID?
    /// 等待展示的请求。写入者的处理必须串行，否则 continuation 会被覆盖。
    private var pending: [PendingRequest] = []
    private let promptPresenter: PromptPresenter?

    var queuedCountForTesting: Int { pending.count }

    init(promptPresenter: PromptPresenter? = nil) {
        self.promptPresenter = promptPresenter
    }

    /// 展示占用处理窗口，等用户处理完再返回。
    ///
    /// 不用 `NSApp.runModal`：它会在 SwiftUI 的 `Task` 里另起一个 runloop，
    /// 和正在进行的视图更新抢事件循环，实测窗口可能根本不出现却直接返回。
    /// 这里改用 `withCheckedContinuation` + 浮层窗口，事件循环完全交给 AppKit，
    /// 并响应所属 Task 的取消：正在展示时立即关闭浮层并推进队列，排队中时直接移出队列。
    func present(targetPath: String, processes: [WriterProcess]) async -> Bool {
        if Task.isCancelled { return false }
        let requestID = UUID()
        AppLogger.shared.logContext("占用处理界面请求", details: [
            ("path", targetPath), ("count", String(processes.count))
        ])
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                // 任务在进入 continuation 前已被取消时，直接返回 false，不再入队或闪出窗口。
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                // 多选还原会为每个目录各起一次异步检查，可能同时走到这里。
                // 直接覆盖 continuation 会让前一个目录永久挂起，而且它的回调
                // 可能去放行后一个目录的操作，所以必须排队，一次只展示一个。
                pending.append(PendingRequest(id: requestID, targetPath: targetPath,
                                              processes: processes, continuation: continuation))
                drainIfIdle()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelRequest(requestID)
            }
        }
    }

    private func cancelRequest(_ requestID: UUID) {
        if activeRequestID == requestID {
            finish(false, requestID: requestID)
            return
        }
        if let index = pending.firstIndex(where: { $0.id == requestID }) {
            let removed = pending.remove(at: index)
            AppLogger.shared.logContext("占用处理排队请求已取消", details: [("path", removed.targetPath)])
            removed.continuation.resume(returning: false)
        }
    }

    /// 一次只展示一个请求；上一个结束（完成或取消）后再展示下一个。
    private func drainIfIdle() {
        guard continuation == nil, !pending.isEmpty else { return }
        let request = pending.removeFirst()
        self.activeRequestID = request.id
        self.continuation = request.continuation
        if let promptPresenter {
            self.activeDismiss = promptPresenter(request.targetPath, request.processes) { [weak self] proceed in
                self?.finish(proceed, requestID: request.id)
            }
            return
        }
        let view = WriterResolutionSheet(targetPath: request.targetPath, processes: request.processes) { [weak self] proceed in
            self?.finish(proceed, requestID: request.id)
        }
        let hosting = NSHostingView(rootView: view)
        var size = hosting.fittingSize
        if size.width < 480 { size.width = 560 }
        if size.height < 240 { size.height = 520 }
        let window = CloseReportingWindow(contentRect: NSRect(origin: .zero, size: size),
                                          styleMask: [.titled, .closable],
                                          backing: .buffered, defer: false)
        window.title = "目录仍被占用".localized
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        // 浮在最前，避免被主窗口盖住后用户以为「什么都没发生」。
        window.level = .modalPanel
        // 标题栏的红色关闭按钮是启用的：不接管它的话 continuation 永远不返回，
        // 等待中的目录操作会一直挂在那里。关闭视同「取消」。
        window.onClose = { [weak self] in self?.finish(false, requestID: request.id) }
        window.center()
        self.activeDismiss = { window.orderOut(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        AppLogger.shared.logContext("占用处理界面已展示", details: [
            ("path", request.targetPath), ("visible", window.isVisible ? "1" : "0")
        ])
    }

    private func finish(_ proceed: Bool, requestID: UUID) {
        guard activeRequestID == requestID else { return }
        activeRequestID = nil
        AppLogger.shared.logContext("占用处理界面结束", details: [("proceed", proceed ? "1" : "0")])
        let dismiss = self.activeDismiss
        self.activeDismiss = nil
        dismiss?()
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: proceed)
        drainIfIdle()
    }
}

/// 把标题栏关闭按钮转成一次显式回调。
private final class CloseReportingWindow: NSWindow, NSWindowDelegate {
    var onClose: (() -> Void)?
    private var didReportClose = false

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                  backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        guard !didReportClose else { return }
        didReportClose = true
        onClose?()
    }
}
