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
        /// 该物理盘上已发现的全部可写已挂载卷根路径（同盘多卷时确保按任一卷都能匹配回该盘）。
        var mountedVolumeURLs: [URL] = []
        /// 代表卷是否加密。为真时迁移需要密码，而这条流程不收密码，
        /// 界面据此标注原因并禁用，避免用户在迁移中途才失败。
        var isEncrypted: Bool = false

        var allMountedVolumeURLs: [URL] {
            mountedVolumeURLs.isEmpty ? [url] : mountedVolumeURLs
        }

        var id: String { deviceIdentifier }
        /// 型号缺失时退回盘标识，避免出现空白项。
        var name: String { model.isEmpty ? deviceIdentifier : model }
    }

    /// 根据配置记录的外部路径和可选兜底盘，解析卷挂载实际应落到哪块外置盘。
    enum TargetResolution: Equatable, Sendable {
        case ready(URL)
        case encrypted(Candidate)
        case unavailable
    }

    static func resolveTarget(recordedBaseURL: URL, catalog: [Candidate],
                              fallbackURL: URL?) -> TargetResolution {
        if let matched = matchingCandidate(for: recordedBaseURL, in: catalog) {
            return matched.isEncrypted ? .encrypted(matched) : .ready(matched.url)
        }
        if let fallbackURL, let matched = matchingCandidate(for: fallbackURL, in: catalog) {
            return matched.isEncrypted ? .encrypted(matched) : .ready(matched.url)
        }
        return .unavailable
    }

    private static func matchingCandidate(for url: URL, in catalog: [Candidate]) -> Candidate? {
        let target = normalizedPath(url)
        let matches: [(candidate: Candidate, matchedLength: Int)] = catalog.compactMap { candidate in
            let lengths = candidate.allMountedVolumeURLs.compactMap { mountURL -> Int? in
                let root = normalizedPath(mountURL)
                guard target == root || target.hasPrefix(root == "/" ? "/" : root + "/") else { return nil }
                return root.count
            }
            guard let best = lengths.max() else { return nil }
            return (candidate, best)
        }
        return matches.max { lhs, rhs in
            if lhs.matchedLength != rhs.matchedLength { return lhs.matchedLength < rhs.matchedLength }
            return lhs.candidate.isEncrypted && !rhs.candidate.isEncrypted
        }?.candidate
    }

    private static func normalizedPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }

    static func available(runner: any ShellCommandRunning = ProcessCommandRunner()) async -> [Candidate] {
        let keys: Set<URLResourceKey> = [
            .volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsLocalKey,
            .volumeIsReadOnlyKey, .volumeAvailableCapacityKey
        ]
        let roots = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []
        let physicalWritableRoots = roots.filter { root in
            guard let values = try? root.resourceValues(forKeys: keys),
                  values.volumeIsInternal == false,
                  values.volumeIsLocal == true,
                  values.volumeIsReadOnly == false,
                  SignatureBackupStorage.isPhysicalExternalVolume(root) else { return false }
            return true
        }
        return await collectCandidates(from: physicalWritableRoots, runner: runner)
    }

    static func collectCandidates(
        from roots: [URL],
        runner: any ShellCommandRunning = ProcessCommandRunner()
    ) async -> [Candidate] {
        let disk = DiskUtility(runner: runner)
        var byDisk: [String: Candidate] = [:]
        for root in roots {
            // 仅真正属于 APFS 容器的卷才参与 APFS 目录候选；同一物理盘上的 ExFAT/NTFS
            // 分区既不能新立条目，也不能在先遇到加密 APFS 卷后冒充未加密 APFS 代表卷覆盖它。
            guard let container = await containerReference(for: root, runner: runner),
                  let available = await containerFreeBytes(container, runner: runner),
                  let device = await wholeDiskIdentifier(for: root, runner: runner) else { continue }
            // 迁移以「该盘上任意一个已挂载卷」为入口路径。若那个卷是加密的，
            // ContainerVolumeMigrator 要求提供密码，而这条流程没有收集密码的入口，
            // 会在迁移中途抛 encryptedDestination。所以优先挑未加密的代表卷；
            // 整盘都加密时仍保留该盘，由界面标注原因并禁用，便于用户理解为何选不了。
            let encrypted = await isEncryptedVolume(root, disk: disk)
            // 同一个盘只留一项，但保留该物理盘全部已挂载 APFS 卷路径供 `matchingCandidate` 精确匹配；
            // 仅「先遇到加密卷、后遇到未加密卷」时替换代表卷，让迁移入口尽量不需要密码。
            if var existing = byDisk[device] {
                var allURLs = existing.allMountedVolumeURLs
                if !allURLs.contains(where: { normalizedPath($0) == normalizedPath(root) }) {
                    allURLs.append(root)
                }
                if existing.isEncrypted && !encrypted {
                    byDisk[device] = Candidate(
                        deviceIdentifier: existing.deviceIdentifier,
                        model: existing.model,
                        totalBytes: existing.totalBytes,
                        availableBytes: available,
                        url: root,
                        mountedVolumeURLs: allURLs,
                        isEncrypted: false
                    )
                } else {
                    existing.mountedVolumeURLs = allURLs
                    byDisk[device] = existing
                }
                continue
            }
            guard let diskInfo = await info(device, runner: runner),
                  (diskInfo["Internal"] as? Bool) == false,
                  let model = diskInfo["MediaName"] as? String,
                  let total = diskInfo["TotalSize"] as? Int64 else { continue }
            byDisk[device] = Candidate(deviceIdentifier: device, model: model,
                                       totalBytes: total, availableBytes: available, url: root,
                                       mountedVolumeURLs: [root], isEncrypted: encrypted)
        }
        return byDisk.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 该挂载卷是否已加密。
    private static func isEncryptedVolume(_ url: URL, disk: DiskUtility) async -> Bool {
        guard let info = try? await disk.volumeInfo(for: url.path) else { return false }
        return info.isEncrypted
    }

    /// 卷所在的整块盘：`disk4s2` → `disk4`。分片盘也要收敛到整盘，
    /// 否则同一块盘会因为分区不同被列成多项。
    static func wholeDiskIdentifier(fromPhysicalStore store: String) -> String? {
        guard let range = store.range(of: #"^disk[0-9]+"#, options: .regularExpression) else { return nil }
        return String(store[range])
    }

    static func wholeDiskIdentifier(for url: URL, runner: any ShellCommandRunning) async -> String? {
        guard let plist = await info(url.path, runner: runner) else { return nil }
        if let container = plist["APFSContainerReference"] as? String,
           let physicalStore = await physicalStoreIdentifier(forContainer: container, runner: runner) {
            return wholeDiskIdentifier(fromPhysicalStore: physicalStore)
        }
        let stores = plist["APFSPhysicalStores"] as? [[String: Any]]
        let store = (stores?.first?["APFSPhysicalStore"] as? String)
            ?? (stores?.first?["DeviceIdentifier"] as? String)
            ?? (plist["ParentWholeDisk"] as? String)
        return store.flatMap(wholeDiskIdentifier(fromPhysicalStore:))
    }

    private static func physicalStoreIdentifier(
        forContainer container: String,
        runner: any ShellCommandRunning
    ) async -> String? {
        if let listPlist = await apfsList(container, runner: runner),
           let containers = listPlist["Containers"] as? [[String: Any]],
           let match = containers.first(where: { ($0["ContainerReference"] as? String) == container }) ?? containers.first,
           let physicalStores = match["PhysicalStores"] as? [[String: Any]],
           let store = (physicalStores.first?["DeviceIdentifier"] as? String)
            ?? (physicalStores.first?["APFSPhysicalStore"] as? String) {
            return store
        }
        if let containerInfo = await info(container, runner: runner),
           let physicalStores = containerInfo["APFSPhysicalStores"] as? [[String: Any]],
           let store = (physicalStores.first?["APFSPhysicalStore"] as? String)
            ?? (physicalStores.first?["DeviceIdentifier"] as? String) {
            return store
        }
        return nil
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
