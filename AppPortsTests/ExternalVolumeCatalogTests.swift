import Foundation
import Testing
@testable import AppPorts

@Suite("External volume catalog")
struct ExternalVolumeCatalogTests {
    /// 物理存储名里带着分区号，必须收敛到整块盘；否则同一块盘的多个分区会被列成多项。
    @Test("Physical store identifiers collapse to the whole disk")
    func wholeDiskFromPhysicalStore() {
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "disk4s2") == "disk4")
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "disk11") == "disk11")
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "disk7s1s2") == "disk7")
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "") == nil)
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "rdisk4s2") == nil)
    }

    @Test("Volume target resolution matches subfolder paths to their own disk root before fallback")
    func resolveTargetByMountPrefixAndEncryption() {
        let diskA = ExternalVolumeCatalog.Candidate(
            deviceIdentifier: "disk4", model: "Disk A", totalBytes: 4_000, availableBytes: 2_000,
            url: URL(fileURLWithPath: "/Volumes/DiskA"), isEncrypted: false
        )
        let diskB = ExternalVolumeCatalog.Candidate(
            deviceIdentifier: "disk5", model: "Disk B", totalBytes: 2_000, availableBytes: 1_000,
            url: URL(fileURLWithPath: "/Volumes/DiskB"), isEncrypted: false
        )
        let encryptedDisk = ExternalVolumeCatalog.Candidate(
            deviceIdentifier: "disk6", model: "Encrypted SSD", totalBytes: 2_000, availableBytes: 1_000,
            url: URL(fileURLWithPath: "/Volumes/SecretSSD"), isEncrypted: true
        )
        let catalog = [diskA, diskB, encryptedDisk]

        #expect(ExternalVolumeCatalog.resolveTarget(
            recordedBaseURL: URL(fileURLWithPath: "/Volumes/DiskA/AppPorts/Backups"),
            catalog: catalog,
            fallbackURL: diskB.url
        ) == .ready(diskA.url))

        #expect(ExternalVolumeCatalog.resolveTarget(
            recordedBaseURL: URL(fileURLWithPath: "/Volumes/SecretSSD/Data"),
            catalog: catalog,
            fallbackURL: diskB.url
        ) == .encrypted(encryptedDisk))

        #expect(ExternalVolumeCatalog.resolveTarget(
            recordedBaseURL: URL(fileURLWithPath: "/Volumes/OfflineDisk/Data"),
            catalog: catalog,
            fallbackURL: diskB.url
        ) == .ready(diskB.url))

        #expect(ExternalVolumeCatalog.resolveTarget(
            recordedBaseURL: URL(fileURLWithPath: "/Volumes/OfflineDisk/Data"),
            catalog: catalog,
            fallbackURL: encryptedDisk.url
        ) == .encrypted(encryptedDisk))

        #expect(ExternalVolumeCatalog.resolveTarget(
            recordedBaseURL: URL(fileURLWithPath: "/Volumes/OfflineDisk/Data"),
            catalog: catalog,
            fallbackURL: nil
        ) == .unavailable)
    }
}
