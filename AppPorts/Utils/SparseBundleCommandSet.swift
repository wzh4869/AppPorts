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
    static func readOnlyFsckArguments(device: String) -> [String] {
        ["-n", device.hasPrefix("/") ? device : "/dev/" + device]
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

    static func propertyList(_ data: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
    }

    static func deviceIdentifier(_ entry: Any?) -> String? {
        guard let entry = entry as? String, !entry.isEmpty else { return nil }
        return entry.hasPrefix("/dev/") ? String(entry.dropFirst(5)) : entry
    }
}
