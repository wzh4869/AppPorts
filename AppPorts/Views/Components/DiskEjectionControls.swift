import SwiftUI
import AppKit

@MainActor
struct DiskEjectionControls: View {
    let externalURL: URL?
    let compact: Bool
    @ObservedObject private var controller = DiskEjectionController.shared
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var images = AppLibraryImageController.shared

    @State private var isCheckingBlockers = false
    @State private var isQuittingApps = false
    @State private var ejectPrompt: EjectPrompt?
    @State private var quitErrorMessage: String?

    private struct EjectPrompt: Identifiable {
        let id = UUID()
        let driveURL: URL
        let apps: [OverviewDashboardModel.ActiveExternalApp]
        let retryingPauseID: UUID?
    }

    private var selectedImage: AppLibraryImageService.Record? {
        guard let externalURL, let record = images.record,
              PortalImageLaunchPreparation.contains(externalURL.path, in: record.libraryPath ?? record.mountPath) else { return nil }
        return record
    }

    private var actionTitle: String { selectedImage == nil ? "弹出外置硬盘".localized : "卸载映像".localized }
    private var imagePaused: Bool {
        guard let record = selectedImage else { return false }
        return controller.imagePauses.contains { $0.imagePath == record.imagePath
            || $0.volumeUUIDs.contains(record.volumeUUID?.uppercased() ?? "") }
    }
    private var managedImagePaused: Bool {
        selectedImage == nil && controller.hasManagedImagePause(at: externalURL)
    }
    private var managedImagePauseState: DiskEjectionPauseStore.NetworkSharePauseState? {
        managedImagePaused ? controller.managedImagePauseState(at: externalURL) : nil
    }
    private var isPaused: Bool { imagePaused || managedImagePaused }

    private var relevantPauses: [DiskEjectionPauseStore.Pause] {
        controller.relevantPauses(for: externalURL)
    }

    private var pausedStatusText: String {
        if managedImagePaused {
            switch managedImagePauseState {
            case .sameSessionOnline:
                return "共享尚未断开，自动挂载已暂停".localized
            case .offline:
                return "已断开 · 暂停自动重连".localized
            default:
                return "已暂停自动处理".localized
            }
        }
        return "已暂停自动处理".localized
    }

    private var displayedErrorMessage: String? {
        quitErrorMessage ?? controller.errorMessage
    }

    init(externalURL: URL?, controller: DiskEjectionController? = nil, compact: Bool = false) {
        self.externalURL = externalURL
        self.compact = compact
        self._controller = ObservedObject(wrappedValue: controller ?? .shared)
    }

    var body: some View {
        Menu {
            if controller.isRequestingEjection {
                if let image = selectedImage {
                    Text(String(format: "正在卸载「%@」".localized, URL(fileURLWithPath: image.imagePath).deletingPathExtension().lastPathComponent))
                } else {
                    Text("正在请求弹出，自动挂载已暂停。".localized)
                }
            }
            if isPaused { Text(pausedStatusText) }
            if managedImagePaused, let url = externalURL {
                if managedImagePauseState == .sameSessionOnline {
                    Button("重试断开".localized) {
                        requestSafeEjection(driveURL: url, retryingPauseID: nil)
                    }
                }
                Button("恢复自动挂载".localized) {
                    controller.resumePausedImages(under: url) {
                        Task { _ = await OperationMaintenance.shared.run() }
                        NotificationCenter.default.post(name: .appPortsRecordsDidChange, object: nil)
                    }
                }
            }
            if selectedImage != nil || controller.offersInitialEjection(at: externalURL) {
                Button(actionTitle) {
                    requestSafeEjection(driveURL: externalURL, retryingPauseID: nil)
                }
            }
            if !relevantPauses.isEmpty {
                if controller.offersInitialEjection(at: externalURL) { Divider() }
                ForEach(relevantPauses) { pause in
                    Section(header: Text(pause.displayName)) {
                        Text(controller.state(for: pause).statusText)
                        if controller.state(for: pause) == .online {
                            Button("重试弹出".localized) {
                                let probeURL = pause.mountPaths.first.map(URL.init(fileURLWithPath:)) ?? externalURL
                                requestSafeEjection(driveURL: probeURL, retryingPauseID: pause.id)
                            }
                        }
                    }
                }
            }
        } label: {
            if isCheckingBlockers {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 26, height: 26)
            } else {
                Image(systemName: relevantPauses.isEmpty && !isPaused ? "eject" : "pause.circle")
                    .frame(width: 26, height: 26)
            }
        }
        .menuIndicator(compact ? .hidden : .visible)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundColor(.secondary)
        .tint(.secondary)
        .disabled(operations.isBusy || controller.isWorking || isCheckingBlockers)
        .accessibilityLabel(actionTitle)
        .help(selectedImage != nil ? "卸载映像并暂停自动挂载，选择“重新挂载映像”可恢复。".localized
            : managedImagePaused ? pausedStatusText
                : relevantPauses.isEmpty ? "弹出整块外置硬盘及其所有卷。".localized
                    : "此磁盘的自动挂载已暂停。请重新插入设备以恢复自动挂载。".localized)
        .task { await controller.observeDisks() }
        .task(id: controller.needsRefresh || !controller.pauses.isEmpty || controller.hasSessionNetworkImagePause) {
            guard controller.needsRefresh || !controller.pauses.isEmpty || controller.hasSessionNetworkImagePause else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, controller.needsRefresh || !controller.pauses.isEmpty || controller.hasSessionNetworkImagePause else { break }
                await controller.refresh()
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            Task { await controller.refresh() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            Task { await controller.refresh() }
        }
        .sheet(item: $ejectPrompt) { prompt in
            EjectGracefulQuitConfirmationSheet(
                apps: prompt.apps,
                isSubmitting: isQuittingApps,
                onCancel: { ejectPrompt = nil },
                onConfirm: { confirmEjectAfterGracefulQuit(prompt) }
            )
        }
        .alert(actionTitle, isPresented: Binding(
            get: { displayedErrorMessage != nil },
            set: {
                if !$0 {
                    quitErrorMessage = nil
                    controller.errorMessage = nil
                }
            }
        )) {
            Button("好".localized, role: .cancel) {
                quitErrorMessage = nil
                controller.errorMessage = nil
            }
        } message: { Text(displayedErrorMessage ?? "") }
    }

    private func requestSafeEjection(driveURL: URL?, retryingPauseID: UUID?) {
        guard !isCheckingBlockers else { return }
        guard let driveURL else {
            controller.eject(at: nil, retrying: retryingPauseID)
            return
        }
        isCheckingBlockers = true
        let legacy = selectedImage
        Task {
            defer { isCheckingBlockers = false }
            let blockers = await OverviewDashboardModel.inspectAppsBlockingEjection(
                externalDriveURL: driveURL,
                legacyImageRecord: legacy
            )
            guard !Task.isCancelled else { return }
            if blockers.isEmpty {
                controller.eject(
                    at: retryingPauseID == nil ? driveURL : nil,
                    retrying: retryingPauseID
                )
            } else {
                ejectPrompt = EjectPrompt(
                    driveURL: driveURL,
                    apps: blockers,
                    retryingPauseID: retryingPauseID
                )
            }
        }
    }

    private func confirmEjectAfterGracefulQuit(_ prompt: EjectPrompt) {
        guard !isQuittingApps else { return }
        isQuittingApps = true
        Task {
            defer { isQuittingApps = false }
            do {
                try await OverviewDashboardModel.requestGracefulQuit(for: prompt.apps)
            } catch ManualSparseCompactService.CompactError.appsStillRunning(let names) {
                ejectPrompt = nil
                quitErrorMessage = String(
                    format: "以下应用未能退出，已取消拔盘（不会强制关闭未保存的工作）：%@".localized,
                    names.joined(separator: "、")
                )
                return
            } catch {
                ejectPrompt = nil
                quitErrorMessage = error.localizedDescription
                return
            }
            ejectPrompt = nil
            controller.eject(
                at: prompt.retryingPauseID == nil ? prompt.driveURL : nil,
                retrying: prompt.retryingPauseID
            )
        }
    }
}
