import Foundation

extension DataDirScanner {
    static let genericMatchTerms: Set<String> = [
        "app", "com", "org", "net", "io", "dev", "cn", "us", "uk", "de", "fr", "jp", "kr",
        "mac", "macos", "osx", "desktop", "client", "helper", "dmg", "pkg", "free", "pro", "lite", "beta", "ide"
    ]

    /// 纯平台/打包后缀（不含区分发行渠道、版本或地区的词如 beta/pro/lite/cn，避免跨渠道剥离基准）。
    static let stripBundleSuffixTerms: Set<String> = [
        "mac", "macos", "osx", "darwin", "desktop", "client", "app", "helper", "dmg", "pkg"
    ]

    /// 区分独立发行渠道、版本或地区的 Bundle ID 后继段：主渠道应用（如 `com.google.Chrome`）
    /// 不得通过前缀把另一渠道目录（如 `com.google.Chrome.beta`）归入自己。
    static let distinctBundleChannelTerms: Set<String> = [
        "beta", "canary", "dev", "nightly", "insiders", "alpha", "preview", "rc",
        "pro", "lite", "free", "enterprise", "education", "cn", "intl", "global"
    ]

    static let genericVendorTerms: Set<String> = [
        "google", "microsoft", "apple", "tencent", "alibaba", "bytedance", "jetbrains",
        "adobe", "autodesk", "electron", "github", "gitlab", "todesktop", "chromium",
        "apache", "mozilla"
    ]

    static let hostedPlatformVendors: Set<String> = [
        "github", "gitlab", "bitbucket", "electron", "todesktop", "tauri", "flutter",
        "capacitor", "cordova", "app", "mac", "apps", "desktop", "software", "studio",
        "labs", "dev", "tech", "inc", "llc", "gmbh", "co"
    ]

    static let knownMultiAppVendors: Set<String> = [
        "google", "microsoft", "adobe", "jetbrains", "autodesk", "tencent", "bytedance", "apple"
    ]

    static let reverseDNSTopLevelDomains: Set<String> = [
        "com", "org", "net", "io", "app", "dev", "cn", "me", "co", "ai", "tv", "cc",
        "uk", "de", "fr", "jp", "kr", "ru", "ch", "nl", "ca", "au", "tw", "hk", "sg",
        "edu", "gov", "xyz", "gg", "sh", "so", "im", "fm", "to"
    ]

    static let twoPartReverseDNSTopLevelDomains: Set<String> = [
        "com", "org", "net", "cn", "io", "dev", "uk", "de", "fr", "jp", "kr"
    ]

    static let nonReverseDNSSuffixes: Set<String> = [
        "savedstate", "backup", "cache", "tmp", "old", "bak", "plist", "log", "logs", "app"
    ]

    static let genericInternalSubdirectoryNames: Set<String> = [
        "cache", "caches", "code cache", "gpucache", "dawncache", "shadercache",
        "grshadercache", "graphitecache", "crashpad", "logs", "log", "storage",
        "local storage", "session storage", "indexeddb", "webstorage", "blob_storage",
        "network", "partitions", "service worker", "shared_proto_db", "videodecodestats",
        "dictionaries", "default", "user data", "profiles", "profile", "config",
        "settings", "preferences", "temp", "tmp", "sparkle", "org.sparkle-project.sparkle",
        "shipit", "updates", "updater", "extensions", "plugins", "addons", "packages",
        "workspaces", "backups", "backup", "data", "documents", "library", "support",
        "application support", "webkit", "httpstorages", "cookies"
    ]

    static let ignoredSecondLevelContainers: Set<String> = [
        "byhost", "crashreporter", "clouddocs", "diagnosticreports", "temporaryitems"
    ]

    func buildMatchProfile(
        bundleID: String?,
        appName: String,
        entitledGroups: [String] = []
    ) -> AppMatchProfile {
        var exactLowerNames = Set<String>()
        var levelOnePrefixNames: [String] = []
        var reverseDNSPrefixes: [String] = []
        var vendorNames = Set<String>()
        var vendorScopedProductNames: [String] = []

        let cleanedAppName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedVariants = strippedNameVariants(for: cleanedAppName)

        for variant in strippedVariants {
            let lowerVariant = variant.lowercased()
            exactLowerNames.insert(lowerVariant)
            let compact = compactName(variant).lowercased()
            if !compact.isEmpty {
                exactLowerNames.insert(compact)
            }
            if lowerVariant.count >= 2 && !Self.genericMatchTerms.contains(lowerVariant) {
                levelOnePrefixNames.append(lowerVariant)
            }
        }

        let validBundleID: String? = {
            guard let bundleID, !bundleID.isEmpty, !bundleID.lowercased().hasSuffix(".appports.stub") else {
                return nil
            }
            return bundleID
        }()

        if let validBundleID {
            let lowerBundleID = validBundleID.lowercased()
            exactLowerNames.insert(lowerBundleID)
            reverseDNSPrefixes.append(lowerBundleID)

            switch lowerBundleID {
            case "com.microsoft.vscode":
                exactLowerNames.insert("code")
                vendorScopedProductNames.append("Code")
            case "com.microsoft.vscodeinsiders":
                exactLowerNames.insert("code - insiders")
                vendorScopedProductNames.append("Code - Insiders")
            case "com.visualstudio.code.oss":
                exactLowerNames.insert("code - oss")
                vendorScopedProductNames.append("Code - OSS")
            default:
                break
            }

            let components = validBundleID.split(separator: ".").map(String.init)
            if components.count >= 3 {
                let candidateVendor = components[1].lowercased()
                if candidateVendor.count >= 3,
                   !Self.hostedPlatformVendors.contains(candidateVendor),
                   !Self.genericMatchTerms.contains(candidateVendor) {
                    vendorNames.insert(candidateVendor)
                }
            }

            var trimmedComponents = components
            while trimmedComponents.count >= 3,
                  let last = trimmedComponents.last?.lowercased(),
                  Self.stripBundleSuffixTerms.contains(last) {
                let candidateBase = trimmedComponents.dropLast()
                let newLast = candidateBase.last?.lowercased() ?? ""
                guard !Self.genericVendorTerms.contains(newLast),
                      !Self.genericMatchTerms.contains(newLast) else {
                    break
                }
                trimmedComponents = Array(candidateBase)
            }

            if trimmedComponents.count >= 2 && trimmedComponents.count < components.count {
                reverseDNSPrefixes.append(trimmedComponents.map { $0.lowercased() }.joined(separator: "."))
            }

            if let rawProduct = trimmedComponents.last, !rawProduct.isEmpty {
                let lowerProduct = rawProduct.lowercased()
                if !Self.genericVendorTerms.contains(lowerProduct),
                   !Self.genericMatchTerms.contains(lowerProduct) {
                    if !vendorNames.isEmpty {
                        vendorScopedProductNames.append(rawProduct)
                    }
                    if lowerProduct.count >= 5 || lowerProduct.contains("-") || lowerProduct.contains("_") {
                        levelOnePrefixNames.append(lowerProduct)
                    } else if lowerProduct.count >= 3,
                              packagingSuffixStrippedLowerBases(for: strippedVariants).contains(lowerProduct) {
                        exactLowerNames.insert(lowerProduct)
                    }
                }
            }
        }

        let words = cleanedAppName.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count >= 2 {
            let firstWordLower = words[0].lowercased()
            if vendorNames.contains(firstWordLower) || Self.knownMultiAppVendors.contains(firstWordLower) {
                vendorNames.insert(firstWordLower)
                let remainder = words.dropFirst().joined(separator: " ")
                for variant in strippedNameVariants(for: remainder) {
                    vendorScopedProductNames.append(variant)
                    let compact = compactName(variant)
                    if !compact.isEmpty && compact != variant {
                        vendorScopedProductNames.append(compact)
                    }
                }
            }
        }

        let entitledGroupSet = Set(
            entitledGroups
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )

        return AppMatchProfile(
            exactLowerNames: exactLowerNames,
            levelOnePrefixNames: deduplicate(strings: levelOnePrefixNames),
            reverseDNSPrefixes: deduplicate(strings: reverseDNSPrefixes),
            vendorNames: vendorNames,
            vendorScopedProductNames: deduplicate(strings: vendorScopedProductNames),
            entitledGroupContainers: entitledGroupSet
        )
    }

    func strippedNameVariants(for appName: String) -> [String] {
        var variants = Set<String>()
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        variants.insert(trimmed)

        let yearStripped = trimmed.replacingOccurrences(
            of: #"\s+(19|20)\d{2}$"#,
            with: "",
            options: .regularExpression
        )
        if !yearStripped.isEmpty {
            variants.insert(yearStripped)
        }

        let versionStripped = trimmed.replacingOccurrences(
            of: #"\s+\d+([._-]\d+)*$"#,
            with: "",
            options: .regularExpression
        )
        if !versionStripped.isEmpty {
            variants.insert(versionStripped)
        }

        return variants.filter { !$0.isEmpty }
    }

    /// 剥离应用名末尾带分隔符（`_`/`-`/空白）的纯平台或打包后缀（如 `JX3_Client` → `jx3`），
    /// 仅用于与 `bundleID` 末段产品词交叉印证精确同名目录，不参与单边前缀扩散。
    func packagingSuffixStrippedLowerBases(for variants: [String]) -> Set<String> {
        let trimChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "_-"))
        var bases = Set<String>()
        for variant in variants {
            var current = variant.trimmingCharacters(in: .whitespacesAndNewlines)
            var strippedAny = false
            while let sep = current.lastIndex(where: { $0 == "_" || $0 == "-" || $0.isWhitespace }) {
                let suffix = current[current.index(after: sep)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard Self.stripBundleSuffixTerms.contains(suffix) else { break }
                let prefix = current[..<sep].trimmingCharacters(in: trimChars)
                guard !prefix.isEmpty else { break }
                current = prefix
                strippedAny = true
            }
            if strippedAny {
                bases.insert(current.lowercased())
                let compact = compactName(current).lowercased()
                if !compact.isEmpty { bases.insert(compact) }
            }
        }
        return bases
    }

    func compactName(_ rawName: String) -> String {
        rawName
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .joined()
    }

    func deduplicate(strings: [String]) -> [String] {
        var seen = Set<String>()
        var results: [String] = []

        for string in strings where !string.isEmpty {
            let key = string.lowercased()
            if seen.insert(key).inserted {
                results.append(string)
            }
        }

        return results
    }

    func shouldDescendIntoSecondLevel(firstLevelName: String) -> Bool {
        let lowerName = firstLevelName.lowercased()
        if isReverseDNSDirectoryName(firstLevelName) { return false }
        if Self.ignoredSecondLevelContainers.contains(lowerName) { return false }
        if Self.genericInternalSubdirectoryNames.contains(lowerName) { return false }
        for suffix in [".savedstate", ".app", ".framework", ".bundle", ".binarycookies"] where lowerName.hasSuffix(suffix) {
            return false
        }
        return true
    }

    func isReverseDNSDirectoryName(_ name: String) -> Bool {
        guard !name.contains(" "), !name.hasSuffix(".app") else { return false }
        let components = name.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard components.count >= 2, components.allSatisfy({ !$0.isEmpty }) else { return false }
        if components.count == 2 {
            return Self.twoPartReverseDNSTopLevelDomains.contains(components[0])
                && !Self.nonReverseDNSSuffixes.contains(components[1])
        }
        return Self.reverseDNSTopLevelDomains.contains(components[0])
    }

    func hasTokenRightBoundary(in lowercasedText: String, afterMatchLength length: Int) -> Bool {
        guard length <= lowercasedText.count else { return false }
        if length == lowercasedText.count { return true }
        let index = lowercasedText.index(lowercasedText.startIndex, offsetBy: length)
        let next = lowercasedText[index]
        if next == "." || next == "-" || next == "_" || next == " " { return true }
        return length >= 4 && next.isNumber
    }

    func hasVendorChildBoundary(
        in originalName: String,
        afterBoundary boundary: String.Index,
        prefixLength: Int
    ) -> Bool {
        if boundary == originalName.endIndex { return true }
        let next = originalName[boundary]
        if next == "." || next == "-" || next == "_" || next == " " { return true }
        if next.isNumber && prefixLength >= 4 { return true }
        guard boundary > originalName.startIndex else { return false }
        let prev = originalName[originalName.index(before: boundary)]
        return next.isUppercase && (prev.isLowercase || prev.isNumber)
    }

    func startsWithDistinctChannelSegment(_ rawTail: String) -> Bool {
        let trimmed = rawTail.drop { $0 == "." || $0 == "-" || $0 == "_" || $0 == " " }
        guard !trimmed.isEmpty else { return false }
        var end = trimmed.index(after: trimmed.startIndex)
        while end < trimmed.endIndex {
            let ch = trimmed[end]
            if ch == "." || ch == "-" || ch == "_" || ch == " " {
                break
            }
            if ch.isUppercase && trimmed[trimmed.index(before: end)].isLowercase {
                break
            }
            end = trimmed.index(after: end)
        }
        let firstToken = String(trimmed[..<end]).lowercased()
        return Self.distinctBundleChannelTerms.contains(firstToken)
    }

    func matchesGroupContainer(
        folderName: String,
        bundleID: String?,
        entitledGroups: Set<String>
    ) -> Bool {
        let lowerFolder = folderName.lowercased()
        if entitledGroups.contains(lowerFolder) { return true }
        guard let bundleID,
              !bundleID.isEmpty,
              !bundleID.lowercased().hasSuffix(".appports.stub") else {
            return false
        }
        let lowerID = bundleID.lowercased()
        func matchesBundlePrefix(_ candidate: Substring) -> Bool {
            if candidate == lowerID { return true }
            if candidate.hasPrefix(lowerID + ".") {
                let tail = String(candidate.dropFirst(lowerID.count + 1))
                return !startsWithDistinctChannelSegment(tail)
            }
            return false
        }
        if matchesBundlePrefix(lowerFolder[...])
            || (lowerFolder.hasPrefix("group.") && matchesBundlePrefix(lowerFolder.dropFirst("group.".count))) {
            return true
        }
        if let dotIndex = lowerFolder.firstIndex(of: ".") {
            let team = lowerFolder[..<dotIndex]
            let rest = lowerFolder[lowerFolder.index(after: dotIndex)...]
            if !team.isEmpty, !team.contains(" "),
               (matchesBundlePrefix(rest)
                || (rest.hasPrefix("group.") && matchesBundlePrefix(rest.dropFirst("group.".count)))) {
                return true
            }
        }
        return false
    }

    func matchesCandidateDirectory(
        name rawName: String,
        depth: Int,
        parentName: String?,
        profile: AppMatchProfile
    ) -> Bool {
        let lowerName = rawName.lowercased()
        if isReverseDNSDirectoryName(rawName) {
            guard depth == 1, !profile.reverseDNSPrefixes.isEmpty else { return false }
            return profile.reverseDNSPrefixes.contains { prefix in
                if lowerName == prefix { return true }
                if lowerName.hasPrefix(prefix + ".") || lowerName.hasPrefix(prefix + "-") {
                    let tail = String(lowerName.dropFirst(prefix.count + 1))
                    return !startsWithDistinctChannelSegment(tail)
                }
                return false
            }
        }

        if depth <= 1 {
            if profile.vendorNames.contains(lowerName) && !profile.exactLowerNames.contains(lowerName) {
                return false
            }
            if profile.exactLowerNames.contains(lowerName) {
                return true
            }
            if !rawName.contains(".") {
                let compactLower = compactName(rawName).lowercased()
                if !compactLower.isEmpty && profile.exactLowerNames.contains(compactLower) {
                    return true
                }
            }
            for prefix in profile.levelOnePrefixNames {
                if let matchRange = rawName.range(of: prefix, options: [.anchored, .caseInsensitive]) {
                    let prefixLength = rawName.distance(from: rawName.startIndex, to: matchRange.upperBound)
                    if hasTokenRightBoundary(in: lowerName, afterMatchLength: prefixLength) {
                        let tail = String(rawName[matchRange.upperBound...])
                        if !startsWithDistinctChannelSegment(tail) {
                            return true
                        }
                    }
                }
            }
            return false
        }

        // Depth 2: reject generic internal runtime directories such as Discord/Code Cache or Sparkle.
        if Self.genericInternalSubdirectoryNames.contains(lowerName) {
            return false
        }
        if let parentName {
            if profile.vendorNames.contains(parentName.lowercased()) {
                if profile.exactLowerNames.contains(lowerName) {
                    return true
                }
                for product in profile.vendorScopedProductNames {
                    if let matchRange = rawName.range(of: product, options: [.anchored, .caseInsensitive]) {
                        let prefixLength = rawName.distance(from: rawName.startIndex, to: matchRange.upperBound)
                        if hasVendorChildBoundary(in: rawName, afterBoundary: matchRange.upperBound, prefixLength: prefixLength) {
                            let tail = String(rawName[matchRange.upperBound...])
                            if !startsWithDistinctChannelSegment(tail) {
                                return true
                            }
                        }
                    }
                }
                return false
            }
            if matchesCandidateDirectory(name: parentName, depth: 1, parentName: nil, profile: profile) {
                return false
            }
        }
        return profile.exactLowerNames.contains(lowerName)
    }

}
