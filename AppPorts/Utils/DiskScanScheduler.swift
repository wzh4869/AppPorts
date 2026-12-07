import Foundation

/// 将同步目录遍历剥离出 Swift 协作线程池，按内置/外置卷限流并发执行并支持协作取消。
enum DiskScanScheduler {
    private final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func cancel() {
            lock.withLock { cancelled = true }
        }
    }

    private final class Channel: @unchecked Sendable {
        private struct Waiter {
            let id: UUID
            let flag: CancellationFlag
            let continuation: CheckedContinuation<Bool, Never>
        }

        private let lock = NSLock()
        private let limit: Int
        private var active = 0
        private var waiters: [Waiter] = []

        init(limit: Int) {
            self.limit = max(1, limit)
        }

        func enqueue(id: UUID, flag: CancellationFlag, continuation: CheckedContinuation<Bool, Never>) {
            enum Outcome {
                case acquired
                case cancelled
                case queued
            }
            let outcome: Outcome = lock.withLock {
                if flag.isCancelled {
                    return .cancelled
                }
                if active < limit {
                    active += 1
                    return .acquired
                }
                waiters.append(Waiter(id: id, flag: flag, continuation: continuation))
                return .queued
            }
            switch outcome {
            case .acquired:
                continuation.resume(returning: true)
            case .cancelled:
                continuation.resume(returning: false)
            case .queued:
                break
            }
        }

        func cancelWaiter(id: UUID) {
            let cancelled: CheckedContinuation<Bool, Never>? = lock.withLock {
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index).continuation
            }
            cancelled?.resume(returning: false)
        }

        func release() {
            var cancelledWaiters: [CheckedContinuation<Bool, Never>] = []
            var nextGranted: CheckedContinuation<Bool, Never>?
            lock.withLock {
                while !waiters.isEmpty {
                    let next = waiters.removeFirst()
                    if next.flag.isCancelled {
                        cancelledWaiters.append(next.continuation)
                    } else {
                        nextGranted = next.continuation
                        break
                    }
                }
                if nextGranted == nil {
                    active = max(0, active - 1)
                }
            }
            for continuation in cancelledWaiters {
                continuation.resume(returning: false)
            }
            nextGranted?.resume(returning: true)
        }
    }

    private static let ioQueue = DispatchQueue(
        label: "com.shimoko.AppPorts.disk-scan",
        qos: .utility,
        attributes: .concurrent
    )
    private static let internalChannel = Channel(limit: 4)
    private static let externalChannel = Channel(limit: 2)

    /// 在专用磁盘扫描队列上执行只读遍历，外置 `/Volumes/` 路径限制为 2 路，内置路径限制为 4 路。
    static func run<T: Sendable>(
        at url: URL,
        operation: @Sendable @escaping (_ isCancelled: @Sendable () -> Bool) -> T
    ) async -> T {
        let flag = CancellationFlag()
        if Task.isCancelled {
            flag.cancel()
            return operation { true }
        }

        let isExternal = url.standardizedFileURL.path.hasPrefix("/Volumes/")
        let channel = isExternal ? externalChannel : internalChannel
        let waiterID = UUID()

        return await withTaskCancellationHandler {
            let acquired = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled || flag.isCancelled {
                    flag.cancel()
                    continuation.resume(returning: false)
                    return
                }
                channel.enqueue(id: waiterID, flag: flag, continuation: continuation)
            }

            guard acquired, !flag.isCancelled, !Task.isCancelled else {
                if acquired {
                    channel.release()
                }
                flag.cancel()
                return operation { true }
            }

            return await withCheckedContinuation { continuation in
                ioQueue.async {
                    let value = operation { flag.isCancelled }
                    channel.release()
                    continuation.resume(returning: value)
                }
            }
        } onCancel: {
            flag.cancel()
            channel.cancelWaiter(id: waiterID)
        }
    }
}
