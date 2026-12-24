import Foundation
import Testing
@testable import AppPorts

@Suite("Data operation execution safety")
struct DataOperationSafetyTests {
    @Test("Large directory inspections have a longer budget; individual files keep the short budget",
          arguments: [true, false])
    func inspectionBudget(directory: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("Business")
        if directory {
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        } else {
            try Data("unchanged".utf8).write(to: source)
        }
        let runner = InspectionRunner(expectedPath: source.path, directory: directory,
            result: .init(status: 1, standardOutput: Data(), standardError: Data(), timedOut: false))
        try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: runner)
            .requireNoKnownWriters(at: source)
    }

    @Test("Incomplete inspections fail closed with distinct timeout and permission errors",
          arguments: ["timeout", "timeoutWithPartialOutput", "permission", "status", "diagnostic", "writer"])
    func inspectionFailures(scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("Business")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let file = source.appendingPathComponent("data")
        try Data("unchanged".utf8).write(to: file)
        let timedOut = scenario.hasPrefix("timeout")
        let output = scenario == "timeoutWithPartialOutput" ? "p987\ncReader\nf3\nar\n"
            : scenario == "writer" ? "p987\ncWriter\nf3\naw\nn\(source.path)/data\n" : ""
        let diagnostic = scenario == "permission" ? "lsof: Operation not permitted\n"
            : scenario == "diagnostic" ? "lsof: incomplete inspection\n" : ""
        let runner = InspectionRunner(expectedPath: source.path, directory: true,
            result: .init(status: scenario == "status" ? 2 : 0,
                standardOutput: Data(output.utf8), standardError: Data(diagnostic.utf8), timedOut: timedOut))
        do {
            try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: runner)
                .requireNoKnownWriters(at: source)
            Issue.record("An incomplete inspection or known writer must block the operation")
        } catch let failure as DataOperationSafety.Failure {
            switch failure {
            case .inspectionTimedOut(let path):
                #expect(timedOut)
                #expect(path == source.path)
                #expect(failure.localizedDescription != DataOperationSafety.Failure.inspection(path).localizedDescription)
            case .accessDenied(let path):
                #expect(scenario == "permission")
                #expect(path == source.path)
            case .inspection(let path):
                #expect(["status", "diagnostic"].contains(scenario))
                #expect(path == source.path)
            case .writers(let path, let processes):
                #expect(scenario == "writer")
                #expect(path == source.path)
                #expect(processes.map(\.displayName) == ["Writer (987)"])
            default: Issue.record("Unexpected inspection failure: \(failure)")
            }
        }
        #expect(try Data(contentsOf: file) == Data("unchanged".utf8))
    }

    @Test("Excluded volume system artifacts allow writer inspection while non-excluded or traversed warnings still fail")
    func excludedVolumeArtifactDiagnostics() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("Mounted(App)")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let canonical = source.resolvingSymlinksInPath().standardizedFileURL.path
        let safeWarnings = [
            "lsof: WARNING: can't opendir(\(canonical)/.TemporaryItems): Permission denied",
            "lsof: WARNING: can't opendir(\(canonical)/.Trashes/501): Operation not permitted"
        ].joined(separator: "\n") + "\n"
        let safeRunner = InspectionRunner(expectedPath: source.path, directory: true,
            result: .init(status: 1, standardOutput: Data(), standardError: Data(safeWarnings.utf8), timedOut: false))
        // Excluded entries on a mounted root are ignored, while empty exclusions still fail closed.
        try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: safeRunner)
            .requireNoKnownWriters(at: source, excludingRootEntries: ContainerVolumeMigrator.volumeSystemArtifacts)
        await #expect(throws: DataOperationSafety.Failure.self) {
            try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: safeRunner)
                .requireNoKnownWriters(at: source)
        }

        // Non-excluded child warnings must report the failing child path rather than the root.
        let childPath = "\(canonical)/Business/private"
        let childWarning = "lsof: WARNING: can't opendir(\(childPath)): Permission denied\n"
        let childRunner = InspectionRunner(expectedPath: source.path, directory: true,
            result: .init(status: 1, standardOutput: Data(), standardError: Data(childWarning.utf8), timedOut: false))
        do {
            try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: childRunner)
                .requireNoKnownWriters(at: source, excludingRootEntries: ContainerVolumeMigrator.volumeSystemArtifacts)
            Issue.record("A non-excluded child permission warning must fail")
        } catch DataOperationSafety.Failure.accessDenied(let path) {
            #expect(path == childPath)
        }

        // Path traversal out of an excluded root entry must never be ignored.
        let traversalWarning = "lsof: WARNING: can't opendir(\(canonical)/.TemporaryItems/../secret): Permission denied\n"
        let traversalRunner = InspectionRunner(expectedPath: source.path, directory: true,
            result: .init(status: 1, standardOutput: Data(), standardError: Data(traversalWarning.utf8), timedOut: false))
        do {
            try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: traversalRunner)
                .requireNoKnownWriters(at: source, excludingRootEntries: ContainerVolumeMigrator.volumeSystemArtifacts)
            Issue.record("Path traversal must not match excluded root entries")
        } catch DataOperationSafety.Failure.accessDenied(let path) {
            #expect(path == "\(canonical)/.TemporaryItems/../secret")
        }
    }

    @Test("Real lsof snapshot still catches a live writer when a 0311 .TemporaryItems sibling exists")
    @MainActor
    func realLsofWithProtectedTemporaryItems() async throws {
        guard geteuid() != 0 else { return }
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("MountedVolume")
        let tempItems = source.appendingPathComponent(".TemporaryItems")
        try FileManager.default.createDirectory(at: tempItems, withIntermediateDirectories: true)
        defer { _ = chmod(tempItems.path, 0o700) }
        let file = source.appendingPathComponent("data")
        try Data("unchanged".utf8).write(to: file)
        #expect(chmod(tempItems.path, 0o311) == 0)

        let safety = DataOperationSafety(homeDirectory: fixture.home, store: fixture.store)
        // 快照探测不遍历目录树，因此不会读取权限为 0311 的子孙目录；
        // 这不影响稍后对真实打开句柄的拦截。
        try await safety.requireNoKnownWriters(at: source)

        let child = Process()
        let input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "exec 9<> \"$1\"; printf READY; read response", "writer", file.path]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            try? input.fileHandleForWriting.write(contentsOf: Data("done\n".utf8))
            try? input.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        #expect(output.fileHandleForReading.readData(ofLength: 5) == Data("READY".utf8))
        do {
            try await safety.requireNoKnownWriters(at: source,
                excludingRootEntries: ContainerVolumeMigrator.volumeSystemArtifacts)
            Issue.record("Live writer must still be blocked when .TemporaryItems is excluded")
        } catch DataOperationSafety.Failure.writers(let path, let processes) {
            #expect(path == source.path)
            #expect(!processes.isEmpty)
        }
        try? input.fileHandleForWriting.write(contentsOf: Data("done\n".utf8))
        try? input.fileHandleForWriting.close()
        child.waitUntilExit()

        try await safety.requireNoKnownWriters(at: source,
            excludingRootEntries: ContainerVolumeMigrator.volumeSystemArtifacts)
    }

    private struct InspectionRunner: ShellCommandRunning {
        let expectedPath: String
        let directory: Bool
        let result: ShellCommandResult

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            #expect(executable == "/usr/sbin/lsof")
            if arguments == ["-nP", "-U", "-F", "pcftan"] {
                #expect(directory)
                #expect(timeout == 30)
                return .init(status: 1, standardOutput: Data(), standardError: Data(), timedOut: false)
            }
            let expectedSelection: [String]
            if directory {
                if let mountPoint = DiskUtility.mountedVolumePath(containing: URL(fileURLWithPath: expectedPath)) {
                    expectedSelection = ["+f", "--", mountPoint]
                } else {
                    expectedSelection = []
                }
            } else {
                expectedSelection = ["--", expectedPath]
            }
            #expect(arguments == ["-nP", "-F", "pcfan"] + expectedSelection)
            #expect(timeout == 30)
            return result
        }
    }

    @Test("Read-only descriptors do not count as writers; writable and unknown descriptors do", arguments: [
        ("p987\ncIndexer\nf3\nar\n", false),
        ("p987\ncReader\nfcwd\na \nf3\nar\n", false),
        ("p987\ncWriter\nf3\nar\nf4\nau\n", true),
        ("p987\ncWriter\nf3\naw\n", true),
        ("p987\ncUnknown\nf3\n", true),
        ("p987\n", true)
    ])
    func descriptorAccess(value: (String, Bool)) {
        #expect(!DataOperationSafety.writingProcesses(in: value.0, ownPID: 123).isEmpty == value.1)
        #expect(DataOperationSafety.writingProcesses(in: value.0, ownPID: 987).isEmpty)
    }

    private struct WriterProbeRunner: ShellCommandRunning {
        let expectedPath: String
        let output: String
        var unixOutput: String = ""
        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            // 探测之后还会补父进程信息，这一路走 ps，不属于本用例的断言范围。
            if executable == "/bin/ps" {
                return ShellCommandResult(status: 1, standardOutput: Data(),
                                          standardError: Data(), timedOut: false)
            }
            #expect(executable == "/usr/sbin/lsof")
            if arguments == ["-nP", "-U", "-F", "pcftan"] {
                #expect(timeout == 30)
                return ShellCommandResult(status: unixOutput.isEmpty ? 1 : 0,
                                          standardOutput: Data(unixOutput.utf8),
                                          standardError: Data(),
                                          timedOut: false)
            }
            // 探测必须带 n 字段，否则拿不到路径，也就没法按目标目录过滤；
            // 普通目录优先按所在卷 `+f -- <mountPoint>` 限定范围，避免扫描无关挂载点。
            let expectedSelection: [String]
            if let mountPoint = DiskUtility.mountedVolumePath(containing: URL(fileURLWithPath: expectedPath)) {
                expectedSelection = ["+f", "--", mountPoint]
            } else {
                expectedSelection = []
            }
            #expect(arguments == ["-nP", "-F", "pcfan"] + expectedSelection)
            return ShellCommandResult(status: 0,
                                      standardOutput: Data(output.utf8),
                                      standardError: Data(),
                                      timedOut: false)
        }
    }

    @Test("探测接口带 n 字段，并且只报告目标目录下的写入者")
    func detectWriterProcessesIntegration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WriterProbe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let output = """
        p4242
        cEditor
        f7
        aw
        n\(root.path)/cache.db
        p5151
        cUnrelated
        f7
        aw
        n/tmp/elsewhere.bin
        """
        let safety = DataOperationSafety(
            runner: WriterProbeRunner(expectedPath: root.path, output: output))
        let writers = try await safety.detectWriterProcesses(at: root)
        #expect(writers.map(\.pid) == [4242])
        #expect(writers.first?.name == "Editor")
    }

    @Test("目录占用探测使用一次快照，忽略目录外句柄与无关警告")
    func directorySnapshotFiltersOutsidePaths() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WriterSnapshot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let output = """
        p4242
        cEditor
        f7
        aw
        n\(root.path)/inside.bin
        p5151
        cOther
        f7
        aw
        n/tmp/outside.bin
        """
        struct SnapshotRunner: ShellCommandRunning {
            let rootPath: String
            let output: String
            func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
                if executable == "/bin/ps" {
                    return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data(), timedOut: false)
                }
                #expect(executable == "/usr/sbin/lsof")
                if arguments == ["-nP", "-U", "-F", "pcftan"] {
                    return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data(), timedOut: false)
                }
                let expectedSelection: [String]
                if let mountPoint = DiskUtility.mountedVolumePath(containing: URL(fileURLWithPath: rootPath)) {
                    expectedSelection = ["+f", "--", mountPoint]
                } else {
                    expectedSelection = []
                }
                #expect(arguments == ["-nP", "-F", "pcfan"] + expectedSelection)
                #expect(timeout == 30)
                let warning = "lsof: WARNING: can\u{27}t stat(/private/var/other): Permission denied\n"
                return ShellCommandResult(status: 0, standardOutput: Data(output.utf8),
                                          standardError: Data(warning.utf8), timedOut: false)
            }
        }
        let safety = DataOperationSafety(runner: SnapshotRunner(rootPath: root.path, output: output))
        let writers = try await safety.detectWriterProcesses(at: root)
        #expect(writers.map(\.pid) == [4242])
        do {
            try await safety.requireNoKnownWriters(at: root)
            Issue.record("目录内写入者必须被拦截")
        } catch DataOperationSafety.Failure.writers(let path, let processes) {
            #expect(path == root.path)
            #expect(processes.map(\.pid) == [4242])
        }
    }

    @Test("按目录过滤快照时识别 /System/Volumes/Data firmlink 等价路径，无描述符异常输出仍保守拦截")
    func filteredSnapshotMatchesDataVolumeFirmlinkAndFailsClosedOnTruncatedProcess() {
        let output = """
        p2020
        cFirmlinkWriter
        f7
        aw
        n/System/Volumes/Data/Users/alice/Project/data.bin
        p3030
        cUnrelated
        f7
        aw
        n/System/Volumes/Data/Users/alice/Other/data.bin
        """
        let matchedFromLogical = DataOperationSafety.writerProcesses(
            in: output, ownPID: 123, under: "/Users/alice/Project"
        )
        #expect(matchedFromLogical.map(\.pid) == [2020])

        let logicalOutput = """
        p4040
        cLogicalWriter
        f8
        aw
        n/Users/alice/Project/db.sqlite
        """
        let matchedFromDataVolume = DataOperationSafety.writerProcesses(
            in: logicalOutput, ownPID: 123, under: "/System/Volumes/Data/Users/alice/Project"
        )
        #expect(matchedFromDataVolume.map(\.pid) == [4040])

        // 缺少 f 描述符行的异常/截断进程记录保持保守失败关闭，避免漏报占用者。
        let truncated = DataOperationSafety.writerProcesses(in: "p1010\n", ownPID: 123, under: "/Users/alice/Project")
        #expect(truncated.map(\.pid) == [1010])
    }

    @Test("探测接口排除卷根系统目录警告后仍可返回正常结果或真实写入者")
    func detectWriterProcessesExcludesVolumeArtifacts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WriterProbeArtifacts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL.path
        let warning = "lsof: WARNING: can't opendir(\(canonical)/.TemporaryItems): Permission denied\n"
        struct ArtifactRunner: ShellCommandRunning {
            let stdout: String
            let stderr: String
            func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
                if executable == "/bin/ps" {
                    return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data(), timedOut: false)
                }
                return ShellCommandResult(status: 1, standardOutput: Data(stdout.utf8),
                                          standardError: Data(stderr.utf8), timedOut: false)
            }
        }
        let safety = DataOperationSafety(runner: ArtifactRunner(stdout: "", stderr: warning))
        let writers = try await safety.detectWriterProcesses(
            at: root,
            excludingRootEntries: ContainerVolumeMigrator.volumeSystemArtifacts
        )
        #expect(writers.isEmpty)
        await #expect(throws: DataOperationSafety.Failure.self) {
            _ = try await safety.detectWriterProcesses(at: root)
        }
    }

    /// 返回固定进程表的 `ps`，避免用例依赖真实进程状态。
    private struct ProcessTableRunner: ShellCommandRunning {
        let output: String
        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            #expect(executable == "/bin/ps")
            #expect(arguments == ["-axo", "pid=,ppid=,comm="])
            return ShellCommandResult(status: 0, standardOutput: Data(output.utf8),
                                      standardError: Data(), timedOut: false)
        }
    }

    @Test("父进程名取父进程自己的命令，不是写入者的")
    func parentInfoUsesParentCommand() async {
        // 写入者 901 由 OpenCode 拉起，两者可执行文件名不同。
        // 旧实现会把写入者自己的命令当成父进程名，界面就会出现
        // 「退出 opencode-cli」却向 OpenCode 发退出请求。
        let table = """
            900     1 /Applications/OpenCode.app/Contents/MacOS/OpenCode
            901   900 /Applications/OpenCode.app/Contents/Resources/opencode-cli
            """
        let processes = await DataOperationSafety.addingParentInfo(
            to: [WriterProcess(pid: 901, name: "opencode-cli", paths: [])],
            runner: ProcessTableRunner(output: table)
        )
        #expect(processes.count == 1)
        #expect(processes.first?.parentPID == 900)
        #expect(processes.first?.parentName == "OpenCode")
    }

    @Test("直接由 launchd 拉起的进程不算受其他进程管理")
    func parentInfoIgnoresLaunchd() async {
        let table = """
            901     1 /usr/bin/some-daemon
            """
        let processes = await DataOperationSafety.addingParentInfo(
            to: [WriterProcess(pid: 901, name: "some-daemon", paths: [])],
            runner: ProcessTableRunner(output: table)
        )
        #expect(processes.first?.parentPID == 1)
        #expect(processes.first?.parentName == nil)
        #expect(processes.first?.isManagedByAnotherProcess == false)
    }

    @Test("从可执行路径取出应用名")
    func friendlyNameExtraction() {
        #expect(DataOperationSafety.friendlyExecutableName(
            "/Applications/OpenCode.app/Contents/MacOS/OpenCode") == "OpenCode")
        #expect(DataOperationSafety.friendlyExecutableName("/usr/sbin/lsof") == "lsof")
    }

    @Test("被应用拉起的进程会被标记为受其他进程管理")
    func managedFlag() {
        var process = WriterProcess(pid: 42, name: "child", paths: [])
        #expect(!process.isManagedByAnotherProcess)
        process.parentPID = 100
        process.parentName = "OpenCode"
        #expect(process.isManagedByAnotherProcess)
        // PID 1 是 launchd，不构成「需要退出某个应用」的场景。
        process.parentPID = 1
        #expect(!process.isManagedByAnotherProcess)
    }

    @Test("结束自己启动的进程，并且不会报告存活")
    func terminateStopsProcess() async throws {
        let target = Process()
        target.executableURL = URL(fileURLWithPath: "/bin/sleep")
        target.arguments = ["30"]
        try target.run()
        let pid = target.processIdentifier
        let survivors = await DataOperationSafety.terminate(processes: [
            WriterProcess(pid: pid, name: "sleep", paths: [])
        ])
        #expect(survivors.isEmpty)
        #expect(kill(pid, 0) != 0)
    }

    @Test("进程启动时刻用于确认 PID 没有被复用")
    func processStartTimesParsed() async {
        // 占用窗口可能停很久：原进程退出后 macOS 会把同一 PID 分给新进程，
        // 只按 PID 发信号会打到无关进程。启动时刻就是辨认依据。
        struct StartTimeRunner: ShellCommandRunning {
            func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
                #expect(executable == "/bin/ps")
                #expect(arguments == ["-p", "901,902", "-o", "pid=,lstart="])
                let output = """
                    901 Thu Dec  3 10:00:00 2026
                    902 Thu Dec  3 10:05:30 2026
                    """
                return ShellCommandResult(status: 0, standardOutput: Data(output.utf8),
                                          standardError: Data(), timedOut: false)
            }
        }
        let times = await DataOperationSafety.processStartTimes(for: [901, 902], runner: StartTimeRunner())
        #expect(times[901] == "Thu Dec  3 10:00:00 2026")
        #expect(times[902] == "Thu Dec  3 10:05:30 2026")
    }

    @Test("空进程列表不查询 ps")
    func processStartTimesEmpty() async {
        let times = await DataOperationSafety.processStartTimes(for: [])
        #expect(times.isEmpty)
    }

    @Test("结构化解析保留 pid，并按目标路径过滤掉同一卷里的其它目录")
    func writerProcessesStructure() {
        // 目标目录下的写入者：保留
        let inside = "p4242\ncEditor\nf7\naw\nn/Users/me/.tool/cache.db\n"
        let kept = DataOperationSafety.writerProcesses(in: inside, ownPID: 1, under: "/Users/me/.tool")
        #expect(kept.map(\.pid) == [4242])
        #expect(kept.first?.paths == ["/Users/me/.tool/cache.db"])

        // 同一卷、不同目录的写入者：+f 模式下会出现在输出里，必须过滤掉
        let outside = "p5151\ncOther\nf7\naw\nn/Users/me/other/file.bin\n"
        #expect(DataOperationSafety.writerProcesses(in: outside, ownPID: 1, under: "/Users/me/.tool").isEmpty)

        // 只读句柄不构成占用
        let readOnly = "p6262\ncReader\nf7\nar\nn/Users/me/.tool/data.bin\n"
        #expect(DataOperationSafety.writerProcesses(in: readOnly, ownPID: 1, under: "/Users/me/.tool").isEmpty)

        // 不过滤时保留全部，且路径最多三条
        let many = "p7373\ncBulk\nf1\naw\nn/a\nf2\naw\nn/b\nf3\naw\nn/c\nf4\naw\nn/d\n"
        #expect(DataOperationSafety.writerProcesses(in: many, ownPID: 1, pathLimit: 3).first?.paths.count == 3)
    }

    private static let locked = ["", "Data", "Data/Documents", "Data/Library", "Data/Library/Application Scripts",
        "Data/Library/Application Support", "Data/Library/Caches", "Data/Library/Images", "Data/Library/Logs",
        "Data/Library/Preferences", "Data/Library/Saved Application State", "Data/SystemData", "Data/tmp"]

    @Test("Every structural node is blocked at both mount entrypoints, independently of item flags",
          arguments: locked, ["migrate", "mount"])
    func protectedEntryPoints(path: String, operation: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("Library/Containers/test.synthetic").appendingPathComponent(path)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let runner = FakeDiskCommandRunner(onlineVolumes: ["SYNTHETIC"])
        let migrator = ContainerVolumeMigrator(disk: DiskUtility(runner: runner), store: fixture.store,
            stagingMountRootURL: fixture.root.appendingPathComponent("staging"), synchronizeAgent: { _ in },
            homeDirectory: fixture.home, safetyRunner: NoWriters())
        await #expect(throws: DataOperationSafety.Failure.self) {
            if operation == "mount" {
                try await migrator.mount(record: fixture.record(source))
            } else {
                let item = DataDirItem(name: "Synthetic", path: source, type: .containers,
                    priority: .recommended, description: "", isMigratable: true)
                try await migrator.migrate(item: item, externalRootURL: fixture.root.appendingPathComponent("External"),
                    appName: "Synthetic", bundleIdentifier: "test.synthetic", progressHandler: nil)
            }
        }
        #expect(runner.calls.isEmpty)
        #expect(try fixture.store.transfers().isEmpty)
    }

    @Test("Existing child/parent/offline records block a new overlapping migration",
          arguments: ["same", "parent", "child", "alias"])
    func historicalOverlap(relationship: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("Library/Containers/test.synthetic/Data/Documents/Business")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let recorded: URL
        switch relationship {
        case "parent": recorded = source.deletingLastPathComponent()
        case "child": recorded = source.appendingPathComponent("Offline")
        case "alias":
            let alias = fixture.root.appendingPathComponent("Alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source.deletingLastPathComponent())
            recorded = alias.appendingPathComponent(source.lastPathComponent)
        default: recorded = source
        }
        try fixture.store.upsert(fixture.record(recorded))
        let safety = DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: NoWriters())
        await #expect(throws: DataOperationSafety.Failure.self) { try await safety.requireNewMigration(at: source) }
    }

    @Test("A similarly named sibling is independent and structural children remain eligible")
    func siblingAndStructuralChild() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("Library/Containers/test.synthetic/Data/tmp/Business")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try fixture.store.upsert(fixture.record(source.appendingPathExtension("old")))
        try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: NoWriters())
            .requireNewMigration(at: source)
    }

    @Test("Corrupt history cannot authorize new filesystem work")
    func corruptStoreFailsClosed() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try Data("not a plist".utf8).write(to: fixture.root.appendingPathComponent("records.plist"))
        await #expect(throws: (any Error).self) {
            try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: NoWriters())
                .requireNewMigration(at: fixture.home.appendingPathComponent("Business"))
        }
    }

    @Test("A legacy managed symlink descendant blocks moving its parent")
    func managedChildLink() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("Business")
        let external = fixture.root.appendingPathComponent("External")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try Data("marker".utf8).write(to: external.appendingPathComponent(".appports-link-metadata.plist"))
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("child"), withDestinationURL: external)
        await #expect(throws: DataOperationSafety.Failure.self) {
            try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store, runner: NoWriters())
                .requireNewMigration(at: source)
        }
    }

    @Test("An identifiable process holding a selected file blocks the operation")
    @MainActor // Keep Process launch and deferred wait on the same thread across await.
    func realHeldWriterIsDetected() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("Business")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let file = source.appendingPathComponent("data")
        try Data("unchanged".utf8).write(to: file)
        let child = Process()
        let input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "exec 9<> \"$1\"; printf READY; read response", "writer", file.path]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            try? input.fileHandleForWriting.write(contentsOf: Data("done\n".utf8))
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        #expect(output.fileHandleForReading.readData(ofLength: 5) == Data("READY".utf8))
        await #expect(throws: DataOperationSafety.Failure.self) {
            try await DataOperationSafety(homeDirectory: fixture.home, store: fixture.store)
                .requireNoKnownWriters(at: source)
        }
        #expect(try Data(contentsOf: file) == Data("unchanged".utf8))
    }

    @Test("Volume reference mode detects executable, cwd, rtd, and read-only handles while writersOnly skips them")
    func volumeReferenceModeDetectsReadOnlyAndExecutionHandles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("VolumeHolders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let lsofOutput = [
            "p89233", "cnode", "ftxt", "a ", "n\(root.path)/node/bin/node",
            "p89234", "cshell", "fcwd", "a ", "n\(root.path)",
            "p89235", "cchrooted", "frtd", "a ", "n\(root.path)",
            "p89236", "creader", "f3", "ar", "n\(root.path)/data.sqlite",
        ].joined(separator: "\n")

        #expect(DataOperationSafety.writerProcesses(in: lsofOutput, ownPID: 1, under: root.path, mode: .writersOnly).isEmpty)
        let holders = DataOperationSafety.writerProcesses(in: lsofOutput, ownPID: 1, under: root.path, mode: .anyVolumeReference)
        #expect(holders.map(\.pid) == [89233, 89234, 89235, 89236])

        let safety = DataOperationSafety(runner: WriterProbeRunner(expectedPath: root.path, output: lsofOutput))
        let detected = try await safety.detectWriterProcesses(at: root, mode: .anyVolumeReference)
        #expect(detected.map(\.pid) == [89233, 89234, 89235, 89236])

        struct SimpleLsofRunner: ShellCommandRunning {
            let stdout: String
            func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
                ShellCommandResult(status: 0, standardOutput: Data(stdout.utf8), standardError: Data(), timedOut: false)
            }
        }
        let strictSafety = DataOperationSafety(runner: SimpleLsofRunner(stdout: lsofOutput))
        try await strictSafety.requireNoKnownWriters(at: root, mode: .writersOnly)
        do {
            try await strictSafety.requireNoKnownWriters(at: root, mode: .anyVolumeReference)
            Issue.record("anyVolumeReference must reject txt/cwd/rtd/read-only holders")
        } catch DataOperationSafety.Failure.volumeHolders(let path, let processes) {
            #expect(path == root.path)
            #expect(processes.map(\.pid) == [89233, 89234, 89235, 89236])
        }
    }

    @Test("Real child holding a read-only file is allowed for writersOnly and blocked for anyVolumeReference")
    @MainActor
    func realHeldReadOnlyFileBlockedOnlyForVolumeReference() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.home.appendingPathComponent("MountedData")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let file = source.appendingPathComponent("readonly.bin")
        try Data("readonly".utf8).write(to: file)

        let child = Process()
        let input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "exec 8< \"$1\"; printf READY; read response", "reader", file.path]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            try? input.fileHandleForWriting.write(contentsOf: Data("done\n".utf8))
            try? input.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        #expect(output.fileHandleForReading.readData(ofLength: 5) == Data("READY".utf8))

        let safety = DataOperationSafety(homeDirectory: fixture.home, store: fixture.store)
        try await safety.requireNoKnownWriters(at: source, mode: .writersOnly)
        do {
            try await safety.requireNoKnownWriters(at: source, mode: .anyVolumeReference)
            Issue.record("Read-only descriptor must still block volume unmount/restore")
        } catch DataOperationSafety.Failure.volumeHolders(let path, let processes) {
            #expect(path == source.path)
            #expect(processes.contains(where: { $0.pid == child.processIdentifier }))
        }
    }

    @Test("Multi-process app parent info walks up to the outermost .app main process")
    func parentInfoWalksUpOutermostAppBundle() async {
        let table = """
            89033     1 /Volumes/hano/appdisks/AppPorts.noindex/WorkBuddy.app/Contents/MacOS/Electron
            89115 89033 /Volumes/hano/appdisks/AppPorts.noindex/WorkBuddy.app/Contents/MacOS/Electron
            89233 89115 /Users/wangheng/.workbuddy/binaries/node/versions/22.22.2-6/bin/node
            90001     1 /Applications/Antigravity.app/Contents/MacOS/Antigravity
            90010 90001 /Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper.app/Contents/MacOS/Antigravity Helper
            90020 90010 /Applications/Antigravity.app/Contents/Resources/bin/language_server
            91000     1 /bin/zsh
            91010 91000 /usr/bin/python3
            """
        let processes = await DataOperationSafety.addingParentInfo(
            to: [
                WriterProcess(pid: 89233, name: "node", paths: []),
                WriterProcess(pid: 90020, name: "language_server", paths: []),
                WriterProcess(pid: 91010, name: "python3", paths: []),
            ],
            runner: ProcessTableRunner(output: table)
        )
        #expect(processes.count == 3)
        #expect(processes[0].parentPID == 89033)
        #expect(processes[0].parentName == "WorkBuddy")
        #expect(processes[0].parentIsApplication)
        #expect(processes[1].parentPID == 90001)
        #expect(processes[1].parentName == "Antigravity")
        #expect(processes[1].parentIsApplication)
        #expect(processes[2].parentPID == 91000)
        #expect(processes[2].parentName == "zsh")
        #expect(!processes[2].parentIsApplication)
    }

    @Test("writerProcesses matches macOS /tmp and /private/tmp aliases without leaking unrelated directories")
    func writerProcessesMatchesPrivatePrefixAliases() {
        let lsofOutput = [
            "p25011", "cbash", "f8", "ar", "n/private/tmp/appports-alias-fixture/sample.bin",
            "p25012", "cother", "f8", "ar", "n/private/tmp/appports-other-fixture/sample.bin",
        ].joined(separator: "\n")

        let fromAlias = DataOperationSafety.writerProcesses(
            in: lsofOutput, ownPID: 1, under: "/tmp/appports-alias-fixture", mode: .anyVolumeReference
        )
        let fromPrivate = DataOperationSafety.writerProcesses(
            in: lsofOutput, ownPID: 1, under: "/private/tmp/appports-alias-fixture", mode: .anyVolumeReference
        )
        #expect(fromAlias.map(\.pid) == [25011])
        #expect(fromPrivate.map(\.pid) == [25011])
    }

    @Test("WriterResolutionSheet exposes graceful quit for managed .app parents on first presentation")
    func writerSheetQuitCandidatesExposeAppParentsImmediately() {
        let processes = [
            WriterProcess(pid: 89233, name: "node", paths: [], parentPID: 89033, parentName: "WorkBuddy", parentIsApplication: true),
            WriterProcess(pid: 89234, name: "node", paths: [], parentPID: 89033, parentName: "WorkBuddy", parentIsApplication: true),
            WriterProcess(pid: 91010, name: "python3", paths: [], parentPID: 91000, parentName: "zsh", parentIsApplication: false),
            WriterProcess(pid: 92000, name: "daemon", paths: [], parentPID: 1, parentName: nil, parentIsApplication: false),
        ]

        #expect(WriterResolutionSheet.quitCandidateParents(in: processes, includeNonApplicationParents: false) == ["WorkBuddy"])
        #expect(WriterResolutionSheet.quitCandidateParents(in: processes, includeNonApplicationParents: true) == ["WorkBuddy", "zsh"])
        #expect(WriterResolutionSheet.parentPIDsToQuit(named: "WorkBuddy", in: processes) == [89033])
        #expect(WriterResolutionSheet.parentPIDsToQuit(named: "zsh", in: processes) == [91000])
        // 混合场景（应用子进程 + 独立后台进程）提供「一键退出全部并继续」
        #expect(!WriterResolutionSheet.prefersQuittingSingleParent(in: processes, includeNonApplicationParents: false))
        #expect(WriterResolutionSheet.needsQuitAllAction(in: processes, includeNonApplicationParents: false))
        // 纯单一 .app 子进程仍直接以「退出 WorkBuddy 并继续」为主按钮
        let appOnly = Array(processes.prefix(2))
        #expect(WriterResolutionSheet.prefersQuittingSingleParent(in: appOnly, includeNonApplicationParents: false))
        #expect(!WriterResolutionSheet.needsQuitAllAction(in: appOnly, includeNonApplicationParents: false))
        // 多 .app 父应用混合时同样启用「一键退出全部并继续」
        let multiApp = [
            WriterProcess(pid: 89233, name: "node", paths: [], parentPID: 89033, parentName: "WorkBuddy", parentIsApplication: true),
            WriterProcess(pid: 90020, name: "langsrv", paths: [], parentPID: 90001, parentName: "Antigravity", parentIsApplication: true),
        ]
        #expect(!WriterResolutionSheet.prefersQuittingSingleParent(in: multiApp, includeNonApplicationParents: false))
        #expect(WriterResolutionSheet.needsQuitAllAction(in: multiApp, includeNonApplicationParents: false))
        // 纯独立后台进程不展示父应用行，默认全选走「结束所选并继续」
        let standaloneOnly = [
            WriterProcess(pid: 92000, name: "pac-rpc", paths: [], parentPID: 1, parentName: nil, parentIsApplication: false),
        ]
        #expect(!WriterResolutionSheet.needsQuitAllAction(in: standaloneOnly, includeNonApplicationParents: false))
    }

    @Test("unixSocketProcesses parses tunix paths across aliases and merges with regular writers without duplicates")
    func unixSocketParsingAndMerging() {
        let output = [
            "p7001", "cpac-rpc", "f5", "au", "tunix", "n/private/tmp/wb-sock/.runtime/pac.sock",
            "f6", "au", "tunix", "n->0x12345678",
            "p7002", "cnode", "f3", "ar", "tREG", "n/private/tmp/wb-sock/readme.txt",
            "p7003", "cother", "f4", "au", "tunix", "n/private/tmp/other-dir/other.sock",
            "p1", "cself", "f4", "au", "tunix", "n/private/tmp/wb-sock/self.sock",
        ].joined(separator: "\n")

        let sockets = DataOperationSafety.unixSocketProcesses(in: output, ownPID: 1, under: "/tmp/wb-sock")
        #expect(sockets.map(\.pid) == [7001])
        #expect(sockets.first?.name == "pac-rpc")
        #expect(sockets.first?.paths == ["/private/tmp/wb-sock/.runtime/pac.sock"])

        let primary = [
            WriterProcess(pid: 7001, name: "pac-rpc", paths: ["/private/tmp/wb-sock/state.db"]),
            WriterProcess(pid: 7009, name: "writer", paths: ["/private/tmp/wb-sock/log.txt"]),
        ]
        let merged = DataOperationSafety.mergingWriterProcesses(primary, sockets)
        #expect(merged.map(\.pid) == [7001, 7009])
        #expect(merged[0].paths == ["/private/tmp/wb-sock/state.db", "/private/tmp/wb-sock/.runtime/pac.sock"])
    }

    @Test("Real live Unix domain socket holder is blocked and terminable; stale orphan .sock passes inspection")
    @MainActor
    func realLiveUnixSocketBlockedAndOrphanSocketAllowed() async throws {
        // Keep path well within sockaddr_un.sun_path's 104-byte limit.
        let shortRoot = URL(fileURLWithPath: "/tmp/ap-sock-\(UUID().uuidString.prefix(8))")
        let runtimeDir = shortRoot.appendingPathComponent(".runtime/pac-rpc")
        try FileManager.default.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shortRoot) }
        let sockURL = runtimeDir.appendingPathComponent("wb.sock")

        let script = """
        import os, signal, socket, sys
        path = sys.argv[1]
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.bind(path)
        s.listen(1)
        sys.stdout.write("READY\\n")
        sys.stdout.flush()
        # Intentionally leave the .sock file behind when terminated to simulate a stale socket.
        signal.pause()
        """
        let child = Process()
        let stdoutPipe = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", script, sockURL.path]
        child.standardOutput = stdoutPipe
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        let ready = stdoutPipe.fileHandleForReading.readData(ofLength: 6)
        #expect(String(data: ready, encoding: .utf8) == "READY\n")

        let safety = DataOperationSafety(homeDirectory: shortRoot.deletingLastPathComponent(),
                                         store: ContainerMountStore(fileURL: shortRoot.appendingPathComponent("records.plist")))
        let detected = try await safety.detectWriterProcesses(at: shortRoot)
        #expect(detected.contains(where: { $0.pid == child.processIdentifier }))
        #expect(detected.first(where: { $0.pid == child.processIdentifier })?.paths.contains(where: { $0.hasSuffix("wb.sock") }) == true)

        do {
            try await safety.requireNoKnownWriters(at: shortRoot, mode: .writersOnly)
            Issue.record("Live Unix domain socket holder must block writersOnly inspection")
        } catch DataOperationSafety.Failure.writers(let path, let processes) {
            #expect(path == shortRoot.path)
            #expect(processes.contains(where: { $0.pid == child.processIdentifier }))
        }
        do {
            try await safety.requireNoKnownWriters(at: shortRoot, mode: .anyVolumeReference)
            Issue.record("Live Unix domain socket holder must block anyVolumeReference inspection")
        } catch DataOperationSafety.Failure.volumeHolders(let path, let processes) {
            #expect(path == shortRoot.path)
            #expect(processes.contains(where: { $0.pid == child.processIdentifier }))
        }

        // One-click termination clears the live holder while leaving the stale .sock on disk.
        let targets = detected.filter { $0.pid == child.processIdentifier }
        let survivors = await DataOperationSafety.terminate(processes: targets)
        #expect(survivors.isEmpty)
        child.waitUntilExit()

        var staleStat = stat()
        #expect(lstat(sockURL.path, &staleStat) == 0)
        #expect((staleStat.st_mode & S_IFMT) == S_IFSOCK)

        let afterQuit = try await safety.detectWriterProcesses(at: shortRoot)
        #expect(afterQuit.isEmpty)
        try await safety.requireNoKnownWriters(at: shortRoot, mode: .writersOnly)
        try await safety.requireNoKnownWriters(at: shortRoot, mode: .anyVolumeReference)
    }

    @Test("DataOperationIssue unwraps occupiedPath from nested recovery and copy errors")
    func dataOperationIssueExtractsOccupiedPath() {
        let writerError = DataOperationSafety.Failure.writers("/Users/test/.workbuddy", [
            WriterProcess(pid: 99902, name: "pac-rpc", paths: [])
        ])
        let wrapped = ContainerVolumeMigrator.AutomaticRecoveryError.restored(operation: writerError, retainedDetails: nil)
        #expect(DataOperationIssue.occupiedPath(writerError) == "/Users/test/.workbuddy")
        #expect(DataOperationIssue.occupiedPath(wrapped) == "/Users/test/.workbuddy")
        #expect(DataOperationIssue.occupiedPath(DataDirError.copyFailed(writerError)) == "/Users/test/.workbuddy")
        #expect(DataOperationIssue.occupiedPath(DataOperationSafety.Failure.accessDenied("/tmp")) == nil)
    }

    @Test("探测时记录的启动时刻与当前不符（PID 被复用）时，terminate 绝不向新进程发信号")
    func terminateSkipsProcessWhenRecordedStartTimeDiffers() async throws {
        let innocent = Process()
        innocent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        innocent.arguments = ["30"]
        try innocent.run()
        defer {
            if innocent.isRunning { innocent.terminate() }
            innocent.waitUntilExit()
        }
        let pid = innocent.processIdentifier
        let staleRecord = WriterProcess(
            pid: pid,
            name: "old-writer",
            paths: [],
            startTime: "Mon Jan  1 00:00:00 2001"
        )
        let survivors = await DataOperationSafety.terminate(processes: [staleRecord], graceMilliseconds: 100)
        #expect(survivors.isEmpty)
        #expect(innocent.isRunning)
        #expect(kill(pid, 0) == 0)
    }

    private struct NoWriters: ShellCommandRunning {
        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            #expect(executable == "/usr/sbin/lsof")
            return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data(), timedOut: false)
        }
    }
    private final class Fixture {
        let root: URL
        let home: URL
        let store: ContainerMountStore
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("AppPortsExecutionSafety-\(UUID())")
                .resolvingSymlinksInPath()
            home = root.appendingPathComponent("Home")
            store = ContainerMountStore(fileURL: root.appendingPathComponent("records.plist"))
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        }
        func record(_ path: URL) -> ContainerMountRecord {
            .init(appName: "Synthetic", bundleIdentifier: "test.synthetic", dataDirType: DataDirType.containers.rawValue,
                  mountPointPath: path.path, volumeUUID: "SYNTHETIC", volumeName: "Synthetic", externalRootPath: root.path)
        }
        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }
}
