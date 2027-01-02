//
//  SparseBundleCommandSet.swift
//  AppPorts
//
//  Pure argv builders and plist readers for the native APFS `.sparsebundle`
//  engine. Keeping every command shape here lets the tests assert the exact
//  argument array without touching a real disk.
//

import Foundation

struct SparseBundleCommandSet: Sendable {
    static let hdiutilPath = "/usr/bin/hdiutil"
    static let diskutilPath = DiskUtility.diskutilPath
    static let fsckAPFSPath = "/sbin/fsck_apfs"
    /// APFS container entity inside an attached image.
    static let apfsContainerContentHint = "EF57347C-0000-11AA-AA11-00306543ECAC"
    /// Physical store entity inside an attached image. `hdiutil attach` and
    /// `hdiutil info` name it differently.
    static let appleAPFSContentHint = "Apple_APFS"
    static let apfsPhysicalStoreContentHint = "7C3457EF-0000-11AA-AA11-00306543ECAC"
    /// APFS volume entity. `hdiutil attach` also reports `volume-kind`, while
    /// `hdiutil info` only reports this content hint.
    static let apfsVolumeContentHint = "41504653-0000-11AA-AA11-00306543ECAC"

    /// True when a `hdiutil` system entity is an APFS volume.
    static func isAPFSVolume(_ entity: [String: Any]) -> Bool {
        if let kind = entity["volume-kind"] as? String, kind.lowercased() == "apfs" { return true }
        return entity["content-hint"] as? String == apfsVolumeContentHint
    }

    /// True when a `hdiutil` system entity is the image's APFS physical store.
    static func isAPFSPhysicalStore(_ entity: [String: Any]) -> Bool {
        guard let hint = entity["content-hint"] as? String else { return false }
        return hint == appleAPFSContentHint || hint == apfsPhysicalStoreContentHint
    }

    /// `hdiutil -imagekey sparse-band-size` counts 512-byte sectors.
    let bandSizeSectors: Int

    init(bandSizeSectors: Int = PoolPolicy.defaultBandSizeSectors) {
        self.bandSizeSectors = max(2048, bandSizeSectors)
    }

    var bandSizeBytes: Int64 { Int64(bandSizeSectors) * 512 }

    // MARK: - hdiutil

    func createArguments(sizeGiB: Int, volumeName: String, imagePath: String, encrypted: Bool) -> [String] {
        var arguments = [
            "create",
            "-size", "\(max(1, sizeGiB))g",
            "-type", "SPARSEBUNDLE",
            "-fs", "APFS",
            "-volname", volumeName,
            "-imagekey", "sparse-band-size=\(bandSizeSectors)"
        ]
        if encrypted { arguments += ["-encryption", "AES-256", "-stdinpass"] }
        arguments.append(imagePath)
        return arguments
    }

    func attachArguments(imagePath: String, encrypted: Bool) -> [String] {
        var arguments = ["attach", imagePath, "-plist", "-nobrowse", "-nomount"]
        if encrypted { arguments.append("-stdinpass") }
        return arguments
    }

    static let infoArguments = ["info", "-plist"]

    func detachArguments(device: String, force: Bool) -> [String] {
        force ? ["detach", device, "-force"] : ["detach", device]
    }

    func compactArguments(imagePath: String, encrypted: Bool) -> [String] {
        var arguments = ["compact"]
        if encrypted { arguments.append("-stdinpass") }
        arguments += [imagePath, "-batteryallowed"]
        return arguments
    }

    /// `hdiutil resize -size` only ever grows a sparsebundle; callers must
    /// compare against the current virtual capacity first.
    func resizeArguments(imagePath: String, newCapacityGiB: Int, encrypted: Bool) -> [String] {
        var arguments = ["resize", "-size", "\(max(1, newCapacityGiB))g"]
        if encrypted { arguments.append("-stdinpass") }
        arguments.append(imagePath)
        return arguments
    }

    // MARK: - diskutil

    static func addVolumeArguments(containerReference: String, volumeName: String) -> [String] {
        ["apfs", "addVolume", containerReference, "APFS", volumeName, "-nomount"]
    }
    static func deleteVolumeArguments(device: String) -> [String] { ["apfs", "deleteVolume", device] }
    static func verifyVolumeArguments(device: String) -> [String] { ["verifyVolume", device] }
    static func repairVolumeArguments(device: String) -> [String] { ["repairVolume", device] }

    // MARK: - fsck_apfs

    /// `fsck_apfs` opens its argument literally, so a bare identifier fails
    /// with ENOENT. `diskutil` accepts both forms.
    static func readOnlyFsckArguments(device: String, live: Bool = false) -> [String] {
        ["-n"] + (live ? ["-l"] : []) + [device.hasPrefix("/") ? device : "/dev/" + device]
    }

    // MARK: - Credentials

    /// NUL-terminated so `hdiutil -stdinpass` reads exactly one passphrase.
    /// A passphrase never reaches argv and is never logged.
    static func passphraseInput(_ passphrase: String) -> Data {
        Data((passphrase + "\0").utf8)
    }

    // MARK: - Bundle inspection

    /// `Info.plist` records the band size in bytes, not sectors.
    static func readBandSizeBytes(bundleURL: URL) -> Int64? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let value = plist["band-size"] as? NSNumber else { return nil }
        return value.int64Value
    }

    /// Physical bytes currently occupied by the image's bands. Read-only and
    /// tolerant of an image whose band directory is not materialized yet.
    static func bandsPhysicalBytes(bundleURL: URL) -> Int64 {
        let bandsURL = bundleURL.appendingPathComponent("bands", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: bandsURL.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let enumerator = FileManager.default.enumerator(
                at: bandsURL,
                includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey],
                options: []
              ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// Virtual (logical) capacity recorded in `Info.plist`. Grows only through
    /// `hdiutil resize`; physical band usage is reported separately.
    static func readVirtualCapacityBytes(bundleURL: URL) -> Int64? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: infoURL),
              let plist = propertyList(data),
              let value = plist["size"] as? NSNumber else { return nil }
        return value.int64Value
    }

    static func propertyList(_ data: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
    }

    static func deviceIdentifier(_ entry: Any?) -> String? {
        guard let entry = entry as? String, !entry.isEmpty else { return nil }
        return entry.hasPrefix("/dev/") ? String(entry.dropFirst(5)) : entry
    }

    // MARK: - Virtual capacity

    static let bytesPerGiB: Int64 = 1_073_741_824
    static let bytesPerMiB: Int64 = 1_048_576

    /// Physical host volume capacity snapshot used to bound sparsebundle sizing
    /// honestly so virtual ceilings never over-promise beyond what the host disk can hold.
    struct HostStorageCapacity: Equatable, Sendable {
        let totalBytes: Int64?
        let availableBytes: Int64?

        static let unknown = HostStorageCapacity(totalBytes: nil, availableBytes: nil)
    }

    /// Reads total/available bytes from the nearest existing directory ancestor.
    static func hostStorageCapacity(for url: URL) -> HostStorageCapacity {
        var probe = url.standardizedFileURL
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        guard let values = try? probe.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]) else {
            return .unknown
        }
        let total = values.volumeTotalCapacity.map(Int64.init).flatMap { $0 > 0 ? $0 : nil }
        let available = values.volumeAvailableCapacity.map(Int64.init).flatMap { $0 >= 0 ? $0 : nil }
        return HostStorageCapacity(totalBytes: total, availableBytes: available)
    }

    /// Virtual-capacity pressure inside one `.sparsebundle`. `usedBytes` is the
    /// APFS logical usage measured while the volume was mounted (falling back to
    /// physical band usage only when no logical sample exists).
    struct VirtualCapacityStatus: Equatable, Sendable {
        let virtualCapacityBytes: Int64
        let usedBytes: Int64

        var usageRatio: Double {
            virtualCapacityBytes > 0 ? min(1.0, Double(max(0, usedBytes)) / Double(virtualCapacityBytes)) : 0
        }

        var remainingBytes: Int64 {
            max(0, virtualCapacityBytes - max(0, usedBytes))
        }

        /// UI orange warning threshold (slightly tighter than the 80% auto-expand
        /// trigger so detached pre-mount expansion resolves pressure before the user
        /// ever has to act manually).
        static let warningThresholdRatio: Double = 0.85
        static let warningMinRemainingBytes: Int64 = 16 * SparseBundleCommandSet.bytesPerGiB

        var isNearCeiling: Bool {
            guard virtualCapacityBytes > 0 else { return false }
            if usageRatio >= Self.warningThresholdRatio { return true }
            return virtualCapacityBytes >= 32 * SparseBundleCommandSet.bytesPerGiB
                && remainingBytes < Self.warningMinRemainingBytes
        }
    }

    /// Result of evaluating whether a detached, clean `.sparsebundle` should
    /// silently expand its virtual capacity before mounting or during idle maintenance.
    enum AutoExpandDecision: Equatable, Sendable {
        case noExpansionNeeded
        case atHardCeiling
        case insufficientHostSpace
        case expand(currentGiB: Int, targetGiB: Int)
    }

    static let autoExpandTriggerRatio: Double = 0.80
    static let autoExpandMinRemainingBytes: Int64 = 20 * bytesPerGiB
    static let autoExpandMinHostAvailableBytes: Int64 = 512 * bytesPerMiB
    static let autoExpandMaxHostReserveBytes: Int64 = 4 * bytesPerGiB

    /// Rounds a virtual capacity upward to clean human-readable multiples that are
    /// always exact multiples of the 64 MiB band size.
    static func alignCapacityGiB(_ rawGiB: Int) -> Int {
        let clamped = max(1, min(PoolPolicy.hardMaximumSparseCapacityGiB, rawGiB))
        let step: Int
        switch clamped {
        case ..<256: step = 32
        case ..<1024: step = 128
        default: step = 512
        }
        return min(PoolPolicy.hardMaximumSparseCapacityGiB, ((clamped + step - 1) / step) * step)
    }

    /// Computes initial virtual capacity for a newly created `.sparsebundle`.
    /// When `policy.adaptiveInitialCapacity` is enabled, aligns honestly with host
    /// volume headroom (`100 GiB ... 2 TiB`) while preserving generous headroom for
    /// large initial migrations and zero extra disk usage.
    static func initialCapacityGiB(
        dataBytes: Int64,
        host: HostStorageCapacity,
        policy: PoolPolicy
    ) -> Int {
        let neededGiB = Int((Double(max(0, dataBytes)) / Double(bytesPerGiB)).rounded(.up))
        guard policy.adaptiveInitialCapacity else {
            return max(1, min(PoolPolicy.hardMaximumSparseCapacityGiB, max(policy.sparseCapacityGiB, neededGiB)))
        }
        let minNeededGiB = max(32, max(Int((Double(neededGiB) * 1.5).rounded(.up)), neededGiB + 32))
        let hostHonestGiB: Int
        if let totalBytes = host.totalBytes, totalBytes > 0 {
            let totalGiB = max(1, Int(totalBytes / bytesPerGiB))
            let availGiB = host.availableBytes.map { max(0, Int($0 / bytesPerGiB)) } ?? totalGiB
            hostHonestGiB = min(
                PoolPolicy.defaultAdaptiveMaxGiB,
                min(totalGiB, max(policy.sparseCapacityGiB, availGiB))
            )
        } else {
            hostHonestGiB = max(policy.sparseCapacityGiB, PoolPolicy.fallbackUnknownHostGiB)
        }
        let rawGiB = max(minNeededGiB, hostHonestGiB)
        if let totalBytes = host.totalBytes, totalBytes > 0 {
            let totalGiB = max(1, Int(totalBytes / bytesPerGiB))
            if rawGiB >= totalGiB {
                // Large single migration exceeding host total still gets minNeededGiB (capped at hard max);
                // otherwise stay honest within the host disk's real total capacity.
                return min(PoolPolicy.hardMaximumSparseCapacityGiB, max(minNeededGiB, totalGiB))
            }
            if rawGiB == hostHonestGiB && hostHonestGiB < PoolPolicy.defaultAdaptiveMaxGiB {
                // Keep exact host-derived value (e.g. 100 GiB on a low-free-space 2 TB drive,
                // or 200 GiB on a 256 GB USB stick) instead of rounding up past free space.
                return min(PoolPolicy.hardMaximumSparseCapacityGiB, rawGiB)
            }
            return min(PoolPolicy.hardMaximumSparseCapacityGiB, min(totalGiB, alignCapacityGiB(rawGiB)))
        }
        return min(PoolPolicy.hardMaximumSparseCapacityGiB, alignCapacityGiB(rawGiB))
    }

    /// Evaluates whether a detached `.sparsebundle` should automatically expand.
    /// Uses dual triggers (`>= 80%` load OR `< 20 GiB` remaining on `>= 32 GiB` images),
    /// geometric doubling (`O(log N)` resizes targeting ~50% post-load), physical
    /// reachable-space capping (`bands + hostAvail - reserve`), and anti-thrash minimum gain.
    static func evaluateAutoExpand(
        virtualCapacityBytes: Int64,
        usedBytes: Int64,
        bandsPhysicalBytes: Int64,
        host: HostStorageCapacity
    ) -> AutoExpandDecision {
        guard virtualCapacityBytes > 0 else { return .noExpansionNeeded }
        let safeUsed = max(0, usedBytes)
        let ratio = Double(safeUsed) / Double(virtualCapacityBytes)
        let remaining = max(0, virtualCapacityBytes - safeUsed)
        let lowRemaining = virtualCapacityBytes >= 32 * bytesPerGiB && remaining < autoExpandMinRemainingBytes
        guard ratio >= autoExpandTriggerRatio || lowRemaining else {
            return .noExpansionNeeded
        }
        let currentGiB = max(1, Int((Double(virtualCapacityBytes) / Double(bytesPerGiB)).rounded(.up)))
        guard currentGiB < PoolPolicy.hardMaximumSparseCapacityGiB else {
            return .atHardCeiling
        }
        let alignedTargetGiB = geometricTargetCapacityGiB(currentGiB: currentGiB, usedBytes: safeUsed)
        let targetGiB: Int
        if let avail = host.availableBytes {
            guard avail >= autoExpandMinHostAvailableBytes else {
                return .insufficientHostSpace
            }
            let reserve = min(autoExpandMaxHostReserveBytes, avail / 10)
            let reachableBytes = max(0, bandsPhysicalBytes) + max(0, avail - reserve)
            let reachableGiB = Int(reachableBytes / bytesPerGiB)
            let hostTotalGiB = host.totalBytes.map { max(1, Int($0 / bytesPerGiB)) }
                ?? PoolPolicy.hardMaximumSparseCapacityGiB
            let capGiB = min(PoolPolicy.hardMaximumSparseCapacityGiB, min(hostTotalGiB, reachableGiB))
            targetGiB = min(alignedTargetGiB, capGiB)
        } else {
            let hostTotalGiB = host.totalBytes.map { max(1, Int($0 / bytesPerGiB)) }
                ?? PoolPolicy.hardMaximumSparseCapacityGiB
            targetGiB = min(alignedTargetGiB, hostTotalGiB)
        }
        let minGainGiB = currentGiB < 32 ? 1 : max(16, currentGiB / 10)
        guard targetGiB - currentGiB >= minGainGiB else {
            return .insufficientHostSpace
        }
        return .expand(currentGiB: currentGiB, targetGiB: targetGiB)
    }

    private static func geometricTargetCapacityGiB(currentGiB: Int, usedBytes: Int64) -> Int {
        let usedGiB = Int((Double(max(0, usedBytes)) / Double(bytesPerGiB)).rounded(.up))
        if currentGiB < 32 {
            let raw = max(currentGiB * 2, max(usedGiB * 2, currentGiB + 2))
            return min(PoolPolicy.hardMaximumSparseCapacityGiB, raw)
        }
        let raw = max(
            Int((Double(currentGiB) * 1.5).rounded(.up)),
            max(usedGiB * 2, currentGiB + 64)
        )
        return alignCapacityGiB(raw)
    }

    /// Next capacity step that leaves ~50% headroom using the same geometric scaling
    /// as automatic expansion. Bounded by host total/reachable space when supplied
    /// unless doing so would fail to exceed `currentCapacityBytes`.
    static func recommendedExpandedCapacityGiB(
        currentCapacityBytes: Int64,
        usedBytes: Int64? = nil,
        bandsPhysicalBytes: Int64? = nil,
        host: HostStorageCapacity? = nil
    ) -> Int {
        let currentGiB = max(1, Int((Double(max(0, currentCapacityBytes)) / Double(bytesPerGiB)).rounded(.up)))
        if currentGiB >= PoolPolicy.hardMaximumSparseCapacityGiB {
            return PoolPolicy.hardMaximumSparseCapacityGiB
        }
        let effectiveUsed = usedBytes ?? Int64(Double(max(0, currentCapacityBytes)) * 0.85)
        let aligned = geometricTargetCapacityGiB(currentGiB: currentGiB, usedBytes: effectiveUsed)
        if let host, let avail = host.availableBytes, avail >= autoExpandMinHostAvailableBytes {
            let reserve = min(autoExpandMaxHostReserveBytes, avail / 10)
            let baseBands = bandsPhysicalBytes ?? max(0, effectiveUsed)
            let reachableGiB = Int((max(0, baseBands) + max(0, avail - reserve)) / bytesPerGiB)
            let hostTotalGiB = host.totalBytes.map { max(1, Int($0 / bytesPerGiB)) }
                ?? PoolPolicy.hardMaximumSparseCapacityGiB
            let capGiB = min(PoolPolicy.hardMaximumSparseCapacityGiB, min(hostTotalGiB, reachableGiB))
            if capGiB > currentGiB {
                return min(aligned, capGiB)
            }
        } else if let total = host?.totalBytes, total > 0 {
            let totalGiB = max(1, Int(total / bytesPerGiB))
            if totalGiB > currentGiB {
                return min(aligned, totalGiB)
            }
        }
        return max(currentGiB + 1, aligned)
    }
}
