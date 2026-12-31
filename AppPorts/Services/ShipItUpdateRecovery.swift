import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

/// Finishes a failed ShipIt installation without deleting either updater copy.
final class ShipItUpdateRecovery: @unchecked Sendable {
    enum Step: Sendable {
        case waiting, preparing, copying, verifying, switching, refreshing, finishing, rollingBack, cleaning
        var message: String {
            switch self {
            case .waiting: return "等待更新器或其他操作结束。".localized
            case .preparing: return "正在检查更新副本。".localized
            case .copying: return "正在复制新版应用。".localized
            case .verifying: return "正在校验应用完整性和签名。".localized
            case .switching: return "正在切换应用版本。".localized
            case .refreshing: return "正在刷新本机启动入口。".localized
            case .finishing: return "正在完成更新状态收尾。".localized
            case .rollingBack: return "正在恢复更新前的应用。".localized
            case .cleaning: return "正在清理本次更新的缓存和临时文件。".localized
            }
        }
    }
    typealias Reporter = @Sendable (Step) async -> Void
    struct RejectedUpdate: LocalizedError {
        let identity: DataPathIdentity
        var errorDescription: String? { "新版签名校验失败。".localized }
    }
    enum Activity: Sendable { case idle, updaterRunning, applicationRunning }
    struct Request: Codable, Equatable, Sendable {
        let updateBundleURL: URL
        let targetBundleURL: URL
        let bundleIdentifier: String
        let launchAfterInstallation: Bool
    }

    struct Candidate: Codable, Equatable, Sendable {
        let record: AppSearchRecord
        let request: Request
        let requestBytes: Data
        let stateURL: URL
        // The first recovery keeps the key used by already-installed guardians.
        var recoveryNumber: Int?
        var key: String {
            let requestKey = SHA256.hash(data: requestBytes).map { String(format: "%02x", $0) }.joined()
            return recoveryNumber.map { "\(requestKey)-\($0)" } ?? requestKey
        }
    }

    struct Receipt: Codable {
        struct Replacement: Codable {
            let identity: DataPathIdentity
            let backup: URL
        }
        let candidate: Candidate
        let parentIdentity: DataPathIdentity
        let stage: URL
        var stageIdentity: DataPathIdentity?
        var ready = false
        var complete = false
        var replacement: Replacement?
        var quitRequested: Bool?
        var installerStateCleaned: Bool?
        var handledInstallStart: String?
    }

    let records: AppSearchRecordStore
    let caches: URL
    let directory: URL
    let launchLocks: URL
    let operationLock: OperationLock
    let ejectionPauses: DiskEjectionPauseStore
    let validate: @Sendable (URL, String) throws -> Void
    let busy: @Sendable (String, URL) async throws -> Activity
    let refresh: @Sendable (AppSearchRecord) async throws -> Void
    private let launch: @Sendable (URL) async throws -> Void
    let sameDeveloper: @Sendable (URL, URL) throws -> Void
    let quit: @Sendable (String, URL) async -> Void
    let clearInstallerState: @Sendable (Candidate) throws -> Void
    let stopInstaller: @Sendable (Candidate) throws -> Void

    init(records: AppSearchRecordStore = .shared,
         caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
         directory: URL = WriterAdmission.defaultDataDirectory.appendingPathComponent("shipit-recovery"),
         launchLocks: URL = ApplicationLaunchGate.defaultDirectory,
         operationLock: OperationLock = OperationLock(),
         ejectionPauses: DiskEjectionPauseStore? = nil,
         validate: @escaping @Sendable (URL, String) throws -> Void = { try ShipItUpdateRecovery.validateApplication(at: $0, identifier: $1) },
         busy: (@Sendable (String, URL) async throws -> Activity)? = nil,
         refresh: @escaping @Sendable (AppSearchRecord) async throws -> Void = { try await ShipItUpdateRecovery.refreshPortal($0) },
         launch: @escaping @Sendable (URL) async throws -> Void = { try await ShipItUpdateRecovery.launchApplication(at: $0) },
         sameDeveloper: @escaping @Sendable (URL, URL) throws -> Void = { try ShipItUpdateRecovery.requireSameDeveloper(old: $0, new: $1) },
         quit: @escaping @Sendable (String, URL) async -> Void = { await ShipItUpdateRecovery.requestQuit(identifier: $0, target: $1) },
         clearInstallerState: @escaping @Sendable (Candidate) throws -> Void = { try ShipItInstallerState.clear(for: $0) },
         stopInstaller: @escaping @Sendable (Candidate) throws -> Void = { try ShipItUpdateRecovery.stopInstallerJob($0) }) {
        self.records = records; self.caches = caches; self.directory = directory
        self.launchLocks = launchLocks; self.operationLock = operationLock
        self.ejectionPauses = ejectionPauses ?? DiskEjectionPauseStore(directory: directory.deletingLastPathComponent())
        self.validate = validate
        self.busy = busy ?? { identifier, target in
            try await ShipItUpdateRecovery.activity(identifier: identifier, target: target, cacheDirectory: caches)
        }
        self.refresh = refresh; self.launch = launch
        self.sameDeveloper = sameDeveloper; self.quit = quit; self.clearInstallerState = clearInstallerState
        self.stopInstaller = stopInstaller
    }

    var cacheDirectory: URL { caches }

    struct SkipObservation: Equatable, Sendable {
        enum Reason: String, Sendable {
            case portalMismatch = "portal_mismatch"
            case targetParentMissing = "target_parent_missing"
            case targetParentNotCanonical = "target_parent_not_canonical"
            case volumeUUIDMismatch = "volume_uuid_mismatch"
            case missingStateFile = "missing_state_file"
            case invalidStateFormat = "invalid_state_format"
            case bundleIdentifierMismatch = "bundle_identifier_mismatch"
            case targetPathMismatch = "target_path_mismatch"
            case updateBundleOutsideCache = "update_bundle_outside_cache"
            case missingStderrLog = "missing_stderr_log"
            case missingInstallMarker = "missing_install_marker"
            case missingQuitMarker = "missing_quit_marker"
            case unrecognizedErrorMarker = "unrecognized_error_marker"
            case logTargetMismatch = "log_target_mismatch"
            case logOlderThanState = "log_older_than_state"
            case receiptMismatch = "receipt_mismatch"
            case alreadyCompleted = "already_completed"
            case notNewerThanTarget = "not_newer_than_target"
            case rollbackPending = "rollback_pending"
            case volumeEjectionPaused = "volume_ejection_paused"
        }

        let bundleIdentifier: String
        let reason: Reason
        let fingerprint: String
    }

    struct CandidateScan: Equatable, Sendable {
        let candidates: [Candidate]
        let skips: [SkipObservation]
    }

    func monitoredBundleIdentifiers() throws -> Set<String> {
        Set(try records.records().filter { !$0.isRestored && $0.expectsLocalEntry }
            .compactMap(\.targetBundleIdentifier).filter(Self.validIdentifier))
    }

    func isVolumePausedOrUnmounting(
        volumeUUID: String?,
        externalPath: String,
        excludedVolumePaths: Set<String> = []
    ) -> Bool {
        if excludedVolumePaths.contains(where: { DiskEjectionController.path(externalPath, isWithin: $0) }) {
            return true
        }
        do {
            return try ejectionPauses.snapshot().blocks(
                volumeUUIDs: [volumeUUID],
                paths: [externalPath]
            )
        } catch {
            AppLogger.shared.logError("读取外盘弹出暂停状态失败，已保守暂停更新守护操作", error: error)
            return true
        }
    }

    func candidates(excludedVolumePaths: Set<String> = []) throws -> [Candidate] {
        try scanCandidates(excludedVolumePaths: excludedVolumePaths).candidates
    }

    func scanCandidates(excludedVolumePaths: Set<String> = []) throws -> CandidateScan {
        var result: [Candidate] = []
        var skips: [SkipObservation] = []
        for record in try records.records() {
            do {
                switch try inspectInstallation(for: record, excludedVolumePaths: excludedVolumePaths) {
                case .none:
                    continue
                case .skipped(let skip):
                    if let skip { skips.append(skip) }
                    continue
                case .matched(let (candidate, saved, _)):
                    let identifier = candidate.request.bundleIdentifier
                    let cache = candidate.stateURL.deletingLastPathComponent()
                    if hasRollbackRequest(candidate) {
                        skips.append(makeSkip(identifier: identifier, cache: cache, reason: .rollbackPending))
                        continue
                    }
                    if let saved {
                        if saved.complete, try !ownsCompletedUpdate(candidate) {
                            skips.append(makeSkip(identifier: identifier, cache: cache, reason: .alreadyCompleted))
                            continue
                        }
                    } else if try SignatureSnapshot.entryExists(candidate.request.targetBundleURL), !Self.isNewer(candidate) {
                        skips.append(makeSkip(identifier: identifier, cache: cache, reason: .notNewerThanTarget))
                        continue
                    }
                    result.append(candidate)
                }
            } catch {
                AppLogger.shared.logContext("跳过无法检查的 ShipIt 更新记录",
                    details: [("bundle_id", record.targetBundleIdentifier), ("error", error.localizedDescription)], level: "DIAG")
            }
        }
        return CandidateScan(candidates: result, skips: skips)
    }

    /// A missing target alone is not an update failure (unplug, Finder deletion, normal swap).
    func candidate(for record: AppSearchRecord) throws -> Candidate? {
        try installation(for: record)?.candidate
    }

    private typealias Installation = (candidate: Candidate, receipt: Receipt?, start: String?)

    private enum InspectionResult {
        case matched(Installation)
        case skipped(SkipObservation?)
        case none
    }

    private func installation(for record: AppSearchRecord) throws -> Installation? {
        guard case .matched(let found) = try inspectInstallation(for: record) else { return nil }
        return found
    }

    private func inspectInstallation(for record: AppSearchRecord, excludedVolumePaths: Set<String> = []) throws -> InspectionResult {
        guard !record.isRestored, record.expectsLocalEntry,
              let identifier = record.targetBundleIdentifier, Self.validIdentifier(identifier),
              let uuid = record.volumeUUID, !uuid.isEmpty else { return .none }
        let local = URL(fileURLWithPath: record.localPath)
        let target = URL(fileURLWithPath: record.externalPath)
        let cache = caches.appendingPathComponent(identifier + ".ShipIt")
        let state = cache.appendingPathComponent("ShipItState.plist")
        let log = cache.appendingPathComponent("ShipIt_stderr.log")
        if isVolumePausedOrUnmounting(volumeUUID: uuid, externalPath: target.path, excludedVolumePaths: excludedVolumePaths) {
            return skipIfActive(identifier: identifier, cache: cache, reason: .volumeEjectionPaused)
        }
        guard AppPortalMaintenance.entries(at: local).contains(where: { Self.pathsMatch($0.externalURL.path, target.path) }) else {
            return skipIfActive(identifier: identifier, cache: cache, reason: .portalMismatch)
        }
        guard FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path) else {
            return skipIfActive(identifier: identifier, cache: cache, reason: .targetParentMissing)
        }
        guard target.pathExtension == "app",
              Self.pathsMatch(Self.canonical(target.deletingLastPathComponent()).path, target.deletingLastPathComponent().path) else {
            return skipIfActive(identifier: identifier, cache: cache, reason: .targetParentNotCanonical)
        }
        guard try Self.volume(at: target.deletingLastPathComponent()) == uuid else {
            return skipIfActive(identifier: identifier, cache: cache, reason: .volumeUUIDMismatch)
        }
        guard FileManager.default.fileExists(atPath: state.path) else {
            return skipIfActive(identifier: identifier, cache: cache, reason: .missingStateFile)
        }
        let bytes = try Self.smallFile(state)
        guard let request = try? JSONDecoder().decode(Request.self, from: bytes) else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .invalidStateFormat))
        }
        guard request.bundleIdentifier == identifier else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .bundleIdentifierMismatch))
        }
        guard request.targetBundleURL.isFileURL, request.updateBundleURL.isFileURL,
              Self.pathsMatch(request.targetBundleURL.standardizedFileURL.path, target.path) else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .targetPathMismatch))
        }
        let canonicalUpdate = Self.canonical(request.updateBundleURL).path
        let updatePrefix = Self.canonical(cache).path + "/update."
        guard request.updateBundleURL.pathExtension == "app",
              canonicalUpdate.decomposedStringWithCanonicalMapping.hasPrefix(updatePrefix.decomposedStringWithCanonicalMapping),
              Self.pathsMatch(canonicalUpdate, request.updateBundleURL.standardizedFileURL.path) else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .updateBundleOutsideCache))
        }
        guard FileManager.default.fileExists(atPath: log.path) else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .missingStderrLog))
        }
        guard let installation = try Self.latestInstallationAttempt(in: log) else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .missingInstallMarker))
        }
        let attempt = installation.details
        guard attempt.contains("ShipIt quitting") else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .missingQuitMarker))
        }
        guard attempt.contains("Installation error:") || attempt.contains("Too many attempts to install, aborting update")
                || attempt.contains("Error aborting installation:") else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .unrecognizedErrorMarker))
        }
        // Resumed installs may report only an OSStatus on the final error line.
        // Bind its target using the same attempt's earlier move/rollback messages.
        guard Self.attemptReferencesTarget(attempt, target: target, requestTargetURL: request.targetBundleURL) else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .logTargetMismatch))
        }
        guard try Self.modified(log) >= Self.modified(state) else {
            return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .logOlderThanState))
        }
        var candidate = Candidate(record: record, request: request, requestBytes: bytes, stateURL: state)
        var url = receiptURL(candidate)
        while try SignatureSnapshot.entryExists(url) {
            let saved = try JSONDecoder().decode(Receipt.self, from: Self.smallFile(url))
            guard saved.candidate == candidate else {
                return .skipped(makeSkip(identifier: identifier, cache: cache, reason: .receiptMismatch))
            }
            guard saved.complete, saved.installerStateCleaned == true, !hasRollbackRequest(candidate),
                  try installation.isLater(than: saved, at: url) else {
                return .matched((candidate, saved, installation.timestamp))
            }
            // Only a later ShipIt run can advance past a completed transaction.
            // An interrupted install or rollback must keep its original stage and key.
            var next = candidate
            next.recoveryNumber = (candidate.recoveryNumber ?? 1) + 1
            url = receiptURL(next)
            if try !SignatureSnapshot.entryExists(url), !hasRollbackRequest(next), try ownsCompletedUpdate(candidate) {
                // A later failed run left our installed copy intact. Only the old request needs retiring.
                return .matched((candidate, saved, installation.timestamp))
            }
            candidate = next
        }
        return .matched((candidate, nil, installation.timestamp))
    }

    private func skipIfActive(identifier: String, cache: URL, reason: SkipObservation.Reason) -> InspectionResult {
        let state = cache.appendingPathComponent("ShipItState.plist")
        let log = cache.appendingPathComponent("ShipIt_stderr.log")
        guard FileManager.default.fileExists(atPath: state.path) || FileManager.default.fileExists(atPath: log.path) else {
            return .none
        }
        return .skipped(makeSkip(identifier: identifier, cache: cache, reason: reason))
    }

    private func makeSkip(identifier: String, cache: URL, reason: SkipObservation.Reason) -> SkipObservation {
        SkipObservation(bundleIdentifier: identifier, reason: reason, fingerprint: Self.cacheFingerprint(in: cache))
    }

    private static func cacheFingerprint(in cache: URL) -> String {
        func stamp(_ url: URL) -> String {
            guard let info = try? SignatureSnapshot.info(at: url) else { return "-" }
            return "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec):\(info.st_size)"
        }
        let state = cache.appendingPathComponent("ShipItState.plist")
        let log = cache.appendingPathComponent("ShipIt_stderr.log")
        return "s:\(stamp(state))|l:\(stamp(log))"
    }

    static func pathsMatch(_ left: String, _ right: String) -> Bool {
        let a = URL(fileURLWithPath: left).standardizedFileURL.path
        let b = URL(fileURLWithPath: right).standardizedFileURL.path
        return a == b || a.decomposedStringWithCanonicalMapping == b.decomposedStringWithCanonicalMapping
    }

    static func attemptReferencesTarget(_ attempt: String, target: URL, requestTargetURL: URL) -> Bool {
        let targetPath = target.standardizedFileURL.path
        let rawVariants = Set([
            targetPath,
            targetPath.precomposedStringWithCanonicalMapping,
            targetPath.decomposedStringWithCanonicalMapping
        ])
        for variant in rawVariants where containsPathToken(variant, in: attempt) {
            return true
        }
        if let expression = try? NSRegularExpression(pattern: #"file://[^\s"',;)}\]]+"#) {
            let decomposedTarget = targetPath.decomposedStringWithCanonicalMapping
            let range = NSRange(attempt.startIndex..., in: attempt)
            for match in expression.matches(in: attempt, range: range) {
                guard let tokenRange = Range(match.range, in: attempt) else { continue }
                var raw = String(attempt[tokenRange])
                while raw.hasSuffix(".") { raw.removeLast() }
                guard let parsed = URL(string: raw), parsed.isFileURL else { continue }
                let parsedPath = parsed.standardizedFileURL.path
                if pathsMatch(parsedPath, targetPath)
                    || parsedPath.decomposedStringWithCanonicalMapping.hasPrefix(decomposedTarget + "/") {
                    return true
                }
            }
        }
        var requestString = requestTargetURL.absoluteString
        while requestString.hasSuffix("/") { requestString.removeLast() }
        return containsPathToken(requestString, in: attempt)
    }

    private static func containsPathToken(_ needle: String, in haystack: String) -> Bool {
        guard !needle.isEmpty else { return false }
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            let beforeOK: Bool
            if range.lowerBound == haystack.startIndex {
                beforeOK = true
            } else {
                beforeOK = !isPathContinuationCharacter(haystack[haystack.index(before: range.lowerBound)])
            }
            let afterOK: Bool
            if range.upperBound == haystack.endIndex {
                afterOK = true
            } else {
                let next = haystack[range.upperBound]
                afterOK = next == "/" || !isPathContinuationCharacter(next)
            }
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func isPathContinuationCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "." || character == "-" || character == "_"
    }

    /// Caller owns the foreground operation token; this worker owns the filesystem locks.
    @discardableResult
    func recover(_ candidate: Candidate, previousRejection: DataPathIdentity? = nil,
                 report: @escaping Reporter = { _ in }) async throws -> Bool {
        await report(.waiting)
        var lock: OperationLock? = operationLock.freshInstance()
        guard lock?.tryAcquire() == true else { return false }
        defer { lock?.release() }
        guard !hasRollbackRequest(candidate) else { return false }
        try lock?.recheckWriterAdmission()
        if isVolumePausedOrUnmounting(volumeUUID: candidate.record.volumeUUID, externalPath: candidate.record.externalPath) {
            throw DiskEjectionError.paused
        }
        guard try matchingInstallation(candidate) != nil else { return false }
        let activity = try await busy(candidate.request.bundleIdentifier, candidate.request.targetBundleURL)
        guard activity != .updaterRunning else { return false }
        await report(.preparing)
        if FileManager.default.fileExists(atPath: receiptURL(candidate).path) {
            var saved = try JSONDecoder().decode(Receipt.self, from: Self.smallFile(receiptURL(candidate)))
            if saved.quitRequested == true, activity == .applicationRunning, try !ownsInstalledTarget(candidate) { return false }
            if saved.complete {
                guard try ownsInstalledTarget(candidate) else { return false }
                try validate(candidate.request.targetBundleURL, candidate.request.bundleIdentifier)
                return try withCurrentRequest(candidate, options: .forDeleting) {
                    try stopInstaller(candidate)
                    try clearInstallerState(candidate)
                    if saved.installerStateCleaned != true {
                        saved.installerStateCleaned = true
                        try save(saved)
                    }
                    try FileManager.default.removeItem(at: candidate.stateURL)
                }
            }
        }
        let result: Bool
        do {
            result = try await installWithLaunchProtection(candidate, report: report)
        } catch let rejection as RejectedUpdate where previousRejection == rejection.identity {
            try Task.checkCancellation()
            try prepareAutomaticRollback(candidate, rejected: rejection.identity)
            return false
        }
        // Portal refresh uses the same global lock through AppMigrationService.
        lock?.release()
        lock = nil
        guard result else { return false }
        await report(.refreshing)
        try await refresh(candidate.record)
        let reacquired = operationLock.freshInstance()
        guard reacquired.tryAcquire() else { return false }
        lock = reacquired
        if isVolumePausedOrUnmounting(volumeUUID: candidate.record.volumeUUID, externalPath: candidate.record.externalPath) {
            throw DiskEjectionError.paused
        }
        guard let handled = try matchingInstallation(candidate),
              try ownsInstalledTarget(candidate) else { return false }
        guard try await busy(candidate.request.bundleIdentifier, candidate.request.targetBundleURL) != .updaterRunning else { return false }
        await report(.finishing)
        guard try withCurrentRequest(candidate, perform: {
            try stopInstaller(candidate)
            try clearInstallerState(candidate)
        }) else { return false }
        // A reused request has already consumed its relaunch. Opening again can start ShipIt again.
        if candidate.request.launchAfterInstallation, candidate.recoveryNumber == nil {
            switch try await busy(candidate.request.bundleIdentifier, candidate.request.targetBundleURL) {
            case .updaterRunning: return false
            case .applicationRunning: break
            case .idle: try await launch(candidate.request.targetBundleURL)
            }
        }
        try finish(candidate, handledStart: handled.start)
        // Relaunch may already have prepared a different update. A durable receipt also lets
        // an older or interrupted installation retire its request without relaunching again.
        _ = try withCurrentRequest(candidate, options: .forDeleting) {
            try FileManager.default.removeItem(at: candidate.stateURL)
        }
        AppLogger.shared.logContext("已自动完成 ShipIt 更新恢复", details: [("bundle_id", candidate.request.bundleIdentifier)])
        return true
    }

    private func installWithLaunchProtection(_ candidate: Candidate, report: @escaping Reporter) async throws -> Bool {
        let lease = try ApplicationLaunchGate.acquire(bundleIdentifier: candidate.request.bundleIdentifier,
                                                      migrating: true, directory: launchLocks)
        defer { withExtendedLifetime(lease) {} }
        return try await install(candidate, report: report)
    }

    func ownsInstalledTarget(_ candidate: Candidate) throws -> Bool {
        guard FileManager.default.fileExists(atPath: receiptURL(candidate).path),
              try SignatureSnapshot.entryExists(candidate.request.targetBundleURL) else { return false }
        let receipt = try JSONDecoder().decode(Receipt.self, from: Self.smallFile(receiptURL(candidate)))
        guard receipt.candidate == candidate, receipt.ready,
              let identity = receipt.stageIdentity else { return false }
        return identity.matchesFilesystemObject(try DataPathIdentity.capture(candidate.request.targetBundleURL))
    }

    private func install(_ candidate: Candidate, report: @escaping Reporter) async throws -> Bool {
        let target = candidate.request.targetBundleURL
        let parent = target.deletingLastPathComponent()
        let url = receiptURL(candidate)
        var receipt: Receipt
        if FileManager.default.fileExists(atPath: url.path) {
            receipt = try JSONDecoder().decode(Receipt.self, from: Self.smallFile(url))
            guard receipt.candidate == candidate, !receipt.complete else { return false }
        } else {
            receipt = Receipt(candidate: candidate, parentIdentity: try DataPathIdentity.capture(parent),
                              stage: parent.appendingPathComponent(".appports-shipit-\(UUID().uuidString).app"))
            if try SignatureSnapshot.entryExists(target) {
                guard Self.isNewer(candidate) else { return false }
                try validate(target, candidate.request.bundleIdentifier)
                receipt.replacement = .init(identity: try DataPathIdentity.capture(target),
                    backup: parent.appendingPathComponent(".appports-shipit-backup-\(UUID().uuidString).app"))
            }
            try save(receipt)
        }
        guard receipt.stage.deletingLastPathComponent().path == parent.path,
              receipt.stage.lastPathComponent.hasPrefix(".appports-shipit-"), receipt.stage.pathExtension == "app",
              receipt.parentIdentity.matchesFilesystemObject(try DataPathIdentity.capture(parent)) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if try SignatureSnapshot.entryExists(target) {
            // Rename can succeed before its completion is recorded. Only our exact staged inode resumes.
            if receipt.ready, let identity = receipt.stageIdentity,
               identity.matchesFilesystemObject(try DataPathIdentity.capture(target)) {
                try validate(target, candidate.request.bundleIdentifier)
                try preserveReplacedApplication(receipt)
                return true
            }
            guard let old = receipt.replacement,
                  old.identity.matchesFilesystemObject(try DataPathIdentity.capture(target)), Self.isNewer(candidate) else { return false }
        }
        try verifyIncoming(candidate, replacing: receipt.replacement == nil ? nil : target)
        if !receipt.ready {
            if try SignatureSnapshot.entryExists(receipt.stage) {
                guard let identity = receipt.stageIdentity,
                      identity.matchesFilesystemObject(try DataPathIdentity.capture(receipt.stage)) else {
                    throw CocoaError(.fileWriteFileExists)
                }
                try SignatureSnapshot.remove(receipt.stage)
            }
            try FileManager.default.createDirectory(at: receipt.stage, withIntermediateDirectories: false)
            receipt.stageIdentity = try DataPathIdentity.capture(receipt.stage)
            try save(receipt)
            await report(.copying)
            try SignatureSnapshot.copyContents(from: candidate.request.updateBundleURL, into: receipt.stage)
            await report(.verifying)
            try validate(receipt.stage, candidate.request.bundleIdentifier)
            try DurableFileIO.syncTree(at: receipt.stage)
            receipt.ready = true
            try save(receipt)
        }
        try validate(receipt.stage, candidate.request.bundleIdentifier)
        if let old = receipt.replacement {
            guard try SignatureSnapshot.entryExists(target),
                  old.identity.matchesFilesystemObject(try DataPathIdentity.capture(target)), Self.isNewer(candidate) else { return false }
            try validate(target, candidate.request.bundleIdentifier)
            try sameDeveloper(target, receipt.stage)
        }
        if try await busy(candidate.request.bundleIdentifier, target) == .applicationRunning {
            guard receipt.replacement != nil else { return false }
            if receipt.quitRequested != true {
                receipt.quitRequested = true
                try save(receipt)
                await quit(candidate.request.bundleIdentifier, target)
            }
        }
        guard try matchingInstallation(candidate) != nil,
              receipt.parentIdentity.matchesFilesystemObject(try DataPathIdentity.capture(parent)),
              let identity = receipt.stageIdentity,
              identity.matchesFilesystemObject(try DataPathIdentity.capture(receipt.stage)),
              try await busy(candidate.request.bundleIdentifier, target) == .idle else { return false }
        await report(.switching)
        try Task.checkCancellation()
        try operationLock.recheckWriterAdmission()
        if isVolumePausedOrUnmounting(volumeUUID: candidate.record.volumeUUID, externalPath: candidate.record.externalPath) {
            throw DiskEjectionError.paused
        }
        guard try matchingInstallation(candidate) != nil else { return false }
        let flags: UInt32
        if let old = receipt.replacement {
            guard old.identity.matchesFilesystemObject(try DataPathIdentity.capture(target)), Self.isNewer(candidate) else { return false }
            flags = UInt32(RENAME_SWAP)
        } else { flags = UInt32(RENAME_EXCL) }
        guard renamex_np(receipt.stage.path, target.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try preserveReplacedApplication(receipt)
        return true
    }

    private func preserveReplacedApplication(_ receipt: Receipt) throws {
        guard let old = receipt.replacement else { return }
        guard old.backup.deletingLastPathComponent() == receipt.stage.deletingLastPathComponent(),
              old.backup.lastPathComponent.hasPrefix(".appports-shipit-backup-"), old.backup.pathExtension == "app" else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if try SignatureSnapshot.entryExists(old.backup) {
            guard old.identity.matchesFilesystemObject(try DataPathIdentity.capture(old.backup)) else { throw CocoaError(.fileWriteFileExists) }
            return
        }
        guard old.identity.matchesFilesystemObject(try DataPathIdentity.capture(receipt.stage)) else { throw CocoaError(.fileReadUnknown) }
        guard renamex_np(receipt.stage.path, old.backup.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func isNewer(update new: SignatureAppVersion, than old: SignatureAppVersion) -> Bool {
        let newShort = new.shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldShort = old.shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasNewShort = newShort.map { !$0.isEmpty } ?? false
        let hasOldShort = oldShort.map { !$0.isEmpty } ?? false
        if hasNewShort || hasOldShort {
            guard let left = newShort, !left.isEmpty,
                  let right = oldShort, !right.isEmpty,
                  let comparison = compareVersion(left, right) else { return false }
            if comparison != .orderedSame { return comparison == .orderedDescending }
        }
        guard let left = new.buildVersion, let right = old.buildVersion,
              let comparison = compareVersion(left, right) else { return false }
        return comparison == .orderedDescending
    }

    private static func isNewer(_ candidate: Candidate) -> Bool {
        guard let old = try? SignatureAppVersion.read(at: candidate.request.targetBundleURL),
              let new = try? SignatureAppVersion.read(at: candidate.request.updateBundleURL),
              old.bundleIdentifier == candidate.request.bundleIdentifier, new.bundleIdentifier == old.bundleIdentifier,
              (try? SignatureSnapshot.info(at: candidate.request.targetBundleURL).st_mode & S_IFMT) == S_IFDIR else { return false }
        return isNewer(update: new, than: old)
    }

    private static let compactPrereleaseTags: Set<String> = [
        "a", "alpha", "b", "beta", "rc", "pre", "preview", "dev", "canary", "nightly", "insider", "insiders"
    ]

    private static func prereleaseRank(for tag: String) -> Int? {
        switch tag.lowercased() {
        case "dev", "nightly", "canary": return 10
        case "a", "alpha": return 20
        case "b", "beta": return 30
        case "pre", "preview": return 40
        case "rc": return 50
        default: return nil
        }
    }

    private static func decomposePrerelease(_ value: String) -> (rank: Int?, rest: String) {
        let scalars = value.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex,
              scalars[index].isASCII,
              (scalars[index].value >= 65 && scalars[index].value <= 90)
                || (scalars[index].value >= 97 && scalars[index].value <= 122) {
            index = scalars.index(after: index)
        }
        let tag = String(scalars[..<index])
        guard let rank = prereleaseRank(for: tag) else { return (nil, value) }
        var restStart = index
        if restStart < scalars.endIndex,
           scalars[restStart] == "." || scalars[restStart] == "-" || scalars[restStart] == "_" {
            restStart = scalars.index(after: restStart)
        }
        return (rank, String(scalars[restStart...]))
    }

    private static func comparePrerelease(_ left: String, _ right: String) -> ComparisonResult {
        let lhs = decomposePrerelease(left)
        let rhs = decomposePrerelease(right)
        if let lhsRank = lhs.rank, let rhsRank = rhs.rank {
            if lhsRank != rhsRank { return lhsRank > rhsRank ? .orderedDescending : .orderedAscending }
            if lhs.rest.isEmpty && rhs.rest.isEmpty { return .orderedSame }
            if lhs.rest.isEmpty { return .orderedAscending }
            if rhs.rest.isEmpty { return .orderedDescending }
            return lhs.rest.compare(rhs.rest, options: [.numeric, .caseInsensitive])
        }
        return left.compare(right, options: [.numeric, .caseInsensitive])
    }

    static func compareVersion(_ left: String, _ right: String) -> ComparisonResult? {
        func parseNumericSegments(_ text: Substring) -> [Int]? {
            guard !text.isEmpty else { return nil }
            let rawSegments = text.split(separator: ".", omittingEmptySubsequences: false)
            guard rawSegments.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }) else { return nil }
            let numbers = rawSegments.compactMap { Int($0) }
            guard numbers.count == rawSegments.count else { return nil }
            return numbers
        }

        func parts(_ value: String) -> ([Int], String?)? {
            var core = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !core.isEmpty else { return nil }
            if let plus = core.firstIndex(of: "+") {
                core = String(core[..<plus])
            }
            guard !core.isEmpty else { return nil }
            if let first = core.first, (first == "v" || first == "V"),
               core.count >= 2 {
                let second = core[core.index(after: core.startIndex)]
                if second.isASCII && second.isNumber {
                    core.removeFirst()
                }
            }
            if let dash = core.firstIndex(of: "-") {
                let first = core[..<dash]
                let suffix = String(core[core.index(after: dash)...])
                guard !suffix.isEmpty, let numbers = parseNumericSegments(first) else { return nil }
                return (numbers, suffix)
            }
            if let numbers = parseNumericSegments(core[...]) {
                return (numbers, nil)
            }
            // Compact prerelease forms without hyphen (e.g. "1.2.0b2", "1.2.0rc1", "1.2.0.beta.3").
            guard let regex = try? NSRegularExpression(pattern: #"^([0-9]+(?:\.[0-9]+)*)\.?([A-Za-z]+(?:[._]?[0-9A-Za-z]+)*)$"#),
                  let match = regex.firstMatch(in: core, range: NSRange(core.startIndex..., in: core)),
                  let numRange = Range(match.range(at: 1), in: core),
                  let tagRange = Range(match.range(at: 2), in: core),
                  let numbers = parseNumericSegments(core[numRange]) else { return nil }
            let suffix = String(core[tagRange])
            let leadingLetters = String(suffix.prefix(while: { $0.isASCII && $0.isLetter })).lowercased()
            guard compactPrereleaseTags.contains(leadingLetters) else { return nil }
            return (numbers, suffix)
        }
        guard let a = parts(left), let b = parts(right) else { return nil }
        for index in 0..<max(a.0.count, b.0.count) {
            let x = index < a.0.count ? a.0[index] : 0, y = index < b.0.count ? b.0[index] : 0
            if x != y { return x > y ? .orderedDescending : .orderedAscending }
        }
        switch (a.1, b.1) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (x?, y?): return comparePrerelease(x, y)
        }
    }

    private func matchingInstallation(_ candidate: Candidate) throws -> Installation? {
        guard !hasRollbackRequest(candidate), try records.records().contains(candidate.record),
              let current = try installation(for: candidate.record), current.candidate == candidate else { return nil }
        return current
    }

    private func ownsCompletedUpdate(_ candidate: Candidate) throws -> Bool {
        guard try ownsInstalledTarget(candidate) else { return false }
        let request = candidate.request
        guard try SignatureSnapshot.entryExists(request.updateBundleURL) else { return true }
        return try SignatureAppVersion.read(at: request.targetBundleURL) == SignatureAppVersion.read(at: request.updateBundleURL)
    }

    /// Squirrel coordinates writes to this shared filename before submitting its next job.
    private func withCurrentRequest(_ candidate: Candidate, options: NSFileCoordinator.WritingOptions = [],
                                    perform: () throws -> Void) throws -> Bool {
        var coordinationError: NSError?
        var result: Result<Bool, Error> = .success(false)
        NSFileCoordinator().coordinate(writingItemAt: candidate.stateURL, options: options, error: &coordinationError) { url in
            result = Result {
                guard url.standardizedFileURL == candidate.stateURL.standardizedFileURL,
                      try matchingInstallation(candidate) != nil, try ownsCompletedUpdate(candidate) else { return false }
                try operationLock.recheckWriterAdmission()
                try perform()
                return true
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private func receiptURL(_ candidate: Candidate) -> URL { directory.appendingPathComponent(candidate.key + ".json") }

    private func save(_ receipt: Receipt) throws {
        try operationLock.recheckWriterAdmission()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try DurableFileIO.write(try JSONEncoder().encode(receipt), to: receiptURL(receipt.candidate))
    }

    private func finish(_ candidate: Candidate, handledStart: String?) throws {
        // Keep the lock through launch and completion, so another worker cannot defer bookkeeping.
        var receipt = try JSONDecoder().decode(Receipt.self, from: Self.smallFile(receiptURL(candidate)))
        receipt.complete = true
        receipt.installerStateCleaned = true
        receipt.handledInstallStart = handledStart
        try save(receipt)
    }

    struct InstallationAttempt {
        let details: String
        let timestamp: String?

        func isLater(than receipt: Receipt, at url: URL) throws -> Bool {
            guard let timestamp else { return false }
            // Compare ShipIt's own fixed-width local stamps, even when relaunch starts
            // the next installation before the guardian finishes writing this receipt.
            if let previous = receipt.handledInstallStart { return timestamp > previous }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
            guard let start = formatter.date(from: timestamp),
                  let completion = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            return start > completion
        }
    }

    static func latestInstallationAttempt(in log: URL) throws -> InstallationAttempt? {
        let tail = try SignatureRecordFile.tail(at: log, maxBytes: 1_048_576)
        // The window can start inside a UTF-8 character or a previous attempt.
        let marker = Data("Detected this as an install request".utf8)
        guard let start = tail.range(of: marker, options: .backwards),
              let details = String(data: tail[start.upperBound...], encoding: .utf8) else { return nil }
        let preceding = tail[..<start.lowerBound]
        let lineStart = preceding.lastIndex(of: 0x0a).map { $0 + 1 } ?? preceding.startIndex
        return InstallationAttempt(details: details, timestamp: installationStart(in: preceding[lineStart...]))
    }

    private static func installationStart(in prefix: Data) -> String? {
        guard prefix.count <= 80, let header = String(data: prefix, encoding: .utf8),
              header.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3} ShipIt\[[0-9]+:[0-9]+\] $"#,
                           options: .regularExpression) != nil else { return nil }
        return String(header.prefix(23))
    }

    static func smallFile(_ url: URL) throws -> Data {
        let info = try SignatureSnapshot.info(at: url)
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= 1_048_576 else { throw CocoaError(.fileReadTooLarge) }
        return try SignatureRecordFile.data(at: url)
    }

    private static func canonical(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }
    private static func volume(at url: URL) throws -> String? {
        var fresh = url; fresh.removeAllCachedResourceValues()
        return try fresh.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }
    private static func modified(_ url: URL) throws -> Date {
        try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
    }
    private static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_").contains($0) }
    }

    static func validateApplication(at app: URL, identifier: String) throws {
        guard validIdentifier(identifier), try SignatureAppVersion.read(at: app).bundleIdentifier == identifier,
              try SignatureSnapshot.info(at: app).st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileReadCorruptFile) }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let expression = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and identifier \"\(identifier)\""
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    /// Only a definitive signing failure on the downloaded bundle can initiate automatic rollback.
    func verifyIncoming(_ candidate: Candidate, replacing old: URL?) throws {
        let app = candidate.request.updateBundleURL
        let identity = try DataPathIdentity.capture(app)
        do {
            try validate(app, candidate.request.bundleIdentifier)
            if let old { try sameDeveloper(old, app) }
        } catch let error as NSError {
            let rejected = [errSecCSReqFailed, errSecCSSignatureFailed, errSecCSUnsigned,
                            errSecCSBadResource, errSecCSResourcesInvalid, errSecCSBadNestedCode,
                            errSecCSUnsignedNestedCode, errSecCSInfoPlistFailed, errSecCSBadMainExecutable,
                            errSecCSUnsealedAppRoot, errSecCSUnsealedFrameworkRoot]
            guard error.domain == NSOSStatusErrorDomain, rejected.contains(where: { Int($0) == error.code }),
                  identity.matchesFilesystemObject(try DataPathIdentity.capture(app)) else { throw error }
            throw RejectedUpdate(identity: identity)
        }
    }

    enum ShipItProcessMatch: Equatable, Sendable {
        case matchingTarget
        case confirmedOtherApp
        case unknown
    }

    private static let shipItIdentifierPattern = try! NSRegularExpression(
        pattern: #"(?:^|[\s/])([A-Za-z0-9][A-Za-z0-9._-]*\.[A-Za-z0-9_-]+)\.ShipIt(?=$|[\s/])"#
    )

    static func classifyShipItProcess(
        commandLine: String,
        identifier: String,
        target: URL,
        cacheDirectory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
        bundleIdentifierReader: (URL) -> String? = { try? SignatureAppVersion.read(at: $0).bundleIdentifier }
    ) -> ShipItProcessMatch {
        let trimmed = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unknown }

        let targetIDLower = identifier.lowercased()
        let expectedCacheDir = cacheDirectory.appendingPathComponent(identifier + ".ShipIt").standardizedFileURL.path
        let resolvedCacheDir = cacheDirectory.appendingPathComponent(identifier + ".ShipIt").resolvingSymlinksInPath().standardizedFileURL.path
        let targetPaths = Set([
            target.standardizedFileURL.path,
            target.resolvingSymlinksInPath().standardizedFileURL.path
        ])

        // 1. Check explicit target cache directory or target bundle path references first.
        for candidatePath in Set([expectedCacheDir, resolvedCacheDir]) where !candidatePath.isEmpty {
            if commandLineContainsPathPrefix(trimmed, path: candidatePath) {
                return .matchingTarget
            }
        }
        for targetPath in targetPaths where !targetPath.isEmpty {
            if commandLineContainsPathPrefix(trimmed, path: targetPath) {
                return .matchingTarget
            }
        }

        // 2. Check enclosing host `.app` bundle at argv[0] (supports spaces in volume or app names).
        var confirmedDifferentBundleID: String?
        if let appBundlePath = enclosingAppBundlePath(in: trimmed) {
            let appURL = URL(fileURLWithPath: appBundlePath)
            let appCandidates = Set([
                appURL.standardizedFileURL.path,
                appURL.resolvingSymlinksInPath().standardizedFileURL.path
            ])
            if !appCandidates.isDisjoint(with: targetPaths) {
                return .matchingTarget
            }
            if let observedID = bundleIdentifierReader(appURL)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !observedID.isEmpty {
                if observedID.lowercased() == targetIDLower {
                    return .matchingTarget
                }
                confirmedDifferentBundleID = observedID
            }
        }

        // 3. Extract all `<bundleID>.ShipIt` tokens (Mach service label / cache folder name).
        let matches = shipItIdentifierPattern.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed))
        var extractedIDs: [String] = []
        for match in matches {
            if let range = Range(match.range(at: 1), in: trimmed) {
                extractedIDs.append(String(trimmed[range]))
            }
        }
        if extractedIDs.contains(where: { $0.lowercased() == targetIDLower }) {
            return .matchingTarget
        }
        if !extractedIDs.isEmpty || confirmedDifferentBundleID != nil {
            return .confirmedOtherApp
        }

        // Fail-closed whenever process ownership cannot be positively attributed to another app.
        return .unknown
    }

    private static func commandLineContainsPathPrefix(_ commandLine: String, path: String) -> Bool {
        var searchStart = commandLine.startIndex
        while let range = commandLine.range(of: path, range: searchStart..<commandLine.endIndex) {
            let boundaryBefore = range.lowerBound == commandLine.startIndex
                || commandLine[commandLine.index(before: range.lowerBound)].isWhitespace
            let boundaryAfter = range.upperBound == commandLine.endIndex
                || commandLine[range.upperBound] == "/"
                || commandLine[range.upperBound].isWhitespace
            if boundaryBefore && boundaryAfter { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func enclosingAppBundlePath(in commandLine: String) -> String? {
        guard commandLine.hasPrefix("/"),
              let contentsRange = commandLine.range(of: ".app/Contents/") else { return nil }
        let appEnd = commandLine.index(contentsRange.lowerBound, offsetBy: 4)
        return String(commandLine[..<appEnd])
    }

    static func activity(
        identifier: String,
        target: URL,
        cacheDirectory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
        runner: any ShellCommandRunning = ProcessCommandRunner(),
        bundleIdentifierReader: (URL) -> String? = { try? SignatureAppVersion.read(at: $0).bundleIdentifier },
        applicationRunningCheck: @escaping @Sendable (URL, String) async -> Bool = { target, identifier in
            await MigrationApplicationState.isRunning(appURL: target, bundleIdentifier: identifier)
        }
    ) async throws -> Activity {
        // ShipIt is not an NSRunningApplication. Fast-path idle when no ShipIt exists,
        // otherwise attribute each PID via `ps` and fail closed on any unattributable process.
        let pgrep = try await runner.run(
            executable: "/usr/bin/pgrep",
            arguments: ["-u", String(getuid()), "-x", "ShipIt"],
            timeout: 5
        )
        guard !pgrep.timedOut, pgrep.runningProcess == nil, [0, 1].contains(pgrep.status) else {
            throw CocoaError(.executableRuntimeMismatch)
        }
        if pgrep.status == 0 {
            let rawLines = pgrep.stdoutText
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let pids = rawLines.compactMap { pid_t($0) }.filter { $0 > 0 }
            guard !pids.isEmpty, pids.count == rawLines.count else {
                return .updaterRunning
            }
            let ps = try await runner.run(
                executable: "/bin/ps",
                arguments: ["-ww", "-o", "pid=,args=", "-p", pids.map(String.init).joined(separator: ",")],
                timeout: 5
            )
            guard !ps.timedOut, ps.runningProcess == nil else {
                throw CocoaError(.executableRuntimeMismatch)
            }
            let stdoutTrimmed = ps.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            let stderrTrimmed = ps.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if ps.status == 1 && stdoutTrimmed.isEmpty && stderrTrimmed.isEmpty {
                // Every ShipIt PID reported by pgrep exited before ps inspected it.
            } else if ps.status == 0 {
                for line in ps.stdoutText.split(whereSeparator: \.isNewline) {
                    let entry = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !entry.isEmpty else { continue }
                    guard let sep = entry.firstIndex(where: \.isWhitespace),
                          pid_t(entry[..<sep]) != nil else {
                        return .updaterRunning
                    }
                    let args = entry[sep...].trimmingCharacters(in: .whitespacesAndNewlines)
                    let classification = classifyShipItProcess(
                        commandLine: args,
                        identifier: identifier,
                        target: target,
                        cacheDirectory: cacheDirectory,
                        bundleIdentifierReader: bundleIdentifierReader
                    )
                    if classification != .confirmedOtherApp {
                        return .updaterRunning
                    }
                }
            } else {
                throw CocoaError(.executableRuntimeMismatch)
            }
        }
        return await applicationRunningCheck(target, identifier) ? .applicationRunning : .idle
    }

    static func requireSameDeveloper(old: URL, new: URL) throws {
        guard let identity = try SignatureInspector.inspect(at: old).developerIdentity else { throw CocoaError(.fileReadCorruptFile) }
        let status = try SignatureInspector.validityStatus(for: identity, at: new)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    @MainActor
    static func requestQuit(identifier: String, target: URL) async {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == identifier && $0.bundleURL?.standardizedFileURL.path == target.standardizedFileURL.path
        }
        for app in apps { _ = app.terminate() }
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while apps.contains(where: { !$0.isTerminated }), ProcessInfo.processInfo.systemUptime < deadline {
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
        }
    }

    static func refreshPortal(_ record: AppSearchRecord) async throws {
        let local = URL(fileURLWithPath: record.localPath), external = URL(fileURLWithPath: record.externalPath)
        // A user-deleted entry stays deleted. An existing stub already launches by the same path.
        guard AppPortalMaintenance.entries(at: local).contains(where: { Self.pathsMatch($0.externalURL.path, external.path) }) else { return }
        let plist = NSDictionary(contentsOf: local.appendingPathComponent("Contents/Info.plist"))
        guard plist?["CFBundleExecutable"] as? String == "launcher" else { return }
        guard AppMigrationService().refreshStubPortal(at: local, from: external, force: true) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    @MainActor
    static func launchApplication(at app: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}
