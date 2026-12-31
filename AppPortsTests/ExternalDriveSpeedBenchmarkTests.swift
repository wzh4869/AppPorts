import Foundation
import Testing
@testable import AppPorts

struct ExternalDriveSpeedBenchmarkTests {
    private func makeResult(writeMBps: Double, readMBps: Double) -> ExternalDriveSpeedBenchmark.Result {
        ExternalDriveSpeedBenchmark.Result(
            writeBytesPerSecond: writeMBps * 1_000_000,
            readBytesPerSecond: readMBps * 1_000_000,
            sampleBytes: ExternalDriveSpeedBenchmark.localSampleBytes,
            measuredAt: Date()
        )
    }

    @Test func localSpeedRatingTiersAlignWithSlowDriveThreshold() {
        #expect(makeResult(writeMBps: 850, readMBps: 920).speedRating(isNetworkFileSystem: false).tier == .veryFast)
        #expect(makeResult(writeMBps: 499, readMBps: 900).speedRating(isNetworkFileSystem: false).tier == .fast)
        #expect(makeResult(writeMBps: 200, readMBps: 250).speedRating(isNetworkFileSystem: false).tier == .fast)
        #expect(makeResult(writeMBps: 120, readMBps: 199).speedRating(isNetworkFileSystem: false).tier == .moderate)
        #expect(makeResult(writeMBps: BackingRouteInput.slowDriveThresholdMBPerSecond, readMBps: 80)
            .speedRating(isNetworkFileSystem: false).tier == .moderate)
        #expect(makeResult(writeMBps: 49.9, readMBps: 120).speedRating(isNetworkFileSystem: false).tier == .slow)
        #expect(makeResult(writeMBps: 180, readMBps: 30).speedRating(isNetworkFileSystem: false).tier == .slow)
    }

    @Test func networkSpeedRatingUsesNetworkThresholds() {
        #expect(makeResult(writeMBps: 95, readMBps: 110).speedRating(isNetworkFileSystem: true).tier == .fast)
        #expect(makeResult(writeMBps: 45, readMBps: 90).speedRating(isNetworkFileSystem: true).tier == .moderate)
        #expect(makeResult(writeMBps: 18, readMBps: 60).speedRating(isNetworkFileSystem: true).tier == .slow)
    }

    @Test func estimatedTransferDurationFiltersSmallTransfersAndReturnsRange() {
        let fast = makeResult(writeMBps: 1_000, readMBps: 1_200)
        // Below 500 MB threshold -> omitted.
        #expect(fast.estimatedTransferDuration(forBytes: 200 * 1024 * 1024) == nil)
        // Fast drive with 2 GB is under 15s lower / 30s upper -> omitted as noise.
        #expect(fast.estimatedTransferDuration(forBytes: 2 * 1024 * 1024 * 1024) == nil)

        let mid = makeResult(writeMBps: 100, readMBps: 200)
        let estimate = mid.estimatedTransferDuration(forBytes: 20 * 1024 * 1024 * 1024)
        #expect(estimate != nil)
        if let estimate {
            #expect(estimate.minSeconds > 200)
            #expect(estimate.maxSeconds > estimate.minSeconds)
            #expect(!estimate.formattedBulletText.isEmpty)
        }
    }
}
