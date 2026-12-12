//
//  APFSSubvolumeBackend.swift
//  AppPorts
//
//  Physical APFS subvolume engine. Every command sequence here is the historical
//  AppPorts behaviour expressed through the shared `BackingVolumeEngine`
//  contract, so a pure physical APFS user observes no change.
//

import Foundation

struct APFSSubvolumeBackend: BackingVolumeEngine {
    let kind: BackingEngineKind = .apfsSubvolume

    private let disk: DiskUtility
    private let runner: any ShellCommandRunning
    private let commandTimeout: TimeInterval

    init(disk: DiskUtility = DiskUtility(),
         runner: any ShellCommandRunning = ProcessCommandRunner(),
         commandTimeout: TimeInterval = 180) {
        self.disk = disk
        self.runner = runner
        self.commandTimeout = commandTimeout
    }

    func provision(_ request: BackingProvisionRequest) async throws -> ProvisionedBackingVolume {
        guard request.strategy == .apfsSubvolume else {
            throw BackingVolumeError.unsupportedStrategy(request.strategy)
        }
        let destination = try await disk.volumeInfo(for: request.destination.standardizedFileURL.path)
        guard destination.isAPFS, let container = destination.apfsContainerReference else {
            throw BackingVolumeError.commandFailed("Destination is not an APFS volume that can host a subvolume.")
        }
        let device = try await disk.createAPFSVolume(inContainer: container, name: request.volumeName)
        let created = try await disk.volumeInfo(for: device)
        guard let uuid = created.volumeUUID, !uuid.isEmpty else {
            throw BackingVolumeError.commandFailed("Created APFS volume did not report a Volume UUID.")
        }
        return ProvisionedBackingVolume(
            engine: .apfsSubvolume,
            strategy: .apfsSubvolume,
            volumeUUID: uuid,
            volumeName: request.volumeName,
            containerUUID: try await disk.apfsCreationContainerUUID(container),
            imagePath: nil,
            imageRelativePath: nil,
            backingVolumeUUID: request.backingVolumeUUID ?? destination.volumeUUID,
            poolID: nil,
            isEncrypted: false
        )
    }

    func attach(_ volume: ProvisionedBackingVolume, passphrase: String?) async throws -> AttachedBackingVolume {
        let info = try await disk.volumeInfo(for: volume.volumeUUID)
        guard info.volumeUUID?.caseInsensitiveCompare(volume.volumeUUID) == .orderedSame else {
            throw BackingVolumeError.commandFailed("Recorded APFS volume is no longer present.")
        }
        return AttachedBackingVolume(
            volumeUUID: volume.volumeUUID,
            wholeDiskDevice: nil,
            physicalStoreDevice: nil,
            containerReference: info.apfsContainerReference,
            volumeDevice: info.deviceIdentifier,
            existingMountPoint: info.mountPoint?.isEmpty == false ? info.mountPoint : nil,
            wasAlreadyAttached: true
        )
    }

    func verifyBeforeMount(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
        try await readOnlyIntegrityCheck(device: device)
    }

    func repair(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
        let result = try await runner.run(executable: SparseBundleCommandSet.diskutilPath,
                                          arguments: SparseBundleCommandSet.repairVolumeArguments(device: device),
                                          timeout: commandTimeout)
        if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
        return BackingHealthReport(
            status: result.status == 0 && !result.timedOut ? .clean : .dirty,
            toolUsed: "diskutil repairVolume",
            summary: result.combinedText
        )
    }

    func mount(_ volume: ProvisionedBackingVolume, at mountPoint: URL, requireOwnership: Bool) async throws {
        try await disk.mount(volume: volume.volumeUUID, at: mountPoint, requireOwnership: requireOwnership)
    }

    func unmount(at mountPoint: URL, force: Bool) async throws {
        try await disk.unmount(mountPoint: mountPoint, force: force)
    }

    /// A physical subvolume lives on a real disk; there is no image to detach.
    func detach(_ volume: ProvisionedBackingVolume, force: Bool) async throws {}

    func release(_ volume: ProvisionedBackingVolume,
                 requireUnmounted: Bool,
                 evidence: DiskUtility.DeletionAuthorizationEvidence?,
                 beforeRelease: @escaping @Sendable () throws -> Void) async throws {
        try await disk.deleteAPFSVolume(volume.volumeUUID,
                                        requireUnmounted: requireUnmounted,
                                        authorizationEvidence: evidence,
                                        beforeDeletion: beforeRelease)
    }

    /// A physical subvolume has no band directory, so nothing can be reclaimed.
    func evaluateCompactNeed(_ volume: ProvisionedBackingVolume, logicalUsedBytes: Int64) async throws -> CompactEvaluation {
        CompactEvaluation(logicalUsedBytes: logicalUsedBytes, bandsPhysicalBytes: logicalUsedBytes)
    }

    func reclaim(_ volume: ProvisionedBackingVolume,
                 passphrase: String?,
                 progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> BackingReclaimReport {
        throw BackingVolumeError.missingImagePath
    }

    private func readOnlyIntegrityCheck(device: String) async throws -> BackingHealthReport {
        if FileManager.default.isExecutableFile(atPath: SparseBundleCommandSet.fsckAPFSPath) {
            let result = try await runner.run(executable: SparseBundleCommandSet.fsckAPFSPath,
                                              arguments: SparseBundleCommandSet.readOnlyFsckArguments(device: device),
                                              timeout: commandTimeout)
            if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
            return Self.healthReport(toolUsed: "fsck_apfs", result: result)
        }
        let result = try await runner.run(executable: SparseBundleCommandSet.diskutilPath,
                                          arguments: SparseBundleCommandSet.verifyVolumeArguments(device: device),
                                          timeout: commandTimeout)
        if let running = result.runningProcess { throw ShellCommandUnconfirmedTermination(process: running) }
        return Self.healthReport(toolUsed: "diskutil verifyVolume", result: result)
    }

    static func healthReport(toolUsed: String, result: ShellCommandResult) -> BackingHealthReport {
        if result.timedOut {
            return BackingHealthReport(status: .unreadable, toolUsed: toolUsed, summary: result.combinedText)
        }
        guard result.status == 0 else {
            let summary = result.combinedText
            let lowered = summary.lowercased()
            let corrupt = ["corrupt", "invalid", "damaged", "unreadable"].contains { lowered.contains($0) }
            return BackingHealthReport(status: corrupt ? .corrupt : .dirty, toolUsed: toolUsed, summary: summary)
        }
        return BackingHealthReport(status: .clean, toolUsed: toolUsed, summary: result.combinedText)
    }
}
