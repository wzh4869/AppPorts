import Foundation
import Testing
@testable import AppPorts

@Suite("Backing engine router")
struct BackingEngineRouterTests {
    private let destination = URL(fileURLWithPath: "/Volumes/hano/AppPorts")
    private let gigabyte: Int64 = 1024 * 1024 * 1024

    private func input(
        fileSystem: BackingDestinationFileSystem? = .apfs,
        destination: URL? = URL(fileURLWithPath: "/Volumes/hano/AppPorts"),
        isSystemRoot: Bool = false,
        dataBytes: Int64 = 0,
        bundleIdentifier: String? = nil,
        isHeavyCoreApp: Bool = false,
        wantsPerAppEncryption: Bool = false,
        isClassicModeEnabled: Bool = false,
        poolPolicy: PoolPolicy = PoolPolicy()
    ) -> BackingRouteInput {
        BackingRouteInput(
            destination: destination, fileSystem: fileSystem, isSystemRoot: isSystemRoot,
            dataBytes: dataBytes, bundleIdentifier: bundleIdentifier, isHeavyCoreApp: isHeavyCoreApp,
            wantsPerAppEncryption: wantsPerAppEncryption, isClassicModeEnabled: isClassicModeEnabled,
            poolPolicy: poolPolicy
        )
    }

    @Test("Rule 0: no destination, unknown file system or the system root is unavailable")
    func unavailable() {
        let router = BackingEngineRouter()
        #expect(router.resolve(input(destination: nil)).strategy == nil)
        #expect(router.resolve(input(destination: nil)).reason == .unavailableDestination)
        #expect(router.resolve(input(fileSystem: nil)).strategy == nil)
        #expect(router.resolve(input(isSystemRoot: true)).strategy == nil)
    }

    @Test("Rule 0b: classic mode blocks every file system")
    func classicMode() {
        let router = BackingEngineRouter()
        for fileSystem in [BackingDestinationFileSystem.apfs, .exFAT, .ntfs, .network("SMB")] {
            let decision = router.resolve(input(fileSystem: fileSystem, isClassicModeEnabled: true))
            #expect(decision.strategy == nil)
            #expect(decision.reason == .classicModeActive)
        }
    }

    @Test("Rule 1: small data on a non-APFS disk goes into the shared pool", arguments: [
        BackingDestinationFileSystem.exFAT, .ntfs, .hfsPlus, .other("zzz"),
    ])
    func nonAPFSSmallData(fileSystem: BackingDestinationFileSystem) {
        let decision = BackingEngineRouter().resolve(input(fileSystem: fileSystem, dataBytes: gigabyte))
        #expect(decision.strategy == .sharedPoolSparseBundle)
        #expect(decision.reason == .nonAPFSFileSystem)
        #expect(decision.usesSharedPool)
        #expect(decision.warnings == (fileSystem == .hfsPlus ? [.hfsPlusConvertibleToAPFS] : []))
    }

    @Test("Rule 1: a network share explains the single-writer limit")
    func networkShare() {
        let decision = BackingEngineRouter().resolve(input(fileSystem: .network("smbfs")))
        #expect(decision.strategy == .sharedPoolSparseBundle)
        #expect(decision.reason == .networkFileSystem)
        #expect(decision.warnings == [.networkSingleMacWriterOnly])
    }

    @Test("Rule 1: HFS+ adds the conversion hint while non-APFS always routes to sparse bundles")
    func nonAPFSWarnings() {
        let hfs = BackingEngineRouter().resolve(input(fileSystem: .hfsPlus))
        #expect(hfs.warnings == [.hfsPlusConvertibleToAPFS])

        let exfat = BackingEngineRouter().resolve(input(fileSystem: .exFAT))
        #expect(exfat.warnings.isEmpty)
        #expect(exfat.strategy == .sharedPoolSparseBundle)

        let encrypted = BackingEngineRouter().resolve(input(fileSystem: .exFAT, wantsPerAppEncryption: true))
        #expect(encrypted.strategy == .encryptedStandaloneSparseBundle)
        #expect(encrypted.warnings.isEmpty)
    }

    @Test("Rule 1: non-APFS uses managed sparse images and switches to standalone only when exceeding pool capacity")
    func nonAPFSStandalone() {
        let router = BackingEngineRouter()
        let regular = router.resolve(input(fileSystem: .exFAT, dataBytes: 2 * gigabyte))
        #expect(regular.strategy == .sharedPoolSparseBundle)
        #expect(regular.reason == .nonAPFSFileSystem)

        let heavy = router.resolve(input(fileSystem: .exFAT, dataBytes: 9 * gigabyte))
        #expect(heavy.strategy == .sharedPoolSparseBundle)
        #expect(heavy.warnings == [.heavyAppOnSparseBundlePerformance])

        let oversized = router.resolve(input(fileSystem: .exFAT, dataBytes: 65 * gigabyte))
        #expect(oversized.strategy == .standaloneSparseBundle)
        #expect(oversized.warnings.contains(.heavyAppOnSparseBundlePerformance))
    }

    @Test("Rule 2: per-app encryption always produces an encrypted standalone image")
    func perAppEncryption() {
        let router = BackingEngineRouter()
        let onAPFS = router.resolve(input(wantsPerAppEncryption: true))
        #expect(onAPFS.strategy == .encryptedStandaloneSparseBundle)
        #expect(onAPFS.reason == .perAppEncryption)
        #expect(onAPFS.encrypted)

        let onExFAT = router.resolve(input(fileSystem: .exFAT, wantsPerAppEncryption: true))
        #expect(onExFAT.strategy == .encryptedStandaloneSparseBundle)
        #expect(onExFAT.reason == .perAppEncryption)
    }

    @Test("Rule 3: APFS always stays on native APFS subvolumes even for heavy apps")
    func apfsNeverSwitchesToSparseBundlePool() {
        let router = BackingEngineRouter()
        let regular = router.resolve(input(dataBytes: gigabyte))
        #expect(regular.strategy == .apfsSubvolume)
        #expect(regular.reason == .defaultAPFS)

        let heavy = router.resolve(input(dataBytes: 80 * gigabyte, bundleIdentifier: "com.tencent.xinWeChat", isHeavyCoreApp: true))
        #expect(heavy.strategy == .apfsSubvolume)
        #expect(heavy.reason == .defaultAPFS)
    }

    @Test("Rule 4: an ordinary app on an APFS disk uses a physical subvolume")
    func defaultAPFS() {
        let decision = BackingEngineRouter().resolve(input())
        #expect(decision == BackingRouteDecision(strategy: .apfsSubvolume, reason: .defaultAPFS))
        #expect(decision.engine == .apfsSubvolume)
        #expect(decision.encrypted == false)
    }

    @Test("Heavy core detection uses the flag, the size or the bundle identifier")
    func heavyCoreDetection() {
        #expect(BackingEngineRouter.isHeavyCore(bundleIdentifier: nil, dataBytes: 0) == false)
        #expect(BackingEngineRouter.isHeavyCore(bundleIdentifier: "com.example.app", dataBytes: 1024) == false)
        #expect(BackingEngineRouter.isHeavyCore(bundleIdentifier: "com.example.app", dataBytes: 1024, flagged: true))
        #expect(BackingEngineRouter.isHeavyCore(bundleIdentifier: "com.tencent.xinWeChat", dataBytes: 0))
        #expect(BackingEngineRouter.isHeavyCore(bundleIdentifier: "com.tencent.qq", dataBytes: 0))
        #expect(BackingEngineRouter.isHeavyCore(bundleIdentifier: "com.tencent.other.app", dataBytes: 0) == false)
        #expect(BackingEngineRouter.isHeavyCore(bundleIdentifier: nil, dataBytes: 10 * gigabyte))
    }

    @Test("File system names map to the normalized destination kinds", arguments: [
        ("apfs", BackingDestinationFileSystem.apfs),
        ("hfs", .hfsPlus), ("hfs+", .hfsPlus),
        ("exfat", .exFAT), ("msdos", .exFAT), ("msdosx", .exFAT),
        ("ntfs", .ntfs), ("tuxera_ntfs", .ntfs),
        ("smbfs", .network("SMBFS")), ("nfs", .network("NFS")), ("webdav", .network("WEBDAV")),
        ("zzz", .other("zzz")),
    ])
    func fileSystemMapping(rawType: String, expected: BackingDestinationFileSystem) {
        #expect(BackingEngineRouter.fileSystem(forType: rawType) == expected)
        #expect(BackingEngineRouter.fileSystem(forType: rawType.uppercased()) == expected)
    }

    @Test("An unknown file system is local or remote by the kernel's mount flags")
    func unknownFileSystemLocality() {
        #expect(BackingEngineRouter.fileSystem(forType: "fusefs", isLocal: true) == .other("fusefs"))
        #expect(BackingEngineRouter.fileSystem(forType: "fusefs", isLocal: false) == .network("FUSEFS"))
        #expect(BackingEngineRouter.fileSystem(forType: "fusefs") == .other("fusefs"))
    }

    @Test("A remote mount is reported as network storage whatever its type name", arguments: [
        "apfs", "hfs", "exfat", "ntfs", "smbfs",
    ])
    func remoteMountIsNeverLocal(rawType: String) {
        #expect(BackingEngineRouter.fileSystem(forType: rawType, isLocal: false) == .network(rawType.uppercased()))
        #expect(BackingEngineRouter.fileSystem(forType: rawType.uppercased(), isLocal: false) == .network(rawType.uppercased()))
    }

    @Test("APFS on a remote mount routes to a sparse bundle and warns about the single writer")
    func remoteAPFSRoutesToSparseBundle() {
        let fileSystem = BackingEngineRouter.fileSystem(forType: "apfs", isLocal: false)
        #expect(fileSystem == .network("APFS"))
        #expect(fileSystem.supportsPhysicalAPFSSubvolume == false)
        #expect(fileSystem.isNetworkFileSystem)

        let decision = BackingEngineRouter().resolve(input(fileSystem: fileSystem))
        #expect(decision.strategy == .sharedPoolSparseBundle)
        #expect(decision.engine == .sparseBundle)
        #expect(decision.reason == .networkFileSystem)
        #expect(decision.warnings == [.networkSingleMacWriterOnly])

        let oversized = BackingEngineRouter().resolve(input(fileSystem: fileSystem, dataBytes: 70 * gigabyte))
        #expect(oversized.strategy == .standaloneSparseBundle)
        #expect(oversized.engine == .sparseBundle)
        #expect(oversized.warnings.contains(.networkSingleMacWriterOnly))
    }

    @Test("The live probe reads the kernel mount table and reports missing paths")
    func liveDetection() {
        #expect(BackingEngineRouter.detectFileSystem(at: URL(fileURLWithPath: "/")) == .apfs)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("track-g-missing-\(UUID().uuidString)")
        #expect(BackingEngineRouter.detectFileSystem(at: missing) == nil)
    }

    @Test("Mechanical and slow local drives emit non-blocking performance warnings without altering strategy")
    func mechanicalAndSlowDriveWarnings() {
        let router = BackingEngineRouter()

        // 1. Mechanical HDD on APFS keeps APFS subvolume and emits mechanicalDrivePerformance.
        var hddAPFS = input(fileSystem: .apfs)
        hddAPFS.isSolidState = false
        let hddDecision = router.resolve(hddAPFS)
        #expect(hddDecision.strategy == .apfsSubvolume)
        #expect(hddDecision.warnings == [.mechanicalDrivePerformance])

        // 2. Mechanical HDD on exFAT keeps sparsebundle strategy and appends mechanicalDrivePerformance.
        var hddExFAT = input(fileSystem: .exFAT)
        hddExFAT.isSolidState = false
        let hddExFATDecision = router.resolve(hddExFAT)
        #expect(hddExFATDecision.strategy == .sharedPoolSparseBundle)
        #expect(hddExFATDecision.warnings == [.mechanicalDrivePerformance])

        // 3. Slow benchmark (< 50 MB/s) on local SSD emits slowDriveSpeedPerformance.
        var slowSSD = input(fileSystem: .apfs)
        slowSSD.isSolidState = true
        slowSSD.measuredWriteMBPerSecond = 32
        slowSSD.measuredReadMBPerSecond = 41
        let slowDecision = router.resolve(slowSSD)
        #expect(slowDecision.strategy == .apfsSubvolume)
        #expect(slowDecision.warnings == [.slowDriveSpeedPerformance])

        // 4. Fast SSD (>= 50 MB/s) emits no performance warning.
        var fastSSD = input(fileSystem: .apfs)
        fastSSD.isSolidState = true
        fastSSD.measuredWriteMBPerSecond = 350
        fastSSD.measuredReadMBPerSecond = 420
        #expect(router.resolve(fastSSD).warnings.isEmpty)

        // 5. Network share does not emit USB/local slowDriveSpeedPerformance warning.
        var slowNetwork = input(fileSystem: .network("SMBFS"))
        slowNetwork.measuredWriteMBPerSecond = 20
        slowNetwork.measuredReadMBPerSecond = 25
        #expect(router.resolve(slowNetwork).warnings == [.networkSingleMacWriterOnly])
    }
}
