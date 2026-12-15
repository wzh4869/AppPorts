//
//  BackingVolumeEngine.swift
//  AppPorts
//
//  Frozen Stage 2 shared contract protocols and value types for the dual-engine
//  (Physical APFS Subvolume + Native APFS .sparsebundle) architecture.
//

import Foundation

/// Exact-path mount granularity and image-location safety validator.
///
/// Contract requirements:
/// - MUST reuse `DataPathPolicy.evaluate(_:)` (exact-path locks only).
/// - MUST NEVER perform prefix/subtree denial on `~/Library/Containers`,
///   `~/Library/Group Containers`, or `<container>/Data`, because legitimate
///   sandboxed business subdirectories live beneath those paths.
/// - MUST additionally reject:
///   1. `.app` bundles and any path inside an `.app` bundle;
///   2. mount points overlapping existing managed paths via `DataPathTopology`;
///   3. sparsebundle image locations inside the user's home directory, inside
///      any managed mount point, or resolved through a symlink pointing back
///      to home/system roots.
protocol BackingMountRedLineValidating: Sendable {
    func validateMountPoint(_ mountPoint: URL, imageURL: URL?, existingManagedPaths: [String]) throws
}

/// Passphrase lifecycle abstraction for AES-256 encrypted `.sparsebundle` images.
/// Dedicated Keychain service: `com.appports.encrypted-sparse-image`, account: uppercased volumeUUID.
protocol SparseBundlePassphraseProviding: Sendable {
    func passphrase(forVolumeUUID uuid: String, interactive: Bool) throws -> String?
    func savePassphrase(_ passphrase: String, forVolumeUUID uuid: String, saveToKeychain: Bool) throws
    func removePassphrase(forVolumeUUID uuid: String)
}

/// Pure deterministic router selecting between physical APFS subvolume and `.sparsebundle` strategies.
protocol BackingRouteResolving: Sendable {
    func resolve(_ input: BackingRouteInput) -> BackingRouteDecision
}

/// Input parameters for provisioning a new backing volume (physical subvolume or sparsebundle).
struct BackingProvisionRequest: Sendable {
    let operationID: UUID
    let volumeName: String
    let dataBytes: Int64
    let strategy: BackingStorageStrategy
    let destination: URL
    let targetContainerUUID: String?
    let backingVolumeUUID: String?
    let passphrase: String?
    let savePassphraseToKeychain: Bool
    let poolPolicy: PoolPolicy

    init(
        operationID: UUID,
        volumeName: String,
        dataBytes: Int64,
        strategy: BackingStorageStrategy,
        destination: URL,
        targetContainerUUID: String? = nil,
        backingVolumeUUID: String? = nil,
        passphrase: String? = nil,
        savePassphraseToKeychain: Bool = false,
        poolPolicy: PoolPolicy = PoolPolicy()
    ) {
        self.operationID = operationID
        self.volumeName = volumeName
        self.dataBytes = max(0, dataBytes)
        self.strategy = strategy
        self.destination = destination
        self.targetContainerUUID = targetContainerUUID
        self.backingVolumeUUID = backingVolumeUUID
        self.passphrase = passphrase
        self.savePassphraseToKeychain = savePassphraseToKeychain
        self.poolPolicy = poolPolicy
    }
}

/// Identity and location metadata returned by `BackingVolumeEngine.provision(_:)`.
struct ProvisionedBackingVolume: Codable, Equatable, Sendable {
    let engine: BackingEngineKind
    let strategy: BackingStorageStrategy
    /// Unique APFS volume UUID (physical subvolume UUID or subvolume UUID inside `.sparsebundle`).
    let volumeUUID: String
    let volumeName: String
    let containerUUID: String?
    let imagePath: String?
    let imageRelativePath: String?
    /// Host external disk Volume UUID holding the `.sparsebundle` (nil for physical subvolumes).
    let backingVolumeUUID: String?
    /// Sanitized `smb://host/share` URL when the `.sparsebundle` lives on a network share (never contains a password).
    let networkShareURL: String?
    let poolID: UUID?
    let isEncrypted: Bool

    init(
        engine: BackingEngineKind,
        strategy: BackingStorageStrategy,
        volumeUUID: String,
        volumeName: String,
        containerUUID: String? = nil,
        imagePath: String? = nil,
        imageRelativePath: String? = nil,
        backingVolumeUUID: String? = nil,
        networkShareURL: String? = nil,
        poolID: UUID? = nil,
        isEncrypted: Bool = false
    ) {
        self.engine = engine
        self.strategy = strategy
        self.volumeUUID = volumeUUID
        self.volumeName = volumeName
        self.containerUUID = containerUUID
        self.imagePath = imagePath
        self.imageRelativePath = imageRelativePath
        self.backingVolumeUUID = backingVolumeUUID
        self.networkShareURL = networkShareURL
        self.poolID = poolID
        self.isEncrypted = isEncrypted
    }
}

/// Live device attachment metadata returned by `BackingVolumeEngine.attach(_:passphrase:)`.
struct AttachedBackingVolume: Equatable, Sendable {
    let volumeUUID: String
    let wholeDiskDevice: String?
    let physicalStoreDevice: String?
    let containerReference: String?
    let volumeDevice: String
    let existingMountPoint: String?
    let wasAlreadyAttached: Bool
}

/// Read-only or post-repair filesystem integrity report (`fsck_apfs -n` / `diskutil verifyVolume`).
struct BackingHealthReport: Equatable, Sendable {
    enum Status: String, Codable, Equatable, Sendable {
        case clean
        case dirty
        case corrupt
        case unreadable
    }

    let status: Status
    let toolUsed: String
    let summary: String
    let checkedAt: Date

    init(status: Status, toolUsed: String, summary: String, checkedAt: Date = Date()) {
        self.status = status
        self.toolUsed = toolUsed
        self.summary = summary
        self.checkedAt = checkedAt
    }
}

/// Decision calculation for automatic `hdiutil compact` reclamation.
/// Triggers only when reclaimable delta exceeds BOTH 2 GiB AND 20% of physical `bands/` usage.
struct CompactEvaluation: Equatable, Sendable {
    static let minimumReclaimableBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GiB
    static let minimumReclaimableRatio: Double = 0.20                  // 20%

    let logicalUsedBytes: Int64
    let bandsPhysicalBytes: Int64
    let reclaimableBytes: Int64
    let reclaimableRatio: Double
    let shouldCompact: Bool

    init(logicalUsedBytes: Int64, bandsPhysicalBytes: Int64) {
        let logical = max(0, logicalUsedBytes)
        let physical = max(0, bandsPhysicalBytes)
        let reclaimable = max(0, physical - logical)
        let ratio = physical > 0 ? Double(reclaimable) / Double(physical) : 0
        self.logicalUsedBytes = logical
        self.bandsPhysicalBytes = physical
        self.reclaimableBytes = reclaimable
        self.reclaimableRatio = ratio
        self.shouldCompact = reclaimable > Self.minimumReclaimableBytes && ratio > Self.minimumReclaimableRatio
    }
}

/// Summary produced after `hdiutil compact` completes.
struct BackingReclaimReport: Equatable, Sendable {
    let imagePath: String
    let beforeBytes: Int64
    let afterBytes: Int64
    let reclaimedBytes: Int64
    let completedAt: Date

    init(imagePath: String, beforeBytes: Int64, afterBytes: Int64, completedAt: Date = Date()) {
        self.imagePath = imagePath
        self.beforeBytes = max(0, beforeBytes)
        self.afterBytes = max(0, afterBytes)
        self.reclaimedBytes = max(0, beforeBytes - afterBytes)
        self.completedAt = completedAt
    }
}

/// Summary produced after `hdiutil resize` completes.
struct BackingResizeReport: Equatable, Sendable {
    let imagePath: String
    let beforeCapacityBytes: Int64
    let afterCapacityBytes: Int64
    let completedAt: Date

    init(imagePath: String, beforeCapacityBytes: Int64, afterCapacityBytes: Int64, completedAt: Date = Date()) {
        self.imagePath = imagePath
        self.beforeCapacityBytes = max(0, beforeCapacityBytes)
        self.afterCapacityBytes = max(0, afterCapacityBytes)
        self.completedAt = completedAt
    }
}

/// Structured engine errors (mapped to localized user guidance by the presentation/advisor layer).
enum BackingVolumeError: LocalizedError, Equatable, Sendable {
    case unsupportedStrategy(BackingStorageStrategy)
    case redLineViolation(String)
    case missingImagePath
    case imageNotFound(String)
    case bandSizeMismatch(expectedBytes: Int64, actualBytes: Int64?)
    case passphraseRequired(volumeUUID: String)
    case foreignMountDetected(volumeUUID: String, mountPoint: String)
    case dirtyImageBlocked(volumeUUID: String, summary: String)
    case imageUnderMaintenance(String)
    case imageStillAttached(String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedStrategy(let strategy):
            return "Unsupported backing strategy: \(strategy.rawValue)"
        case .redLineViolation(let reason):
            return reason
        case .missingImagePath:
            return "Missing sparsebundle image path."
        case .imageNotFound(let path):
            return "Sparsebundle image not found: \(path)"
        case .bandSizeMismatch(let expected, let actual):
            return "Band size mismatch: expected \(expected), got \(actual.map(String.init) ?? "nil")."
        case .passphraseRequired(let uuid):
            return "Passphrase required to unlock sparsebundle volume \(uuid)."
        case .foreignMountDetected(_, let mount):
            return "Sparsebundle volume is already mounted elsewhere: \(mount)"
        case .dirtyImageBlocked(_, let summary):
            return "Sparsebundle integrity check failed: \(summary)"
        case .imageUnderMaintenance(let path):
            return "Sparsebundle is under maintenance: \(path)"
        case .imageStillAttached(let path):
            return "Sparsebundle is still attached: \(path)"
        case .commandFailed(let detail):
            return detail
        }
    }
}

/// Unified low-level volume engine contract implemented by `APFSSubvolumeBackend` (struct)
/// and `SparseBundleBackend` (struct). Implementations must be value/reference types rather than
/// actors to avoid cross-isolation warnings when forwarding `DiskUtility.DeletionAuthorizationEvidence`.
protocol BackingVolumeEngine: Sendable {
    var kind: BackingEngineKind { get }

    func provision(_ request: BackingProvisionRequest) async throws -> ProvisionedBackingVolume
    func attach(_ volume: ProvisionedBackingVolume, passphrase: String?) async throws -> AttachedBackingVolume
    func verifyBeforeMount(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport
    func mount(_ volume: ProvisionedBackingVolume, at mountPoint: URL, requireOwnership: Bool) async throws
    func unmount(at mountPoint: URL, force: Bool) async throws
    func detach(_ volume: ProvisionedBackingVolume, force: Bool) async throws
    func release(
        _ volume: ProvisionedBackingVolume,
        requireUnmounted: Bool,
        evidence: DiskUtility.DeletionAuthorizationEvidence?,
        beforeRelease: @escaping @Sendable () throws -> Void
    ) async throws
    func evaluateCompactNeed(_ volume: ProvisionedBackingVolume, logicalUsedBytes: Int64) async throws -> CompactEvaluation
    func reclaim(
        _ volume: ProvisionedBackingVolume,
        passphrase: String?,
        progress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> BackingReclaimReport
    func resize(
        _ volume: ProvisionedBackingVolume,
        newCapacityGiB: Int,
        passphrase: String?
    ) async throws -> BackingResizeReport
    func repair(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport
}

extension BackingVolumeEngine {
    func resize(
        _ volume: ProvisionedBackingVolume,
        newCapacityGiB: Int,
        passphrase: String?
    ) async throws -> BackingResizeReport {
        throw BackingVolumeError.unsupportedStrategy(volume.strategy)
    }
}

/// Thread-safe default provider registry allowing default-constructed `ContainerVolumeMigrator`
/// and background `LaunchAgent` runs to resolve concrete Track M / Track G implementations
/// without circular compile-time coupling.
final class BackingEngineRuntimeDefaults: @unchecked Sendable {
    static let shared = BackingEngineRuntimeDefaults()

    private let lock = NSLock()
    private var routerFactory: (@Sendable () -> any BackingRouteResolving)?
    private var redLineValidatorFactory: (@Sendable () -> any BackingMountRedLineValidating)?
    private var passphraseProviderFactory: (@Sendable () -> any SparseBundlePassphraseProviding)?
    private var sparseBundleEngineFactory: (@Sendable (ContainerMountStore, DiskUtility) -> any BackingVolumeEngine)?

    func register(
        router: (@Sendable () -> any BackingRouteResolving)? = nil,
        redLineValidator: (@Sendable () -> any BackingMountRedLineValidating)? = nil,
        passphraseProvider: (@Sendable () -> any SparseBundlePassphraseProviding)? = nil,
        sparseBundleEngine: (@Sendable (ContainerMountStore, DiskUtility) -> any BackingVolumeEngine)? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        if let router { self.routerFactory = router }
        if let redLineValidator { self.redLineValidatorFactory = redLineValidator }
        if let passphraseProvider { self.passphraseProviderFactory = passphraseProvider }
        if let sparseBundleEngine { self.sparseBundleEngineFactory = sparseBundleEngine }
    }

    func resetForTesting() {
        lock.lock()
        defer { lock.unlock() }
        routerFactory = nil
        redLineValidatorFactory = nil
        passphraseProviderFactory = nil
        sparseBundleEngineFactory = nil
    }

    func makeRouter() -> (any BackingRouteResolving)? {
        let factory: (@Sendable () -> any BackingRouteResolving)? = {
            lock.lock(); defer { lock.unlock() }
            return routerFactory
        }()
        return factory?()
    }

    func makeRedLineValidator() -> (any BackingMountRedLineValidating)? {
        let factory: (@Sendable () -> any BackingMountRedLineValidating)? = {
            lock.lock(); defer { lock.unlock() }
            return redLineValidatorFactory
        }()
        return factory?()
    }

    func makePassphraseProvider() -> (any SparseBundlePassphraseProviding)? {
        let factory: (@Sendable () -> any SparseBundlePassphraseProviding)? = {
            lock.lock(); defer { lock.unlock() }
            return passphraseProviderFactory
        }()
        return factory?()
    }

    func makeSparseBundleEngine(store: ContainerMountStore, disk: DiskUtility) -> (any BackingVolumeEngine)? {
        let factory: (@Sendable (ContainerMountStore, DiskUtility) -> any BackingVolumeEngine)? = {
            lock.lock(); defer { lock.unlock() }
            return sparseBundleEngineFactory
        }()
        return factory?(store, disk)
    }
}
