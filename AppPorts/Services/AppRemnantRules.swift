import Foundation

/// Pure policy tables and safety boundaries for external-app remnant discovery.
/// All rules are independently written for AppPorts using macOS standard locations
/// and explicit product mappings.
enum AppRemnantRules {
    struct ProductRule: Sendable {
        let matchesBundleID: @Sendable (String) -> Bool
        let homeRelativeDirs: [String]
        let libraryRelativeDirs: [String]
        let prefixGlobs: [(parentLibraryRelative: String, prefix: String, versioned: Bool)]
    }

    static let webKitDarwinHelpers: [String] = [
        "com.apple.WebKit.Networking",
        "com.apple.WebKit.WebContent",
        "com.apple.WebKit.GPU",
        "com.apple.WebKit.Databases",
        "com.apple.WebKit.Storage"
    ]

    static let independentCLINames: Set<String> = [
        "claude", "opencode", "codex", "gemini", "kiro"
    ]

    static let protectedTopLevelSystemLibraryNames: Set<String> = [
        "apple", "application support", "audio", "automator", "caches",
        "colorpickers", "colorsync", "components", "compositions", "containers",
        "contextual menu items", "coremediaio", "desktop pictures", "developer",
        "dictionaries", "directoryservices", "documentation", "extensions",
        "filesystems", "fonts", "frameworks", "graphics", "image capture",
        "input methods", "internet plug-ins", "java", "keyboard layouts",
        "keychains", "launchagents", "launchdaemons", "logs", "mail",
        "managed preferences", "messages", "modem scripts", "opendirectory",
        "pdf services", "perl", "php", "preferencepanes", "preferences",
        "printers", "privilegedhelpertools", "python", "quicklook", "quicktime",
        "receipts", "ruby", "sandbox", "screen savers", "scriptingadditions",
        "scripts", "security", "services", "sounds", "speech", "spotlight",
        "stagedextensions", "startupitems", "systemextensions", "systemmigration",
        "systemprofiler", "tex", "updates", "user pictures", "video",
        "webserver", "widgets"
    ]

    static let familyChannelSuffixes: [String] = [
        "Nightly", "Beta", "Alpha", "Dev", "Canary", "Preview", "Insider",
        "Edge", "Stable", "Release", "RC", "LTS",
        "Developer Edition", "Technology Preview"
    ]

    static let systemCriticalBundlePrefixes: [String] = [
        "com.apple.settings", "com.apple.controlcenter", "com.apple.systempreferences",
        "com.apple.coreservices", "com.apple.backgroundtaskmanagement", "com.apple.loginitems",
        "com.apple.sharedfilelist", "com.apple.sfl", "com.apple.metadata",
        "com.apple.mobilesoftwareupdate", "com.apple.softwareupdate", "com.apple.installer",
        "com.apple.frameworks", "com.apple.security", "com.apple.keychain",
        "com.apple.trustd", "com.apple.cloudd", "com.apple.icloud",
        "com.apple.wifi", "com.apple.airport", "com.apple.bluetooth",
        "com.apple.inputmethod.", "com.apple.inputsource", "com.apple.textinput",
        "com.apple.characterpicker", "com.apple.pressandhold"
    ]

    static let systemCriticalExactBundles: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.safari", "com.apple.mail",
        "com.apple.systemsettings", "com.apple.spotlight", "com.apple.notificationcenterui",
        "com.apple.loginwindow", "com.apple.preview", "com.apple.textedit",
        "com.apple.notes", "com.apple.reminders", "com.apple.ical",
        "com.apple.addressbook", "com.apple.photos", "com.apple.appstore",
        "com.apple.calculator", "com.apple.dictionary", "com.apple.screensharing",
        "com.apple.activitymonitor", "com.apple.console", "com.apple.diskutility",
        "com.apple.keychainaccess", "com.apple.terminal", "com.apple.scripteditor2",
        "com.apple.securityagent", "com.apple.systemuiserver", "com.apple.passwords",
        "com.apple.shortcuts", "com.apple.siri.launcher"
    ]

    static let appleUninstallablePrefixes: [String] = [
        "com.apple.dt.", "com.apple.finalcut", "com.apple.motion", "com.apple.compressor",
        "com.apple.logic", "com.apple.garageband", "com.apple.imovie",
        "com.apple.iwork.", "com.apple.mainstage", "com.apple.server.", "com.apple.playgrounds"
    ]

    static let officialUninstallerRules: [(vendor: String, bundlePrefixes: [String], nameFragments: [String])] = [
        ("ESET", ["com.eset."], ["eset management agent", "eset endpoint security", "eset endpoint antivirus"]),
        ("Jamf", ["com.jamf.", "com.jamfsoftware."], ["jamf connect", "jamf protect", "jamf self service"]),
        ("CrowdStrike", ["com.crowdstrike."], ["crowdstrike", "falcon"]),
        ("SentinelOne", ["com.sentinelone.", "com.sentinel-labs."], ["sentinelone", "sentinel agent"]),
        ("GlobalProtect", ["com.paloaltonetworks."], ["globalprotect"]),
        ("Cisco", ["com.cisco.anyconnect", "com.cisco.secureclient"], ["cisco secure client", "cisco anyconnect"]),
        ("Alibaba Cloud Security", ["com.alibaba.security."], []),
        ("Adobe Genuine Service", ["com.adobe.gcclient", "gocart."], ["adobe genuine service"]),
        ("Avast", ["com.avast.aafm", "com.avast.avast", "com.avast.hub"], []),
        ("AVG", ["com.avg.hub"], ["avgantivirus", "avg antivirus"]),
        ("Malwarebytes", ["com.malwarebytes.mbam"], []),
        ("TeamViewer", ["com.teamviewer."], []),
        ("Bitdefender", ["com.bitdefender.antivirusformac", "com.bitdefender.vpn"], []),
        ("Intego", ["com.intego.virusbarrier.", "com.intego.virusbarrier-", "com.intego.app.netbarrier"], []),
        ("Kaspersky", ["com.kaspersky.kav"], []),
        ("Norton", ["com.symantec.nfm"], []),
        ("Trend Micro", ["com.trendmicro.tmsm", "com.trendmicro.icore"], [])
    ]

    static let endpointSecurityPrefixes: [String] = [
        "com.crowdstrike.", "com.sentinelone.", "com.sentinel-labs.",
        "com.eset.", "com.jamf.", "com.jamfsoftware.",
        "com.paloaltonetworks.", "com.cisco.anyconnect", "com.cisco.secureclient",
        "com.alibaba.security."
    ]

    static let licenceDarwinCachePrefixes: [String] = [
        "com.native-instruments",
        "com.avid.mediacomposer",
        "com.paceap.eden.iloklicensemanager"
    ]

    static let userPluginRelativeRoots: [String] = [
        "Services", "QuickLook", "Internet Plug-Ins",
        "Audio/Plug-Ins/Components", "Audio/Plug-Ins/VST",
        "Audio/Plug-Ins/VST3", "Audio/Plug-Ins/Digidesign",
        "PreferencePanes", "Input Methods", "Screen Savers",
        "Frameworks", "Contextual Menu Items", "Spotlight",
        "ColorPickers", "Workflows", "Address Book Plug-Ins",
        "Accessibility", "Mail/Bundles"
    ]

    static let pluginExtensionMap: [(dir: String, ext: String)] = [
        ("Services", ".workflow"),
        ("QuickLook", ".qlgenerator"),
        ("Internet Plug-Ins", ".plugin"),
        ("Audio/Plug-Ins/Components", ".component"),
        ("Audio/Plug-Ins/VST", ".vst"),
        ("Audio/Plug-Ins/VST3", ".vst3"),
        ("Audio/Plug-Ins/Digidesign", ".dpm"),
        ("PreferencePanes", ".prefPane"),
        ("Input Methods", ".app"),
        ("Screen Savers", ".saver"),
        ("Frameworks", ".framework"),
        ("Contextual Menu Items", ".plugin"),
        ("Spotlight", ".mdimporter"),
        ("ColorPickers", ".colorPicker"),
        ("Workflows", ".workflow"),
        ("Address Book Plug-Ins", ".bundle"),
        ("Accessibility", ".bundle"),
        ("Mail/Bundles", ".mailbundle")
    ]

    static let disposableCacheHoldbackLeaves: Set<String> = [
        "com.spotify.client",
        "com.raycast.macos",
        "mullvadbrowser",
        "buzz"
    ]

    static let browserHoldbackBundleIDs: Set<String> = [
        "net.imput.helium",
        "company.thebrowser.browser",
        "com.duckduckgo.macos.browser",
        "com.ardia.browser",
        "com.sigmaos.sigmaos.macos",
        "com.apple.safaritechnologypreview",
        "com.kagi.kagimacos"
    ]

    static let appSupportHoldbackPrefixes: [String] = [
        "google/chrome", "bravesoftware", "microsoft edge",
        "com.operasoftware.opera"
    ]

    static let appSupportHoldbackExactRoots: Set<String> = [
        "chromium", "vivaldi", "arc", "dia", "firefox", "zen", "orion",
        "crossover", "virtualbuddy", "openemu", "godot", "dolphin", "pcsx2",
        "retroarch", "prismlauncher", "minecraft", "citra", "cemu", "ryujinx",
        "ppsspp", "rpcs3", "multimc", "atlauncher"
    ]

    static let raycastFolderNames: Set<String> = [
        "raycast", "raycast accessibility", "com.raycast.macos", "com.raycast.shared"
    ]

    static func isSystemCriticalBundle(_ bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        if appleUninstallablePrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        if systemCriticalExactBundles.contains(lower) {
            return true
        }
        return systemCriticalBundlePrefixes.contains(where: { lower.hasPrefix($0) })
    }

    static func officialUninstallerVendor(bundleID: String, appName: String) -> String? {
        let lowerID = bundleID.lowercased()
        let lowerName = appName.lowercased()
        for rule in officialUninstallerRules {
            if rule.bundlePrefixes.contains(where: { lowerID.hasPrefix($0) }) {
                return rule.vendor
            }
            if rule.nameFragments.contains(where: { lowerName.contains($0) }) {
                return rule.vendor
            }
        }
        return nil
    }

    static func larkDataFolder(for bundleID: String) -> String? {
        switch bundleID {
        case "com.electron.lark":
            return "LarkShell"
        case "com.larksuite.larkApp":
            return "LarkInternational"
        default:
            let prefix = "com.dancesuite.dance.ka."
            let suffix = ".mac"
            guard bundleID.hasPrefix(prefix), bundleID.hasSuffix(suffix) else { return nil }
            let start = bundleID.index(bundleID.startIndex, offsetBy: prefix.count)
            let end = bundleID.index(bundleID.endIndex, offsetBy: -suffix.count)
            guard start < end else { return nil }
            let company = String(bundleID[start..<end])
            guard company.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*$"#, options: .regularExpression) != nil else {
                return nil
            }
            return "LarkShell-ka-\(company)"
        }
    }

    static func familyBaseName(for appName: String) -> String {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in familyChannelSuffixes {
            let tail = " \(suffix)"
            if trimmed.lowercased().hasSuffix(tail.lowercased()), trimmed.count > tail.count {
                return String(trimmed.dropLast(tail.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        if let range = trimmed.range(of: #"\s+[0-9]+$"#, options: .regularExpression) {
            let base = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if base.count >= 2 { return base }
        }
        return trimmed
    }

    static func isFamilySibling(candidateAppName: String, familyBase: String) -> Bool {
        let candidate = candidateAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseLower = familyBase.lowercased()
        let candLower = candidate.lowercased()
        guard !baseLower.isEmpty else { return false }
        if candLower == baseLower { return true }
        guard candLower.hasPrefix(baseLower + " ") else { return false }
        let suffix = String(candidate.dropFirst(familyBase.count + 1)).trimmingCharacters(in: .whitespaces)
        if familyChannelSuffixes.contains(where: { $0.caseInsensitiveCompare(suffix) == .orderedSame }) {
            return true
        }
        return suffix.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil
    }

    static func isIndependentCLIDotPath(_ url: URL, homeDir: URL) -> Bool {
        let home = homeDir.standardizedFileURL.path.lowercased()
        let path = normalizedLowerPath(url)
        guard let slash = path.lastIndex(of: "/") else { return false }
        let parent = String(path[..<slash])
        let rawLeaf = String(path[path.index(after: slash)...])
        if parent == home {
            guard rawLeaf.hasPrefix(".") else { return false }
            let name = String(rawLeaf.dropFirst())
            return independentCLINames.contains(name)
        }
        var leaf = rawLeaf
        if leaf.hasPrefix(".") { leaf.removeFirst() }
        guard independentCLINames.contains(leaf) else { return false }
        return [
            "\(home)/.config",
            "\(home)/.local/share",
            "\(home)/.local/state",
            "\(home)/.cache"
        ].contains(parent)
    }

    static func isHardProtectedPath(_ url: URL, homeDir: URL) -> Bool {
        let path = normalizedLowerPath(url)
        let home = normalizedLowerPath(homeDir)

        if path == "/" || path == home { return true }

        // Credentials
        if path.contains("/.ssh/") || path.hasSuffix("/.ssh")
            || path.contains("/.gnupg/") || path.hasSuffix("/.gnupg")
            || path.contains("/.aws/") || path.hasSuffix("/.aws") {
            return true
        }

        // Shared home / XDG / game roots
        let protectedExact: Set<String> = [
            "\(home)/library",
            "\(home)/library/application support",
            "\(home)/library/caches",
            "\(home)/library/logs",
            "\(home)/library/preferences",
            "\(home)/library/preferences/byhost",
            "\(home)/library/containers",
            "\(home)/library/group containers",
            "\(home)/library/webkit",
            "\(home)/library/httpstorages",
            "\(home)/library/cookies",
            "\(home)/library/application scripts",
            "\(home)/library/autosave information",
            "\(home)/library/syncedpreferences",
            "\(home)/library/launchagents",
            "\(home)/.config",
            "\(home)/.cache",
            "\(home)/.local",
            "\(home)/.local/bin",
            "\(home)/.local/lib",
            "\(home)/.local/share",
            "\(home)/.local/state",
            "\(home)/library/unity",
            "\(home)/library/application support/epic"
        ]
        if protectedExact.contains(path) { return true }

        let steamRoot = "\(home)/library/application support/steam"
        if path == steamRoot || path.hasPrefix(steamRoot + "/") { return true }

        // E5RT compiled model caches
        if path.hasSuffix("/com.apple.e5rt.e5bundlecache") { return true }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.appendingPathComponent("com.apple.e5rt.e5bundlecache").path, isDirectory: &isDir),
           isDir.boolValue {
            return true
        }

        // EDR / MDM & audio-licence caches under Darwin per-user folders
        if path.hasPrefix("/private/var/folders/") || path.hasPrefix("/var/folders/") {
            if endpointSecurityPrefixes.contains(where: { path.contains($0) }) { return true }
            if path.contains("/c/"), licenceDarwinCachePrefixes.contains(where: { path.contains("/c/\($0)") }) {
                return true
            }
        }

        return false
    }

    static func isHoldbackPersonalPath(_ url: URL, homeDir: URL) -> Bool {
        if isIndependentCLIDotPath(url, homeDir: homeDir) { return true }

        let path = normalizedLowerPath(url)
        let home = normalizedLowerPath(homeDir)

        if path.hasPrefix("\(home)/library/group containers/") { return true }

        let exactHoldbackSubtrees = [
            "\(home)/library/containers/com.isaacmarovitz.whisky",
            "\(home)/library/containers/com.utmapp.utm",
            "\(home)/.cache/lm-studio"
        ]
        if exactHoldbackSubtrees.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            return true
        }

        for browser in browserHoldbackBundleIDs {
            let roots = [
                "\(home)/library/application support/\(browser)",
                "\(home)/library/containers/\(browser)",
                "\(home)/library/webkit/\(browser)",
                "\(home)/library/httpstorages/\(browser)",
                "\(home)/library/cookies/\(browser).binarycookies"
            ]
            if roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") })
                || path.hasPrefix("\(home)/library/application support/\(browser).") {
                return true
            }
        }

        let appSupportPrefix = "\(home)/library/application support/"
        if path.hasPrefix(appSupportPrefix) {
            let rel = String(path.dropFirst(appSupportPrefix.count))
            if appSupportHoldbackPrefixes.contains(where: { rel.hasPrefix($0) }) { return true }
            let firstSegment = rel.split(separator: "/").first.map(String.init) ?? rel
            if appSupportHoldbackExactRoots.contains(firstSegment) { return true }
        }

        let cachesPrefix = "\(home)/library/caches/"
        if path.hasPrefix(cachesPrefix) {
            let rel = String(path.dropFirst(cachesPrefix.count))
            let firstSegment = rel.split(separator: "/").first.map(String.init) ?? rel
            if disposableCacheHoldbackLeaves.contains(firstSegment) { return true }
        }

        return false
    }

    static func isDisposableCacheOrLog(_ url: URL, homeDir: URL) -> Bool {
        let path = normalizedLowerPath(url)
        let home = normalizedLowerPath(homeDir)
        if isHoldbackPersonalPath(url, homeDir: homeDir) { return false }
        let prefixes = [
            "\(home)/library/caches/",
            "\(home)/library/logs/",
            "\(home)/library/saved application state/",
            "\(home)/library/application support/crashreporter/"
        ]
        if prefixes.contains(where: { path.hasPrefix($0) }) {
            return true
        }
        if (path.hasPrefix("/var/folders/") || path.hasPrefix("/private/var/folders/"))
            && (path.contains("/c/") || path.contains("/t/")) {
            return true
        }
        return false
    }

    static func isOwnIdentifierData(
        _ url: URL,
        bundleID: String,
        embeddedBundleIDs: [String],
        homeDir: URL
    ) -> Bool {
        guard DataDirScanner.isValidReverseDNSBundleID(bundleID) else { return false }
        let lowerOwn = bundleID.lowercased()
        let parent = normalizedLowerPath(url.deletingLastPathComponent())
        let leaf = url.lastPathComponent
        let leafLower = leaf.lowercased()
        let home = normalizedLowerPath(homeDir)

        var candidateKey: String?
        if parent == "\(home)/library/preferences" {
            if leafLower.hasSuffix(".plist") {
                candidateKey = String(leafLower.dropLast(".plist".count))
            }
        } else if parent == "\(home)/library/preferences/byhost" {
            if let owner = byHostPlistOwner(fileName: leaf) {
                candidateKey = owner.lowercased()
            }
        } else if parent == "\(home)/library/saved application state" {
            if leafLower.hasSuffix(".savedstate") {
                candidateKey = String(leafLower.dropLast(".savedstate".count))
            }
        } else if parent == "\(home)/library/httpstorages" || parent == "\(home)/library/cookies" {
            if leafLower.hasSuffix(".binarycookies") {
                candidateKey = String(leafLower.dropLast(".binarycookies".count))
            } else {
                candidateKey = leafLower
            }
        } else if parent == "\(home)/library/syncedpreferences" {
            if leafLower.hasSuffix(".plist") {
                candidateKey = String(leafLower.dropLast(".plist".count))
            }
        } else if parent == "\(home)/library/application support/com.apple.sharedfilelist/com.apple.lssharedfilelist.applicationrecentdocuments" {
            for ext in [".sfl2", ".sfl3", ".sfl4"] where leafLower.hasSuffix(ext) {
                candidateKey = String(leafLower.dropLast(ext.count))
                break
            }
        } else if [
            "\(home)/library/application support",
            "\(home)/library/webkit",
            "\(home)/library/containers",
            "\(home)/library/application scripts",
            "\(home)/library/autosave information"
        ].contains(parent) {
            candidateKey = leafLower
            if parent == "\(home)/library/application support" {
                if let larkFolder = larkDataFolder(for: bundleID), leafLower == larkFolder.lowercased() {
                    return true
                }
                if lowerOwn == "com.electron.lark", leafLower == "com.electron.lark.font_workaround" {
                    return true
                }
            }
        } else if parent == "\(home)/library/launchagents" {
            if leafLower == "\(lowerOwn).plist" { return true }
        } else if isDarwinCacheOrTempParent(parent) {
            for helper in webKitDarwinHelpers where leafLower == "\(helper.lowercased())+\(lowerOwn)" {
                return true
            }
            candidateKey = leafLower
        }

        guard let key = candidateKey else { return false }
        if key == lowerOwn { return true }
        for embedded in embeddedBundleIDs {
            let embeddedLower = embedded.lowercased()
            if embeddedLower.hasPrefix(lowerOwn + "."), key == embeddedLower {
                return true
            }
        }
        return false
    }

    static func byHostPlistOwner(fileName: String) -> String? {
        guard fileName.hasSuffix(".plist") else { return nil }
        let stem = String(fileName.dropLast(".plist".count))
        guard let dot = stem.lastIndex(of: ".") else { return nil }
        let hostSuffix = String(stem[stem.index(after: dot)...])
        guard hostSuffix.range(of: #"^[0-9A-Fa-f-]+$"#, options: .regularExpression) != nil else {
            return nil
        }
        let owner = String(stem[..<dot])
        return owner.isEmpty ? nil : owner
    }

    static func hasBundleIDDotBoundary(fileName: String, bundleID: String) -> Bool {
        let lowerFile = fileName.lowercased()
        let lowerID = bundleID.lowercased()
        if lowerFile == lowerID { return true }
        guard lowerFile.contains(lowerID) else { return false }
        // Accept `<bundleID>.*`, `*.<bundleID>`, or `<team>.<bundleID>.*`
        if lowerFile.hasPrefix(lowerID + ".") {
            let tail = String(lowerFile.dropFirst(lowerID.count + 1))
            return !DataDirScanner.startsWithDistinctChannelSegment(tail)
        }
        if lowerFile.hasSuffix("." + lowerID) { return true }
        if let range = lowerFile.range(of: ".\(lowerID).") {
            let tail = String(lowerFile[range.upperBound...])
            return !DataDirScanner.startsWithDistinctChannelSegment(tail)
        }
        return false
    }

    static func matchesVersionedProduct(leaf: String, product: String) -> Bool {
        guard !product.isEmpty else { return false }
        if leaf == product { return true }
        guard leaf.hasPrefix(product) else { return false }
        let version = String(leaf.dropFirst(product.count))
        return version.range(of: #"^[0-9]{4}(\.[0-9]+)+$"#, options: .regularExpression) != nil
    }

    static func isReceiptAllowlisted(path: String, bundleID: String) -> Bool {
        guard DataDirScanner.isValidReverseDNSBundleID(bundleID) else { return false }
        let base = URL(fileURLWithPath: path).lastPathComponent
        if path.hasPrefix("/Library/LaunchAgents/") || path.hasPrefix("/Library/LaunchDaemons/") {
            return base == "\(bundleID).plist" || base.hasPrefix("\(bundleID).") && base.hasSuffix(".plist")
        }
        if path.hasPrefix("/Library/PrivilegedHelperTools/") {
            return base == bundleID || base.hasPrefix("\(bundleID).")
        }
        if path.hasPrefix("/private/var/db/receipts/") {
            return base == "\(bundleID).bom" || base == "\(bundleID).plist" || base.hasPrefix("\(bundleID).")
        }
        return false
    }

    static func isDarwinCacheOrTempParent(_ lowerParentPath: String) -> Bool {
        lowerParentPath.range(
            of: #"^(/private)?/var/folders/[^/]+/[^/]+/[ct]$"#,
            options: .regularExpression
        ) != nil
    }

    static func normalizedLowerPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path.lowercased()
    }
}
