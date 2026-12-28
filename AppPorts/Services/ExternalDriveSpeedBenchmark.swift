//
//  ExternalDriveSpeedBenchmark.swift
//  AppPorts
//
//  On-demand sequential write/read benchmark for external storage.
//  Never runs automatically in the background; always removes its temporary file.
//

import Darwin
import Foundation

struct ExternalDriveSpeedBenchmark: Sendable {
    struct Result: Codable, Equatable, Sendable {
        let writeBytesPerSecond: Double
        let readBytesPerSecond: Double
        let sampleBytes: Int64
        let measuredAt: Date

        var writeMBPerSecond: Double { writeBytesPerSecond / 1_000_000 }
        var readMBPerSecond: Double { readBytesPerSecond / 1_000_000 }

        var formattedSummary: String {
            String(
                format: "写 %@ · 读 %@".localized,
                Self.formatRate(writeMBPerSecond),
                Self.formatRate(readMBPerSecond)
            )
        }

        func formattedRelativeAge(
            relativeTo now: Date = Date(),
            locale: Locale = LanguageManager.shared.formattingLocale
        ) -> String {
            let elapsed = now.timeIntervalSince(measuredAt)
            if elapsed < 60 {
                return "刚刚".localized
            }
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.unitsStyle = .short
            return formatter.localizedString(for: measuredAt, relativeTo: now)
        }

        static func formatRate(_ mbPerSecond: Double) -> String {
            if mbPerSecond >= 100 {
                return String(format: "%.0f MB/s", mbPerSecond)
            }
            return String(format: "%.1f MB/s", max(0, mbPerSecond))
        }

        enum SpeedRatingTier: String, Equatable, Sendable {
            case veryFast
            case fast
            case moderate
            case slow
        }

        struct SpeedRating: Equatable, Sendable {
            let tier: SpeedRatingTier
            let badgeTitle: String
            let summary: String
        }

        struct EstimatedTransferDuration: Equatable, Sendable {
            let minSeconds: TimeInterval
            let maxSeconds: TimeInterval
            let formattedBulletText: String
        }

        func speedRating(isNetworkFileSystem: Bool = false) -> SpeedRating {
            let bottleneck = min(writeMBPerSecond, readMBPerSecond)
            if isNetworkFileSystem {
                if bottleneck >= 80 {
                    return SpeedRating(
                        tier: .fast,
                        badgeTitle: "高速网络共享".localized,
                        summary: "适合常规应用与共享数据，大文件迁移视网络稳定性而定".localized
                    )
                }
                if bottleneck >= 30 {
                    return SpeedRating(
                        tier: .moderate,
                        badgeTitle: "常规网络速度".localized,
                        summary: "适合中小型应用与低频数据，大目录迁移耗时较长".localized
                    )
                }
                return SpeedRating(
                    tier: .slow,
                    badgeTitle: "网络偏慢".localized,
                    summary: "链路较慢，大体积迁移耗时较长，建议优先使用有线网络".localized
                )
            }

            if writeMBPerSecond >= 500 && readMBPerSecond >= 500 {
                return SpeedRating(
                    tier: .veryFast,
                    badgeTitle: "高速固态".localized,
                    summary: "适合大型应用与高频聊天、开发数据".localized
                )
            }
            if writeMBPerSecond >= 200 && readMBPerSecond >= 200 {
                return SpeedRating(
                    tier: .fast,
                    badgeTitle: "流畅够用".localized,
                    summary: "适合绝大多数应用与日常数据目录".localized
                )
            }
            if bottleneck >= BackingRouteInput.slowDriveThresholdMBPerSecond {
                return SpeedRating(
                    tier: .moderate,
                    badgeTitle: "中速存储".localized,
                    summary: "日常应用可用，大体积数据首次迁移会稍慢".localized
                )
            }
            return SpeedRating(
                tier: .slow,
                badgeTitle: "速度偏慢".localized,
                summary: "建议仅放低频冷应用或素材，高频数据可能卡顿（可检查线材或扩展坞）".localized
            )
        }

        func estimatedTransferDuration(forBytes dataBytes: Int64) -> EstimatedTransferDuration? {
            guard dataBytes >= 500 * 1024 * 1024,
                  writeBytesPerSecond > 1_024,
                  readBytesPerSecond > 1_024 else {
                return nil
            }
            let lower = (Double(dataBytes) / writeBytesPerSecond) * 1.15
            let upper = (Double(dataBytes) / writeBytesPerSecond) * 1.8
                + (Double(dataBytes) / readBytesPerSecond) * 0.6
            guard lower >= 15 || upper >= 30 else { return nil }

            let text: String
            if upper < 60 {
                text = "按上次测速，迁移与校验预计不足 1 分钟".localized
            } else {
                let minMinutes = max(1, Int((lower / 60).rounded(.down)))
                let maxMinutes = max(minMinutes, Int((upper / 60).rounded(.up)))
                if maxMinutes < 60 {
                    if minMinutes == maxMinutes {
                        text = String(format: "按上次测速，迁移与校验预计约 %d 分钟".localized, minMinutes)
                    } else {
                        text = String(format: "按上次测速，迁移与校验预计约 %d～%d 分钟".localized, minMinutes, maxMinutes)
                    }
                } else {
                    let minHours = max(1, Int((Double(minMinutes) / 60).rounded(.down)))
                    let maxHours = max(minHours, Int((Double(maxMinutes) / 60).rounded(.up)))
                    if minHours == maxHours {
                        text = String(format: "按上次测速，迁移与校验预计约 %d 小时".localized, minHours)
                    } else {
                        text = String(format: "按上次测速，迁移与校验预计约 %d～%d 小时".localized, minHours, maxHours)
                    }
                }
            }
            return EstimatedTransferDuration(
                minSeconds: lower,
                maxSeconds: upper,
                formattedBulletText: text
            )
        }
    }

    enum BenchmarkError: LocalizedError {
        case directoryUnavailable
        case insufficientFreeSpace(requiredBytes: Int64, availableBytes: Int64)
        case ioFailed(String)

        var errorDescription: String? {
            switch self {
            case .directoryUnavailable:
                return "外部存储未连接或不可写，无法测速。".localized
            case .insufficientFreeSpace(let required, let available):
                return String(
                    format: "外部存储剩余空间不足（需要 %@，当前可用 %@），无法进行读写测速。".localized,
                    LocalizedByteCountFormatter.string(fromByteCount: required),
                    LocalizedByteCountFormatter.string(fromByteCount: available)
                )
            case .ioFailed(let detail):
                return String(format: "读写测速失败：%@".localized, detail)
            }
        }
    }

    static let localSampleBytes: Int64 = 256 * 1024 * 1024
    static let networkSampleBytes: Int64 = 64 * 1024 * 1024
    static let chunkSize = 1024 * 1024
    static let persistedDefaultsKey = "externalDriveSpeedBenchmarks"

    /// Read-only lookup of a previously recorded on-demand benchmark for a drive.
    static func cachedResult(
        for directory: URL,
        volumeUUID: String? = nil,
        defaults: UserDefaults = .standard
    ) -> Result? {
        guard let data = defaults.data(forKey: persistedDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: Result].self, from: data) else {
            return nil
        }
        let resolvedUUID = (volumeUUID ?? DiskUtility.mountedVolumeUUID(at: directory))?.uppercased()
        if let resolvedUUID, let hit = decoded[resolvedUUID] {
            return hit
        }
        let standardized = directory.standardizedFileURL.path
        if let hit = decoded[standardized] {
            return hit
        }
        if let mountPoint = DiskUtility.mountedVolumePath(containing: directory),
           let hit = decoded[mountPoint] {
            return hit
        }
        return nil
    }

    static func recommendedSampleBytes(for fileSystem: BackingDestinationFileSystem?) -> Int64 {
        if let fileSystem, fileSystem.isNetworkFileSystem {
            return networkSampleBytes
        }
        return localSampleBytes
    }

    static func sampleSizeLabel(for fileSystem: BackingDestinationFileSystem?) -> String {
        if let fileSystem, fileSystem.isNetworkFileSystem {
            return "64 MB"
        }
        return "256 MB"
    }

    /// Runs a single sequential write followed by an uncached sequential read.
    /// Deletes the temporary file before returning on every path (success, error, or cancellation).
    func measure(in directory: URL, sampleBytes: Int64? = nil) async throws -> Result {
        let targetDir = directory.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetDir.path, isDirectory: &isDir),
              isDir.boolValue else {
            throw BenchmarkError.directoryUnavailable
        }
        let detectedFS = BackingEngineRouter.detectFileSystem(at: targetDir)
        let bytesToTest = max(Int64(Self.chunkSize), sampleBytes ?? Self.recommendedSampleBytes(for: detectedFS))
        // Require at least 2x sample size free so testing never pushes a drive to 100%.
        let requiredFree = bytesToTest * 2
        if let available = DiskUtility.availableCapacity(at: targetDir), available < requiredFree {
            throw BenchmarkError.insufficientFreeSpace(requiredBytes: requiredFree, availableBytes: available)
        }

        let tempFile = targetDir.appendingPathComponent(".appports-speed-test-\(UUID().uuidString).tmp")
        AppLogger.shared.logContext("开始按需读写测速", details: [
            ("directory", targetDir.path),
            ("sample_bytes", String(bytesToTest)),
            ("filesystem", detectedFS?.displayName ?? "unknown")
        ])

        let worker = Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: tempFile) }

            let writeDuration = try Self.runWritePass(at: tempFile, totalBytes: bytesToTest)
            try Task.checkCancellation()
            let readDuration = try Self.runReadPass(at: tempFile, totalBytes: bytesToTest)

            let writeRate = Double(bytesToTest) / max(writeDuration, 0.001)
            let readRate = Double(bytesToTest) / max(readDuration, 0.001)
            let result = Result(
                writeBytesPerSecond: writeRate,
                readBytesPerSecond: readRate,
                sampleBytes: bytesToTest,
                measuredAt: Date()
            )
            AppLogger.shared.logContext("按需读写测速完成", details: [
                ("directory", targetDir.path),
                ("write_mbps", String(format: "%.1f", result.writeMBPerSecond)),
                ("read_mbps", String(format: "%.1f", result.readMBPerSecond))
            ])
            return result
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func runWritePass(at fileURL: URL, totalBytes: Int64) throws -> TimeInterval {
        let fd = try POSIXRetry.open(
            fileURL.path,
            flags: O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC,
            mode: S_IRUSR | S_IWUSR,
            checkpoint: { try Task.checkCancellation() }
        )
        guard fd >= 0 else {
            throw BenchmarkError.ioFailed(String(cString: strerror(errno)))
        }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)

        // Non-zero deterministic pattern prevents sparse/zero-page compression shortcuts.
        var pattern = [UInt8](repeating: 0, count: chunkSize)
        for index in pattern.indices {
            pattern[index] = UInt8((index &* 31 &+ 17) & 0xFF)
        }

        let start = CFAbsoluteTimeGetCurrent()
        var remaining = totalBytes
        try pattern.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while remaining > 0 {
                try Task.checkCancellation()
                let step = Int(min(Int64(chunkSize), remaining))
                var written = 0
                while written < step {
                    let count = write(fd, base.advanced(by: written), step - written)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw BenchmarkError.ioFailed(String(cString: strerror(errno)))
                    }
                    written += count
                }
                remaining -= Int64(step)
            }
        }
        if try POSIXRetry.callInt32(checkpoint: { try Task.checkCancellation() }, { fsync(fd) }) != 0 {
            throw BenchmarkError.ioFailed(String(cString: strerror(errno)))
        }
        return CFAbsoluteTimeGetCurrent() - start
    }

    private static func runReadPass(at fileURL: URL, totalBytes: Int64) throws -> TimeInterval {
        let fd = try POSIXRetry.open(
            fileURL.path,
            flags: O_RDONLY | O_CLOEXEC,
            checkpoint: { try Task.checkCancellation() }
        )
        guard fd >= 0 else {
            throw BenchmarkError.ioFailed(String(cString: strerror(errno)))
        }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        let start = CFAbsoluteTimeGetCurrent()
        var remaining = totalBytes
        try buffer.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while remaining > 0 {
                try Task.checkCancellation()
                let step = Int(min(Int64(chunkSize), remaining))
                let count = read(fd, base, step)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw BenchmarkError.ioFailed(String(cString: strerror(errno)))
                }
                if count == 0 { break }
                remaining -= Int64(count)
            }
        }
        return CFAbsoluteTimeGetCurrent() - start
    }
}
