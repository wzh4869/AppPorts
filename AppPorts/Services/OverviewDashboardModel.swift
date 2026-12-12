//
//  OverviewDashboardModel.swift
//  AppPorts
//
//  Aggregates external storage status, migrated apps/volumes/images/links,
//  on-demand speed benchmarks, and manual space reclamation for the Overview tab.
//

import AppKit
import Foundation

@MainActor
final class OverviewDashboardModel: ObservableObject {
    struct DetailItem: Identifiable, Equatable {
        let id: String
        let title: String
        let subtitle: String
        let status: String
    }

    enum CategoryKind: String, Identifiable {
        case apps
        case apfsVolumes
        case sparseImages
        case symlinks

        var id: String { rawValue }
    }

    struct CategorySummary: Identifiable {
        let kind: CategoryKind
        let title: String
        let badge: String?
        let detail: String
        let count: Int
        let countText: String
        let sizeText: String?
        let compactTarget: ManualSparseCompactService.Target?
        let revealURL: URL?
        let items: [DetailItem]

        var id: CategoryKind { kind }
    }

    struct DriveSnapshot {
        let displayPath: String
        let formatBadge: String
        let isOnline: Bool
        let statusText: String
        let fileSystem: BackingDestinationFileSystem?
        let space: StorageSpaceSnapshot?
        let localSpace: StorageSpaceSnapshot?
        let legacyImageRecord: AppLibraryImageService.Record?
    }

    @Published private(set) var drive: DriveSnapshot?
    @Published private(set) var categories: [CategorySummary] = []
    @Published private(set) var totalAppsCount: Int = 0
    @Published private(set) var totalDataItemsCount: Int = 0
    @Published private(set) var isRefreshing: Bool = false
    @Published private(set) var isBenchmarking: Bool = false
    @Published private(set) var benchmarkResultsByTarget: [String: ExternalDriveSpeedBenchmark.Result] = [:]
    @Published var errorMessage: String?
    @Published var statusNotice: String?

    private static let benchmarkDefaultsKey = "externalDriveSpeedBenchmarks"
    private static let maxPersistedBenchmarks = 20

    private let store: ContainerMountStore
    private let benchmark: ExternalDriveSpeedBenchmark
    private let defaults: UserDefaults
    private var refreshTask: Task<Void, Never>?
    private var benchmarkTask: Task<Void, Never>?

    init(
        store: ContainerMountStore = .shared,
        benchmark: ExternalDriveSpeedBenchmark = ExternalDriveSpeedBenchmark(),
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.benchmark = benchmark
        self.defaults = defaults
        self.benchmarkResultsByTarget = Self.loadBenchmarks(from: defaults)
    }

    func currentBenchmarkResult(
        for externalURL: URL?,
        suppressVolumeAccess: Bool = false
    ) -> ExternalDriveSpeedBenchmark.Result? {
        guard let externalURL else { return nil }
        let pathKey = externalURL.standardizedFileURL.path
        if suppressVolumeAccess {
            return benchmarkResultsByTarget[pathKey]
        }
        if let key = benchmarkCacheKey(for: externalURL), let hit = benchmarkResultsByTarget[key] {
            return hit
        }
        return benchmarkResultsByTarget[pathKey]
    }

    func benchmarkCacheKey(for externalURL: URL?) -> String? {
        guard let externalURL else { return nil }
        return DiskUtility.mountedVolumeUUID(at: externalURL)?.uppercased() ?? externalURL.standardizedFileURL.path
    }

    /// Cancels any in-flight volume probe or speed test immediately so Finder ejection
    /// is never blocked by AppPorts holding a descriptor on the external volume.
    func yieldForEjection() {
        refreshTask?.cancel()
        refreshTask = nil
        benchmarkTask?.cancel()
        benchmarkTask = nil
        isRefreshing = false
        isBenchmarking = false
    }

    func refresh(
        externalDriveURL: URL?,
        externalApps: [AppItem],
        legacyImageRecord: AppLibraryImageService.Record?,
        suppressVolumeAccess: Bool = false
    ) {
        refreshTask?.cancel()
        isRefreshing = true
        let store = self.store
        let appsSnapshot = externalApps
        let imageRecord = legacyImageRecord
        let previousDrive = self.drive

        refreshTask = Task {
            let computed = await Task.detached(priority: .utility) {
                Self.buildSnapshot(
                    store: store,
                    externalDriveURL: externalDriveURL,
                    externalApps: appsSnapshot,
                    legacyImageRecord: imageRecord,
                    suppressVolumeAccess: suppressVolumeAccess,
                    previousDrive: previousDrive
                )
            }.value
            guard !Task.isCancelled else { return }
            self.drive = computed.drive
            self.categories = computed.categories
            self.totalAppsCount = computed.totalAppsCount
            self.totalDataItemsCount = computed.totalDataItemsCount
            self.isRefreshing = false
        }
    }

    func runSpeedBenchmark(at externalDriveURL: URL?, sampleBytes: Int64? = nil) {
        guard !isBenchmarking, let externalDriveURL else { return }
        isBenchmarking = true
        errorMessage = nil
        statusNotice = nil
        let cacheKey = benchmarkCacheKey(for: externalDriveURL)
        let pathKey = externalDriveURL.standardizedFileURL.path
        let benchmark = self.benchmark

        benchmarkTask?.cancel()
        benchmarkTask = Task {
            defer { self.isBenchmarking = false }
            do {
                let result = try await benchmark.measure(in: externalDriveURL, sampleBytes: sampleBytes)
                guard !Task.isCancelled else { return }
                if let cacheKey {
                    self.benchmarkResultsByTarget[cacheKey] = result
                }
                self.benchmarkResultsByTarget[pathKey] = result
                Self.saveBenchmarks(self.benchmarkResultsByTarget, to: self.defaults)
                self.statusNotice = "测速完成，临时测试文件已清理".localized
            } catch is CancellationError {
                return
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private static func loadBenchmarks(from defaults: UserDefaults) -> [String: ExternalDriveSpeedBenchmark.Result] {
        guard let data = defaults.data(forKey: benchmarkDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: ExternalDriveSpeedBenchmark.Result].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func saveBenchmarks(
        _ results: [String: ExternalDriveSpeedBenchmark.Result],
        to defaults: UserDefaults
    ) {
        var trimmed = results
        if trimmed.count > maxPersistedBenchmarks {
            let sorted = trimmed.sorted { $0.value.measuredAt > $1.value.measuredAt }
            trimmed = Dictionary(uniqueKeysWithValues: sorted.prefix(maxPersistedBenchmarks).map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(trimmed) {
            defaults.set(data, forKey: benchmarkDefaultsKey)
        }
    }

    func cancelBenchmark() {
        benchmarkTask?.cancel()
        benchmarkTask = nil
        isBenchmarking = false
    }

    // MARK: - Pure Snapshot Builder (off MainActor)

    private struct ComputedSnapshot {
        let drive: DriveSnapshot?
        let categories: [CategorySummary]
        let totalAppsCount: Int
        let totalDataItemsCount: Int
    }

    private nonisolated static func buildSnapshot(
        store: ContainerMountStore,
        externalDriveURL: URL?,
        externalApps: [AppItem],
        legacyImageRecord: AppLibraryImageService.Record?,
        suppressVolumeAccess: Bool,
        previousDrive: DriveSnapshot? = nil
    ) -> ComputedSnapshot {
        let localSpace = StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/System/Volumes/Data"))
            ?? StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/"))
        let inspection = (try? store.recordsForInspection()) ?? ContainerMountStore.Inspection(
            mounts: [],
            cleanups: [],
            transfers: [],
            managedLinks: [],
            remountInterventions: [:],
            preservedMaterials: [],
            pools: [],
            validationError: nil
        )
        let activeLegacyImage: AppLibraryImageService.Record? = {
            guard let externalDriveURL, let legacyImageRecord else { return nil }
            let root = legacyImageRecord.libraryPath ?? legacyImageRecord.mountPath
            return PortalImageLaunchPreparation.contains(externalDriveURL.path, in: root) ? legacyImageRecord : nil
        }()

        let driveSnapshot: DriveSnapshot? = externalDriveURL.map { url in
            let mountedRoot = DiskEjectionController.mountedExternalVolumeRoot(for: url)
            let isOnline = suppressVolumeAccess
                ? (mountedRoot != nil)
                : (FileManager.default.fileExists(atPath: url.path) && StorageSpaceSnapshot.read(at: url) != nil)
            let displayPath: String
            let formatBadge: String
            let statusText: String
            let detectedFS: BackingDestinationFileSystem?
            let space: StorageSpaceSnapshot?

            if let legacy = activeLegacyImage {
                displayPath = legacy.libraryPath ?? legacy.mountPath
                let canReusePrevious = suppressVolumeAccess && isOnline && previousDrive?.displayPath == displayPath
                space = canReusePrevious ? previousDrive?.space : (suppressVolumeAccess ? nil : StorageSpaceSnapshot.read(at: url))
                detectedFS = canReusePrevious ? previousDrive?.fileSystem : ((!suppressVolumeAccess && isOnline) ? BackingEngineRouter.detectFileSystem(at: url) : nil)
                let isSMB = legacy.networkShareURL != nil
                formatBadge = isSMB ? "SMB · 已有映像".localized : "已有映像".localized
                let imageName = URL(fileURLWithPath: legacy.imagePath).lastPathComponent
                if isOnline {
                    statusText = isSMB
                        ? String(format: "正常在线 · 复用原有 %@，支持断网重连".localized, imageName)
                        : String(format: "正常在线 · 复用原有 %@".localized, imageName)
                } else {
                    statusText = "当前未连接或已卸载".localized
                }
            } else {
                displayPath = mountedRoot ?? (suppressVolumeAccess ? url.path : (DiskUtility.mountedVolumePath(containing: url) ?? url.path))
                let canReusePrevious = suppressVolumeAccess && isOnline && previousDrive?.displayPath == displayPath
                space = canReusePrevious ? previousDrive?.space : (suppressVolumeAccess ? nil : StorageSpaceSnapshot.read(at: url))
                detectedFS = canReusePrevious ? previousDrive?.fileSystem : ((!suppressVolumeAccess && isOnline) ? BackingEngineRouter.detectFileSystem(at: url) : nil)
                formatBadge = detectedFS?.displayName ?? (canReusePrevious ? (previousDrive?.formatBadge ?? "外置盘".localized) : "未知格式".localized)
                if !isOnline {
                    statusText = "当前未连接或已推出".localized
                } else if detectedFS == .apfs {
                    statusText = "正常在线 · 原生 APFS 卷直接挂载，删除文件即刻释放空间".localized
                } else if detectedFS?.isNetworkFileSystem == true {
                    statusText = "正常在线 · 自动通过稀疏磁盘映像承载沙盒挂载，支持断网重连".localized
                } else {
                    statusText = "正常在线 · 自动通过稀疏磁盘映像承载沙盒挂载（免格盘）".localized
                }
            }

            return DriveSnapshot(
                displayPath: displayPath,
                formatBadge: formatBadge,
                isOnline: isOnline,
                statusText: statusText,
                fileSystem: detectedFS,
                space: space,
                localSpace: localSpace,
                legacyImageRecord: activeLegacyImage
            )
        }

        // Partition mount records cleanly so zero-count rows are auto-hidden.
        let legacyRoot = activeLegacyImage.map { $0.libraryPath ?? $0.mountPath }
        let legacyChildMounts = legacyRoot.map { root in
            inspection.mounts.filter { PortalImageLaunchPreparation.contains($0.externalRootPath, in: root) }
        } ?? []
        let legacyChildIDs = Set(legacyChildMounts.map(\.id))

        let physicalMounts = inspection.mounts.filter {
            $0.effectiveBackingEngine == .apfsSubvolume && !legacyChildIDs.contains($0.id)
        }
        let sparseMounts = inspection.mounts.filter { $0.effectiveBackingEngine == .sparseBundle }
        let managedLinks = inspection.managedLinks

        var categories: [CategorySummary] = []

        // 1. External Apps (only if > 0)
        if !externalApps.isEmpty {
            let totalBytes = externalApps.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
            let sizeText = totalBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: totalBytes) : nil
            let detail = activeLegacyImage != nil
                ? String(format: "存放于原有应用库映像 %@".localized, legacyRoot ?? "")
                : "已从本机迁往外置存储，桌面启动无感".localized
            let items = externalApps.prefix(12).map { app in
                DetailItem(
                    id: app.id,
                    title: app.name,
                    subtitle: app.path.path,
                    status: app.status == "已链接" ? "已链接".localized : "外置".localized
                )
            }
            categories.append(CategorySummary(
                kind: .apps,
                title: "外置应用".localized,
                badge: nil,
                detail: detail,
                count: externalApps.count,
                countText: String(format: "%d 个".localized, externalApps.count),
                sizeText: sizeText,
                compactTarget: nil,
                revealURL: externalDriveURL,
                items: items
            ))
        }

        // 2. Physical APFS Data Volumes (only if > 0)
        if !physicalMounts.isEmpty {
            let onlineCount = physicalMounts.filter { DiskUtility.isMountPoint($0.mountPointURL) }.count
            let cleanName: (String) -> String = { raw in
                raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
            }
            let appNames = Array(NSOrderedSet(array: physicalMounts.map { cleanName($0.appName) }).compactMap { $0 as? String })
            let previewNames = appNames.prefix(4).joined(separator: "、")
            let detail: String
            if onlineCount == physicalMounts.count {
                detail = previewNames.isEmpty
                    ? "原生 APFS 卷直接挂载，删除文件即刻腾出空间".localized
                    : String(format: "%@ 等 · 性能无损，删文件即刻腾出空间".localized, previewNames)
            } else {
                detail = String(format: "在线 %d/%d 项 · 原生 APFS 卷直接挂载".localized, onlineCount, physicalMounts.count)
            }
            let items = physicalMounts.map { rec in
                let mounted = DiskUtility.isMountPoint(rec.mountPointURL)
                return DetailItem(
                    id: rec.id,
                    title: "\(cleanName(rec.appName)) · \(rec.mountPointURL.lastPathComponent)",
                    subtitle: rec.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: mounted ? "在线".localized : "离线".localized
                )
            }
            categories.append(CategorySummary(
                kind: .apfsVolumes,
                title: "直连数据卷".localized,
                badge: "物理 APFS".localized,
                detail: detail,
                count: physicalMounts.count,
                countText: String(format: "%d 项".localized, physicalMounts.count),
                sizeText: nil,
                compactTarget: nil,
                revealURL: nil,
                items: items
            ))
        }

        // 3. Sparse Disk Image OR Legacy App Library Image (only if active legacy image or sparse mounts > 0)
        if let legacy = activeLegacyImage {
            let imageURL = URL(fileURLWithPath: legacy.imagePath)
            let bandsBytes = SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: imageURL)
            let sizeText = bandsBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: bandsBytes) : nil
            let imageName = imageURL.lastPathComponent
            let detail = legacyChildMounts.isEmpty
                ? String(format: "%@ · 复用原有应用库映像".localized, imageName)
                : String(format: "%@ · 含 %d 个数据卷，共用原映像不嵌套".localized, imageName, legacyChildMounts.count)
            let items = legacyChildMounts.map { rec in
                DetailItem(
                    id: rec.id,
                    title: "\(rec.appName) · \(rec.mountPointURL.lastPathComponent)",
                    subtitle: rec.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: DiskUtility.isMountPoint(rec.mountPointURL) ? "在线".localized : "离线".localized
                )
            }
            categories.append(CategorySummary(
                kind: .sparseImages,
                title: "应用库映像".localized,
                badge: "已兼容复用".localized,
                detail: detail,
                count: max(1, legacyChildMounts.count),
                countText: legacyChildMounts.isEmpty
                    ? "1 个映像".localized
                    : String(format: "%d 项".localized, legacyChildMounts.count),
                sizeText: sizeText,
                compactTarget: .appLibraryImage(legacy),
                revealURL: imageURL,
                items: items
            ))
        } else if !sparseMounts.isEmpty {
            let groupedPaths = Array(Set(sparseMounts.compactMap(\.imagePath))).sorted()
            let primaryImagePath = groupedPaths.first
            let totalBandsBytes = groupedPaths.reduce(Int64(0)) { acc, path in
                acc + SparseBundleCommandSet.bandsPhysicalBytes(bundleURL: URL(fileURLWithPath: path))
            }
            let totalLogical = inspection.pools.reduce(Int64(0)) { acc, pool in
                acc + (pool.lastKnownLogicalUsedBytes ?? 0)
            } + sparseMounts.filter { $0.poolID == nil }.reduce(Int64(0)) { acc, rec in
                acc + (rec.lastKnownLogicalUsedBytes ?? 0)
            }
            let reclaimable = totalLogical > 0 ? max(0, totalBandsBytes - totalLogical) : 0
            let hasDirty = sparseMounts.contains { $0.imageHealth == .dirty }
            let imageLabel = primaryImagePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "AppPorts.sparsebundle"

            let detail: String
            if hasDirty {
                detail = String(format: "%@ · 检测到异常断开，挂载前会自动只读检查".localized, imageLabel)
            } else if reclaimable >= 512 * 1024 * 1024 {
                detail = String(
                    format: "%@ · 可回收约 %@".localized,
                    imageLabel,
                    LocalizedByteCountFormatter.string(fromByteCount: reclaimable)
                )
            } else {
                detail = String(format: "%@ · 按实际写入占用空间".localized, imageLabel)
            }

            let compactTarget: ManualSparseCompactService.Target? = primaryImagePath.map { path in
                let members = sparseMounts.filter { $0.imagePath == path }
                let poolID = members.first?.poolID
                let encrypted = members.first?.isEncrypted == true
                return .managedDataImage(
                    imagePath: path,
                    poolID: poolID,
                    volumeUUIDs: members.map(\.volumeUUID),
                    isEncrypted: encrypted
                )
            }

            let items = sparseMounts.map { rec in
                let status: String
                if rec.imageHealth == .maintenance {
                    status = "维护中".localized
                } else if rec.imageHealth == .dirty {
                    status = "待检查".localized
                } else {
                    status = DiskUtility.isMountPoint(rec.mountPointURL) ? "在线".localized : "离线".localized
                }
                return DetailItem(
                    id: rec.id,
                    title: "\(rec.appName) · \(rec.mountPointURL.lastPathComponent)",
                    subtitle: rec.mountPointPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                    status: status
                )
            }
            categories.append(CategorySummary(
                kind: .sparseImages,
                title: "稀疏磁盘映像".localized,
                badge: hasDirty ? "待检查".localized : nil,
                detail: detail,
                count: sparseMounts.count,
                countText: String(format: "%d 项".localized, sparseMounts.count),
                sizeText: totalBandsBytes > 0 ? LocalizedByteCountFormatter.string(fromByteCount: totalBandsBytes) : nil,
                compactTarget: compactTarget,
                revealURL: primaryImagePath.map { URL(fileURLWithPath: $0) },
                items: items
            ))
        }

        // 4. Managed Symlinks (only if > 0)
        if !managedLinks.isEmpty {
            let previewNames = managedLinks.prefix(4).map { URL(fileURLWithPath: $0.originalPath).lastPathComponent }.joined(separator: "、")
            let detail = previewNames.isEmpty
                ? "非沙盒目录符号链接映射".localized
                : String(format: "%@ 等非沙盒目录映射".localized, previewNames)
            let items = managedLinks.map { link in
                DetailItem(
                    id: link.id,
                    title: URL(fileURLWithPath: link.originalPath).lastPathComponent,
                    subtitle: link.destinationPath,
                    status: "符号链接".localized
                )
            }
            categories.append(CategorySummary(
                kind: .symlinks,
                title: "快捷链接".localized,
                badge: "符号链接".localized,
                detail: detail,
                count: managedLinks.count,
                countText: String(format: "%d 项".localized, managedLinks.count),
                sizeText: nil,
                compactTarget: nil,
                revealURL: externalDriveURL,
                items: items
            ))
        }

        let totalDataItems = inspection.mounts.count + managedLinks.count
        return ComputedSnapshot(
            drive: driveSnapshot,
            categories: categories,
            totalAppsCount: externalApps.count,
            totalDataItemsCount: totalDataItems
        )
    }
}
