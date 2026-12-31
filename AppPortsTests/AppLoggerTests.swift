import Darwin
import XCTest
@testable import AppPorts

final class AppLoggerTests: XCTestCase {
    private let fileManager = FileManager.default
    private var defaultsSuiteName: String?
    private var logger: AppLogger!
    private var tempRootURL: URL?

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRootURL = fileManager.temporaryDirectory.appendingPathComponent("AppLoggerTests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: XCTUnwrap(tempRootURL), withIntermediateDirectories: true)
        let suiteName = "AppLoggerTests.\(UUID().uuidString)"
        defaultsSuiteName = suiteName
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set(try XCTUnwrap(tempRootURL).appendingPathComponent("AppPorts_Log.txt").path, forKey: "LogFilePath")
        defaults.set(true, forKey: "LogEnabled")
        defaults.set(8 * 1024 * 1024, forKey: "MaxLogSizeBytes")
        logger = AppLogger(userDefaults: defaults)
    }

    override func tearDownWithError() throws {
        logger = nil
        if let defaultsSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }

        if let tempRootURL {
            try? fileManager.removeItem(at: tempRootURL)
        }

        try super.tearDownWithError()
    }

    func testOperationFailureExportsAssociationAndNativeCauseWithRedactedPaths() throws {
        let root = try XCTUnwrap(tempRootURL)
        let recordID = UUID()
        let failure = OperationBlockage(reason: .signaturePreparation,
            applicationURL: URL(fileURLWithPath: "/Users/alice/Private Project/Example.app"),
            blockingOperationID: recordID, blockingPhase: "prepared",
            recordURL: URL(fileURLWithPath: "/Volumes/Private Backup/SignatureBackups/record.plist"),
            underlyingError: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)))
        let wrapped = NSError(domain: "SyntheticWrapper", code: 99, userInfo: [NSUnderlyingErrorKey: failure as NSError])
        logger.logOperationFailure(category: "signature", operationID: "native-attempt", error: failure, stage: "preparing")
        logger.logOperationFailure(category: "signature", operationID: "wrapped-attempt", error: wrapped, stage: "verifying")
        let summaries = logger.recentOperationSummariesSnapshot()
        let native = try XCTUnwrap(summaries.first { $0.operationID == "native-attempt" })
        let nested = try XCTUnwrap(summaries.first { $0.operationID == "wrapped-attempt" })
        XCTAssertEqual(native.errorCode, failure.diagnosticCode)
        XCTAssertEqual(native.details["failure_stage"], "preparing")
        XCTAssertEqual(native.details["cause_blocking_operation_id"], recordID.uuidString)
        XCTAssertEqual(native.details["cause_blocking_phase"], "prepared")
        XCTAssertEqual(native.details["cause_underlying_domain"], NSPOSIXErrorDomain)
        XCTAssertEqual(native.details["cause_underlying_code"], String(EACCES))
        XCTAssertEqual(nested.errorCode, failure.diagnosticCode)
        XCTAssertEqual(nested.details["cause_underlying_blocking_operation_id"], recordID.uuidString)
        let export = root.appendingPathComponent("StructuredExport")
        try fileManager.createDirectory(at: export, withIntermediateDirectories: false)
        let package = try logger.buildDiagnosticPackage(in: export)
        let log = try String(contentsOf: package.appendingPathComponent("AppPorts_Log.share-safe.txt"))
        let json = try String(contentsOf: package.appendingPathComponent("recent-failures.json"))
        for text in [log, json] {
            XCTAssertTrue(text.contains(recordID.uuidString))
            XCTAssertTrue(text.contains(failure.diagnosticCode))
            XCTAssertFalse(text.contains("/Users/alice"))
            XCTAssertFalse(text.contains("Private Backup"))
        }
    }

    func testRedactedDiagnosticTextMasksUserAndVolumePaths() {
        let raw = """
        home=/Users/alice/Library/Application Support/AppPorts
        volume=/Volumes/Alice Private Disk/Apps/Foo.app
        volume_root=/Volumes/Alice Private Disk
        custom_home=/Users/Private Test User/Desktop/Foo.app
        url=file:///Volumes/Alice%20Private%20Disk/Apps/Foo.app
        volume: Alice Private Disk
        卷名称: Alice Private Disk
        [2026-03-12 20:00:00] [DISK] [session:TEST] [pid:1]   Volume Name: Alice Private Disk
        """

        let redactedDefault = logger.redactedDiagnosticText(from: raw)
        XCTAssertFalse(redactedDefault.contains("/Users/alice"))
        XCTAssertTrue(redactedDefault.contains("/Users/<redacted-user>/Library/Application Support/AppPorts"))
        XCTAssertFalse(redactedDefault.contains("Private Disk"))
        XCTAssertFalse(redactedDefault.contains("Private Test User"))
        XCTAssertFalse(redactedDefault.contains("Alice%20Private%20Disk"))
        XCTAssertFalse(redactedDefault.contains("/Apps/"))
        XCTAssertTrue(redactedDefault.contains("/Foo.app"))
        XCTAssertTrue(redactedDefault.contains("volume_root=/Volumes/<redacted-volume>\n"))
        XCTAssertTrue(redactedDefault.contains("custom_home=/Users/<redacted-user>/Desktop/Foo.app"))
        XCTAssertTrue(redactedDefault.contains("Volume Name: <redacted-volume>"))

        let redactedFullPaths = logger.redactedDiagnosticText(from: raw, includeFullFileNames: true)
        XCTAssertFalse(redactedFullPaths.contains("/Users/alice"))
        XCTAssertFalse(redactedFullPaths.contains("Private Disk"))
        XCTAssertFalse(redactedFullPaths.contains("Alice%20Private%20Disk"))
        XCTAssertTrue(redactedFullPaths.contains("/Volumes/<redacted-volume>/Apps/Foo.app"))
        XCTAssertTrue(redactedFullPaths.contains("custom_home=/Users/<redacted-user>/Desktop/Foo.app"))
        XCTAssertTrue(redactedFullPaths.contains("Volume Name: <redacted-volume>"))
    }

    func testBuildDiagnosticPackageIncludesRedactedLogAndFailureSummary() throws {
        let tempRootURL = try XCTUnwrap(tempRootURL)
        let logURL = tempRootURL.appendingPathComponent("AppPorts_Log.txt")
        try """
        [2026-03-12 20:00:00] [ERROR] [session:TEST1234] [pid:1] source=/Users/alice/Library/Containers/com.example
        [2026-03-12 20:00:00] [ERROR] [session:TEST1234] [pid:1] volume=/Volumes/Alice Private Disk/AppPorts/Foo.app
        """.write(to: logURL, atomically: true, encoding: .utf8)
        logger.setLogPath(logURL)

        logger.logOperationSummary(
            category: "app_move /Volumes/Alice Private Disk/Category",
            operationID: "app-move-1234",
            result: "failed",
            startedAt: Date().addingTimeInterval(-1),
            errorCode: "APP-MOVE-PORTAL-CREATE-FAILED",
            details: [
                ("app_name", "Foo.app"),
                ("source_path", "/Users/alice/Library/Private Project/Foo.app"),
                ("destination_path", "/Volumes/Alice Private Disk/Apps/Foo.app"),
                ("volume", "Alice Private Disk"),
                ("description", "Failed at \"/Volumes/Alice Private Disk/Apps/Foo.app\"\nsource=/Users/alice/Library/Foo.app")
            ]
        )

        let exportRootURL = tempRootURL.appendingPathComponent("ExportRoot", isDirectory: true)
        try fileManager.createDirectory(at: exportRootURL, withIntermediateDirectories: true)

        let packageURL = try logger.buildDiagnosticPackage(in: exportRootURL)

        let redactedLog = try String(
            contentsOf: packageURL.appendingPathComponent("AppPorts_Log.share-safe.txt"),
            encoding: .utf8
        )
        XCTAssertFalse(redactedLog.contains("/Users/alice"))
        XCTAssertFalse(redactedLog.contains("Private Disk"))

        let summaryText = try String(
            contentsOf: packageURL.appendingPathComponent("diagnostic-summary.txt"),
            encoding: .utf8
        )
        XCTAssertTrue(summaryText.contains("app-move-1234"))
        XCTAssertTrue(summaryText.contains("APP-MOVE-PORTAL-CREATE-FAILED"))
        XCTAssertTrue(summaryText.contains("volume_state_inventory"))
        XCTAssertFalse(summaryText.contains("Private Disk"))

        let failuresData = try Data(contentsOf: packageURL.appendingPathComponent("recent-failures.json"))
        let failures = try JSONDecoder().decode([AppLogger.OperationSummaryRecord].self, from: failuresData)
        XCTAssertEqual(failures.last?.operationID, "app-move-1234")
        XCTAssertEqual(failures.last?.errorCode, "APP-MOVE-PORTAL-CREATE-FAILED")
        XCTAssertNotNil(failures.last?.durationMs)
        let redactedSource = try XCTUnwrap(failures.last?.details["source_path"])
        let redactedDestination = try XCTUnwrap(failures.last?.details["destination_path"])
        XCTAssertTrue(redactedSource.hasPrefix("/Users/<redacted-user>/Library/<item_"))
        XCTAssertTrue(redactedSource.hasSuffix("/Foo.app"))
        XCTAssertFalse(redactedSource.contains("Private Project"))
        XCTAssertTrue(redactedDestination.hasPrefix("/Volumes/<redacted-volume>/<item_"))
        XCTAssertTrue(redactedDestination.hasSuffix("/Foo.app"))
        XCTAssertFalse(redactedDestination.contains("/Apps/"))
        XCTAssertEqual(failures.last?.details["volume"], "<redacted-volume>")

        let operationsData = try Data(contentsOf: packageURL.appendingPathComponent("recent-operations.json"))
        let operations = try JSONDecoder().decode([AppLogger.OperationSummaryRecord].self, from: operationsData)
        let redactedCategory = try XCTUnwrap(operations.last?.category)
        XCTAssertTrue(redactedCategory.hasPrefix("app_move /Volumes/<redacted-volume>/<item_"))
        XCTAssertFalse(redactedCategory.contains("Category"))
        XCTAssertEqual(operations.last?.details, failures.last?.details)

        let metadataData = try Data(contentsOf: packageURL.appendingPathComponent("diagnostic-summary.json"))
        let metadata = try JSONDecoder().decode([String: String].self, from: metadataData)
        XCTAssertEqual(metadata["redaction_mode"], DiagnosticRedactionMode.redactedPaths.rawValue)
        XCTAssertEqual(metadata["full_file_names_included"], "false")
        XCTAssertFalse((metadata["export_id"] ?? "").isEmpty)
        XCTAssertTrue(try XCTUnwrap(metadata["volume_state_inventory"]).contains("state:"))
        XCTAssertTrue(try XCTUnwrap(metadata["update_guardian"]).contains("enabled:"))
        XCTAssertTrue(summaryText.contains("update_guardian"))

        // 检查解码后的字符串，避免 JSON 的 \/ 转义掩盖泄露。
        for fileURL in try fileManager.contentsOfDirectory(at: packageURL, includingPropertiesForKeys: nil) {
            let data = try Data(contentsOf: fileURL)
            let strings: [String]
            if fileURL.pathExtension == "json" {
                strings = stringValues(in: try JSONSerialization.jsonObject(with: data))
            } else {
                strings = [String(decoding: data, as: UTF8.self)]
            }
            for value in strings {
                XCTAssertFalse(value.contains("/Users/alice"), fileURL.lastPathComponent)
                XCTAssertFalse(value.contains("Private Disk"), fileURL.lastPathComponent)
            }
        }
    }

    func testConcurrentContextsKeepEveryFieldWithItsEvent() throws {
        let logger = try XCTUnwrap(logger)
        let eventCount = 120
        let fieldCount = 8
        DispatchQueue.concurrentPerform(iterations: eventCount) { event in
            logger.logContext(
                "EVENT|\(event)",
                details: (0..<fieldCount).map { ("field_\($0)", "OWNER|\(event)|\($0)") }
            )
        }

        logger.flush()
        let contents = try String(contentsOf: logger.logFileURL, encoding: .utf8)
        var currentEvent = ""
        var events = Set<String>()
        var fields = Set<String>()
        var mismatches = 0
        for line in contents.split(separator: "\n") {
            if let marker = line.range(of: "EVENT|") {
                currentEvent = String(line[marker.upperBound...])
                events.insert(currentEvent)
            }
            if let marker = line.range(of: "OWNER|") {
                let field = String(line[marker.upperBound...])
                fields.insert(field)
                if field.split(separator: "|").first.map(String.init) != currentEvent {
                    mismatches += 1
                }
            }
        }
        XCTAssertEqual(events.count, eventCount)
        XCTAssertEqual(fields.count, eventCount * fieldCount)
        XCTAssertEqual(mismatches, 0)
    }

    func testAutomaticRecoveryLogsOriginalFailureAndRecoveryFailure() throws {
        let operation = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM),
            userInfo: [NSFilePathErrorKey: "/synthetic/source/payload"])
        let recovery = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
            userInfo: [NSFilePathErrorKey: "/synthetic/restore/staging"])
        logger.logError("RESTORED", error: ContainerVolumeMigrator.AutomaticRecoveryError.restored(
            operation: operation, retainedDetails: nil))
        logger.logError("INCOMPLETE", error: ContainerVolumeMigrator.AutomaticRecoveryError.incomplete(
            operation: operation, recovery: recovery))
        logger.flush()
        let contents = try String(contentsOf: logger.logFileURL, encoding: .utf8)
        XCTAssertTrue(contents.contains("error_underlying_domain: NSPOSIXErrorDomain"))
        XCTAssertTrue(contents.contains("error_underlying_file_path: /synthetic/source/payload"))
        XCTAssertTrue(contents.contains("error_detailed_0_domain: NSCocoaErrorDomain"))
        XCTAssertTrue(contents.contains("error_detailed_0_file_path: /synthetic/restore/staging"))
    }

    func testAppendLogDataThrowsInsteadOfRaisingAnExceptionOnWriteFailure() throws {
        let logURL = logger.logFileURL
        let original = Data("original\n".utf8)
        try original.write(to: logURL)
        let readOnlyHandle = try FileHandle(forReadingFrom: logURL)
        defer { try? readOnlyHandle.close() }

        XCTAssertThrowsError(try AppLogger.appendLogData(Data("unwritable".utf8), to: readOnlyHandle))
        XCTAssertEqual(try Data(contentsOf: logURL), original)

        let writableHandle = try FileHandle(forWritingTo: logURL)
        defer { try? writableHandle.close() }
        try AppLogger.appendLogData(Data("next\n".utf8), to: writableHandle)
        XCTAssertEqual(try String(contentsOf: logURL, encoding: .utf8), "original\nnext\n")
    }

    func testLoggingCanContinueAfterAnUnavailableDestination() throws {
        let rootURL = try XCTUnwrap(tempRootURL)
        logger.setLogPath(rootURL)
        logger.logOperationSummary(category: "copy", operationID: "retained", result: "failed")
        XCTAssertEqual(logger.recentOperationSummariesSnapshot().last?.operationID, "retained")

        let recoveredURL = rootURL.appendingPathComponent("recovered.log")
        logger.setLogPath(recoveredURL)
        logger.log("logging recovered")
        logger.flush()
        XCTAssertTrue(try String(contentsOf: recoveredURL, encoding: .utf8).contains("logging recovered"))
    }

    func testDiagnosticCommandDrainsOutputLargerThanThePipeBuffer() throws {
        let inputURL = try XCTUnwrap(tempRootURL).appendingPathComponent("large-output")
        let expected = Data(repeating: 0x61, count: 1024 * 1024)
        try expected.write(to: inputURL)

        let actual = try AppLogger.runDiagnosticCommand(
            executableURL: URL(fileURLWithPath: "/bin/cat"),
            arguments: [inputURL.path]
        )
        XCTAssertEqual(actual, expected)
    }

    func testDiagnosticCommandRejectsAnUnsuccessfulExit() {
        XCTAssertThrowsError(try AppLogger.runDiagnosticCommand(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf partial; exit 7"]
        )) { error in
            XCTAssertEqual(error as? AppLogger.DiagnosticCommandError, .unsuccessfulExit(7))
        }
    }

    func testDiagnosticCommandBoundsContinuousOutput() {
        XCTAssertThrowsError(try AppLogger.runDiagnosticCommand(
            executableURL: URL(fileURLWithPath: "/usr/bin/yes"),
            arguments: [],
            maximumOutputBytes: 32 * 1024
        )) { error in
            XCTAssertEqual(error as? AppLogger.DiagnosticCommandError, .outputLimitExceeded)
        }
    }

    func testDiagnosticCommandTimesOutAndReapsUnresponsiveProcesses() throws {
        // 覆盖管道仍打开、提前关闭 stdout，以及忽略 SIGTERM 三种情况。
        for setup in ["", "exec 1>&-; ", "trap '' TERM; "] {
            let pidURL = try XCTUnwrap(tempRootURL).appendingPathComponent("pid-\(UUID().uuidString)")
            let script = "printf '%s\\n' \"$$\" > \"$1\"; \(setup)exec /bin/sleep 60"
            let startedAt = ProcessInfo.processInfo.systemUptime
            XCTAssertThrowsError(try AppLogger.runDiagnosticCommand(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", script, "AppPortsDiagnosticTest", pidURL.path],
                timeout: 0.3
            )) { error in
                XCTAssertEqual(error as? AppLogger.DiagnosticCommandError, .timedOut)
            }
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - startedAt, 3)

            let pidText = try String(contentsOf: pidURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            let pid = try XCTUnwrap(Int32(pidText))
            let exists = Darwin.kill(pid, 0) == 0
            if exists { _ = Darwin.kill(pid, SIGKILL) }
            XCTAssertFalse(exists, "Timed out diagnostic process was left running")
        }
    }

    func testDiagnosticExportIncludesUpdateGuardianSummaryWithoutAppNames() throws {
        let root = try XCTUnwrap(tempRootURL)
        let dataDir = root.appendingPathComponent("GuardianData", isDirectory: true)
        let recoveryDir = dataDir.appendingPathComponent("shipit-recovery", isDirectory: true)
        try fileManager.createDirectory(at: recoveryDir, withIntermediateDirectories: true)

        let records = [
            AppSearchRecord(name: "SecretApp", localPath: "/Applications/SecretApp.app",
                            externalPath: "/Volumes/Private Disk/AppPorts.noindex/SecretApp.app",
                            volumeUUID: "VOL-1", expectsLocalEntry: true, lifecycle: .migrated,
                            remainingExternal: nil, targetBundleIdentifier: "com.example.secret"),
            AppSearchRecord(name: "RestoredApp", localPath: "/Applications/RestoredApp.app",
                            externalPath: "/Volumes/Private Disk/AppPorts.noindex/RestoredApp.app",
                            volumeUUID: "VOL-1", expectsLocalEntry: true, lifecycle: .restored,
                            remainingExternal: false, targetBundleIdentifier: "com.example.restored")
        ]
        try JSONEncoder().encode(records).write(to: dataDir.appendingPathComponent("app-search-records.json"))
        try Data("{}".utf8).write(to: recoveryDir.appendingPathComponent("abc123.json"))
        try Data("{}".utf8).write(to: recoveryDir.appendingPathComponent("abc123.task.json"))
        try Data("{}".utf8).write(to: recoveryDir.appendingPathComponent("def456.rollback-intent.json"))
        try Data("{}".utf8).write(to: recoveryDir.appendingPathComponent("def456.rollback.json"))

        let suiteName = "AppLoggerTests.Guardian.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: BackgroundAgentPreferences.updateGuardianKey)

        let snapshot = UpdateGuardianReporting.collect(defaults: defaults, dataDirectory: dataDir, readyPID: { 4242 })
        XCTAssertEqual(snapshot, .init(enabled: true, ready: true, monitoredCount: 1, receiptCount: 1, pendingRollbackCount: 1))

        let exportRoot = root.appendingPathComponent("GuardianExport", isDirectory: true)
        try fileManager.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        let package = try logger.buildDiagnosticPackage(
            in: exportRoot,
            includeAppInventory: false,
            guardianSummary: UpdateGuardianReporting.diagnosticSection(snapshot)
        )

        let summaryText = try String(contentsOf: package.appendingPathComponent("diagnostic-summary.txt"), encoding: .utf8)
        let metadataData = try Data(contentsOf: package.appendingPathComponent("diagnostic-summary.json"))
        let metadata = try JSONDecoder().decode([String: String].self, from: metadataData)
        let guardianBlock = try XCTUnwrap(metadata["update_guardian"])

        for content in [summaryText, guardianBlock] {
            XCTAssertTrue(content.contains("enabled: true"))
            XCTAssertTrue(content.contains("ready: true"))
            XCTAssertTrue(content.contains("monitored_count: 1"))
            XCTAssertTrue(content.contains("receipt_count: 1"))
            XCTAssertTrue(content.contains("pending_rollback_count: 1"))
            XCTAssertFalse(content.contains("SecretApp"))
            XCTAssertFalse(content.contains("com.example.secret"))
            XCTAssertFalse(content.contains("Private Disk"))
        }
    }

    func testDefaultMaxLogSizeIs10MBAndMigrationRespectsLargerValues() throws {
        func makeIsolatedDefaults() throws -> (UserDefaults, String) {
            let name = "AppLoggerTests.Migration.\(UUID().uuidString)"
            return (try XCTUnwrap(UserDefaults(suiteName: name)), name)
        }

        // 1. Fresh user gets 10 MB default
        let (freshDefaults, freshSuite) = try makeIsolatedDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: freshSuite) }
        let freshLogger = AppLogger(userDefaults: freshDefaults)
        XCTAssertEqual(freshLogger.maxLogSize, 10 * 1024 * 1024)

        // 2. Legacy < 10 MB settings (1 MB / 2 MB / 5 MB) migrate once to 10 MB,
        //    and subsequent manual reductions are preserved across restarts.
        for legacyMB in [1, 2, 5] {
            let (defaults, suite) = try makeIsolatedDefaults()
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            defaults.set(legacyMB * 1024 * 1024, forKey: "MaxLogSizeBytes")

            let migrated = AppLogger(userDefaults: defaults)
            XCTAssertEqual(migrated.maxLogSize, 10 * 1024 * 1024, "Expected \(legacyMB) MB to migrate to 10 MB")

            migrated.maxLogSize = 2 * 1024 * 1024
            let afterManualLower = AppLogger(userDefaults: defaults)
            XCTAssertEqual(afterManualLower.maxLogSize, 2 * 1024 * 1024, "Manual change after migration must be respected")
        }

        // 3. Legacy > 10 MB settings (50 MB / 100 MB) are never lowered.
        for largeMB in [50, 100] {
            let (defaults, suite) = try makeIsolatedDefaults()
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            defaults.set(largeMB * 1024 * 1024, forKey: "MaxLogSizeBytes")

            let preserved = AppLogger(userDefaults: defaults)
            XCTAssertEqual(preserved.maxLogSize, Int64(largeMB) * 1024 * 1024)
        }
    }

    func testDualFileRoutingAndRenameRotationPreserveChronologicalExport() throws {
        let root = try XCTUnwrap(tempRootURL)
        logger.maxLogSize = 4096 // main single-vol ~1228 B, trace single-vol ~1024 B

        for index in 0..<25 {
            logger.log("MAIN-RECORD-\(String(format: "%02d", index)) " + String(repeating: "m", count: 80), level: "INFO")
            logger.log("TRACE-RECORD-\(String(format: "%02d", index)) " + String(repeating: "t", count: 80), level: "TRACE")
        }
        logger.flush()

        let mainCurrentURL = logger.logFileURL
        let mainArchiveURL = root.appendingPathComponent("AppPorts_Log.1.txt")
        let traceCurrentURL = logger.traceLogFileURL
        let traceArchiveURL = root.appendingPathComponent("AppPorts_Trace.1.txt")

        XCTAssertTrue(fileManager.fileExists(atPath: mainCurrentURL.path))
        XCTAssertTrue(fileManager.fileExists(atPath: mainArchiveURL.path))
        XCTAssertTrue(fileManager.fileExists(atPath: traceCurrentURL.path))
        XCTAssertTrue(fileManager.fileExists(atPath: traceArchiveURL.path))

        let mainCurrentText = try String(contentsOf: mainCurrentURL, encoding: .utf8)
        let traceCurrentText = try String(contentsOf: traceCurrentURL, encoding: .utf8)
        XCTAssertFalse(mainCurrentText.contains("TRACE-RECORD-"))
        XCTAssertFalse(traceCurrentText.contains("MAIN-RECORD-"))

        let exportRoot = root.appendingPathComponent("DualExport", isDirectory: true)
        try fileManager.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        let package = try logger.buildDiagnosticPackage(in: exportRoot)

        let exportedMain = try String(contentsOf: package.appendingPathComponent("AppPorts_Log.share-safe.txt"), encoding: .utf8)
        let exportedTrace = try String(contentsOf: package.appendingPathComponent("AppPorts_Trace.share-safe.txt"), encoding: .utf8)
        XCTAssertTrue(exportedMain.contains("MAIN-RECORD-24"))
        XCTAssertTrue(exportedTrace.contains("TRACE-RECORD-24"))
        if let earlierMain = exportedMain.range(of: "MAIN-RECORD-20"),
           let laterMain = exportedMain.range(of: "MAIN-RECORD-24") {
            XCTAssertLessThan(earlierMain.lowerBound, laterMain.lowerBound)
        }

        logger.clearLog()
        XCTAssertFalse(fileManager.fileExists(atPath: mainArchiveURL.path))
        XCTAssertFalse(fileManager.fileExists(atPath: traceCurrentURL.path))
        XCTAssertFalse(fileManager.fileExists(atPath: traceArchiveURL.path))
    }

    func testOperationSummariesPersistAcrossLoggerRestart() throws {
        let suiteName = try XCTUnwrap(defaultsSuiteName)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

        logger.logOperationSummary(
            category: "app_move",
            operationID: "persisted-op-1",
            result: "failed",
            errorCode: "TEST-PERSIST-ERR",
            details: [("volume", "Secret Disk")]
        )
        logger.flush()

        let restartedLogger = AppLogger(userDefaults: defaults)
        let summaries = restartedLogger.recentOperationSummariesSnapshot()
        XCTAssertEqual(summaries.last?.operationID, "persisted-op-1")
        XCTAssertEqual(summaries.last?.errorCode, "TEST-PERSIST-ERR")

        let exportRoot = try XCTUnwrap(tempRootURL).appendingPathComponent("RestartExport", isDirectory: true)
        try fileManager.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        let package = try restartedLogger.buildDiagnosticPackage(in: exportRoot)
        let failuresText = try String(contentsOf: package.appendingPathComponent("recent-failures.json"), encoding: .utf8)
        XCTAssertTrue(failuresText.contains("persisted-op-1"))
        XCTAssertFalse(failuresText.contains("Secret Disk"))
    }

    func testAppInventorySnapshotExportedOnlyWhenIncluded() throws {
        let root = try XCTUnwrap(tempRootURL)
        logger.updateAppInventorySnapshot(scope: "local", entries: [
            AppLogger.AppInventoryEntry(
                scope: "local",
                name: "SecretTool.app",
                status: "本地",
                version: "1.2.3",
                containerKind: "standaloneApp",
                isSystemApp: false,
                isAppStoreApp: false,
                isRunning: true
            )
        ])
        logger.flush()

        let excludedRoot = root.appendingPathComponent("InventoryExcluded", isDirectory: true)
        try fileManager.createDirectory(at: excludedRoot, withIntermediateDirectories: true)
        let excludedPackage = try logger.buildDiagnosticPackage(in: excludedRoot, includeAppInventory: false)
        XCTAssertFalse(fileManager.fileExists(atPath: excludedPackage.appendingPathComponent("app-inventory.json").path))

        let includedRoot = root.appendingPathComponent("InventoryIncluded", isDirectory: true)
        try fileManager.createDirectory(at: includedRoot, withIntermediateDirectories: true)
        let includedPackage = try logger.buildDiagnosticPackage(in: includedRoot, includeAppInventory: true)
        let inventoryData = try Data(contentsOf: includedPackage.appendingPathComponent("app-inventory.json"))
        let entries = try JSONDecoder().decode([AppLogger.AppInventoryEntry].self, from: inventoryData)
        XCTAssertEqual(entries.first?.name, "SecretTool.app")
        XCTAssertEqual(entries.first?.scope, "local")
    }

    func testRedactedDiagnosticTextHandlesInlineDelimitersAndNetworkShareURLs() {
        let raw = """
        error: path="/Volumes/Alice Private Disk", code=EPERM; user='/Users/alice'
        remote=smb://alice:secret@nas.local/Media/AppPorts
        legacy=afp://192.168.1.50/TimeMachine
        """
        let redacted = logger.redactedDiagnosticText(from: raw)
        XCTAssertTrue(redacted.contains(#"path="/Volumes/<redacted-volume>", code=EPERM; user='/Users/<redacted-user>'"#))
        XCTAssertTrue(redacted.contains("remote=smb://<redacted-share>"))
        XCTAssertTrue(redacted.contains("legacy=afp://<redacted-share>"))
        XCTAssertFalse(redacted.contains("Alice Private Disk"))
        XCTAssertFalse(redacted.contains("nas.local"))
        XCTAssertFalse(redacted.contains("192.168.1.50"))
    }

    func testConcurrentMultiInstanceWritesShareLockWithoutInterleaving() throws {
        let suiteName = try XCTUnwrap(defaultsSuiteName)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let secondLogger = AppLogger(userDefaults: defaults)

        DispatchQueue.concurrentPerform(iterations: 60) { index in
            let activeLogger = index.isMultiple(of: 2) ? logger! : secondLogger
            activeLogger.logContext(
                "MULTI|\(index)",
                details: (0..<4).map { ("k_\($0)", "MOWNER|\(index)|\($0)") }
            )
        }
        logger.flush()
        secondLogger.flush()

        let contents = try String(contentsOf: logger.logFileURL, encoding: .utf8)
        var currentEvent = ""
        var events = Set<String>()
        var fields = Set<String>()
        var mismatches = 0
        for line in contents.split(separator: "\n") {
            if let marker = line.range(of: "MULTI|") {
                currentEvent = String(line[marker.upperBound...])
                events.insert(currentEvent)
            }
            if let marker = line.range(of: "MOWNER|") {
                let field = String(line[marker.upperBound...])
                fields.insert(field)
                if field.split(separator: "|").first.map(String.init) != currentEvent {
                    mismatches += 1
                }
            }
        }
        XCTAssertEqual(events.count, 60)
        XCTAssertEqual(fields.count, 240)
        XCTAssertEqual(mismatches, 0)
    }

    func testResetLogPathToDefaultClearsCustomOverride() throws {
        let suiteName = "AppLoggerTests.CustomPath.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let customLogger = AppLogger(userDefaults: defaults, usesTestLogDirectory: false)
        let customURL = try XCTUnwrap(tempRootURL).appendingPathComponent("Custom/AppPorts_Log.txt")

        XCTAssertFalse(customLogger.isUsingCustomLogPath)
        customLogger.setLogPath(customURL)
        XCTAssertTrue(customLogger.isUsingCustomLogPath)
        XCTAssertEqual(customLogger.logFileURL.standardizedFileURL, customURL.standardizedFileURL)

        customLogger.resetLogPathToDefault()
        XCTAssertFalse(customLogger.isUsingCustomLogPath)
        XCTAssertEqual(customLogger.logFileURL.standardizedFileURL, customLogger.defaultLogFileURL.standardizedFileURL)
    }

    func testUnlimitedLogSizeDisablesRotationAndSurvivesMigration() throws {
        let suiteName = "AppLoggerTests.Unlimited.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let root = try XCTUnwrap(tempRootURL).appendingPathComponent("UnlimitedRoot", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defaults.set(root.appendingPathComponent("AppPorts_Log.txt").path, forKey: "LogFilePath")
        defaults.set(true, forKey: "LogEnabled")
        defaults.set(Int(AppLogger.unlimitedMaxLogSizeBytes), forKey: "MaxLogSizeBytes")

        let unlimitedLogger = AppLogger(userDefaults: defaults)
        XCTAssertTrue(unlimitedLogger.isLogSizeUnlimited)
        XCTAssertEqual(unlimitedLogger.maxLogSize, AppLogger.unlimitedMaxLogSizeBytes)

        for index in 0..<40 {
            unlimitedLogger.log("UNLIMITED-MAIN-\(index) " + String(repeating: "u", count: 256), level: "INFO")
            unlimitedLogger.log("UNLIMITED-TRACE-\(index) " + String(repeating: "t", count: 256), level: "TRACE")
        }
        unlimitedLogger.flush()

        XCTAssertFalse(fileManager.fileExists(atPath: root.appendingPathComponent("AppPorts_Log.1.txt").path))
        XCTAssertFalse(fileManager.fileExists(atPath: root.appendingPathComponent("AppPorts_Trace.1.txt").path))
        let content = try String(contentsOf: unlimitedLogger.logFileURL, encoding: .utf8)
        XCTAssertTrue(content.contains("UNLIMITED-MAIN-0"))
        XCTAssertTrue(content.contains("UNLIMITED-MAIN-39"))

        let exportRoot = root.appendingPathComponent("Export", isDirectory: true)
        try fileManager.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        let package = try unlimitedLogger.buildDiagnosticPackage(in: exportRoot)
        let metadataData = try Data(contentsOf: package.appendingPathComponent("diagnostic-summary.json"))
        let metadata = try JSONDecoder().decode([String: String].self, from: metadataData)
        XCTAssertEqual(metadata["max_log_size"], "unlimited")
    }

    func testDiagnosticExportHandlesInvalidUTF8BytesInLegacyLog() throws {
        let root = try XCTUnwrap(tempRootURL)
        var rawBytes = Data("[2026-03-12 20:00:00] [INFO] before-corrupt\n".utf8)
        rawBytes.append(contentsOf: [0xFF, 0xFE, 0x0A])
        rawBytes.append(contentsOf: "[2026-03-12 20:00:01] [ERROR] after-corrupt /Volumes/Alice Private Disk/App.app\n".utf8)
        try rawBytes.write(to: logger.logFileURL)

        let exportRoot = root.appendingPathComponent("CorruptUTF8Export", isDirectory: true)
        try fileManager.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        let package = try logger.buildDiagnosticPackage(in: exportRoot)
        let exported = try String(contentsOf: package.appendingPathComponent("AppPorts_Log.share-safe.txt"), encoding: .utf8)
        XCTAssertTrue(exported.contains("before-corrupt"))
        XCTAssertTrue(exported.contains("after-corrupt /Volumes/<redacted-volume>/App.app"))
        XCTAssertFalse(exported.contains("Alice Private Disk"))
    }

    func testRedactedDiagnosticTextMasksMultilinePlistVolumeNameAndMountPoint() {
        let raw = """
        \t<key>VolumeName</key>
        \t<string>Alice Private Disk</string>
        \t<key>MountPoint</key>
        \t<string>/Volumes/Alice Private Disk</string>
        \t<key>Home</key>
        \t<string>/Users/alice</string>
        """
        let redacted = logger.redactedDiagnosticText(from: raw)
        XCTAssertTrue(redacted.contains("<key>VolumeName</key>\n\t<string><redacted-volume></string>"))
        XCTAssertTrue(redacted.contains("<key>MountPoint</key>\n\t<string>/Volumes/<redacted-volume></string>"))
        XCTAssertTrue(redacted.contains("<key>Home</key>\n\t<string>/Users/<redacted-user></string>"))
        XCTAssertFalse(redacted.contains("Alice Private Disk"))
        XCTAssertFalse(redacted.contains("/Users/alice"))
    }

    func testRealZipArchiveExportTruncatesOversizedLogWithoutModifyingLocalFile() throws {
        let root = try XCTUnwrap(tempRootURL)
        logger.maxLogSize = AppLogger.unlimitedMaxLogSizeBytes

        // Write a >16 MB log file to exercise tail-bounded export + real /usr/bin/ditto ZIP creation
        let header = Data("[2026-01-01 00:00:00] [INFO] VERY-OLD-ENTRY-SHOULD-BE-OUTSIDE-EXPORT-WINDOW\n".utf8)
        let fillerLine = Data(("[2026-06-01 12:00:00] [INFO] " + String(repeating: "x", count: 1000) + "\n").utf8)
        let tail = Data("""
        [2026-11-27 09:55:00] [ERROR] RECENT-TAIL-ENTRY /Volumes/Alice Private Disk/Apps/Demo.app
        \t<key>VolumeName</key>
        \t<string>Alice Private Disk</string>
        """.utf8)

        let logURL = logger.logFileURL
        fileManager.createFile(atPath: logURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.write(contentsOf: header)
        for _ in 0..<17_000 {
            try handle.write(contentsOf: fillerLine)
        }
        try handle.write(contentsOf: tail)
        try handle.close()

        let originalSize = try XCTUnwrap(fileManager.attributesOfItem(atPath: logURL.path)[.size] as? Int64)
        XCTAssertGreaterThan(originalSize, 16 * 1024 * 1024)

        let archiveURL = try logger.createDiagnosticArchive(includeAppInventory: false)
        defer { try? fileManager.removeItem(at: archiveURL.deletingLastPathComponent()) }

        // Local file must be completely untouched
        let afterSize = try XCTUnwrap(fileManager.attributesOfItem(atPath: logURL.path)[.size] as? Int64)
        XCTAssertEqual(afterSize, originalSize)

        let zipSize = try XCTUnwrap(fileManager.attributesOfItem(atPath: archiveURL.path)[.size] as? Int64)
        XCTAssertGreaterThan(zipSize, 0)
        XCTAssertLessThan(zipSize, 2 * 1024 * 1024)

        // Extract the real ZIP archive and verify contents + redaction
        let extractedRoot = root.appendingPathComponent("ExtractedZip", isDirectory: true)
        try fileManager.createDirectory(at: extractedRoot, withIntermediateDirectories: true)
        _ = try AppLogger.runDiagnosticCommand(
            executableURL: URL(fileURLWithPath: "/usr/bin/ditto"),
            arguments: ["-x", "-k", archiveURL.path, extractedRoot.path],
            timeout: 30
        )
        let extractedDirs = try fileManager.contentsOfDirectory(at: extractedRoot, includingPropertiesForKeys: nil)
        let packageDir = try XCTUnwrap(extractedDirs.first)

        let metadataData = try Data(contentsOf: packageDir.appendingPathComponent("diagnostic-summary.json"))
        let metadata = try JSONDecoder().decode([String: String].self, from: metadataData)
        XCTAssertEqual(metadata["main_log_export_truncated"], "true")
        XCTAssertEqual(metadata["max_log_size"], "unlimited")

        let exportedLog = try String(contentsOf: packageDir.appendingPathComponent("AppPorts_Log.share-safe.txt"), encoding: .utf8)
        XCTAssertTrue(exportedLog.contains("诊断包导出副本仅包含最近"))
        XCTAssertTrue(exportedLog.contains("RECENT-TAIL-ENTRY /Volumes/<redacted-volume>/<item_"))
        XCTAssertTrue(exportedLog.contains("/Demo.app"))
        XCTAssertTrue(exportedLog.contains("<key>VolumeName</key>\n\t<string><redacted-volume></string>"))
        XCTAssertFalse(exportedLog.contains("VERY-OLD-ENTRY-SHOULD-BE-OUTSIDE-EXPORT-WINDOW"))
        XCTAssertFalse(exportedLog.contains("Alice Private Disk"))
        XCTAssertFalse(exportedLog.contains("/Apps/Demo.app"))
    }

    func testClearLogMovesLogVolumesToTrashAndFallsBackOnError() throws {
        let root = try XCTUnwrap(tempRootURL)
        let suiteName = "AppLoggerTests.Trash.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let trashDir = root.appendingPathComponent("MockTrash", isDirectory: true)
        try fileManager.createDirectory(at: trashDir, withIntermediateDirectories: true)
        let logDir = root.appendingPathComponent("TrashLogs", isDirectory: true)
        try fileManager.createDirectory(at: logDir, withIntermediateDirectories: true)
        defaults.set(logDir.appendingPathComponent("AppPorts_Log.txt").path, forKey: "LogFilePath")
        defaults.set(true, forKey: "LogEnabled")

        let lock = NSLock()
        nonisolated(unsafe) var trashedNames: [String] = []
        let trashLogger = AppLogger(userDefaults: defaults, trashItemHandler: { url in
            lock.lock()
            trashedNames.append(url.lastPathComponent)
            lock.unlock()
            try FileManager.default.moveItem(at: url, to: trashDir.appendingPathComponent(url.lastPathComponent))
        })

        // Seed all 4 log volumes
        for name in ["AppPorts_Log.txt", "AppPorts_Log.1.txt", "AppPorts_Trace.txt", "AppPorts_Trace.1.txt"] {
            try Data("sample-\(name)\n".utf8).write(to: logDir.appendingPathComponent(name))
        }
        trashLogger.clearLog()

        XCTAssertEqual(Set(trashedNames), ["AppPorts_Log.txt", "AppPorts_Log.1.txt", "AppPorts_Trace.txt", "AppPorts_Trace.1.txt"])
        XCTAssertTrue(fileManager.fileExists(atPath: trashDir.appendingPathComponent("AppPorts_Log.1.txt").path))
        XCTAssertFalse(fileManager.fileExists(atPath: logDir.appendingPathComponent("AppPorts_Log.1.txt").path))

        // Fallback to direct removeItem when trash fails (e.g. volume without Trash support)
        let fallbackLogger = AppLogger(userDefaults: defaults, trashItemHandler: { _ in
            throw CocoaError(.featureUnsupported)
        })
        try Data("archive\n".utf8).write(to: logDir.appendingPathComponent("AppPorts_Log.1.txt"))
        fallbackLogger.clearLog()
        XCTAssertFalse(fileManager.fileExists(atPath: logDir.appendingPathComponent("AppPorts_Log.1.txt").path))
    }

    func testDefaultRedactionProtectsPersonalDocumentsAccountsAPFSVolumesAndRelativePaths() throws {
        let root = try XCTUnwrap(tempRootURL)
        let customLogURL = root.appendingPathComponent("SecretCompanyLog.txt")
        logger.setLogPath(customLogURL)

        let longDocumentName = String(repeating: "ConfidentialReport", count: 12) + ".pdf"
        let docPath = "/Users/alice/Documents/AcmeMerger/2026_Salary_ZhangSan.docx"
        let weChatPath = "/Users/alice/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_secret9876543210/msg/file/2026-10/2026_Salary_ZhangSan.docx"
        let qqPath = "/Users/alice/Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/123456789/FileRecv/BoardDeck.pptx"
        let extAppPath = "/Volumes/CorpBackupDrive/Workproject/AppPorts.noindex/WeChat.app/Contents/MacOS/WeChat"

        logger.logContext(
            "迁移前目录扫描不完整，已阻止迁移",
            details: [
                ("path", "/Users/alice/Documents/AcmeMerger"),
                ("issues", "\(docPath) [permissionDenied=true]: Operation not permitted\n/Users/alice/Documents/AcmeMerger/\(longDocumentName) [permissionDenied=false]: busy")
            ],
            level: "WARN"
        )
        logger.logContext(
            "文件校验不一致，保留副本",
            details: [
                ("relative_path", "AcmeMerger/2026_Salary_ZhangSan.docx"),
                ("error_file_path", "2026_Salary_ZhangSan.docx"),
                ("drive_name", "CorpBackupDrive"),
                ("mount_point", weChatPath),
                ("target", extAppPath),
                ("command", "diskutil apfs addVolume disk7 APFS AppPorts-AcmeFinance-af-918e28 -nomount"),
                ("output", "Volume AppPorts-com.tencent.xinWeChat-file-628db3 on disk7s2 mounted"),
                ("url", "file:///Volumes/Corp%20Disk/AcmeMerger/%E8%96%AA%E8%B5%84.docx"),
                ("host_note", "Connected via zhangsan-studio.local"),
                ("special_files", "/Users/alice/Documents/.DS_Store")
            ],
            level: "ERROR"
        )
        logger.logContext(
            "特殊文件检查",
            details: [
                ("path", "/Users/alice/Documents/AcmeMerger/._Contract.docx"),
                ("source", "/Users/alice/Documents/AcmeMerger/.Contract.docx.icloud"),
                ("destination", qqPath)
            ],
            level: "TRACE"
        )
        logger.logOperationSummary(
            category: "migration_task",
            operationID: "op-redact-1",
            result: "failed",
            errorCode: "EACCES",
            details: [
                ("task_title", "迁移目录 · AcmeFinance"),
                ("resource_paths", "\(docPath)\n\(weChatPath)"),
                ("error_description", "数据在操作期间发生变化或校验不一致，已保留副本，请检查后重试：AcmeMerger/2026_Salary_ZhangSan.docx")
            ]
        )
        logger.flush()

        let export1 = root.appendingPathComponent("Export1", isDirectory: true)
        let export2 = root.appendingPathComponent("Export2", isDirectory: true)
        try fileManager.createDirectory(at: export1, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: export2, withIntermediateDirectories: true)

        let pkg1 = try logger.buildDiagnosticPackage(in: export1)
        let pkg2 = try logger.buildDiagnosticPackage(in: export2)

        let forbiddenTerms = [
            "AcmeMerger", "2026_Salary_ZhangSan", "ConfidentialReport",
            "wxid_secret9876543210", "123456789", "BoardDeck",
            "CorpBackupDrive", "Workproject", "AcmeFinance",
            "zhangsan-studio.local", "SecretCompanyLog", "Contract", "%E8%96%AA%E8%B5%84", "薪资"
        ]

        let mainLog1 = try String(contentsOf: pkg1.appendingPathComponent("AppPorts_Log.share-safe.txt"), encoding: .utf8)
        let traceLog1 = try String(contentsOf: pkg1.appendingPathComponent("AppPorts_Trace.share-safe.txt"), encoding: .utf8)
        let failures1 = try String(contentsOf: pkg1.appendingPathComponent("recent-failures.json"), encoding: .utf8)
        let ops1 = try String(contentsOf: pkg1.appendingPathComponent("recent-operations.json"), encoding: .utf8)
        let summaryJSON1 = try String(contentsOf: pkg1.appendingPathComponent("diagnostic-summary.json"), encoding: .utf8)

        for content in [mainLog1, traceLog1, failures1, ops1, summaryJSON1] {
            for term in forbiddenTerms {
                XCTAssertFalse(content.contains(term), "Found leaked term '\(term)'")
            }
        }

        // System skeletons, .app names, bundle IDs, extensions, and standard APFS names stay visible.
        XCTAssertTrue(mainLog1.contains("com.tencent.xinWeChat/Data/Documents/xwechat_files/<account_"))
        XCTAssertTrue(mainLog1.contains("/AppPorts.noindex/WeChat.app/Contents/MacOS/WeChat"))
        XCTAssertTrue(mainLog1.contains("drive_name: <redacted-volume>"))
        XCTAssertTrue(mainLog1.contains("AppPorts-com.tencent.xinWeChat-file-628db3"))
        XCTAssertTrue(mainLog1.contains("AppPorts-<item_"))
        XCTAssertTrue(mainLog1.contains(".DS_Store"))
        XCTAssertTrue(mainLog1.contains("[len="))
        XCTAssertTrue(mainLog1.contains("<redacted-host>"))
        XCTAssertTrue(traceLog1.contains("._<item_"))
        XCTAssertTrue(traceLog1.contains(".icloud"))
        XCTAssertTrue(traceLog1.contains("com.tencent.qq/Data/Library/Application Support/QQ/<account_"))

        // Same file segment maps to the exact same token across main log, relative path, bare file name, and failure JSON.
        let tokenRegex = try NSRegularExpression(pattern: #"<item_[0-9a-f]+>\.docx"#)
        func firstDocxToken(in line: String) -> String? {
            let r = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let m = tokenRegex.firstMatch(in: line, range: r), let sr = Range(m.range, in: line) else { return nil }
            return String(line[sr])
        }
        let relLine = try XCTUnwrap(mainLog1.components(separatedBy: "\n").first { $0.contains("relative_path:") })
        let bareLine = try XCTUnwrap(mainLog1.components(separatedBy: "\n").first { $0.contains("error_file_path:") })
        let issueLine = try XCTUnwrap(mainLog1.components(separatedBy: "\n").first { $0.contains("issues:") })
        let tokenRel = try XCTUnwrap(firstDocxToken(in: relLine))
        let tokenBare = try XCTUnwrap(firstDocxToken(in: bareLine))
        let tokenIssue = try XCTUnwrap(firstDocxToken(in: issueLine))
        XCTAssertEqual(tokenRel, tokenBare)
        XCTAssertEqual(tokenRel, tokenIssue)
        XCTAssertTrue(failures1.contains(tokenRel))

        // Different export uses a fresh random salt so tokens cannot be linked across exports.
        let mainLog2 = try String(contentsOf: pkg2.appendingPathComponent("AppPorts_Log.share-safe.txt"), encoding: .utf8)
        let bareLine2 = try XCTUnwrap(mainLog2.components(separatedBy: "\n").first { $0.contains("error_file_path:") })
        let tokenBare2 = try XCTUnwrap(firstDocxToken(in: bareLine2))
        XCTAssertNotEqual(tokenBare, tokenBare2)
    }

    func testIncludeFullFileNamesModePreservesSubpathsWhileStillRedactingUserVolumeHostAndShares() throws {
        let root = try XCTUnwrap(tempRootURL)
        logger.logContext(
            "完整路径模式测试",
            details: [
                ("path", "/Users/alice/Documents/AcmeProject/Report.docx"),
                ("destination", "/Volumes/SecretDrive/Backups/Report.docx"),
                ("drive_name", "SecretDrive"),
                ("share", "smb://alice@nas.local/work"),
                ("host", "alice-macbook.local")
            ],
            level: "ERROR"
        )
        logger.flush()

        let exportRoot = root.appendingPathComponent("FullPathExport", isDirectory: true)
        try fileManager.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        let pkg = try logger.buildDiagnosticPackage(in: exportRoot, includeAppInventory: false, includeFullFileNames: true)

        let logText = try String(contentsOf: pkg.appendingPathComponent("AppPorts_Log.share-safe.txt"), encoding: .utf8)
        let metadata = try JSONDecoder().decode(
            [String: String].self,
            from: Data(contentsOf: pkg.appendingPathComponent("diagnostic-summary.json"))
        )
        XCTAssertEqual(metadata["redaction_mode"], DiagnosticRedactionMode.fullPaths.rawValue)
        XCTAssertEqual(metadata["full_file_names_included"], "true")
        XCTAssertTrue(logText.contains("/Users/<redacted-user>/Documents/AcmeProject/Report.docx"))
        XCTAssertTrue(logText.contains("/Volumes/<redacted-volume>/Backups/Report.docx"))
        XCTAssertTrue(logText.contains("drive_name: <redacted-volume>"))
        XCTAssertTrue(logText.contains("smb://<redacted-share>"))
        XCTAssertTrue(logText.contains("<redacted-host>"))
        XCTAssertFalse(logText.contains("/Users/alice"))
        XCTAssertFalse(logText.contains("SecretDrive"))
        XCTAssertFalse(logText.contains("alice-macbook.local"))
        XCTAssertTrue(logger.diagnosticRedactionMapStore.listRecords().isEmpty)
    }

    func testLocalRedactionMapStorePermissionsLookupAndClearLogLifecycle() throws {
        let root = try XCTUnwrap(tempRootURL)
        let workDir = root.appendingPathComponent("WorkDocs", isDirectory: true)
        try fileManager.createDirectory(at: workDir, withIntermediateDirectories: true)
        let realDoc = workDir.appendingPathComponent("Budget2026.xlsx")
        try Data("sample".utf8).write(to: realDoc)

        logger.logContext(
            "权限失败",
            details: [
                ("path", realDoc.path),
                ("external", "/Volumes/MyExternalDisk/PrivateFolder/Budget2026.xlsx")
            ],
            level: "ERROR"
        )
        logger.flush()

        let archiveURL = try logger.createDiagnosticArchive(includeAppInventory: false, includeFullFileNames: false)
        defer { try? fileManager.removeItem(at: archiveURL.deletingLastPathComponent()) }

        // 1. Verify ZIP archive contains no local mapping files.
        let extractedRoot = root.appendingPathComponent("ExtractedForMapCheck", isDirectory: true)
        try fileManager.createDirectory(at: extractedRoot, withIntermediateDirectories: true)
        _ = try AppLogger.runDiagnosticCommand(
            executableURL: URL(fileURLWithPath: "/usr/bin/ditto"),
            arguments: ["-x", "-k", archiveURL.path, extractedRoot.path],
            timeout: 30
        )
        let packageDir = try XCTUnwrap(fileManager.contentsOfDirectory(at: extractedRoot, includingPropertiesForKeys: nil).first)
        let archivedNames = try fileManager.contentsOfDirectory(atPath: packageDir.path)
        XCTAssertFalse(archivedNames.contains { $0.localizedCaseInsensitiveContains("map") })

        // 2. Verify local private map exists with strict 0700 / 0600 permissions.
        let mapsDir = logger.diagnosticMapsDirectoryURL
        let dirAttrs = try fileManager.attributesOfItem(atPath: mapsDir.path)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let mapFiles = try fileManager.contentsOfDirectory(at: mapsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertEqual(mapFiles.count, 1)
        let fileAttrs = try fileManager.attributesOfItem(atPath: mapFiles[0].path)
        XCTAssertEqual((fileAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        // 3. Verify lookup works for both a pasted whole redacted line and a bare token.
        let exportedLog = try String(contentsOf: packageDir.appendingPathComponent("AppPorts_Log.share-safe.txt"), encoding: .utf8)
        let pathLine = try XCTUnwrap(exportedLog.components(separatedBy: "\n").first { $0.contains("  path: ") })
        let redactedPath = try XCTUnwrap(pathLine.components(separatedBy: "  path: ").last)

        let lineLookup = try XCTUnwrap(logger.diagnosticRedactionMapStore.lookup(query: redactedPath))
        XCTAssertTrue(lineLookup.resolvedPaths.contains(realDoc.path))

        let tokenRegex = try NSRegularExpression(pattern: #"<item_[0-9a-f]+>"#)
        let matches = tokenRegex.matches(in: redactedPath, range: NSRange(redactedPath.startIndex..<redactedPath.endIndex, in: redactedPath))
        let lastRange = try XCTUnwrap(matches.last.flatMap { Range($0.range, in: redactedPath) })
        let fileToken = String(redactedPath[lastRange])

        let tokenLookup = try XCTUnwrap(logger.diagnosticRedactionMapStore.lookup(query: fileToken))
        XCTAssertEqual(tokenLookup.matchedTokens.first?.originalValue, "Budget2026.xlsx")
        XCTAssertTrue(tokenLookup.resolvedPaths.contains(realDoc.path))
        XCTAssertTrue(tokenLookup.resolvedPaths.contains("/Volumes/MyExternalDisk/PrivateFolder/Budget2026.xlsx"))

        // 4. Verify max retention limit (10 maps) prunes older records.
        let isolatedStore = DiagnosticRedactionMapStore(
            directoryURL: root.appendingPathComponent("RetentionMaps", isDirectory: true),
            maxRetainedMaps: 10
        )
        for index in 1...12 {
            let id = String(format: "20261204-2300%02d-aaaa", index)
            try isolatedStore.save(DiagnosticRedactionMapRecord(
                exportID: id,
                createdAt: "2026-12-04 23:00:\(String(format: "%02d", index))",
                tokens: ["<item_0001>": "file-\(index).txt"],
                paths: []
            ))
        }
        let retained = isolatedStore.listRecords()
        XCTAssertEqual(retained.count, 10)
        XCTAssertEqual(retained.first?.exportID, "20261204-230012-aaaa")
        XCTAssertFalse(retained.contains { $0.exportID == "20261204-230001-aaaa" })

        // 5. Verify clearLog() also clears local redaction maps.
        logger.clearLog()
        XCTAssertTrue(logger.diagnosticRedactionMapStore.listRecords().isEmpty)
    }

    func testNonPrivacyFileHealthSummaryAndPathStateRecordMetadataWithoutLeakingUsername() throws {
        let root = try XCTUnwrap(tempRootURL)
        let sampleFile = root.appendingPathComponent("HealthCheck.docx")
        try Data("hello".utf8).write(to: sampleFile)
        try fileManager.setAttributes([.posixPermissions: 0o640], ofItemAtPath: sampleFile.path)

        let summary = logger.fileHealthSummary(for: sampleFile)
        XCTAssertTrue(summary.contains("kind=file"))
        XCTAssertTrue(summary.contains("owner=current_user"))
        XCTAssertTrue(summary.contains("mode=0640"))
        XCTAssertTrue(summary.contains("flags=0x"))
        XCTAssertTrue(summary.contains("acl=false"))
        XCTAssertTrue(summary.contains("dataless=false"))
        XCTAssertTrue(summary.contains("path_bytes="))
        XCTAssertTrue(summary.contains("name_bytes="))
        let currentUsername = NSUserName()
        if currentUsername.count >= 3 {
            XCTAssertFalse(summary.contains(currentUsername))
        }

        logger.logPathState("health_probe", url: sampleFile, level: "DIAG")
        logger.flush()
        let logContent = try String(contentsOf: logger.logFileURL, encoding: .utf8)
        XCTAssertTrue(logContent.contains("owner_role: current_user"))
        XCTAssertTrue(logContent.contains("bsd_flags: 0x"))
        XCTAssertTrue(logContent.contains("has_acl: false"))
        XCTAssertTrue(logContent.contains("is_dataless: false"))
        XCTAssertTrue(logContent.contains("path_utf8_bytes:"))
        XCTAssertTrue(logContent.contains("name_utf8_bytes:"))
    }

    func testTokenLookupDisplaySelectionPrefersExistingPathAndHandlesSymlinksAndPermissionDenied() throws {
        let root = try XCTUnwrap(tempRootURL)
        let missingPath = "/Volumes/Disk/AppPorts_Tools/.gradle"
        let existingPath = "/Volumes/Disk/AppPorts_Tools/.npm"
        let thirdPath = "/Volumes/Disk/AppPorts_Tools/.cargo"
        let result = DiagnosticTokenLookupResult(
            exportID: "20261204-233857-abed",
            createdAt: "2026-12-04 23:38:57",
            restoredText: "AppPorts_Tools",
            matchedTokens: [.init(token: "<item_013c>", originalValue: "AppPorts_Tools")],
            resolvedPaths: [missingPath, existingPath, thirdPath]
        )

        let withExisting = DiagnosticTokenLookupDialog.resolveDisplaySelection(
            result: result,
            inspectPresence: { $0 == existingPath ? .exists : .missing }
        )
        XCTAssertEqual(withExisting.primaryPath, existingPath)
        XCTAssertEqual(withExisting.revealPath, existingPath)
        XCTAssertEqual(withExisting.additionalPaths, [missingPath, thirdPath])
        XCTAssertFalse(withExisting.showsMissingPathWarning)

        let allMissing = DiagnosticTokenLookupDialog.resolveDisplaySelection(
            result: result,
            inspectPresence: { _ in .missing }
        )
        XCTAssertEqual(allMissing.primaryPath, missingPath)
        XCTAssertNil(allMissing.revealPath)
        XCTAssertEqual(allMissing.additionalPaths, [existingPath, thirdPath])
        XCTAssertTrue(allMissing.showsMissingPathWarning)

        // 权限受阻路径不得误报“文件已删除”，并回退至最近可访问父目录供 Finder 打开。
        let deniedResult = DiagnosticTokenLookupResult(
            exportID: "20261204-233857-abed",
            createdAt: "2026-12-04 23:38:57",
            restoredText: "Secret.docx",
            matchedTokens: [.init(token: "<item_9c12>", originalValue: "Secret.docx")],
            resolvedPaths: ["/Users/alice/Documents/LockedDir/Secret.docx"]
        )
        let deniedSelection = DiagnosticTokenLookupDialog.resolveDisplaySelection(
            result: deniedResult,
            inspectPresence: { path in
                if path == "/Users/alice/Documents/LockedDir/Secret.docx" { return .permissionDenied }
                if path == "/Users/alice/Documents/LockedDir" { return .exists }
                return .missing
            }
        )
        XCTAssertEqual(deniedSelection.primaryPath, "/Users/alice/Documents/LockedDir/Secret.docx")
        XCTAssertEqual(deniedSelection.revealPath, "/Users/alice/Documents/LockedDir")
        XCTAssertFalse(deniedSelection.showsMissingPathWarning)

        // 真实悬空软链与隐藏目录都应由 lstat 识别为存在，不误报缺失。
        let hiddenDir = root.appendingPathComponent(".hidden_gradle", isDirectory: true)
        try fileManager.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        XCTAssertEqual(DiagnosticTokenLookupDialog.inspectPathPresence(at: hiddenDir.path), .exists)

        let brokenLink = root.appendingPathComponent("broken-link")
        try fileManager.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: root.appendingPathComponent("nonexistent-target").path)
        XCTAssertEqual(DiagnosticTokenLookupDialog.inspectPathPresence(at: brokenLink.path), .exists)

        // 单查目录代号时应优先截断还原到该目录本身（如 AppPorts_Tools），同时保留完整子路径作上下文。
        let store = DiagnosticRedactionMapStore(directoryURL: root.appendingPathComponent("PrefixLookupMaps", isDirectory: true))
        try store.save(DiagnosticRedactionMapRecord(
            exportID: "20261204-235000-beef",
            createdAt: "2026-12-04 23:50:00",
            tokens: [
                "<item_2a86>": "appdisks",
                "<item_013c>": "AppPorts_Tools",
                "<item_d0a7>": ".gradle"
            ],
            paths: [
                .init(
                    redactedPath: "/Volumes/<redacted-volume>/<item_2a86>/<item_013c>/.<item_d0a7>",
                    originalPath: "/Volumes/hano/appdisks/AppPorts_Tools/.gradle"
                )
            ]
        ))
        let dirLookup = try XCTUnwrap(store.lookup(query: "<item_013c>"))
        XCTAssertEqual(dirLookup.resolvedPaths.first, "/Volumes/hano/appdisks/AppPorts_Tools")
        XCTAssertTrue(dirLookup.resolvedPaths.contains("/Volumes/hano/appdisks/AppPorts_Tools/.gradle"))
    }

    func testRedactionCoversPlistRegistryNamesEscapedJSONPathsExtraKeysPlaceholderContinuationAndTaskPrefixes() {
        let raw = """
        \t<key>IORegistryEntryName</key>
        \t<string>Devil</string>
        \t<key>Name</key>
        \t<string>Data_b</string>
        \t<key>Name</key>
        \t<string>Macintosh HD</string>
        \t<key>IORegistryEntryName</key>
        \t<string>AppPorts-com.tencent.WeWorkMac-cefcache-87cb09</string>
        \t<key>IORegistryEntryName</key>
        \t<string>AppPorts-CorpSecret-cs-918e28</string>
        [2026-10-15 17:38:24] [ERROR] [session:TEST] [pid:1]   external_path: /Volumes/<redacted-volume>/00_System_Infra/SecretProject
        [2026-10-15 17:38:24] [ERROR] [session:TEST] [pid:1]   local_path: /Users/alice/Documents/SecretProject
        [2026-10-15 17:38:24] [ERROR] [session:TEST] [pid:1]   item_name: SecretProject
        [2026-10-15 17:38:24] [ERROR] [session:TEST] [pid:1]   item_name: WeChat.app
        [2026-10-15 17:38:24] [ERROR] [session:TEST] [pid:1]   custom_backup_path: /Volumes/Devil/PrivateBackup/Report.pdf
        [2026-11-25 22:52:00] [ERROR] [session:TEST] [pid:1]   task_title: 正在还原「Group Containers: appstore」
        [2026-11-25 22:52:00] [ERROR] [session:TEST] [pid:1]   path: ~/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/appstore
          "asiSignatures" : ["failed integrity checks for container at \\/Users\\/alice_real\\/Library\\/Containers\\/com.tencent.WeWorkMac\\/Data: Invalid argument"],
        """

        let session = DiagnosticRedactionSession(mode: .redactedPaths)
        let redacted = session.redactLogText(raw)

        // 1. Plist IORegistryEntryName & Name redact user external volumes while keeping system & standard AppPorts volume names.
        XCTAssertTrue(redacted.contains("<key>IORegistryEntryName</key>\n\t<string><redacted-volume></string>"))
        XCTAssertTrue(redacted.contains("<key>Name</key>\n\t<string><redacted-volume></string>"))
        XCTAssertTrue(redacted.contains("<key>Name</key>\n\t<string>Macintosh HD</string>"))
        XCTAssertTrue(redacted.contains("<string>AppPorts-com.tencent.WeWorkMac-cefcache-87cb09</string>"))
        XCTAssertFalse(redacted.contains("Devil"))
        XCTAssertFalse(redacted.contains("Data_b"))
        XCTAssertFalse(redacted.contains("CorpSecret"))

        // 2. Placeholder-containing paths and extra path/item_name keys are redacted cleanly.
        XCTAssertFalse(redacted.contains("00_System_Infra"))
        XCTAssertFalse(redacted.contains("SecretProject"))
        XCTAssertFalse(redacted.contains("PrivateBackup"))
        XCTAssertFalse(redacted.contains("Report.pdf"))
        XCTAssertTrue(redacted.contains("item_name: WeChat.app"))
        XCTAssertTrue(redacted.contains(".pdf"))

        // 3. JSON-escaped paths redact username while preserving JSON escaping and trailing error text.
        XCTAssertFalse(redacted.contains("alice_real"))
        XCTAssertTrue(redacted.contains(#"\/Users\/<redacted-user>\/Library\/Containers\/com.tencent.WeWorkMac\/Data: Invalid argument"#))

        // 4. task_title preserves category prefix without spurious [special_chars] and matches the path token.
        XCTAssertFalse(redacted.contains("[special_chars]"))
        XCTAssertTrue(redacted.contains("正在还原「Group Containers: <item_"))
        let tokenRegex = try! NSRegularExpression(pattern: #"<item_[0-9a-f]+>"#)
        let titleLine = redacted.components(separatedBy: "\n").first { $0.contains("task_title:") }!
        let pathLine = redacted.components(separatedBy: "\n").first { $0.contains("6N38VWS5BX.ru.keepcoder.Telegram/") }!
        let titleMatch = tokenRegex.firstMatch(in: titleLine, range: NSRange(titleLine.startIndex..<titleLine.endIndex, in: titleLine))!
        let pathMatch = tokenRegex.firstMatch(in: pathLine, range: NSRange(pathLine.startIndex..<pathLine.endIndex, in: pathLine))!
        XCTAssertEqual(
            String(titleLine[Range(titleMatch.range, in: titleLine)!]),
            String(pathLine[Range(pathMatch.range, in: pathLine)!])
        )
    }

    func testRedactionHandlesApostrophePathsLocalizedTaskQuotesAndJSONEmbeddedPlist() {
        let session = DiagnosticRedactionSession(mode: .redactedPaths)

        // 1. Paths containing in-word apostrophes redact completely while keeping single-quoted wrappers intact.
        let apostropheLog = """
        [2026-12-20 12:00:00] [ERROR] failed on /Volumes/Bob's SSD/My Secret/report.pdf and /Users/o'connor/Documents/Tax.xlsx
        [2026-12-20 12:00:01] [ERROR] url=file:///Volumes/Bob's%20SSD/Secret%20Dir user='/Users/alice'
        [2026-12-20 12:00:02] [ERROR] json="\\/Volumes\\/Bob's SSD\\/SecretDir\\/file.txt"
        """
        let redactedLog = session.redactLogText(apostropheLog)
        XCTAssertFalse(redactedLog.contains("Bob's"))
        XCTAssertFalse(redactedLog.contains("o'connor"))
        XCTAssertFalse(redactedLog.contains("My Secret"))
        XCTAssertFalse(redactedLog.contains("SecretDir"))
        XCTAssertTrue(redactedLog.contains("user='/Users/<redacted-user>'"))
        XCTAssertTrue(redactedLog.contains("file:///Volumes/<redacted-volume>/"))

        // 2. Non-Chinese localized task title quote pairs redact custom directory names.
        for localizedTitle in [
            #"Mount Migration "SecretWorkspace""#,
            "Mount Migration “SecretWorkspace”",
            "Migration „SecretWorkspace“",
            "Migration « SecretWorkspace »"
        ] {
            let redactedTitle = session.redactFieldValue(localizedTitle, forKey: "task_title")
            XCTAssertFalse(redactedTitle.contains("SecretWorkspace"), "Failed for title: \(localizedTitle) -> \(redactedTitle)")
            XCTAssertTrue(redactedTitle.contains("<item_"), "Expected token for title: \(localizedTitle) -> \(redactedTitle)")
        }

        // 3. JSON-embedded XML plist output redacts VolumeName / IORegistryEntryName.
        let jsonPayload: [String: Any] = [
            "output": "<dict>\n<key>VolumeName</key>\n<string>Bob's Private Disk</string>\n</dict>",
            "item_name": "SecretWorkspace"
        ]
        let redactedJSON = session.redactJSONValue(jsonPayload) as? [String: Any]
        let outputValue = redactedJSON?["output"] as? String ?? ""
        let itemValue = redactedJSON?["item_name"] as? String ?? ""
        XCTAssertFalse(outputValue.contains("Bob's Private Disk"))
        XCTAssertTrue(outputValue.contains("<string><redacted-volume></string>"))
        XCTAssertFalse(itemValue.contains("SecretWorkspace"))
        XCTAssertTrue(itemValue.hasPrefix("<item_"))
    }

    func testRedactionCoversTrailingCommandPathsAndPreservesHiddenFileURLTokens() {
        let session = DiagnosticRedactionSession(mode: .redactedPaths)

        // 1. Multiple paths separated by command flags (e.g. `-mountpoint` / `-mountPoint`) must ALL be redacted.
        let cmdLog = """
        [2026-12-21 12:00:00] [DIAG] command: hdiutil attach /Volumes/PrivateSSD/AppPorts Volumes/AppPortsPool-1.sparsebundle -mountpoint /Users/alice_secret/Library/Containers/com.example.demo/Data
        [2026-12-21 12:00:00] [DIAG] command: diskutil mount -mountPoint /Volumes/PrivateSSD/Temp -mountOptions noowners /Users/bob_secret/Library/Containers/com.example.demo/Data
        """
        let redactedCmd = session.redactLogText(cmdLog)
        XCTAssertFalse(redactedCmd.contains("PrivateSSD"))
        XCTAssertFalse(redactedCmd.contains("alice_secret"))
        XCTAssertFalse(redactedCmd.contains("bob_secret"))
        XCTAssertTrue(redactedCmd.contains("/Volumes/<redacted-volume>/"))
        XCTAssertTrue(redactedCmd.contains("-mountpoint /Users/<redacted-user>/Library/Containers/com.example.demo/Data"))
        XCTAssertTrue(redactedCmd.contains("-mountOptions noowners /Users/<redacted-user>/Library/Containers/com.example.demo/Data"))

        // 2. Hidden dotfiles & AppleDouble entries inside `file://` URLs must not be double-redacted.
        let urlLog = """
        [2026-12-21 12:00:01] [DIAG] a=file:///Volumes/PrivateSSD/.secret_env b=file:///Volumes/PrivateSSD/._secret_resource
        """
        let redactedURL = session.redactLogText(urlLog)
        XCTAssertFalse(redactedURL.contains("PrivateSSD"))
        XCTAssertFalse(redactedURL.contains("secret_env"))
        XCTAssertFalse(redactedURL.contains("secret_resource"))
        let record = session.makeMapRecord(createdAt: "2026-12-21T12:00:00Z")
        let tokenOriginals = Array((record?.tokens.values).map(Array.init) ?? [])
        XCTAssertFalse(tokenOriginals.contains { $0.contains("<item_") })
        XCTAssertTrue(tokenOriginals.contains("secret_env") || tokenOriginals.contains(".secret_env"))
        XCTAssertTrue(tokenOriginals.contains("secret_resource") || tokenOriginals.contains("._secret_resource"))
    }

    func testDiskInfoPlistParsingExtractsSolidStateProtocolAndAPFSPhysicalStore() throws {
        let plist: [String: Any] = [
            "DeviceIdentifier": "disk5s1",
            "ParentWholeDisk": "disk5",
            "VolumeUUID": "VOL-HDD-001",
            "VolumeName": "TOSHIBA",
            "FilesystemType": "apfs",
            "APFSContainerReference": "disk5",
            "MountPoint": "/Volumes/TOSHIBA",
            "BusProtocol": "USB",
            "SolidState": false,
            "DeviceBlockSize": 4096,
            "MediaName": "TOSHIBA External USB 3.0",
            "APFSPhysicalStores": [
                ["APFSPhysicalStore": "disk4s2"]
            ]
        ]

        let parsed = AppLogger.parseDiskInfoPlist(plist)
        XCTAssertEqual(parsed.solidState, false)
        XCTAssertEqual(parsed.busProtocol, "USB")
        XCTAssertEqual(parsed.physicalStore, "disk4s2")
        XCTAssertEqual(parsed.parentWholeDisk, "disk5")
        XCTAssertTrue(parsed.logDetails.contains { $0.0 == "solid_state" && $0.1 == "false" })
        XCTAssertTrue(parsed.logDetails.contains { $0.0 == "bus_protocol" && $0.1 == "USB" })

        let terms = parsed.searchIdentifiers(volumeName: "TOSHIBA")
        XCTAssertTrue(terms.contains("disk4s2"))
        XCTAssertTrue(terms.contains("disk4"))
        XCTAssertTrue(terms.contains("disk5"))

        let volumeInfo = try DiskUtility.parseVolumeInfo(plist, target: "/Volumes/TOSHIBA")
        XCTAssertEqual(volumeInfo.isSolidState, false)
        XCTAssertEqual(volumeInfo.busProtocol, "USB")

        // A subdirectory must resolve to its mounted volume root before calling diskutil info.
        let nestedDir = try XCTUnwrap(tempRootURL).appendingPathComponent("nested-subdir", isDirectory: true)
        try fileManager.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let targetPath = AppLogger.diskutilTargetPath(for: nestedDir)
        XCTAssertNotEqual(targetPath, nestedDir.standardizedFileURL.path)
        XCTAssertEqual(targetPath, DiskUtility.mountedVolumePath(containing: nestedDir))
    }

    private func stringValues(in value: Any) -> [String] {
        if let string = value as? String { return [string] }
        if let array = value as? [Any] { return array.flatMap(stringValues) }
        if let dictionary = value as? [String: Any] { return dictionary.values.flatMap(stringValues) }
        return []
    }
}
