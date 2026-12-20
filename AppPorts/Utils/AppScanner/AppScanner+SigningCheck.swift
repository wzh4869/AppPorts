import Darwin
import Foundation

extension AppScanner {
    static var defaultBackupDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("AppPorts/signature-backups")
    }

    struct SigningStatus: Equatable, Sendable {
        static let clean = SigningStatus(isResigned: false, signatureReplaced: false)
        static let unavailable = SigningStatus(isResigned: false, signatureReplaced: false, signatureCheckUnavailable: true)
        let isResigned: Bool
        let signatureReplaced: Bool
        var signatureCheckUnavailable = false
    }


    /// 结合签名备份与当前签名判断：是否被 AppPorts 重签过、原始开发者签名是否已被替换。
    /// 只观察当前状态，恢复材料由显式的恢复事务清理。
    func checkSigningStatus(bundleURL: URL?) -> SigningStatus {
        guard let bundleURL else { return .clean }

        // 与签名操作共用解析规则，绝不把本地启动壳的 Ad-hoc 签名当作真实应用的签名。
        guard let realURL = try? CodeSigner.resolveAppURL(at: bundleURL),
              let bundleID = readBundleIdentifier(from: realURL) else {
            // 外置盘离线时仍保留检查入口；备份也始终由显式恢复事务管理。
            if let localID = readBundleIdentifier(from: bundleURL) {
                let originalID = localID.hasSuffix(".appports.stub")
                    ? String(localID.dropLast(".appports.stub".count)) : localID
                if CodeSigner.hasUnavailableSignatureRecord(at: bundleURL, bundleIdentifier: originalID, backupDirectoryURL: backupDirectoryURL) {
                    return .unavailable
                }
            }
            return .clean
        }

        return signingStatus(realAppURL: realURL, bundleID: bundleID) ?? .clean
    }

    func loadFactInventory(using store: SignatureFactStore) throws -> SignatureFactStore.Inventory {
        if shouldCacheFactInventory, let cachedFactInventory {
            return try cachedFactInventory.get()
        }
        let loaded = Result { try store.inventory() }
        if shouldCacheFactInventory {
            cachedFactInventory = loaded
        }
        return try loaded.get()
    }

    func signingStatus(realAppURL: URL, bundleID: String) -> SigningStatus? {
        do {
            let store = SignatureFactStore(backupDirectoryURL: backupDirectoryURL)
            let inventory = try loadFactInventory(using: store)
            if let fact = try store.currentFact(at: realAppURL, inventory: inventory) {
                guard let adHoc = isAdHocSigned(at: realAppURL) else { return .unavailable }
                return SigningStatus(isResigned: adHoc, signatureReplaced: adHoc && fact.signatureWasReplaced)
            }
            let history = SignatureHistoryStore(backupDirectoryURL: backupDirectoryURL)
            guard let backup = try history.read(bundleIdentifier: bundleID),
                  try history.belongs(backup, to: realAppURL) else { return nil }
            if let snapshot = history.snapshotURL(for: backup) {
                // Only small bundle metadata is read here. Full originals are
                // verified lazily by an explicit recovery/cleanup operation.
                guard try SignatureAppVersion.read(at: snapshot) == SignatureAppVersion.read(at: realAppURL) else { return nil }
            } else if backup.applicationIdentity == nil {
                // An old name/path-only record cannot prove which installation
                // or version now occupies that path. Keep its inspection entry.
                return .unavailable
            }
            guard let adHoc = isAdHocSigned(at: realAppURL) else { return .unavailable }
            return SigningStatus(isResigned: adHoc,
                signatureReplaced: CodeSigner.isSignatureReplaced(originalIdentity: backup.signingIdentity, currentlyAdHoc: adHoc))
        } catch { return .unavailable }
    }

    /// 「签名已被替换」的轻量检查：只回答「AppPorts 签过名、现在签名仍是 ad-hoc、原始签名不是」的应用是哪些。
    ///
    /// 与 `scanLocalApps` 的区别是不计算体积、不探测 Sparkle/Electron，因此可以在主界面出现后立刻返回，
    /// 不必等首次完整扫描（实测可达十几分钟）跑完。名单口径与完整扫描一致：
    /// 必须有当前安装的小型事实或匹配的历史记录；应用卸载后不出现在结果里。
    func signatureReplacedApps(searchRoots: [URL]) -> [SignatureReplacedApp] {
        guard CodeSigner.hasSignatureRecords(backupDirectoryURL: backupDirectoryURL) else { return [] }
        cachedFactInventory = nil
        shouldCacheFactInventory = true
        defer {
            shouldCacheFactInventory = false
            cachedFactInventory = nil
        }
        let started = Date()
        var results: [SignatureReplacedApp] = []
        var seen = Set<String>()
        for root in searchRoots {
            for candidate in signatureCheckCandidates(in: root) {
                guard checkSigningStatus(bundleURL: candidate.bundleURL).signatureReplaced else { continue }
                guard seen.insert(candidate.bundleURL.standardizedFileURL.path).inserted else { continue }
                results.append(SignatureReplacedApp(
                    name: candidate.name,
                    bundleURL: candidate.bundleURL,
                    path: candidate.localURL
                ))
            }
        }
        AppLogger.shared.logContext(
            "签名状态快检完成",
            details: [
                ("roots", searchRoots.map(\.path).joined(separator: ", ")),
                ("count", String(results.count)),
                ("elapsed_ms", String(Int(Date().timeIntervalSince(started) * 1000)))
            ]
        )
        return results
    }

    /// 枚举本地应用目录下的应用包，口径与 `scanLocalApps` 的候选枚举一致：
    /// 顶层 `.app`，以及只含一个 `.app` 的文件夹（迁移后的文件夹容器）。
    func signatureCheckCandidates(in root: URL) -> [(localURL: URL, bundleURL: URL, name: String)] {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        var candidates: [(localURL: URL, bundleURL: URL, name: String)] = []
        for itemURL in items {
            if itemURL.pathExtension == "app" {
                candidates.append((localURL: itemURL, bundleURL: itemURL, name: itemURL.lastPathComponent))
                continue
            }
            let innerBundles = appBundlesInsideFolderPortal(at: itemURL)
            if innerBundles.count == 1, let bundleURL = innerBundles.first {
                candidates.append((localURL: itemURL, bundleURL: bundleURL, name: bundleURL.lastPathComponent))
            }
        }
        return candidates
    }

    /// 解析已链接应用的外部真实路径（支持 whole-app symlink 和 stub portal）
    nonisolated func resolveExternalRealApp(from localURL: URL) -> URL? {
        // Whole-app symlink
        if let target = resolveSymlinkDestination(of: localURL) {
            return target
        }

        // Stub Portal：从原生 launcher 的 real_app_path.txt 解析外部路径
        let realAppPathFile = localURL.appendingPathComponent("Contents/Resources/real_app_path.txt")
        if let raw = try? String(contentsOf: realAppPathFile, encoding: .utf8),
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let realPath = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = URL(fileURLWithPath: realPath)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }

        // Stub Portal（旧版 bash launcher）：从 launcher 脚本解析并反转义 REAL_APP='...'
        let launcherPath = localURL.appendingPathComponent("Contents/MacOS/launcher")
        if let path = Self.parseLegacyBashRealAppPath(at: launcherPath) {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }

        return nil
    }

    /// 统一解析旧版 bash stub launcher 中的 `REAL_APP='...'`，还原单引号转义 `'\''`。
    nonisolated static func parseLegacyBashRealAppPath(at launcherURL: URL) -> String? {
        guard let script = try? String(contentsOf: launcherURL, encoding: .utf8) else { return nil }
        return parseLegacyBashRealAppPath(from: script)
    }

    nonisolated static func parseLegacyBashRealAppPath(from script: String) -> String? {
        for rawLine in script.split(whereSeparator: \.isNewline) {
            let assignment = rawLine.trimmingCharacters(in: .whitespaces)
            guard assignment.hasPrefix("REAL_APP='"), assignment.hasSuffix("'"),
                  assignment.count > "REAL_APP=''".count else { continue }
            let raw = String(assignment.dropFirst("REAL_APP='".count).dropLast())
            let unescaped = raw.replacingOccurrences(of: "'\\''", with: "'")
            guard !unescaped.isEmpty else { continue }
            return unescaped
        }
        return nil
    }

    func isAdHocSigned(at appURL: URL) -> Bool? {
        adHocProbe(appURL)
    }

    /// 检查 app 是否为 ad-hoc 签名（非 Developer ID）。
    ///
    /// 三种结果：
    /// - `true`：codesign 正常退出且报告 `Signature=adhoc`
    /// - `false`：codesign 正常退出且报告的签名不是 ad-hoc（例如用户重装后恢复了开发者签名）
    /// - `nil`：**没查出来** —— 启动失败、超时、或 codesign 非零退出。
    ///
    /// `nil` 不能当成 `false`：外置盘繁忙时一条 10 秒超时曾经被当成「签名已恢复」，
    /// 于是 AppPorts 删掉了用户的签名备份，修复入口和「恢复原始签名」一起消失。
    static func probeAdHocSignature(at appURL: URL) -> Bool? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["-dvv", appURL.path]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            AppLogger.shared.logError(
                "isAdHocSigned: 启动 codesign 失败",
                error: error,
                errorCode: "CODESIGN-LAUNCH-FAILED",
                relatedURLs: [("app", appURL)]
            )
            return nil
        }

        let timeoutSeconds: TimeInterval = 10
        let finished = process.waitUntilExit(withTimeout: timeoutSeconds)

        if !finished {
            AppLogger.shared.logContext(
                "isAdHocSigned: codesign 超时，已终止",
                details: [
                    ("app", appURL.path),
                    ("timeout_sec", String(Int(timeoutSeconds)))
                ],
                level: "WARN"
            )
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            AppLogger.shared.logContext(
                "isAdHocSigned: codesign 非零退出，按「没查出来」处理",
                details: [("app", appURL.path), ("status", String(process.terminationStatus))],
                level: "WARN"
            )
            return nil
        }
        if output.contains("Signature=adhoc") { return true }
        if output.components(separatedBy: .newlines).contains(where: { $0.hasPrefix("Authority=") }) { return false }
        return nil
    }
}

extension Process {
    /// 带超时的 waitUntilExit。返回 true 表示正常退出，false 表示超时。
    func waitUntilExit(withTimeout timeout: TimeInterval) -> Bool {
        let deadline = SignatureProbeDeadline()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.setEventHandler { deadline.terminateIfRunning(self) }
        timer.schedule(deadline: .now() + timeout)
        timer.resume()
        // Foundation must observe exit on the thread that launched the process.
        // Waiting elsewhere while blocking this thread can miss its run-loop
        // completion notification, even after the child was already reaped.
        waitUntilExit()
        let finished = deadline.finish()
        timer.cancel()
        return finished
    }
}

private final class SignatureProbeDeadline: @unchecked Sendable {
    let lock = NSLock()
    var completed = false
    var timedOut = false

    func terminateIfRunning(_ process: Process) {
        lock.lock()
        guard !completed, process.isRunning else { lock.unlock(); return }
        timedOut = true
        process.terminate()
        lock.unlock()
        // A child that ignores SIGTERM must not leave the launch thread blocked.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.1) {
            self.lock.lock()
            defer { self.lock.unlock() }
            guard !self.completed, process.isRunning else { return }
            _ = kill(process.processIdentifier, SIGKILL)
        }
    }

    func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        completed = true
        return !timedOut
    }
}
