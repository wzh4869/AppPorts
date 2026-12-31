import Foundation
import Darwin

struct DataDirReadIssue: Equatable, Sendable {
    let url: URL
    let isPermissionDenied: Bool
    let errorDescription: String
    let isExpectedMountPause: Bool

    var requiresAttention: Bool { !isExpectedMountPause }

    init(url: URL, error: Error, pausedMountDirectories: Set<URL> = [],
         isMountPoint: (URL) -> Bool = { DiskUtility.isMountPoint($0) }) {
        self.url = url.standardizedFileURL
        let errors = Self.errorChain(error)
        errorDescription = errors.map { "\($0.localizedDescription) (\($0.domain):\($0.code))" }.joined(separator: "\n")
        isPermissionDenied = errors.contains {
            ($0.domain == NSCocoaErrorDomain && $0.code == CocoaError.fileReadNoPermission.rawValue)
                || ($0.domain == NSPOSIXErrorDomain
                    && [Int(POSIXErrorCode.EACCES.rawValue), Int(POSIXErrorCode.EPERM.rawValue)].contains($0.code))
        }
        // Match only the recorded entry itself; a denied parent or sibling still
        // needs attention. Never follow a replacement symlink or hide a mounted error.
        var info = stat()
        isExpectedMountPause = (isPermissionDenied || error is ManualMountPauseError)
            && pausedMountDirectories.contains(self.url)
            && lstat(self.url.path, &info) == 0
            && info.st_mode & S_IFMT == S_IFDIR
            && MountPointLease.isProtectedMode(info.st_mode & 0o7777)
            && !isMountPoint(self.url)
    }

    static func pausedMountIssue(at url: URL, pausedMountDirectories: Set<URL>,
                                 isMountPoint: (URL) -> Bool) -> DataDirReadIssue? {
        guard pausedMountDirectories.contains(url.standardizedFileURL) else { return nil }
        let issue = DataDirReadIssue(url: url, error: ManualMountPauseError.paused,
                                    pausedMountDirectories: pausedMountDirectories, isMountPoint: isMountPoint)
        return issue.isExpectedMountPause ? issue : nil
    }

    static func isMissingFile(_ error: Error) -> Bool {
        errorChain(error).contains {
            ($0.domain == NSCocoaErrorDomain
                && [CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue].contains($0.code))
                || ($0.domain == NSPOSIXErrorDomain && $0.code == Int(POSIXErrorCode.ENOENT.rawValue))
        }
    }

    private static func errorChain(_ error: Error) -> [NSError] {
        var chain = [error as NSError]
        while chain.count < 8, let underlying = chain.last?.userInfo[NSUnderlyingErrorKey] as? NSError {
            chain.append(underlying)
        }
        return chain
    }
}

struct DataDirScanResult: Sendable {
    let items: [DataDirItem]
    let readIssues: [DataDirReadIssue]
    var identityIssue: AppIdentityIssue? = nil
    var pausedMountDirectories: Set<URL> = []
    var sizeCachePolicy: AppDataSizeCachePolicy = .empty
}

struct DirectorySizeResult: Sendable {
    var bytes: Int64 = 0
    var allocatedBytes: Int64? = nil
    var readIssues: [DataDirReadIssue] = []

    var isComplete: Bool { readIssues.isEmpty }

    var formattedSize: String {
        let formattedBytes = LocalizedByteCountFormatter.string(fromByteCount: bytes)
        if isComplete { return formattedBytes }
        if bytes == 0, !readIssues.isEmpty, readIssues.allSatisfy(\.isExpectedMountPause) { return "—" }
        return bytes > 0
            ? String(format: "至少 %@".localized, formattedBytes)
            : "无法读取".localized
    }

    static func combine(_ results: [DirectorySizeResult]) -> DirectorySizeResult {
        var totalBytes: Int64 = 0
        var totalAllocated: Int64 = 0
        var allHaveAllocated = !results.isEmpty
        var issues: [DataDirReadIssue] = []
        for item in results {
            totalBytes += item.bytes
            if let allocated = item.allocatedBytes {
                totalAllocated += allocated
            } else if item.bytes > 0 {
                allHaveAllocated = false
            }
            issues += item.readIssues
        }
        return DirectorySizeResult(
            bytes: totalBytes,
            allocatedBytes: allHaveAllocated ? totalAllocated : nil,
            readIssues: issues
        )
    }
}

enum DirectorySizeDisplay {
    /// Minimum absolute (64 MiB) and relative (20%) divergence between logical file length
    /// and physical on-disk allocation before rendering the secondary "占盘" caption.
    static let minimumAbsoluteDifferenceBytes: Int64 = 64 * 1024 * 1024
    static let minimumRelativeDifference: Double = 0.20

    static func shouldShowAllocatedSubtitle(logicalBytes: Int64, allocatedBytes: Int64?) -> Bool {
        guard logicalBytes > 0, let allocatedBytes, allocatedBytes >= 0 else { return false }
        let diff = abs(logicalBytes - allocatedBytes)
        guard diff >= minimumAbsoluteDifferenceBytes else { return false }
        let baseline = max(logicalBytes, allocatedBytes)
        guard Double(diff) / Double(baseline) >= minimumRelativeDifference else { return false }
        return LocalizedByteCountFormatter.string(fromByteCount: logicalBytes)
            != LocalizedByteCountFormatter.string(fromByteCount: allocatedBytes)
    }

    static func allocatedSubtitle(logicalBytes: Int64, allocatedBytes: Int64?) -> String? {
        guard shouldShowAllocatedSubtitle(logicalBytes: logicalBytes, allocatedBytes: allocatedBytes),
              let allocatedBytes else { return nil }
        return String(format: "占盘 %@".localized, LocalizedByteCountFormatter.string(fromByteCount: allocatedBytes))
    }
}
