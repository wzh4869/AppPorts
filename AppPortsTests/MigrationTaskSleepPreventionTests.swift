import Foundation
import XCTest
@testable import AppPorts

@MainActor
final class MigrationTaskSleepPreventionTests: XCTestCase {
    private final class MockSleepPrevention: SleepPreventionManaging {
        private(set) var isActive = false
        private(set) var beginCount = 0
        private(set) var endCount = 0

        func begin(reason: String) {
            isActive = true
            beginCount += 1
        }

        func end() {
            isActive = false
            endCount += 1
        }
    }

    func testSleepAssertionTracksRunningPausedAndFinishedJobs() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SleepPrev-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let history = MigrationTaskHistoryStore(fileURL: dir.appendingPathComponent("history.json"))
        let sleepMock = MockSleepPrevention()
        let operationState = AppOperationState(notificationCenter: NotificationCenter())
        let lockFile = dir.appendingPathComponent("operation.lock")
        let center = MigrationTaskCenter(
            historyStore: history,
            operationState: operationState,
            makeOperationLock: { OperationLock(fileURL: lockFile, writerAdmissionCheck: {}) },
            sleepPrevention: sleepMock
        )

        let started = expectation(description: "job started")
        let release = DispatchSemaphore(value: 0)
        let pathA = dir.appendingPathComponent("A")
        let pathB = dir.appendingPathComponent("B")

        let jobAID = center.submit(
            title: "Job A",
            category: .directories,
            resources: MigrationResources(paths: [pathA]),
            presentDetails: false,
            operation: { _ in
                started.fulfill()
                release.wait()
                return nil as String?
            }
        )
        let jobBID = center.submit(
            title: "Job B",
            category: .directories,
            resources: MigrationResources(paths: [pathB]),
            presentDetails: false,
            operation: { _ in
                try await Task.sleep(nanoseconds: 50_000_000)
                return nil as String?
            }
        )

        await fulfillment(of: [started], timeout: 3.0)
        XCTAssertTrue(sleepMock.isActive)
        XCTAssertTrue(center.isPreventingSystemSleep)

        // Job B finishes quickly while Job A is still running -> assertion stays active.
        let waitB = expectation(description: "job B finished")
        Task {
            while center.jobs.first(where: { $0.id == jobBID })?.status.isFinished != true {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            waitB.fulfill()
        }
        await fulfillment(of: [waitB], timeout: 3.0)
        XCTAssertTrue(sleepMock.isActive)

        // Pausing Job A at checkpoint releases assertion; resuming re-acquires it.
        if let jobA = center.jobs.first(where: { $0.id == jobAID }) {
            jobA.control.pause()
            let t = Thread {
                try? jobA.control.checkpoint()
            }
            t.start()
            let waitPaused = expectation(description: "job A paused")
            Task {
                while sleepMock.isActive {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                waitPaused.fulfill()
            }
            await fulfillment(of: [waitPaused], timeout: 3.0)
            XCTAssertFalse(center.isPreventingSystemSleep)

            center.resume([jobAID])
            XCTAssertTrue(sleepMock.isActive)
            XCTAssertTrue(center.isPreventingSystemSleep)
            XCTAssertGreaterThanOrEqual(sleepMock.beginCount, 2)
        }

        // Finishing the last job releases the assertion cleanly.
        release.signal()
        let waitA = expectation(description: "job A finished")
        Task {
            while center.jobs.first(where: { $0.id == jobAID })?.status.isFinished != true {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            waitA.fulfill()
        }
        await fulfillment(of: [waitA], timeout: 3.0)
        XCTAssertFalse(sleepMock.isActive)
        XCTAssertFalse(center.isPreventingSystemSleep)
    }
}
