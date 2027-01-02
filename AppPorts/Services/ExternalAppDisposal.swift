import AppKit
import Darwin
import Foundation

/// A scan status selects a candidate. Only a fresh check of the actual bundles,
/// portals and pending operations can authorize moving it to the Trash.
struct ExternalAppDisposal: Sendable {
    private struct BundleSnapshot: Equatable, Sendable {
        let identity: DataPathIdentity
        let identifier: String
    }

    private struct LocalPortalBinding: Sendable {
        let target: LocalTrashTarget
        let isFolderMirror: Bool
    }

    private enum Subject: Sendable {
        case unlinkedExternal(target: ExternalTrashTarget, library: URL)
        case linkedApp(target: ExternalTrashTarget, library: URL, portals: [LocalPortalBinding])
        case localApp(target: LocalTrashTarget)
    }

    private let app: AppItem
    private let subject: Subject
    private let localRoots: [URL]
    private let bundles: [URL: BundleSnapshot]

    private var primaryURL: URL {
        switch subject {
        case .unlinkedExternal(let target, _), .linkedApp(let target, _, _):
            return target.url
        case .localApp(let target):
            return target.url
        }
    }

    private var externalLibraryURL: URL? {
        switch subject {
        case .unlinkedExternal(_, let library), .linkedApp(_, let library, _):
            return library
        case .localApp:
            return nil
        }
    }

    var localPortalURLs: [URL] {
        switch subject {
        case .linkedApp(_, _, let portals):
            return portals.map(\.target.url)
        case .unlinkedExternal, .localApp:
            return []
        }
    }

    var disposalKind: AppDisposalKind {
        switch subject {
        case .unlinkedExternal:
            return .unlinkedExternal
        case .linkedApp(_, _, let portals):
            return .linkedApp(localPortalURLs: portals.map(\.target.url))
        case .localApp:
            return .localApp
        }
    }

    private static func normalizedLocalRoots(localApps: URL, additionalLocalApps: [URL]) -> [URL] {
        var roots = [localApps] + additionalLocalApps
        if localApps.path == "/Applications" {
            roots.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"))
        }
        return roots
    }

    private static func validateExternalRoot(for app: AppItem, library: URL) throws -> URL {
        let parent = app.path.deletingLastPathComponent().standardizedFileURL
        if app.isMASExternal {
            // The App Store can use a sibling Applications directory on the same volume.
            guard AppMigrationService.isMASExternalInstallSupported,
                  parent.path == AppMigrationService.masApplicationsURL(for: library).path,
                  try DataPathIdentity.capture(parent).device == DataPathIdentity.capture(library).device
            else { throw ExternalDisposalError.unsafeTarget }
            return parent
        }
        let allowed = [library, AppSearchExclusionService.library(in: library), library.appendingPathComponent("Applications")]
        guard allowed.contains(where: { $0.standardizedFileURL.path == parent.path }) else {
            throw ExternalDisposalError.unsafeTarget
        }
        return library
    }

    /// Resolves the owning external library root for a linked app target.
    ///
    /// `ExternalDriveRegistry` deduplicates drives per physical volume, so switching the active
    /// library directory on a volume (e.g. `/Volumes/hano` → `/Volumes/hano/appdisks`) replaces the
    /// previous path in the registry even while existing portals still point to bundles in the old
    /// location on that same mounted volume.
    static func resolveOwningLibrary(
        for app: AppItem,
        activeDrive: URL?,
        registeredDrives: [URL],
        volumeRootResolver: (URL) -> URL? = { url in
            ExternalDriveRegistry.externalVolumeRoot(from: url.path)
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
    ) -> URL? {
        let candidates = ([activeDrive].compactMap { $0 }) + registeredDrives
        let parentURL = app.path.deletingLastPathComponent().standardizedFileURL
        let parentPath = parentURL.path

        func matchesLibrary(_ drive: URL) -> Bool {
            let stdDrive = drive.standardizedFileURL
            let allowed = [
                stdDrive.path,
                AppSearchExclusionService.library(in: stdDrive).standardizedFileURL.path,
                stdDrive.appendingPathComponent("Applications").standardizedFileURL.path
            ]
            if allowed.contains(parentPath) {
                return true
            }
            if app.isMASExternal,
               AppMigrationService.isMASExternalInstallSupported,
               parentPath == AppMigrationService.masApplicationsURL(for: stdDrive).standardizedFileURL.path {
                return true
            }
            return false
        }

        // 1. Direct match against active or registered library directories.
        for drive in candidates where matchesLibrary(drive) {
            return drive.standardizedFileURL
        }

        // 2. Same-volume fallback for legacy locations (volume root or a legacy `AppPorts.noindex`
        // library directory) on the exact same mounted physical volume as a registered drive.
        guard let appVolumeRoot = volumeRootResolver(parentURL)?.standardizedFileURL,
              let parentDevice = directoryDevice(at: parentURL) else {
            return nil
        }
        let hasSameVolumeDrive = candidates.contains { drive in
            let stdDrive = drive.standardizedFileURL
            guard volumeRootResolver(stdDrive)?.standardizedFileURL.path == appVolumeRoot.path,
                  let driveDevice = directoryDevice(at: stdDrive) else {
                return false
            }
            return driveDevice == parentDevice
        }
        guard hasSameVolumeDrive else {
            return nil
        }

        if matchesLibrary(appVolumeRoot),
           directoryDevice(at: appVolumeRoot) == parentDevice {
            return appVolumeRoot
        }

        if parentURL.lastPathComponent == AppSearchExclusionService.libraryName {
            let legacyLibrary = parentURL.deletingLastPathComponent().standardizedFileURL
            let volumePrefix = appVolumeRoot.path.hasSuffix("/") ? appVolumeRoot.path : appVolumeRoot.path + "/"
            if legacyLibrary.path.hasPrefix(volumePrefix),
               directoryDevice(at: legacyLibrary) == parentDevice {
                return legacyLibrary
            }
        }

        return nil
    }

    private static func directoryDevice(at url: URL) -> UInt64? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return UInt64(UInt32(bitPattern: info.st_dev))
    }

    static func prepare(_ app: AppItem, library: URL, localApps: URL,
                        additionalLocalApps: [URL] = []) throws -> Self {
        let localRoots = normalizedLocalRoots(localApps: localApps, additionalLocalApps: additionalLocalApps)
        guard app.status == AppStatus.unlinked, !app.isRunning, !app.isSystemApp,
              app.path.lastPathComponent == app.name, !app.name.hasPrefix("."),
              !localRoots.contains(where: { DataPathTopology.overlaps(DataPathTopology.relationship($0.path, app.path.path)) })
        else { throw ExternalDisposalError.unsafeTarget }

        let root = try validateExternalRoot(for: app, library: library)
        let target = try ExternalTrashTarget.capture(app.path, under: root)
        let plan = Self(
            app: app,
            subject: .unlinkedExternal(target: target, library: library),
            localRoots: localRoots,
            bundles: try inspectBundles(app)
        )
        try plan.requireUnlinked()
        return plan
    }

    static func prepareLinked(
        _ app: AppItem,
        library: URL,
        localApps: URL,
        additionalLocalApps: [URL] = [],
        searchStore: AppSearchRecordStore = .shared
    ) throws -> Self {
        let localRoots = normalizedLocalRoots(localApps: localApps, additionalLocalApps: additionalLocalApps)
        guard !app.isFolder, !app.isRunning, !app.isSystemApp,
              app.bodyMigrationPolicy != .localOnly,
              app.path.lastPathComponent == app.name, !app.name.hasPrefix("."),
              !localRoots.contains(where: { DataPathTopology.overlaps(DataPathTopology.relationship($0.path, app.path.path)) })
        else { throw ExternalDisposalError.unsafeTarget }

        let root = try validateExternalRoot(for: app, library: library)
        let target = try ExternalTrashTarget.capture(app.path, under: root)
        let bundles = try inspectBundles(app)
        let remembered = (try? searchStore.records())?.filter {
            DataPathTopology.overlaps(DataPathTopology.relationship(target.url.path, $0.externalPath))
        } ?? []
        let portals = try discoverBoundPortals(
            externalURL: target.url,
            app: app,
            localRoots: localRoots,
            remembered: remembered
        )
        guard !portals.isEmpty else { throw ExternalDisposalError.unsafeTarget }
        return Self(
            app: app,
            subject: .linkedApp(target: target, library: library, portals: portals),
            localRoots: localRoots,
            bundles: bundles
        )
    }

    static func prepareLocal(
        _ app: AppItem,
        localApps: URL,
        additionalLocalApps: [URL] = []
    ) throws -> Self {
        let localRoots = normalizedLocalRoots(localApps: localApps, additionalLocalApps: additionalLocalApps)
        guard app.status == AppStatus.local || app.status == AppStatus.pendingMoveOut,
              !app.isFolder, !app.isRunning, !app.isSystemApp,
              app.bodyMigrationPolicy != .localOnly,
              !app.path.standardizedFileURL.path.hasPrefix("/System/"),
              app.path.lastPathComponent == app.name, !app.name.hasPrefix("."),
              !AppMigrationService().isManagedPortal(at: app.path)
        else { throw ExternalDisposalError.unsafeTarget }

        guard let enclosingRoot = localRoots.first(where: { root in
            let rootPath = root.standardizedFileURL.path
            let appPath = app.path.standardizedFileURL.path
            return appPath.hasPrefix(rootPath + "/")
        }) else { throw ExternalDisposalError.unsafeTarget }

        let target = try LocalTrashTarget.capture(app.path, under: enclosingRoot, expectedKind: .directory)
        let bundles = try inspectBundles(app)
        return Self(
            app: app,
            subject: .localApp(target: target),
            localRoots: localRoots,
            bundles: bundles
        )
    }

    static func prepareWithRemnants(
        _ app: AppItem,
        library: URL,
        localApps: URL,
        additionalLocalApps: [URL] = [],
        externalApps: [AppItem] = [],
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        mountStore: ContainerMountStore = .shared,
        transferStore: AppTransferStore = .shared,
        measureSizes: Bool = true
    ) async throws -> ExternalAppDisposalPlan {
        let disposal = try prepare(app, library: library, localApps: localApps, additionalLocalApps: additionalLocalApps)
        let env = AppRemnantScanner.Environment.live(
            homeDir: homeDir,
            localAppsRoots: [localApps] + additionalLocalApps,
            externalLibraryRoot: library,
            externalApps: externalApps,
            mountStore: mountStore,
            transferStore: transferStore,
            measureSizes: measureSizes
        )
        return await AppRemnantScanner(environment: env).scan(for: app, externalDisposal: disposal)
    }

    static func prepareLinkedWithRemnants(
        _ app: AppItem,
        library: URL,
        localApps: URL,
        additionalLocalApps: [URL] = [],
        externalApps: [AppItem] = [],
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        mountStore: ContainerMountStore = .shared,
        transferStore: AppTransferStore = .shared,
        searchStore: AppSearchRecordStore = .shared,
        measureSizes: Bool = true
    ) async throws -> ExternalAppDisposalPlan {
        let disposal = try prepareLinked(
            app,
            library: library,
            localApps: localApps,
            additionalLocalApps: additionalLocalApps,
            searchStore: searchStore
        )
        let env = AppRemnantScanner.Environment.live(
            homeDir: homeDir,
            localAppsRoots: [localApps] + additionalLocalApps,
            externalLibraryRoot: library,
            externalApps: externalApps,
            mountStore: mountStore,
            transferStore: transferStore,
            measureSizes: measureSizes
        )
        return await AppRemnantScanner(environment: env).scan(for: app, externalDisposal: disposal)
    }

    static func prepareLocalWithRemnants(
        _ app: AppItem,
        localApps: URL,
        additionalLocalApps: [URL] = [],
        externalLibraryRoot: URL? = nil,
        externalApps: [AppItem] = [],
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        mountStore: ContainerMountStore = .shared,
        transferStore: AppTransferStore = .shared,
        measureSizes: Bool = true
    ) async throws -> ExternalAppDisposalPlan {
        let disposal = try prepareLocal(app, localApps: localApps, additionalLocalApps: additionalLocalApps)
        let env = AppRemnantScanner.Environment.live(
            homeDir: homeDir,
            localAppsRoots: [localApps] + additionalLocalApps,
            externalLibraryRoot: externalLibraryRoot,
            externalApps: externalApps,
            mountStore: mountStore,
            transferStore: transferStore,
            measureSizes: measureSizes
        )
        return await AppRemnantScanner(environment: env).scan(for: app, externalDisposal: disposal)
    }

    func execute(store: AppTransferStore = .shared, mountStore: ContainerMountStore = .shared,
                 searchStore: AppSearchRecordStore = .shared,
                 signatureStore: SignatureOperationStore = .init(backupDirectoryURL: CodeSigner.defaultBackupDirectoryURL),
                 runningApplications: () -> [AppRunningState.RunningApplication] = {
                     NSWorkspace.shared.runningApplications.map {
                         .init(bundleURL: $0.bundleURL, bundleIdentifier: $0.bundleIdentifier)
                     }
                 }, trash: (ExternalTrashTarget) throws -> Void = { _ = try $0.trash() }) async throws {
        _ = try await executeInternal(
            selectedCandidates: [],
            plan: nil,
            store: store,
            mountStore: mountStore,
            searchStore: searchStore,
            signatureStore: signatureStore,
            homeDir: FileManager.default.homeDirectoryForCurrentUser,
            additionalLocalApps: [],
            externalApps: [],
            workspaceLookup: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
            runner: ProcessCommandRunner(),
            runningApplications: runningApplications,
            checkWriters: nil,
            checkWritePermission: nil,
            unloadLaunchAgent: nil,
            homebrewRouting: HomebrewCaskRouting.system,
            trashExternal: trash,
            trashLocal: { _ = try $0.trash() },
            onProgress: nil
        )
    }

    /// Executes coordinated Trash disposal of the app bundle, bound local portals (for linked apps),
    /// and user-selected local/managed remnants inside one lock scope.
    func execute(
        selectedCandidateIDs: Set<String>,
        plan: ExternalAppDisposalPlan,
        store: AppTransferStore = .shared,
        mountStore: ContainerMountStore = .shared,
        searchStore: AppSearchRecordStore = .shared,
        signatureStore: SignatureOperationStore = .init(backupDirectoryURL: CodeSigner.defaultBackupDirectoryURL),
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        additionalLocalApps: [URL] = [],
        externalApps: [AppItem] = [],
        workspaceLookup: @escaping @Sendable (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
        runner: any ShellCommandRunning = ProcessCommandRunner(),
        runningApplications: () -> [AppRunningState.RunningApplication] = {
            NSWorkspace.shared.runningApplications.map {
                .init(bundleURL: $0.bundleURL, bundleIdentifier: $0.bundleIdentifier)
            }
        },
        checkWriters: (@Sendable (URL) async throws -> Void)? = nil,
        checkWritePermission: ((URL) throws -> Void)? = nil,
        unloadLaunchAgent: (@Sendable (String?, URL) async -> Bool)? = nil,
        homebrewRouting: HomebrewCaskRouting? = HomebrewCaskRouting.system,
        trashExternal: (ExternalTrashTarget) throws -> Void = { _ = try $0.trash() },
        trashLocal: (LocalTrashTarget) throws -> Void = { _ = try $0.trash() },
        onProgress: (@Sendable (ExternalAppDisposalProgress) -> Void)? = nil
    ) async throws -> ExternalAppDisposalReport {
        let selectedCandidates = plan.selectableCandidates.filter { selectedCandidateIDs.contains($0.id) }
        return try await executeInternal(
            selectedCandidates: selectedCandidates,
            plan: plan,
            store: store,
            mountStore: mountStore,
            searchStore: searchStore,
            signatureStore: signatureStore,
            homeDir: homeDir,
            additionalLocalApps: additionalLocalApps,
            externalApps: externalApps,
            workspaceLookup: workspaceLookup,
            runner: runner,
            runningApplications: runningApplications,
            checkWriters: checkWriters,
            checkWritePermission: checkWritePermission,
            unloadLaunchAgent: unloadLaunchAgent,
            homebrewRouting: homebrewRouting,
            trashExternal: trashExternal,
            trashLocal: trashLocal,
            onProgress: onProgress
        )
    }

    private func executeInternal(
        selectedCandidates: [AppRemnantCandidate],
        plan: ExternalAppDisposalPlan?,
        store: AppTransferStore,
        mountStore: ContainerMountStore,
        searchStore: AppSearchRecordStore,
        signatureStore: SignatureOperationStore,
        homeDir: URL,
        additionalLocalApps: [URL],
        externalApps: [AppItem],
        workspaceLookup: @escaping @Sendable (String) -> URL?,
        runner: any ShellCommandRunning,
        runningApplications: () -> [AppRunningState.RunningApplication],
        checkWriters: (@Sendable (URL) async throws -> Void)?,
        checkWritePermission: ((URL) throws -> Void)?,
        unloadLaunchAgent: (@Sendable (String?, URL) async -> Bool)?,
        homebrewRouting: HomebrewCaskRouting?,
        trashExternal: (ExternalTrashTarget) throws -> Void,
        trashLocal: (LocalTrashTarget) throws -> Void,
        onProgress: (@Sendable (ExternalAppDisposalProgress) -> Void)?
    ) async throws -> ExternalAppDisposalReport {
        let boundPortals: [LocalPortalBinding]
        if case .linkedApp(_, _, let portals) = subject { boundPortals = portals }
        else { boundPortals = [] }

        let totalUnits = 1 + boundPortals.count + selectedCandidates.count
        var completedUnits = 0
        var itemOutcomes: [String: ExternalAppDisposalProgress.ItemOutcome] = [
            ExternalAppDisposalProgress.externalAppKey: .pending
        ]
        for portal in boundPortals {
            itemOutcomes[ExternalAppDisposalProgress.localPortalKey(for: portal.target.url)] = .pending
        }
        for candidate in selectedCandidates {
            itemOutcomes[candidate.id] = .pending
        }
        func emit(_ stage: ExternalAppDisposalProgress.Stage) {
            onProgress?(ExternalAppDisposalProgress(
                stage: stage,
                completedUnits: completedUnits,
                totalUnits: totalUnits,
                itemOutcomes: itemOutcomes
            ))
        }

        emit(.verifying)

        let coordinator = AppMigrationService.mutationCoordinator
        try await coordinator.begin()
        defer { coordinator.end() }
        let lock = OperationLock(fileURL: store.operationLockURL)
        guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else {
            throw lock.diagnosticFailure(scope: .global, applicationURL: primaryURL)
        }
        defer { lock.release() }
        try Task.checkCancellation()
        switch subject {
        case .unlinkedExternal(let target, _), .linkedApp(let target, _, _):
            try target.validate()
        case .localApp(let target):
            try target.validate()
        }
        try DataOperationSafety(store: mountStore).requireNoOverlap(at: primaryURL)
        try requireNoPendingTransfer(store)
        try requireNoPendingSignature(signatureStore)

        let records = try searchStore.records().filter { overlaps($0.externalPath) }
        // Records outlive renamed suite members and replaced drives, so they only name local
        // entries to recheck. A record from another volume may describe an offline app: keep it.
        let volumeUUID = bundles.values.first?.identity.volumeUUID
        let discardedRecords = records.filter { record in
            (record.externalPath == primaryURL.path || record.externalPath.hasPrefix(primaryURL.path + "/"))
                && (record.volumeUUID == nil || record.volumeUUID == volumeUUID)
        }
        let validateWritePermission = checkWritePermission ?? { url in
            try AppMigrationService.checkWritePermission(at: url)
        }
        let migrationService = AppMigrationService()
        let boundPortalPaths = Set(boundPortals.map { $0.target.url.standardizedFileURL.path })

        func recheck() throws {
            switch subject {
            case .unlinkedExternal(let target, _):
                try target.validate()
                try requireUnlinked(remembered: records)
            case .linkedApp(let target, _, let portals):
                try target.validate()
                for portal in portals {
                    try portal.target.validate()
                    guard migrationService.isManagedPortal(at: portal.target.url, linkedTo: target.url) else {
                        throw ExternalDisposalError.unsafeTarget
                    }
                    if portal.isFolderMirror {
                        try migrationService.verifyManagedFolderMirrorForDisposal(
                            at: portal.target.url,
                            externalFolder: target.url
                        )
                    }
                }
                let unexpected = Self.matchingPortalURLs(
                    externalURL: target.url,
                    app: app,
                    localRoots: localRoots,
                    remembered: records
                ).filter { !boundPortalPaths.contains($0.standardizedFileURL.path) }
                guard unexpected.isEmpty else { throw ExternalDisposalError.unsafeTarget }
            case .localApp(let target):
                try target.validate()
                guard !migrationService.isManagedPortal(at: target.url) else {
                    throw ExternalDisposalError.unsafeTarget
                }
            }

            guard try Self.inspectBundles(app) == bundles else { throw ExternalDisposalError.unsafeTarget }
            let running = AppRunningState.Snapshot(applications: runningApplications())
            guard !bundles.contains(where: { running.matches(appURL: $0.key, bundleIdentifier: $0.value.identifier) }),
                  !running.normalizedPaths.contains(where: { $0.hasPrefix(primaryURL.path + "/") }) else {
                throw AppMoverError.appIsRunning
            }
            for portal in boundPortals {
                let portalPath = portal.target.url.standardizedFileURL.path
                guard !running.matches(appURL: portal.target.url, bundleIdentifier: nil),
                      !running.normalizedPaths.contains(where: { $0.hasPrefix(portalPath + "/") }) else {
                    throw AppMoverError.appIsRunning
                }
            }
            try Task.checkCancellation()
            try lock.recheckWriterAdmission()
            switch subject {
            case .unlinkedExternal(let target, _), .linkedApp(let target, _, _):
                try target.validate()
            case .localApp(let target):
                try target.validate()
            }
        }
        try recheck()

        // Verify local write permission BEFORE touching any external app bundle.
        switch subject {
        case .unlinkedExternal:
            break
        case .linkedApp(_, _, let portals):
            for portal in portals {
                try validateWritePermission(portal.target.url)
            }
        case .localApp(let target):
            try validateWritePermission(target.url)
        }

        var report = ExternalAppDisposalReport(trashedExternalApp: false)
        var effectiveLocalCandidates = selectedCandidates

        // Recheck surviving-copy guard inside the lock before touching any local remnant.
        if !selectedCandidates.isEmpty, let identity = plan?.identity {
            let env = AppRemnantScanner.Environment(
                homeDir: homeDir.standardizedFileURL,
                darwinCacheRoot: nil,
                darwinTempRoot: nil,
                systemLibraryRoot: URL(fileURLWithPath: "/Library", isDirectory: true),
                sharedUsersRoot: URL(fileURLWithPath: "/Users/Shared", isDirectory: true),
                receiptsRoot: URL(fileURLWithPath: "/private/var/db/receipts", isDirectory: true),
                localAppsRoots: localRoots + additionalLocalApps,
                externalLibraryRoot: externalLibraryURL,
                externalApps: externalApps,
                mountStore: mountStore,
                transferStore: store,
                workspaceLookup: workspaceLookup,
                runner: runner,
                measureSizes: false
            )
            let surviving = AppRemnantScanner(environment: env).checkSurvivingCopy(
                for: identity,
                excluding: primaryURL,
                excludingPortals: Set(localPortalURLs)
            )
            if case .sameBundleInstalled = surviving {
                let reason = "检测到本机仍安装有同款应用，已跳过本机数据清理。".localized
                for candidate in effectiveLocalCandidates {
                    itemOutcomes[candidate.id] = .failed(reason)
                    completedUnits += 1
                }
                effectiveLocalCandidates = []
                report.failedRemnants.append(.init(
                    path: primaryURL,
                    reason: reason
                ))
                emit(.verifying)
            }
        }

        // Pre-validate every selected local/managed candidate inside the lock.
        var validTargets: [AppRemnantCandidate] = []
        for candidate in effectiveLocalCandidates {
            do {
                switch candidate.action {
                case .trashLocal(let localTarget), .unloadAndTrashLaunchAgent(let localTarget, _):
                    try localTarget.validate()
                    if candidate.itemKind == .directory {
                        if let checkWriters {
                            try await checkWriters(localTarget.url)
                        } else {
                            try await DataOperationSafety(homeDirectory: homeDir, store: mountStore, runner: runner)
                                .requireNoKnownWriters(at: localTarget.url)
                        }
                    }
                    validTargets.append(candidate)
                case .trashManagedLinkAndExternal(let localLink, let extTarget, _):
                    try localLink.validate()
                    try extTarget.validate()
                    if let checkWriters {
                        try await checkWriters(extTarget.url)
                    } else {
                        try await DataOperationSafety(homeDirectory: homeDir, store: mountStore, runner: runner)
                            .requireNoKnownWriters(at: extTarget.url)
                    }
                    validTargets.append(candidate)
                case .mountedVolumeNotice, .none:
                    continue
                }
            } catch {
                itemOutcomes[candidate.id] = .failed(error.localizedDescription)
                completedUnits += 1
                report.failedRemnants.append(.init(path: candidate.url, reason: error.localizedDescription))
                emit(.verifying)
            }
        }

        let protection = AppUpdateProtectionStore(transferStore: store)
        var adoptedReceipt: AppUpdateProtectionRelocation?

        itemOutcomes[ExternalAppDisposalProgress.externalAppKey] = .inProgress
        switch subject {
        case .unlinkedExternal(let target, _), .linkedApp(let target, _, _):
            emit(.trashingExternalApp)
            // AppPorts 1.9.0 locked apps without saving a record. Returns the existing record if there is one.
            let receipt = try protection.adoptLegacyLock(target.url, evidence: .init(
                managedLocalEntry: boundPortals.first?.target.url,
                sameApplicationSource: nil
            ))
            adoptedReceipt = receipt
            do {
                if let receipt {
                    try protection.suspendForExchange(receipt, at: target.url)
                }
                try recheck()
                try trashExternal(target)
            } catch {
                itemOutcomes[ExternalAppDisposalProgress.externalAppKey] = .failed(error.localizedDescription)
                emit(.trashingExternalApp)
                if receipt != nil {
                    try target.validate()
                    try await Self.ignoringCancellation { [target] in
                        try AppUpdateProtectionStore(transferStore: store).resume(target.url, requiringRecord: true)
                    }
                }
                throw error
            }
        case .localApp(let target):
            emit(.trashingLocalApp)
            do {
                try recheck()
                try trashLocal(target)
            } catch {
                itemOutcomes[ExternalAppDisposalProgress.externalAppKey] = .failed(error.localizedDescription)
                emit(.trashingLocalApp)
                throw error
            }
        }

        itemOutcomes[ExternalAppDisposalProgress.externalAppKey] = .succeeded
        completedUnits += 1

        report = ExternalAppDisposalReport(
            trashedExternalApp: true,
            trashedLocalPortalPaths: report.trashedLocalPortalPaths,
            failedLocalPortals: report.failedLocalPortals,
            trashedRemnantPaths: report.trashedRemnantPaths,
            failedRemnants: report.failedRemnants,
            removedManagedLinks: report.removedManagedLinks,
            unloadedLaunchAgents: report.unloadedLaunchAgents,
            cleanedHomebrewCask: false,
            ledgerWarning: nil
        )

        // Trash bound local portals after the external bundle has moved to Trash.
        for (offset, portal) in boundPortals.enumerated() {
            let key = ExternalAppDisposalProgress.localPortalKey(for: portal.target.url)
            itemOutcomes[key] = .inProgress
            emit(.trashingLocalPortal(
                path: portal.target.url.path,
                index: offset + 1,
                total: boundPortals.count
            ))
            do {
                try trashLocal(portal.target)
                report.trashedLocalPortalPaths.append(portal.target.url)
                itemOutcomes[key] = .succeeded
                completedUnits += 1
            } catch {
                AppLogger.shared.logError(
                    "删除本地应用入口失败",
                    error: error,
                    relatedURLs: [("path", portal.target.url)]
                )
                report.failedLocalPortals.append(.init(path: portal.target.url, reason: error.localizedDescription))
                itemOutcomes[key] = .failed(error.localizedDescription)
                completedUnits += 1
            }
        }

        // Trash each validated local/managed candidate; never fall back to permanent removeItem.
        for (offset, candidate) in validTargets.enumerated() {
            itemOutcomes[candidate.id] = .inProgress
            emit(.trashingRemnant(
                id: candidate.id,
                displayName: candidate.displayPath,
                index: offset + 1,
                total: validTargets.count
            ))
            do {
                switch candidate.action {
                case .unloadAndTrashLaunchAgent(let localTarget, let label):
                    try localTarget.validate()
                    let unloaded: Bool
                    if let unloadLaunchAgent {
                        unloaded = await unloadLaunchAgent(label, localTarget.url)
                    } else {
                        let result = try? await runner.run(
                            executable: "/bin/launchctl",
                            arguments: ["bootout", "gui/\(getuid())", localTarget.url.path],
                            timeout: 10
                        )
                        unloaded = result?.status == 0
                    }
                    if unloaded, let label {
                        report.unloadedLaunchAgents.append(label)
                    }
                    try trashLocal(localTarget)
                    report.trashedRemnantPaths.append(localTarget.url)
                case .trashLocal(let localTarget):
                    try trashLocal(localTarget)
                    report.trashedRemnantPaths.append(localTarget.url)
                case .trashManagedLinkAndExternal(let localLink, let extTarget, let record):
                    try trashExternal(extTarget)
                    try trashLocal(localLink)
                    if let record {
                        try? mountStore.removeDetachedManagedLink(record)
                        report.removedManagedLinks += 1
                    }
                    report.trashedRemnantPaths.append(localLink.url)
                case .mountedVolumeNotice, .none:
                    continue
                }
                itemOutcomes[candidate.id] = .succeeded
                completedUnits += 1
            } catch {
                AppLogger.shared.logError(
                    "清理本机残留失败",
                    error: error,
                    relatedURLs: [("path", candidate.url)]
                )
                itemOutcomes[candidate.id] = .failed(error.localizedDescription)
                completedUnits += 1
                report.failedRemnants.append(.init(path: candidate.url, reason: error.localizedDescription))
            }
        }

        completedUnits = totalUnits
        emit(.finalizing)

        // Trash already succeeded. A bookkeeping error cannot authorize a retry against a new app.
        let trashedPortals = report.trashedLocalPortalPaths
        let linkedExternalURL: URL?
        if case .linkedApp(let target, _, _) = subject { linkedExternalURL = target.url }
        else { linkedExternalURL = nil }
        do {
            let cleanedCask = try await Self.ignoringCancellation {
                if let adoptedReceipt {
                    try AppUpdateProtectionStore(transferStore: store).forget(path: adoptedReceipt.path, identity: adoptedReceipt.identity)
                }
                if !discardedRecords.isEmpty { try searchStore.forgetDiscardedApps(discardedRecords) }
                for portalURL in trashedPortals {
                    try AppPortalMaintenance.recordDeletion(at: portalURL, store: searchStore)
                }
                var caskCleaned = false
                if let linkedExternalURL, let homebrewRouting {
                    for portalURL in trashedPortals {
                        if try homebrewRouting.forgetAfterDisposal(local: portalURL, external: linkedExternalURL) {
                            caskCleaned = true
                        }
                    }
                }
                return caskCleaned
            }
            report.cleanedHomebrewCask = cleanedCask
        } catch {
            AppLogger.shared.logError("应用已移入废纸篓，清理关联记录失败", error: error,
                                      relatedURLs: [("path", primaryURL)])
            if plan == nil {
                throw ExternalDisposalError.ledgerUpdateFailed
            }
            report.ledgerWarning = ExternalDisposalError.ledgerUpdateFailed.localizedDescription
        }
        return report
    }

    /// Reading protection records stops in a cancelled task, which would leave the app
    /// unlocked or its records behind. The caller waits while still holding the locks.
    @discardableResult
    private static func ignoringCancellation<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try operation() }.value
    }

    private static func inspectBundles(_ app: AppItem) throws -> [URL: BundleSnapshot] {
        let urls: [URL]
        if app.usesFolderOperation {
            // A folder containing a single app can also hold unrelated documents.
            let children = try FileManager.default.contentsOfDirectory(at: app.path, includingPropertiesForKeys: nil)
            urls = try children.filter { url in
                if url.lastPathComponent != ".DS_Store" { return true }
                return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType != .typeRegular
            }
            guard !urls.isEmpty, urls.count == app.appCount else { throw ExternalDisposalError.unsafeTarget }
        } else { urls = [app.path] }
        var snapshots: [URL: BundleSnapshot] = [:]
        for url in urls {
            guard url.pathExtension == "app", !url.lastPathComponent.hasPrefix("."),
                  !AppMigrationService().isManagedPortal(at: url),
                  case .success(let identity) = AppIdentityResolver.resolve(at: url),
                  identity.realAppURL.path == url.path,
                  AppBodyMigrationPolicy(bundleIdentifier: identity.bundleIdentifier) != .localOnly else {
                throw ExternalDisposalError.unsafeTarget
            }
            snapshots[url] = BundleSnapshot(identity: try DataPathIdentity.capture(url), identifier: identity.bundleIdentifier)
        }
        return snapshots
    }

    private func overlaps(_ path: String) -> Bool {
        DataPathTopology.overlaps(DataPathTopology.relationship(primaryURL.path, path))
    }

    private func requireNoPendingTransfer(_ store: AppTransferStore) throws {
        for record in try store.records() where !record.pendingTasks.isEmpty {
            var paths = record.unclaimedPaths
            if record.phase != .cancelled {
                paths += [record.sourcePath, record.destinationPath, record.stagePath, record.activeDestinationPath]
                if let portal = record.portalStagePath { paths.append(portal) }
                paths += record.cleanupItems.filter { !$0.completed }.map(\.path)
                paths += record.legacyPortals.map(\.externalPath)
            }
            guard !paths.contains(where: overlaps) else { throw ExternalDisposalError.unsafeTarget }
        }
        if let library = externalLibraryURL {
            let excluded = AppSearchExclusionService.library(in: library)
            if try AppTransferStore.exists(excluded) {
                guard excluded.resolvingSymlinksInPath().path == excluded.path,
                      try AppSearchExclusionService.blockingJournal(in: excluded, affecting: [primaryURL]) == nil else {
                    throw ExternalDisposalError.unsafeTarget
                }
            }
        }
    }

    /// Resuming, cancelling or cleaning up a signature operation needs the app at its recorded path.
    /// Operations bound to another installation cannot finish anyway and must not block disposal.
    private func requireNoPendingSignature(_ store: SignatureOperationStore) throws {
        let inventory = try store.inventory()
        for (url, bundle) in bundles {
            if let unreadable = inventory.unreadableRecords.first(where: { $0.concerns(url, identity: bundle.identity) }) {
                throw OperationBlockage(reason: .signatureRecordUnreadable, applicationURL: url, recordURL: unreadable.url)
            }
            let parent = try DataPathIdentity.capture(url.deletingLastPathComponent())
            for stored in inventory.records where stored.phase != .abandoned {
                let record = (try? stored.resolvingApplicationLocation()) ?? stored
                guard record.applicationPath == url.path, parent.matchesFilesystemObject(record.applicationParentIdentity),
                      // A committed app may since have been updated in place.
                      [.committed, .cleaning].contains(record.phase)
                        || [record.applicationIdentity, record.candidateIdentity].contains(where: {
                            $0?.matchesFilesystemObject(bundle.identity) == true
                        }) else { continue }
                throw OperationBlockage.pendingSignature(record)
            }
        }
    }

    private static func matchingPortalURLs(
        externalURL: URL,
        app: AppItem,
        localRoots: [URL],
        remembered: [AppSearchRecord]
    ) -> [URL] {
        let fm = FileManager.default
        let scanner = AppScanner()
        let service = AppMigrationService()
        var found: [URL] = []
        var seen: Set<String> = []

        func matches(_ path: String) -> Bool {
            DataPathTopology.overlaps(DataPathTopology.relationship(externalURL.path, path))
        }

        func check(_ entry: URL) {
            let standardized = entry.standardizedFileURL
            guard !seen.contains(standardized.path) else { return }
            if let destination = scanner.resolveSymlinkDestination(of: entry), matches(destination.path),
               service.isManagedPortal(at: entry, linkedTo: externalURL) {
                seen.insert(standardized.path)
                found.append(standardized)
                return
            }
            if entry.pathExtension.lowercased() != "app" {
                if let mirror = AppMigrationService.folderMirrorExternalURL(at: entry), matches(mirror.path),
                   service.isManagedPortal(at: entry, linkedTo: externalURL) {
                    seen.insert(standardized.path)
                    found.append(standardized)
                }
                return
            }
            guard service.isManagedPortal(at: entry, linkedTo: externalURL) else { return }
            let targets = [
                scanner.resolveSizeCalculationURL(for: entry),
                AppMigrationService.hybridPortalExternalURL(at: entry),
                try? CodeSigner.resolveAppURL(at: entry)
            ]
            if targets.compactMap({ $0 }).contains(where: { matches($0.path) }) {
                seen.insert(standardized.path)
                found.append(standardized)
            }
        }

        for (index, root) in localRoots.enumerated() {
            if index > 0, (try? AppTransferStore.exists(root)) != true { continue }
            guard let top = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { continue }
            for entry in top {
                check(entry)
                guard entry.pathExtension.lowercased() != "app" else { continue }
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                if !fm.isReadableFile(atPath: entry.path), entry.lastPathComponent != app.name { continue }
                guard let children = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) else { continue }
                for child in children {
                    check(child)
                }
            }
        }
        for record in remembered {
            let entry = URL(fileURLWithPath: record.localPath)
            if (try? AppTransferStore.exists(entry)) == true { check(entry) }
        }
        return found.sorted { $0.path < $1.path }
    }

    private static func discoverBoundPortals(
        externalURL: URL,
        app: AppItem,
        localRoots: [URL],
        remembered: [AppSearchRecord]
    ) throws -> [LocalPortalBinding] {
        let migrationService = AppMigrationService()
        let urls = matchingPortalURLs(
            externalURL: externalURL,
            app: app,
            localRoots: localRoots,
            remembered: remembered
        )
        var bindings: [LocalPortalBinding] = []
        for entry in urls {
            let isFolderMirror = migrationService.isFolderMirrorPortal(at: entry, linkedTo: externalURL)
            if isFolderMirror {
                try migrationService.verifyManagedFolderMirrorForDisposal(at: entry, externalFolder: externalURL)
            }
            var info = stat()
            guard lstat(entry.path, &info) == 0 else {
                throw ExternalDisposalError.unsafeTarget
            }
            let fileType = info.st_mode & S_IFMT
            let kind: LocalTrashTarget.EntryKind
            if fileType == S_IFLNK {
                kind = .symbolicLink
            } else if fileType == S_IFDIR {
                kind = .directory
            } else {
                throw ExternalDisposalError.unsafeTarget
            }
            let root = localRoots.first(where: { candidate in
                entry.standardizedFileURL.path.hasPrefix(candidate.standardizedFileURL.path + "/")
            }) ?? entry.deletingLastPathComponent()
            let target = try LocalTrashTarget.capture(entry, under: root, expectedKind: kind)
            bindings.append(LocalPortalBinding(target: target, isFolderMirror: isFolderMirror))
        }
        return bindings
    }

    private func requireUnlinked(remembered: [AppSearchRecord] = []) throws {
        let fm = FileManager.default
        let scanner = AppScanner()
        func check(_ entry: URL) throws {
            if let destination = scanner.resolveSymlinkDestination(of: entry), overlaps(destination.path) {
                throw ExternalDisposalError.unsafeTarget
            }
            guard entry.pathExtension.lowercased() == "app" else { return }
            let targets = [scanner.resolveSizeCalculationURL(for: entry),
                           AppMigrationService.hybridPortalExternalURL(at: entry),
                           try? CodeSigner.resolveAppURL(at: entry)]
            if targets.compactMap({ $0 }).contains(where: { overlaps($0.path) }) {
                throw ExternalDisposalError.unsafeTarget
            }
        }
        for (index, root) in localRoots.enumerated() {
            if index > 0, try !AppTransferStore.exists(root) { continue }
            for entry in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                try check(entry)
                guard entry.pathExtension.lowercased() != "app" else { continue }
                let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                if let mirror = AppMigrationService.folderMirrorExternalURL(at: entry), overlaps(mirror.path) {
                    throw ExternalDisposalError.unsafeTarget
                }
                // Only the local suite itself, a mirror marker, or a remembered portal can
                // establish a relationship inside an otherwise unreadable directory.
                if !fm.isReadableFile(atPath: entry.path), entry.lastPathComponent != app.name { continue }
                for child in try fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                    try check(child)
                }
            }
        }
        for record in remembered {
            let entry = URL(fileURLWithPath: record.localPath)
            if try AppTransferStore.exists(entry) { try check(entry) }
        }
    }
}
