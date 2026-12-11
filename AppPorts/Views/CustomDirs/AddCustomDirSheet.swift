import SwiftUI
import AppKit

final class CustomDirLocalOpenPanelDelegate: NSObject, NSOpenSavePanelDelegate {
    private let guardrail: CustomDirLocalOpenPanelGuard

    init(guardrail: CustomDirLocalOpenPanelGuard) {
        self.guardrail = guardrail
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        guardrail.shouldEnable(url)
    }

    func panel(_ sender: Any, validate url: URL) throws {
        if let error = guardrail.validationError(for: url) {
            throw error
        }
    }
}

@MainActor
struct AddCustomDirSheet: View {
    let existingConfigs: [CustomDirConfig]
    let onMigrate: (CustomDirConfig, DirectoryCarrier) -> String?

    @ObservedObject private var operationState = AppOperationState.shared
    @Environment(\.dismiss) private var dismiss
    @State private var localURL: URL?
    @State private var externalBaseURL: URL?
    @State private var errorMessage: String?
    @State private var carrier: DirectoryCarrier = .volume
    @State private var volumeCandidates: [ExternalVolumeCatalog.Candidate] = []
    @State private var selectedVolumeUUID: String?
    @State private var hoveredDeviceID: String?

    private var finalDestinationURL: URL? {
        guard let localURL, let externalBaseURL else { return nil }
        return externalBaseURL.appendingPathComponent(localURL.lastPathComponent).standardizedFileURL
    }

    private var volumeTarget: ExternalVolumeCatalog.Candidate? {
        let usable = volumeCandidates.filter { !$0.isEncrypted }
        if let selectedVolumeUUID,
           let picked = usable.first(where: { $0.deviceIdentifier == selectedVolumeUUID }) {
            return picked
        }
        guard let path = UserDefaults.standard.string(forKey: LaunchReadinessChecker.externalDrivePathKey),
              !path.isEmpty else { return usable.first }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return usable.first {
            $0.url.standardizedFileURL.path == standardized
                || standardized.hasPrefix($0.url.standardizedFileURL.path + "/")
        } ?? usable.first
    }

    private var canSubmit: Bool {
        switch carrier {
        case .link: return externalBaseURL != nil
        case .volume: return volumeTarget != nil
        }
    }

    private var ownershipNotice: String? {
        guard let finalDestinationURL,
              let limitation = OwnershipStorageAdvisory().limitation(for: finalDestinationURL) else { return nil }
        let driveName = MountMigrationGuidance.driveName(for: finalDestinationURL.path)
        return limitation.advisoryMessage(driveName: driveName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.plus")
                    .font(AppIconMetrics.sheetHeader)
                    .foregroundColor(.accentColor)
                Text("添加目录迁移".localized)
                    .font(AppDialogTypography.title)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 14)

            Divider()

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("迁移方式".localized)
                        .font(AppTypography.secondaryMedium)
                        .foregroundColor(.secondary)
                    Picker("", selection: $carrier) {
                        Text("标准无缝模式".localized).tag(DirectoryCarrier.volume)
                        Text("快捷方式模式".localized).tag(DirectoryCarrier.link)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(carrier == .volume
                         ? "直接用外置盘空间接管原文件夹，微信、App Store 等所有软件都无感可用（需苹果 APFS 格式外置盘）".localized
                         : "把文件夹搬到外置盘并在原处留一个快捷指向，轻量、不挑硬盘格式，但部分受保护软件不支持（符号链接）".localized)
                        .font(AppTypography.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                directoryPickerRow(
                    title: "本地目录 - 只支持迁移用户目录下的文件夹".localized,
                    value: localURL?.path ?? "未选择".localized,
                    buttonTitle: "选择本地目录".localized,
                    action: chooseLocalDirectory
                )

                if carrier == .link {
                    directoryPickerRow(
                        title: "外部目标文件夹".localized,
                        value: externalBaseURL?.path ?? "未选择".localized,
                        buttonTitle: "选择外部目标文件夹".localized,
                        action: chooseExternalBaseDirectory
                    )

                    if let finalDestinationURL {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("最终位置".localized)
                                .font(AppTypography.captionMedium)
                                .foregroundColor(.secondary)
                            Text(finalDestinationURL.path)
                                .font(AppTypography.monoPath)
                                .foregroundColor(.primary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .help(finalDestinationURL.path)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppPalette.subtleFill)
                        .clipShape(RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                                .strokeBorder(AppPalette.hairline, lineWidth: 1)
                        )
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("外置磁盘".localized)
                            .font(AppTypography.secondaryMedium)
                            .foregroundColor(.secondary)
                        if volumeCandidates.isEmpty {
                            Text("尚未选择目标存储，请先在侧栏的目标存储里选一块外置盘。".localized)
                                .font(AppTypography.secondary)
                                .foregroundColor(AppPalette.warning)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(volumeCandidates) { candidate in
                                    volumeCandidateRow(candidate)
                                }
                            }
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(AppTypography.secondary)
                        .foregroundColor(AppPalette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let ownershipNotice {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(AppTypography.secondary)
                            .foregroundColor(AppPalette.warning)
                        Text(ownershipNotice)
                            .font(AppTypography.secondary)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppPalette.warning.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                            .strokeBorder(AppPalette.warning.opacity(0.22), lineWidth: 1)
                    )
                }
            }
            .padding(.vertical, 16)

            Divider()

            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button("取消".localized) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("迁移".localized) { add() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(operationState.blocksInteraction || localURL == nil || !canSubmit)
            }
            .padding(.top, 14)
        }
        .padding(AppMetrics.sheetPadding)
        .appDialogTypography()
        .frame(width: 540)
        .task { await reloadVolumeCandidates() }
        .onChange(of: carrier) { newValue in
            guard newValue == .volume else { return }
            Task { await reloadVolumeCandidates() }
        }
    }

    @ViewBuilder
    private func volumeCandidateRow(_ candidate: ExternalVolumeCatalog.Candidate) -> some View {
        let selected = volumeTarget?.deviceIdentifier == candidate.deviceIdentifier
        let selectable = volumeCandidates.count > 1 && !candidate.isEncrypted
        let hovered = selectable && hoveredDeviceID == candidate.deviceIdentifier
        Button {
            guard selectable else { return }
            selectedVolumeUUID = candidate.deviceIdentifier
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(AppIconMetrics.row)
                    .foregroundColor(selected ? .accentColor : .secondary.opacity(0.45))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: Self.label(for: candidate))
                        .font(selected ? AppTypography.rowTitle : AppTypography.body)
                        .foregroundColor(.primary)
                    Text(verbatim: Self.detail(for: candidate))
                        .font(AppTypography.caption)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.11)
                          : (hovered ? Color.primary.opacity(0.05) : AppPalette.subtleFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                    .strokeBorder(
                        selected ? Color.accentColor.opacity(0.45)
                        : (hovered ? Color.primary.opacity(0.16) : AppPalette.hairline),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!selectable)
        .onHover { inside in
            guard selectable else { return }
            hoveredDeviceID = inside ? candidate.deviceIdentifier : nil
        }
        .help(selectable ? "点击切换到这块磁盘".localized : Self.detail(for: candidate))
    }

    private static func label(for candidate: ExternalVolumeCatalog.Candidate) -> String {
        candidate.name + "  " + capacityText(candidate.totalBytes)
    }

    private static func detail(for candidate: ExternalVolumeCatalog.Candidate) -> String {
        guard !candidate.isEncrypted else { return "加密磁盘暂不支持创建卷".localized }
        return String(format: "新建卷可用 %@".localized, capacityText(candidate.availableBytes))
    }

    private static func capacityText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func reloadVolumeCandidates() async {
        volumeCandidates = await ExternalVolumeCatalog.available()
    }

    private func directoryPickerRow(
        title: String,
        value: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        let placeholder = "未选择".localized
        return VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(AppTypography.secondaryMedium)
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                Text(value)
                    .font(AppTypography.body)
                    .foregroundColor(value == placeholder ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppPalette.subtleFill)
                    .clipShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                            .strokeBorder(AppPalette.controlBorder, lineWidth: 1)
                    )
                    .help(value)

                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
                    .fixedSize()
            }
        }
    }

    private func chooseLocalDirectory() {
        let panelGuard = CustomDirLocalOpenPanelGuard(existingConfigs: existingConfigs)
        if let url = chooseDirectory(
            message: "选择要迁移的本地文件夹".localized,
            startingAt: FileManager.default.homeDirectoryForCurrentUser,
            localPanelGuard: panelGuard
        ) {
            do {
                try CustomDirValidator.validateLocalDirectory(url, existingConfigs: existingConfigs)
            } catch {
                localURL = nil
                errorMessage = error.localizedDescription
                return
            }
            localURL = url
            errorMessage = nil
        }
    }

    private func chooseExternalBaseDirectory() {
        if let url = chooseDirectory(message: "选择外部目标父文件夹".localized) {
            do {
                try CustomDirValidator.validateExternalBaseDirectory(url)
                if let localURL {
                    try CustomDirValidator.validate(
                        localURL: localURL,
                        externalBaseURL: url,
                        existingConfigs: existingConfigs
                    )
                }
            } catch {
                externalBaseURL = nil
                errorMessage = error.localizedDescription
                return
            }
            externalBaseURL = url
            errorMessage = nil
        }
    }

    private func chooseDirectory(
        message: String,
        startingAt directoryURL: URL? = nil,
        localPanelGuard: CustomDirLocalOpenPanelGuard? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.prompt = "选择文件夹".localized
        panel.message = message
        panel.directoryURL = directoryURL
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false

        let panelDelegate = localPanelGuard.map(CustomDirLocalOpenPanelDelegate.init)
        panel.delegate = panelDelegate
        let response = withExtendedLifetime(panelDelegate) {
            panel.runModal()
        }
        return response == .OK ? panel.url : nil
    }

    private func add() {
        guard !operationState.blocksInteraction else {
            errorMessage = "其他操作正在进行，请稍后重试。".localized
            return
        }
        guard let localURL else {
            errorMessage = "请选择本地目录".localized
            return
        }

        let baseURL: URL
        switch carrier {
        case .volume:
            guard let target = volumeTarget else {
                errorMessage = "尚未选择目标存储，请先在侧栏的目标存储里选一块外置盘。".localized
                return
            }
            baseURL = target.url.standardizedFileURL
        case .link:
            guard let externalBaseURL else {
                errorMessage = "请选择本地目录和外部目标文件夹".localized
                return
            }
            baseURL = externalBaseURL
        }

        do {
            try CustomDirValidator.validate(
                localURL: localURL,
                externalBaseURL: baseURL,
                existingConfigs: existingConfigs
            )
            let config = CustomDirConfig(localPath: localURL.path, externalBasePath: baseURL.path, carrier: carrier)
            if let callbackError = onMigrate(config, carrier) {
                errorMessage = callbackError
                return
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
