import SwiftUI
import AppKit

extension CustomDirsView {
    func addConfig(_ config: CustomDirConfig) -> String? {
        do { try configStore.insert(config); return nil }
        catch { return error.localizedDescription }
    }

    func addAndMigrateConfig(_ config: CustomDirConfig, carrier: DirectoryCarrier) -> String? {
        if let errorMessage = addConfig(config) { return errorMessage }
        if carrier == .volume {
            selectedPane = .external
        }
        submitDirectoryTasks(
            title: "迁移目录".localized,
            pairs: [CustomDirPair.pendingMigration(for: config)]
        ) { pair, handler in
            try await Self.migratePair(pair, carrier: carrier, progressHandler: handler)
        }
        return nil
    }

    func removeConfig(_ config: CustomDirConfig) {
        if let job = activeJob(for: config) { migrationTasks.openJobDetail(job); return }
        guard !operationState.isBusy else { return }
        do { try configStore.remove(id: config.id) }
        catch { errorMessage = error.localizedDescription; showError = true; return }
        pairs.removeAll { $0.config.id == config.id }
        selectedLocalIDs.remove("\(config.id.uuidString)-\(CustomDirEntryKind.local.rawValue)")
        selectedExternalIDs.remove("\(config.id.uuidString)-\(CustomDirEntryKind.external.rawValue)")
        refresh()
    }

    func refresh(forceSizeRefresh: Bool = false) {
        guard isVisible else { return }
        directoryRefreshTask?.cancel()
        areMigrationRecordsReady = false
        let requestID = UUID()
        let requestedConfigs = configs
        refreshRequestID = requestID
        isScanning = true

        guard !requestedConfigs.isEmpty else {
            pairs = []
            managedLinks = []
            retainedTransfers = []
            areMigrationRecordsReady = true
            isScanning = false
            return
        }

        directoryRefreshTask = Task.detached(priority: .userInitiated) {
            let scanner = CustomDirScanner()
            let inspectionTask = Task.detached(priority: .utility) {
                () -> (ContainerMountStore.Inspection?, String?) in
                do {
                    let loaded = try ContainerMountStore.shared.recordsForInspection()
                    if let validationError = loaded.validationError { throw validationError }
                    return (loaded, nil)
                } catch {
                    return (nil, error.localizedDescription)
                }
            }

            let initialResult = await scanner.scan(configs: requestedConfigs, mountRecords: [])
            guard !Task.isCancelled else {
                inspectionTask.cancel()
                return
            }
            await MainActor.run {
                guard isVisible, refreshRequestID == requestID, configs == requestedConfigs else { return }
                pairs = initialResult
                selectedLocalIDs.formIntersection(Set(initialResult.map(\.local.id)))
                selectedExternalIDs.formIntersection(
                    Set(initialResult.map(\.external.id))
                        .union(initialResult.filter { $0.config.isVolumeCarrier }.map(\.local.id))
                )
            }
            let (inspection, inspectionError) = await withTaskCancellationHandler {
                await inspectionTask.value
            } onCancel: {
                inspectionTask.cancel()
            }
            guard !Task.isCancelled else { return }
            let links = inspection?.managedLinks.filter { link in
                requestedConfigs.contains {
                    DataPathTopology.relationship($0.localURL.path, link.originalPath) == .same
                }
            } ?? []
            let transfers = inspection?.transfers.filter { transfer in
                requestedConfigs.contains {
                    DataPathTopology.relationship($0.localURL.path, transfer.originalPath) == .same
                }
            } ?? []
            let relevantMountRecords = inspection?.mounts.filter { record in
                requestedConfigs.contains {
                    DataPathTopology.relationship(record.mountPointPath, $0.localURL.path) == .same
                }
            } ?? []
            let statusResult: [CustomDirPair]
            if relevantMountRecords.isEmpty {
                statusResult = initialResult
            } else {
                statusResult = await scanner.scan(configs: requestedConfigs, mountRecords: relevantMountRecords)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard isVisible, refreshRequestID == requestID, configs == requestedConfigs else { return }
                pairs = statusResult
                selectedLocalIDs.formIntersection(Set(statusResult.map(\.local.id)))
                selectedExternalIDs.formIntersection(
                    Set(statusResult.map(\.external.id))
                        .union(statusResult.filter { $0.config.isVolumeCarrier }.map(\.local.id))
                )
                if inspection != nil {
                    managedLinks = links
                    retainedTransfers = transfers
                    areMigrationRecordsReady = true
                } else {
                    managedLinks = []
                    retainedTransfers = []
                    areMigrationRecordsReady = false
                    errorMessage = inspectionError ?? "迁移记录无法读取，数据和记录已保留，未继续更改。".localized
                    showError = true
                }
            }

            let sizedResult = await scanner.measureSizes(for: statusResult, forceRefresh: forceSizeRefresh)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard isVisible, refreshRequestID == requestID, configs == requestedConfigs else { return }
                pairs = sizedResult
                isScanning = false
            }
        }
    }

    func invalidateRefresh() {
        directoryRefreshTask?.cancel()
        refreshRequestID = nil
        isScanning = false
    }

    func beginOperation() -> UUID? {
        guard let operationID = operationState.begin() else { return nil }
        invalidateRefresh()
        return operationID
    }

    func migrateSelected() {
        let selectedPairs = migratablePairs
        guard !selectedPairs.isEmpty else { return }
        pendingCarrierPairs = selectedPairs
        carrierChoiceRequest = Self.makeCarrierChoiceRequest(
            onLink: {
                DispatchQueue.main.async { beginMigration(with: .link) }
            },
            onVolume: {
                DispatchQueue.main.async { beginMigration(with: .volume) }
            },
            onCancel: {
                pendingCarrierPairs = []
            }
        )
    }

    func beginMigration(with carrier: DirectoryCarrier) {
        let selectedPairs = pendingCarrierPairs
        pendingCarrierPairs = []
        carrierChoiceRequest = nil
        guard !selectedPairs.isEmpty else { return }

        if selectedPairs.contains(where: { CustomDirValidator.isSystemProtectedDirectory($0.config.localURL) }) {
            errorMessage = CustomDirValidationError.localProtectedBySystem.localizedDescription
            showError = true
            return
        }

        if carrier == .volume {
            Task { @MainActor in
                let catalog = await ExternalVolumeCatalog.available()
                let fallbackURL = UserDefaults.standard.string(forKey: LaunchReadinessChecker.externalDrivePathKey)
                    .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                var resolvedTargets: [UUID: URL] = [:]
                for pair in selectedPairs {
                    switch ExternalVolumeCatalog.resolveTarget(
                        recordedBaseURL: pair.config.externalBaseURL,
                        catalog: catalog,
                        fallbackURL: fallbackURL
                    ) {
                    case .ready(let url):
                        resolvedTargets[pair.config.id] = url
                    case .encrypted:
                        errorMessage = "加密磁盘暂不支持创建卷".localized
                        showError = true
                        return
                    case .unavailable:
                        errorMessage = "尚未选择目标存储，请先在侧栏的目标存储里选一块外置盘。".localized
                        showError = true
                        return
                    }
                }
                if presentOwnershipAdvisoryIfNeeded(for: selectedPairs, carrier: carrier, resolvedTargets: resolvedTargets) {
                    return
                }
                startMigration(of: selectedPairs, carrier: carrier, resolvedTargets: resolvedTargets)
            }
            return
        }

        if presentOwnershipAdvisoryIfNeeded(for: selectedPairs, carrier: carrier) { return }
        startMigration(of: selectedPairs, carrier: carrier)
    }

    func presentOwnershipAdvisoryIfNeeded(
        for selectedPairs: [CustomDirPair],
        carrier: DirectoryCarrier,
        resolvedTargets: [UUID: URL] = [:]
    ) -> Bool {
        let advisory = OwnershipStorageAdvisory()
        let drives = Set(selectedPairs.compactMap { pair -> String? in
            let destination: URL
            if carrier == .volume {
                destination = resolvedTargets[pair.config.id] ?? pair.config.externalBaseURL
            } else {
                destination = pair.config.externalDestinationURL
            }
            guard let limitation = advisory.limitation(for: destination) else { return nil }
            let driveName = MountMigrationGuidance.driveName(for: destination.path)
            AppLogger.shared.logContext(
                "目录迁移目标盘不保存文件所有者",
                details: [
                    ("destination", destination.path),
                    ("drive_name", driveName),
                    ("carrier", carrier.rawValue),
                    ("limitation", String(describing: limitation))
                ],
                level: "WARN"
            )
            return limitation.advisoryMessage(driveName: driveName)
        })
        guard !drives.isEmpty else { return false }
        ownershipAdvisoryRequest = WarningSheetRequest(
            title: "这块磁盘不保存文件所有者".localized,
            tint: AppPalette.warning,
            intro: drives.sorted().joined(separator: "\n\n"),
            actions: [
                WarningAction("继续迁移".localized, style: .preferred) {
                    startMigration(of: selectedPairs, carrier: carrier, resolvedTargets: resolvedTargets)
                }
            ]
        )
        return true
    }

    func startMigration(
        of selectedPairs: [CustomDirPair],
        carrier: DirectoryCarrier,
        resolvedTargets: [UUID: URL] = [:]
    ) {
        if carrier == .volume {
            selectedPane = .external
        }
        submitDirectoryTasks(
            title: "迁移目录".localized,
            pairs: selectedPairs,
            onBeforeSubmit: {
                for pair in selectedPairs {
                    do { try configStore.updateCarrier(carrier, for: pair.config.id) }
                    catch {
                        AppLogger.shared.logError(
                            "记录承载方式失败",
                            error: error,
                            context: [("local_path", pair.config.localPath)]
                        )
                    }
                }
            }
        ) { pair, handler in
            try await Self.migratePair(
                pair,
                carrier: carrier,
                resolvedVolumeTarget: resolvedTargets[pair.config.id],
                progressHandler: handler
            )
        }
    }
}
