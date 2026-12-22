//
//  BackingEngineRouter.swift
//  AppPorts
//
//  Pure, side-effect free routing between the physical APFS subvolume engine
//  and the native APFS sparsebundle engine.
//
// Note: APFS 卷与 64 MiB 稀疏映像双引擎路由及安全退盘闭环 — 见 .agents/notes/implemented/architecture/2026-12-12-dual-engine-apfs-and-sparsebundle.md
//

import Darwin
import Foundation

struct BackingEngineRouter: BackingRouteResolving {
    static let heavyCoreBundleIdentifiers: Set<String> = ["com.tencent.xinWeChat", "com.tencent.qq"]

    /// Does not read preferences, disk state or the mount store: the caller
    /// fills `BackingRouteInput` and passes the result as the single decision.
    func resolve(_ input: BackingRouteInput) -> BackingRouteDecision {
        guard input.destination != nil, let fileSystem = input.fileSystem, !input.isSystemRoot else {
            return .unavailable()
        }
        guard !input.isClassicModeEnabled else {
            return .unavailable(reason: .classicModeActive)
        }
        let heavy = Self.isHeavyCore(bundleIdentifier: input.bundleIdentifier, dataBytes: input.dataBytes, flagged: input.isHeavyCoreApp)
        var hardwareWarnings: [BackingRouteWarning] = []
        if input.isSolidState == false {
            hardwareWarnings.append(.mechanicalDrivePerformance)
        }
        if !fileSystem.isNetworkFileSystem {
            let measuredRates = [input.measuredReadMBPerSecond, input.measuredWriteMBPerSecond]
                .compactMap { $0 }
                .filter { $0.isFinite && $0 > 0 }
            if let lowestRate = measuredRates.min(), lowestRate < BackingRouteInput.slowDriveThresholdMBPerSecond {
                hardwareWarnings.append(.slowDriveSpeedPerformance)
            }
        }
        // Non-APFS and remote shares cannot host physical APFS subvolumes; use a managed sparsebundle.
        if !fileSystem.supportsPhysicalAPFSSubvolume || fileSystem.isNetworkFileSystem {
            var warnings: [BackingRouteWarning] = []
            if fileSystem.isNetworkFileSystem { warnings.append(.networkSingleMacWriterOnly) }
            if fileSystem == .hfsPlus { warnings.append(.hfsPlusConvertibleToAPFS) }
            if heavy { warnings.append(.heavyAppOnSparseBundlePerformance) }
            warnings.append(contentsOf: hardwareWarnings)
            let strategy: BackingStorageStrategy
            if input.wantsPerAppEncryption {
                strategy = .encryptedStandaloneSparseBundle
            } else if input.dataBytes > input.poolPolicy.maxBytes {
                strategy = .standaloneSparseBundle
            } else {
                strategy = .sharedPoolSparseBundle
            }
            return BackingRouteDecision(
                strategy: strategy,
                reason: input.wantsPerAppEncryption ? .perAppEncryption
                    : (fileSystem.isNetworkFileSystem ? .networkFileSystem : .nonAPFSFileSystem),
                warnings: warnings
            )
        }
        // On native APFS (including a mounted legacy App Library Image), never nest
        // a sparsebundle pool or impose a volume-count cutoff: APFS uses APFS volumes.
        if input.wantsPerAppEncryption {
            return BackingRouteDecision(strategy: .encryptedStandaloneSparseBundle, reason: .perAppEncryption, warnings: hardwareWarnings)
        }
        return BackingRouteDecision(strategy: .apfsSubvolume, reason: .defaultAPFS, warnings: hardwareWarnings)
    }

    static func isHeavyCore(bundleIdentifier: String?, dataBytes: Int64, flagged: Bool = false) -> Bool {
        if flagged || dataBytes >= BackingRouteInput.defaultHeavyCoreBytesThreshold { return true }
        guard let bundleIdentifier else { return false }
        let base = bundleIdentifier.split(separator: ".").prefix(3).joined(separator: ".")
        return heavyCoreBundleIdentifiers.contains(bundleIdentifier)
            || heavyCoreBundleIdentifiers.contains(where: { $0 == base })
    }

    static func detectFileSystem(at url: URL) -> BackingDestinationFileSystem? {
        var info = statfs()
        guard statfs(url.standardizedFileURL.path, &info) == 0 else { return nil }
        let type = withUnsafeBytes(of: &info.f_fstypename) { raw -> String in
            guard let base = raw.baseAddress else { return "" }
            return String(cString: base.assumingMemoryBound(to: CChar.self)).lowercased()
        }
        return fileSystem(forType: type, isLocal: info.f_flags & UInt32(MNT_LOCAL) != 0)
    }

    static func fileSystem(forType rawType: String, isLocal: Bool = true) -> BackingDestinationFileSystem {
        // A kernel mount flag outranks the type name: a remote mount never hosts a local physical APFS subvolume.
        guard isLocal else { return .network(rawType.uppercased()) }
        switch rawType.lowercased() {
        case "apfs": return .apfs
        case "hfs", "hfs+": return .hfsPlus
        case "exfat", "msdos", "msdosx", "fat": return .exFAT
        case "ntfs", "ufsd_ntfs", "ntfs-3g", "tuxera_ntfs": return .ntfs
        case "smbfs", "smb", "nfs", "afpfs", "afp", "webdav", "sshfs":
            return .network(rawType.uppercased())
        default:
            // User-space file systems may be local (macFUSE) or remote; trust the mount flags.
            return .other(rawType.lowercased())
        }
    }

    /// Logging is separate from `resolve` so routing stays deterministic and testable.
    func log(_ decision: BackingRouteDecision, input: BackingRouteInput, operationID: String? = nil) {
        var details: [(String, String?)] = [
            ("destination", input.destination?.path ?? ""),
            ("file_system", input.fileSystem?.displayName ?? ""),
            ("data_bytes", String(input.dataBytes)),
            ("heavy_core", String(Self.isHeavyCore(bundleIdentifier: input.bundleIdentifier, dataBytes: input.dataBytes, flagged: input.isHeavyCoreApp))),
            ("strategy", decision.strategy?.rawValue ?? "none"),
            ("reason", decision.reason.rawValue),
            ("warnings", decision.warnings.map(\.rawValue).joined(separator: ","))
        ]
        if let isSolidState = input.isSolidState {
            details.append(("solid_state", isSolidState ? "true" : "false"))
        }
        if let operationID { details.append(("operation_id", operationID)) }
        AppLogger.shared.logContext("挂载迁移存储引擎路由", details: details, level: decision.strategy == nil ? "WARN" : "INFO")
    }
}

/// Single construction point for the migrators used by the interface.
enum BackingEngineWiring {
    /// Default-constructed migrators (including background LaunchAgent runs)
    /// resolve the router, validator and passphrase provider through the registry.
    /// Safe to call repeatedly from any thread; `BackingEngineRuntimeDefaults` synchronizes writes.
    static func registerRuntimeDefaults() {
        BackingEngineRuntimeDefaults.shared.register(
            router: { BackingEngineRouter() },
            redLineValidator: { BackingMountRedLines() },
            passphraseProvider: { SparseBundleEncryptionService.shared },
            sparseBundleEngine: { store, disk in SparseBundleBackend(store: store, disk: disk) }
        )
    }

    static func redLineValidator(
        partialWeChatMigrationEnabled: Bool = false,
        weChatContainerIdentifier: String = PartialWeChatMigrationPolicy.bundleIdentifier
    ) -> BackingMountRedLines {
        BackingMountRedLines(partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
                             weChatContainerIdentifier: weChatContainerIdentifier)
    }

    static func migrator(
        encryption: APFSVolumeEncryption.Credentials? = nil,
        strategy: BackingStorageStrategy? = nil,
        partialWeChatMigrationEnabled: Bool = false,
        weChatContainerIdentifier: String = PartialWeChatMigrationPolicy.bundleIdentifier
    ) -> ContainerVolumeMigrator {
        registerRuntimeDefaults()
        let store = ContainerMountStore.shared
        return ContainerVolumeMigrator(
            store: store,
            partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
            weChatContainerIdentifier: weChatContainerIdentifier,
            encryption: encryption,
            backingRouter: BackingEngineRouter(),
            sparseBundleEngine: SparseBundleBackend(store: store, disk: DiskUtility()),
            passphraseProvider: SparseBundleEncryptionService.shared,
            redLineValidator: redLineValidator(partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
                                               weChatContainerIdentifier: weChatContainerIdentifier),
            backingStrategyOverride: strategy
        )
    }
}
