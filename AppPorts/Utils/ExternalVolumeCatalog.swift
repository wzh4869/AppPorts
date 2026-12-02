import Foundation

/// 可以作为迁移目标的外置盘。
///
/// 卷挂载与工具目录的挂载迁移共用这一份枚举：只保留外置、本地、可写、物理盘，
/// 磁盘映像与虚拟设备都排除，避免把 `.dmg` 或网络卷当成建卷目标。
enum ExternalVolumeCatalog {
    struct Candidate: Identifiable, Sendable, Equatable {
        let url: URL
        let uuid: String
        let availableBytes: Int64

        var id: String { uuid }
        var name: String { url.lastPathComponent }
    }

    static func available() -> [Candidate] {
        let keys: Set<URLResourceKey> = [
            .volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsLocalKey,
            .volumeIsReadOnlyKey, .volumeAvailableCapacityKey
        ]
        let roots = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []
        return roots.compactMap { root -> Candidate? in
            guard let values = try? root.resourceValues(forKeys: keys),
                  let uuid = values.volumeUUIDString,
                  values.volumeIsInternal == false,
                  values.volumeIsLocal == true,
                  values.volumeIsReadOnly == false,
                  SignatureBackupStorage.isPhysicalExternalVolume(root) else { return nil }
            return Candidate(url: root, uuid: uuid, availableBytes: Int64(values.volumeAvailableCapacity ?? 0))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
