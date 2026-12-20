import Darwin
import Foundation
import Testing
@testable import AppPorts

/// 台账丢失后，已在线的 AppPorts 卷必须能从卷根标记认领回来，否则数据一直停在 `/Volumes`。
struct OrphanedVolumeAdoptionTests {
    @Test("未入账的在线卷按卷根标记重建记录，并推出外部存储根目录")
    func adoptsUnrecordedVolume() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mountPoint = fixture.home.appendingPathComponent(".android")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let volume = fixture.volume(named: "AppPorts-Android-android-3ee827", device: "/dev/disk7s3")
        let marker = OrphanedVolumeAdoption.Marker(appName: "Android 开发数据", dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: mountPoint.path, volumeUUID: "62A01432-B56F-4FF7-90E1-9416C804E4CC", createdAt: Date(timeIntervalSince1970: 1_700_000_000))

        let outcome = OrphanedVolumeAdoption.adopt(store: fixture.store, safety: fixture.safety, homeDirectory: fixture.home,
            autoMountRoot: fixture.volumes.path, mountedVolumes: { fixture.mounts(volume) }, readMarker: { _ in marker })

        #expect(outcome.adopted.count == 1)
        #expect(outcome.skipped.isEmpty)
        let record = try #require(outcome.adopted.first)
        #expect(record.mountPointPath == mountPoint.path)
        #expect(record.volumeUUID == marker.volumeUUID)
        #expect(record.volumeName == "AppPorts-Android-android-3ee827")
        #expect(record.externalRootPath == fixture.volumes.appendingPathComponent("hano").path)
        #expect(record.bundleIdentifier == nil)
        #expect(record.effectiveBackingEngine == .apfsSubvolume)
        #expect(try fixture.store.recordsStrict().contains(record))
    }

    @Test("微信拆分卷必须带上从容器路径推出的 Bundle ID，否则迁移策略会拒绝这个挂载点")
    func adoptsWeChatSplitMember() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mountPoint = fixture.home
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_test/msg/file")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let volume = fixture.volume(named: "AppPorts-com.tencent.xinWeChat-file-628db3", device: "/dev/disk7s2")
        let marker = OrphanedVolumeAdoption.Marker(appName: "微信", dataDirType: DataDirType.containers.rawValue,
            mountPointPath: mountPoint.path, volumeUUID: "C47BF7B7-5129-4BB2-8E8E-E961A56F93F4", createdAt: Date())

        let outcome = OrphanedVolumeAdoption.adopt(store: fixture.store, safety: fixture.safety, homeDirectory: fixture.home,
            autoMountRoot: fixture.volumes.path, mountedVolumes: { fixture.mounts(volume) }, readMarker: { _ in marker })

        #expect(outcome.adopted.count == 1)
        #expect(outcome.adopted.first?.bundleIdentifier == "com.tencent.xinWeChat")
    }

    @Test("台账里已经认得的卷不会被重复认领")
    func skipsRecordedVolume() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mountPoint = fixture.home.appendingPathComponent(".gradle")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let volume = fixture.volume(named: "AppPorts-Gradle-gradle-7af052", device: "/dev/disk7s10")
        let marker = OrphanedVolumeAdoption.Marker(appName: "Gradle 缓存", dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: mountPoint.path, volumeUUID: "7A8B8EA5-5725-4FCD-81DB-8155D0AE3E2B", createdAt: Date())
        try fixture.store.upsert(ContainerMountRecord(appName: "Gradle 缓存", bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue, mountPointPath: mountPoint.path,
            volumeUUID: marker.volumeUUID, volumeName: volume.mountPath, externalRootPath: "/external"))

        let outcome = OrphanedVolumeAdoption.adopt(store: fixture.store, safety: fixture.safety, homeDirectory: fixture.home,
            autoMountRoot: fixture.volumes.path, mountedVolumes: { fixture.mounts(volume) }, readMarker: { _ in marker })

        #expect(outcome.adopted.isEmpty)
        #expect(outcome.skipped.first?.reason == .volumeAlreadyRecorded(marker.volumeUUID))
    }

    @Test("挂载点里还有本地数据时绝不认领，避免把卷盖在用户数据上")
    func refusesOccupiedMountPoint() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mountPoint = fixture.home.appendingPathComponent(".rustup")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try Data("local".utf8).write(to: mountPoint.appendingPathComponent("toolchain"))
        let volume = fixture.volume(named: "AppPorts-Rust-rustup-d7018b", device: "/dev/disk7s12")
        let marker = OrphanedVolumeAdoption.Marker(appName: "Rust 工具链", dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: mountPoint.path, volumeUUID: "713FCACF-C66E-4FF9-842C-612A1464BAC5", createdAt: Date())

        let outcome = OrphanedVolumeAdoption.adopt(store: fixture.store, safety: fixture.safety, homeDirectory: fixture.home,
            autoMountRoot: fixture.volumes.path, mountedVolumes: { fixture.mounts(volume) }, readMarker: { _ in marker })

        #expect(outcome.adopted.isEmpty)
        #expect(outcome.skipped.first?.reason == .mountPointRejected("not_empty"))
        #expect(try fixture.store.recordsStrict().isEmpty)
    }

    @Test("卷与外置盘主卷不在同一个 APFS 容器时拒绝认领，镜像里的卷不能当成物理子卷")
    func refusesVolumeWithoutSiblingMainVolume() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mountPoint = fixture.home.appendingPathComponent(".pub-cache")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        // 同一个 `/dev/disk12` 容器里没有非 AppPorts 的主卷：这是挂载镜像里卷的样子。
        let volume = fixture.volume(named: "AppPorts-Flutter-pub-cache-4f36cc", device: "/dev/disk12s1")
        let marker = OrphanedVolumeAdoption.Marker(appName: "Flutter/Dart 缓存", dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: mountPoint.path, volumeUUID: "94C688C2-1C01-4CCE-B1FC-5D8F88068641", createdAt: Date())

        let outcome = OrphanedVolumeAdoption.adopt(store: fixture.store, safety: fixture.safety, homeDirectory: fixture.home,
            autoMountRoot: fixture.volumes.path, mountedVolumes: { fixture.mounts(volume) }, readMarker: { _ in marker })

        #expect(outcome.adopted.isEmpty)
        #expect(outcome.skipped.first?.reason == .externalRootUnresolved)
    }

    @Test("标记指向主目录之外时拒绝认领")
    func refusesMountPointOutsideHome() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let volume = fixture.volume(named: "AppPorts-npm-npm-918e28", device: "/dev/disk7s8")
        let marker = OrphanedVolumeAdoption.Marker(appName: "npm 缓存", dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: "/Library/Caches/npm", volumeUUID: "84CE04A2-40F0-4869-9F55-7966BC188A56", createdAt: Date())

        let outcome = OrphanedVolumeAdoption.adopt(store: fixture.store, safety: fixture.safety, homeDirectory: fixture.home,
            autoMountRoot: fixture.volumes.path, mountedVolumes: { fixture.mounts(volume) }, readMarker: { _ in marker })

        #expect(outcome.adopted.isEmpty)
        #expect(outcome.skipped.first?.reason == .mountPointOutsideHome)
    }

    @Test("弹出暂停期间不认领，避免刚补的记录顶掉用户的退让决定")
    func refusesWhileEjectionIsPaused() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mountPoint = fixture.home.appendingPathComponent(".trae-cn")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let volume = fixture.volume(named: "AppPorts-Trae_CN-trae-cn-b0dab0", device: "/dev/disk7s9")
        let marker = OrphanedVolumeAdoption.Marker(appName: "Trae CN 数据", dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: mountPoint.path, volumeUUID: "0EF11302-9131-4794-8CF2-D9AE3E43C2AC", createdAt: Date())
        let pause = DiskEjectionPauseStore.Pause(disk: ExternalDiskInventory.Disk(
            deviceIdentifier: "disk7", connectionID: "usb", displayName: "hano",
            volumeUUIDs: [marker.volumeUUID.uppercased()], containerUUIDs: [], mountPaths: [fixture.volumes.path]))

        let outcome = OrphanedVolumeAdoption.adopt(store: fixture.store, safety: fixture.safety, homeDirectory: fixture.home,
            ejection: .init(pauses: [pause]), autoMountRoot: fixture.volumes.path,
            mountedVolumes: { fixture.mounts(volume) }, readMarker: { _ in marker })

        #expect(outcome.adopted.isEmpty)
        #expect(outcome.skipped.first?.reason == .blockedByEjection)
    }

    @Test("卷根标记只认 AppPorts 自己写的版本", arguments: ["managedBy", "schemaVersion", "volumeUUID", "mountPointPath", "dataDirType"])
    func markerParsingRejectsForgedMarkers(_ field: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let volumeRoot = fixture.volumes.appendingPathComponent("AppPorts-fixture")
        try FileManager.default.createDirectory(at: volumeRoot, withIntermediateDirectories: true)
        var marker: [String: Any] = [
            "schemaVersion": 1, "managedBy": "com.shimoko.AppPorts", "appName": "Fixture",
            "dataDirType": DataDirType.dotFolder.rawValue, "mountPointPath": fixture.home.appendingPathComponent("data").path,
            "volumeUUID": "11111111-2222-3333-4444-555555555555", "createdAt": Date()
        ]
        switch field {
        case "managedBy": marker["managedBy"] = "com.example.other"
        case "schemaVersion": marker["schemaVersion"] = 2
        case "volumeUUID": marker["volumeUUID"] = ""
        case "mountPointPath": marker["mountPointPath"] = "relative/path"
        case "dataDirType": marker["dataDirType"] = "不存在"
        default: break
        }
        try PropertyListSerialization.data(fromPropertyList: marker, format: .xml, options: 0)
            .write(to: volumeRoot.appendingPathComponent(OrphanedVolumeAdoption.markerFileName))

        #expect(OrphanedVolumeAdoption.readMarker(at: volumeRoot) == nil)
    }

    @Test("合法标记能完整读回")
    func markerParsingAcceptsOwnMarker() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let volumeRoot = fixture.volumes.appendingPathComponent("AppPorts-fixture")
        try FileManager.default.createDirectory(at: volumeRoot, withIntermediateDirectories: true)
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let marker: [String: Any] = [
            "schemaVersion": 1, "managedBy": "com.shimoko.AppPorts", "appName": "Fixture",
            "dataDirType": DataDirType.dotFolder.rawValue, "mountPointPath": fixture.home.appendingPathComponent("data").path,
            "volumeUUID": "11111111-2222-3333-4444-555555555555", "createdAt": createdAt
        ]
        try PropertyListSerialization.data(fromPropertyList: marker, format: .xml, options: 0)
            .write(to: volumeRoot.appendingPathComponent(OrphanedVolumeAdoption.markerFileName))

        let parsed = try #require(OrphanedVolumeAdoption.readMarker(at: volumeRoot))
        #expect(parsed.appName == "Fixture")
        #expect(parsed.volumeUUID == "11111111-2222-3333-4444-555555555555")
        #expect(parsed.createdAt == createdAt)
    }

    @Test("设备名解析区分整盘与切片", arguments: [
        ("/dev/disk7s3", "/dev/disk7", 3), ("/dev/disk7s1", "/dev/disk7", 1), ("/dev/disk12s10", "/dev/disk12", 10)
    ])
    func deviceSliceParsing(_ input: (device: String, base: String, slice: Int)) {
        #expect(OrphanedVolumeAdoption.containerDeviceBase(input.device) == input.base)
        #expect(OrphanedVolumeAdoption.sliceIndex(input.device) == input.slice)
        #expect(OrphanedVolumeAdoption.containerDeviceBase("/dev/disk7") == nil)
        #expect(OrphanedVolumeAdoption.sliceIndex("/dev/disk7s") == nil)
    }

    @Test("容器路径仅对 Library/Containers 推出 Bundle ID，Group Containers 与工具目录不写入")
    func containerIdentifierDerivation() {
        let home = URL(fileURLWithPath: "/Users/fixture")
        #expect(OrphanedVolumeAdoption.containerIdentifier(
            forMountPointPath: "/Users/fixture/Library/Containers/com.example.app/Data/Caches", homeDirectory: home) == "com.example.app")
        #expect(OrphanedVolumeAdoption.containerIdentifier(
            forMountPointPath: "/Users/fixture/Library/Group Containers/TEAM.com.example.app/Data", homeDirectory: home) == nil)
        #expect(OrphanedVolumeAdoption.containerIdentifier(
            forMountPointPath: "/Users/fixture/.android", homeDirectory: home) == nil)
        #expect(OrphanedVolumeAdoption.containerIdentifier(
            forMountPointPath: "/Users/other/.android", homeDirectory: home) == nil)

        // externalRoot must exclude AppPortsPool-* sparse pool volumes from being treated as the physical main volume.
        let poolVol = OrphanedVolumeAdoption.MountedVolume(
            device: "/dev/disk9s1", mountPath: "/Volumes/AppPortsPool-1",
            volumeName: "AppPortsPool-1", volumeUUID: "POOL-UUID"
        )
        let orphanChild = OrphanedVolumeAdoption.MountedVolume(
            device: "/dev/disk9s2", mountPath: "/Volumes/AppPorts-WeChat",
            volumeName: "AppPorts-WeChat", volumeUUID: "CHILD-UUID"
        )
        #expect(OrphanedVolumeAdoption.externalRoot(
            for: orphanChild, in: [poolVol, orphanChild], autoMountRoot: "/Volumes"
        ) == nil)
    }

    @Test("台账丢失但卷仍在原路径在位挂载（H 类）时直接认领，避免下次拔盘才失联")
    func adoptsInPlaceMountedHClassVolume() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mountPoint = fixture.home.appendingPathComponent(".android")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        // 即便挂载目录内已有真实数据，卷本身已在位挂载，必须直接补账而不要求目录为空。
        try Data("existing".utf8).write(to: mountPoint.appendingPathComponent("avd.ini"))
        let uuid = "62A01432-B56F-4FF7-90E1-9416C804E4CC"
        let inPlaceVolume = OrphanedVolumeAdoption.MountedVolume(
            device: "/dev/disk7s3",
            mountPath: mountPoint.path,
            volumeName: "AppPorts-Android-android-3ee827",
            volumeUUID: uuid
        )
        let marker = OrphanedVolumeAdoption.Marker(
            appName: "Android 开发数据",
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: mountPoint.path,
            volumeUUID: uuid,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let outcome = OrphanedVolumeAdoption.adopt(
            store: fixture.store,
            safety: fixture.safety,
            homeDirectory: fixture.home,
            autoMountRoot: fixture.volumes.path,
            mountedVolumes: { fixture.mounts(inPlaceVolume) },
            readMarker: { _ in marker }
        )

        #expect(outcome.adopted.count == 1)
        #expect(outcome.skipped.isEmpty)
        let record = try #require(outcome.adopted.first)
        #expect(record.mountPointPath == mountPoint.path)
        #expect(record.volumeName == "AppPorts-Android-android-3ee827")
        #expect(record.externalRootPath == fixture.volumes.appendingPathComponent("hano").path)
        #expect(try fixture.store.recordsStrict().contains(record))
    }

    @Test("在位挂载路径与卷根标记不一致，或卷 UUID 与标记不一致时拒绝认领")
    func rejectsInPlaceMismatchAndSpoofedUUID() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let expectedPath = fixture.home.appendingPathComponent(".android")
        let actualPath = fixture.home.appendingPathComponent(".other")
        try FileManager.default.createDirectory(at: expectedPath, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: actualPath, withIntermediateDirectories: true)

        let uuid = "62A01432-B56F-4FF7-90E1-9416C804E4CC"
        let marker = OrphanedVolumeAdoption.Marker(
            appName: "Android 开发数据",
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: expectedPath.path,
            volumeUUID: uuid,
            createdAt: Date()
        )

        let wrongPathVolume = OrphanedVolumeAdoption.MountedVolume(
            device: "/dev/disk7s3",
            mountPath: actualPath.path,
            volumeName: "AppPorts-Android-android-3ee827",
            volumeUUID: uuid
        )
        let mismatchOutcome = OrphanedVolumeAdoption.adopt(
            store: fixture.store,
            safety: fixture.safety,
            homeDirectory: fixture.home,
            autoMountRoot: fixture.volumes.path,
            mountedVolumes: { fixture.mounts(wrongPathVolume) },
            readMarker: { _ in marker }
        )
        #expect(mismatchOutcome.adopted.isEmpty)
        #expect(mismatchOutcome.skipped.first?.reason == .mountPointRejected("mounted_at_unexpected_path"))

        let spoofedVolume = OrphanedVolumeAdoption.MountedVolume(
            device: "/dev/disk7s4",
            mountPath: expectedPath.path,
            volumeName: "AppPorts-Android-android-3ee827",
            volumeUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        )
        let spoofedOutcome = OrphanedVolumeAdoption.adopt(
            store: fixture.store,
            safety: fixture.safety,
            homeDirectory: fixture.home,
            autoMountRoot: fixture.volumes.path,
            mountedVolumes: { fixture.mounts(spoofedVolume) },
            readMarker: { _ in marker }
        )
        #expect(spoofedOutcome.adopted.isEmpty)
        #expect(spoofedOutcome.skipped.first?.reason == .markerUnreadable)
    }

    @Test("后台挂载代理在暂停未知、存在未解决孤儿卷或已认领记录时绝不自我卸载")
    func mountAgentDoesNotRetireWhenOrphansPendingOrEjectionUnknown() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let emptyOutcome = OrphanedVolumeAdoption.Outcome(adopted: [], skipped: [])
        #expect(!ContainerMountAgentInstaller.shouldRetireAgentAfterPass(
            store: fixture.store,
            adoption: emptyOutcome,
            ejectionResolved: false,
            imageSelected: false
        ))
        #expect(ContainerMountAgentInstaller.shouldRetireAgentAfterPass(
            store: fixture.store,
            adoption: emptyOutcome,
            ejectionResolved: true,
            imageSelected: false
        ))

        let pausedSkip = OrphanedVolumeAdoption.Outcome(
            adopted: [],
            skipped: [.init(volume: "/Volumes/AppPorts-test", reason: .blockedByEjection)]
        )
        #expect(!ContainerMountAgentInstaller.shouldRetireAgentAfterPass(
            store: fixture.store,
            adoption: pausedSkip,
            ejectionResolved: true,
            imageSelected: false
        ))

        let conflictSkip = OrphanedVolumeAdoption.Outcome(
            adopted: [],
            skipped: [.init(volume: "/Volumes/AppPorts-test", reason: .mountPointRejected("not_empty"))]
        )
        #expect(!ContainerMountAgentInstaller.shouldRetireAgentAfterPass(
            store: fixture.store,
            adoption: conflictSkip,
            ejectionResolved: true,
            imageSelected: false
        ))

        try fixture.store.upsert(ContainerMountRecord(
            appName: "Android",
            bundleIdentifier: nil,
            dataDirType: DataDirType.dotFolder.rawValue,
            mountPointPath: fixture.home.appendingPathComponent(".android").path,
            volumeUUID: UUID().uuidString.uppercased(),
            volumeName: "AppPorts-Android",
            externalRootPath: fixture.volumes.appendingPathComponent("hano").path
        ))
        #expect(!ContainerMountAgentInstaller.shouldRetireAgentAfterPass(
            store: fixture.store,
            adoption: emptyOutcome,
            ejectionResolved: true,
            imageSelected: false
        ))
    }

    private struct Fixture {
        let root: URL
        let home: URL
        let volumes: URL
        let file: URL
        let store: ContainerMountStore
        let safety: DataOperationSafety

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("OrphanedVolumeAdoption-\(UUID().uuidString)", isDirectory: true)
            home = root.appendingPathComponent("home", isDirectory: true)
            volumes = root.appendingPathComponent("Volumes", isDirectory: true)
            file = root.appendingPathComponent("AppPorts/container-mounts.plist")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: volumes, withIntermediateDirectories: true)
            store = ContainerMountStore(fileURL: file)
            safety = DataOperationSafety(homeDirectory: home, store: store)
        }

        func volume(named name: String, device: String) -> OrphanedVolumeAdoption.MountedVolume {
            .init(device: device, mountPath: volumes.appendingPathComponent(name).path)
        }

        /// 候选卷加上同容器里的外置盘主卷，外部存储根目录只能从主卷推出。
        func mounts(_ candidate: OrphanedVolumeAdoption.MountedVolume) -> [OrphanedVolumeAdoption.MountedVolume] {
            [candidate, .init(device: "/dev/disk7s1", mountPath: volumes.appendingPathComponent("hano").path)]
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
