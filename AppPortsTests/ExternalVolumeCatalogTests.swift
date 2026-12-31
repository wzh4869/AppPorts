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

        // A multi-volume physical APFS disk resolves paths under its non-representative volume too.
        let multiVolumeDisk = ExternalVolumeCatalog.Candidate(
            deviceIdentifier: "disk7",
            model: "MultiVol SSD",
            totalBytes: 4_000,
            availableBytes: 2_000,
            url: URL(fileURLWithPath: "/Volumes/DataA"),
            mountedVolumeURLs: [
                URL(fileURLWithPath: "/Volumes/DataA"),
                URL(fileURLWithPath: "/Volumes/DataB")
            ],
            isEncrypted: false
        )
        #expect(ExternalVolumeCatalog.resolveTarget(
            recordedBaseURL: URL(fileURLWithPath: "/Volumes/DataB/Projects"),
            catalog: [diskA, multiVolumeDisk],
            fallbackURL: diskA.url
        ) == .ready(multiVolumeDisk.url))
    }

    @Test("APFS volume resolves through its synthesized container to the physical whole disk")
    func wholeDiskResolvesSynthesizedAPFSContainerToPhysicalStore() async throws {
        let runner = StubDiskutilRunner(responses: [
            ["info", "-plist", "/Volumes/ExternalSSD"]: [
                "DeviceIdentifier": "disk5s1",
                "ParentWholeDisk": "disk5",
                "APFSContainerReference": "disk5"
            ],
            ["apfs", "list", "-plist", "disk5"]: [
                "Containers": [[
                    "ContainerReference": "disk5",
                    "PhysicalStores": [[
                        "DeviceIdentifier": "disk4s2"
                    ]]
                ]]
            ],
            ["info", "-plist", "/Volumes/ExFATDrive"]: [
                "DeviceIdentifier": "disk6s1",
                "ParentWholeDisk": "disk6"
            ]
        ])

        let apfsDisk = await ExternalVolumeCatalog.wholeDiskIdentifier(
            for: URL(fileURLWithPath: "/Volumes/ExternalSSD"),
            runner: runner
        )
        #expect(apfsDisk == "disk4")

        let exfatDisk = await ExternalVolumeCatalog.wholeDiskIdentifier(
            for: URL(fileURLWithPath: "/Volumes/ExFATDrive"),
            runner: runner
        )
        #expect(exfatDisk == "disk6")
    }

    @Test("Mixed-partition physical disk never lets a non-APFS partition overwrite an encrypted APFS candidate")
    func mixedPartitionDiskNeverLetsNonAPFSOverwriteEncryptedAPFS() async {
        let encryptedAPFS = URL(fileURLWithPath: "/Volumes/SecretAPFS")
        let plainAPFS = URL(fileURLWithPath: "/Volumes/PlainAPFS")
        let exfatPart = URL(fileURLWithPath: "/Volumes/SharedExFAT")
        let runner = StubDiskutilRunner(responses: [
            ["info", "-plist", encryptedAPFS.path]: [
                "DeviceIdentifier": "disk5s1",
                "ParentWholeDisk": "disk5",
                "APFSContainerReference": "disk5",
                "FilesystemType": "apfs",
                "FileVault": true,
                "VolumeUUID": "ENC-APFS-UUID"
            ],
            ["info", "-plist", plainAPFS.path]: [
                "DeviceIdentifier": "disk5s2",
                "ParentWholeDisk": "disk5",
                "APFSContainerReference": "disk5",
                "FilesystemType": "apfs",
                "FileVault": false,
                "VolumeUUID": "PLAIN-APFS-UUID"
            ],
            ["info", "-plist", exfatPart.path]: [
                "DeviceIdentifier": "disk4s3",
                "ParentWholeDisk": "disk4",
                "FilesystemType": "exfat",
                "VolumeUUID": "EXFAT-UUID"
            ],
            ["apfs", "list", "-plist", "disk5"]: [
                "Containers": [[
                    "ContainerReference": "disk5",
                    "CapacityFree": Int64(500_000_000_000),
                    "PhysicalStores": [["DeviceIdentifier": "disk4s2"]]
                ]]
            ],
            ["info", "-plist", "disk4"]: [
                "DeviceIdentifier": "disk4",
                "Internal": false,
                "MediaName": "Mixed SSD",
                "TotalSize": Int64(1_000_000_000_000)
            ]
        ])

        // Order 1: Encrypted APFS followed by ExFAT on the same physical disk must stay encrypted APFS.
        let encThenExfat = await ExternalVolumeCatalog.collectCandidates(from: [encryptedAPFS, exfatPart], runner: runner)
        #expect(encThenExfat.count == 1)
        #expect(encThenExfat.first?.url == encryptedAPFS)
        #expect(encThenExfat.first?.isEncrypted == true)
        #expect(encThenExfat.first?.allMountedVolumeURLs == [encryptedAPFS])

        // Order 2: ExFAT followed by Encrypted APFS yields the same APFS-only candidate.
        let exfatThenEnc = await ExternalVolumeCatalog.collectCandidates(from: [exfatPart, encryptedAPFS], runner: runner)
        #expect(exfatThenEnc.count == 1)
        #expect(exfatThenEnc.first?.url == encryptedAPFS)
        #expect(exfatThenEnc.first?.isEncrypted == true)

        // Order 3: Encrypted APFS followed by unencrypted APFS on the same disk still upgrades to plain APFS.
        let encThenPlain = await ExternalVolumeCatalog.collectCandidates(from: [encryptedAPFS, plainAPFS], runner: runner)
        #expect(encThenPlain.count == 1)
        #expect(encThenPlain.first?.url == plainAPFS)
        #expect(encThenPlain.first?.isEncrypted == false)
        #expect(encThenPlain.first?.allMountedVolumeURLs == [encryptedAPFS, plainAPFS])
    }

    private struct StubDiskutilRunner: ShellCommandRunning {
        let responses: [[String]: [String: Any]]

        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            guard executable == "/usr/sbin/diskutil",
                  let dict = responses[arguments],
                  let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else {
                return ShellCommandResult(status: 1, standardOutput: Data(), standardError: Data(), timedOut: false)
            }
            return ShellCommandResult(status: 0, standardOutput: data, standardError: Data(), timedOut: false)
        }
    }
}
