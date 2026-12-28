import Foundation

/// Only copying/reading checkpoints may wait. Entry switching and independent
/// recovery retain their existing transaction boundaries and are never suspended.
final class MigrationTaskControl: @unchecked Sendable {
    let expectedAppStart: AppMigrationStartBlock?

    init(expectedAppStart: AppMigrationStartBlock? = nil) {
        self.expectedAppStart = expectedAppStart
    }

    struct State: Sendable {
        var pauseRequested = false
        var paused = false
        var cancelled = false
        var criticalSection = false
    }
    private let condition = NSCondition()
    private var state = State()
    private var accumulatedPausedDuration: TimeInterval = 0
    private var pausedSinceUptime: TimeInterval?
    private var pauseStateChangedHandler: (@Sendable (Bool) -> Void)?

    var onPauseStateChanged: (@Sendable (Bool) -> Void)? {
        get {
            condition.lock(); defer { condition.unlock() }
            return pauseStateChangedHandler
        }
        set {
            condition.lock(); defer { condition.unlock() }
            pauseStateChangedHandler = newValue
        }
    }

    func snapshot() -> State {
        condition.lock(); defer { condition.unlock() }
        return state
    }

    func pausedDuration(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        condition.lock(); defer { condition.unlock() }
        var total = accumulatedPausedDuration
        if let since = pausedSinceUptime {
            total += max(0, now - since)
        }
        return total
    }

    private func setPausedLocked(_ newValue: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (@Sendable (Bool) -> Void)? {
        let changed = state.paused != newValue
        if newValue {
            if pausedSinceUptime == nil {
                pausedSinceUptime = now
            }
        } else if let since = pausedSinceUptime {
            accumulatedPausedDuration += max(0, now - since)
            pausedSinceUptime = nil
        }
        state.paused = newValue
        return changed ? pauseStateChangedHandler : nil
    }

    func pause() {
        condition.lock(); defer { condition.unlock() }
        guard !state.cancelled else { return }
        state.pauseRequested = true
    }

    func resume(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let callback: (@Sendable (Bool) -> Void)?
        condition.lock()
        state.pauseRequested = false
        callback = setPausedLocked(false, now: now)
        condition.broadcast()
        condition.unlock()
        callback?(false)
    }

    func cancel(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let callback: (@Sendable (Bool) -> Void)?
        condition.lock()
        state.cancelled = true
        state.pauseRequested = false
        callback = setPausedLocked(false, now: now)
        condition.broadcast()
        condition.unlock()
        callback?(false)
    }

    /// Wakes threads sleeping in `checkpoint()` without marking the shared
    /// outer control as cancelled (used when a child task group cancels siblings
    /// after a non-cancellation I/O error).
    func wakePausedWaiters() {
        condition.lock()
        condition.broadcast()
        condition.unlock()
    }

    /// Used only in file traversal and copy loops, never on the main thread.
    func checkpoint() throws {
        var exitedCallback: (@Sendable (Bool) -> Void)?
        var shouldThrow = false
        condition.lock()
        while state.pauseRequested && !state.cancelled && !state.criticalSection
              && !Thread.isMainThread && !Task.isCancelled {
            if let cb = setPausedLocked(true) {
                condition.unlock()
                cb(true)
                condition.lock()
                if !state.pauseRequested || state.cancelled || state.criticalSection || Task.isCancelled {
                    break
                }
            }
            condition.wait(until: Date(timeIntervalSinceNow: 0.1))
        }
        if !state.pauseRequested || state.cancelled || state.criticalSection {
            exitedCallback = setPausedLocked(false)
        }
        if state.cancelled || Task.isCancelled { shouldThrow = true }
        condition.unlock()
        exitedCallback?(false)
        if shouldThrow { throw CancellationError() }
    }

    func checkpointAsync() async throws {
        while shouldWaitForPause() {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try checkpoint()
        try Task.checkCancellation()
    }

    private func shouldWaitForPause() -> Bool {
        let waiting: Bool
        let callback: (@Sendable (Bool) -> Void)?
        condition.lock()
        if !state.pauseRequested || state.cancelled || state.criticalSection {
            callback = setPausedLocked(false)
            waiting = false
        } else {
            callback = setPausedLocked(true)
            waiting = true
        }
        condition.unlock()
        callback?(waiting)
        return waiting
    }

    func setCriticalSection(_ value: Bool) {
        var callback: (@Sendable (Bool) -> Void)?
        condition.lock()
        state.criticalSection = value
        if value {
            callback = setPausedLocked(false)
            condition.broadcast()
        }
        condition.unlock()
        callback?(false)
    }
}

enum MigrationExecution {
    @TaskLocal static var dataTaskID: UUID?
    @TaskLocal static var control: MigrationTaskControl?
    /// Managed jobs have already claimed all overlapping paths. Their leases
    /// share one process lock, still excluding agents and older app instances.
    @TaskLocal static var managed = false
    /// Allows a one-shot privileged child process to observe parent cancellation
    /// through an owner-verified marker file inside its request directory.
    @TaskLocal static var externalCancellationCheck: (@Sendable () -> Bool)?

    static func checkpoint() throws {
        try Task.checkCancellation()
        if externalCancellationCheck?() == true { throw CancellationError() }
        try control?.checkpoint()
    }
}
