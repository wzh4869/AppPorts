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

    private final class AsyncBox: @unchecked Sendable {
        private let lock = NSLock()
        private var marked = false
        var isMarked: Bool { lock.lock(); defer { lock.unlock() }; return marked }
        func mark() { lock.lock(); marked = true; lock.unlock() }
    }
}
