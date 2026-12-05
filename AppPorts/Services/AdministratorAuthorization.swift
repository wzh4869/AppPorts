import AppKit
import Darwin
import Foundation

/// Runs a one-shot administrator command via an independent `/usr/bin/osascript`
/// subprocess so authorization prompts stay off non-thread-safe `NSAppleScript`,
/// honor task cancellation, and enforce a password-wait timeout that lifts once
/// a privileged child reports it has started work.
final class AdministratorAuthorization: @unchecked Sendable {
    static let shared = AdministratorAuthorization()

    static let defaultPasswordWaitTimeout: TimeInterval = 180
    static let defaultPostAuthorizationCancelGrace: TimeInterval = 3

    struct Options: Sendable {
        /// Maximum time to wait before authorization succeeds (or for the full
        /// command when `readyMarkerURL` is nil).
        var passwordWaitTimeout: TimeInterval = AdministratorAuthorization.defaultPasswordWaitTimeout
        /// Grace window for an already-authorized child to observe `cancelMarkerURL`
        /// and exit cleanly before terminating `osascript`.
        var postAuthorizationCancelGrace: TimeInterval = AdministratorAuthorization.defaultPostAuthorizationCancelGrace
        /// When created by the privileged child, lifts `passwordWaitTimeout` so
        /// large-application verification is never killed mid-flight.
        var readyMarkerURL: URL? = nil
        /// Created by the parent if cancellation occurs after authorization starts.
        var cancelMarkerURL: URL? = nil
        /// Called at most once when `readyMarkerURL` appears.
        var onAuthorized: (@Sendable () -> Void)? = nil
        /// Optional progress file updated atomically by the privileged child.
        var progressURL: URL? = nil
        /// Called when `progressURL` changes on disk.
        var onProgress: (@Sendable (Data) -> Void)? = nil
        /// Requests a non-intrusive Dock bounce when the app is inactive.
        var requestsUserAttention: Bool = true
    }

    typealias Launcher = @Sendable (_ command: String) -> (executable: String, arguments: [String])
    typealias AttentionRequester = @Sendable () -> Void

    private let launcher: Launcher
    private let requestAttention: AttentionRequester

    init(
        launcher: @escaping Launcher = { AdministratorAuthorization.defaultLauncher(command: $0) },
        requestAttention: @escaping AttentionRequester = { AdministratorAuthorization.defaultRequestAttention() }
    ) {
        self.launcher = launcher
        self.requestAttention = requestAttention
    }

    static func defaultLauncher(command: String) -> (executable: String, arguments: [String]) {
        (
            executable: "/usr/bin/osascript",
            arguments: [
                "-e", "on run argv",
                "-e", "do shell script (item 1 of argv) with administrator privileges",
                "-e", "end run",
                "--", command
            ]
        )
    }

    static func defaultRequestAttention() {
        DispatchQueue.main.async {
            guard let app = NSApp, !app.isActive else { return }
            _ = app.requestUserAttention(.informationalRequest)
        }
    }

    func run(command: String, options: Options = Options()) throws -> ShellCommandResult {
        try checkCancellation()
        if options.requestsUserAttention {
            requestAttention()
        }

        let launch = launcher(command)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch.executable)
        process.arguments = launch.arguments
        process.standardInput = FileHandle.nullDevice

        let output = Pipe(), error = Pipe()
        process.standardOutput = output
        process.standardError = error
        let handles = [output.fileHandleForReading, error.fileHandleForReading]
        defer { handles.forEach { try? $0.close() } }
        let fds = handles.map(\.fileDescriptor)
        for fd in fds {
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        try process.run()
        try? output.fileHandleForWriting.close()
        try? error.fileHandleForWriting.close()

        var streams = [Data(), Data()]
        var ended = [false, false]
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var passwordDeadline: TimeInterval? = ProcessInfo.processInfo.systemUptime + max(0, options.passwordWaitTimeout)
        var authorized = false
        var cancellationTriggered = false
        var cancelSignaledAt: TimeInterval?
        var stoppingAt: TimeInterval?
        var timedOut = false
        var lastProgressCheckAt: TimeInterval = 0
        var lastProgressStat: (dev: dev_t, ino: ino_t, sec: Int, nsec: Int, size: off_t)?
        var lastProgressData: Data?

        func observeReadyMarker() {
            guard !authorized, let marker = options.readyMarkerURL else { return }
            var info = stat()
            guard lstat(marker.path, &info) == 0 else { return }
            authorized = true
            passwordDeadline = nil
            options.onAuthorized?()
        }

        func observeProgressFile(force: Bool = false) {
            guard let progressURL = options.progressURL, let onProgress = options.onProgress else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard force || now - lastProgressCheckAt >= 0.15 else { return }
            lastProgressCheckAt = now
            var info = stat()
            guard lstat(progressURL.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else {
                return
            }
            let currentStat = (
                dev: info.st_dev,
                ino: info.st_ino,
                sec: info.st_mtimespec.tv_sec,
                nsec: info.st_mtimespec.tv_nsec,
                size: info.st_size
            )
            if let last = lastProgressStat,
               last.dev == currentStat.dev,
               last.ino == currentStat.ino,
               last.sec == currentStat.sec,
               last.nsec == currentStat.nsec,
               last.size == currentStat.size {
                return
            }
            let fd = open(progressURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return }
            defer { close(fd) }
            let data = FileHandle(fileDescriptor: fd, closeOnDealloc: false).readData(ofLength: 16_384)
            guard !data.isEmpty else { return }
            lastProgressStat = currentStat
            guard data != lastProgressData else { return }
            lastProgressData = data
            onProgress(data)
        }

        func drainPipes() {
            for index in fds.indices where !ended[index] {
                for _ in 0..<16 {
                    let count = Darwin.read(fds[index], &buffer, buffer.count)
                    if count > 0 {
                        streams[index].append(contentsOf: buffer.prefix(count))
                    } else if count == 0 {
                        ended[index] = true
                        break
                    } else if errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
            }
        }

        while true {
            drainPipes()
            let wasAuthorized = authorized
            observeReadyMarker()
            observeProgressFile(force: !wasAuthorized && authorized)

            let now = ProcessInfo.processInfo.systemUptime
            if !cancellationTriggered, isCancelled() {
                cancellationTriggered = true
                if let cancelMarker = options.cancelMarkerURL {
                    Self.createCancelMarker(at: cancelMarker)
                }
                if !authorized || options.cancelMarkerURL == nil {
                    stoppingAt = now
                    if process.isRunning { process.terminate() }
                } else {
                    cancelSignaledAt = now
                }
            }

            if stoppingAt == nil, let cancelSignaledAt,
               now - cancelSignaledAt >= max(0, options.postAuthorizationCancelGrace) {
                stoppingAt = now
                if process.isRunning { process.terminate() }
            }

            if stoppingAt == nil, !authorized, let deadline = passwordDeadline, now >= deadline {
                timedOut = true
                stoppingAt = now
                if process.isRunning { process.terminate() }
            }

            if !process.isRunning && ended.allSatisfy({ $0 }) { break }

            if let stoppingAt {
                if !process.isRunning { break }
                if now - stoppingAt >= 0.5 { _ = kill(process.processIdentifier, SIGKILL) }
                if now - stoppingAt >= 1.5 { break }
            }

            var descriptors = fds.enumerated().map { index, fd in
                pollfd(fd: ended[index] ? -1 : fd, events: Int16(POLLIN), revents: 0)
            }
            _ = poll(&descriptors, nfds_t(descriptors.count), 20)
            if ended.contains(true) { Thread.sleep(forTimeInterval: 0.005) }
        }

        drainPipes()
        observeReadyMarker()
        observeProgressFile(force: true)

        if !process.isRunning, process.terminationStatus == 0 {
            return ShellCommandResult(
                status: 0,
                standardOutput: streams[0],
                standardError: streams[1],
                timedOut: false
            )
        }

        if timedOut {
            return ShellCommandResult(
                status: -1,
                standardOutput: streams[0],
                standardError: streams[1],
                timedOut: true
            )
        }

        let stderrText = String(decoding: streams[1], as: UTF8.self)
        if Self.indicatesUserCancellation(stderrText) {
            throw DiskUtility.Failure.administratorPromptCancelled(command: command)
        }

        if cancellationTriggered {
            throw CancellationError()
        }

        return ShellCommandResult(
            status: process.isRunning ? -1 : process.terminationStatus,
            standardOutput: streams[0],
            standardError: streams[1],
            timedOut: false
        )
    }

    static func indicatesUserCancellation(_ stderrText: String) -> Bool {
        stderrText.contains("(-128)") || stderrText.localizedCaseInsensitiveContains("user canceled")
    }

    private func isCancelled() -> Bool {
        Task.isCancelled
            || MigrationExecution.control?.snapshot().cancelled == true
            || MigrationExecution.externalCancellationCheck?() == true
    }

    private func checkCancellation() throws {
        if isCancelled() { throw CancellationError() }
    }

    private static func createCancelMarker(at url: URL) {
        let fd = open(url.path, O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 { close(fd) }
    }
}
