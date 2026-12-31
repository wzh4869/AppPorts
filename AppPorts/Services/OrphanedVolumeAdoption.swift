//
//  OrphanedVolumeAdoption.swift
//  AppPorts
//

import Darwin
import Foundation

/// 重建丢失的挂载台账。
///
/// `container-mounts.plist` 是自动重挂载的唯一依据：记录为零时 `remountAvailableRecords()`
/// 无事可做，`requiresAgent()` 也会让后台挂载代理把自己卸载掉。此时已在线的 AppPorts 卷只会停在
/// 系统自动挂载的 `/Volumes/AppPorts-*`，容器路径保持空目录，应用读不到任何数据。
/// 每个卷根都带着 `.appports-mount-metadata.plist`，所以台账可以从卷本身重建。
///
/// 这里只补记录、不新增挂载动作：写入后仍由 `ContainerVolumeMigrator.remountAvailableRecords()`
/// 走完整的安全检查去挂载。认领覆盖两种现场：
/// 1. 卷停在系统自动挂载位 `/Volumes/AppPorts-*`（断盘重插或重启后台账为空的常见现场）；
/// 2. 卷当前已经在 `marker.mountPointPath` 在位挂载（台账在盘在线期间被误删，即 H 类孤儿卷）。
///
/// 认领必须同时满足：
/// - 卷根标记是 AppPorts 自己写的（schemaVersion、managedBy、UUID、挂载点齐全，且与卷真实 UUID 一致）；
/// - 该卷 UUID 不在台账的任何记录里；
/// - 卷与外置盘主卷同属一个 APFS 容器 —— 证明它是物理子卷，而不是某个稀疏包镜像里的卷；
/// - 挂载点在用户主目录内：若是 `/Volumes/AppPorts-*` 候选卷，原挂载点必须不是挂载点且不存在或为空目录（绝不遮盖本地已有数据）；若已在位挂载，当前挂载路径必须与标记里的 `mountPointPath` 完全一致；
/// - 挂载点通过现有的迁移策略与重叠检查。
enum OrphanedVolumeAdoption {
    static let managedIdentifier = "com.shimoko.AppPorts"
    static let markerFileName = ContainerVolumeMigrator.volumeMarkerFileName
    static let volumeNamePrefix = "AppPorts-"

    struct MountedVolume: Sendable, Equatable {
        let device: String
        let mountPath: String
        var volumeName: String? = nil
        var volumeUUID: String? = nil
    }

    enum CandidateKind: Sendable, Equatable {
        case autoMounted
        case inPlaceMounted
    }

    struct Marker: Sendable, Equatable {
        let appName: String
        let dataDirType: String
        let mountPointPath: String
        let volumeUUID: String
        let createdAt: Date
    }

    enum SkipReason: Sendable, Equatable {
        case inventoryUnavailable(String)
        case ledgerUnreadable(String)
        case markerUnreadable
        case volumeAlreadyRecorded(String)
        case externalRootUnresolved
        case mountPointOutsideHome
        case mountPointRejected(String)
        case policyRejected(String)
        case overlapRejected(String)
        case blockedByEjection
        case recordRejected(String)

        var detail: String {
            switch self {
            case .inventoryUnavailable(let reason): return "inventory_unavailable: \(reason)"
            case .ledgerUnreadable(let reason): return "ledger_unreadable: \(reason)"
            case .markerUnreadable: return "marker_unreadable"
            case .volumeAlreadyRecorded(let uuid): return "volume_already_recorded: \(uuid)"
            case .externalRootUnresolved: return "external_root_unresolved"
            case .mountPointOutsideHome: return "mount_point_outside_home"
            case .mountPointRejected(let reason): return "mount_point_rejected: \(reason)"
            case .policyRejected(let reason): return "policy_rejected: \(reason)"
            case .overlapRejected(let reason): return "overlap_rejected: \(reason)"
            case .blockedByEjection: return "blocked_by_ejection"
            case .recordRejected(let reason): return "record_rejected: \(reason)"
            }
        }
    }

    struct Skip: Sendable, Equatable {
        let volume: String
        let reason: SkipReason
    }

    struct Outcome: Sendable {
        let adopted: [ContainerMountRecord]
        let skipped: [Skip]
    }

    // MARK: - 入口

    /// 必须在持有 OperationLock 的情况下调用：认领会写台账，随后的挂载也要用同一把锁。
    @discardableResult
    static func adopt(
        store: ContainerMountStore = .shared,
        safety: DataOperationSafety? = nil,
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory()),
        ejection: DiskEjectionPauseStore.Snapshot? = nil,
        autoMountRoot: String = ContainerVolumeMigrator.autoMountRoot,
        mountedVolumes: () throws -> [MountedVolume] = { try liveMountedVolumes() },
        readMarker: (URL) -> Marker? = { readMarker(at: $0) }
    ) -> Outcome {
        let volumes: [MountedVolume]
        do { volumes = try mountedVolumes() }
        catch {
            return fail(.init(volume: "-", reason: .inventoryUnavailable(String(describing: error))))
        }

        let inspection: ContainerMountStore.Inspection
        do { inspection = try store.recordsForInspection() }
        catch {
            return fail(.init(volume: "-", reason: .ledgerUnreadable(String(describing: error))))
        }
        // 台账读得通但自相矛盾时不能写：补记录会覆盖掉仍在解释既有状态的事实。
        if let validationError = inspection.validationError {
            return fail(.init(volume: "-", reason: .ledgerUnreadable(String(describing: validationError))))
        }

        let safety = safety ?? DataOperationSafety(homeDirectory: homeDirectory, store: store)
        var known = knownVolumeUUIDs(inspection)
        let home = homeDirectory.standardizedFileURL
        var adopted: [ContainerMountRecord] = []
        var skipped: [Skip] = []

        for volume in volumes {
            guard let kind = candidateKind(volume, autoMountRoot: autoMountRoot, homeDirectory: home) else {
                continue
            }
            if let actualUUID = volume.volumeUUID, !actualUUID.isEmpty,
               known.contains(actualUUID.uppercased()) {
                skipped.append(.init(volume: volume.mountPath, reason: .volumeAlreadyRecorded(actualUUID)))
                continue
            }
            let volumeRoot = URL(fileURLWithPath: volume.mountPath)
            guard let marker = readMarker(volumeRoot) else {
                skipped.append(.init(volume: volume.mountPath, reason: .markerUnreadable)); continue
            }
            if let actualUUID = volume.volumeUUID, !actualUUID.isEmpty,
               actualUUID.caseInsensitiveCompare(marker.volumeUUID) != .orderedSame {
                skipped.append(.init(volume: volume.mountPath, reason: .markerUnreadable)); continue
            }
            guard !known.contains(marker.volumeUUID.uppercased()) else {
                skipped.append(.init(volume: volume.mountPath, reason: .volumeAlreadyRecorded(marker.volumeUUID))); continue
            }
            guard let externalRootPath = externalRoot(for: volume, in: volumes, autoMountRoot: autoMountRoot) else {
                skipped.append(.init(volume: volume.mountPath, reason: .externalRootUnresolved)); continue
            }
            let mountPoint = URL(fileURLWithPath: marker.mountPointPath)
            guard DataPathTopology.relationship(mountPoint.path, home.path) == .descendant else {
                skipped.append(.init(volume: volume.mountPath, reason: .mountPointOutsideHome)); continue
            }
            switch kind {
            case .autoMounted:
                if case .rejected(let reason) = inspectMountPoint(mountPoint) {
                    skipped.append(.init(volume: volume.mountPath, reason: .mountPointRejected(reason))); continue
                }
            case .inPlaceMounted:
                guard DiskEjectionController.standardizedPath(volume.mountPath)
                        == DiskEjectionController.standardizedPath(marker.mountPointPath) else {
                    skipped.append(.init(volume: volume.mountPath, reason: .mountPointRejected("mounted_at_unexpected_path")))
                    continue
                }
            }
            let bundleIdentifier = containerIdentifier(forMountPointPath: marker.mountPointPath, homeDirectory: home)
            do { try safety.requireExistingMigrationPolicy(at: mountPoint, bundleIdentifier: bundleIdentifier) }
            catch {
                skipped.append(.init(volume: volume.mountPath, reason: .policyRejected(String(describing: error)))); continue
            }
            do { try safety.requireNoOverlap(at: mountPoint) }
            catch {
                skipped.append(.init(volume: volume.mountPath, reason: .overlapRejected(String(describing: error)))); continue
            }

            let resolvedVolumeName: String
            if let knownName = volume.volumeName, !knownName.isEmpty {
                resolvedVolumeName = knownName
            } else {
                resolvedVolumeName = volumeRoot.lastPathComponent
            }

            let record = ContainerMountRecord(
                appName: marker.appName,
                bundleIdentifier: bundleIdentifier,
                dataDirType: marker.dataDirType,
                mountPointPath: marker.mountPointPath,
                volumeUUID: marker.volumeUUID,
                volumeName: resolvedVolumeName,
                externalRootPath: externalRootPath,
                createdAt: marker.createdAt
            )
            if let ejection, ejection.blocks(volumeUUIDs: [record.volumeUUID],
                                             paths: [record.mountPointPath, record.externalRootPath]) {
                skipped.append(.init(volume: volume.mountPath, reason: .blockedByEjection)); continue
            }
            do { try store.upsert(record) }
            catch {
                skipped.append(.init(volume: volume.mountPath, reason: .recordRejected(String(describing: error)))); continue
            }
            known.insert(record.volumeUUID.uppercased())
            adopted.append(record)
        }

        log(adopted: adopted, skipped: skipped)
        return Outcome(adopted: adopted, skipped: skipped)
    }

    private static func fail(_ skip: Skip) -> Outcome {
        log(adopted: [], skipped: [skip])
        return Outcome(adopted: [], skipped: [skip])
    }

    private static func log(adopted: [ContainerMountRecord], skipped: [Skip]) {
        let notableSkips = skipped.filter {
            if case .volumeAlreadyRecorded = $0.reason { return false }
            return true
        }
        guard !adopted.isEmpty || !notableSkips.isEmpty else { return }
        AppLogger.shared.logContext(
            adopted.isEmpty ? "未认领未入账的容器卷" : "已认领未入账的容器卷",
            details: [
                ("adopted", String(adopted.count)),
                ("skipped", notableSkips.map { "\($0.volume) → \($0.reason.detail)" }.joined(separator: "; "))
            ]
        )
    }

    // MARK: - 卷与外部根

    static func liveMountedVolumes(
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory()),
        autoMountRoot: String = ContainerVolumeMigrator.autoMountRoot
    ) throws -> [MountedVolume] {
        let normalizedHome = homeDirectory.standardizedFileURL.path
        let normalizedAutoRoot = URL(fileURLWithPath: autoMountRoot).standardizedFileURL.path
        return try DiskUtility.kernelMountTable()
            .map { device, mountPath -> MountedVolume in
                let normalizedMount = DiskEjectionController.standardizedPath(mountPath)
                let shouldProbeMetadata = normalizedMount.hasPrefix(normalizedAutoRoot + "/")
                    || DataPathTopology.relationship(normalizedMount, normalizedHome) == .descendant
                var volumeName: String?
                var volumeUUID: String?
                if shouldProbeMetadata {
                    let values = try? URL(fileURLWithPath: normalizedMount)
                        .resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey])
                    volumeName = values?.volumeName
                    volumeUUID = values?.volumeUUIDString
                }
                return MountedVolume(
                    device: device,
                    mountPath: mountPath,
                    volumeName: volumeName,
                    volumeUUID: volumeUUID
                )
            }
            .sorted { $0.mountPath < $1.mountPath }
    }

    /// 兼容原有签名：判断卷是否停在系统自动挂载位 `/Volumes/AppPorts-*`。
    static func isCandidate(_ volume: MountedVolume, autoMountRoot: String) -> Bool {
        let root = URL(fileURLWithPath: autoMountRoot).standardizedFileURL.path
        guard volume.mountPath.hasPrefix(root + "/") else { return false }
        let name = volume.volumeName ?? URL(fileURLWithPath: volume.mountPath).lastPathComponent
        return name.hasPrefix(volumeNamePrefix)
    }

    /// 判断候选卷类型：既覆盖 `/Volumes/AppPorts-*` 滞留卷，也覆盖已在主目录原位挂载的 H 类卷。
    static func candidateKind(
        _ volume: MountedVolume,
        autoMountRoot: String,
        homeDirectory: URL
    ) -> CandidateKind? {
        if isCandidate(volume, autoMountRoot: autoMountRoot) {
            return .autoMounted
        }
        let homePath = homeDirectory.standardizedFileURL.path
        guard DataPathTopology.relationship(volume.mountPath, homePath) == .descendant,
              let volumeName = volume.volumeName,
              volumeName.hasPrefix(volumeNamePrefix) else {
            return nil
        }
        return .inPlaceMounted
    }

    /// 同容器里挂在 `/Volumes/` 下且编号最小的非 AppPorts 卷就是这块盘的主卷，也就是用户当初选的外部存储根目录。
    /// 找不到同容器的主卷说明这个卷多半来自某个已挂载的镜像，不能当成物理子卷认领。
    static func externalRoot(for volume: MountedVolume, in volumes: [MountedVolume], autoMountRoot: String) -> String? {
        guard let base = containerDeviceBase(volume.device) else { return nil }
        let root = URL(fileURLWithPath: autoMountRoot).standardizedFileURL.path
        let siblings = volumes.filter { candidate in
            guard containerDeviceBase(candidate.device) == base else { return false }
            guard candidate.mountPath.hasPrefix(root + "/") else { return false }
            if let name = candidate.volumeName, name.hasPrefix(SparseBundleBackend.poolNamePrefix) {
                return false
            }
            return !isCandidate(candidate, autoMountRoot: autoMountRoot)
        }
        let main = siblings.min { lhs, rhs in
            let left = sliceIndex(lhs.device) ?? Int.max
            let right = sliceIndex(rhs.device) ?? Int.max
            return left == right ? lhs.mountPath < rhs.mountPath : left < right
        }
        return main?.mountPath
    }

    static func containerDeviceBase(_ device: String) -> String? {
        guard device.hasPrefix("/dev/disk"), let separator = sliceSeparatorIndex(device) else { return nil }
        return String(device[device.startIndex..<separator])
    }

    static func sliceIndex(_ device: String) -> Int? {
        guard device.hasPrefix("/dev/disk"), let separator = sliceSeparatorIndex(device) else { return nil }
        return Int(device[device.index(after: separator)...])
    }

    private static func sliceSeparatorIndex(_ device: String) -> String.Index? {
        guard let separator = device.lastIndex(of: "s"), separator > device.startIndex else { return nil }
        let suffix = device[device.index(after: separator)...]
        guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber) else { return nil }
        return separator
    }

    // MARK: - 标记

    static func readMarker(at volumeRoot: URL) -> Marker? {
        let url = volumeRoot.appendingPathComponent(markerFileName)
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= 65536 else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
        let count = bytes.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
        guard count == bytes.count,
              let value = try? PropertyListSerialization.propertyList(from: Data(bytes), format: nil) as? [String: Any],
              value["schemaVersion"] as? Int == 1,
              value["managedBy"] as? String == managedIdentifier,
              let uuid = value["volumeUUID"] as? String, !uuid.isEmpty,
              let path = value["mountPointPath"] as? String, path.hasPrefix("/"),
              URL(fileURLWithPath: path).standardizedFileURL.path == path,
              let dataDirType = value["dataDirType"] as? String, DataDirType(rawValue: dataDirType) != nil,
              let appName = value["appName"] as? String, !appName.isEmpty,
              let createdAt = value["createdAt"] as? Date else { return nil }
        return Marker(appName: appName, dataDirType: dataDirType, mountPointPath: path,
                      volumeUUID: uuid, createdAt: createdAt)
    }

    // MARK: - 挂载点

    enum MountPointState: Sendable, Equatable {
        case adoptable
        case rejected(String)
    }

    static func inspectMountPoint(_ url: URL) -> MountPointState {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            return errno == ENOENT ? .adoptable : .rejected("unreadable")
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { return .rejected("not_a_directory") }
        if DiskUtility.isMountPoint(url) { return .rejected("already_a_mount_point") }
        // 离线保护态（0 或 0500）读不出内容，但正是「卷还没接回」的样子，交给现有租约处理。
        if MountPointLease.isProtectedMode(info.st_mode & 0o7777) { return .adoptable }
        return isEmptyDirectory(url) ? .adoptable : .rejected("not_empty")
    }

    private static func isEmptyDirectory(_ url: URL) -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        guard let directory = fdopendir(descriptor) else { close(descriptor); return false }
        defer { closedir(directory) }
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            guard name == "." || name == ".." else { return false }
            errno = 0
        }
        return errno == 0
    }

    /// 容器路径里的 Bundle ID。仅针对 `Library/Containers/<bundleID>`；
    /// `Group Containers/<groupID>` 是应用组标识而非单个 App 的 Bundle ID，不能写入 `bundleIdentifier`
    /// 否则遗留数据卷检测会用组 ID 查不到已安装 App 而误报可删除。
    static func containerIdentifier(forMountPointPath path: String, homeDirectory: URL) -> String? {
        let components = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        let home = homeDirectory.standardizedFileURL.pathComponents
        guard components.starts(with: home) else { return nil }
        let relative = Array(components.dropFirst(home.count))
        guard relative.count >= 3, relative[0] == "Library",
              relative[1] == "Containers" else { return nil }
        let identifier = relative[2]
        guard !identifier.isEmpty, identifier != ".", identifier != ".." else { return nil }
        return identifier
    }

    // MARK: - 台账里已经认得的卷

    static func knownVolumeUUIDs(_ inspection: ContainerMountStore.Inspection) -> Set<String> {
        var known: Set<String> = []
        func remember(_ uuid: String?) {
            if let uuid, !uuid.isEmpty { known.insert(uuid.uppercased()) }
        }
        for record in inspection.mounts {
            remember(record.volumeUUID)
            remember(record.backingVolumeUUID)
        }
        for cleanup in inspection.cleanups { remember(cleanup.mountRecord.volumeUUID) }
        for transfer in inspection.transfers {
            remember(transfer.createdVolumeUUID)
            remember(transfer.sourceIdentity.volumeUUID)
            remember(transfer.destinationIdentity?.volumeUUID)
            remember(transfer.destinationVolumeUUID)
            remember(transfer.recoveryMountRecord?.volumeUUID)
        }
        for material in inspection.preservedMaterials {
            remember(material.volumeUUID)
            remember(material.recoveryRecord?.sourceIdentity.volumeUUID)
            remember(material.recoveryRecord?.recoveryMountRecord?.volumeUUID)
        }
        for pool in inspection.pools {
            pool.volumeUUIDs.forEach { remember($0) }
            remember(pool.backingVolumeUUID)
        }
        return known
    }
}
