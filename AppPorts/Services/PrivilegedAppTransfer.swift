import AppKit
import Darwin
import Foundation

/// A one-shot administrator operation, not an elevated GUI or a persistent helper.
/// The ordinary process keeps its operation lock and owns all journal writes.
enum PrivilegedAppTransfer {
    static let argument = "--privileged-app-transfer"

    struct Request: Codable {
        enum Action: String, Codable { case exchange, remove }
        let action: Action
        let record: AppTransferRecord
        let sourceBaseline: AppTransferBaseline
        var candidateBaseline: AppTransferBaseline?
        var portalBaseline: AppTransferBaseline?
        var cleanupItem: AppTransferCleanupItem?
        /// Set only when `action == .remove` and the active app was legitimately replaced
        /// in-place by an AppPorts signature/official repair (verified against `SignatureFactStore`
        /// by the non-privileged transaction immediately before authorization).
        var verifiedActiveIdentity: DataPathIdentity?
        var contentFingerprints: [String: String] = [:]

        func preparedForAuthorization() throws -> Self {
            var request = self
            for url in try verificationRoots() {
                request.contentFingerprints[url.path] = try SignatureSnapshot.fingerprint(of: url)
            }
            return request
        }

        func verificationRoots() throws -> [URL] {
            guard let portal = record.stagedPortalURL else { throw CocoaError(.fileReadCorruptFile) }
            if action == .exchange {
                return [URL(fileURLWithPath: record.sourcePath), URL(fileURLWithPath: record.destinationPath), portal]
            }
            guard let item = cleanupItem,
                  let retained = try TreeCopySession.retainedRemovalURL(at: portal, removalID: item.id) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return [retained]
        }
    }

    struct ProgressUpdate: Codable, Equatable, Sendable {
        var step: String
        var currentFile: String
        var completedItems: Int
        var readBytes: Int64
    }

    private static let readyMarkerName = "authorized"
    private static let cancelMarkerName = "cancelled"
    private static let progressFileName = "progress.json"

    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    static func authorize(
        _ request: Request,
        onAuthorized: (@Sendable () -> Void)? = nil,
        onProgress: (@Sendable (ProgressUpdate) -> Void)? = nil
    ) throws {
        try authorize(request, argument: argument, onAuthorized: onAuthorized, onProgress: onProgress)
    }

    static func authorize<T: Encodable>(
        _ request: T,
        argument: String,
        onAuthorized: (@Sendable () -> Void)? = nil,
        onProgress: (@Sendable (ProgressUpdate) -> Void)? = nil
    ) throws {
        guard let executable = Bundle.main.executableURL else { throw CocoaError(.executableNotLoadable) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AppPorts-authorization-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("request.plist")
        let readyMarkerURL = directory.appendingPathComponent(readyMarkerName)
        let cancelMarkerURL = directory.appendingPathComponent(cancelMarkerName)
        let progressURL = directory.appendingPathComponent(progressFileName)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(request)
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let started = AtomicFlag()
        let options = AdministratorAuthorization.Options(
            readyMarkerURL: readyMarkerURL,
            cancelMarkerURL: cancelMarkerURL,
            onAuthorized: {
                started.set()
                AppLogger.shared.logContext("已获得管理员授权，特权操作已启动", details: [
                    ("argument", argument),
                    ("app_management_permission", String(describing: AppManagementPermission.state()))
                ])
                onAuthorized?()
            },
            progressURL: progressURL,
            onProgress: onProgress.map { callback -> (@Sendable (Data) -> Void) in
                { data in
                    guard let update = try? JSONDecoder().decode(ProgressUpdate.self, from: data) else { return }
                    callback(update)
                }
            }
        )

        let result: ShellCommandResult
        do {
            result = try DiskUtility.runWithAdministratorPrivileges(
                executable: executable.path,
                arguments: [argument, url.path, String(getuid())],
                options: options
            )
        } catch DiskUtility.Failure.administratorPromptCancelled {
            AppLogger.shared.logContext("用户取消了管理员授权弹窗", details: [
                ("argument", argument),
                ("authorized_started", String(started.isSet)),
                ("app_management_permission", String(describing: AppManagementPermission.state()))
            ], level: "WARN")
            throw CancellationError()
        } catch is CancellationError {
            AppLogger.shared.logContext("任务取消中断了管理员授权流程", details: [
                ("argument", argument),
                ("authorized_started", String(started.isSet)),
                ("app_management_permission", String(describing: AppManagementPermission.state()))
            ], level: "WARN")
            throw CancellationError()
        }

        if result.timedOut {
            AppLogger.shared.logContext("等待管理员授权超时", details: [
                ("argument", argument),
                ("authorized_started", String(started.isSet)),
                ("app_management_permission", String(describing: AppManagementPermission.state()))
            ], level: "WARN")
            throw NSError(domain: "AppPorts.AdministratorTransfer", code: Int(ETIMEDOUT), userInfo: [
                NSLocalizedDescriptionKey: Self.formattedTimeoutMessage(for: argument)
            ])
        }

        guard result.status == 0 else {
            let rawError = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            let appManagementState = AppManagementPermission.state()
            AppLogger.shared.logContext("特权操作执行失败", details: [
                ("argument", argument),
                ("exit_status", String(result.status)),
                ("authorized_started", String(started.isSet)),
                ("app_management_permission", String(describing: appManagementState)),
                ("stderr", rawError)
            ], level: "ERROR")
            let message = Self.formattedAuthorizationFailure(rawError: rawError, appManagementState: appManagementState)
            throw NSError(domain: "AppPorts.AdministratorTransfer", code: Int(result.status), userInfo: [
                NSLocalizedDescriptionKey: message
            ])
        }

        AppLogger.shared.logContext("特权操作执行完成", details: [
            ("argument", argument),
            ("authorized_started", String(started.isSet))
        ])
    }

    static func formattedTimeoutMessage(for argument: String) -> String {
        if argument == Self.argument {
            return "等待管理员授权超时。已复制的应用文件已保留，无需重新复制；请前往任务列表点击「处理异常 → 重试处理」后输入密码完成最后一步。如未看到系统密码弹窗，请检查是否被其他窗口遮挡。".localized
        }
        return "等待管理员授权超时。当前使用的数据未受影响；请确认系统密码弹窗未被其他窗口遮挡后重试。".localized
    }

    static func formattedAuthorizationFailure(rawError: String, appManagementState: AppManagementPermission.State) -> String {
        let indicatesPermission = rawError.localizedCaseInsensitiveContains("permission denied")
            || rawError.localizedCaseInsensitiveContains("operation not permitted")
            || rawError.contains("权限被拒绝")
            || rawError.contains("不允许")
            || rawError.contains("EACCES")
            || rawError.contains("EPERM")
        guard indicatesPermission, appManagementState != .granted else { return rawError }
        let guidance = "请在「系统设置 → 隐私与安全性 → App 管理」中为 AppPorts 开启权限后重试。".localized
        return rawError.isEmpty ? guidance : rawError + "\n" + guidance
    }

    /// Executed before SwiftUI, user defaults, writer registration or login agents initialize.
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.dropFirst().first == argument else { return false }
        do {
            try runValidated(Request.self, arguments: args) { try perform($0) }
            return true
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func runValidated<T: Decodable>(_ type: T.Type, arguments: [String], body: (T) throws -> Void) throws {
        let validated = try readValidatedRequest(type, arguments: arguments)
        markAuthorized(in: validated.directory)
        let cancelURL = validated.directory.appendingPathComponent(cancelMarkerName)
        let progressURL = validated.directory.appendingPathComponent(progressFileName)
        let owner = validated.owner
        let requestURL = validated.requestURL
        let expectedRequestDevice = validated.requestDevice
        let expectedRequestInode = validated.requestInode

        let childProgress = DataTransferProgress()
        let queue = DispatchQueue(label: "com.shimoko.AppPorts.privileged-progress")
        let timerStopped = DispatchGroup()
        timerStopped.enter()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.2)
        timer.setEventHandler {
            let snapshot = childProgress.snapshot()
            let update = ProgressUpdate(
                step: snapshot.stepTitle,
                currentFile: snapshot.currentFile,
                completedItems: snapshot.completedItems,
                readBytes: snapshot.readBytes
            )
            writeProgress(update, to: progressURL, owner: owner)
        }
        timer.setCancelHandler {
            timerStopped.leave()
        }
        timer.resume()
        defer {
            timer.cancel()
            timerStopped.wait()
        }

        try MigrationExecution.$externalCancellationCheck.withValue({
            isCancellationMarked(
                at: cancelURL,
                owner: owner,
                requestURL: requestURL,
                expectedRequestDevice: expectedRequestDevice,
                expectedRequestInode: expectedRequestInode
            )
        }) {
            try DataTransferSession.$progress.withValue(childProgress) {
                try body(validated.request)
            }
        }
    }

    static func readRequest<T: Decodable>(_ type: T.Type, arguments: [String]) throws -> T {
        try readValidatedRequest(type, arguments: arguments).request
    }

    private struct ValidatedRequest<T: Decodable> {
        let request: T
        let owner: uid_t
        let directory: URL
        let requestURL: URL
        let requestDevice: dev_t
        let requestInode: ino_t
    }

    private static func readValidatedRequest<T: Decodable>(_ type: T.Type, arguments: [String]) throws -> ValidatedRequest<T> {
        guard geteuid() == 0, arguments.count == 4, let owner = uid_t(arguments[3]), owner != 0 else {
            throw POSIXError(.EPERM)
        }
        let requestPath = arguments[2]
        let fd = open(requestPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == owner, info.st_mode & 0o777 == 0o600, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= 256 * 1024 * 1024 else { throw POSIXError(.EPERM) }
        let request = try PropertyListDecoder().decode(type, from: handle.readToEnd() ?? Data())
        let requestURL = URL(fileURLWithPath: requestPath)
        return ValidatedRequest(
            request: request,
            owner: owner,
            directory: requestURL.deletingLastPathComponent(),
            requestURL: requestURL,
            requestDevice: info.st_dev,
            requestInode: info.st_ino
        )
    }

    private static func markAuthorized(in directory: URL) {
        let marker = directory.appendingPathComponent(readyMarkerName)
        let fd = open(marker.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 { close(fd) }
    }

    private static func writeProgress(_ update: ProgressUpdate, to url: URL, owner: uid_t) {
        guard let data = try? JSONEncoder().encode(update), !data.isEmpty else { return }
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".progress-" + UUID().uuidString + ".tmp")
        let fd = open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        var wroteAll = false
        defer {
            close(fd)
            if !wroteAll {
                _ = unlink(tempURL.path)
            }
        }
        let written = data.withUnsafeBytes { rawBuffer -> Int in
            guard let base = rawBuffer.baseAddress, !rawBuffer.isEmpty else { return 0 }
            var total = 0
            while total < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: total), rawBuffer.count - total)
                if count > 0 {
                    total += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    return -1
                }
            }
            return total
        }
        guard written == data.count else { return }
        _ = fchown(fd, owner, gid_t(bitPattern: -1))
        guard rename(tempURL.path, url.path) == 0 else { return }
        wroteAll = true
    }

    static func isCancellationMarked(
        at url: URL,
        owner: uid_t,
        requestURL: URL? = nil,
        expectedRequestDevice: dev_t? = nil,
        expectedRequestInode: ino_t? = nil
    ) -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0,
           info.st_uid == owner,
           (info.st_mode & S_IFMT) == S_IFREG {
            return true
        }
        if let requestURL {
            var reqInfo = stat()
            guard lstat(requestURL.path, &reqInfo) == 0,
                  (reqInfo.st_mode & S_IFMT) == S_IFREG,
                  reqInfo.st_uid == owner else {
                return true
            }
            if let expectedRequestDevice, reqInfo.st_dev != expectedRequestDevice {
                return true
            }
            if let expectedRequestInode, reqInfo.st_ino != expectedRequestInode {
                return true
            }
        }
        return false
    }

    /// Internal for isolated fixtures. The command-line entry above always requires root.
    static func perform(_ request: Request) throws {
        let record = request.record
        let source = URL(fileURLWithPath: record.sourcePath)
        let destination = URL(fileURLWithPath: record.destinationPath)
        let parent = source.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".appports-entry-" + record.operationID.uuidString)
        guard record.direction == .migrate, record.switchIntentRecorded, record.hasCandidateBaseline,
              record.portalStagePath == stage.path, let portal = record.stagedPortalURL,
              let portalIdentity = record.portalIdentity, let stageIdentity = record.portalStageIdentity,
              let candidateIdentity = record.candidateIdentity,
              source.standardizedFileURL.path == source.path,
              destination.standardizedFileURL.path == destination.path,
              parent.resolvingSymlinksInPath().path == parent.path,
              destination.deletingLastPathComponent().resolvingSymlinksInPath().path == destination.deletingLastPathComponent().path,
              source != destination, source != stage,
              !destination.path.hasPrefix(source.path + "/"), !source.path.hasPrefix(destination.path + "/") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let liveSourceParent = try requireParent(record.sourceParentIdentity, at: parent)
        _ = try requireParent(record.destinationParentIdentity, at: destination.deletingLastPathComponent())
        try require(stageIdentity, at: stage)
        // The app-bundle profile deliberately omits per-file digests. Bind the
        // password-prompt window to full fingerprints rather than weakening it
        // to file sizes or merely re-adopting whatever is present afterwards.
        let roots = try request.verificationRoots()
        guard Set(request.contentFingerprints.keys) == Set(roots.map(\.path)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        DataTransferSession.progress?.begin(.verifying, currentFile: source.lastPathComponent, title: "fingerprint")
        for root in roots {
            try MigrationExecution.checkpoint()
            DataTransferSession.progress?.activity(file: root.lastPathComponent)
            guard try SignatureSnapshot.fingerprint(of: root) == request.contentFingerprints[root.path] else {
                throw TreeCopyError.sourceChanged(root.path)
            }
        }
        switch request.action {
        case .exchange:
            guard !record.isSwitchComplete, let candidate = request.candidateBaseline,
                  let portalBaseline = request.portalBaseline else { throw CocoaError(.fileReadCorruptFile) }
            try require(candidateIdentity, at: destination)
            try MigrationExecution.checkpoint()
            try require(record.sourceIdentity, at: source)
            try require(portalIdentity, at: portal)
            DataTransferSession.progress?.begin(.verifying, currentFile: source.lastPathComponent, title: "verify_tree")
            try verify(request.sourceBaseline, at: source)
            try MigrationExecution.checkpoint()
            DataTransferSession.progress?.activity(file: destination.lastPathComponent)
            try verify(candidate, at: destination)
            try MigrationExecution.checkpoint()
            DataTransferSession.progress?.activity(file: portal.lastPathComponent)
            try verify(portalBaseline, at: portal)
            DataTransferSession.progress?.begin(.verifying, currentFile: source.lastPathComponent, title: "verify_signature")
            for (relative, wasValid) in record.signatureChecks where wasValid {
                try MigrationExecution.checkpoint()
                guard relative.isEmpty || relative.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                for root in [source, destination] {
                    try MigrationExecution.checkpoint()
                    let app = relative.isEmpty ? root : root.appendingPathComponent(relative)
                    DataTransferSession.progress?.activity(file: app.lastPathComponent)
                    guard try AppTransferTransaction.signatureIsValid(at: app) else {
                        throw TreeCopyError.verificationFailed(app.path)
                    }
                }
            }
            try MigrationExecution.checkpoint()
            try requireNotRunning(record, roots: [source, destination])
            // Recheck object identities after the potentially long verification and password prompt.
            try require(record.sourceIdentity, at: source)
            try require(portalIdentity, at: portal)
            try require(liveSourceParent, at: parent)
            try require(stageIdentity, at: stage)
            try MigrationExecution.checkpoint()
            DataTransferSession.progress?.begin(.switching, currentFile: source.lastPathComponent, title: "exchange")
            // Keep parent directories open without following a substituted stage
            // symlink. Administrator privileges must not turn a path race into
            // an exchange in an unrelated directory.
            let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard parentFD >= 0 else { throw POSIXError(.EACCES) }
            defer { close(parentFD) }
            let stageFD = openat(parentFD, stage.lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard stageFD >= 0 else { throw POSIXError(.EACCES) }
            defer { close(stageFD) }
            try requireDescriptor(parentFD, identity: liveSourceParent, at: parent)
            try requireDescriptor(stageFD, identity: stageIdentity, at: stage)
            var original = stat(), entry = stat()
            guard fstatat(parentFD, source.lastPathComponent, &original, AT_SYMLINK_NOFOLLOW) == 0,
                  fstatat(stageFD, portal.lastPathComponent, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                  UInt64(original.st_ino) == record.sourceIdentity.inode,
                  UInt64(entry.st_ino) == portalIdentity.inode else { throw TreeCopyError.sourceChanged(source.path) }
            guard renameatx_np(parentFD, source.lastPathComponent, stageFD, portal.lastPathComponent,
                               UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard fsync(parentFD) == 0, fsync(stageFD) == 0 else { throw POSIXError(.EIO) }
            try DurableFileIO.syncDirectory(at: parent)
            try DurableFileIO.syncDirectory(at: stage)
        case .remove:
            guard record.isSwitchComplete, record.signatureFactsCommitted,
                  let activation = record.activation,
                  let item = request.cleanupItem, item.role == .source,
                  item.path == portal.path, item.originalPath == source.path,
                  item.identity.matchesFilesystemObject(record.sourceIdentity), item.deletionStarted,
                  record.cleanupItems.contains(where: { $0.id == item.id && $0.path == item.path && $0.deletionStarted }),
                  let tree = request.sourceBaseline.tree else { throw CocoaError(.fileReadCorruptFile) }
            let activeURL = URL(fileURLWithPath: activation.path)
            let expectedActiveIdentity = request.verifiedActiveIdentity ?? activation.identity
            try MigrationExecution.checkpoint()
            let liveActivationParent = try requireParent(activation.parentIdentity, at: activeURL.deletingLastPathComponent())
            try require(expectedActiveIdentity, at: activeURL)
            if record.successorActivation == nil {
                try require(portalIdentity, at: source)
            }
            try require(item.parentIdentity, at: stage)
            guard let retained = try TreeCopySession.retainedRemovalURL(at: portal, removalID: item.id) else { return }
            try MigrationExecution.checkpoint()
            try require(item.identity, at: retained)
            try requireNotRunning(record, roots: [source, retained])
            try MigrationExecution.checkpoint()
            DataTransferSession.progress?.begin(.cleaning, currentFile: retained.lastPathComponent, title: "remove")
            // Reuse the exact checkpointed, identity-checked remover, including partial deletions.
            try TreeCopySession.removeVerifiedCopy(at: portal, against: tree, allowPartialRemoval: true,
                expectedVolumeUUID: item.identity.volumeUUID, removalID: item.id, requireSourceIdentity: true,
                profile: .appBundle, willRemove: {
                    try MigrationExecution.checkpoint()
                    try require(liveActivationParent, at: activeURL.deletingLastPathComponent())
                    try require(expectedActiveIdentity, at: activeURL)
                    if record.successorActivation == nil {
                        try require(portalIdentity, at: source)
                    }
                    try require(liveSourceParent, at: parent)
                    try require(stageIdentity, at: stage)
                })
            try DurableFileIO.syncDirectory(at: stage)
        }
    }

    private static func require(_ identity: DataPathIdentity, at url: URL) throws {
        guard try identity.matchesFilesystemObject(DataPathIdentity.capture(url)) else {
            throw TreeCopyError.sourceChanged(url.path)
        }
    }

    private static func requireParent(_ identity: DataPathIdentity, at url: URL) throws -> DataPathIdentity {
        guard let live = try AppTransferTransaction.verifiedLiveParentIdentity(expected: identity, at: url) else {
            throw TreeCopyError.sourceChanged(url.path)
        }
        return live
    }

    private static func requireDescriptor(_ fd: Int32, identity: DataPathIdentity, at url: URL) throws {
        try require(identity, at: url)
        var opened = stat(), named = stat()
        guard fstat(fd, &opened) == 0, lstat(url.path, &named) == 0,
              opened.st_dev == named.st_dev, opened.st_ino == named.st_ino,
              opened.st_mode & S_IFMT == S_IFDIR else { throw TreeCopyError.sourceChanged(url.path) }
    }

    private static func verify(_ baseline: AppTransferBaseline, at url: URL) throws {
        if let tree = baseline.tree {
            if let uuid = baseline.volumeUUID {
                try TreeCopySession.verifyUnchanged(at: url, against: tree, expectedVolumeUUID: uuid, profile: .appBundle)
            } else { try TreeCopySession.verifyUnchanged(at: url, against: tree, profile: .appBundle) }
        } else if let identity = baseline.linkIdentity, let target = baseline.linkTarget {
            try require(identity, at: url)
            guard try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == target else {
                throw TreeCopyError.sourceChanged(url.path)
            }
        } else { throw CocoaError(.fileReadCorruptFile) }
    }

    private static func requireNotRunning(_ record: AppTransferRecord, roots: [URL]) throws {
        let applications = NSWorkspace.shared.runningApplications.map {
            AppRunningState.RunningApplication(bundleURL: $0.bundleURL, bundleIdentifier: $0.bundleIdentifier)
        }
        for root in roots {
            for relative in record.applicationPaths {
                guard relative.isEmpty || relative.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let app = relative.isEmpty ? root : root.appendingPathComponent(relative)
                if AppRunningState.isRunning(appURL: app, applications: applications) { throw AppMoverError.appIsRunning }
            }
        }
    }
}

@main
enum AppPortsEntryPoint {
    static func main() {
        if CommandLine.arguments.dropFirst().contains(UpdateRecoveryAgentInstaller.launchArgument) {
            UpdateRecoveryAgent.runAndExit()
        }
        if PrivilegedAppTransfer.runIfRequested() { return }
        if PrivilegedDataCleanup.runIfRequested() { return }
        // Keep the probe's JSON stdout free of SwiftUI initialization and writer-registration logs.
        AppLibraryImageFileAccess.runIfRequested()
        AppLibraryImageRecovery.runNetworkMountIfRequested()
        PortalImageLaunchPreparation.runIfRequested()
        MainWindowAppearance.applyOverlayScrollbarsIfAutomatic()
        if #available(macOS 13.0, *) {
            AppMoverSingleWindowApp.main()
        } else {
            AppMoverApp.main()
        }
    }
}
