import CryptoKit
import Darwin
import Foundation
import SystemConfiguration

enum DiagnosticRedactionMode: String, Codable, Sendable {
    case redactedPaths = "share_safe_redacted_paths"
    case fullPaths = "share_safe_full_paths"
}

struct DiagnosticRedactionMapRecord: Codable, Sendable, Equatable {
    struct PathEntry: Codable, Sendable, Equatable {
        let redactedPath: String
        let originalPath: String
    }

    let exportID: String
    let createdAt: String
    let tokens: [String: String]
    let paths: [PathEntry]
}

struct DiagnosticTokenLookupResult: Sendable, Equatable {
    struct MatchedToken: Sendable, Equatable {
        let token: String
        let originalValue: String
    }

    let exportID: String
    let createdAt: String
    let restoredText: String
    let matchedTokens: [MatchedToken]
    let resolvedPaths: [String]
}

/// 负责单次诊断包导出内的结构化脱敏、同包一致短代号生成与本机映射采集。
/// 每次导出持有独立的临时随机盐值（不落盘），保证同包跨文件代号一致且跨导出不可关联。
final class DiagnosticRedactionSession: @unchecked Sendable {
    let exportID: String
    let mode: DiagnosticRedactionMode

    private let homeDirectory: String
    private let hostNames: [String]
    private let volumeNameLabels: Set<String>
    private let salt: String
    private let lock = NSLock()

    private var segmentToToken: [String: String] = [:]
    private var tokenToSegment: [String: String] = [:]
    private var redactedToOriginalPath: [String: String] = [:]

    private static let maxStoredTokenCount = 5_000
    private static let maxStoredPathCount = 2_000

    private static let pathDetailKeys: Set<String> = [
        "path", "standardized_path", "parent_path",
        "symlink_target", "contents_symlink_target", "macos_symlink_target",
        "relative_path", "source", "destination", "source_path", "destination_path",
        "external_path", "local_path", "old_path", "real_path", "original_path",
        "retained_path", "library_path", "failing_path", "recorded_application_path",
        "mount_point", "target_mount_point", "current_mount_point",
        "external_root", "external_directory", "local_apps_directory",
        "current_directory", "volume_root", "existing_destination", "backup", "mount",
        "bundle_path", "target", "log_file", "new_path", "directory",
        "app_path", "identity_bundle_path", "real_app_path",
        "executable", "previous_executable", "plist",
        "error_file_path", "error_underlying_file_path",
        "error_NSSourceFilePathErrorKey", "error_NSDestinationFilePath",
        "error_NSURLPathKey", "error_url",
        "cause_file_path", "cause_underlying_file_path",
        "cause_NSSourceFilePathErrorKey", "cause_NSDestinationFilePath",
        "cause_NSURLPathKey", "cause_url",
        "error_lock_path", "cause_lock_path",
        "error_application_path", "cause_application_path",
        "error_related_record_path", "cause_related_record_path",
        "application_path", "related_record_path", "lock_path"
    ]

    private static let nonPathSuffixKeys: Set<String> = [
        "is_directory", "directory_count", "path_utf8_bytes"
    ]
    private static let multiLinePathKeys: Set<String> = ["resource_paths", "unclaimed_paths"]
    private static let commaSeparatedPathKeys: Set<String> = ["roots"]
    private static let issueListKeys: Set<String> = ["issues"]
    private static let logFileNameKeys: Set<String> = ["log_file_name", "trace_log_file_name"]
    private static let taskTitleKeys: Set<String> = ["task_title", "title"]
    private static let itemNameKeys: Set<String> = ["item_name"]
    private static let errorDescriptionKeys: Set<String> = [
        "error_description", "error_underlying_description", "error_NSDebugDescription",
        "cause_description", "cause_underlying_description", "cause_NSDebugDescription",
        "description", "reason", "recovered_error"
    ]

    private static let rootSystemSegments: Set<String> = [
        "~", "Applications", "System", "Library", "private", "var", "tmp",
        "usr", "bin", "sbin", "opt", "dev", "etc", "Cores", "Users", "Volumes",
        "<redacted-user>", "<redacted-volume>"
    ]

    private static let standardUserHomeDirs: Set<String> = [
        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public",
        "Applications", "Library"
    ]

    private static let standardLibraryDirs: Set<String> = [
        "Application Support", "Containers", "Group Containers", "Caches",
        "Preferences", "Logs", "Saved Application State", "Cookies",
        "HTTPStorages", "WebKit", "LaunchAgents", "LaunchDaemons",
        "Application Scripts", "Keychains", "Calendars", "Mail", "Messages",
        "SyncedPreferences", "Mobile Documents", "CloudStorage", "Filters",
        "PDF Services", "ColorPickers", "KeyBindings", "ColorSync", "QuickLook",
        "Images", "Compositions", "Favorites", "FontCollections", "Sounds",
        "Components", "Audio", "Keyboard Layouts", "Colors", "Dictionaries",
        "AddressBook", "SyncServices", "iCloud", "People"
    ]

    private static let standardContainerDirs: Set<String> = [
        "Data", "Container.plist", "Documents", "Library", "Desktop", "Downloads",
        "Movies", "Music", "Pictures", "Caches", "Application Support", "Preferences",
        "tmp", "xwechat_files", "all_users", "WMPF", "WeChat", "QQ", "WeWorkMac",
        "Profiles", "msg", "file", "video", "image", "attach", "storage", "cefcache",
        "Message", "MessageTemp", "File", "Image", "Video", "Stickers", "Avatar",
        "Backup", "login"
    ]

    private static let standardAppBundleSegments: Set<String> = [
        "Contents", "MacOS", "Resources", "Frameworks", "PlugIns", "Helpers",
        "XPCServices", "Library", "_CodeSignature", "Info.plist", "PkgInfo",
        "CodeResources", "SharedSupport", "real_app_path.txt", "AppPorts"
    ]

    private static let standardToolDotDirs: Set<String> = [
        ".gradle", ".npm", ".yarn", ".pnpm-store", ".cargo", ".rustup",
        ".m2", ".docker", ".ollama", ".cache", ".conda", ".pyenv",
        ".nvm", ".cocoapods", ".android"
    ]

    private static let appPortsFixedNames: Set<String> = [
        "AppPorts", "AppPorts.noindex", "SignatureBackups", "DiagnosticMaps",
        "shipit-recovery", "AppPorts_Log.txt", "AppPorts_Log.1.txt",
        "AppPorts_Trace.txt", "AppPorts_Trace.1.txt",
        ".AppPorts_Log.lock", ".AppPorts_Log.operations.json",
        "operation.lock", "container-mounts.plist", "container-mounts.plist.lock",
        "app-search-records.json", "migration-task-history.json",
        "re-sign-at-login.sh", "disk-ejection-pauses.plist",
        "update-guardian-ready.plist",
        "com.shimoko.AppPorts.container-mount.plist",
        "com.shimoko.AppPorts.update-guardian.plist",
        "com.shimoko.AppPorts.app-library-recovery.plist"
    ]

    private static let systemSpecialFileNames: Set<String> = [
        ".DS_Store", "." + "localized", ".Spotlight-V100", ".fseventsd",
        ".TemporaryItems", ".Trashes", "Info.plist", "PkgInfo", "CodeResources"
    ]

    private static let standardTaskLabels: Set<String> = [
        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public",
        "Caches", "Application Support", "Containers", "Group Containers",
        "QQ", "WeChat", "微信", "企业微信", "网易云音乐",
        "Gradle 缓存", "npm 缓存", "Yarn 缓存", "Cargo 缓存", "Docker 数据",
        "Homebrew 缓存", "Ollama 模型", "CocoaPods 缓存", "Android SDK"
    ]

    private static let accountContainerParentSegments: Set<String> = [
        "xwechat_files", "WeChat", "QQ", "WeWorkMac", "Profiles", "Message"
    ]

    private static let safeVolumeSlugTokens: Set<String> = [
        "file", "video", "image", "attach", "storage", "cefcache", "Caches",
        "QQ", "Downloads", "Documents", "Desktop", "Movies", "Music", "Pictures",
        "npm", "gradle", "yarn", "cargo", "docker", "ollama", "cache", "Data",
        "Application", "Support", "Library", "Containers"
    ]

    private static let taskCategoryPrefixes: [String] = [
        "Group Containers: ", "Containers: ", "Application Support: ",
        "Caches: ", "Preferences: ", "Saved Application State: ", "Logs: "
    ]

    private static let systemAPFSVolumeNames: Set<String> = [
        "Macintosh HD", "Macintosh HD - Data", "Preboot", "Recovery", "VM",
        "Update", "Data", "Hardware", "xART", "iSCPreboot", "AppleAPFSMedia"
    ]

    private static let networkShareRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(smb|afp|cifs|nfs)://[^\s"'<>]+"#
    )
    private static let plistVolumeEntryRegex = try! NSRegularExpression(
        pattern: #"(<key>(VolumeName|IORegistryEntryName|Name)</key>\s*<string>)([^<]*)(</string>)"#
    )
    private static let usersPathRegex = try! NSRegularExpression(
        pattern: #"/Users/(?:[^/\r\n"',;<>]|'(?=[A-Za-z0-9%]))+"#
    )
    private static let volumesPathRegex = try! NSRegularExpression(
        pattern: #"/Volumes/(?:[^/\r\n"',;<>]|'(?=[A-Za-z0-9%]))+"#
    )
    private static let dotLocalHostRegex = try! NSRegularExpression(
        pattern: #"\b[A-Za-z0-9][A-Za-z0-9_-]{1,62}\.local\b"#
    )
    private static let fileURLRegex = try! NSRegularExpression(
        pattern: #"file:///(?:[^\s"'<>|,;）\)\]]|'(?=[A-Za-z0-9%]))+"#
    )
    private static let escapedJSONPathRegex = try! NSRegularExpression(
        pattern: #"\\/(?:Users|Volumes|Applications|Library|System|private|var|tmp)\\/(?:<(?:redacted-user|redacted-volume|(?:item|account)_[0-9a-f]{4,16})>|[^\r\n"'<>|,;）\)\]]|'(?=[A-Za-z0-9%]))+"#
    )
    private static let absolutePathInTextRegex = try! NSRegularExpression(
        pattern: #"(?:~/|/(?:Users|Volumes|Applications|Library|System|private|var|tmp)/)(?:<(?:redacted-user|redacted-volume|(?:item|account)_[0-9a-f]{4,16})>|[^\r\n"'<>|,;）\)\]]|'(?=[A-Za-z0-9%]))+"#
    )
    private static let apfsVolumeNameRegex = try! NSRegularExpression(
        pattern: #"\bAppPorts-(?!Diagnostic-|update-)([^\s"'<>/,;）\)\]]+)"#
    )
    private static let wxidInlineRegex = try! NSRegularExpression(
        pattern: #"(?i)\bwxid_[A-Za-z0-9_-]{4,}\b"#
    )
    private static let logLinePrefixRegex = try! NSRegularExpression(
        pattern: #"^((?:\[[^\]\r\n]*\][ \t]*)*)(.*)$"#
    )
    private static let keyValueLineRegex = try! NSRegularExpression(
        pattern: #"^([ \t]*)([^:\r\n]+?)(:[ \t]*)(.*)$"#
    )
    private static let errorTrailingPathRegex = try! NSRegularExpression(
        pattern: #"(?m)^((?:路径|检查源端目录|校验目标端目录|校验源端目录|读取目录|复制源端|复制目标端|Path|Source|Destination|.*?(?:保留原件|保留两端|保留数据|后重试|然后继续|子目录|原迁移|权限))[:：][ \t]*)([^\r\n]+)$"#
    )
    private static let commandFlagSplitRegex = try! NSRegularExpression(
        pattern: #"[ \t]+-(?:mountOptions|mount[Pp]oint|nomount|plist|force|nobrowse|owners|noowners)\b"#
    )
    private static let issueLineRegex = try! NSRegularExpression(
        pattern: #"^(.+?)([ \t]+\[permissionDenied=(?:true|false)\]:.*)$"#
    )
    private static let hex32Regex = try! NSRegularExpression(pattern: #"^[0-9a-fA-F]{32}$"#)
    private static let digitsAccountRegex = try! NSRegularExpression(pattern: #"^\d{5,15}$"#)
    private static let uuidRegex = try! NSRegularExpression(
        pattern: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#
    )
    private static let extensionRegex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9]{1,10}$"#)
    private static let diagnosticArchiveNameRegex = try! NSRegularExpression(
        pattern: #"^AppPorts-Diagnostic-\d{8}-\d{6}\.zip$"#
    )

    nonisolated init(
        mode: DiagnosticRedactionMode,
        exportID: String = DiagnosticRedactionSession.makeExportID(),
        homeDirectory: String = NSHomeDirectory(),
        hostNames: [String]? = nil,
        volumeNameLabels: Set<String> = ["volume", "volume_name", "drive_name", "卷名称", "Volume Name"],
        salt: String = UUID().uuidString
    ) {
        self.mode = mode
        self.exportID = exportID
        self.homeDirectory = homeDirectory
        self.hostNames = Self.normalizedHostNames(hostNames ?? Self.currentLocalHostNames())
        var labels = volumeNameLabels
        labels.insert("drive_name")
        self.volumeNameLabels = labels
        self.salt = salt
    }

    nonisolated static func makeExportID(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = String(UUID().uuidString.prefix(4)).lowercased()
        return "\(formatter.string(from: date))-\(suffix)"
    }

    nonisolated static func currentLocalHostNames() -> [String] {
        var names: [String] = []
        if let computer = SCDynamicStoreCopyComputerName(nil, nil) as String?, !computer.isEmpty {
            names.append(computer)
        }
        if let localHost = SCDynamicStoreCopyLocalHostName(nil) as String?, !localHost.isEmpty {
            names.append(localHost)
            names.append("\(localHost).local")
        }
        let processHost = ProcessInfo.processInfo.hostName
        if !processHost.isEmpty {
            names.append(processHost)
        }
        return names
    }

    nonisolated private static func normalizedHostNames(_ raw: [String]) -> [String] {
        let ignored: Set<String> = ["localhost", "mac", "macbook", "imac", "mini", "studio"]
        var unique: [String] = []
        var seen = Set<String>()
        for candidate in raw {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 4,
                  !ignored.contains(trimmed.lowercased()),
                  seen.insert(trimmed).inserted else { continue }
            unique.append(trimmed)
        }
        return unique.sorted { $0.count > $1.count }
    }

    /// 导出本次脱敏生成的本地私密映射记录（无映射项时返回 nil）。
    nonisolated func makeMapRecord(createdAt: String) -> DiagnosticRedactionMapRecord? {
        guard mode == .redactedPaths else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard !tokenToSegment.isEmpty || !redactedToOriginalPath.isEmpty else { return nil }
        let pathEntries = redactedToOriginalPath
            .map { DiagnosticRedactionMapRecord.PathEntry(redactedPath: $0.key, originalPath: $0.value) }
            .sorted { $0.redactedPath < $1.redactedPath }
        return DiagnosticRedactionMapRecord(
            exportID: exportID,
            createdAt: createdAt,
            tokens: tokenToSegment,
            paths: pathEntries
        )
    }

    /// 对自由日志文本或完整多行日志执行脱敏。
    nonisolated func redactLogText(_ rawText: String) -> String {
        guard !rawText.isEmpty else { return rawText }
        // 先处理跨行 XML plist 卷名字段（VolumeName / IORegistryEntryName / Name），再逐行做字段感知与全文脱敏
        let plistProtected = redactPlistVolumeEntries(in: rawText)
        let lines = plistProtected.components(separatedBy: "\n")
        return lines.map(redactSingleLogLine).joined(separator: "\n")
    }

    /// 对 JSON 对象树执行字段感知脱敏。
    nonisolated func redactJSONValue(_ value: Any, key: String? = nil) -> Any {
        if let text = value as? String {
            return redactFieldValue(text, forKey: key)
        }
        if let array = value as? [Any] {
            return array.map { redactJSONValue($0, key: key) }
        }
        if let dict = value as? [String: Any] {
            return dict.reduce(into: [String: Any]()) { result, entry in
                result[entry.key] = redactJSONValue(entry.value, key: entry.key)
            }
        }
        return value
    }

    /// 按字段语义脱敏单个键值。
    nonisolated func redactFieldValue(_ value: String, forKey key: String?) -> String {
        guard !value.isEmpty else { return value }
        guard let key else { return redactFreeText(value) }

        if volumeNameLabels.contains(key) {
            return "<redacted-volume>"
        }
        if mode == .redactedPaths {
            if Self.logFileNameKeys.contains(key) {
                return redactLogFileName(value)
            }
            if Self.taskTitleKeys.contains(key) {
                return redactTaskTitle(value)
            }
            if Self.itemNameKeys.contains(key) {
                return redactItemNameValue(value)
            }
            if isPathDetailKey(key) {
                return redactStructuredPath(value)
            }
            if isMultiLinePathKey(key) {
                return value.components(separatedBy: "\n")
                    .map { line in line.isEmpty ? "" : redactStructuredPath(line) }
                    .joined(separator: "\n")
            }
            if Self.commaSeparatedPathKeys.contains(key) {
                return value.components(separatedBy: ", ")
                    .map { part in part.isEmpty ? "" : redactStructuredPath(part) }
                    .joined(separator: ", ")
            }
            if Self.issueListKeys.contains(key) {
                return redactIssuesBlock(value)
            }
            if Self.errorDescriptionKeys.contains(key) {
                return redactErrorDescription(value)
            }
        }
        return redactFreeText(value)
    }

    nonisolated private func redactSingleLogLine(_ line: String) -> String {
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let prefixMatch = Self.logLinePrefixRegex.firstMatch(in: line, range: range),
              let prefixRange = Range(prefixMatch.range(at: 1), in: line),
              let bodyRange = Range(prefixMatch.range(at: 2), in: line) else {
            return redactFreeText(line)
        }
        let prefix = String(line[prefixRange])
        let body = String(line[bodyRange])

        let bodyNSRange = NSRange(body.startIndex..<body.endIndex, in: body)
        if let kvMatch = Self.keyValueLineRegex.firstMatch(in: body, range: bodyNSRange),
           let indentRange = Range(kvMatch.range(at: 1), in: body),
           let keyRange = Range(kvMatch.range(at: 2), in: body),
           let sepRange = Range(kvMatch.range(at: 3), in: body),
           let valRange = Range(kvMatch.range(at: 4), in: body) {
            let indent = String(body[indentRange])
            let key = String(body[keyRange]).trimmingCharacters(in: .whitespaces)
            let sep = String(body[sepRange])
            let rawValue = String(body[valRange])
            if isRecognizedKey(key) {
                let redactedValue = redactFieldValue(rawValue, forKey: key)
                return prefix + indent + String(body[keyRange]) + sep + redactedValue
            }
        }

        return prefix + redactFreeText(body)
    }

    nonisolated private func isPathDetailKey(_ key: String) -> Bool {
        if Self.pathDetailKeys.contains(key) { return true }
        if Self.nonPathSuffixKeys.contains(key) { return false }
        return key.hasSuffix("_path") || key.hasSuffix("_directory") || key.hasSuffix("_dir") || key.hasSuffix("_root")
    }

    nonisolated private func isMultiLinePathKey(_ key: String) -> Bool {
        Self.multiLinePathKeys.contains(key) || key.hasSuffix("_paths")
    }

    nonisolated private func isRecognizedKey(_ key: String) -> Bool {
        volumeNameLabels.contains(key)
            || isPathDetailKey(key)
            || isMultiLinePathKey(key)
            || Self.commaSeparatedPathKeys.contains(key)
            || Self.issueListKeys.contains(key)
            || Self.logFileNameKeys.contains(key)
            || Self.taskTitleKeys.contains(key)
            || Self.itemNameKeys.contains(key)
            || Self.errorDescriptionKeys.contains(key)
            || key == "command"
            || key == "output"
    }

    nonisolated private func redactFreeText(_ rawText: String) -> String {
        var text = rawText
        // 0. 内嵌 XML plist 卷名字段（JSON 字段或单段报错输出不会经过 redactLogText，需在此同样保护）
        if text.contains("<key>") {
            text = redactPlistVolumeEntries(in: text)
        }
        // 1. 网络共享地址（先脱敏，避免其中的路径或主机名被二次拆分）
        text = replaceRegex(Self.networkShareRegex, in: text, template: "$1://<redacted-share>")
        // 2. file:// URL（解码百分号编码并按模式脱敏）
        text = redactFileURLs(in: text)
        // 3. 日志内嵌 JSON 转义路径（如 \/Users\/name\/... 与 \/Volumes\/disk\/...）
        text = redactEscapedJSONPaths(in: text)
        // 4. 当前主目录与 /Users / /Volumes
        if mode == .fullPaths {
            text = applyBasePathRedaction(to: text)
            text = redactHostNames(in: text)
            return text
        }

        // 5. 默认严格路径脱敏模式：先脱敏正文中的绝对与波浪号路径（保留原路径用于本机反查表）
        text = redactInlinePaths(in: text)
        // 6. 兜底可能残留的裸 /Users、/Volumes、homeDirectory
        text = applyBasePathRedaction(to: text)
        // 7. 脱敏 APFS 自定义卷名（如 AppPorts-公司资料-slug-abcdef）
        text = redactAPFSVolumeNames(in: text)
        // 8. 脱敏正文中直接出现的 wxid_... 微信原始账号 ID
        text = replaceMatches(Self.wxidInlineRegex, in: text) { match in
            self.tokenForAccountSegment(match)
        }
        // 9. 兜底已知错误文案后紧跟的相对路径或裸文件名（含多行报错续行）
        text = redactKnownErrorTrailingPaths(in: text)
        // 10. 脱敏局域网主机名与本机计算机名
        text = redactHostNames(in: text)
        return text
    }

    nonisolated private func redactPlistVolumeEntries(in text: String) -> String {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = Self.plistVolumeEntryRegex.matches(in: text, range: nsRange)
        guard !matches.isEmpty else { return text }

        var output = ""
        var cursor = text.startIndex
        for match in matches {
            guard let fullRange = Range(match.range, in: text),
                  let openRange = Range(match.range(at: 1), in: text),
                  let keyRange = Range(match.range(at: 2), in: text),
                  let valRange = Range(match.range(at: 3), in: text),
                  let closeRange = Range(match.range(at: 4), in: text) else { continue }
            output.append(contentsOf: text[cursor..<fullRange.lowerBound])
            let keyName = String(text[keyRange])
            let rawValue = String(text[valRange])
            let replacementValue: String
            if keyName == "VolumeName" {
                replacementValue = "<redacted-volume>"
            } else if rawValue.isEmpty
                || rawValue == "<redacted-volume>"
                || rawValue.contains("<item_")
                || Self.systemAPFSVolumeNames.contains(rawValue) {
                replacementValue = rawValue
            } else if rawValue.hasPrefix("AppPorts-") {
                replacementValue = mode == .redactedPaths ? redactAPFSVolumeNames(in: rawValue) : rawValue
            } else {
                replacementValue = "<redacted-volume>"
            }
            output.append(contentsOf: text[openRange])
            output.append(contentsOf: replacementValue)
            output.append(contentsOf: text[closeRange])
            cursor = fullRange.upperBound
        }
        output.append(contentsOf: text[cursor...])
        return output
    }

    nonisolated private func redactEscapedJSONPaths(in text: String) -> String {
        guard text.contains("\\/") else { return text }
        return replaceMatches(Self.escapedJSONPathRegex, in: text) { rawMatch in
            let unescaped = rawMatch.replacingOccurrences(of: "\\/", with: "/")
            var candidate = unescaped
            var suffix = ""
            if let colonSpace = candidate.range(of: ": ") {
                suffix = String(candidate[colonSpace.lowerBound...])
                candidate = String(candidate[..<colonSpace.lowerBound])
            }
            let (pathSlice, extraSuffix) = self.splitTrailingCommandOrSentence(candidate)
            let redacted = self.mode == .fullPaths
                ? self.applyBasePathRedaction(to: pathSlice)
                : self.redactStructuredPath(pathSlice)
            let reescaped = redacted.replacingOccurrences(of: "/", with: "\\/")
            return reescaped + extraSuffix + suffix
        }
    }

    nonisolated private func redactErrorDescription(_ rawText: String) -> String {
        redactFreeText(rawText)
    }

    nonisolated private func redactKnownErrorTrailingPaths(in text: String) -> String {
        text.components(separatedBy: "\n").map { line -> String in
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = Self.errorTrailingPathRegex.firstMatch(in: line, range: range),
                  let headRange = Range(match.range(at: 1), in: line),
                  let tailRange = Range(match.range(at: 2), in: line) else {
                return line
            }
            let head = String(line[headRange])
            let tail = String(line[tailRange]).trimmingCharacters(in: .whitespaces)
            guard !tail.isEmpty,
                  !tail.contains("<item_"),
                  !tail.contains("<account_"),
                  !tail.hasPrefix("~/"),
                  !tail.hasPrefix("/"),
                  looksLikePathOrFileName(tail) else { return line }
            return head + redactStructuredPath(tail)
        }.joined(separator: "\n")
    }

    nonisolated private func redactIssuesBlock(_ rawBlock: String) -> String {
        rawBlock.components(separatedBy: "\n").map { line in
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            if let match = Self.issueLineRegex.firstMatch(in: line, range: range),
               let pathRange = Range(match.range(at: 1), in: line),
               let restRange = Range(match.range(at: 2), in: line) {
                let rawPath = String(line[pathRange])
                let rest = redactFreeText(String(line[restRange]))
                return redactStructuredPath(rawPath) + rest
            }
            return redactFreeText(line)
        }.joined(separator: "\n")
    }

    nonisolated private func redactFileURLs(in text: String) -> String {
        replaceMatches(Self.fileURLRegex, in: text) { matchedURL in
            let rawPathPart = String(matchedURL.dropFirst("file://".count))
            let decoded = rawPathPart.removingPercentEncoding ?? rawPathPart
            if self.mode == .fullPaths {
                let redacted = self.applyBasePathRedaction(to: decoded)
                return "file://" + redacted
            }
            let redacted = self.redactStructuredPath(decoded)
            return "file://" + redacted
        }
    }

    nonisolated private func redactInlinePaths(in text: String) -> String {
        let originalHomePrefix = homeDirectory.isEmpty ? nil : (homeDirectory.hasSuffix("/") ? homeDirectory : homeDirectory + "/")

        // 在替换前先识别带 homeDirectory 或标准根的路径，从而保留原始完整路径用于本机对照表
        return replaceMatches(Self.absolutePathInTextRegex, in: text) { rawMatch in
            let (pathSlice, trailingSuffix) = self.splitTrailingCommandOrSentence(rawMatch)
            let redacted = self.redactStructuredPath(pathSlice)
            // 截断出的尾部命令参数或附加说明可能仍含后续绝对路径（如 `-mountpoint /Users/...`），继续脱敏。
            let redactedSuffix = (!trailingSuffix.isEmpty && trailingSuffix.count < rawMatch.count)
                ? self.redactInlinePaths(in: trailingSuffix)
                : trailingSuffix
            return redacted + redactedSuffix
        }
        .applying { current in
            guard let originalHomePrefix else { return current }
            // 若 homeDirectory 不在 /Users 下（极少见自定义目录），兜底替换
            return current.replacingOccurrences(of: originalHomePrefix, with: "~/")
        }
    }

    nonisolated private func splitTrailingCommandOrSentence(_ rawMatch: String) -> (path: String, suffix: String) {
        var candidate = rawMatch
        var suffix = ""

        // 1. 截断命令行后续参数（如 ` -mountOptions noowners ...`）
        let nsRange = NSRange(candidate.startIndex..<candidate.endIndex, in: candidate)
        if let flagMatch = Self.commandFlagSplitRegex.firstMatch(in: candidate, range: nsRange),
           let flagRange = Range(flagMatch.range, in: candidate) {
            suffix = String(candidate[flagRange.lowerBound...]) + suffix
            candidate = String(candidate[..<flagRange.lowerBound])
        }

        // 2. 截断 ` [permissionDenied=...]` 或 ` (errno=...)` 等行尾附加说明
        if let bracketRange = candidate.range(of: " [") {
            suffix = String(candidate[bracketRange.lowerBound...]) + suffix
            candidate = String(candidate[..<bracketRange.lowerBound])
        }
        if let parenRange = candidate.range(of: " (") {
            let tail = candidate[parenRange.lowerBound...]
            if tail.contains("=") || tail.contains("PID") || tail.contains("errno") || tail.contains("MB") {
                suffix = String(tail) + suffix
                candidate = String(candidate[..<parenRange.lowerBound])
            }
        }

        // 3. 截断句末中英文标点与行尾空白（保留正常扩展名点，避免吞掉分隔符前空格）
        while let last = candidate.last, "。！？： \t".contains(last) {
            suffix = String(last) + suffix
            candidate.removeLast()
        }

        return (candidate, suffix)
    }

    /// 按路径段结构化脱敏单个路径值（支持绝对路径、`~/` 路径、相对路径和裸文件名）。
    nonisolated func redactStructuredPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return rawPath }
        if mode == .fullPaths {
            return applyBasePathRedaction(to: rawPath)
        }
        // 已是占位符的路径避免重复加工
        if trimmed == "~" || trimmed == "/" || trimmed == "(none)" || trimmed == "nil" {
            return rawPath
        }

        let originalAbsolutePath = expandedOriginalPath(for: trimmed)

        // 先规范化当前用户主目录前缀
        var normalized = trimmed
        var startsWithTilde = false
        var startsWithSlash = false
        if !homeDirectory.isEmpty {
            let homePrefix = homeDirectory.hasSuffix("/") ? homeDirectory : homeDirectory + "/"
            if normalized == homeDirectory {
                return "~"
            } else if normalized.hasPrefix(homePrefix) {
                normalized = "~/" + normalized.dropFirst(homePrefix.count)
            }
        }
        if normalized.hasPrefix("~/") {
            startsWithTilde = true
            normalized = String(normalized.dropFirst(2))
        } else if normalized.hasPrefix("/") {
            startsWithSlash = true
            normalized = String(normalized.dropFirst())
        }

        let hasTrailingSlash = normalized.hasSuffix("/")
        let rawSegments = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !rawSegments.isEmpty else {
            return startsWithTilde ? "~/" : (startsWithSlash ? "/" : rawPath)
        }

        var outputSegments: [String] = []
        var didRedactAnySegment = false

        var inUsersRoot = false
        var inVolumesRoot = false
        var inAppBundle = false
        var appBundleExecutableDepth = -1
        var inLibrary = false
        var librarySubdir: String? = nil
        var inContainer = false
        var containerBundleDepth = -1
        var appSupportDepth = -1

        for (index, segment) in rawSegments.enumerated() {
            let previousSegment = index > 0 ? rawSegments[index - 1] : nil

            // 1. /Users/<username>
            if startsWithSlash && index == 0 && segment == "Users" {
                inUsersRoot = true
                outputSegments.append(segment)
                continue
            }
            if inUsersRoot && index == 1 {
                outputSegments.append("<redacted-user>")
                didRedactAnySegment = true
                continue
            }

            // 2. /Volumes/<volumeName>
            if startsWithSlash && index == 0 && segment == "Volumes" {
                inVolumesRoot = true
                outputSegments.append(segment)
                continue
            }
            if inVolumesRoot && index == 1 {
                outputSegments.append("<redacted-volume>")
                didRedactAnySegment = true
                continue
            }

            // 3. 已经是脱敏占位符则原样保留（含隐藏文件与 AppleDouble 形式 `.<item_...>` / `._<item_...>`）
            if segment == "<redacted-user>" || segment == "<redacted-volume>"
                || segment.hasPrefix("<item_") || segment.hasPrefix("<account_")
                || segment.hasPrefix(".<item_") || segment.hasPrefix("._<item_") {
                outputSegments.append(segment)
                continue
            }

            // 4. `.app` 应用包名按确认原则保留，并标记进入 app bundle 内部
            if segment.lowercased().hasSuffix(".app") && !segment.hasPrefix(".") {
                inAppBundle = true
                appBundleExecutableDepth = index
                outputSegments.append(segment)
                continue
            }

            // 5. `.app` 内部标准骨架（Contents/MacOS/<可执行文件>、Frameworks、Resources 等）
            if inAppBundle {
                if Self.standardAppBundleSegments.contains(segment)
                    || previousSegment == "MacOS"
                    || segment.hasSuffix(".framework")
                    || segment.hasSuffix(".xpc")
                    || segment.hasSuffix(".appex")
                    || segment.hasSuffix(".bundle")
                    || segment.hasSuffix(".lproj")
                    || segment.hasSuffix(".dylib")
                    || segment.hasSuffix(".plist") {
                    outputSegments.append(segment)
                    continue
                }
                // 避免超出 app bundle 之外的路径段被误保留
                if index > appBundleExecutableDepth + 6 {
                    inAppBundle = false
                }
            }

            // 6. 顶层系统目录（如 /Applications, /System, /Library, /private, /var, /tmp）
            if startsWithSlash && index == 0 && Self.rootSystemSegments.contains(segment) {
                if segment == "Library" { inLibrary = true }
                outputSegments.append(segment)
                continue
            }
            if startsWithSlash && index == 1 && rawSegments[0] == "private" && (segment == "var" || segment == "tmp" || segment == "etc") {
                outputSegments.append(segment)
                continue
            }

            // 7. 用户主目录第一层（~/Desktop, ~/Documents, ~/Library, ~/.gradle 等）
            let userHomeDepth: Int? = startsWithTilde ? index : (inUsersRoot && index >= 2 ? index - 2 : nil)
            if let depth = userHomeDepth, depth == 0 {
                if Self.standardUserHomeDirs.contains(segment) {
                    if segment == "Library" { inLibrary = true }
                    outputSegments.append(segment)
                    continue
                }
                if Self.standardToolDotDirs.contains(segment) {
                    outputSegments.append(segment)
                    continue
                }
            }

            // 8. Library 子结构追踪
            if inLibrary {
                if librarySubdir == nil && Self.standardLibraryDirs.contains(segment) {
                    librarySubdir = segment
                    if segment == "Containers" || segment == "Group Containers" {
                        inContainer = true
                        containerBundleDepth = index + 1
                    } else if segment == "Application Support" || segment == "Caches" {
                        appSupportDepth = index + 1
                    }
                    outputSegments.append(segment)
                    continue
                }
                if librarySubdir == "Preferences" && index == (userHomeDepth == nil ? 2 : (startsWithTilde ? 2 : 4))
                    && looksLikeBundleIDFile(segment) {
                    outputSegments.append(segment)
                    continue
                }
                if (librarySubdir == "LaunchAgents" || librarySubdir == "LaunchDaemons")
                    && Self.appPortsFixedNames.contains(segment) {
                    outputSegments.append(segment)
                    continue
                }
            }

            // 9. Application Support / Caches 一级应用名目录保留（账号模式除外）
            if appSupportDepth == index && !isAccountSegment(segment, previousSegment: previousSegment) {
                if segment == "AppPorts" || looksLikeAppFolderName(segment) {
                    outputSegments.append(segment)
                    continue
                }
            }

            // 10. Containers / Group Containers 内的 Bundle ID 与已知固定骨架
            if inContainer {
                if index == containerBundleDepth {
                    // 容器 Bundle ID 按确认原则保留（如 com.tencent.xinWeChat）
                    outputSegments.append(segment)
                    continue
                }
                // 微信/QQ/企微等账号目录优先识别为 <account_xxxx>
                if isAccountSegment(segment, previousSegment: previousSegment) {
                    outputSegments.append(tokenForAccountSegment(segment))
                    didRedactAnySegment = true
                    continue
                }
                if Self.standardContainerDirs.contains(segment) || Self.standardLibraryDirs.contains(segment) {
                    outputSegments.append(segment)
                    continue
                }
                if previousSegment == "Preferences" && looksLikeBundleIDFile(segment) {
                    outputSegments.append(segment)
                    continue
                }
                if previousSegment == "Application Scripts" && looksLikeBundleIdentifier(segment) {
                    outputSegments.append(segment)
                    continue
                }
            }

            // 11. 任何路径中明确命中社交账号 ID（如 wxid_...）
            if isAccountSegment(segment, previousSegment: previousSegment) {
                outputSegments.append(tokenForAccountSegment(segment))
                didRedactAnySegment = true
                continue
            }

            // 12. AppPorts 自身固定目录/文件名与系统元数据文件
            if Self.appPortsFixedNames.contains(segment)
                || Self.systemSpecialFileNames.contains(segment)
                || matchesRegex(Self.diagnosticArchiveNameRegex, segment) {
                outputSegments.append(segment)
                continue
            }

            // 13. 其余一律作为敏感路径段做同包一致短代号匿名化
            outputSegments.append(tokenForItemSegment(segment))
            didRedactAnySegment = true
        }

        let prefix = startsWithTilde ? "~/" : (startsWithSlash ? "/" : "")
        let joined = prefix + outputSegments.joined(separator: "/") + (hasTrailingSlash ? "/" : "")

        if didRedactAnySegment, let originalAbsolutePath {
            recordPathMapping(redactedPath: joined, originalPath: originalAbsolutePath)
        }
        return joined
    }

    nonisolated private func applyBasePathRedaction(to rawText: String) -> String {
        var sanitized = rawText
        if !homeDirectory.isEmpty {
            let prefix = homeDirectory.hasSuffix("/") ? homeDirectory : homeDirectory + "/"
            sanitized = sanitized.replacingOccurrences(of: prefix, with: "~/")
            if sanitized == homeDirectory { sanitized = "~" }
        }
        sanitized = replaceRegex(Self.usersPathRegex, in: sanitized, template: "/Users/<redacted-user>")
        sanitized = replaceRegex(Self.volumesPathRegex, in: sanitized, template: "/Volumes/<redacted-volume>")
        return sanitized
    }

    nonisolated private func redactHostNames(in rawText: String) -> String {
        var text = replaceRegex(Self.dotLocalHostRegex, in: rawText, template: "<redacted-host>")
        for host in hostNames {
            text = text.replacingOccurrences(of: host, with: "<redacted-host>")
        }
        return text
    }

    nonisolated private func redactAPFSVolumeNames(in rawText: String) -> String {
        replaceMatches(Self.apfsVolumeNameRegex, in: rawText) { fullMatch in
            let body = String(fullMatch.dropFirst("AppPorts-".count))
            let parts = body.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { return fullMatch }

            let lastPart = parts.last ?? ""
            let hasHashSuffix = lastPart.count == 6 && lastPart.allSatisfy(\.isHexDigit)
            let contentParts = hasHashSuffix ? Array(parts.dropLast()) : parts
            let suffix = hasHashSuffix ? "-\(lastPart)" : ""

            var anyCustom = false
            var rebuilt: [String] = []
            for part in contentParts {
                if Self.safeVolumeSlugTokens.contains(part) || looksLikeBundleIdentifier(part) {
                    rebuilt.append(part)
                } else {
                    anyCustom = true
                    rebuilt.append(self.tokenForItemSegment(part))
                }
            }
            guard anyCustom else { return fullMatch }
            return "AppPorts-" + rebuilt.joined(separator: "-") + suffix
        }
    }

    nonisolated private func redactTaskTitle(_ title: String) -> String {
        // 形如 `迁移目录 · <目录名>` 或 `挂载迁移「<目录名>」` / `Mount Migration "<目录名>"` / `« <目录名> »`
        if let sepRange = title.range(of: " · ") {
            let head = String(title[..<sepRange.upperBound])
            let tail = String(title[sepRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            return head + redactTaskSubject(tail)
        }
        for (openQuote, closeQuote) in [("「", "」"), ("“", "”"), ("„", "“"), ("«", "»"), ("\"", "\"")] {
            if let open = title.range(of: openQuote),
               let close = title.range(of: closeQuote, range: open.upperBound..<title.endIndex) {
                let rawSubject = String(title[open.upperBound..<close.lowerBound])
                let trimmed = rawSubject.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, let innerRange = rawSubject.range(of: trimmed) else {
                    return String(title[..<open.upperBound]) + redactTaskSubject(rawSubject) + String(title[close.lowerBound...])
                }
                let prefixWS = String(rawSubject[..<innerRange.lowerBound])
                let suffixWS = String(rawSubject[innerRange.upperBound...])
                return String(title[..<open.upperBound])
                    + prefixWS
                    + redactTaskSubject(trimmed)
                    + suffixWS
                    + String(title[close.lowerBound...])
            }
        }
        return redactFreeText(title)
    }

    nonisolated private func redactTaskSubject(_ subject: String) -> String {
        for prefix in Self.taskCategoryPrefixes where subject.hasPrefix(prefix) {
            let remainder = String(subject.dropFirst(prefix.count))
            if isSafeTaskSubject(remainder) { return subject }
            return prefix + tokenForItemSegment(remainder)
        }
        if isSafeTaskSubject(subject) { return subject }
        return tokenForItemSegment(subject)
    }

    nonisolated private func redactItemNameValue(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("/") {
            return redactStructuredPath(trimmed)
        }
        return redactTaskSubject(trimmed)
    }

    nonisolated private func redactLogFileName(_ name: String) -> String {
        if Self.appPortsFixedNames.contains(name) || name.hasPrefix("AppPorts_") {
            return name
        }
        return tokenForItemSegment(name)
    }

    nonisolated private func isSafeTaskSubject(_ subject: String) -> Bool {
        if subject.isEmpty { return true }
        if subject.lowercased().hasSuffix(".app") { return true }
        if Self.standardTaskLabels.contains(subject) { return true }
        if Self.standardToolDotDirs.contains(subject) { return true }
        if looksLikeBundleIdentifier(subject) { return true }
        return false
    }

    nonisolated private func isAccountSegment(_ segment: String, previousSegment: String?) -> Bool {
        if segment.lowercased().hasPrefix("wxid_") && segment.count >= 8 {
            return true
        }
        if previousSegment == "xwechat_files" && !Self.standardContainerDirs.contains(segment) {
            return true
        }
        if let previousSegment, Self.accountContainerParentSegments.contains(previousSegment) {
            if matchesRegex(Self.hex32Regex, segment) || matchesRegex(Self.digitsAccountRegex, segment) {
                return true
            }
        }
        return false
    }

    nonisolated private func looksLikeBundleIdentifier(_ segment: String) -> Bool {
        let lower = segment.lowercased()
        let knownPrefixes = ["com.", "org.", "net.", "io.", "cn.", "app.", "dev.", "me.", "co.", "group."]
        if knownPrefixes.contains(where: { lower.hasPrefix($0) }) && segment.contains(".") && !segment.contains(" ") {
            return true
        }
        // Apple TeamID.bundle.id (e.g. RP2S87B72W.eu.exelban.Stats.widgets)
        let dotParts = segment.split(separator: ".")
        if dotParts.count >= 3, let first = dotParts.first, first.count == 10,
           first.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            return true
        }
        return false
    }

    nonisolated private func looksLikeBundleIDFile(_ segment: String) -> Bool {
        guard segment.hasSuffix(".plist") else { return false }
        let stem = String(segment.dropLast(".plist".count))
        return looksLikeBundleIdentifier(stem)
    }

    nonisolated private func looksLikeAppFolderName(_ segment: String) -> Bool {
        guard !segment.isEmpty, !segment.hasPrefix(".") else { return false }
        if looksLikeBundleIdentifier(segment) { return true }
        // 常规软件目录名（如 Google, Visual Studio Code, Antigravity, Raycast），排除明显纯数字或超长文档名
        if matchesRegex(Self.digitsAccountRegex, segment) || matchesRegex(Self.hex32Regex, segment) {
            return false
        }
        return segment.utf8.count <= 64
    }

    nonisolated private func looksLikePathOrFileName(_ candidate: String) -> Bool {
        if candidate.contains("/") { return true }
        if candidate.hasPrefix("~") { return true }
        if candidate.contains(".") && !candidate.hasSuffix("。") && !candidate.hasSuffix(".") { return true }
        // 含裸文件名（无句末标点且不含空格长句）
        return candidate.utf8.count <= 255 && !candidate.contains("。")
    }

    nonisolated private func expandedOriginalPath(for raw: String) -> String? {
        if raw.hasPrefix("~/") {
            guard !homeDirectory.isEmpty else { return nil }
            let homePrefix = homeDirectory.hasSuffix("/") ? homeDirectory : homeDirectory + "/"
            return homePrefix + raw.dropFirst(2)
        }
        if raw.hasPrefix("/") && !raw.hasPrefix("/Users/<redacted-user>") && !raw.hasPrefix("/Volumes/<redacted-volume>") {
            return raw
        }
        return nil
    }

    nonisolated private func tokenForAccountSegment(_ segment: String) -> String {
        let bareToken = allocateToken(for: segment, kind: "account")
        return bareToken
    }

    nonisolated private func tokenForItemSegment(_ segment: String) -> String {
        let bareToken = allocateToken(for: segment, kind: "item")
        let rendered = formatItemSegment(segment, bareToken: bareToken)
        return rendered
    }

    nonisolated private func allocateToken(for original: String, kind: String) -> String {
        lock.lock()
        defer { lock.unlock() }

        let lookupKey = "\(kind)|\(original)"
        if let existing = segmentToToken[lookupKey] {
            return existing
        }

        let digest = SHA256.hash(data: Data("\(salt)\0\(kind)\0\(original)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()

        var length = 4
        var token = "<\(kind)_\(hex.prefix(length))>"
        while let occupied = tokenToSegment[token], occupied != original, length < 16 {
            length += 2
            token = "<\(kind)_\(hex.prefix(length))>"
        }

        segmentToToken[lookupKey] = token
        if tokenToSegment.count < Self.maxStoredTokenCount {
            tokenToSegment[token] = original
        }
        return token
    }

    nonisolated private func recordPathMapping(redactedPath: String, originalPath: String) {
        lock.lock()
        defer { lock.unlock() }
        guard redactedToOriginalPath.count < Self.maxStoredPathCount || redactedToOriginalPath[redactedPath] != nil else {
            return
        }
        redactedToOriginalPath[redactedPath] = originalPath
    }

    nonisolated private func formatItemSegment(_ segment: String, bareToken: String) -> String {
        var prefix = ""
        var suffix = ""
        var core = segment

        if core.hasPrefix(".") && core.hasSuffix(".icloud") && core.count > 8 {
            prefix = "."
            suffix = ".icloud"
            core = String(core.dropFirst().dropLast(".icloud".count))
        } else if core.hasPrefix("._") && core.count > 2 {
            prefix = "._"
            core = String(core.dropFirst(2))
        } else if core.hasPrefix(".") && core.count > 1 {
            prefix = "."
            core = String(core.dropFirst())
        }

        let ext = safeFileExtension(of: core)
        let anomalyTags = technicalAnomalyTags(for: segment)
        let tagText = anomalyTags.isEmpty ? "" : "[\(anomalyTags.joined(separator: ","))]"
        return "\(prefix)\(bareToken)\(ext)\(suffix)\(tagText)"
    }

    nonisolated private func safeFileExtension(of name: String) -> String {
        guard let dotIndex = name.lastIndex(of: "."), dotIndex > name.startIndex else {
            return ""
        }
        let ext = String(name[name.index(after: dotIndex)...])
        guard matchesRegex(Self.extensionRegex, ext) else { return "" }
        // 避免将 "2026.12" 这类纯数字结尾的文件夹名误当成扩展名（保留常见 7z）
        let hasLetter = ext.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        guard hasLetter || ext.lowercased() == "7z" else { return "" }
        return ".\(ext)"
    }

    nonisolated private func technicalAnomalyTags(for segment: String) -> [String] {
        var tags: [String] = []
        let utf8Length = segment.utf8.count
        if utf8Length > 180 {
            tags.append("len=\(utf8Length)")
        }
        if segment != segment.precomposedStringWithCanonicalMapping {
            tags.append("nfd")
        }
        if segment.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            tags.append("control_chars")
        }
        let specialSet = CharacterSet(charactersIn: ":*?\"<>|\\")
        if segment.unicodeScalars.contains(where: { specialSet.contains($0) }) {
            tags.append("special_chars")
        }
        if let first = segment.first, first.isWhitespace {
            tags.append("edge_space")
        } else if let last = segment.last, last.isWhitespace {
            tags.append("edge_space")
        }
        return tags
    }

    nonisolated private func replaceRegex(_ regex: NSRegularExpression, in text: String, template: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    nonisolated private func replaceMatches(_ regex: NSRegularExpression, in text: String, transform: (String) -> String) -> String {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: nsRange)
        guard !matches.isEmpty else { return text }

        var output = ""
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            output.append(contentsOf: text[cursor..<range.lowerBound])
            output.append(contentsOf: transform(String(text[range])))
            cursor = range.upperBound
        }
        output.append(contentsOf: text[cursor...])
        return output
    }

    nonisolated private func matchesRegex(_ regex: NSRegularExpression, _ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.firstMatch(in: value, range: range) != nil
    }
}

/// 管理仅存放在用户本机的脱敏对照表（0600 权限，绝不进入诊断包）。
struct DiagnosticRedactionMapStore: Sendable {
    let directoryURL: URL
    let maxRetainedMaps: Int

    private static let renderedTokenRegex = try! NSRegularExpression(
        pattern: #"(?:\._|\.)?(<(?:item|account)_[0-9a-f]{4,16}>)(?:\.[A-Za-z0-9]{1,10})?(?:\.icloud)?(?:\[[A-Za-z0-9_=,]+\])?"#
    )
    private static let bareTokenRegex = try! NSRegularExpression(
        pattern: #"<(?:item|account)_[0-9a-f]{4,16}>"#
    )

    nonisolated init(directoryURL: URL, maxRetainedMaps: Int = 10) {
        self.directoryURL = directoryURL
        self.maxRetainedMaps = max(1, maxRetainedMaps)
    }

    nonisolated func save(_ record: DiagnosticRedactionMapRecord) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = Darwin.chmod(directoryURL.path, 0o700)

        let targetURL = directoryURL.appendingPathComponent("\(record.exportID).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(record)
        try data.write(to: targetURL, options: .atomic)
        _ = Darwin.chmod(targetURL.path, 0o600)

        pruneExcessRecords(fileManager: fileManager)
    }

    nonisolated func listRecords() -> [DiagnosticRedactionMapRecord] {
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let jsonURLs = urls.filter { $0.pathExtension == "json" }
        var loaded: [(date: Date, record: DiagnosticRedactionMapRecord)] = []
        let decoder = JSONDecoder()
        for url in jsonURLs {
            guard let data = try? Data(contentsOf: url),
                  let record = try? decoder.decode(DiagnosticRedactionMapRecord.self, from: data) else {
                continue
            }
            let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            loaded.append((modDate, record))
        }
        return loaded
            .sorted { lhs, rhs in
                if lhs.record.exportID != rhs.record.exportID {
                    return lhs.record.exportID > rhs.record.exportID
                }
                return lhs.date > rhs.date
            }
            .map(\.record)
    }

    nonisolated func clearAll() {
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            return
        }
        for url in urls {
            try? fileManager.removeItem(at: url)
        }
    }

    /// 接受单个代号（如 `<item_9c12>`）或整段脱敏路径/日志，返回命中的本机还原结果。
    nonisolated func lookup(query: String, preferredExportID: String? = nil, homeDirectory: String = NSHomeDirectory()) -> DiagnosticTokenLookupResult? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let allRecords = listRecords()
        guard !allRecords.isEmpty else { return nil }

        let candidates: [DiagnosticRedactionMapRecord]
        if let preferredExportID, let specific = allRecords.first(where: { $0.exportID == preferredExportID }) {
            candidates = [specific]
        } else {
            candidates = allRecords
        }

        let extractedTokens = extractBareTokens(in: trimmed)
        let normalizedQueryPath = trimmed

        for record in candidates {
            // 1. 尝试直接匹配整条脱敏路径
            if let exactPath = record.paths.first(where: { $0.redactedPath == normalizedQueryPath }) {
                let matched = extractedTokens.compactMap { token -> DiagnosticTokenLookupResult.MatchedToken? in
                    record.tokens[token].map { .init(token: token, originalValue: $0) }
                }
                return DiagnosticTokenLookupResult(
                    exportID: record.exportID,
                    createdAt: record.createdAt,
                    restoredText: exactPath.originalPath,
                    matchedTokens: matched,
                    resolvedPaths: [exactPath.originalPath]
                )
            }

            // 2. 尝试匹配文本中的所有代号
            let matched = extractedTokens.compactMap { token -> DiagnosticTokenLookupResult.MatchedToken? in
                record.tokens[token].map { .init(token: token, originalValue: $0) }
            }
            guard !matched.isEmpty else { continue }

            let restoredText = restoreRenderedTokens(in: trimmed, using: record.tokens)
            var resolvedPaths: [String] = []
            var seenPaths = Set<String>()

            // 优先匹配包含全部提及代号的完整记录路径（即使有 /Volumes/<redacted-volume> 也能精准还原卷名）
            let tokenSet = Set(matched.map(\.token))
            let matchingEntries = record.paths.filter { entry in
                tokenSet.allSatisfy { entry.redactedPath.contains($0) }
            }
            // 若用户只查询单个代号（非整行路径），且该代号位于记录路径的中间目录段，
            // 优先把截断至该目录段本身的精确路径排在最前，避免因子项已删而无法打开仍存在的目录。
            if matched.count == 1, !trimmed.contains("/") {
                let targetToken = matched[0].token
                let targetOriginal = matched[0].originalValue
                for entry in matchingEntries {
                    if let exactPrefix = Self.prefixEndingAtToken(
                        token: targetToken,
                        originalSegment: targetOriginal,
                        in: entry
                    ), seenPaths.insert(exactPrefix).inserted {
                        resolvedPaths.append(exactPrefix)
                    }
                }
            }
            for entry in matchingEntries where seenPaths.insert(entry.originalPath).inserted {
                resolvedPaths.append(entry.originalPath)
            }

            // 其次如果还原后的文本本身就是一个完整路径（或 ~/ 路径），展开主目录作为候选
            let candidateDirectPath = expandHomePathIfNeeded(restoredText, homeDirectory: homeDirectory)
            if candidateDirectPath.hasPrefix("/"),
               !candidateDirectPath.contains("<redacted-"),
               !candidateDirectPath.contains("<item_"),
               !candidateDirectPath.contains("<account_"),
               !candidateDirectPath.contains("\n"),
               seenPaths.insert(candidateDirectPath).inserted {
                resolvedPaths.insert(candidateDirectPath, at: 0)
            }

            return DiagnosticTokenLookupResult(
                exportID: record.exportID,
                createdAt: record.createdAt,
                restoredText: restoredText,
                matchedTokens: matched,
                resolvedPaths: resolvedPaths
            )
        }
        return nil
    }

    nonisolated private func extractBareTokens(in text: String) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var seen = Set<String>()
        var result: [String] = []
        for match in Self.bareTokenRegex.matches(in: text, range: range) {
            guard let r = Range(match.range, in: text) else { continue }
            let token = String(text[r])
            if seen.insert(token).inserted {
                result.append(token)
            }
        }
        return result
    }

    nonisolated private func restoreRenderedTokens(in text: String, using tokens: [String: String]) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = Self.renderedTokenRegex.matches(in: text, range: range)
        guard !matches.isEmpty else { return text }

        var output = ""
        var cursor = text.startIndex
        for match in matches {
            guard let fullRange = Range(match.range, in: text),
                  let bareRange = Range(match.range(at: 1), in: text) else { continue }
            let bareToken = String(text[bareRange])
            output.append(contentsOf: text[cursor..<fullRange.lowerBound])
            if let original = tokens[bareToken] {
                output.append(contentsOf: original)
            } else {
                output.append(contentsOf: text[fullRange])
            }
            cursor = fullRange.upperBound
        }
        output.append(contentsOf: text[cursor...])
        return output
    }

    nonisolated private func expandHomePathIfNeeded(_ path: String, homeDirectory: String) -> String {
        guard path.hasPrefix("~/"), !homeDirectory.isEmpty else { return path }
        let homePrefix = homeDirectory.hasSuffix("/") ? homeDirectory : homeDirectory + "/"
        return homePrefix + path.dropFirst(2)
    }

    nonisolated private static func prefixEndingAtToken(
        token: String,
        originalSegment: String,
        in entry: DiagnosticRedactionMapRecord.PathEntry
    ) -> String? {
        guard entry.originalPath.hasPrefix("/") else { return nil }
        let originalSegments = entry.originalPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let redactedRaw = entry.redactedPath.hasPrefix("~/")
            ? String(entry.redactedPath.dropFirst(2))
            : entry.redactedPath
        let redactedSegments = redactedRaw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !originalSegments.isEmpty, !redactedSegments.isEmpty else { return nil }

        // 先按末尾对齐查找 token 所在段（兼容 ~/ 展开为 /Users/<name> 的前缀偏移）
        let offset = originalSegments.count - redactedSegments.count
        if offset >= 0 {
            for idx in redactedSegments.indices where redactedSegments[idx].contains(token) {
                let origIndex = idx + offset
                if origIndex < originalSegments.count,
                   originalSegments[origIndex] == originalSegment,
                   origIndex < originalSegments.count - 1 {
                    return "/" + originalSegments[...origIndex].joined(separator: "/")
                }
            }
        }
        // 兜底按原始段名匹配（仅当不是末段时返回截断前缀）
        if let matchIndex = originalSegments.firstIndex(of: originalSegment),
           matchIndex < originalSegments.count - 1 {
            return "/" + originalSegments[...matchIndex].joined(separator: "/")
        }
        return nil
    }

    nonisolated private func pruneExcessRecords(fileManager: FileManager) {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let jsonURLs = urls.filter { $0.pathExtension == "json" }
        guard jsonURLs.count > maxRetainedMaps else { return }

        let sorted = jsonURLs.sorted { lhs, rhs in
            let lName = lhs.deletingPathExtension().lastPathComponent
            let rName = rhs.deletingPathExtension().lastPathComponent
            if lName != rName { return lName > rName }
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate > rDate
        }
        for obsolete in sorted.dropFirst(maxRetainedMaps) {
            try? fileManager.removeItem(at: obsolete)
        }
    }
}

private extension String {
    nonisolated func applying(_ transform: (String) -> String) -> String {
        transform(self)
    }
}
