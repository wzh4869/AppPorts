import Foundation
import XCTest
@testable import AppPorts

final class AdministratorAuthorizationTests: XCTestCase {
    private func shellAuthorizer() -> AdministratorAuthorization {
        AdministratorAuthorization(
            launcher: { command in ("/bin/sh", ["-c", command]) },
            requestAttention: {}
        )
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppPortsAdminAuthTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testPasswordWaitTimeoutTerminatesUnresponsiveProcess() throws {
        let auth = shellAuthorizer()
        let start = ProcessInfo.processInfo.systemUptime
        let result = try auth.run(
            command: "sleep 30",
            options: .init(passwordWaitTimeout: 0.25, requestsUserAttention: false)
        )
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(elapsed, 3.0)
    }

    func testReadyMarkerLiftsPasswordWaitTimeoutSoLongVerificationCompletes() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let readyMarker = dir.appendingPathComponent("authorized")
        let auth = shellAuthorizer()
        var authorizedCalled = 0
        let lock = NSLock()

        let result = try auth.run(
            command: "touch '\(readyMarker.path)'; sleep 0.55; printf 'done'",
            options: .init(
                passwordWaitTimeout: 0.2,
                readyMarkerURL: readyMarker,
                onAuthorized: {
                    lock.lock(); authorizedCalled += 1; lock.unlock()
                },
                requestsUserAttention: false
            )
        )

        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdoutText, "done")
        lock.lock(); let calls = authorizedCalled; lock.unlock()
        XCTAssertEqual(calls, 1)
    }

    func testCancellationBeforeAuthorizationInterruptsPromptPromptly() async throws {
        let auth = shellAuthorizer()
        let control = MigrationTaskControl()
        let start = ProcessInfo.processInfo.systemUptime

        let worker = Task.detached {
            try MigrationExecution.$control.withValue(control) {
                try auth.run(
                    command: "sleep 30",
                    options: .init(passwordWaitTimeout: 30, requestsUserAttention: false)
                )
            }
        }

        try await Task.sleep(nanoseconds: 120_000_000)
        control.cancel()
        worker.cancel()

        do {
            _ = try await worker.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            XCTAssertLessThan(elapsed, 3.0)
        }
    }

    func testCancellationAfterAuthorizationCreatesCancelMarkerAndAbortsChild() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let readyMarker = dir.appendingPathComponent("authorized")
        let cancelMarker = dir.appendingPathComponent("cancelled")
        let auth = shellAuthorizer()
        let control = MigrationTaskControl()
        let authorizedBox = AsyncBox()

        let script = """
        touch '\(readyMarker.path)'
        i=0
        while [ $i -lt 300 ]; do
            if [ -f '\(cancelMarker.path)' ]; then
                exit 75
            fi
            sleep 0.05
            i=$((i + 1))
        done
        exit 0
        """

        let worker = Task.detached {
            try MigrationExecution.$control.withValue(control) {
                try auth.run(
                    command: script,
                    options: .init(
                        passwordWaitTimeout: 10,
                        postAuthorizationCancelGrace: 5,
                        readyMarkerURL: readyMarker,
                        cancelMarkerURL: cancelMarker,
                        onAuthorized: { authorizedBox.mark() },
                        requestsUserAttention: false
                    )
                )
            }
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 3.0
        while !authorizedBox.isMarked && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(authorizedBox.isMarked, "Child should report ready marker before cancellation")

        control.cancel()
        worker.cancel()

        do {
            _ = try await worker.value
            XCTFail("Expected CancellationError after cancel marker aborts child")
        } catch is CancellationError {
            XCTAssertTrue(PrivilegedAppTransfer.isCancellationMarked(at: cancelMarker, owner: getuid()))
        }
    }

    func testAppleScriptUserCancellationCodeMapsToAdministratorPromptCancelled() {
        let auth = shellAuthorizer()
        XCTAssertThrowsError(
            try auth.run(
                command: "echo 'execution error: 用户已取消。 (-128)' >&2; exit 1",
                options: .init(passwordWaitTimeout: 5, requestsUserAttention: false)
            )
        ) { error in
            guard case DiskUtility.Failure.administratorPromptCancelled = error else {
                XCTFail("Expected administratorPromptCancelled, got: \(error)")
                return
            }
        }
    }

    func testConcurrentCallsDoNotDeadlockWhenFirstWaits() async throws {
        let auth = shellAuthorizer()
        let first = Task.detached {
            try auth.run(
                command: "sleep 0.5; printf first",
                options: .init(passwordWaitTimeout: 5, requestsUserAttention: false)
            )
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        let secondStart = ProcessInfo.processInfo.systemUptime
        let second = try auth.run(
            command: "printf fast",
            options: .init(passwordWaitTimeout: 5, requestsUserAttention: false)
        )
        let secondElapsed = ProcessInfo.processInfo.systemUptime - secondStart
        XCTAssertEqual(second.status, 0)
        XCTAssertEqual(second.stdoutText, "fast")
        XCTAssertLessThan(secondElapsed, 0.35, "Second call must not block on the first call")

        let firstResult = try await first.value
        XCTAssertEqual(firstResult.status, 0)
        XCTAssertEqual(firstResult.stdoutText, "first")
    }

    func testFormattedAuthorizationFailureAddsAppManagementHintOnlyWhenNotGranted() {
        let denied = PrivilegedAppTransfer.formattedAuthorizationFailure(
            rawError: "Permission denied", appManagementState: .denied)
        XCTAssertTrue(denied.contains("Permission denied"))
        XCTAssertTrue(denied.contains("App 管理".localized) || denied.contains("App Management"))

        let granted = PrivilegedAppTransfer.formattedAuthorizationFailure(
            rawError: "Permission denied", appManagementState: .granted)
        XCTAssertEqual(granted, "Permission denied")

        let unrelated = PrivilegedAppTransfer.formattedAuthorizationFailure(
            rawError: "Disk full", appManagementState: .denied)
        XCTAssertEqual(unrelated, "Disk full")
    }

    func testExternalCancellationCheckTriggersMigrationCheckpoint() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let cancelMarker = dir.appendingPathComponent("cancelled")
        let owner = getuid()

        try MigrationExecution.$externalCancellationCheck.withValue({
            PrivilegedAppTransfer.isCancellationMarked(at: cancelMarker, owner: owner)
        }) {
            try MigrationExecution.checkpoint()
            try Data().write(to: cancelMarker)
            XCTAssertThrowsError(try MigrationExecution.checkpoint()) { error in
                XCTAssertTrue(error is CancellationError)
            }
        }
    }

    func testFailClosedCancellationWhenRequestFileDisappearsOrChangesInode() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let cancelMarker = dir.appendingPathComponent("cancelled")
        let requestURL = dir.appendingPathComponent("request.plist")
        try Data("req".utf8).write(to: requestURL)
        var info = stat()
        XCTAssertEqual(lstat(requestURL.path, &info), 0)
        let owner = getuid()

        XCTAssertFalse(
            PrivilegedAppTransfer.isCancellationMarked(
                at: cancelMarker,
                owner: owner,
                requestURL: requestURL,
                expectedRequestDevice: info.st_dev,
                expectedRequestInode: info.st_ino
            )
        )

        // Replacing request.plist with a different inode must fail closed.
        let replacementURL = dir.appendingPathComponent("request-new.plist")
        try Data("req2".utf8).write(to: replacementURL)
        try FileManager.default.removeItem(at: requestURL)
        try FileManager.default.moveItem(at: replacementURL, to: requestURL)
        XCTAssertTrue(
            PrivilegedAppTransfer.isCancellationMarked(
                at: cancelMarker,
                owner: owner,
                requestURL: requestURL,
                expectedRequestDevice: info.st_dev,
                expectedRequestInode: info.st_ino
            )
        )

        // Deleting request.plist altogether must also fail closed.
        try FileManager.default.removeItem(at: requestURL)
        XCTAssertTrue(
            PrivilegedAppTransfer.isCancellationMarked(
                at: cancelMarker,
                owner: owner,
                requestURL: requestURL,
                expectedRequestDevice: info.st_dev,
                expectedRequestInode: info.st_ino
            )
        )
    }

    func testProgressFileUpdatesInvokeOnProgressCallback() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let readyMarker = dir.appendingPathComponent("authorized")
        let progressURL = dir.appendingPathComponent("progress.json")
        let tempProgressURL = dir.appendingPathComponent("progress.tmp")
        let auth = shellAuthorizer()
        let lock = NSLock()
        var updates: [PrivilegedAppTransfer.ProgressUpdate] = []

        let payload1 = try JSONEncoder().encode(
            PrivilegedAppTransfer.ProgressUpdate(
                step: "fingerprint",
                currentFile: "Xcode",
                completedItems: 12,
                readBytes: 4096
            )
        )
        let payload2 = try JSONEncoder().encode(
            PrivilegedAppTransfer.ProgressUpdate(
                step: "verify_signature",
                currentFile: "Xcode.app",
                completedItems: 24,
                readBytes: 8192
            )
        )
        let p1 = tempProgressURL.path + ".1"
        let p2 = tempProgressURL.path + ".2"
        try payload1.write(to: URL(fileURLWithPath: p1))
        try payload2.write(to: URL(fileURLWithPath: p2))

        let script = """
        touch '\(readyMarker.path)'
        mv '\(p1)' '\(progressURL.path)'
        sleep 0.25
        mv '\(p2)' '\(progressURL.path)'
        sleep 0.25
        """
        let result = try auth.run(
            command: script,
            options: .init(
                passwordWaitTimeout: 5,
                readyMarkerURL: readyMarker,
                progressURL: progressURL,
                onProgress: { data in
                    guard let update = try? JSONDecoder().decode(PrivilegedAppTransfer.ProgressUpdate.self, from: data) else {
                        return
                    }
                    lock.lock()
                    updates.append(update)
                    lock.unlock()
                },
                requestsUserAttention: false
            )
        )

        XCTAssertEqual(result.status, 0)
        lock.lock()
        let captured = updates
        lock.unlock()
        XCTAssertTrue(captured.contains(where: { $0.step == "fingerprint" && $0.currentFile == "Xcode" }))
        XCTAssertTrue(captured.contains(where: { $0.step == "verify_signature" && $0.currentFile == "Xcode.app" }))
    }

    func testFormattedTimeoutMessageDistinguishesAppTransferAndDataCleanup() {
        let appMsg = PrivilegedAppTransfer.formattedTimeoutMessage(for: PrivilegedAppTransfer.argument)
        XCTAssertTrue(appMsg.contains("已复制的应用文件已保留".localized) || appMsg.contains("Copied app files"))

        let dataMsg = PrivilegedAppTransfer.formattedTimeoutMessage(for: PrivilegedDataCleanup.argument)
        XCTAssertTrue(dataMsg.contains("当前使用的数据未受影响".localized) || dataMsg.contains("Active data"))
    }

    private final class AsyncBox: @unchecked Sendable {
        private let lock = NSLock()
        private var marked = false
        var isMarked: Bool { lock.lock(); defer { lock.unlock() }; return marked }
        func mark() { lock.lock(); marked = true; lock.unlock() }
    }
}
