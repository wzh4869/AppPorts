import CoreServices
import Foundation

extension AppScanner {
    /// 应用列表排序
    ///
    /// 排序规则：
    /// 1. "已链接" 应用优先显示
    /// 2. 相同状态的应用按名称字母顺序排序
    ///
    /// - Parameter apps: 待排序的应用列表
    /// - Returns: 排序后的应用列表
    func sortApps(_ apps: [AppItem]) -> [AppItem] {
         return apps.sorted { app1, app2 in
            let isApp1Linked = (app1.status == AppStatus.linked)
            let isApp2Linked = (app2.status == AppStatus.linked)
            
            // "已链接" 状态优先
            if isApp1Linked && !isApp2Linked { return true }
            if !isApp1Linked && isApp2Linked { return false }
            
            // 同状态按名称排序
            return app1.displayName < app2.displayName
        }
    }

    func inspectedFrameworks(at url: URL) -> AppUpdateInspection.Frameworks {
        let (electron, sparkle) = detectElectronAndSparkle(at: url)
        let needsLock = sparkle || (electron && hasElectronUpdater(at: url))
        return AppUpdateInspection.Frameworks(electron: electron, sparkle: sparkle,
            selfUpdater: needsLock || hasCustomUpdater(at: url), needsLock: needsLock)
    }

    func inspectUpdate(for app: inout AppItem, bundleURL: URL, localEntry: URL?, checkFrameworks: Bool) {
        guard !app.isFolder else { return }
        guard case .success(let identity) = AppIdentityResolver.resolve(at: bundleURL) else {
            if checkFrameworks { inspectedFrameworks(at: bundleURL).apply(to: &app) }
            return
        }
        if let item = MDItemCreateWithURL(nil, identity.realAppURL as CFURL) {
            app.lastUsedDate = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        }
        let info = try? SignatureSnapshot.info(at: identity.realAppURL)
        let key = AppUpdateInspection.Key(identity, info: info)
        let previous = cachedUpdates?[app.id]
        let hit = previous?.key == key ? previous : nil
        let mechanism = hit?.mechanism ?? AppUpdateRoute.detectMechanism(identity)
        var frameworks = hit?.frameworks
        if checkFrameworks {
            // Portal bundles have their own frameworks, independent of the version of their target.
            if bundleURL.resolvingSymlinksInPath() == identity.realAppURL {
                frameworks = frameworks ?? inspectedFrameworks(at: bundleURL)
                frameworks?.apply(to: &app)
            } else {
                inspectedFrameworks(at: bundleURL).apply(to: &app)
            }
        }
        AppUpdateInspection.apply(mechanism, to: &app, identity: identity, info: info,
                                  bundleURL: bundleURL, localEntry: localEntry)
        if cachedUpdates != nil, let key {
            let record = AppUpdateInspection(key: key, mechanism: mechanism, frameworks: frameworks,
                localEntry: localEntry, isAppStoreApp: app.isAppStoreApp, isIOSApp: app.isIOSApp, isSystemApp: app.isSystemApp)
            cachedUpdates?[app.id] = record
            app.updateInspection = record
        }
    }

    func makeCandidate(for app: AppItem, bundleURL: URL, priority: Int,
                               localEntry: URL? = nil, checkFrameworks: Bool = false) -> ScanCandidate {
        var app = app
        inspectUpdate(for: &app, bundleURL: bundleURL, localEntry: localEntry, checkFrameworks: checkFrameworks)
        return ScanCandidate(
            app: app,
            dedupeKey: dedupeKey(for: bundleURL, fallbackName: app.displayName),
            priority: priority
        )
    }

    /// Keep the same winner for intermediate batches and the final list.
    struct ScanCandidates {
        let grouping: ExternalGrouping
        let onProgress: (([String: AppItem]) -> Void)?
        private var selected: [String: ScanCandidate] = [:]
        private var orderedKeys: [String] = []
        private var changed: [String: AppItem] = [:]
        private var nextPublication: TimeInterval = 0

        init(grouping: ExternalGrouping, onProgress: (([String: AppItem]) -> Void)?) {
            self.grouping = grouping
            self.onProgress = onProgress
        }

        mutating func append(_ candidate: ScanCandidate) {
            let key = grouping == .filePath ? candidate.app.id : candidate.dedupeKey
            if let existing = selected[key] {
                guard AppScanner.shouldReplace(existing: existing, with: candidate) else { return }
            } else {
                orderedKeys.append(key)
            }
            selected[key] = candidate
            guard onProgress != nil else { return }
            changed[key] = candidate.app
            let now = ProcessInfo.processInfo.systemUptime
            if now >= nextPublication {
                publish()
                nextPublication = now + 0.15
            }
        }

        mutating func finish() -> [AppItem] {
            publish()
            return orderedKeys.compactMap { selected[$0]?.app }
        }

        private mutating func publish() {
            guard let onProgress, !changed.isEmpty else { return }
            onProgress(changed)
            changed.removeAll(keepingCapacity: true)
        }
    }

    static func shouldReplace(existing: ScanCandidate, with candidate: ScanCandidate) -> Bool {
        let existingStatusRank = statusRank(for: existing.app.status)
        let candidateStatusRank = statusRank(for: candidate.app.status)

        if candidateStatusRank != existingStatusRank {
            return candidateStatusRank > existingStatusRank
        }

        return candidate.priority > existing.priority
    }

    static func statusRank(for status: String) -> Int {
        switch status {
        case AppStatus.linked:
            return 3
        case AppStatus.partialLinked:
            return 2
        case AppStatus.pendingMoveOut:
            return 2
        default:
            return 1
        }
    }

    func dedupeKey(for bundleURL: URL, fallbackName: String) -> String {
        if let bundleID = readBundleIdentifier(from: bundleURL), !bundleID.isEmpty {
            return "bundle:\(bundleID.lowercased())"
        }

        let normalized = normalizedAppName(fallbackName)
        return "name:\(normalized)"
    }

    func normalizedAppName(_ name: String) -> String {
        name
            .replacingOccurrences(of: ".app", with: "", options: [.caseInsensitive])
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
    }

    func readBundleIdentifier(from appURL: URL) -> String? {
        readInfoPlist(for: appURL)?["CFBundleIdentifier"] as? String
    }

    func readBundleVersion(from appURL: URL) -> String? {
        readInfoPlist(for: appURL)?["CFBundleShortVersionString"] as? String
    }

}
