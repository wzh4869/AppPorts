import SwiftUI
import AppKit

@MainActor
struct DiskEjectionControls: View {
    let externalURL: URL?
    let compact: Bool
    @ObservedObject private var controller = DiskEjectionController.shared
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var images = AppLibraryImageController.shared
    @State private var isHovered = false

    private var selectedImage: AppLibraryImageService.Record? {
        guard let externalURL, let record = images.record,
              PortalImageLaunchPreparation.contains(externalURL.path, in: record.libraryPath ?? record.mountPath) else { return nil }
        return record
    }

    private var actionTitle: String { selectedImage == nil ? "弹出外置硬盘".localized : "断开存储空间".localized }
    private var imagePaused: Bool {
        guard let record = selectedImage else { return false }
        return controller.imagePauses.contains { $0.imagePath == record.imagePath
            || $0.volumeUUIDs.contains(record.volumeUUID?.uppercased() ?? "") }
    }

    init(externalURL: URL?, controller: DiskEjectionController? = nil, compact: Bool = false) {
        self.externalURL = externalURL
        self.compact = compact
        self._controller = ObservedObject(wrappedValue: controller ?? .shared)
    }

    var body: some View {
        let isDisabled = operations.isBusy || controller.isWorking
        let menu = Menu {
            if controller.isRequestingEjection {
                if let image = selectedImage {
                    Text(String(format: "正在断开「%@」".localized, URL(fileURLWithPath: image.imagePath).deletingPathExtension().lastPathComponent))
                } else {
                    Text("正在请求弹出，自动挂载已暂停。".localized)
                }
            }
            if imagePaused { Text("已暂停自动处理".localized) }
            if selectedImage != nil || controller.offersInitialEjection(at: externalURL) {
                Button(actionTitle) { controller.eject(at: externalURL) }
            }
            if !controller.pauses.isEmpty {
                if controller.offersInitialEjection(at: externalURL) { Divider() }
                ForEach(controller.pauses) { pause in
                    Section(header: Text(pause.displayName)) {
                        Text(controller.state(for: pause).statusText)
                        if controller.state(for: pause) == .online {
                            Button("重试弹出".localized) { controller.eject(at: nil, retrying: pause.id) }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: controller.pauses.isEmpty && !imagePaused ? "eject" : "pause.circle")
                .font(AppIconMetrics.action)
                .frame(width: compact ? 22 : 26, height: compact ? 22 : 26)
        }
        .menuIndicator(compact ? .hidden : .visible)
        .menuStyle(.borderlessButton)
        .fixedSize()

        Group {
            if compact {
                menu
                    .sidebarCompactIconControl(isHovered: isHovered, isDisabled: isDisabled)
                    .onHover { isHovered = $0 }
            } else {
                menu
                    .foregroundColor(.secondary)
                    .tint(.secondary)
            }
        }
        .disabled(isDisabled)
        .accessibilityLabel(actionTitle)
        .help(selectedImage != nil ? "断开专用存储空间并暂停自动连接，在旁边菜单中选择“重新连接存储空间”可恢复。".localized
            : controller.pauses.isEmpty ? "弹出整块外置硬盘及其所有卷。".localized
                : "此磁盘的自动挂载已暂停。请重新插入设备以恢复自动挂载。".localized)
        .task { await controller.observeDisks() }
        .task(id: controller.needsRefresh || !controller.pauses.isEmpty) {
            guard controller.needsRefresh || !controller.pauses.isEmpty else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, controller.needsRefresh || !controller.pauses.isEmpty else { break }
                await controller.refresh()
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            Task { await controller.refresh() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            Task { await controller.refresh() }
        }
        .alert(actionTitle, isPresented: Binding(get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } })) {
            Button("好".localized, role: .cancel) { controller.errorMessage = nil }
        } message: { Text(controller.errorMessage ?? "") }
    }
}
