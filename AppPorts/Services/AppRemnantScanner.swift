import AppKit
import Darwin
import Foundation

/// Read-only remnant scanner for external applications pending Trash disposal.
/// Reuses `AppMatchProfile`, `DataDirScanner.allKnownDotFoldersForMetadata`,
/// `ContainerMountStore`, and `AppTransferStore` while keeping all filesystem
/// probes bounded and strictly non-destructive.
struct AppRemnantScanner: Sendable {
    struct Environment: Sendable {
        let homeDir: URL
        let darwinCacheRoot: URL?
        let darwinTempRoot: URL?
        let systemLibraryRoot: URL
        let sharedUsersRoot: URL
        let receiptsRoot: URL
        let localAppsRoots: [URL]
        let externalLibraryRoot: URL?
        let externalApps: [AppItem]
        let mountStore: ContainerMountStore
        let transferStore: AppTransferStore
        let workspaceLookup: @Sendable (String) -> URL?
        let runner: any ShellCommandRunning
        let measureSizes: Bool

        static func live(
            homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
            localAppsRoots: [URL],
            externalLibraryRoot: URL?,
            externalApps: [AppItem],
            mountStore: ContainerMountStore = .shared,
            transferStore: AppTransferStore = .shared,
            measureSizes: Bool = true
        ) -> Environment {
            var roots = localAppsRoots
            let userApps = homeDir.appendingPathComponent("Applications", isDirectory: true)
            if !roots.contains(where: { $0.standardizedFileURL.path == userApps.standardizedFileURL.path }) {
                roots.append(userApps)
            }
            return Environment(
                homeDir: homeDir.standardizedFileURL,
                darwinCacheRoot: Self.ownedDarwinDir(_CS_DARWIN_USER_CACHE_DIR),
                darwinTempRoot: Self.ownedDarwinDir(_CS_DARWIN_USER_TEMP_DIR),
                systemLibraryRoot: URL(fileURLWithPath: "/Library", isDirectory: true),
                sharedUsersRoot: URL(fileURLWithPath: "/Users/Shared", isDirectory: true),
                receiptsRoot: URL(fileURLWithPath: "/private/var/db/receipts", isDirectory: true),
                localAppsRoots: roots,
                externalLibraryRoot: externalLibraryRoot,
                externalApps: externalApps,
                mountStore: mountStore,
                transferStore: transferStore,
                workspaceLookup: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
                runner: ProcessCommandRunner(),
                measureSizes: measureSizes
            )
        }

        private static func ownedDarwinDir(_ name: Int32) -> URL? {
            let size = confstr(name, nil, 0)
            guard size > 1 else { return nil }
            var buffer = [CChar](repeating: 0, count: size)
            guard confstr(name, &buffer, size) == size else { return nil }
            let raw = String(cString: buffer)
            let url = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
            var info = stat()
            guard lstat(url.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR,
                  info.st_uid == getuid() else { return nil }
            return LocalTrashTarget.canonicalizePrefix(url)
        }
    }

    private struct RawHit {
        let url: URL
        let kind: LocalTrashTarget.EntryKind
        let category: AppRemnantCandidate.Category
        let note: String?
        let isSystem: Bool
        let launchAgentLabel: String?
        let forceHoldback: Bool
        let requireDigest: Bool
        let verifiedOwnOwnership: Bool
        let rootForCapture: URL

        init(
            url: URL,
            kind: LocalTrashTarget.EntryKind,
            category: AppRemnantCandidate.Category,
            note: String? = nil,
            isSystem: Bool = false,
            launchAgentLabel: String? = nil,
            forceHoldback: Bool = false,
            requireDigest: Bool = false,
            verifiedOwnOwnership: Bool = false,
            rootForCapture: URL
        ) {
            self.url = url
            self.kind = kind
            self.category = category
            self.note = note
            self.isSystem = isSystem
            self.launchAgentLabel = launchAgentLabel
            self.forceHoldback = forceHoldback
            self.requireDigest = requireDigest
            self.verifiedOwnOwnership = verifiedOwnOwnership
            self.rootForCapture = rootForCapture
        }
    }

    let env: Environment

    init(environment: Environment) {
        self.env = environment
    }

    // MARK: - Identity & Surviving Copy

    static func inspectIdentity(at appURL: URL) -> AppRemnantIdentity? {
        let realURL = (try? CodeSigner.resolveAppURL(at: appURL)) ?? appURL
        let infoURL = realURL.appendingPathComponent("Contents/Info.plist")
        var info: [String: Any] = [:]
        if let data = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
            info = plist
        }
        let bundleID: String
        if let rawID = info["CFBundleIdentifier"] as? String, !rawID.isEmpty,
           !rawID.lowercased().hasSuffix(".appports.stub") {
            bundleID = rawID
        } else if case .success(let resolved) = AppIdentityResolver.resolve(at: realURL) {
            bundleID = resolved.bundleIdentifier
        } else {
            return nil
        }
        let appName = realURL.deletingPathExtension().lastPathComponent
        let shortName = (info["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let executableName = (info["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = DataDirScanner.readApplicationGroups(at: realURL)
        let embedded = scanEmbeddedBundleIDs(in: realURL, primaryBundleID: bundleID)
        let helpers = extractDeclaredPrivilegedHelpers(from: info)
        let jbSelector = extractJetBrainsSelector(from: info)
        let profile = DataDirScanner.buildMatchProfile(
            bundleID: bundleID,
            appName: appName,
            bundleShortName: shortName,
            entitledGroups: groups,
            includeExtendedVariants: true
        )
        return AppRemnantIdentity(
            bundleURL: realURL,
            bundleIdentifier: bundleID,
            appName: appName,
            bundleShortName: shortName,
            executableName: executableName,
            applicationGroups: groups,
            embeddedBundleIdentifiers: embedded,
            declaredPrivilegedHelpers: helpers,
            jetBrainsPathsSelector: jbSelector,
            matchProfile: profile
        )
    }

    private static func scanEmbeddedBundleIDs(in appURL: URL, primaryBundleID: String) -> [String] {
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: contentsURL.path) else { return [] }
        let maxPlists = 128
        let maxDepth = 12
        let baseDepth = contentsURL.standardizedFileURL.pathComponents.count
        var scanned = 0
        var ids = Set<String>()
        let lowerOwn = primaryBundleID.lowercased()

        guard let enumerator = fm.enumerator(
            at: contentsURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else { return [] }

        for case let url as URL in enumerator {
            let depth = url.standardizedFileURL.pathComponents.count - baseDepth
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            guard url.lastPathComponent == "Info.plist",
                  url.deletingLastPathComponent().lastPathComponent == "Contents" else { continue }
            var meta = stat()
            guard lstat(url.path, &meta) == 0, (meta.st_mode & S_IFMT) == S_IFREG else { continue }
            scanned += 1
            if scanned > maxPlists { break }

            let bundleRoot = url.deletingLastPathComponent().deletingLastPathComponent()
            if bundleRoot.standardizedFileURL.path == appURL.standardizedFileURL.path { continue }
            let ext = bundleRoot.pathExtension.lowercased()
            let ownHelperOnly: Bool
            switch ext {
            case "xpc", "appex":
                ownHelperOnly = false
            case "app":
                let path = bundleRoot.standardizedFileURL.path
                let loginPrefix = appURL.appendingPathComponent("Contents/Library/LoginItems").standardizedFileURL.path + "/"
                let prefsPrefix = appURL.appendingPathComponent("Contents/Preferences").standardizedFileURL.path + "/"
                ownHelperOnly = !(path.hasPrefix(loginPrefix) || path.hasPrefix(prefsPrefix))
            default:
                continue
            }

            guard let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let embeddedID = plist["CFBundleIdentifier"] as? String,
                  DataDirScanner.isValidReverseDNSBundleID(embeddedID),
                  embeddedID != primaryBundleID,
                  !embeddedID.lowercased().hasPrefix("org.sparkle-project.") else { continue }
            if ownHelperOnly {
                let lowerEmbedded = embeddedID.lowercased()
                guard lowerEmbedded == "\(lowerOwn).helper" || lowerEmbedded.hasPrefix("\(lowerOwn).helper.") else {
                    continue
                }
            }
            ids.insert(embeddedID)
        }
        return ids.sorted()
    }

    private static func extractDeclaredPrivilegedHelpers(from info: [String: Any]) -> [String] {
        guard let dict = info["SMPrivilegedExecutables"] as? [String: Any] else { return [] }
        return dict.keys.filter { label in
            DataDirScanner.isValidReverseDNSBundleID(label) && !label.lowercased().hasPrefix("com.apple.")
        }.sorted()
    }

    private static func extractJetBrainsSelector(from info: [String: Any]) -> String? {
        guard let jvm = info["JVMOptions"] as? [String: Any],
              let props = jvm["Properties"] as? [String: Any],
              let selector = props["idea.paths.selector"] as? String,
              selector.range(of: #"^[A-Za-z][A-Za-z0-9]*[0-9]{4}\.[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil else {
            return nil
        }
        return selector
    }

    func checkSurvivingCopy(
        for identity: AppRemnantIdentity,
        excluding targetURL: URL,
        excludingPortals portalURLs: Set<URL> = []
    ) -> SurvivingCopyStatus {
        let targetNorm = targetURL.standardizedFileURL.path
        let targetIdentity = try? DataPathIdentity.capture(targetURL)
        let targetLowerID = InstalledAppPresenceSnapshot.normalizedBundleIdentifier(identity.bundleIdentifier)
        let familyBase = AppRemnantRules.familyBaseName(for: identity.appName)
        let excludedPortalPaths = Set(portalURLs.map { $0.standardizedFileURL.path })
        let migrationService = AppMigrationService()
        let fm = FileManager.default

        func isTarget(_ candidate: URL) -> Bool {
            let candidateNorm = candidate.standardizedFileURL.path
            if candidateNorm == targetNorm { return true }
            if excludedPortalPaths.contains(candidateNorm) { return true }
            if InstalledAppPresenceSnapshot.isTrashedURL(candidate) { return true }
            if let targetIdentity, let candID = try? DataPathIdentity.capture(candidate),
               candID.matchesFilesystemObject(targetIdentity) {
                return true
            }
            return false
        }

        func bundleID(at url: URL) -> String? {
            if let id = CodeSigner.bundleIdentifier(at: url) {
                return InstalledAppPresenceSnapshot.normalizedBundleIdentifier(id)
            }
            let plist = url.appendingPathComponent("Contents/Info.plist")
            if let data = try? Data(contentsOf: plist),
               let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               let raw = dict["CFBundleIdentifier"] as? String {
                return InstalledAppPresenceSnapshot.normalizedBundleIdentifier(raw)
            }
            return nil
        }

        var familyMatch: URL?
        var candidates: [URL] = []

        for root in env.localAppsRoots {
            guard let top = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { continue }
            for entry in top {
                if entry.pathExtension.lowercased() == "app" {
                    candidates.append(entry)
                } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))?.isDirectory == true,
                          let nested = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    candidates.append(contentsOf: nested.filter { $0.pathExtension.lowercased() == "app" })
                }
            }
        }
        for extApp in env.externalApps where !extApp.isFolder {
            candidates.append(extApp.displayURL)
        }
        if let wsURL = env.workspaceLookup(identity.bundleIdentifier) {
            candidates.append(wsURL)
        }

        for candidate in candidates {
            guard !isTarget(candidate) else { continue }
            // Skip managed portals pointing directly back to the bundle being deleted.
            if let linkDest = try? fm.destinationOfSymbolicLink(atPath: candidate.path) {
                let resolved = URL(fileURLWithPath: linkDest, relativeTo: candidate.deletingLastPathComponent()).standardizedFileURL
                if isTarget(resolved) { continue }
            }
            if let hybrid = AppMigrationService.hybridPortalExternalURL(at: candidate), isTarget(hybrid) {
                continue
            }
            let portalEntries = AppPortalMaintenance.entries(at: candidate)
            if !portalEntries.isEmpty, portalEntries.allSatisfy({ isTarget($0.externalURL) }) {
                continue
            }
            if migrationService.isManagedPortal(at: candidate) {
                if let folderTarget = AppMigrationService.folderMirrorExternalURL(at: candidate), isTarget(folderTarget) {
                    continue
                }
                if let resolvedTarget = try? CodeSigner.resolveAppURL(at: candidate), isTarget(resolvedTarget) {
                    continue
                }
            }
            guard fm.fileExists(atPath: candidate.path) else { continue }

            if let candID = bundleID(at: candidate), !candID.isEmpty, candID == targetLowerID {
                return .sameBundleInstalled(candidate)
            }
            if familyMatch == nil,
               familyBase.count >= 2,
               AppRemnantRules.isFamilySibling(candidateAppName: candidate.deletingPathExtension().lastPathComponent, familyBase: familyBase) {
                familyMatch = candidate
            }
        }

        if let familyMatch {
            return .familySiblingInstalled(baseName: familyBase, survivingURL: familyMatch)
        }
        return .none
    }

    // MARK: - Main Scan Entry

    func scan(for app: AppItem, externalDisposal: ExternalAppDisposal) async -> ExternalAppDisposalPlan {
        var resolvedApp = app
        if resolvedApp.sizeBytes == 0 && env.measureSizes {
            if let bytes = measureEntryBytes(at: resolvedApp.path, kind: .directory), bytes > 0 {
                resolvedApp.sizeBytes = bytes
                resolvedApp.size = LocalizedByteCountFormatter.string(fromByteCount: bytes)
            }
        }
        let kind = externalDisposal.disposalKind
        let excludedPortals = Set(externalDisposal.localPortalURLs)
        var portalSizes: [String: Int64] = [:]
        if env.measureSizes {
            for portalURL in externalDisposal.localPortalURLs {
                if let entryKind = entryKind(at: portalURL),
                   let bytes = measureEntryBytes(at: portalURL, kind: entryKind) {
                    portalSizes[portalURL.standardizedFileURL.path] = max(0, bytes)
                }
            }
        }

        // Multi-app suite folders keep PR #141 external-only behavior.
        if resolvedApp.isFolder {
            return ExternalAppDisposalPlan(
                kind: kind,
                externalDisposal: externalDisposal,
                app: resolvedApp,
                identity: nil,
                survivingCopy: .none,
                officialUninstallerVendor: nil,
                candidates: [],
                mountedVolumes: [],
                isMultiAppFolderSkipped: true,
                localPortalSizes: portalSizes
            )
        }

        guard let identity = Self.inspectIdentity(at: resolvedApp.displayURL) else {
            return ExternalAppDisposalPlan(
                kind: kind,
                externalDisposal: externalDisposal,
                app: resolvedApp,
                identity: nil,
                survivingCopy: .none,
                officialUninstallerVendor: nil,
                candidates: [],
                mountedVolumes: [],
                isMultiAppFolderSkipped: false,
                localPortalSizes: portalSizes
            )
        }

        let officialVendor = AppRemnantRules.officialUninstallerVendor(
            bundleID: identity.bundleIdentifier,
            appName: identity.appName
        )

        if AppRemnantRules.isSystemCriticalBundle(identity.bundleIdentifier) {
            return ExternalAppDisposalPlan(
                kind: kind,
                externalDisposal: externalDisposal,
                app: resolvedApp,
                identity: identity,
                survivingCopy: .none,
                officialUninstallerVendor: officialVendor,
                candidates: [],
                mountedVolumes: [],
                isMultiAppFolderSkipped: false,
                localPortalSizes: portalSizes
            )
        }

        let surviving = checkSurvivingCopy(
            for: identity,
            excluding: resolvedApp.displayURL,
            excludingPortals: excludedPortals
        )
        if case .sameBundleInstalled = surviving {
            return ExternalAppDisposalPlan(
                kind: kind,
                externalDisposal: externalDisposal,
                app: resolvedApp,
                identity: identity,
                survivingCopy: surviving,
                officialUninstallerVendor: officialVendor,
                candidates: [],
                mountedVolumes: [],
                isMultiAppFolderSkipped: false,
                localPortalSizes: portalSizes
            )
        }

        let familySiblingExists: Bool
        let sharedFamilyLeaves: Set<String>
        if case .familySiblingInstalled(let baseName, _) = surviving {
            familySiblingExists = true
            let compact = DataDirScanner.compactName(baseName).lowercased()
            let hyphen = baseName.split(whereSeparator: \.isWhitespace).joined(separator: "-").lowercased()
            let underscore = baseName.split(whereSeparator: \.isWhitespace).joined(separator: "_").lowercased()
            sharedFamilyLeaves = Set([baseName.lowercased(), compact, hyphen, underscore])
        } else {
            familySiblingExists = false
            sharedFamilyLeaves = []
        }

        var rawHits: [RawHit] = []
        rawHits.append(contentsOf: discoverUserLibraryDirectories(identity: identity, familySiblingExists: familySiblingExists))
        rawHits.append(contentsOf: discoverContainers(identity: identity))
        rawHits.append(contentsOf: discoverUserFilesAndFrameworkLeaves(identity: identity))
        rawHits.append(contentsOf: discoverDarwinCaches(identity: identity))
        rawHits.append(contentsOf: discoverEmbeddedHelperRemnants(identity: identity))
        rawHits.append(contentsOf: discoverUserLaunchAgents(identity: identity))
        rawHits.append(contentsOf: discoverPluginsAndXDG(identity: identity))
        rawHits.append(contentsOf: discoverKnownDotFolders(identity: identity))
        if !familySiblingExists {
            rawHits.append(contentsOf: discoverProductSpecificRemnants(identity: identity))
        }
        rawHits.append(contentsOf: await discoverSystemRemnants(identity: identity, familySiblingExists: familySiblingExists))

        // Filter hard-protected paths, missing targets, and sibling-shared leaves.
        // Deduplicate by filesystem identity (device + inode) so case-insensitive APFS
        // aliases (e.g. ~/.cache/mole vs ~/.cache/Mole) never appear twice.
        var dedupedByPath: [String: RawHit] = [:]
        var seenKeys: Set<String> = []
        for hit in rawHits {
            if !hit.isSystem && AppRemnantRules.isHardProtectedPath(hit.url, homeDir: env.homeDir) {
                continue
            }
            if familySiblingExists && isFamilySharedLeaf(hit.url, sharedLeaves: sharedFamilyLeaves) {
                continue
            }
            guard entryExists(hit.url, expectedKind: hit.kind) else { continue }
            let id = filesystemIdentity(at: hit.url)
            let dedupKey: String
            if let id {
                if hit.kind == .directory {
                    dedupKey = "\(id.device):\(id.inode)"
                } else {
                    let parentLower = hit.url.deletingLastPathComponent().standardizedFileURL.path.lowercased()
                    dedupKey = "\(parentLower)|\(id.device):\(id.inode)"
                }
            } else {
                dedupKey = hit.url.standardizedFileURL.path.lowercased()
            }
            guard seenKeys.insert(dedupKey).inserted else { continue }
            let exactURL = id.map { resolveOnDiskLeafCase(for: hit.url, identity: $0) } ?? hit.url
            let exactHit = RawHit(
                url: exactURL,
                kind: hit.kind,
                category: hit.category,
                note: hit.note,
                isSystem: hit.isSystem,
                launchAgentLabel: hit.launchAgentLabel,
                forceHoldback: hit.forceHoldback,
                requireDigest: hit.requireDigest,
                verifiedOwnOwnership: hit.verifiedOwnOwnership,
                rootForCapture: hit.rootForCapture
            )
            dedupedByPath[exactURL.standardizedFileURL.path] = exactHit
        }

        // Reconcile against AppPorts mount / link / transfer stores.
        let inspection = try? env.mountStore.recordsForInspection()
        let activeAppTransfers = (try? env.transferStore.records())?.filter { !$0.pendingTasks.isEmpty } ?? []
        var mountedVolumesByID: [String: ContainerMountRecord] = [:]
        var resolvedCandidates: [AppRemnantCandidate] = []

        for (_, hit) in dedupedByPath.sorted(by: { $0.key < $1.key }) {
            let candidate = buildCandidate(
                from: hit,
                identity: identity,
                inspection: inspection,
                activeAppTransfers: activeAppTransfers,
                mountedVolumesByID: &mountedVolumesByID
            )
            if let candidate {
                resolvedCandidates.append(candidate)
            }
        }

        // Also surface mount records owned by this bundleID even if local mount path didn't match a directory scan hit.
        if let mounts = inspection?.mounts {
            let lowerID = identity.bundleIdentifier.lowercased()
            for mount in mounts where mount.bundleIdentifier?.lowercased() == lowerID {
                mountedVolumesByID[mount.id] = mount
            }
        }

        let collapsed = collapseNestedLocalCandidates(resolvedCandidates)
        let sized = env.measureSizes ? measureSizes(for: collapsed) : collapsed
        let sorted = sortCandidates(sized)
        let mountedVolumes = mountedVolumesByID.values.sorted { $0.mountPointPath < $1.mountPointPath }

        return ExternalAppDisposalPlan(
            kind: kind,
            externalDisposal: externalDisposal,
            app: resolvedApp,
            identity: identity,
            survivingCopy: surviving,
            officialUninstallerVendor: officialVendor,
            candidates: sorted,
            mountedVolumes: mountedVolumes,
            isMultiAppFolderSkipped: false,
            localPortalSizes: portalSizes
        )
    }

    // MARK: - Discovery Layers

    private var libraryRoot: URL {
        env.homeDir.appendingPathComponent("Library", isDirectory: true)
    }

    private func discoverUserLibraryDirectories(identity: AppRemnantIdentity, familySiblingExists: Bool) -> [RawHit] {
        let configs: [(String, AppRemnantCandidate.Category)] = [
            ("Application Support", .appIdentifierData),
            ("Preferences", .preferencesAndState),
            ("Application Scripts", .pluginOrExtension),
            ("WebKit", .appIdentifierData),
            ("Caches", .cacheAndLogs),
            ("HTTPStorages", .appIdentifierData),
            ("Logs", .cacheAndLogs),
            ("Saved Application State", .preferencesAndState)
        ]
        var hits: [RawHit] = []
        let fm = FileManager.default
        let profile = identity.matchProfile

        for (subpath, category) in configs {
            let base = libraryRoot.appendingPathComponent(subpath, isDirectory: true)
            guard let firstLevel = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for url in firstLevel {
                var info = stat()
                guard lstat(url.path, &info) == 0 else { continue }
                let mode = info.st_mode & S_IFMT
                guard mode == S_IFDIR || mode == S_IFLNK else { continue }
                if mode == S_IFLNK, DataDirScanner.ignoredRuntimeMetadataSymlinkNames.contains(url.lastPathComponent) {
                    continue
                }
                let kind: LocalTrashTarget.EntryKind = mode == S_IFLNK ? .symbolicLink : .directory
                let isChannelVariant = subpath == "Application Support"
                    && profile.channelExactBundleNames.contains(url.lastPathComponent.lowercased())
                let matched = DataDirScanner.matchesCandidateDirectory(name: url.lastPathComponent, depth: 1, parentName: nil, profile: profile)
                    || isChannelVariant
                if matched {
                    hits.append(RawHit(
                        url: url,
                        kind: kind,
                        category: category,
                        forceHoldback: isChannelVariant && familySiblingExists,
                        verifiedOwnOwnership: isChannelVariant && !familySiblingExists,
                        rootForCapture: env.homeDir
                    ))
                    continue
                }
                guard kind == .directory, DataDirScanner.shouldDescendIntoSecondLevel(firstLevelName: url.lastPathComponent) else {
                    continue
                }
                guard let secondLevel = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for child in secondLevel {
                    var childInfo = stat()
                    guard lstat(child.path, &childInfo) == 0 else { continue }
                    let childMode = childInfo.st_mode & S_IFMT
                    guard childMode == S_IFDIR || childMode == S_IFLNK else { continue }
                    if DataDirScanner.matchesCandidateDirectory(name: child.lastPathComponent, depth: 2, parentName: url.lastPathComponent, profile: profile) {
                        hits.append(RawHit(
                            url: child,
                            kind: childMode == S_IFLNK ? .symbolicLink : .directory,
                            category: category,
                            rootForCapture: env.homeDir
                        ))
                    }
                }
            }
        }

        // Group Containers (holdback by default because other apps may share them)
        let groupBase = libraryRoot.appendingPathComponent("Group Containers", isDirectory: true)
        if let groups = try? fm.contentsOfDirectory(at: groupBase, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for url in groups {
                guard let kind = entryKind(at: url), kind == .directory || kind == .symbolicLink else { continue }
                if DataDirScanner.matchesGroupContainer(
                    folderName: url.lastPathComponent,
                    bundleID: identity.bundleIdentifier,
                    entitledGroups: profile.entitledGroupContainers
                ) {
                    hits.append(RawHit(
                        url: url,
                        kind: kind,
                        category: .groupContainer,
                        note: "共享组容器".localized,
                        forceHoldback: true,
                        rootForCapture: env.homeDir
                    ))
                }
            }
        }

        return hits
    }

    private func discoverContainers(identity: AppRemnantIdentity) -> [RawHit] {
        let fm = FileManager.default
        let bundleID = identity.bundleIdentifier
        var hits: [RawHit] = []

        let derivedRoots: [(URL, AppRemnantCandidate.Category)] = [
            (libraryRoot.appendingPathComponent("Containers", isDirectory: true), .container),
            (libraryRoot.appendingPathComponent("Application Scripts", isDirectory: true), .pluginOrExtension),
            (libraryRoot.appendingPathComponent("Application Support/FileProvider", isDirectory: true), .container)
        ]

        for (base, category) in derivedRoots {
            guard let entries = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for entry in entries {
                guard let kind = entryKind(at: entry), kind == .directory || kind == .symbolicLink else { continue }
                let name = entry.lastPathComponent
                if AppRemnantRules.hasBundleIDDotBoundary(fileName: name, bundleID: bundleID) {
                    hits.append(RawHit(url: entry, kind: kind, category: category, rootForCapture: env.homeDir))
                    continue
                }
                // Check UUID-named containers via containermanagerd metadata plist.
                if category == .container,
                   kind == .directory,
                   name.range(of: #"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"#, options: .regularExpression) != nil {
                    let metaURL = entry.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
                    if let metaKind = entryKind(at: metaURL), metaKind == .regularFile,
                       let data = try? Data(contentsOf: metaURL),
                       let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                       (plist["MCMMetadataIdentifier"] as? String)?.caseInsensitiveCompare(bundleID) == .orderedSame {
                        hits.append(RawHit(url: entry, kind: .directory, category: .container, verifiedOwnOwnership: true, rootForCapture: env.homeDir))
                    }
                }
            }
        }
        return hits
    }

    private func discoverUserFilesAndFrameworkLeaves(identity: AppRemnantIdentity) -> [RawHit] {
        let fm = FileManager.default
        let bundleID = identity.bundleIdentifier
        let appName = identity.appName
        let noSpace = appName.split(whereSeparator: \.isWhitespace).joined()
        let hyphen = appName.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        let underscore = appName.split(whereSeparator: \.isWhitespace).joined(separator: "_")
        var hits: [RawHit] = []

        func addIfExists(_ url: URL, category: AppRemnantCandidate.Category, note: String? = nil, forceHoldback: Bool = false, requireDigest: Bool = false) {
            guard let kind = entryKind(at: url) else { return }
            hits.append(RawHit(url: url, kind: kind, category: category, note: note, forceHoldback: forceHoldback, requireDigest: requireDigest, rootForCapture: env.homeDir))
        }

        // Exact preferences, cookies, HTTPStorages, SyncedPreferences, Autosave, WebContent
        var prefNames = Set([bundleID, appName, noSpace, hyphen, underscore])
        if let short = identity.bundleShortName,
           let base = DataDirScanner.validatedNumberedBaseName(appName: appName, bundleShortName: short) {
            prefNames.insert(base)
        }
        for name in prefNames where name.count >= 2 {
            addIfExists(libraryRoot.appendingPathComponent("Preferences/\(name).plist"), category: .preferencesAndState)
        }
        addIfExists(libraryRoot.appendingPathComponent("Cookies/\(bundleID).binarycookies"), category: .preferencesAndState)
        addIfExists(libraryRoot.appendingPathComponent("HTTPStorages/\(bundleID).binarycookies"), category: .appIdentifierData)
        addIfExists(libraryRoot.appendingPathComponent("SyncedPreferences/\(bundleID).plist"), category: .preferencesAndState)
        addIfExists(libraryRoot.appendingPathComponent("Autosave Information/\(bundleID)"), category: .preferencesAndState)
        addIfExists(libraryRoot.appendingPathComponent("WebKit/com.apple.WebKit.WebContent/\(bundleID)"), category: .appIdentifierData)

        // Framework crash & updater leaves
        addIfExists(libraryRoot.appendingPathComponent("Caches/com.plausiblelabs.crashreporter.data/\(bundleID)"), category: .cacheAndLogs)
        addIfExists(libraryRoot.appendingPathComponent("Caches/\(bundleID).ShipIt"), category: .cacheAndLogs)
        addIfExists(libraryRoot.appendingPathComponent("Caches/com.crashlytics.data/\(bundleID)"), category: .cacheAndLogs)
        addIfExists(libraryRoot.appendingPathComponent("Caches/com.apple.nsurlsessiond/Downloads/\(bundleID)"), category: .cacheAndLogs)
        addIfExists(libraryRoot.appendingPathComponent("Application Support/com.bugsnag.Bugsnag/\(bundleID)"), category: .cacheAndLogs)
        if appName.count >= 3, !DataDirScanner.isCommonAppName(appName) {
            addIfExists(libraryRoot.appendingPathComponent("Caches/SentryCrash/\(appName)"), category: .cacheAndLogs)
            addIfExists(libraryRoot.appendingPathComponent("Caches/KSCrash/\(appName)"), category: .cacheAndLogs)
            for updater in Set([hyphen, hyphen.lowercased(), noSpace, noSpace.lowercased()]) where !updater.isEmpty {
                addIfExists(libraryRoot.appendingPathComponent("Caches/\(updater)-updater"), category: .cacheAndLogs)
                addIfExists(libraryRoot.appendingPathComponent("Application Support/Caches/\(updater)-updater"), category: .cacheAndLogs)
            }
        }

        // ByHost preferences
        let byHost = libraryRoot.appendingPathComponent("Preferences/ByHost", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: byHost, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            let targetLower = bundleID.lowercased()
            for file in files {
                guard let owner = AppRemnantRules.byHostPlistOwner(fileName: file.lastPathComponent),
                      owner.lowercased() == targetLower else { continue }
                addIfExists(file, category: .preferencesAndState)
            }
        }

        // ApplicationRecentDocuments SFL files
        let sflRoot = libraryRoot.appendingPathComponent("Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments", isDirectory: true)
        for ext in ["sfl2", "sfl3", "sfl4"] {
            addIfExists(sflRoot.appendingPathComponent("\(bundleID).\(ext)"), category: .preferencesAndState)
        }

        // CrashReporter plists
        let crashDir = libraryRoot.appendingPathComponent("Application Support/CrashReporter", isDirectory: true)
        if noSpace.count >= 3, let files = try? fm.contentsOfDirectory(at: crashDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for file in files where file.pathExtension == "plist" {
                let name = file.lastPathComponent
                if name.hasPrefix("\(appName)_") || name.hasPrefix("\(noSpace)_") {
                    addIfExists(file, category: .cacheAndLogs)
                }
            }
        }

        // User DiagnosticReports
        hits.append(contentsOf: discoverDiagnosticReports(
            in: libraryRoot.appendingPathComponent("Logs/DiagnosticReports", isDirectory: true),
            identity: identity,
            isSystem: false,
            rootForCapture: env.homeDir
        ))

        // Browser NativeMessagingHosts JSON manifests strictly launching into target app
        hits.append(contentsOf: discoverNativeMessagingHosts(targetAppURL: identity.bundleURL))

        return hits
    }

    private func discoverDiagnosticReports(
        in dir: URL,
        identity: AppRemnantIdentity,
        isSystem: Bool,
        rootForCapture: URL
    ) -> [RawHit] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        let noSpace = identity.appName.split(whereSeparator: \.isWhitespace).joined()
        let execName: String
        if let rawExec = identity.executableName, !rawExec.isEmpty,
           !DataDirScanner.isCommonAppName(rawExec) {
            execName = rawExec
        } else {
            execName = noSpace
        }
        guard execName.count >= 3, !DataDirScanner.isCommonAppName(execName) else { return [] }
        let prefixes = [execName, "\(execName) Helper"]
        let exts: Set<String> = ["ips", "crash", "spin", "diag"]

        var hits: [RawHit] = []
        for file in files {
            guard exts.contains(file.pathExtension.lowercased()),
                  let kind = entryKind(at: file), kind == .regularFile else { continue }
            let base = file.lastPathComponent
            if prefixes.contains(where: { base.hasPrefix("\($0).") || base.hasPrefix("\($0)_") || base.hasPrefix("\($0)-") }) {
                hits.append(RawHit(url: file, kind: .regularFile, category: isSystem ? .systemLevel : .cacheAndLogs, isSystem: isSystem, rootForCapture: rootForCapture))
            }
        }
        return hits
    }

    private func discoverNativeMessagingHosts(targetAppURL: URL) -> [RawHit] {
        let fm = FileManager.default
        let appSupport = libraryRoot.appendingPathComponent("Application Support", isDirectory: true)
        let targetPath = targetAppURL.standardizedFileURL.path
        var hostDirs: [URL] = []

        if let level1 = try? fm.contentsOfDirectory(at: appSupport, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for dir1 in level1 {
                guard entryKind(at: dir1) == .directory else { continue }
                let direct = dir1.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
                if entryKind(at: direct) == .directory { hostDirs.append(direct) }
                if let level2 = try? fm.contentsOfDirectory(at: dir1, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for dir2 in level2 where entryKind(at: dir2) == .directory {
                        let nested = dir2.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
                        if entryKind(at: nested) == .directory { hostDirs.append(nested) }
                    }
                }
            }
        }

        var hits: [RawHit] = []
        for hostDir in hostDirs {
            guard let files = try? fm.contentsOfDirectory(at: hostDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for file in files where file.pathExtension.lowercased() == "json" {
                guard entryKind(at: file) == .regularFile,
                      let data = readBoundedRegularFile(at: file, maxBytes: 64 * 1024),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let hostPath = obj["path"] as? String,
                      hostPath.hasPrefix(targetPath + "/"),
                      !hostPath.contains("..") else { continue }
                hits.append(RawHit(
                    url: file,
                    kind: .regularFile,
                    category: .pluginOrExtension,
                    note: "浏览器原生消息清单".localized,
                    forceHoldback: true,
                    requireDigest: true,
                    rootForCapture: env.homeDir
                ))
            }
        }
        return hits
    }

    private func discoverDarwinCaches(identity: AppRemnantIdentity) -> [RawHit] {
        let bundleID = identity.bundleIdentifier
        let lowerID = bundleID.lowercased()
        guard DataDirScanner.isValidReverseDNSBundleID(bundleID),
              lowerID != "com.apple.webkit",
              !lowerID.hasPrefix("com.apple.webkit.") else { return [] }

        var leaves = [bundleID]
        for helper in AppRemnantRules.webKitDarwinHelpers {
            leaves.append("\(helper)+\(bundleID)")
        }
        for embedded in identity.embeddedBundleIdentifiers where embedded.lowercased().hasPrefix(lowerID + ".") {
            leaves.append(embedded)
        }

        var hits: [RawHit] = []
        for root in [env.darwinCacheRoot, env.darwinTempRoot].compactMap({ $0 }) {
            let canonicalRoot = LocalTrashTarget.canonicalizePrefix(root)
            for leaf in leaves {
                let candidate = canonicalRoot.appendingPathComponent(leaf, isDirectory: true)
                var info = stat()
                guard lstat(candidate.path, &info) == 0,
                      (info.st_mode & S_IFMT) == S_IFDIR,
                      info.st_uid == getuid() else { continue }
                hits.append(RawHit(
                    url: candidate,
                    kind: .directory,
                    category: .cacheAndLogs,
                    note: "系统临时缓存".localized,
                    verifiedOwnOwnership: true,
                    rootForCapture: canonicalRoot
                ))
            }
        }
        return hits
    }

    private func discoverEmbeddedHelperRemnants(identity: AppRemnantIdentity) -> [RawHit] {
        let fm = FileManager.default
        var hits: [RawHit] = []
        for embeddedID in identity.embeddedBundleIdentifiers {
            let paths = [
                "Application Scripts/\(embeddedID)",
                "Application Support/FileProvider/\(embeddedID)",
                "Caches/\(embeddedID)",
                "Containers/\(embeddedID)",
                "HTTPStorages/\(embeddedID)",
                "HTTPStorages/\(embeddedID).binarycookies",
                "Preferences/\(embeddedID).plist",
                "WebKit/\(embeddedID)"
            ]
            for rel in paths {
                let url = libraryRoot.appendingPathComponent(rel)
                if let kind = entryKind(at: url) {
                    hits.append(RawHit(
                        url: url,
                        kind: kind,
                        category: rel.hasPrefix("Caches/") ? .cacheAndLogs : .appIdentifierData,
                        note: "内置组件数据".localized,
                        rootForCapture: env.homeDir
                    ))
                }
            }
            let byHost = libraryRoot.appendingPathComponent("Preferences/ByHost", isDirectory: true)
            if let files = try? fm.contentsOfDirectory(at: byHost, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                let targetLower = embeddedID.lowercased()
                for file in files {
                    guard let owner = AppRemnantRules.byHostPlistOwner(fileName: file.lastPathComponent),
                          owner.lowercased() == targetLower,
                          let kind = entryKind(at: file) else { continue }
                    hits.append(RawHit(url: file, kind: kind, category: .preferencesAndState, note: "内置组件数据".localized, rootForCapture: env.homeDir))
                }
            }
        }
        return hits
    }

    private func discoverUserLaunchAgents(identity: AppRemnantIdentity) -> [RawHit] {
        let agentsDir = libraryRoot.appendingPathComponent("LaunchAgents", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: agentsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        let targetAppPath = identity.bundleURL.standardizedFileURL.path
        let exactName = "\(identity.bundleIdentifier).plist"
        var hits: [RawHit] = []

        for file in files where file.pathExtension.lowercased() == "plist" {
            let name = file.lastPathComponent
            guard !name.lowercased().hasPrefix("com.apple."),
                  entryKind(at: file) == .regularFile,
                  let data = readBoundedRegularFile(at: file, maxBytes: 256 * 1024),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                continue
            }
            let label = plist["Label"] as? String
            var owned = (name.caseInsensitiveCompare(exactName) == .orderedSame)
            if !owned {
                let program = (plist["Program"] as? String) ?? ((plist["ProgramArguments"] as? [String])?.first)
                if let program, program.hasPrefix(targetAppPath + "/"), !program.contains("..") {
                    owned = true
                }
            }
            guard owned else { continue }
            hits.append(RawHit(
                url: file,
                kind: .regularFile,
                category: .launchAgent,
                note: "用户启动代理（清理前先卸载）".localized,
                launchAgentLabel: label,
                requireDigest: true,
                verifiedOwnOwnership: true,
                rootForCapture: env.homeDir
            ))
        }
        return hits
    }

    private func discoverPluginsAndXDG(identity: AppRemnantIdentity) -> [RawHit] {
        let appName = identity.appName
        guard appName.count >= 2 else { return [] }
        let noSpace = appName.split(whereSeparator: \.isWhitespace).joined()
        let hyphen = appName.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        let underscore = appName.split(whereSeparator: \.isWhitespace).joined(separator: "_")
        var hits: [RawHit] = []

        for (dir, ext) in AppRemnantRules.pluginExtensionMap {
            let url = libraryRoot.appendingPathComponent("\(dir)/\(appName)\(ext)")
            if let kind = entryKind(at: url) {
                hits.append(RawHit(url: url, kind: kind, category: .pluginOrExtension, forceHoldback: true, rootForCapture: env.homeDir))
            }
        }
        let bundleIDInputMethod = libraryRoot.appendingPathComponent("Input Methods/\(identity.bundleIdentifier).app")
        if let kind = entryKind(at: bundleIDInputMethod) {
            hits.append(RawHit(url: bundleIDInputMethod, kind: kind, category: .pluginOrExtension, forceHoldback: true, rootForCapture: env.homeDir))
        }

        // XDG directories (default holdback because configs may be user-curated or shared)
        let xdgNames = Set([
            appName, appName.lowercased(),
            noSpace.lowercased(), hyphen.lowercased(), underscore.lowercased()
        ]).filter { $0.count >= 2 }
        for base in [".config", ".cache", ".local/share", ".local/state"] {
            for name in xdgNames {
                let url = env.homeDir.appendingPathComponent("\(base)/\(name)")
                if let kind = entryKind(at: url) {
                    let isSharedCLI = AppRemnantRules.isIndependentCLIDotPath(url, homeDir: env.homeDir)
                    hits.append(RawHit(
                        url: url,
                        kind: kind,
                        category: .dotFolderOrXDG,
                        note: isSharedCLI
                            ? "可能与同名终端 CLI 共用，按需手动勾选".localized
                            : "配置或工具目录".localized,
                        forceHoldback: true,
                        rootForCapture: env.homeDir
                    ))
                }
            }
        }

        // Home dotfolders shared with standalone CLIs (e.g. ~/.opencode, ~/.claude):
        // surfaced as unselected holdbacks with an explicit CLI-shared warning so users
        // can opt in intentionally without risking accidental CLI data loss.
        let cliDotNames = Set(xdgNames.map { $0.lowercased() })
            .intersection(AppRemnantRules.independentCLINames)
        for cliName in cliDotNames.sorted() {
            let dotURL = env.homeDir.appendingPathComponent(".\(cliName)")
            if let kind = entryKind(at: dotURL) {
                hits.append(RawHit(
                    url: dotURL,
                    kind: kind,
                    category: .dotFolderOrXDG,
                    note: "可能与同名终端 CLI 共用，按需手动勾选".localized,
                    forceHoldback: true,
                    rootForCapture: env.homeDir
                ))
            }
        }

        return hits
    }

    private func discoverKnownDotFolders(identity: AppRemnantIdentity) -> [RawHit] {
        let lowerID = identity.bundleIdentifier.lowercased()
        var hits: [RawHit] = []
        for folder in DataDirScanner.allKnownDotFoldersForMetadata {
            guard folder.associatedAppBundleIdentifiers.contains(where: { $0.lowercased() == lowerID }) else {
                continue
            }
            let url = env.homeDir.appendingPathComponent(folder.relativePath)
            guard let kind = entryKind(at: url) else { continue }
            hits.append(RawHit(
                url: url,
                kind: kind,
                category: .dotFolderOrXDG,
                note: folder.name.localized,
                forceHoldback: true,
                rootForCapture: env.homeDir
            ))
        }
        return hits
    }

    private func discoverProductSpecificRemnants(identity: AppRemnantIdentity) -> [RawHit] {
        let fm = FileManager.default
        let bundleID = identity.bundleIdentifier
        let lowerID = bundleID.lowercased()
        var hits: [RawHit] = []

        func add(_ url: URL, category: AppRemnantCandidate.Category = .appSpecific, note: String? = nil, forceHoldback: Bool = false) {
            guard let kind = entryKind(at: url) else { return }
            hits.append(RawHit(url: url, kind: kind, category: category, note: note, forceHoldback: forceHoldback, rootForCapture: env.homeDir))
        }

        // VS Code / Insiders
        if bundleID == "com.microsoft.VSCode" {
            add(env.homeDir.appendingPathComponent(".vscode"), category: .dotFolderOrXDG, forceHoldback: true)
            add(libraryRoot.appendingPathComponent("Application Support/Code"), forceHoldback: true)
        } else if bundleID == "com.microsoft.VSCodeInsiders" {
            add(env.homeDir.appendingPathComponent(".vscode-insiders"), category: .dotFolderOrXDG, forceHoldback: true)
            add(libraryRoot.appendingPathComponent("Application Support/Code - Insiders"), forceHoldback: true)
        }

        // Feishu / Lark
        if let larkFolder = AppRemnantRules.larkDataFolder(for: bundleID) {
            add(libraryRoot.appendingPathComponent("Application Support/\(larkFolder)"), category: .appIdentifierData)
            add(libraryRoot.appendingPathComponent("Caches/\(larkFolder)"), category: .cacheAndLogs)
            if bundleID == "com.electron.lark" {
                add(libraryRoot.appendingPathComponent("Application Support/com.electron.lark.font_workaround"), category: .appIdentifierData)
            }
        }

        // Claude Desktop 3p folders (~/.claude is surfaced separately as an unselected CLI-shared holdback)
        if bundleID == "com.anthropic.claudefordesktop" {
            add(libraryRoot.appendingPathComponent("Application Support/Claude-3p"), forceHoldback: true)
            add(libraryRoot.appendingPathComponent("Logs/Claude-3p"), category: .cacheAndLogs)
        }

        // JetBrains IDEs
        if lowerID.hasPrefix("com.jetbrains.") {
            for sub in ["Application Support/JetBrains", "Caches/JetBrains", "Logs/JetBrains"] {
                let base = libraryRoot.appendingPathComponent(sub, isDirectory: true)
                if let entries = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for entry in entries where AppRemnantRules.matchesVersionedProduct(leaf: entry.lastPathComponent, product: identity.appName) {
                        add(entry, category: sub.hasPrefix("Application Support") ? .appSpecific : .cacheAndLogs, forceHoldback: sub.hasPrefix("Application Support"))
                    }
                }
            }
            if let selector = identity.jetBrainsPathsSelector {
                for sub in ["Application Support/JetBrains", "Caches/JetBrains", "Logs/JetBrains", "Preferences"] {
                    add(libraryRoot.appendingPathComponent("\(sub)/\(selector)"),
                        category: sub.hasPrefix("Application Support") || sub == "Preferences" ? .appSpecific : .cacheAndLogs,
                        forceHoldback: sub.hasPrefix("Application Support"))
                }
            }
        }

        // Android Studio (regenerable caches & versioned config only, never SDK or AVD)
        if bundleID == "com.google.android.studio" || bundleID == "com.google.android.studio-EAP" {
            for rel in [".android/cache", ".android/build-cache", ".android/breakpad"] {
                add(env.homeDir.appendingPathComponent(rel), category: .cacheAndLogs)
            }
            let googleDir = libraryRoot.appendingPathComponent("Application Support/Google", isDirectory: true)
            if let entries = try? fm.contentsOfDirectory(at: googleDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for entry in entries where AppRemnantRules.matchesVersionedProduct(leaf: entry.lastPathComponent, product: "AndroidStudio") {
                    add(entry, forceHoldback: true)
                }
            }
        }

        // Xcode regenerable caches
        if bundleID == "com.apple.dt.Xcode" {
            for rel in [
                "Developer/Xcode/DerivedData",
                "Developer/Xcode/iOS DeviceSupport",
                "Developer/Xcode/macOS DeviceSupport",
                "Developer/Xcode/watchOS DeviceSupport",
                "Developer/Xcode/tvOS DeviceSupport",
                "Developer/Xcode/xrOS DeviceSupport",
                "Developer/Xcode/visionOS DeviceSupport",
                "Developer/CoreSimulator/Caches"
            ] {
                add(libraryRoot.appendingPathComponent(rel), category: .cacheAndLogs, forceHoldback: true)
            }
            add(env.homeDir.appendingPathComponent(".Xcode"), category: .dotFolderOrXDG, forceHoldback: true)
        }

        // Docker (regenerable cache subtrees only, never config.json / auth tokens)
        if bundleID == "com.docker.docker" {
            add(env.homeDir.appendingPathComponent(".docker/buildx"), category: .cacheAndLogs, forceHoldback: true)
            add(env.homeDir.appendingPathComponent(".docker/scan"), category: .cacheAndLogs, forceHoldback: true)
        }

        // Godot, Anki, Antigravity, Maestro Studio
        if bundleID == "org.godotengine.godot" {
            add(libraryRoot.appendingPathComponent("Application Support/Godot"), forceHoldback: true)
        }
        if lowerID.hasPrefix("net.ankiweb.") {
            add(libraryRoot.appendingPathComponent("Application Support/AnkiProgramFiles"), forceHoldback: true)
        }
        if bundleID == "com.google.antigravity" {
            add(env.homeDir.appendingPathComponent(".antigravity"), category: .dotFolderOrXDG, forceHoldback: true)
        }
        if bundleID == "com.maestro.studio" {
            add(env.homeDir.appendingPathComponent(".mobiledev"), category: .dotFolderOrXDG, forceHoldback: true)
        }
        if lowerID.hasPrefix("com.huawei.devecostudio.") {
            for sub in ["Caches/Huawei", "Logs/Huawei"] {
                let dir = libraryRoot.appendingPathComponent(sub, isDirectory: true)
                if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for entry in entries where entry.lastPathComponent.hasPrefix("DevEcoStudio") {
                        add(entry, category: .cacheAndLogs)
                    }
                }
            }
        }

        // Raycast
        if bundleID == "com.raycast.macos" {
            for sub in ["Application Support", "Application Scripts", "Containers", "Caches"] {
                let dir = libraryRoot.appendingPathComponent(sub, isDirectory: true)
                if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for entry in entries where isRaycastOwnedName(entry.lastPathComponent) {
                        add(entry, category: sub == "Caches" ? .cacheAndLogs : .appSpecific, forceHoldback: true)
                    }
                }
            }
            let vscodeGlobal = libraryRoot.appendingPathComponent("Application Support/Code/User/globalStorage", isDirectory: true)
            if let entries = try? fm.contentsOfDirectory(at: vscodeGlobal, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for entry in entries {
                    let lower = entry.lastPathComponent.lowercased()
                    if lower.hasPrefix("raycast.") || lower == "tonka3000.raycast" {
                        add(entry, forceHoldback: true)
                    }
                }
            }
        }

        return hits
    }

    private func isRaycastOwnedName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if AppRemnantRules.raycastFolderNames.contains(lower) { return true }
        return lower.hasPrefix("com.raycast.macos.")
            || lower.hasSuffix(".com.raycast.macos")
            || lower.contains(".com.raycast.macos.")
    }

    // MARK: - System-Level Read-Only Discovery

    private func discoverSystemRemnants(identity: AppRemnantIdentity, familySiblingExists: Bool) async -> [RawHit] {
        let fm = FileManager.default
        let sysLib = env.systemLibraryRoot
        let bundleID = identity.bundleIdentifier
        let appName = identity.appName
        let noSpace = appName.split(whereSeparator: \.isWhitespace).joined()
        let hyphen = appName.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        let underscore = appName.split(whereSeparator: \.isWhitespace).joined(separator: "_")
        var hits: [RawHit] = []

        func add(_ url: URL) {
            guard let kind = entryKind(at: url) else { return }
            hits.append(RawHit(url: url, kind: kind, category: .systemLevel, isSystem: true, rootForCapture: sysLib))
        }

        let candidates = [
            "Application Support/\(appName)",
            "Application Support/\(bundleID)",
            "Caches/\(appName)",
            "Caches/\(bundleID)",
            "Logs/\(appName)",
            "Logs/\(bundleID)",
            "Preferences/\(bundleID).plist",
            "Preferences/\(appName)",
            "Preferences/\(appName).plist",
            "LaunchAgents/\(bundleID).plist",
            "LaunchDaemons/\(bundleID).plist",
            "Frameworks/\(appName).framework",
            "Internet Plug-Ins/\(appName).plugin",
            "Input Methods/\(appName).app",
            "Input Methods/\(bundleID).app",
            "Audio/Plug-Ins/Components/\(appName).component",
            "Audio/Plug-Ins/VST/\(appName).vst",
            "Audio/Plug-Ins/VST3/\(appName).vst3",
            "QuickLook/\(appName).qlgenerator",
            "PreferencePanes/\(appName).prefPane",
            "Screen Savers/\(appName).saver",
            "Extensions/\(appName).kext",
            "StartupItems/\(appName)"
        ]
        for rel in candidates { add(sysLib.appendingPathComponent(rel)) }

        if !familySiblingExists, appName.count >= 3,
           !AppRemnantRules.protectedTopLevelSystemLibraryNames.contains(appName.lowercased()) {
            let topDir = sysLib.appendingPathComponent(appName, isDirectory: true)
            if entryKind(at: topDir) == .directory {
                add(topDir)
            }
        }
        let topBundleDir = sysLib.appendingPathComponent(bundleID, isDirectory: true)
        if entryKind(at: topBundleDir) == .directory {
            add(topBundleDir)
        }

        if appName.count > 3, appName.contains(where: \.isWhitespace) {
            for v in [noSpace, hyphen, underscore] {
                add(sysLib.appendingPathComponent("Application Support/\(v)"))
                add(sysLib.appendingPathComponent("Caches/\(v)"))
                add(sysLib.appendingPathComponent("Logs/\(v)"))
                add(sysLib.appendingPathComponent("Preferences/\(v).plist"))
            }
        }

        // Declared privileged helpers (SMPrivilegedExecutables)
        for label in identity.declaredPrivilegedHelpers {
            add(sysLib.appendingPathComponent("LaunchDaemons/\(label).plist"))
            add(sysLib.appendingPathComponent("PrivilegedHelperTools/\(label)"))
        }

        // System LaunchAgents / LaunchDaemons by bundle prefix or AssociatedBundleIdentifiers
        for sub in ["LaunchAgents", "LaunchDaemons"] {
            let dir = sysLib.appendingPathComponent(sub, isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for file in files where file.pathExtension.lowercased() == "plist" {
                let name = file.lastPathComponent
                if name.lowercased().hasPrefix("com.apple.") { continue }
                if name == "\(bundleID).plist" || (name.hasPrefix("\(bundleID).") && name.hasSuffix(".plist")) {
                    add(file)
                    continue
                }
                if let data = readBoundedRegularFile(at: file, maxBytes: 128 * 1024),
                   let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                   let assoc = plist["AssociatedBundleIdentifiers"] {
                    let owners: [String]
                    if let one = assoc as? String { owners = [one] }
                    else if let many = assoc as? [String] { owners = many }
                    else { owners = [] }
                    if !owners.isEmpty, owners.allSatisfy({ $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
                        add(file)
                    }
                }
            }
        }

        // PrivilegedHelperTools by bundle prefix
        let helpersDir = sysLib.appendingPathComponent("PrivilegedHelperTools", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: helpersDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for file in files where file.lastPathComponent == bundleID || file.lastPathComponent.hasPrefix("\(bundleID).") {
                add(file)
            }
        }

        // /Users/Shared product folders (skipped if a family sibling survives or name is generic)
        if !familySiblingExists, !DataDirScanner.isCommonAppName(appName), appName.count >= 5 {
            if let sharedEntries = try? fm.contentsOfDirectory(at: env.sharedUsersRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                let lowerVariants = [appName, noSpace, hyphen, underscore].map { $0.lowercased() }
                for entry in sharedEntries {
                    let lower = entry.lastPathComponent.lowercased()
                    if lowerVariants.contains(where: { lower == $0 || lower.hasPrefix($0 + " ") || lower.hasPrefix($0 + "-") || lower.hasPrefix($0 + "_") || lower.hasPrefix($0 + ".") }) {
                        hits.append(RawHit(url: entry, kind: entryKind(at: entry) ?? .directory, category: .systemLevel, isSystem: true, rootForCapture: env.sharedUsersRoot))
                    }
                }
            }
        }

        // /Library/Logs/DiagnosticReports
        hits.append(contentsOf: discoverDiagnosticReports(
            in: sysLib.appendingPathComponent("Logs/DiagnosticReports", isDirectory: true),
            identity: identity,
            isSystem: true,
            rootForCapture: sysLib
        ))

        // Package receipts (*.bom / *.plist) — read-only allowlisted hits
        if DataDirScanner.isValidReverseDNSBundleID(bundleID),
           let receiptEntries = try? fm.contentsOfDirectory(at: env.receiptsRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            var boms: [URL] = []
            for entry in receiptEntries {
                let name = entry.lastPathComponent
                if name == "\(bundleID).bom" || name == "\(bundleID).plist" || name.hasPrefix("\(bundleID).") {
                    hits.append(RawHit(url: entry, kind: entryKind(at: entry) ?? .regularFile, category: .systemLevel, isSystem: true, rootForCapture: env.receiptsRoot))
                    if entry.pathExtension.lowercased() == "bom" { boms.append(entry) }
                }
            }
            for bom in boms {
                if let res = try? await env.runner.run(executable: "/usr/bin/lsbom", arguments: ["-f", "-s", bom.path], timeout: 10),
                   res.status == 0, !res.timedOut {
                    for line in res.stdoutText.split(whereSeparator: \.isNewline) {
                        var cleaned = String(line)
                        if cleaned.hasPrefix(".") { cleaned.removeFirst() }
                        if !cleaned.hasPrefix("/") { cleaned = "/" + cleaned }
                        guard !cleaned.contains(".."),
                              AppRemnantRules.isReceiptAllowlisted(path: cleaned, bundleID: bundleID) else { continue }
                        let targetURL = URL(fileURLWithPath: cleaned)
                        if let kind = entryKind(at: targetURL) {
                            hits.append(RawHit(url: targetURL, kind: kind, category: .systemLevel, isSystem: true, rootForCapture: sysLib))
                        }
                    }
                }
            }
        }

        return hits
    }

    // MARK: - Candidate Construction & AppPorts Ledger Reconciliation

    private func buildCandidate(
        from hit: RawHit,
        identity: AppRemnantIdentity,
        inspection: ContainerMountStore.Inspection?,
        activeAppTransfers: [AppTransferRecord],
        mountedVolumesByID: inout [String: ContainerMountRecord]
    ) -> AppRemnantCandidate? {
        let stdPath = hit.url.standardizedFileURL.path

        if hit.isSystem {
            return AppRemnantCandidate(
                id: stdPath,
                url: hit.url.standardizedFileURL,
                ownerBundleIdentifier: identity.bundleIdentifier,
                itemKind: mapItemKind(hit.kind),
                category: .systemLevel,
                section: .systemReadOnly,
                detailNote: hit.note ?? "只读展示，不弹管理员密码".localized,
                sizeBytes: nil,
                selectionPolicy: .readOnlySystem,
                action: .none
            )
        }

        // Check active transfers in AppTransferStore
        let overlapsAppTransfer = activeAppTransfers.contains { record in
            let paths = [record.sourcePath, record.destinationPath, record.stagePath, record.activeDestinationPath]
            return paths.contains { DataPathTopology.overlaps(DataPathTopology.relationship(stdPath, $0)) }
        }
        if overlapsAppTransfer {
            return blockedCandidate(hit: hit, identity: identity, reason: "存在未完成的迁移任务".localized)
        }

        // Check mounts, incomplete data transfers, and pending cleanups
        if let inspection {
            let overlappingMounts = inspection.mounts.filter {
                DataPathTopology.overlaps(DataPathTopology.relationship(stdPath, $0.mountPointPath))
            }
            if !overlappingMounts.isEmpty {
                for mount in overlappingMounts { mountedVolumesByID[mount.id] = mount }
                return blockedCandidate(
                    hit: hit,
                    identity: identity,
                    reason: "包含 AppPorts 挂载数据卷，请在总览「遗留数据卷」中单独处理".localized,
                    itemKind: .managedMount
                )
            }

            let overlapsTransfer = inspection.transfers.contains { transfer in
                !transfer.isDataSwitchComplete && DataPathTopology.overlaps(DataPathTopology.relationship(stdPath, transfer.originalPath))
            }
            let overlapsCleanup = inspection.cleanups.contains { cleanup in
                DataPathTopology.overlaps(DataPathTopology.relationship(stdPath, cleanup.localPath))
                    || DataPathTopology.overlaps(DataPathTopology.relationship(stdPath, cleanup.mountRecord.mountPointPath))
            }
            let overlapsMaterial = inspection.preservedMaterials.contains { material in
                DataPathTopology.overlaps(DataPathTopology.relationship(stdPath, material.originalPath))
            }
            if overlapsTransfer || overlapsCleanup || overlapsMaterial {
                return blockedCandidate(hit: hit, identity: identity, reason: "存在未完成的数据迁移或保留副本".localized)
            }

            // Managed symlink? Pair local link + real external target for coordinated Trash disposal.
            if hit.kind == .symbolicLink,
               let managed = inspection.managedLinks.first(where: {
                   DataPathTopology.relationship(stdPath, $0.originalPath) == .same
               }) {
                return buildManagedLinkCandidate(hit: hit, identity: identity, managed: managed)
            }
        }

        // Unindexed symlink carrying AppPorts metadata plist?
        if hit.kind == .symbolicLink,
           let rawTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: hit.url.path) {
            let dest = URL(fileURLWithPath: rawTarget, relativeTo: hit.url.deletingLastPathComponent()).standardizedFileURL
            if hasAppPortsMetadataMarker(at: dest, expectedLocalPath: stdPath) {
                return buildUnindexedManagedLinkCandidate(hit: hit, identity: identity, externalURL: dest)
            }
        }

        // Capture LocalTrashTarget binding exact kind, ancestry, inode, and optional digest.
        guard let target = try? LocalTrashTarget.capture(
            hit.url,
            under: hit.rootForCapture,
            expectedKind: hit.kind,
            requireContentDigest: hit.requireDigest
        ) else {
            return nil
        }

        let isSharedCLI = AppRemnantRules.isIndependentCLIDotPath(hit.url, homeDir: env.homeDir)
        let isHoldback = hit.forceHoldback || isSharedCLI || AppRemnantRules.isHoldbackPersonalPath(hit.url, homeDir: env.homeDir)
        let detailNote = isSharedCLI
            ? "可能与同名终端 CLI 共用，按需手动勾选".localized
            : hit.note
        let isPreselected: Bool
        if isHoldback {
            isPreselected = false
        } else if hit.verifiedOwnOwnership {
            isPreselected = true
        } else if AppRemnantRules.isDisposableCacheOrLog(hit.url, homeDir: env.homeDir) {
            isPreselected = true
        } else if AppRemnantRules.isOwnIdentifierData(
            hit.url,
            bundleID: identity.bundleIdentifier,
            embeddedBundleIDs: identity.embeddedBundleIdentifiers,
            homeDir: env.homeDir
        ) {
            isPreselected = true
        } else {
            isPreselected = false
        }

        let action: AppRemnantCandidate.ExecutionAction
        if hit.category == .launchAgent {
            action = .unloadAndTrashLaunchAgent(target, label: hit.launchAgentLabel)
        } else {
            action = .trashLocal(target)
        }

        return AppRemnantCandidate(
            id: stdPath,
            url: target.url,
            ownerBundleIdentifier: identity.bundleIdentifier,
            itemKind: mapItemKind(hit.kind),
            category: hit.category,
            section: isPreselected ? .safeAuto : .personalHoldback,
            detailNote: detailNote,
            sizeBytes: nil,
            selectionPolicy: isPreselected ? .preselected : .unselectedHoldback,
            action: action
        )
    }

    private func buildManagedLinkCandidate(
        hit: RawHit,
        identity: AppRemnantIdentity,
        managed: ManagedDataLinkRecord
    ) -> AppRemnantCandidate? {
        let externalURL = URL(fileURLWithPath: managed.destinationPath).standardizedFileURL
        guard let localTarget = try? LocalTrashTarget.capture(hit.url, under: env.homeDir, expectedKind: .symbolicLink) else {
            return nil
        }
        let externalRoot = externalURL.deletingLastPathComponent()
        guard let extTarget = try? ExternalTrashTarget.capture(externalURL, under: externalRoot) else {
            return blockedCandidate(
                hit: hit,
                identity: identity,
                reason: "受管外置目标当前离线或已变更，暂不联动清理".localized,
                itemKind: .managedLink
            )
        }
        return AppRemnantCandidate(
            id: hit.url.standardizedFileURL.path,
            url: localTarget.url,
            ownerBundleIdentifier: identity.bundleIdentifier,
            itemKind: .managedLink,
            category: hit.category,
            section: .managedExternal,
            detailNote: "受管软链，本地入口与外置目录同步移入废纸篓".localized,
            sizeBytes: nil,
            selectionPolicy: .unselectedHoldback,
            action: .trashManagedLinkAndExternal(localLink: localTarget, externalTarget: extTarget, record: managed)
        )
    }

    private func buildUnindexedManagedLinkCandidate(
        hit: RawHit,
        identity: AppRemnantIdentity,
        externalURL: URL
    ) -> AppRemnantCandidate? {
        guard let localTarget = try? LocalTrashTarget.capture(hit.url, under: env.homeDir, expectedKind: .symbolicLink),
              let extTarget = try? ExternalTrashTarget.capture(externalURL, under: externalURL.deletingLastPathComponent()) else {
            return nil
        }
        return AppRemnantCandidate(
            id: hit.url.standardizedFileURL.path,
            url: localTarget.url,
            ownerBundleIdentifier: identity.bundleIdentifier,
            itemKind: .managedLink,
            category: hit.category,
            section: .managedExternal,
            detailNote: "受管软链，本地入口与外置目录同步移入废纸篓".localized,
            sizeBytes: nil,
            selectionPolicy: .unselectedHoldback,
            action: .trashManagedLinkAndExternal(localLink: localTarget, externalTarget: extTarget, record: nil)
        )
    }

    private func blockedCandidate(
        hit: RawHit,
        identity: AppRemnantIdentity,
        reason: String,
        itemKind: AppRemnantCandidate.ItemKind? = nil
    ) -> AppRemnantCandidate {
        AppRemnantCandidate(
            id: hit.url.standardizedFileURL.path,
            url: hit.url.standardizedFileURL,
            ownerBundleIdentifier: identity.bundleIdentifier,
            itemKind: itemKind ?? mapItemKind(hit.kind),
            category: hit.category,
            section: .managedExternal,
            detailNote: reason,
            sizeBytes: nil,
            selectionPolicy: .blocked(reason),
            action: .none
        )
    }

    private func hasAppPortsMetadataMarker(at directory: URL, expectedLocalPath: String) -> Bool {
        let marker = directory.appendingPathComponent(".appports-link-metadata.plist")
        guard let data = readBoundedRegularFile(at: marker, maxBytes: 64 * 1024),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              (plist["managedBy"] as? String) == "com.shimoko.AppPorts",
              let sourcePath = plist["sourcePath"] as? String else { return false }
        return URL(fileURLWithPath: sourcePath).standardizedFileURL.path == expectedLocalPath
    }

    // MARK: - Deduplication, Sizing & Helpers

    private func isFamilySharedLeaf(_ url: URL, sharedLeaves: Set<String>) -> Bool {
        var leaf = url.lastPathComponent
        for suffix in [".plist", ".savedState", ".binarycookies"] where leaf.lowercased().hasSuffix(suffix.lowercased()) {
            leaf = String(leaf.dropLast(suffix.count))
            break
        }
        return sharedLeaves.contains(leaf.lowercased())
    }

    private func collapseNestedLocalCandidates(_ candidates: [AppRemnantCandidate]) -> [AppRemnantCandidate] {
        let eligibleAncestors = candidates.filter {
            ($0.section == .safeAuto || $0.section == .personalHoldback)
                && $0.selectionPolicy.isSelectable
                && $0.itemKind == .directory
        }.map { $0.id }

        return candidates.filter { candidate in
            if candidate.section == .systemReadOnly || candidate.section == .managedExternal { return true }
            return !eligibleAncestors.contains { ancestor in
                ancestor != candidate.id && candidate.id.hasPrefix(ancestor + "/")
            }
        }
    }

    private func measureSizes(for candidates: [AppRemnantCandidate]) -> [AppRemnantCandidate] {
        candidates.map { candidate in
            var copy = candidate
            switch candidate.action {
            case .trashManagedLinkAndExternal(_, let extTarget, _):
                copy.sizeBytes = measureEntryBytes(at: extTarget.url, kind: .directory)
            case .trashLocal(let target), .unloadAndTrashLaunchAgent(let target, _):
                copy.sizeBytes = measureEntryBytes(at: target.url, kind: target.kind)
            case .none:
                if candidate.itemKind == .regularFile {
                    copy.sizeBytes = measureEntryBytes(at: candidate.url, kind: .regularFile)
                } else if candidate.itemKind == .directory {
                    copy.sizeBytes = measureEntryBytes(at: candidate.url, kind: .directory)
                }
            case .mountedVolumeNotice:
                copy.sizeBytes = nil
            }
            return copy
        }
    }

    private func measureEntryBytes(at url: URL, kind: LocalTrashTarget.EntryKind) -> Int64? {
        switch kind {
        case .regularFile:
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            return max(0, info.st_size)
        case .symbolicLink:
            return 0
        case .directory:
            let result = measureDirectorySize(at: url, useCache: false, allowWriteToCache: false)
            return result.bytes
        }
    }

    private func sortCandidates(_ candidates: [AppRemnantCandidate]) -> [AppRemnantCandidate] {
        let sectionRank: (AppRemnantCandidate.Section) -> Int = {
            switch $0 {
            case .safeAuto: return 0
            case .personalHoldback: return 1
            case .managedExternal: return 2
            case .systemReadOnly: return 3
            }
        }
        return candidates.sorted { lhs, rhs in
            let sr1 = sectionRank(lhs.section)
            let sr2 = sectionRank(rhs.section)
            if sr1 != sr2 { return sr1 < sr2 }
            let sb1 = lhs.sizeBytes ?? -1
            let sb2 = rhs.sizeBytes ?? -1
            if sb1 != sb2 { return sb1 > sb2 }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    private func mapItemKind(_ kind: LocalTrashTarget.EntryKind) -> AppRemnantCandidate.ItemKind {
        switch kind {
        case .directory: return .directory
        case .regularFile: return .regularFile
        case .symbolicLink: return .symlink
        }
    }

    private func filesystemIdentity(at url: URL) -> DataPathIdentity? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_ino != 0 else { return nil }
        return DataPathIdentity(
            device: UInt64(UInt32(bitPattern: info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private func resolveOnDiskLeafCase(for url: URL, identity: DataPathIdentity) -> URL {
        let parent = url.deletingLastPathComponent()
        let targetLower = url.lastPathComponent.lowercased()
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: parent.path) else {
            return url
        }
        for name in entries where name.lowercased() == targetLower {
            let candidate = parent.appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
            if filesystemIdentity(at: candidate) == identity {
                return candidate
            }
        }
        return url
    }

    private func entryKind(at url: URL) -> LocalTrashTarget.EntryKind? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFREG: return .regularFile
        case S_IFLNK: return .symbolicLink
        default: return nil
        }
    }

    private func entryExists(_ url: URL, expectedKind: LocalTrashTarget.EntryKind) -> Bool {
        entryKind(at: url) == expectedKind
    }

    private func readBoundedRegularFile(at url: URL, maxBytes: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= maxBytes else { return nil }
        return try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: maxBytes)
    }
}
