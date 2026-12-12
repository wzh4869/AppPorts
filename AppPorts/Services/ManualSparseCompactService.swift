//
//  ManualSparseCompactService.swift
//  AppPorts
//
//  Foreground orchestration for user-initiated sparsebundle space reclamation.
//  Checks running apps, requests graceful exit (never force-kills), unmounts
//  contained volumes, compacts bands, and remounts everything automatically.
//

import AppKit
import Foundation

struct ManualSparseCompactService: Sendable {
    enum Target: Equatable, Sendable, Identifiable {
        /// Auto-managed data sparsebundle pool or standalone data sparsebundle.
        case managedDataImage(imagePath: String, poolID: UUID?, volumeUUIDs: [String], isEncrypted: Bool)
        /// Legacy App Library Image (`/Volumes/<name>` backed by `.sparsebundle`).
        case appLibraryImage(AppLibraryImageService.Record)

        var id: String {
            switch self {
            case .managedDataImage(let imagePath, _, _, _):
                return "data:\(imagePath)"
            case .appLibraryImage(let record):
                return "library:\(record.imagePath)"
            }
        }

        var imagePath: String {
            switch self {
            case .managedDataImage(let imagePath, _, _, _): return imagePath
            case .appLibraryImage(let record): return record.imagePath
            }
        }

        var displayName: String {
            URL(fileURLWithPath: imagePath).lastPathComponent
        }
    }

    struct RunningApp: Equatable, Identifiable, Sendable {
        let pid: pid_t
        let name: String
        let bundleIdentifier: String?
        let detail: String

        var id: pid_t { pid }
    }

    struct Outcome: Equatable, Sendable {
        let imagePath: String
        let beforeBytes: Int64
        let afterBytes: Int64
        let remountedCount: Int

        var reclaimedBytes: Int64 { max(0, beforeBytes - afterBytes) }
    }

    enum CompactError: LocalizedError {
        case appsStillRunning([String])
        case imageNotFound(String)
        case passphraseUnavailable
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .appsStillRunning(let names):
                return String(
                    format: "以下应用仍在运行，请先退出后再回收空间：%@".localized,
                    names.joined(separator: "、")
                )
            case .imageNotFound(let path):
                return String(format: "找不到稀疏磁盘映像：%@".localized, path)
            case .passphraseUnavailable:
                return "未能从钥匙串读取加密映像口令，请先在应用内解锁后再回收空间。".localized
            case .commandFailed(let detail):
                return String(format: "空间回收未完成：%@".localized, detail)
            }
        }
    }

    let store: ContainerMountStore
    let disk: DiskUtility
    let runner: any ShellCommandRunning
    let imageService: AppLibraryImageService
    let sparseBackend: SparseBundleBackend
    let passphraseProvider: any SparseBundlePassphraseProviding

    init(
        store: ContainerMountStore = .shared,
        disk: DiskUtility = DiskUtility(),
        runner: any ShellCommandRunning = ProcessCommandRunner(),
        imageService: AppLibraryImageService = AppLibraryImageService(),
        sparseBackend: SparseBundleBackend? = nil,
        passphraseProvider: any SparseBundlePassphraseProviding = SparseBundleEncryptionService.shared
    ) {
        self.store = store
        self.disk = disk
        self.runner = runner
        self.imageService = imageService
        self.sparseBackend = sparseBackend ?? SparseBundleBackend(store: store, disk: disk, runner: runner)
        self.passphraseProvider = passphraseProvider
    }

    /// Finds running apps that currently use data volumes or app bundles inside `target`.
    @MainActor
    func runningApps(for target: Target) -> [RunningApp] {
        let workspaceApps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let records = (try? store.recordsStrict()) ?? []
        var matched: [pid_t: RunningApp] = [:]

        switch target {
        case .managedDataImage(_, let poolID, let volumeUUIDs, _):
            let uuidSet = Set(volumeUUIDs.map { $0.uppercased() })
            let owningRecords = records.filter { record in
                (poolID != nil && record.poolID == poolID)
                    || uuidSet.contains(record.volumeUUID.uppercased())
            }
            for record in owningRecords {
                guard let bundleID = record.bundleIdentifier, !bundleID.isEmpty else { continue }
                for app in workspaceApps where app.bundleIdentifier?.caseInsensitiveCompare(bundleID) == .orderedSame {
                    let name = app.localizedName ?? record.appName
                    matched[app.processIdentifier] = RunningApp(
                        pid: app.processIdentifier,
                        name: name,
                        bundleIdentifier: app.bundleIdentifier,
                        detail: String(format: "正在使用映像内的数据目录「%@」".localized, record.mountPointURL.lastPathComponent)
                    )
                }
            }

        case .appLibraryImage(let imageRecord):
            let libraryRoot = imageRecord.libraryPath ?? imageRecord.mountPath
            let owningRecords = records.filter {
                PortalImageLaunchPreparation.contains($0.externalRootPath, in: libraryRoot)
            }
            let recordBundleIDs = Dictionary(
                owningRecords.compactMap { rec -> (String, String)? in
                    guard let id = rec.bundleIdentifier, !id.isEmpty else { return nil }
                    return (id.lowercased(), rec.mountPointURL.lastPathComponent)
                },
                uniquingKeysWith: { first, _ in first }
            )
            for app in workspaceApps {
                if let bundleURL = app.bundleURL,
                   PortalImageLaunchPreparation.contains(bundleURL.path, in: libraryRoot) {
                    let name = app.localizedName ?? bundleURL.deletingPathExtension().lastPathComponent
                    matched[app.processIdentifier] = RunningApp(
                        pid: app.processIdentifier,
                        name: name,
                        bundleIdentifier: app.bundleIdentifier,
                        detail: "正在从应用库映像运行".localized
                    )
                } else if let bid = app.bundleIdentifier?.lowercased(), let dirName = recordBundleIDs[bid] {
                    let name = app.localizedName ?? bid
                    matched[app.processIdentifier] = RunningApp(
                        pid: app.processIdentifier,
                        name: name,
                        bundleIdentifier: app.bundleIdentifier,
                        detail: String(format: "正在使用映像内的数据目录「%@」".localized, dirName)
                    )
                }
            }
        }

        return matched.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Requests graceful termination (`NSRunningApplication.terminate()`) and waits briefly.
    /// Never force-kills an application with unsaved work.
    @MainActor
    func requestGracefulQuit(for apps: [RunningApp], timeout: TimeInterval = 10) async throws {
        guard !apps.isEmpty else { return }
        let targetPIDs = Set(apps.map(\.pid))
        for app in NSWorkspace.shared.runningApplications where targetPIDs.contains(app.processIdentifier) {
            _ = app.terminate()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try Task.checkCancellation()
            let stillAlive = NSWorkspace.shared.runningApplications.filter {
                targetPIDs.contains($0.processIdentifier) && !$0.isTerminated
            }
            if stillAlive.isEmpty { return }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        let remaining = NSWorkspace.shared.runningApplications
            .filter { targetPIDs.contains($0.processIdentifier) && !$0.isTerminated }
            .map { $0.localizedName ?? String($0.processIdentifier) }
        if !remaining.isEmpty {
            throw CompactError.appsStillRunning(remaining)
        }
    }

    /// Executes full unmount -> detach -> compact -> remount inside a Task Center job (which holds OperationLock).
    func compact(
        _ target: Target,
        progress: DataTransferProgress? = nil
    ) async throws -> Outcome {
        let running = await MainActor.run { runningApps(for: target) }
        guard running.isEmpty else {
            throw CompactError.appsStillRunning(running.map(\.name))
        }

        switch target {
        case .managedDataImage(let imagePath, let poolID, let volumeUUIDs, let isEncrypted):
            return try await compactManagedDataImage(
                imagePath: imagePath,
                poolID: poolID,
                volumeUUIDs: volumeUUIDs,
                isEncrypted: isEncrypted,
                progress: progress
            )
        case .appLibraryImage(let record):
            return try await compactAppLibraryImage(record, progress: progress)
        }
    }

    private func compactManagedDataImage(
        imagePath: String,
        poolID: UUID?,
        volumeUUIDs: [String],
        isEncrypted: Bool,
        progress: DataTransferProgress?
    ) async throws -> Outcome {
        let imageURL = URL(fileURLWithPath: imagePath)
        guard FileManager.default.fileExists(atPath: imageURL.path) else {
            throw CompactError.imageNotFound(imagePath)
        }

        let migrator = BackingEngineWiring.migrator()
        let allRecords = try store.recordsStrict()
        let uuidSet = Set(volumeUUIDs.map { $0.uppercased() })
        let members = allRecords.filter { rec in
            (poolID != nil && rec.poolID == poolID)
                || uuidSet.contains(rec.volumeUUID.uppercased())
        }
        guard let representative = members.first else {
            throw CompactError.imageNotFound(imagePath)
        }

        let passphrase: String?
        if isEncrypted {
            passphrase = try passphraseProvider.passphrase(forVolumeUUID: representative.volumeUUID, interactive: true)
            if passphrase?.isEmpty != false {
                throw CompactError.passphraseUnavailable
            }
        } else {
            passphrase = nil
        }

        // Track which members were mounted so we restore the exact previous state afterward.
        var mountedMembers: [ContainerMountRecord] = []
        for member in members where DiskUtility.isMountPoint(member.mountPointURL) {
            mountedMembers.append(member)
        }

        let priorHealth = members.contains { $0.imageHealth == .dirty }
            ? SparseBundleHealthState.dirty
            : .clean

        let logicalBefore = await migrator.apfsContainerCapacityUsed(containing: representative.volumeUUID)

        // 1. Unmount mounted subvolumes non-forced and seal offline mount points.
        progress?.begin(.preparing, detail: "正在卸载映像内的数据卷…".localized)
        for member in mountedMembers {
            try await disk.unmount(mountPoint: member.mountPointURL, force: false)
            try MountPointLease.lockOfflineMountPoint(at: member.mountPointURL, engine: .sparseBundle)
        }

        // 2. Detach image non-forced.
        let backingVolume = representative.provisionedBackingVolume
        try await sparseBackend.detach(backingVolume, force: false)

        // 3. Mark maintenance and compact bands.
        for member in members {
            try? store.updateImageHealth(.maintenance, forVolumeUUID: member.volumeUUID)
        }
        if let poolID {
            try? store.updatePoolHealth(.maintenance, forPoolID: poolID)
        }

        progress?.begin(.cleaning, detail: "正在压缩稀疏磁盘映像，归还空余空间…".localized)
        let report: BackingReclaimReport
        do {
            report = try await sparseBackend.reclaim(backingVolume, passphrase: passphrase) { _, _ in }
        } catch {
            for member in members {
                try? store.updateImageHealth(.dirty, forVolumeUUID: member.volumeUUID)
            }
            if let poolID {
                try? store.updatePoolHealth(.dirty, forPoolID: poolID)
            }
            throw error
        }

        // 4. Restore health (never mask `.dirty` as `.clean`) and persist reclaim stats.
        let postHealth: SparseBundleHealthState = priorHealth == .dirty ? .dirty : .clean
        for member in members {
            try? store.updateImageHealth(postHealth, forVolumeUUID: member.volumeUUID)
            if poolID == nil, let logicalBefore {
                try? store.updateLastKnownLogicalUsedBytes(logicalBefore, forVolumeUUID: member.volumeUUID)
            }
        }
        if let poolID, var pool = try? store.pool(id: poolID) {
            pool.healthState = postHealth
            if let logicalBefore { pool.lastKnownLogicalUsedBytes = logicalBefore }
            pool.lastCompactAt = report.completedAt
            pool.lastCompactBytesReclaimed = report.reclaimedBytes
            try? store.upsertPool(pool)
        }

        // 5. Remount previously mounted subvolumes automatically.
        progress?.begin(.switching, detail: "正在重新挂载数据卷…".localized)
        var remounted = 0
        for member in mountedMembers {
            try await migrator.mount(record: member, resumingManualPause: false)
            remounted += 1
        }

        AppLogger.shared.logContext("手动回收数据稀疏映像空间完成", details: [
            ("image", imagePath),
            ("before_bytes", String(report.beforeBytes)),
            ("after_bytes", String(report.afterBytes)),
            ("reclaimed_bytes", String(report.reclaimedBytes)),
            ("remounted", String(remounted))
        ])
        return Outcome(
            imagePath: imagePath,
            beforeBytes: report.beforeBytes,
            afterBytes: report.afterBytes,
            remountedCount: remounted
        )
    }

    private func compactAppLibraryImage(
        _ record: AppLibraryImageService.Record,
        progress: DataTransferProgress?
    ) async throws -> Outcome {
        let imageURL = URL(fileURLWithPath: record.imagePath)
        guard FileManager.default.fileExists(atPath: imageURL.path) else {
            throw CompactError.imageNotFound(record.imagePath)
        }
        let libraryRoot = record.libraryPath ?? record.mountPath
        let migrator = BackingEngineWiring.migrator()
        let allRecords = try store.recordsStrict()
        let childMounts = allRecords.filter {
            PortalImageLaunchPreparation.contains($0.externalRootPath, in: libraryRoot)
                && DiskUtility.isMountPoint($0.mountPointURL)
        }

        // 1. Unmount any container subvolumes hosted inside this App Library Image first.
        progress?.begin(.preparing, detail: "正在卸载应用库映像内的数据卷…".localized)
        for child in childMounts {
            try await disk.unmount(mountPoint: child.mountPointURL, force: false)
        }

        // 2. Detach the App Library Image non-forced (without adding a permanent ejection pause).
        try await detachAppLibraryImage(imageURL: imageURL, mountPath: libraryRoot)

        // 3. Compact bands with hdiutil compact.
        progress?.begin(.cleaning, detail: "正在压缩应用库映像，归还空余空间…".localized)
        let beforeBytes = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL)
        let result = try await runner.run(
            executable: SparseBundleCommandSet.hdiutilPath,
            arguments: SparseBundleCommandSet().compactArguments(imagePath: imageURL.path, encrypted: false),
            timeout: 1800
        )
        if let running = result.runningProcess {
            throw ShellCommandUnconfirmedTermination(process: running)
        }
        guard result.status == 0, !result.timedOut else {
            throw CompactError.commandFailed(result.combinedText)
        }
        let afterBytes = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL)

        // 4. Automatically remount the App Library Image and any child container subvolumes.
        progress?.begin(.switching, detail: "正在重新挂载应用库映像与数据卷…".localized)
        let mounted = try await imageService.mount(record)
        try? AppLibraryImageRecovery.save(mounted.record)

        var remounted = 0
        for child in childMounts {
            try await migrator.mount(record: child, resumingManualPause: false)
            remounted += 1
        }

        AppLogger.shared.logContext("手动回收应用库映像空间完成", details: [
            ("image", imageURL.path),
            ("before_bytes", String(beforeBytes)),
            ("after_bytes", String(afterBytes)),
            ("reclaimed_bytes", String(max(0, beforeBytes - afterBytes))),
            ("remounted", String(remounted))
        ])
        return Outcome(
            imagePath: imageURL.path,
            beforeBytes: beforeBytes,
            afterBytes: afterBytes,
            remountedCount: remounted
        )
    }

    private func detachAppLibraryImage(imageURL: URL, mountPath: String) async throws {
        if DiskUtility.isMountPoint(URL(fileURLWithPath: mountPath)) {
            try await disk.unmount(mountPoint: URL(fileURLWithPath: mountPath), force: false)
        }
        let info = try await runner.run(
            executable: SparseBundleCommandSet.hdiutilPath,
            arguments: SparseBundleCommandSet.infoArguments,
            timeout: 60
        )
        if let running = info.runningProcess {
            throw ShellCommandUnconfirmedTermination(process: running)
        }
        guard info.status == 0, !info.timedOut,
              let devices = try AppLibraryImageService.attachedDevices(data: info.standardOutput, image: imageURL) else {
            return
        }
        if let wholeDisk = devices.first(where: { entry in
            let suffix = entry.device.dropFirst("/dev/disk".count)
            return entry.device.hasPrefix("/dev/disk") && !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && $0.isNumber }
        })?.device {
            let detach = try await runner.run(
                executable: SparseBundleCommandSet.hdiutilPath,
                arguments: ["detach", wholeDisk],
                timeout: 120
            )
            if let running = detach.runningProcess {
                throw ShellCommandUnconfirmedTermination(process: running)
            }
            guard detach.status == 0, !detach.timedOut else {
                throw CompactError.commandFailed(detach.combinedText)
            }
        }
    }
}
