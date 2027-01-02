import SwiftUI

struct ExternalTransferRequest: Identifiable {
    let id = UUID()
    let subject: ExternalTransferSubject
}

@MainActor
final class ExternalTransferPresentation: ObservableObject {
    static let shared = ExternalTransferPresentation()
    @Published var request: ExternalTransferRequest?
    @Published var online: [RegisteredExternalDrive] = []
}

@MainActor
struct ExternalTransferAction: View {
    let subject: ExternalTransferSubject
    @ObservedObject private var presentation = ExternalTransferPresentation.shared
    @ObservedObject private var operations = AppOperationState.shared

    var body: some View {
        if presentation.online.count > 1 {
            Button("迁往另一块外置盘…".localized + " (Beta)") {
                ExternalTransferPresentation.shared.request = .init(subject: subject)
            }
            .disabled(operations.blocksInteraction)
        }
    }

}

@MainActor
struct ExternalTransferSheetHost: ViewModifier {
    let onMoved: (URL) -> Void
    @ObservedObject private var presentation = ExternalTransferPresentation.shared
    @ObservedObject private var ejection = DiskEjectionController.shared
    @State private var revision = 0

    func body(content: Content) -> some View {
        content.sheet(item: $presentation.request) { request in
            ExternalTransferSheet(subject: request.subject, onMoved: onMoved)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in revision &+= 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in revision &+= 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didRenameVolumeNotification)) { _ in revision &+= 1 }
        .onChange(of: ejection.isWorking) { _ in revision &+= 1 }
        .task(id: revision) {
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            if ejection.isWorking { presentation.online = []; return }
            let drives = await ExternalTransferDisk.connectedDrives()
            if !Task.isCancelled { presentation.online = drives }
        }
    }
}

@MainActor
private struct ExternalTransferSheet: View {
    let subject: ExternalTransferSubject
    let onMoved: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Selection?
    @State private var errorMessage: String?
    @State private var encryptedTarget: ExternalTransferDisk?

    private struct Selection {
        let asset: ExternalTransfer
        let source: ExternalTransferDisk
        let targets: [ExternalTransferDisk]
        let options: [MigrationTargetDriveOption]
        let sourceEncrypted: Bool
    }

    var body: some View {
        if let selection {
            if let encryptedTarget {
                APFSVolumePasswordSheet(isCreating: true) { credentials in
                    submit(selection, target: encryptedTarget, credentials: credentials)
                }
            } else {
                MigrationTargetDrivePickerSheet(
                    title: "迁往另一块外置盘…".localized,
                    badge: "BETA",
                    subtitle: selection.asset.local.lastPathComponent + " · " + selection.source.drive.displayName
                        + "\n" + "直接复制到新盘。校验并切换入口后，清理旧盘副本。".localized,
                    activeDriveURL: nil, requireNonEncryptedForVolume: false,
                    confirmTitle: "迁移".localized, preloadedOptions: selection.options,
                    onCancel: { dismiss() }, onConfirm: { drive in
                        guard let target = selection.targets.first(where: { $0.drive.id == drive.id }) else { return }
                        if case .volume = selection.asset,
                           selection.sourceEncrypted || selection.options.contains(where: { $0.id == drive.id && $0.isEncrypted }) {
                            encryptedTarget = target
                        } else { submit(selection, target: target, credentials: nil) }
                    })
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .center, spacing: 6) {
                        Text("迁往另一块外置盘…".localized)
                            .font(.system(size: 15.5, weight: .semibold))
                        AppInlineBadge(text: "BETA")
                    }
                    Text(subjectDisplayName + "\n" + "直接复制到新盘。校验并切换入口后，清理旧盘副本。".localized)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.orange)
                        Text(verbatim: errorMessage)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在检查已接入的外置存储…".localized)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10)
                }

                HStack {
                    Spacer()
                    if errorMessage != nil {
                        Button("关闭".localized) { dismiss() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.cancelAction)
                    } else {
                        Button("取消".localized) { dismiss() }
                            .buttonStyle(.bordered)
                            .keyboardShortcut(.cancelAction)
                        Button("迁移".localized) {}
                            .buttonStyle(.borderedProminent)
                            .disabled(true)
                    }
                }
            }
            .padding(22)
            .frame(width: 450)
            .task { await load() }
        }
    }

    private var subjectDisplayName: String {
        switch subject {
        case .application(let app): return app.displayName
        case .directory(let url): return url.lastPathComponent
        }
    }

    private func load() async {
        do {
            let asset = try await Task.detached(priority: .userInitiated) { [subject] in try subject.resolve() }.value
            let registry = ExternalDriveRegistry.shared
            let ejection = DiskEjectionController.shared
            let drives = ExternalTransferDisk.destinations(online: ExternalTransferPresentation.shared.online,
                                                          registered: registry.drives)
            guard let sourceDrive = drives.first(where: {
                AppMigrationService.volumeRoot(for: $0.url).path == AppMigrationService.volumeRoot(for: asset.external).path
            }),
                  !ejection.suppressesVolumeAccess(at: sourceDrive.url) else { throw DiskEjectionError.paused }
            let source = try await ExternalTransferDisk.inspect(sourceDrive)
            var targets: [ExternalTransferDisk] = []
            var options: [MigrationTargetDriveOption] = []
            var skippedIncompatibleFS = false
            let disk = DiskUtility()
            var sourceEncrypted = false
            if case .volume(let record) = asset {
                let info = try await disk.volumeInfo(for: record.volumeUUID)
                sourceEncrypted = info.isEncrypted || record.isEncrypted == true
            }
            for drive in drives where drive.id != sourceDrive.id && !drive.isNetworkShare {
                try Task.checkCancellation()
                guard !ejection.suppressesVolumeAccess(at: drive.url),
                      let target = try? await ExternalTransferDisk.inspect(drive, asDestination: true),
                      target.device != source.device else { continue }
                let live = await Task.detached { ExternalDriveRegistry.liveStatus(for: drive, suppressed: false) }.value
                guard live.isOnline else { continue }
                if case .link = asset {
                    let capabilities = await Task.detached {
                        StorageCapabilityProbe.probe(destination: target.drive.url)
                    }.value
                    if let capabilities, !(capabilities.supportsACL && capabilities.supportsPermissions) {
                        skippedIncompatibleFS = true
                        continue
                    }
                }
                var encrypted = false
                if case .volume = asset {
                    guard let info = try? await disk.volumeInfo(for: target.root.path) else { continue }
                    encrypted = info.isEncrypted
                }
                targets.append(target)
                options.append(.init(drive: drive, isOnline: true, formatLabel: live.formatLabel,
                    availableBytes: live.availableBytes, isEncrypted: encrypted, isCurrentActive: false))
            }
            guard !options.isEmpty else {
                errorMessage = skippedIncompatibleFS
                    ? "请连接另一块可写的外置盘。".localized + "\n"
                        + "改用另一块 APFS 格式的外部存储，或这块盘上已有的 APFS 分区".localized
                    : "请连接另一块可写的外置盘。".localized
                return
            }
            selection = Selection(asset: asset, source: source, targets: targets, options: options,
                                  sourceEncrypted: sourceEncrypted)
        } catch { errorMessage = error.localizedDescription }
    }

    private func submit(_ selection: Selection, target: ExternalTransferDisk,
                        credentials: APFSVolumeEncryption.Credentials?) {
        let asset = selection.asset
        let source = selection.source
        let title = "迁移".localized + " · " + asset.local.lastPathComponent
            + " · " + source.drive.displayName + " → " + target.drive.displayName
        dismiss()
        MigrationTaskCenter.shared.submit(title: title, category: asset.category, resources: asset.resources(for: target.drive.url),
            operation: { progress in
                progress.setDirectory(asset.local)
                let warning = try await asset.run(to: target, from: source, credentials: credentials,
                                                  progress: { progress.update($0) })
                await MainActor.run {
                    ExternalDriveRegistry.shared.register(url: target.drive.url, volumeUUID: target.drive.volumeUUID,
                                                          hasMigratedContent: true)
                    onMoved(target.drive.url)
                }
                return warning
            })
    }
}
