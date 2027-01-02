// Note: 数据路径复制与目标目录安全红线 — 见 .agents/notes/implemented/architecture/2026-10-01-data-path-copy-safety.md
// Note: 离线挂载点只读保护与防误写守卫 — 见 .agents/notes/implemented/bug-fix/2026-10-30-readable-offline-mount-guards.md

import AppKit
import Darwin
import Foundation

/// Execution guards are independent from scanner/UI eligibility. All persistent
/// reads throw: a corrupt document can never authorize a destructive operation.
/// 占用目标目录的进程。UI 需要 pid 才能提供「结束进程」。
struct WriterProcess: Identifiable, Sendable, Equatable {
    let pid: Int32
    let name: String
    /// 该进程在目标目录下打开的文件，最多保留几条用于展示。
    let paths: [String]
    /// 父进程。由 GUI 应用拉起的子进程被杀后通常会被立刻重启，
    /// 只结束子进程永远清不空目录，用户需要退出父应用。
    var parentPID: Int32? = nil
    /// 父进程可读名；父进程是 `.app` 时取其应用名。
    var parentName: String? = nil
    /// 父进程是否位于 `.app` 应用包内（可安全通过正常退出应用来释放子进程）。
    var parentIsApplication: Bool = false
    /// 探测占用当时记录的进程启动时刻（`ps -o lstart=`），防止确认窗口停留期间 PID 复用后误杀无关进程。
    var startTime: String? = nil

    var id: Int32 { pid }
    var displayName: String { name.isEmpty ? "PID \(pid)" : "\(name) (\(pid))" }
    /// 父进程是普通的应用或服务，杀掉子进程也会被它重启。
    var isManagedByAnotherProcess: Bool { parentName != nil && parentPID != 1 }
}

struct DataOperationSafety: Sendable {
    enum ProcessInspectionMode: Sendable, Equatable {
        /// 仅检测写入或未知权限句柄（普通本地迁移与软链还原）。
        case writersOnly
        /// 检测任意占用卷的打开句柄（含只读 `r`、`cwd`/`rtd`、`txt` 可执行文件/动态库），用于即将卸载 APFS 卷的场景。
        case anyVolumeReference
    }

    struct RedirectedAncestor {
        enum Kind { case symbolicLink, mountPoint }

        let url: URL
        let kind: Kind

        func localizedReason(relativeTo home: URL) -> String {
            let relativePath = url.pathComponents.dropFirst(home.standardizedFileURL.pathComponents.count)
            let displayPath = "~/" + relativePath.joined(separator: "/")
            switch kind {
            case .symbolicLink:
                return "上级目录 %@ 是符号链接，无法单独迁移此目录。".localizedFormat(displayPath)
            case .mountPoint:
                return "上级目录 %@ 是卷挂载点，无法单独迁移此目录。".localizedFormat(displayPath)
            }
        }
    }

    enum Failure: LocalizedError {
        case protectedPath(String, DataPathPolicy.Reason? = nil)
        case toolDirectoryParent(String)
        case conflict(String), occupied(String), inspection(String)
        case inspectionTimedOut(String)
        case writers(String, [WriterProcess])
        case volumeHolders(String, [WriterProcess])
        case accessDenied(String)
        var errorDescription: String? {
            switch self {
            case .protectedPath(let path, let reason):
                if reason == .weChatCompatibility {
                    return String(
                        format: "为保证微信数据稳定，不支持直接迁移此目录：%@。请在“应用数据”页选择微信，对账号目录迁移或开启“微信账号拆分迁移”。".localized,
                        path
                    )
                }
                return String(format: "此目录受迁移策略保护，请选择允许的子目录：%@".localized, path)
            case .toolDirectoryParent(let reason):
                return reason
            case .conflict(let path):
                return String(format: "此目录与已有迁移或保留副本重叠，请先处理原迁移：%@".localized, path)
            case .occupied(let path):
                return String(format: "相关应用或进程仍在使用数据，请退出后重试：%@".localized, path)
            case .inspection(let path):
                return String(format: "无法完成数据安全检查，已停止操作并保留数据：%@".localized, path)
            case .inspectionTimedOut(let path):
                return String(format: "数据安全检查超时，已停止操作并保留数据：%@".localized, path)
            case .writers(let path, let processes):
                return String(format: "以下进程正在写入数据，请退出后继续：%@\n%@".localized,
                    processes.map(\.displayName).localizedListJoined, path)
            case .volumeHolders(let path, let processes):
                return String(format: "以下进程正在使用该卷上的文件，请退出后继续：%@\n%@".localized,
                    processes.map(\.displayName).localizedListJoined, path)
            case .accessDenied(let path):
                return "AppPorts 暂时无法访问这个位置，请在系统设置中检查访问权限，然后继续：".localized + path
            }
        }
    }

    let homeDirectory: URL
    let store: ContainerMountStore
    let partialWeChatMigrationEnabled: Bool
    let weChatContainerIdentifier: String
    var runner: any ShellCommandRunning = ProcessCommandRunner()

    init(homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory()), store: ContainerMountStore = .shared,
         runner: any ShellCommandRunning = ProcessCommandRunner(),
         partialWeChatMigrationEnabled: Bool = false,
         weChatContainerIdentifier: String = PartialWeChatMigrationPolicy.bundleIdentifier) {
        self.homeDirectory = homeDirectory
        self.store = store
        self.runner = runner
        self.partialWeChatMigrationEnabled = partialWeChatMigrationEnabled
        self.weChatContainerIdentifier = weChatContainerIdentifier
    }

    func requireNewMigration(at source: URL, destination: URL? = nil, bundleIdentifier: String? = nil,
                             ownedTransferIDs: Set<UUID> = [], resumingRecordedMigration: Bool = false) async throws {
        if resumingRecordedMigration {
            try requireExistingMigrationPolicy(at: source, bundleIdentifier: bundleIdentifier)
        } else {
            try requirePolicy(at: source)
        }
        try requireNoOverlap(at: source, ownedTransferIDs: ownedTransferIDs)
        if let destination {
            guard !DataPathTopology.overlaps(DataPathTopology.relationship(source.path, destination.path)) else {
                throw Failure.conflict(destination.path)
            }
            try requireNoOverlap(at: destination)
        }
        try requireNoManagedFileSystemAncestor(at: source)
        try requireNoManagedDescendants(at: source)
        try await requireNoKnownWriters(at: source, bundleIdentifier: bundleIdentifier)
    }

    /// Existing journaled media migrations remain mountable after the UI switch is turned off.
    /// Callers must first verify that the mount/transfer belongs to the persistent store.
    func requireExistingMigrationPolicy(at url: URL, bundleIdentifier: String?) throws {
        guard let identifier = bundleIdentifier else {
            try requirePolicy(at: url)
            return
        }
        let policy = PartialWeChatMigrationPolicy(homeDirectory: homeDirectory, containerIdentifier: identifier)
        guard policy.account(forMember: url) != nil else {
            try requirePolicy(at: url)
            return
        }
        try DataOperationSafety(homeDirectory: homeDirectory, store: store, runner: runner,
                                partialWeChatMigrationEnabled: true, weChatContainerIdentifier: identifier)
            .requirePolicy(at: url)
    }

    func requirePolicy(at url: URL) throws {
        let policy = DataPathPolicy(homeDirectory: homeDirectory, partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
                                    weChatContainerIdentifier: weChatContainerIdentifier)
        let protectedRoots = ["Library/Containers", "Library/Group Containers"].map {
            homeDirectory.appendingPathComponent($0).path
        }
        let decision = policy.evaluate(url)
        guard decision.canMigrate,
              !protectedRoots.contains(where: { [.same, .ancestor].contains(DataPathTopology.relationship(url.path, $0)) }) else {
            throw Failure.protectedPath(url.path, decision.reason)
        }
    }

    func requireNoOverlap(at url: URL, ownedMount: ContainerMountRecord? = nil,
                          ownedTransferIDs: Set<UUID> = [], ownedLinkPath: String? = nil,
                          ownedRetainedPath: String? = nil) throws {
        var entries: [DataPathTopology.Entry] = []
        for record in try store.recordsStrict() {
            if let own = ownedMount, own == record,
               DataPathTopology.relationship(url.path, record.mountPointPath) == .same { continue }
            entries.append(.init(path: record.mountPointPath, origin: .mount, volumeUUID: record.volumeUUID))
        }
        for transfer in try store.transfers() {
            // Only exact roots of a proven related operation are exempted. Its
            // staging and backup paths still reserve their entire subtrees.
            for entry in transfer.topologyEntries {
                if ownedTransferIDs.contains(transfer.operationID), let ownedRetainedPath,
                   entry.path == ownedRetainedPath, url.path == ownedRetainedPath,
                   [transfer.backupPath, transfer.stagingPath].contains(ownedRetainedPath) { continue }
                if ownedTransferIDs.contains(transfer.operationID),
                   [transfer.originalPath, transfer.activePath, transfer.destinationPath].contains(entry.path),
                   DataPathTopology.relationship(url.path, entry.path) == .same { continue }
                entries.append(entry)
            }
        }
        for link in try store.managedLinks() {
            if ownedLinkPath == link.originalPath,
               [link.originalPath, link.destinationPath].contains(where: { DataPathTopology.relationship(url.path, $0) == .same }) { continue }
            entries.append(.init(path: link.originalPath, origin: .link, operationID: link.operationID))
            entries.append(.init(path: link.destinationPath, origin: .link, operationID: link.operationID))
        }
        for cleanup in try store.pendingCleanups() {
            entries.append(.init(path: cleanup.localPath, origin: .retained))
            if let staging = cleanup.restoreStagingPath { entries.append(.init(path: staging, origin: .retained)) }
        }
        if let conflict = DataPathTopology(entries: entries).conflicts(with: url.path).first {
            throw Failure.conflict(conflict.entry.path)
        }
    }

    /// UI 迁移/还原/卸载前置检测入口：当目标本身已是活跃挂载点时，
    /// 走整卷快速探测（`+f`）并跳过 macOS 卷根系统目录（`.Trashes`、
    /// `.TemporaryItems` 等），与 `ContainerVolumeMigrator.requireNoKnownWriters`
    /// 保持一致，避免在大卷上逐文件扫描超时或因系统目录无权限误拦还原。
    func detectWriterProcessesForOperation(at url: URL) async throws -> [WriterProcess] {
        guard let target = try resolveInspectedTarget(at: url) else { return [] }
        let isMountPoint: Bool
        if target.isDirectory,
           let mountPoint = DiskUtility.mountedVolumePath(containing: target.url),
           DiskUtility.pathsMatch(mountPoint, target.url.path) {
            isMountPoint = true
        } else {
            isMountPoint = false
        }
        return try await detectWriterProcesses(
            at: url,
            preferWholeVolumeInspection: isMountPoint,
            excludingRootEntries: isMountPoint ? ContainerVolumeMigrator.volumeSystemArtifacts : [],
            mode: isMountPoint ? .anyVolumeReference : .writersOnly
        )
    }

    private func resolveInspectedTarget(at url: URL) throws -> (url: URL, isDirectory: Bool, isSocket: Bool)? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            if errno == EACCES || errno == EPERM { throw Failure.accessDenied(url.path) }
            throw Failure.inspection(url.path)
        }
        // 软链本身不是目录，`+D` 不会跟进，外部真实数据目录里的写入者会被漏掉。
        // 还原场景传入的正是本地链接路径，所以这里解析一次真实目标再判断。
        // 链接目标不存在时保留原行为：只检查链接本身。
        var inspected = url
        var modeType = info.st_mode & S_IFMT
        if modeType == S_IFLNK {
            var target = stat()
            if stat(url.path, &target) == 0 {
                inspected = URL(fileURLWithPath: url.path).resolvingSymlinksInPath()
                modeType = target.st_mode & S_IFMT
            }
        }
        return (inspected, modeType == S_IFDIR, modeType == S_IFSOCK)
    }

    /// 探测占用目标目录的进程，供「结束进程」界面使用。
    ///
    /// 与 `requireNoKnownWriters` 的区别：这里带 `n` 字段取回打开的文件路径，
    /// 而且只做观察——杀掉进程后必须重新探测，不能假设目录已经空闲。
    func detectWriterProcesses(at url: URL, preferWholeVolumeInspection: Bool = false,
                               excludingRootEntries: Set<String> = [],
                               mode: ProcessInspectionMode = .writersOnly) async throws -> [WriterProcess] {
        guard let target = try resolveInspectedTarget(at: url) else { return [] }
        let inspected = target.url
        let directory = target.isDirectory
        let wholeVolumeMountPoint: String?
        let selection: [String]
        let timeout: TimeInterval
        let usesOpenFileSnapshot: Bool
        if preferWholeVolumeInspection, directory,
           let mountPoint = DiskUtility.mountedVolumePath(containing: inspected),
           DiskUtility.pathsMatch(mountPoint, inspected.path) {
            wholeVolumeMountPoint = mountPoint
            selection = ["+f", "--", mountPoint]
            timeout = 30
            usesOpenFileSnapshot = false
        } else if directory {
            // `lsof +D` recursively walks the whole tree before reporting
            // anything; a very large directory can block for minutes. Scope the
            // non-recursive snapshot to the target's containing volume with
            // `+f -- <mountPoint>` so unrelated hung network/FUSE mounts are
            // never touched, then filter to the target directory in memory.
            wholeVolumeMountPoint = nil
            if let mountPoint = DiskUtility.mountedVolumePath(containing: inspected) {
                selection = ["+f", "--", mountPoint]
            } else {
                selection = []
            }
            timeout = 30
            usesOpenFileSnapshot = true
        } else {
            wholeVolumeMountPoint = nil
            selection = ["--", inspected.path]
            timeout = 30
            usesOpenFileSnapshot = false
        }
        let result = try await runner.run(executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-F", "pcfan"] + selection, timeout: timeout)
        // 与 `requireNoKnownWriters` 同一套判定：lsof 遍历受阻时也可能返回 0/1
        // 并把错误写进 stderr，只看退出码会把不完整的探测当成「没有占用」。
        var unexplained = Self.unexplainedLsofDiagnostics(in: result.stderrText, root: inspected,
                                                          excludingRootEntries: excludingRootEntries)
        if usesOpenFileSnapshot {
            unexplained = Self.relevantSnapshotDiagnostics(unexplained, root: inspected)
        }
        let permissionLines = unexplained.filter {
            let lower = $0.lowercased()
            return lower.contains("permission denied") || lower.contains("operation not permitted")
        }
        if !permissionLines.isEmpty {
            let failingPath = permissionLines.compactMap(Self.lsofWarningTargetPath(in:)).first ?? inspected.path
            throw Failure.accessDenied(failingPath)
        }
        guard !result.timedOut else { throw Failure.inspectionTimedOut(inspected.path) }
        guard [0, 1].contains(result.status), unexplained.isEmpty else {
            throw Failure.inspection(inspected.path)
        }
        // `lsof +f -- <mountPoint>` 已经按整个目标文件系统筛选，去掉路径前缀过滤以与
        // `requireNoKnownWriters` 保持一致（避免 `/tmp` ↔ `/private/tmp` 或已 unlink 句柄漏判）。
        var writers = Self.writerProcesses(in: result.stdoutText,
                                           ownPID: ProcessInfo.processInfo.processIdentifier,
                                           under: wholeVolumeMountPoint == nil ? inspected.path : nil,
                                           mode: mode)
        // macOS 上 `lsof +D` / `+f` 不会匹配目录树内活跃的 Unix domain socket（`.sock`），
        // 需追加一次轻量 `lsof -U` 按等价路径前缀检出仍在监听或绑定该目录的进程。
        if directory || target.isSocket {
            let socketHolders = try await detectUnixSocketProcesses(at: inspected,
                                                                    excludingRootEntries: excludingRootEntries)
            writers = Self.mergingWriterProcesses(writers, socketHolders)
        }
        let withParents = await Self.addingParentInfo(to: writers, runner: runner)
        return await Self.addingStartTimes(to: withParents, runner: runner)
    }

    /// 在探测占用时记录每个写入者的启动时刻，供后续结束进程时核对身份，避免 PID 复用误杀新进程。
    static func addingStartTimes(to processes: [WriterProcess],
                                 runner: any ShellCommandRunning = ProcessCommandRunner()) async -> [WriterProcess] {
        guard !processes.isEmpty else { return processes }
        let times = await processStartTimes(for: processes.map(\.pid), runner: runner)
        guard !times.isEmpty else { return processes }
        return processes.map { process in
            var updated = process
            updated.startTime = times[process.pid]
            return updated
        }
    }

    /// 一次 `ps` 批量取回父进程，填充 `parentPID` / `parentName`。
    ///
    /// 不能只报 pid 就完事：`opencode-cli` 这类进程由应用拉起，杀掉之后父应用
    /// 会立刻重新启动一个新的。只认识 pid 的界面会一直说「仍有进程占用」，
    /// 用户反复点也没有用，因为占用者每次都是新 pid。
    static func addingParentInfo(to processes: [WriterProcess],
                                 runner: any ShellCommandRunning = ProcessCommandRunner()) async -> [WriterProcess] {
        guard !processes.isEmpty else { return processes }
        // 一次取全表：既得到写入者的 ppid，也得到父进程自己的命令。
        // 分两次 `ps -p <pid>` 在高负载或并行测试下更容易失手，而且父进程的
        // 名字必须单独查——`ps -p <写入者>` 给出的是写入者自己的命令。
        guard let result = try? await runner.run(executable: "/bin/ps",
                                                 arguments: ["-axo", "pid=,ppid=,comm="],
                                                 timeout: 20) else { return processes }
        var table: [Int32: (ppid: Int32, comm: String)] = [:]
        for line in result.stdoutText.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
            table[pid] = (ppid, String(parts[2]))
        }
        guard !table.isEmpty else { return processes }
        return processes.map { process in
            guard let row = table[process.pid] else { return process }
            var updated = process
            // ppid 一律记录，调用方据此判断是否受其他进程管理；
            // launchd（1）不是「父应用」，不参与名称查询。
            if row.ppid == 1 {
                updated.parentPID = 1
                updated.parentName = nil
                return updated
            }
            var topPID = row.ppid
            let topCommand = table[row.ppid]?.comm
            if let topCommand, let bundlePath = Self.outermostAppBundlePath(in: topCommand) {
                // Electron 等多进程应用可能经过 Helper 子进程再拉起运行时；
                // 一直回溯到同一 .app 最顶层进程，避免只结束 Helper 后被主进程立刻重启。
                var visited: Set<Int32> = [process.pid, topPID]
                var currentCommand = topCommand
                while let currentRow = table[topPID],
                      currentRow.ppid != 1,
                      visited.insert(currentRow.ppid).inserted,
                      let ancestor = table[currentRow.ppid],
                      Self.outermostAppBundlePath(in: ancestor.comm) == bundlePath {
                    topPID = currentRow.ppid
                    currentCommand = ancestor.comm
                }
                updated.parentPID = topPID
                updated.parentName = Self.friendlyExecutableName(currentCommand)
                updated.parentIsApplication = true
            } else {
                updated.parentPID = topPID
                updated.parentName = topCommand.map { Self.friendlyExecutableName($0) }
                updated.parentIsApplication = false
            }
            return updated
        }
    }

    /// `/Applications/WorkBuddy.app/Contents/MacOS/Electron` → `/Applications/WorkBuddy.app`；
    /// `/Applications/App.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper` → `/Applications/App.app`。
    private static func outermostAppBundlePath(in command: String) -> String? {
        guard let range = command.range(of: ".app/Contents/") else { return nil }
        return String(command[command.startIndex..<range.lowerBound]) + ".app"
    }

    /// `/Applications/OpenCode.app/Contents/MacOS/OpenCode` → `OpenCode`。
    static func friendlyExecutableName(_ command: String) -> String {
        if let range = command.range(of: ".app/Contents/MacOS/") {
            let appPath = String(command[command.startIndex..<range.lowerBound])
            return (appPath as NSString).lastPathComponent
        }
        return (command as NSString).lastPathComponent
    }

    /// 进程启动时刻，用来确认「还是当初那个进程」。
    ///
    /// 占用窗口可能停很久：用户去处理别的事，期间原进程退出，macOS 会把同一个
    /// PID 分配给新进程。只按 PID 发信号会打到无关进程，升级路径还会补一发 SIGKILL。
    static func processStartTimes(for pids: [Int32],
                                  runner: any ShellCommandRunning = ProcessCommandRunner()) async -> [Int32: String] {
        guard !pids.isEmpty else { return [:] }
        let list = pids.map(String.init).joined(separator: ",")
        guard let result = try? await runner.run(executable: "/bin/ps",
                                                 arguments: ["-p", list, "-o", "pid=,lstart="],
                                                 timeout: 15) else { return [:] }
        var times: [Int32: String] = [:]
        for line in result.stdoutText.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            times[pid] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return times
    }

    /// 结束进程：先 SIGTERM 给它自己收尾的机会，仍在就 SIGKILL。
    ///
    /// 发信号前后都重新核对启动时刻：占用窗口停留期间原进程可能已经退出、
    /// PID 被复用，此时跳过而不是对新的占用者开火。
    static func terminate(processes: [WriterProcess], graceMilliseconds: UInt32 = 1200,
                          runner: any ShellCommandRunning = ProcessCommandRunner()) async -> [Int32] {
        guard !processes.isEmpty else { return [] }
        let pids = processes.map(\.pid)
        let live = await processStartTimes(for: pids, runner: runner)
        var expected: [Int32: String] = [:]
        var signaled: [Int32] = []
        var skipped: [Int32] = []
        for process in processes {
            guard let liveStart = live[process.pid] else {
                skipped.append(process.pid)
                continue
            }
            // 若探测时已捕获启动时刻，发信号前必须仍匹配；不匹配说明原进程已退出且 PID 被复用。
            if let recordedStart = process.startTime, recordedStart != liveStart {
                skipped.append(process.pid)
                continue
            }
            expected[process.pid] = process.startTime ?? liveStart
            if kill(process.pid, SIGTERM) != 0, errno != ESRCH {
                AppLogger.shared.logContext("结束进程失败", details: [
                    ("pid", String(process.pid)), ("errno", String(errno))
                ], level: "WARN")
            }
            signaled.append(process.pid)
        }
        if !skipped.isEmpty {
            AppLogger.shared.logContext("跳过已退出或 PID 已复用的进程，未发送信号", details: [
                ("pids", skipped.map(String.init).joined(separator: ","))
            ])
        }
        guard !signaled.isEmpty else { return [] }
        try? await Task.sleep(nanoseconds: UInt64(graceMilliseconds) * 1_000_000)
        // 升级到 SIGKILL 前再确认一次身份：这段时间里 PID 同样可能易主。
        let current = await processStartTimes(for: signaled, runner: runner)
        for process in processes
        where signaled.contains(process.pid) && current[process.pid] == expected[process.pid] {
            if kill(process.pid, 0) == 0, kill(process.pid, SIGKILL) != 0, errno != ESRCH {
                AppLogger.shared.logContext("强制结束进程失败", details: [
                    ("pid", String(process.pid)), ("errno", String(errno))
                ], level: "WARN")
            }
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        // 只报告「当初那个进程」是否还在，PID 被复用不算它还活着。
        let remaining = await processStartTimes(for: signaled, runner: runner)
        return signaled.filter { remaining[$0] == expected[$0] && remaining[$0] != nil }
    }

    /// Read-only observation, not a lock against future writers. Checks run again
    /// before switching/cleanup; verified originals remain retained afterwards.
    func requireNoKnownWriters(at url: URL, bundleIdentifier: String? = nil,
                               preferWholeVolumeInspection: Bool = false,
                               excludingRootEntries: Set<String> = [],
                               mode: ProcessInspectionMode = .writersOnly) async throws {
        try requireApplicationStopped(at: url, bundleIdentifier: bundleIdentifier)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return }
            if errno == EACCES || errno == EPERM {
                AppLogger.shared.logContext("数据写入者检查被拒绝访问", details: [
                    ("path", url.path),
                    ("errno", String(errno))
                ], level: "WARN")
                throw Failure.accessDenied(url.path)
            }
            throw Failure.inspection(url.path)
        }
        let directory = info.st_mode & S_IFMT == S_IFDIR
        let isSocket = info.st_mode & S_IFMT == S_IFSOCK
        let selection: [String]
        let timeout: TimeInterval
        let filterRoot: String?
        let usesOpenFileSnapshot: Bool
        if preferWholeVolumeInspection, directory,
           let mountPoint = DiskUtility.mountedVolumePath(containing: url),
           DiskUtility.pathsMatch(mountPoint, url.path) {
            // Select open handles by filesystem instead of enumerating its files.
            selection = ["+f", "--", mountPoint]
            timeout = 30
            filterRoot = nil
            usesOpenFileSnapshot = false
        } else if directory {
            // +D walks the tree before reporting any open handles. Scope the
            // non-recursive lsof snapshot to the containing volume with `+f`
            // (avoiding unrelated hung mounts) and match the target path in process.
            if let mountPoint = DiskUtility.mountedVolumePath(containing: url) {
                selection = ["+f", "--", mountPoint]
            } else {
                selection = []
            }
            timeout = 30
            filterRoot = url.path
            usesOpenFileSnapshot = true
        } else {
            selection = ["--", url.path]
            timeout = 30
            filterRoot = nil
            usesOpenFileSnapshot = false
        }
        let result = try await runner.run(executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-F", "pcfan"] + selection, timeout: timeout)
        var unexplained = Self.unexplainedLsofDiagnostics(in: result.stderrText, root: url,
                                                          excludingRootEntries: excludingRootEntries)
        if usesOpenFileSnapshot {
            unexplained = Self.relevantSnapshotDiagnostics(unexplained, root: url)
        }
        func boundedDiagnostic(_ lines: [String]) -> String {
            let joined = lines.joined(separator: "\n")
            guard joined.count > 512 else { return joined }
            return String(joined.prefix(512)) + "…"
        }
        let permissionLines = unexplained.filter {
            let lower = $0.lowercased()
            return lower.contains("permission denied") || lower.contains("operation not permitted")
        }
        if !permissionLines.isEmpty {
            let failingPath = permissionLines.compactMap(Self.lsofWarningTargetPath(in:)).first ?? url.path
            AppLogger.shared.logContext("数据写入者检查被拒绝访问", details: [
                ("path", url.path),
                ("failing_path", failingPath),
                ("status", String(result.status)),
                ("stderr", boundedDiagnostic(unexplained))
            ], level: "WARN")
            throw Failure.accessDenied(failingPath)
        }
        guard !result.timedOut else {
            AppLogger.shared.logContext("数据写入者检查超时", details: [
                ("path", url.path),
                ("status", String(result.status)),
                ("stderr", boundedDiagnostic(unexplained))
            ], level: "WARN")
            throw Failure.inspectionTimedOut(url.path)
        }
        guard [0, 1].contains(result.status), unexplained.isEmpty else {
            AppLogger.shared.logContext("数据写入者检查失败", details: [
                ("path", url.path),
                ("status", String(result.status)),
                ("stderr", boundedDiagnostic(unexplained))
            ], level: "WARN")
            throw Failure.inspection(url.path)
        }
        var writers = Self.writerProcesses(in: result.stdoutText,
                                           ownPID: ProcessInfo.processInfo.processIdentifier,
                                           under: filterRoot,
                                           mode: mode)
        if directory || isSocket {
            let socketHolders = try await detectUnixSocketProcesses(at: url,
                                                                    excludingRootEntries: excludingRootEntries)
            writers = Self.mergingWriterProcesses(writers, socketHolders)
        }
        guard writers.isEmpty else {
            switch mode {
            case .writersOnly:
                throw Failure.writers(url.path, writers)
            case .anyVolumeReference:
                throw Failure.volumeHolders(url.path, writers)
            }
        }
    }

    /// 补充探测绑定在目标目录树下的活跃 Unix domain socket（`S_IFSOCK`）持有进程。
    ///
    /// macOS 上 `lsof +D` / `+f` 仅按常规 vnode 匹配文件，不会列出活跃的 `AF_UNIX` 套接字；
    /// `lsof -nP -U -F pcftan` 直接查询内核 socket 表（通常约 50 ms），无需遍历目录。
    private func detectUnixSocketProcesses(at inspected: URL,
                                           excludingRootEntries: Set<String>) async throws -> [WriterProcess] {
        let result = try await runner.run(executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-U", "-F", "pcftan"], timeout: 30)
        let unexplained = Self.unexplainedLsofDiagnostics(in: result.stderrText, root: inspected,
                                                          excludingRootEntries: excludingRootEntries)
        func boundedDiagnostic(_ lines: [String]) -> String {
            let joined = lines.joined(separator: "\n")
            guard joined.count > 512 else { return joined }
            return String(joined.prefix(512)) + "…"
        }
        let permissionLines = unexplained.filter {
            let lower = $0.lowercased()
            return lower.contains("permission denied") || lower.contains("operation not permitted")
        }
        if !permissionLines.isEmpty {
            let failingPath = permissionLines.compactMap(Self.lsofWarningTargetPath(in:)).first ?? inspected.path
            AppLogger.shared.logContext("Unix socket 占用检查被拒绝访问", details: [
                ("path", inspected.path),
                ("failing_path", failingPath),
                ("status", String(result.status)),
                ("stderr", boundedDiagnostic(unexplained))
            ], level: "WARN")
            throw Failure.accessDenied(failingPath)
        }
        guard !result.timedOut else {
            AppLogger.shared.logContext("Unix socket 占用检查超时", details: [
                ("path", inspected.path),
                ("status", String(result.status)),
                ("stderr", boundedDiagnostic(unexplained))
            ], level: "WARN")
            throw Failure.inspectionTimedOut(inspected.path)
        }
        guard [0, 1].contains(result.status), unexplained.isEmpty else {
            AppLogger.shared.logContext("Unix socket 占用检查失败", details: [
                ("path", inspected.path),
                ("status", String(result.status)),
                ("stderr", boundedDiagnostic(unexplained))
            ], level: "WARN")
            throw Failure.inspection(inspected.path)
        }
        return Self.unixSocketProcesses(in: result.stdoutText,
                                        ownPID: ProcessInfo.processInfo.processIdentifier,
                                        under: inspected.path)
    }

    static func unexplainedLsofDiagnostics(in stderr: String, root: URL,
                                            excludingRootEntries: Set<String>) -> [String] {
        let lines = stderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !excludingRootEntries.isEmpty else { return lines }
        var allowedRoots: Set<String> = [
            root.standardizedFileURL.path,
            root.resolvingSymlinksInPath().standardizedFileURL.path
        ]
        // URL.resolvingSymlinksInPath() strips `/private` from `/private/var` and `/private/tmp`,
        // whereas `lsof` reports POSIX realpath prefixes.
        if let resolved = realpath(root.path, nil) {
            allowedRoots.insert(String(cString: resolved))
            free(resolved)
        }
        return lines.filter { line in
            !isExcludedVolumeArtifactWarning(line, allowedRoots: allowedRoots, excludingRootEntries: excludingRootEntries)
        }
    }

    /// A whole-system lsof snapshot can mention warnings for unrelated paths;
    /// only warnings about the inspected target (or unparsed diagnostics) are
    /// relevant to its safety decision. Warnings outside the target must not
    /// turn an otherwise complete snapshot into a failure.
    private static func relevantSnapshotDiagnostics(_ lines: [String], root: URL) -> [String] {
        let roots = equivalentFilterRoots(for: root.path)
        return lines.filter { line in
            guard let parsed = parseLsofWarning(in: line) else { return true }
            return roots.contains { rootPath in
                rootPath == "/" ? parsed.path.hasPrefix("/")
                    : (parsed.path == rootPath || parsed.path.hasPrefix(rootPath + "/"))
            }
        }
    }

    private static func isExcludedVolumeArtifactWarning(_ line: String, allowedRoots: Set<String>,
                                                        excludingRootEntries: Set<String>) -> Bool {
        guard let parsed = parseLsofWarning(in: line) else { return false }
        let reason = parsed.reason.lowercased()
        guard reason.contains("permission denied") || reason.contains("operation not permitted") else { return false }
        return allowedRoots.contains { rootPath in
            let suffix: Substring
            if rootPath == "/" {
                guard parsed.path.hasPrefix("/") else { return false }
                suffix = parsed.path.dropFirst()
            } else {
                guard parsed.path.hasPrefix(rootPath + "/") else { return false }
                suffix = parsed.path.dropFirst(rootPath.count + 1)
            }
            let components = suffix.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.isEmpty,
                  !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
            return excludingRootEntries.contains(String(components[0]))
        }
    }

    static func lsofWarningTargetPath(in line: String) -> String? {
        parseLsofWarning(in: line)?.path
    }

    private static func parseLsofWarning(in line: String) -> (path: String, reason: String)? {
        let prefix = "lsof: warning: can't "
        let lower = line.lowercased()
        guard lower.hasPrefix(prefix) else { return nil }
        let afterPrefix = line.index(line.startIndex, offsetBy: prefix.count)
        guard let openParen = line[afterPrefix...].firstIndex(of: "(") else { return nil }
        let syscall = line[afterPrefix..<openParen].trimmingCharacters(in: .whitespaces).lowercased()
        guard ["opendir", "lstat", "stat", "readlink"].contains(syscall) else { return nil }
        let pathStart = line.index(after: openParen)
        guard let closeRange = line.range(of: "): ", options: .backwards, range: pathStart..<line.endIndex) else {
            return nil
        }
        let path = String(line[pathStart..<closeRange.lowerBound])
        let reason = String(line[closeRange.upperBound...])
        guard !path.isEmpty else { return nil }
        return (path, reason)
    }

    /// A leased empty, locked mount point has no data tree to enumerate. Its
    /// lease guards the directory while this check guards the associated app.
    func requireApplicationStopped(at url: URL, bundleIdentifier: String?) throws {
        if let bundleIdentifier, !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty {
            throw Failure.occupied(url.path)
        }
    }

    /// A mounted external root can be readable even when TCC denies its local
    /// container parent. Prove that the parent can be opened before removing
    /// the overlay; statfs/lstat of the mounted root cannot prove this access.
    func requireMountPointParentAccess(at url: URL) throws {
        let parent = url.deletingLastPathComponent()
        func failure() -> Failure {
            errno == EACCES || errno == EPERM ? .accessDenied(parent.path) : .inspection(parent.path)
        }
        let descriptor = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure() }
        guard let directory = fdopendir(descriptor) else {
            let error = failure()
            close(descriptor)
            throw error
        }
        defer { closedir(directory) }
        // One entry is enough to exercise directory access. Do not rescan the
        // application's data or enumerate the entire parent for this preflight.
        errno = 0
        _ = readdir(directory)
        guard errno == 0 else { throw failure() }
    }

    /// Access fields belong to individual descriptors, not to the process.
    /// Unknown file access remains conservative; executable/cwd handles and
    /// explicit read-only descriptors do not imply that data is being written.
    static func writingProcesses(in output: String, ownPID: Int32) -> [String] {
        writerProcesses(in: output, ownPID: ownPID).map(\.displayName)
    }

    /// 与 `writingProcesses` 同一套判定，但保留 pid 和打开的文件，
    /// 供「结束进程」界面展示。`-F` 里带 `n` 时才会填充 `paths`。
    ///
    /// `under` 不为空时按路径过滤：`lsof +f` 列的是整个文件系统上的打开文件，
    /// 不过滤会把同一卷里其它目录的进程也报成占用者。过滤必须在截断之前做，
    /// 否则目标路径的条目可能落在 `pathLimit` 之外被丢掉。
    static func writerProcesses(in output: String, ownPID: Int32,
                                under rootPath: String? = nil,
                                pathLimit: Int = 3,
                                mode: ProcessInspectionMode = .writersOnly) -> [WriterProcess] {
        let roots = rootPath.map(Self.equivalentFilterRoots(for:))
        var pid: Int32?, name: String?
        var descriptor: String?, access: String?
        var descriptorPaths: [String] = []
        var sawDescriptor = false, writes = false
        var paths: [String] = []
        var result: [WriterProcess] = []

        func pathMatches(_ value: String) -> Bool {
            guard let roots else { return true }
            return roots.contains { root in
                root == "/" ? value.hasPrefix("/") : (value == root || value.hasPrefix(root + "/"))
            }
        }
        func finishDescriptor() {
            defer { descriptorPaths = [] }
            guard let descriptor else { return }
            let relevant = roots == nil || descriptorPaths.contains(where: pathMatches)
            guard relevant else { return }
            switch mode {
            case .anyVolumeReference:
                writes = true
            case .writersOnly:
                // 只读句柄不算侵占；cwd/rtd/txt 是进程自身的引用，不代表写入。
                let writable = !(access == "r")
                guard writable else { return }
                if access == "w" || access == "u" { writes = true; return }
                if !["cwd", "rtd", "txt"].contains(descriptor) { writes = true }
            }
        }
        func finishProcess() {
            finishDescriptor()
            if let pid, pid != ownPID, writes || !sawDescriptor {
                result.append(WriterProcess(pid: pid, name: name ?? "", paths: paths))
            }
            paths = []
        }
        for line in output.split(separator: "\n") {
            guard let marker = line.first else { continue }
            let value = String(line.dropFirst())
            switch marker {
            case "p":
                finishProcess()
                pid = Int32(value); name = nil; descriptor = nil; access = nil
                sawDescriptor = false; writes = false
            case "c": name = value
            case "f":
                finishDescriptor()
                descriptor = value; access = nil; sawDescriptor = true
            case "a": access = value
            case "n":
                descriptorPaths.append(value)
                if paths.count < pathLimit, pathMatches(value) { paths.append(value) }
            default: break
            }
        }
        finishProcess()
        return result
    }

    /// 解析 `lsof -nP -U -F pcftan` 输出，仅提取类型为 `unix` 且绑定路径位于 `rootPath` 下的活跃进程。
    ///
    /// 活跃 Unix domain socket 表示仍有进程在该目录内提供或使用 IPC 通道，无论访问标记如何都视为占用。
    static func unixSocketProcesses(in output: String, ownPID: Int32,
                                    under rootPath: String,
                                    pathLimit: Int = 3) -> [WriterProcess] {
        let roots = Self.equivalentFilterRoots(for: rootPath)
        var pid: Int32?, name: String?
        var descriptor: String?, descriptorType: String?
        var descriptorPaths: [String] = []
        var matched = false
        var paths: [String] = []
        var result: [WriterProcess] = []

        func pathMatches(_ value: String) -> Bool {
            roots.contains { root in
                root == "/" ? value.hasPrefix("/") : (value == root || value.hasPrefix(root + "/"))
            }
        }
        func finishDescriptor() {
            defer { descriptorPaths = [] }
            guard descriptor != nil, descriptorType?.lowercased() == "unix" else { return }
            let matching = descriptorPaths.filter(pathMatches)
            guard !matching.isEmpty else { return }
            matched = true
            for path in matching where paths.count < pathLimit && !paths.contains(path) {
                paths.append(path)
            }
        }
        func finishProcess() {
            finishDescriptor()
            if let pid, pid != ownPID, matched {
                result.append(WriterProcess(pid: pid, name: name ?? "", paths: paths))
            }
            paths = []
        }
        for line in output.split(separator: "\n") {
            guard let marker = line.first else { continue }
            let value = String(line.dropFirst())
            switch marker {
            case "p":
                finishProcess()
                pid = Int32(value); name = nil; descriptor = nil; descriptorType = nil
                matched = false
            case "c": name = value
            case "f":
                finishDescriptor()
                descriptor = value; descriptorType = nil
            case "t": descriptorType = value
            case "n": descriptorPaths.append(value)
            default: break
            }
        }
        finishProcess()
        return result
    }

    /// 按 PID 合并常规句柄占用与 Unix socket 占用，保留顺序并去重路径。
    static func mergingWriterProcesses(_ primary: [WriterProcess], _ additional: [WriterProcess],
                                       pathLimit: Int = 3) -> [WriterProcess] {
        guard !additional.isEmpty else { return primary }
        guard !primary.isEmpty else { return additional }
        var merged = primary
        var indexByPID: [Int32: Int] = [:]
        for (index, process) in merged.enumerated() {
            indexByPID[process.pid] = index
        }
        for candidate in additional {
            if let existingIndex = indexByPID[candidate.pid] {
                let existing = merged[existingIndex]
                var combinedPaths = existing.paths
                for path in candidate.paths where combinedPaths.count < pathLimit && !combinedPaths.contains(path) {
                    combinedPaths.append(path)
                }
                let resolvedName = existing.name.isEmpty ? candidate.name : existing.name
                merged[existingIndex] = WriterProcess(
                    pid: existing.pid,
                    name: resolvedName,
                    paths: combinedPaths,
                    parentPID: existing.parentPID ?? candidate.parentPID,
                    parentName: existing.parentName ?? candidate.parentName,
                    parentIsApplication: existing.parentIsApplication || candidate.parentIsApplication,
                    startTime: existing.startTime ?? candidate.startTime
                )
            } else {
                indexByPID[candidate.pid] = merged.count
                merged.append(candidate)
            }
        }
        return merged
    }

    /// `lsof` 输出 POSIX 真实路径（如 `/private/tmp/...`），而 `URL.standardizedFileURL`
    /// 会把 `/private/tmp` 归一化成 `/tmp`。过滤目标路径时同时保留全部等价前缀。
    private static func equivalentFilterRoots(for rootPath: String) -> [String] {
        let url = URL(fileURLWithPath: rootPath)
        var roots: [String] = []
        func append(_ candidate: String) {
            var trimmed = candidate
            while trimmed.count > 1 && trimmed.hasSuffix("/") {
                trimmed.removeLast()
            }
            if !trimmed.isEmpty, !roots.contains(trimmed) {
                roots.append(trimmed)
            }
        }
        append(rootPath)
        for path in DiskUtility.equivalentPaths(for: url) {
            append(path)
        }
        for prefix in ["/tmp", "/var", "/etc"] {
            let snapshot = roots
            for path in snapshot {
                if path == prefix || path.hasPrefix(prefix + "/") {
                    append("/private" + path)
                } else if path == "/private" + prefix || path.hasPrefix("/private" + prefix + "/") {
                    append(String(path.dropFirst("/private".count)))
                }
            }
        }
        // macOS firmlinks `/Users`, `/Applications`, `/private/var`, etc. onto
        // `/System/Volumes/Data`. `lsof +f -- /System/Volumes/Data` may report
        // either spelling depending on how the process opened the path.
        let dataVolumePrefix = "/System/Volumes/Data"
        let current = roots
        for path in current {
            if path == dataVolumePrefix {
                append("/")
            } else if path.hasPrefix(dataVolumePrefix + "/") {
                append(String(path.dropFirst(dataVolumePrefix.count)))
            } else if path.hasPrefix("/"), path != "/",
                      !path.hasPrefix("/Volumes/"), path != "/Volumes",
                      !path.hasPrefix("/System/Volumes/") {
                append(dataVolumePrefix + path)
            }
        }
        return roots
    }

    /// Legacy symlinks predate the index. A managed ancestor still blocks child
    /// operations; ordinary system path aliases are not treated as migrations.
    func requireNoManagedFileSystemAncestor(at url: URL) throws {
        var parent = url.deletingLastPathComponent()
        while parent.path != "/" {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: parent.path)) != nil {
                let target = parent.resolvingSymlinksInPath()
                let marker = target.appendingPathComponent(".appports-link-metadata.plist")
                if FileManager.default.fileExists(atPath: marker.path) { throw Failure.conflict(parent.path) }
            }
            parent.deleteLastPathComponent()
        }
    }

    /// A home alias and the tool directory's own entry have separate policies.
    /// Walk the literal parents from home outward to find the first redirection.
    static func redirectedAncestor(of url: URL, below home: URL,
                                   isMountPoint: (URL) -> Bool) -> RedirectedAncestor? {
        var parent = home.standardizedFileURL
        let homeComponents = parent.pathComponents
        let parentComponents = url.standardizedFileURL.deletingLastPathComponent().pathComponents
        guard parentComponents.starts(with: homeComponents) else { return nil }

        for component in parentComponents.dropFirst(homeComponents.count) {
            parent.appendPathComponent(component, isDirectory: true)
            if let kind = redirectionKind(at: parent, isMountPoint: isMountPoint) {
                return RedirectedAncestor(url: parent, kind: kind)
            }
        }
        return nil
    }

    func requireToolDirectoryParent(at url: URL, sourceType: DataDirType?,
                                    isMountPoint: (URL) -> Bool = { DiskUtility.isMountPoint($0) }) throws {
        guard sourceType == .dotFolder else { return }
        if DataDirScanner.usageOnlyToolFolders.contains(where: {
            homeDirectory.appendingPathComponent($0.relativePath).standardizedFileURL.path == url.standardizedFileURL.path
        }) { throw Failure.protectedPath(url.path) }
        guard let ancestor = Self.redirectedAncestor(of: url, below: homeDirectory, isMountPoint: isMountPoint) else { return }
        throw Failure.toolDirectoryParent(ancestor.localizedReason(relativeTo: homeDirectory))
    }

    private static func redirectionKind(at url: URL, isMountPoint: (URL) -> Bool) -> RedirectedAncestor.Kind? {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil { return .symbolicLink }
        return isMountPoint(url) ? .mountPoint : nil
    }

    /// Restore copies must land on local storage, never through a migrated parent.
    /// Check again before switching because a parent may change while copying.
    func requireLocalRestoreParent(at url: URL,
                                   isMountPoint: (URL) -> Bool = { DiskUtility.isMountPoint($0) }) throws {
        try requireNoManagedFileSystemAncestor(at: url)
        let fileManager = FileManager.default
        var nearest = url.deletingLastPathComponent()
        while !fileManager.fileExists(atPath: nearest.path), nearest.path != "/" { nearest.deleteLastPathComponent() }
        nearest.removeAllCachedResourceValues()
        if try nearest.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal == false {
            throw Failure.conflict(nearest.path)
        }
        var parent = url.deletingLastPathComponent()
        while parent.path != "/", parent.path != homeDirectory.standardizedFileURL.path {
            if Self.redirectionKind(at: parent, isMountPoint: isMountPoint) != nil {
                throw Failure.conflict(parent.path)
            }
            parent.deleteLastPathComponent()
        }
    }

    func requireNoManagedDescendants(at url: URL) throws {
        var root = stat()
        guard lstat(url.path, &root) == 0 else {
            if errno == ENOENT { return }
            if errno == EACCES || errno == EPERM { throw Failure.accessDenied(url.path) }
            throw Failure.inspection(url.path)
        }
        guard root.st_mode & S_IFMT == S_IFDIR else { return }
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
            errorHandler: { _, error in enumerationError = error; return false }) else { throw Failure.inspection(url.path) }
        for case let child as URL in enumerator {
            var info = stat()
            guard lstat(child.path, &info) == 0 else {
                if errno == EACCES || errno == EPERM { throw Failure.accessDenied(child.path) }
                throw Failure.inspection(child.path)
            }
            guard info.st_dev == root.st_dev else { throw Failure.conflict(child.path) }
            if info.st_mode & S_IFMT == S_IFLNK {
                enumerator.skipDescendants()
                let target = child.resolvingSymlinksInPath().standardizedFileURL
                let sidecar = target.deletingLastPathComponent()
                    .appendingPathComponent(".\(target.lastPathComponent).appports-link-metadata.plist")
                let markers = [
                    target.appendingPathComponent(".appports-link-metadata.plist"),
                    sidecar,
                    URL(fileURLWithPath: target.path + ".appports-link-metadata.plist")
                ]
                if markers.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                    throw Failure.conflict(child.path)
                }
            }
        }
        if let enumerationError { throw enumerationError }
    }
}
