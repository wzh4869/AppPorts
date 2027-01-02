import AppKit
import Foundation

/// A scan status selects a candidate. Only a fresh check of the actual bundles,
/// portals and pending operations can authorize moving it to the Trash.
struct ExternalAppDisposal: Sendable {
    private struct BundleSnapshot: Equatable, Sendable {
        let identity: DataPathIdentity
        let identifier: String
    }

    private let app: AppItem
    private let target: ExternalTrashTarget
    private let library: URL
    private let localRoots: [URL]
    private let bundles: [URL: BundleSnapshot]

    static func prepare(_ app: AppItem, library: URL, localApps: URL,
                        additionalLocalApps: [URL] = []) throws -> Self {
        var localRoots = [localApps] + additionalLocalApps
        if localApps.path == "/Applications" {
            localRoots.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"))
        }
        guard app.status == AppStatus.unlinked, !app.isRunning, !app.isSystemApp,
              app.path.lastPathComponent == app.name, !app.name.hasPrefix("."),
              !localRoots.contains(where: { DataPathTopology.overlaps(DataPathTopology.relationship($0.path, app.path.path)) })
        else { throw ExternalDisposalError.unsafeTarget }

        let parent = app.path.deletingLastPathComponent().standardizedFileURL
        let root: URL
        if app.isMASExternal {
            // The App Store can use a sibling Applications directory on the same volume.
            guard AppMigrationService.isMASExternalInstallSupported,
                  parent.path == AppMigrationService.masApplicationsURL(for: library).path,
                  try DataPathIdentity.capture(parent).device == DataPathIdentity.capture(library).device
            else { throw ExternalDisposalError.unsafeTarget }
            root = parent
        } else {
            let allowed = [library, AppSearchExclusionService.library(in: library), library.appendingPathComponent("Applications")]
            guard allowed.contains(where: { $0.standardizedFileURL.path == parent.path }) else {
                throw ExternalDisposalError.unsafeTarget
            }
            root = library
        }
        let target = try ExternalTrashTarget.capture(app.path, under: root)
        let plan = Self(app: app, target: target, library: library, localRoots: localRoots,
                        bundles: try inspectBundles(app))
        try plan.requireUnlinked()
        return plan
    }

    func execute(store: AppTransferStore = .shared, mountStore: ContainerMountStore = .shared,
                 searchStore: AppSearchRecordStore = .shared,
                 signatureStore: SignatureOperationStore = .init(backupDirectoryURL: CodeSigner.defaultBackupDirectoryURL),
                 runningApplications: () -> [AppRunningState.RunningApplication] = {
                     NSWorkspace.shared.runningApplications.map {
                         .init(bundleURL: $0.bundleURL, bundleIdentifier: $0.bundleIdentifier)
                     }
                 }, trash: (ExternalTrashTarget) throws -> Void = { _ = try $0.trash() }) async throws {
        let coordinator = AppMigrationService.mutationCoordinator
        try await coordinator.begin()
        defer { coordinator.end() }
        let lock = OperationLock(fileURL: store.operationLockURL)
        guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else {
            throw lock.diagnosticFailure(scope: .global, applicationURL: target.url)
        }
        defer { lock.release() }
        try Task.checkCancellation()
        try target.validate()
        try DataOperationSafety(store: mountStore).requireNoOverlap(at: target.url)
        try requireNoPendingTransfer(store)
        try requireNoPendingSignature(signatureStore)
        let records = try searchStore.records().filter { overlaps($0.externalPath) }
        // Records outlive renamed suite members and replaced drives, so they only name local
        // entries to recheck. A record from another volume may describe an offline app: keep it.
        let volumeUUID = bundles.values.first?.identity.volumeUUID
        let discardedRecords = records.filter { record in
            (record.externalPath == target.url.path || record.externalPath.hasPrefix(target.url.path + "/"))
                && (record.volumeUUID == nil || record.volumeUUID == volumeUUID)
        }
        let protection = AppUpdateProtectionStore(transferStore: store)
        func recheck() throws {
            try target.validate()
            try requireUnlinked(remembered: records)
            guard try Self.inspectBundles(app) == bundles else { throw ExternalDisposalError.unsafeTarget }
            let running = AppRunningState.Snapshot(applications: runningApplications())
            guard !bundles.contains(where: { running.matches(appURL: $0.key, bundleIdentifier: $0.value.identifier) }),
                  !running.normalizedPaths.contains(where: { $0.hasPrefix(target.url.path + "/") }) else {
                throw AppMoverError.appIsRunning
            }
            try Task.checkCancellation()
            try lock.recheckWriterAdmission()
            try target.validate()
        }
        try recheck()
        // AppPorts 1.9.0 locked apps without saving a record. Returns the existing record if there is one.
        let receipt = try protection.adoptLegacyLock(target.url, evidence: .init(managedLocalEntry: nil,
                                                                                 sameApplicationSource: nil))
        do {
            if let receipt {
                try protection.suspendForExchange(receipt, at: target.url)
                try recheck()
            }
            try trash(target)
        } catch {
            if receipt != nil {
                try target.validate()
                try await Self.ignoringCancellation { [target] in
                    try AppUpdateProtectionStore(transferStore: store).resume(target.url, requiringRecord: true)
                }
            }
            throw error
        }
        // Trash already succeeded. A bookkeeping error cannot authorize a retry against a new app.
        do {
            try await Self.ignoringCancellation {
                if let receipt {
                    try AppUpdateProtectionStore(transferStore: store).forget(path: receipt.path, identity: receipt.identity)
                }
                if !discardedRecords.isEmpty { try searchStore.forgetDiscardedApps(discardedRecords) }
            }
        } catch {
            AppLogger.shared.logError("外部应用已移入废纸篓，清理关联记录失败", error: error,
                                      relatedURLs: [("path", target.url)])
            throw ExternalDisposalError.ledgerUpdateFailed
        }
    }

    /// Reading protection records stops in a cancelled task, which would leave the app
    /// unlocked or its records behind. The caller waits while still holding the locks.
    private static func ignoringCancellation(_ operation: @escaping @Sendable () throws -> Void) async throws {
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
        DataPathTopology.overlaps(DataPathTopology.relationship(target.url.path, path))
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
        let excluded = AppSearchExclusionService.library(in: library)
        if try AppTransferStore.exists(excluded) {
            guard excluded.resolvingSymlinksInPath().path == excluded.path,
                  try AppSearchExclusionService.blockingJournal(in: excluded, affecting: [target.url]) == nil else {
                throw ExternalDisposalError.unsafeTarget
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
