import SwiftUI

@MainActor
final class DetachedCacheModel: ObservableObject {
    static let shared = DetachedCacheModel()

    @Published private(set) var items: [DetachedExternalCache] = []
    @Published private(set) var isScanning = false
    @Published private(set) var isTrashing = false
    @Published var statusNotice: String?
    @Published var errorMessage: String?

    private var scanTask: Task<Void, Never>?

    func refresh(drives: [RegisteredExternalDrive]) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard !AppOperationState.shared.isBusy, !DiskEjectionController.shared.isWorking else { return }
        scanTask?.cancel()
        isScanning = true
        let ejection = DiskEjectionController.shared
        let driveSnapshot = drives
        scanTask = Task { [weak self] in
            let suppressedPaths = Set(
                driveSnapshot
                    .filter { ejection.suppressesVolumeAccess(at: $0.url) }
                    .map { DiskEjectionController.standardizedPath($0.url.path) }
            )
            let result: [DetachedExternalCache] = await Task.detached(priority: .utility) {
                let claimed = (try? DetachedCacheCleaner.collectLiveClaimedPaths()) ?? []
                return DetachedCacheCleaner.scan(
                    drives: driveSnapshot,
                    claimedPaths: claimed,
                    isSuppressed: { url in
                        suppressedPaths.contains(DiskEjectionController.standardizedPath(url.path))
                    }
                )
            }.value
            guard let self, !Task.isCancelled else { return }
            if self.items.map(\.id) != result.map(\.id) {
                AppLogger.shared.logContext(
                    "废弃外置缓存扫描完成",
                    details: [("count", String(result.count)), ("drives", String(driveSnapshot.count))]
                )
            }
            self.items = result
            self.isScanning = false
        }
    }

    func trash(_ targets: [DetachedExternalCache], onCompleted: @escaping () -> Void) {
        guard !targets.isEmpty, !isTrashing else { return }
        isTrashing = true
        statusNotice = nil
        errorMessage = nil
        let targetPaths = targets.map(\.externalURL)
        let totalBytes = targets.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let title = "清理废弃外置缓存".localized
        let ejection = DiskEjectionController.shared
        let suppressedPaths = Set(
            targets
                .filter { ejection.suppressesVolumeAccess(at: $0.driveURL) }
                .map { DiskEjectionController.standardizedPath($0.driveURL.path) }
        )

        MigrationTaskCenter.shared.submit(
            title: title,
            category: .appData,
            resources: MigrationResources(paths: targetPaths, keys: ["all-file-operations"]),
            operation: { _ in
                var warnings: [String] = []
                var trashedCount = 0
                let lock = OperationLock()
                guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else {
                    throw NSError(
                        domain: "AppPorts.DetachedCacheCleanup",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: lock.admissionFailureReason ?? "其他操作正在进行，请稍后重试。".localized]
                    )
                }
                defer { lock.release() }
                for target in targets {
                    try Task.checkCancellation()
                    do {
                        try ContainerMountStore.shared.recheckWriterAdmission()
                        let claimed = try DetachedCacheCleaner.collectLiveClaimedPaths()
                        let didTrash = try DetachedCacheCleaner.trash(
                            target,
                            claimedPaths: claimed,
                            isSuppressed: { url in
                                suppressedPaths.contains(DiskEjectionController.standardizedPath(url.path))
                            }
                        )
                        if didTrash { trashedCount += 1 }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        AppLogger.shared.logError("将废弃外置缓存移到废纸篓失败", error: error, context: [("path", target.externalURL.path)])
                        warnings.append("\(target.name): \(error.localizedDescription)")
                    }
                }
                await MainActor.run {
                    if trashedCount > 0 {
                        let summary = "已移到废纸篓，可在废纸篓中还原或清倒以释放空间".localized
                        self.statusNotice = summary
                    }
                    if !warnings.isEmpty {
                        self.errorMessage = warnings.joined(separator: "\n")
                    }
                }
                guard warnings.isEmpty else {
                    throw NSError(
                        domain: "AppPorts.DetachedCacheCleanup",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: warnings.joined(separator: "\n\n")]
                    )
                }
                _ = totalBytes
                return nil
            },
            completion: { [weak self] in
                self?.isTrashing = false
                onCompleted()
            }
        )
    }
}

struct DetachedCacheObserver: View {
    @ObservedObject private var model = DetachedCacheModel.shared
    @ObservedObject private var driveRegistry = ExternalDriveRegistry.shared
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var diskEjection = DiskEjectionController.shared

    var body: some View {
        Color.clear
            .onAppear {
                model.refresh(drives: driveRegistry.drives)
            }
            .onChange(of: operations.recordsRevision) { _ in
                model.refresh(drives: driveRegistry.drives)
            }
            .onChange(of: operations.isBusy) { isBusy in
                if !isBusy { model.refresh(drives: driveRegistry.drives) }
            }
            .onChange(of: driveRegistry.drives) { drives in
                model.refresh(drives: drives)
            }
            .onChange(of: diskEjection.yieldRevision) { _ in
                model.refresh(drives: driveRegistry.drives)
            }
            .onChange(of: diskEjection.isWorking) { isWorking in
                if !isWorking { model.refresh(drives: driveRegistry.drives) }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
                model.refresh(drives: driveRegistry.drives)
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
                model.refresh(drives: driveRegistry.drives)
            }
    }
}

struct DetachedCacheCard: View {
    let onRefresh: () -> Void
    @ObservedObject private var model = DetachedCacheModel.shared
    @ObservedObject private var driveRegistry = ExternalDriveRegistry.shared
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var diskEjection = DiskEjectionController.shared
    @State private var selectedIDs: Set<String> = []
    @State private var hasInitializedSelection = false
    @State private var confirmingTrash = false

    private var selectedItems: [DetachedExternalCache] {
        model.items.filter { selectedIDs.contains($0.id) }
    }

    private var selectedBytes: Int64 {
        selectedItems.reduce(0) { $0 + $1.sizeBytes }
    }

    private var totalBytes: Int64 {
        model.items.reduce(0) { $0 + $1.sizeBytes }
    }

    private var isBusy: Bool {
        operations.isBusy || diskEjection.isWorking || model.isTrashing
    }

    var body: some View {
        if !model.items.isEmpty || model.statusNotice != nil || model.errorMessage != nil {
            cardContent
                .onAppear {
                    syncSelection(with: model.items)
                }
                .onChange(of: model.items.map(\.id)) { _ in
                    syncSelection(with: model.items)
                }
                .alert("将所选废弃缓存移到废纸篓？".localized, isPresented: $confirmingTrash) {
                    Button("取消".localized, role: .cancel) {}
                    Button("移到废纸篓".localized, role: .destructive) {
                        let targets = selectedItems
                        model.trash(targets) {
                            onRefresh()
                            model.refresh(drives: driveRegistry.drives)
                        }
                    }
                } message: {
                    Text(
                        String(
                            format: "所选 %lld 项（共 %@）将移到废纸篓，不会影响当前正在使用的应用数据；可在废纸篓中还原或清倒。".localized,
                            Int64(selectedItems.count),
                            LocalizedByteCountFormatter.string(fromByteCount: selectedBytes)
                        )
                    )
                }
        }
    }

    private var cardContent: some View {
        AppSettingsGroup(title: "废弃外置缓存".localized) {
            HStack(spacing: 10) {
                if !model.items.isEmpty {
                    Text(
                        "\(model.items.count) · "
                            + LocalizedByteCountFormatter.string(fromByteCount: totalBytes)
                    )
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                    Button("移到废纸篓".localized) {
                        confirmingTrash = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isBusy || selectedItems.isEmpty)
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                if !model.items.isEmpty {
                    Text("本地入口已被清理或重建，可安全移到废纸篓释放空间。".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                        .padding(.vertical, 10)

                    ForEach(model.items) { item in
                        Divider()
                        cacheRow(item)
                    }
                }

                if let notice = model.statusNotice {
                    if !model.items.isEmpty { Divider() }
                    banner(text: notice, tint: .green, icon: "checkmark.circle.fill") {
                        model.statusNotice = nil
                    }
                }

                if let error = model.errorMessage {
                    if !model.items.isEmpty || model.statusNotice != nil { Divider() }
                    banner(text: error, tint: .orange, icon: "exclamationmark.triangle.fill") {
                        model.errorMessage = nil
                    }
                }
            }
        }
    }

    private func cacheRow(_ item: DetachedExternalCache) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle(
                isOn: Binding(
                    get: { selectedIDs.contains(item.id) },
                    set: { checked in
                        if checked { selectedIDs.insert(item.id) }
                        else { selectedIDs.remove(item.id) }
                    }
                )
            ) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(isBusy)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: item.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.dataDirType.localizedTitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Text(verbatim: item.reasonText + " · " + item.externalURL.path)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.externalURL.path)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(LocalizedByteCountFormatter.string(fromByteCount: item.sizeBytes))
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .monospacedDigit()

            Button {
                AppTransferFinderReveal.openInFinder(item.externalURL)
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("在 Finder 中显示".localized)
            .accessibilityLabel("在 Finder 中显示".localized)
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 10)
    }

    private func banner(text: String, tint: Color, icon: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12.5))
                .foregroundStyle(tint)
            Text(verbatim: text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            Button("关闭".localized, action: onDismiss)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
        .padding(.vertical, 10)
    }

    private func syncSelection(with items: [DetachedExternalCache]) {
        let validIDs = Set(items.map(\.id))
        if !hasInitializedSelection && !items.isEmpty {
            selectedIDs = validIDs
            hasInitializedSelection = true
        } else {
            let newIDs = validIDs.subtracting(selectedIDs)
            if selectedIDs.isEmpty && !items.isEmpty {
                selectedIDs = validIDs
            } else {
                selectedIDs.formIntersection(validIDs)
                if !newIDs.isEmpty && items.count == newIDs.count {
                    selectedIDs = validIDs
                }
            }
        }
    }
}
