import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppLibraryImageController: ObservableObject {
    static let shared = AppLibraryImageController()
    @Published private(set) var isWorking = false
    @Published var errorMessage: String?
    @Published private(set) var record: AppLibraryImageService.Record?
    private var attemptedRestore = false
    private let service: AppLibraryImageService
    private let defaults: UserDefaults
    private let makeOperationLock: @Sendable () -> OperationLock
    private let synchronizeAgent: @Sendable () async -> Void

    init(
        defaults: UserDefaults = .standard,
        service: AppLibraryImageService = AppLibraryImageService(),
        makeOperationLock: @escaping @Sendable () -> OperationLock = { OperationLock() },
        synchronizeAgent: @escaping @Sendable () async -> Void = {
            await ContainerMountAgentInstaller.synchronizeSelection()
        }
    ) {
        self.defaults = defaults
        self.service = service
        self.makeOperationLock = makeOperationLock
        self.synchronizeAgent = synchronizeAgent
        reloadRecord()
    }

    func reloadRecord() {
        record = AppLibraryImageRecovery.loadRecord(defaults: defaults)
    }

    /// Clears an orphaned library-image record when its drive is removed from
    /// the multi-drive list. The existence probe runs in the bounded metadata
    /// reader so an offline SMB mount cannot block the main actor or be mistaken
    /// for a deleted image. Returns whether a stale record was removed.
    @discardableResult
    func removeStaleRecord(matching drive: RegisteredExternalDrive) async -> Bool {
        guard !isWorking else { return false }
        reloadRecord()
        guard let record,
              AppLibraryImageRecovery.recordMatchesDrive(record, drivePath: drive.path,
                                                         driveVolumeUUID: drive.volumeUUID),
              await imageAvailability(of: record) == .missing else { return false }
        let cleared: Bool = await {
            let lock = makeOperationLock()
            guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else { return false }
            defer { lock.release() }
            // Do not clear if another image operation started or the record changed
            // while the bounded probe or lock wait ran.
            guard !isWorking,
                  self.record == record,
                  AppLibraryImageRecovery.loadRecord(defaults: defaults) == record else { return false }
            AppLibraryImageRecovery.clearRecord(defaults: defaults)
            self.record = nil
            AppLogger.shared.logContext("已清理失效的应用库映像记录", details: [("path", drive.path)])
            return true
        }()
        guard cleared else { return false }
        await synchronizeAgent()
        return true
    }

    private enum ImageAvailability {
        case available
        case missing
        case unknown
    }

    private func imageAvailability(of record: AppLibraryImageService.Record) async -> ImageAvailability {
        if let address = record.networkShareURL {
            guard let remote = URL(string: address),
                  AppLibraryImageRecovery.sanitizedShareURL(remote)?.absoluteString == address,
                  let root = try? await service.files.mountedShare(for: remote),
                  let relative = record.imageRelativePath,
                  AppLibraryImageRecovery.validRelativePath(relative) else { return .unknown }
            let imagePath = root.appendingPathComponent(relative).standardizedFileURL.path
            return await probeImageExists(at: imagePath)
        }
        if record.backingVolumeUUID != nil {
            let resolved: AppLibraryImageService.Record
            do {
                resolved = try await service.files.resolved(record)
            } catch {
                // A disconnected or unresponsive backing volume is unknown, not proof
                // that the sparsebundle was deleted.
                return .unknown
            }
            return await probeImageExists(at: resolved.imagePath)
        }
        // Legacy records without backing-volume identity: a /Volumes path whose
        // volume root is not confirmed mounted is unknown. Check mount-point
        // status rather than volumeUUID so SMB / non-UUID volumes still work.
        let components = URL(fileURLWithPath: record.imagePath).pathComponents
        if components.count > 2, components[1] == "Volumes" {
            let volumeRoot = URL(fileURLWithPath: "/Volumes/" + components[2]).path
            guard let reply = try? await service.files.inspect(.isMountPoint(volumeRoot)),
                  reply.value == true else { return .unknown }
        }
        return await probeImageExists(at: record.imagePath)
    }

    private func probeImageExists(at path: String) async -> ImageAvailability {
        guard let reply = try? await service.files.inspect(.imageExists(path)),
              let exists = reply.value else { return .unknown }
        return exists ? .available : .missing
    }

    func create(directory: URL, name: String, capacityGiB: Int, onReady: @escaping (URL) -> Void) {
        guard AppInstallationLocation.confirmIfNeeded() else { return }
        perform(onReady: onReady) {
            let record = try await self.service.create(in: directory, name: name, capacityGiB: capacityGiB)
            // Save before attachment so a failed mount can be retried without
            // creating another image. Creation failures retain files in place.
            try self.save(record)
            return record
        }
    }

    func open(_ url: URL, onReady: @escaping (URL) -> Void) {
        guard AppInstallationLocation.confirmIfNeeded() else { return }
        perform(onReady: onReady) {
            self.record.flatMap { $0.imagePath == url.standardizedFileURL.path ? $0 : nil }
                ?? AppLibraryImageService.Record(imageURL: url)
        }
    }

    func remount(onReady: @escaping (URL) -> Void) {
        guard AppInstallationLocation.confirmIfNeeded() else { return }
        perform(onReady: onReady, notifiesRemount: true) { self.record }
    }

    func restoreIfSelected(onReady: @escaping (URL) -> Void) {
        guard AppInstallationLocation.isAllowed() else { return }
        reloadRecord()
        guard !attemptedRestore, AppLibraryImageRecovery.selectedRecord(defaults: defaults) != nil,
              !AppOperationState.shared.isBusy else { return }
        attemptedRestore = true
        perform(onReady: onReady, resumesImage: false, notifiesRemount: true) { AppLibraryImageRecovery.selectedRecord(defaults: self.defaults) }
    }

    private func save(_ record: AppLibraryImageService.Record) throws {
        try AppLibraryImageRecovery.save(record, defaults: defaults)
        self.record = record
    }

    private func perform(onReady: @escaping (URL) -> Void, resumesImage: Bool = true, notifiesRemount: Bool = false,
                         prepare: @escaping () async throws -> AppLibraryImageService.Record?) {
        let operations = AppOperationState.shared
        guard !isWorking, let token = operations.begin() else { return }
        isWorking = true
        errorMessage = nil
        operations.startTask(for: token) {
            defer {
                self.isWorking = false
                operations.finish(token)
            }
            let lock = OperationLock()
            guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else {
                self.errorMessage = lock.diagnosticFailure(scope: .global).localizedDescription
                return
            }
            defer { lock.release() }
            var remountSession: RemountNotificationSession?
            var notifiedImageName: String?
            do {
                try AppInstallationLocation.require()
                // The agent may have rebased or upgraded the record while we waited.
                self.reloadRecord()
                guard let record = try await prepare() else { return }
                let pauses = DiskEjectionPauseStore()
                if !resumesImage, try pauses.snapshot().blocksImage(record) { return }
                if notifiesRemount {
                    let point = URL(fileURLWithPath: record.libraryPath ?? record.mountPath)
                    let actualUUID = try? await self.service.currentMountedUUID(at: point)
                    let alreadyMounted = record.volumeUUID.map { actualUUID?.caseInsensitiveCompare($0) == .orderedSame } ?? false
                    if !alreadyMounted,
                       let resolved = try? await self.service.files.resolved(record),
                       (try? await self.service.files.inspect(.source(resolved)).value) == true {
                        let name = AppLibraryImageRecovery.displayName(for: resolved)
                        let session = RemountNotificationSession(allowsAuthorizationPrompt: true)
                        await session.beginLibraryImageIfNeeded(imageName: name)
                        remountSession = session
                        notifiedImageName = name
                    }
                }
                let mounted = try await self.service.mount(record)
                try self.save(mounted.record)
                if let remountSession, let notifiedImageName {
                    await remountSession.recordLibraryImageOutcome(
                        imageName: notifiedImageName,
                        succeeded: true,
                        flushImmediately: true
                    )
                }
                if resumesImage { try pauses.resumeImage(mounted.record) }
                // Persist selection before registering the agent; SwiftUI's
                // onChange callback may otherwise run after this operation ends.
                self.defaults.set(mounted.libraryURL.path, forKey: "ExternalDrivePath")
                onReady(mounted.libraryURL)
                self.defaults.synchronize()
                ContainerMountAgentInstaller.installIfNeeded()
            } catch let pending as ShellCommandUnconfirmedTermination {
                if let remountSession, let notifiedImageName {
                    await remountSession.recordLibraryImageOutcome(
                        imageName: notifiedImageName,
                        succeeded: false,
                        flushImmediately: true
                    )
                }
                self.errorMessage = pending.localizedDescription
                // A deadline is not proof that an image writer stopped. Keep
                // the shared operation token until its process actually exits.
                while (try? ProcessCommandRunner.isRunning(pending.process)) != false {
                    await Task.detached { try? await Task.sleep(nanoseconds: 1_000_000_000) }.value
                }
            } catch {
                if let remountSession, let notifiedImageName {
                    await remountSession.recordLibraryImageOutcome(
                        imageName: notifiedImageName,
                        succeeded: false,
                        flushImmediately: true
                    )
                }
                self.errorMessage = error.localizedDescription
                AppLogger.shared.logContext("应用库映像操作失败", details: [("error", error.localizedDescription)], level: "ERROR")
            }
        }
    }
}

enum AppLibraryImageLocationAdvisory {
    struct Probe: Sendable {
        var prefersAPFS: @Sendable (URL) -> Bool
        var isPhysicalExternalVolume: @Sendable (URL) -> Bool

        static let live = Probe(
            prefersAPFS: { DataDirMountPreference.prefersMountMigration(for: $0) },
            isPhysicalExternalVolume: { url in
                let volumeRoot = DiskUtility.mountedVolumePath(containing: url).map(URL.init(fileURLWithPath:)) ?? url
                return SignatureBackupStorage.isPhysicalExternalVolume(volumeRoot)
            }
        )
    }

    static func shouldRecommendDirectDirectory(for directory: URL?, probe: Probe = .live) -> Bool {
        guard let directory else { return false }
        return probe.prefersAPFS(directory) && probe.isPhysicalExternalVolume(directory)
    }
}

@MainActor
struct AppLibraryImageControls: View {
    let onReady: (URL) -> Void
    var onChooseLocation: (() -> Void)? = nil
    var onUseDirectory: ((URL) -> Void)? = nil
    var hasLocation = false
    @ObservedObject private var controller = AppLibraryImageController.shared
    @ObservedObject private var operations = AppOperationState.shared
    @State private var showsCreation = false

    var body: some View {
        Menu {
            if let onChooseLocation {
                Button(hasLocation ? "更换位置".localized : "选择文件夹".localized, action: onChooseLocation)
                Divider()
            }
            Section(header: Text("磁盘映像（仅 NAS / 非 APFS 外置盘需要）".localized)) {
                Button("创建 APFS 映像".localized) {
                    guard AppInstallationLocation.confirmIfNeeded() else { return }
                    showsCreation = true
                }
                Button("打开已有映像…".localized) { openImage() }
                if controller.record != nil {
                    Button("重新挂载映像".localized) { controller.remount(onReady: onReady) }
                }
            }
        } label: {
            if controller.isWorking {
                ProgressView().controlSize(.small)
                    .frame(width: 26, height: 24)
            } else if onChooseLocation != nil {
                Image(systemName: "ellipsis")
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            } else {
                Text("磁盘映像".localized)
            }
        }
        .accessibilityLabel(onChooseLocation == nil ? "磁盘映像".localized : "更换位置".localized)
        .help(onChooseLocation == nil
              ? "仅适用于 NAS（SMB）或 exFAT 等非 APFS 外置盘；APFS 移动硬盘直接选择文件夹即可。".localized
              : "更换目标存储位置，或为 NAS / 非 APFS 外置盘管理 APFS 磁盘映像。".localized)
        .menuIndicator(onChooseLocation == nil ? .visible : .hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundColor(.secondary)
        .tint(.secondary)
        .disabled(operations.isBusy)
        .sheet(isPresented: $showsCreation) {
            AppLibraryImageCreationSheet(
                onCreate: { directory, name, capacity in
                    showsCreation = false
                    controller.create(directory: directory, name: name, capacityGiB: capacity, onReady: onReady)
                },
                onUseDirectory: { directory in
                    showsCreation = false
                    (onUseDirectory ?? onReady)(directory)
                }
            )
        }
        .alert("磁盘映像".localized, isPresented: Binding(
            get: { controller.errorMessage != nil },
            set: { if !$0 { controller.errorMessage = nil } }
        )) {
            Button("好".localized, role: .cancel) { controller.errorMessage = nil }
        } message: {
            Text(controller.errorMessage ?? "")
        }
        .task {
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            controller.restoreIfSelected(onReady: onReady)
        }
    }

    private func openImage() {
        guard AppInstallationLocation.confirmIfNeeded() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "sparsebundle") ?? .diskImage]
        if panel.runModal() == .OK, let url = panel.url { controller.open(url, onReady: onReady) }
    }
}

struct AppLibraryImageCreationSheet: View {
    let onCreate: (URL, String, Int) -> Void
    let onUseDirectory: (URL) -> Void
    let advisoryProbe: AppLibraryImageLocationAdvisory.Probe
    @Environment(\.dismiss) private var dismiss
    @State private var directory: URL?
    @State private var name = "AppPorts"
    @State private var capacity = "256"
    @State private var errorMessage: String?
    @State private var recommendsDirectDirectory: Bool

    init(
        initialDirectory: URL? = nil,
        advisoryProbe: AppLibraryImageLocationAdvisory.Probe = .live,
        onCreate: @escaping (URL, String, Int) -> Void,
        onUseDirectory: @escaping (URL) -> Void
    ) {
        self.onCreate = onCreate
        self.onUseDirectory = onUseDirectory
        self.advisoryProbe = advisoryProbe
        _directory = State(initialValue: initialDirectory)
        _recommendsDirectDirectory = State(
            initialValue: AppLibraryImageLocationAdvisory.shouldRecommendDirectDirectory(
                for: initialDirectory,
                probe: advisoryProbe
            )
        )
    }

    var body: some View {
        let docsURL = DocumentationLink.url(page: "storage-guide", anchor: "app-library-image")

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "externaldrive.badge.plus")
                    .font(.title2)
                    .foregroundColor(.accentColor)
                Text("创建 APFS 映像".localized)
                    .font(AppDialogTypography.title)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 14)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                Text("为不支持 APFS 的外部存储创建一个按需扩容的虚拟 APFS 应用库映像。".localized)
                    .font(AppDialogTypography.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    bulletRow(
                        icon: "network",
                        text: "适用于 NAS（SMB 共享）或 exFAT / NTFS 等非 APFS 外置硬盘".localized
                    )
                    bulletRow(
                        icon: "internaldrive",
                        text: "如果移动硬盘本身已是 APFS 格式，直接选择文件夹即可，无需创建映像".localized
                    )
                    bulletRow(
                        icon: "chart.pie",
                        text: "映像按实际写入占用空间（受最大容量限制），同一映像请只在一台 Mac 上写入".localized
                    )
                    bulletRow(
                        icon: "checkmark.circle",
                        text: "创建后会切换为当前「目标存储」，后续迁移的应用与数据默认存入该映像".localized
                    )
                }

                Link(destination: docsURL) {
                    HStack(spacing: 4) {
                        Text("详情请参阅文档".localized)
                        Image(systemName: "arrow.up.right.square")
                    }
                    .font(AppDialogTypography.body)
                }
                .help(docsURL.absoluteString)

                Divider()
                    .padding(.vertical, 2)

                HStack(alignment: .center, spacing: 10) {
                    Text("存放位置".localized)
                        .font(AppDialogTypography.body)
                        .fixedSize()
                    Text(directory?.path ?? "未选择".localized)
                        .font(AppDialogTypography.body)
                        .foregroundColor(directory == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.035))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    Button("选择文件夹".localized) { chooseDirectory() }
                        .buttonStyle(.bordered)
                        .fixedSize()
                }

                if recommendsDirectDirectory, let directory {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("所选位置已经是 APFS 移动硬盘，直接设为目标存储即可，无需额外创建磁盘映像（可直接使用整盘空间，也无需额外挂载步骤）。".localized)
                                .font(AppDialogTypography.body)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("直接设为目标存储".localized) {
                                onUseDirectory(directory)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                }

                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Text("磁盘名称".localized)
                            .font(AppDialogTypography.body)
                            .fixedSize()
                        TextField("磁盘名称".localized, text: $name)
                    }
                    HStack(spacing: 8) {
                        Text("最大容量（GiB）".localized)
                            .font(AppDialogTypography.body)
                            .fixedSize()
                        TextField("最大容量（GiB）".localized, text: $capacity)
                            .frame(width: 90)
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .font(AppDialogTypography.body)
                }
            }
            .padding(.vertical, 16)

            Divider()

            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button("取消".localized) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("创建并使用".localized) {
                    guard let directory else { return }
                    do {
                        let size = Int(capacity) ?? 0
                        try AppLibraryImageService.validate(name: name, capacityGiB: size)
                        onCreate(directory, name, size)
                    } catch { errorMessage = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(directory == nil || name.isEmpty || capacity.isEmpty)
            }
            .padding(.top, 14)
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .appDialogTypography()
        .frame(width: 520)
    }

    private func bulletRow(icon: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .frame(width: 16)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(AppDialogTypography.body)
        .foregroundColor(.secondary)
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK {
            directory = panel.url
            recommendsDirectDirectory = AppLibraryImageLocationAdvisory.shouldRecommendDirectDirectory(
                for: panel.url,
                probe: advisoryProbe
            )
        }
    }
}
