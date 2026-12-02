import Foundation

/// 可以作为迁移目标的外置磁盘。
///
/// 按**物理盘**而不是卷来列：一个外置盘上常有多个 APFS 卷（比如 data2 和几个
/// AppPorts 迁移卷），直接列卷会让人以为「这一块 282 MB 的卷就是目标盘」。
/// 新建的卷落在该盘的 APFS 容器里，所以容量按容器口径给出。
enum ExternalVolumeCatalog {
    struct Candidate: Identifiable, Sendable, Equatable {
        /// 物理盘标识，如 `disk4`。
        let deviceIdentifier: String
        /// 磁盘型号，如 `Samsung SSD 990 PRO 4TB`。
        let model: String
        /// 物理盘总容量。
        let totalBytes: Int64
        /// 该盘 APFS 容器的剩余可用空间，也就是新建卷能用的上限。
        let availableBytes: Int64
        /// 迁移流程使用的路径：该盘上任意一个已挂载卷。
        let url: URL

        var id: String { deviceIdentifier }
        /// 型号缺失时退回盘标识，避免出现空白项。
        var name: String { model.isEmpty ? deviceIdentifier : model }
    }

    static func available(runner: any ShellCommandRunning = ProcessCommandRunner()) async -> [Candidate] {
        let keys: Set<URLResourceKey> = [
            .volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsLocalKey,
            .volumeIsReadOnlyKey, .volumeAvailableCapacityKey
        ]
        let roots = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []

        var byDisk: [String: Candidate] = [:]
        for root in roots {
            guard let values = try? root.resourceValues(forKeys: keys),
                  values.volumeIsInternal == false,
                  values.volumeIsLocal == true,
                  values.volumeIsReadOnly == false,
                  SignatureBackupStorage.isPhysicalExternalVolume(root) else { continue }
            guard let device = await wholeDiskIdentifier(for: root, runner: runner) else { continue }
            // 同一个盘只留一项：多个卷指向同一块盘时，第一个挂载卷就够用来迁移。
            if byDisk[device] != nil { continue }
            guard let diskInfo = await info(device, runner: runner),
                  (diskInfo["Internal"] as? Bool) == false,
                  let model = diskInfo["MediaName"] as? String,
                  let total = diskInfo["TotalSize"] as? Int64 else { continue }
            let container = await containerReference(for: root, runner: runner)
            guard let available = await containerFreeBytes(container, runner: runner) else { continue }
            byDisk[device] = Candidate(deviceIdentifier: device, model: model,
                                       totalBytes: total, availableBytes: available, url: root)
        }
        return byDisk.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 卷所在的整块盘：`disk4s2` → `disk4`。分片盘也要收敛到整盘，
    /// 否则同一块盘会因为分区不同被列成多项。
    static func wholeDiskIdentifier(fromPhysicalStore store: String) -> String? {
        guard let range = store.range(of: #"^disk[0-9]+"#, options: .regularExpression) else { return nil }
        return String(store[range])
    }

    private static func wholeDiskIdentifier(for url: URL, runner: any ShellCommandRunning) async -> String? {
        guard let plist = await info(url.path, runner: runner) else { return nil }
        let stores = plist["APFSPhysicalStores"] as? [[String: Any]]
        let store = (stores?.first?["APFSPhysicalStore"] as? String)
            ?? (plist["ParentWholeDisk"] as? String)
        return store.flatMap(wholeDiskIdentifier(fromPhysicalStore:))
    }

    private static func containerReference(for url: URL, runner: any ShellCommandRunning) async -> String? {
        await info(url.path, runner: runner)?["APFSContainerReference"] as? String
    }

    private static func containerFreeBytes(_ container: String?, runner: any ShellCommandRunning) async -> Int64? {
        guard let container, let plist = await apfsList(container, runner: runner),
              let containers = plist["Containers"] as? [[String: Any]],
              let match = containers.first(where: { $0["ContainerReference"] as? String == container }),
              let free = match["CapacityFree"] as? Int64 else { return nil }
        return free
    }

    private static func info(_ target: String, runner: any ShellCommandRunning) async -> [String: Any]? {
        await plist(["info", "-plist", target], runner: runner)
    }

    private static func apfsList(_ target: String, runner: any ShellCommandRunning) async -> [String: Any]? {
        await plist(["apfs", "list", "-plist", target], runner: runner)
    }

    private static func plist(_ arguments: [String], runner: any ShellCommandRunning) async -> [String: Any]? {
        guard let result = try? await runner.run(executable: "/usr/sbin/diskutil",
                                                 arguments: arguments, timeout: 15),
              result.status == 0 else { return nil }
        return try? PropertyListSerialization.propertyList(from: result.standardOutput, format: nil) as? [String: Any]
    }
}
