//
//  SparseBundleRecoveryAdvisor.swift
//  AppPorts
//
//  Turns sparsebundle engine errors and health reports into localized user guidance.
//

import SwiftUI

/// `BackingVolumeError` descriptions are English developer text and never reach the interface.
enum SparseBundleRecoveryAdvisor {
    struct Advice: Equatable {
        let title: String
        let message: String
        let canRepair: Bool
        let needsPassphrase: Bool
    }

    /// nil when the error is unrelated to sparsebundle-backed volumes.
    static func advice(for error: Error) -> Advice? {
        guard let failure = error as? BackingVolumeError else { return nil }
        switch failure {
        case .passphraseRequired:
            return Advice(
                title: "需要加密密码".localized,
                message: "这个数据镜像受密码保护。密码通常保存在本机钥匙串；换过 Mac 或删除了钥匙串条目后，需要重新输入原来的密码。".localized,
                canRepair: false, needsPassphrase: true
            )
        case .foreignMountDetected:
            return Advice(
                title: "数据镜像已在别处使用".localized,
                message: "这个数据镜像已经挂载在另一台 Mac 或另一个位置。请先在那边卸载，再回到这里重试。没有做任何改动。".localized,
                canRepair: false, needsPassphrase: false
            )
        case .dirtyImageBlocked:
            return Advice(
                title: "数据镜像需要检查".localized,
                message: "完整性检查没有通过。为避免损坏数据，AppPorts 没有挂载它。请先备份外部存储上的镜像文件，再尝试修复。".localized,
                canRepair: true, needsPassphrase: false
            )
        case .imageUnderMaintenance:
            return Advice(
                title: "数据镜像正在维护".localized,
                message: "上一次镜像操作还没有结束，修复或整理期间不会挂载。请稍后重试；如果长时间没有变化，请重新打开 AppPorts。".localized,
                canRepair: false, needsPassphrase: false
            )
        case .imageStillAttached:
            return Advice(
                title: "数据镜像仍在使用中".localized,
                message: "镜像还挂载着，暂时不能执行这个操作。请先卸载对应的数据目录，或稍后重试。".localized,
                canRepair: false, needsPassphrase: false
            )
        case .bandSizeMismatch:
            return Advice(
                title: "数据镜像参数不一致".localized,
                message: "镜像的条带大小与当前设置不一致，无法安全挂载。请不要手动修改镜像文件，并保留外部存储上的原文件。".localized,
                canRepair: false, needsPassphrase: false
            )
        case .imageNotFound, .missingImagePath:
            return Advice(
                title: "找不到数据镜像".localized,
                message: "读不到外部存储上的数据镜像。请确认外部存储已连接，镜像文件没有被移动或改名，然后重试。".localized,
                canRepair: false, needsPassphrase: false
            )
        case .redLineViolation:
            return Advice(
                title: "位置不符合安全要求".localized,
                message: "为保护系统和应用数据，这个目录或镜像的位置不能用于挂载迁移。没有做任何改动。".localized,
                canRepair: false, needsPassphrase: false
            )
        case .unsupportedStrategy, .commandFailed:
            return Advice(
                title: "数据镜像操作未完成".localized,
                message: "外部存储上的镜像操作没有成功。请确认外部存储已连接并且可以写入，然后重试。".localized,
                canRepair: false, needsPassphrase: false
            )
        }
    }

    static func advice(for report: BackingHealthReport) -> Advice {
        switch report.status {
        case .clean:
            return Advice(title: "数据镜像状态正常".localized,
                          message: "完整性检查通过，可以正常使用。".localized,
                          canRepair: false, needsPassphrase: false)
        case .dirty:
            return Advice(title: "数据镜像需要检查".localized,
                          message: "镜像上次没有正常卸载。AppPorts 会在挂载前再次检查；检查不通过时不会挂载。".localized,
                          canRepair: true, needsPassphrase: false)
        case .corrupt:
            return Advice(title: "数据镜像已损坏".localized,
                          message: "检查发现文件系统错误。修复可能无法找回全部文件，请先备份外部存储上的镜像文件，再尝试修复。".localized,
                          canRepair: true, needsPassphrase: false)
        case .unreadable:
            return Advice(title: "无法读取数据镜像".localized,
                          message: "读不到镜像里的文件系统。请确认外部存储已连接，并且镜像文件没有被移动或改名。".localized,
                          canRepair: false, needsPassphrase: false)
        }
    }

    /// Localized text for any operation error, preferring sparsebundle guidance.
    static func message(for error: Error) -> String {
        advice(for: error)?.message ?? error.localizedDescription
    }

    /// - Parameters:
    ///   - repair: runs only from this foreground, user-confirmed action.
    ///   - supplyPassphrase: asks the user for the password, then retries.
    static func request(
        for error: Error,
        retry: @escaping () -> Void,
        repair: (() -> Void)? = nil,
        supplyPassphrase: (() -> Void)? = nil
    ) -> WarningSheetRequest? {
        guard let advice = advice(for: error) else { return nil }
        var actions: [WarningAction] = []
        if advice.needsPassphrase, let supplyPassphrase {
            actions.append(WarningAction("输入密码".localized, style: .preferred, handler: supplyPassphrase))
        }
        if advice.canRepair, let repair {
            actions.append(WarningAction("检查并修复数据镜像…".localized, style: .preferred, handler: repair))
        }
        actions.append(WarningAction("重试".localized, style: actions.isEmpty ? .preferred : .normal, handler: retry))
        return WarningSheetRequest(
            title: advice.title,
            icon: "externaldrive.badge.exclamationmark",
            tint: advice.canRepair ? .orange : .blue,
            intro: advice.message,
            cancelTitle: "稍后".localized,
            actions: actions
        )
    }

    /// Attaches the image, repairs its filesystem, and detaches it again. The
    /// image is marked under maintenance first so background remounts stay away.
    /// Only a foreground, user-confirmed action may call this.
    static func repair(
        record: ContainerMountRecord,
        engine: any BackingVolumeEngine,
        store: ContainerMountStore,
        passphraseProvider: (any SparseBundlePassphraseProviding)?
    ) async throws -> BackingHealthReport {
        guard record.effectiveBackingEngine == .sparseBundle else {
            throw BackingVolumeError.unsupportedStrategy(record.provisionedBackingVolume.strategy)
        }
        let volume = record.provisionedBackingVolume
        guard record.imageHealth != .maintenance else {
            throw BackingVolumeError.imageUnderMaintenance(record.imagePath ?? record.mountPointPath)
        }
        try store.updateImageHealth(.maintenance, forVolumeUUID: record.volumeUUID)
        do {
            var passphrase: String?
            if volume.isEncrypted, let passphraseProvider {
                passphrase = try passphraseProvider.passphrase(forVolumeUUID: record.volumeUUID, interactive: true)
            }
            let attached: AttachedBackingVolume
            do {
                attached = try await engine.attach(volume, passphrase: passphrase)
            } catch BackingVolumeError.passphraseRequired {
                if volume.isEncrypted, passphrase != nil {
                    passphraseProvider?.removePassphrase(forVolumeUUID: record.volumeUUID)
                }
                throw BackingVolumeError.passphraseRequired(volumeUUID: record.volumeUUID)
            }
            let report = try await engine.repair(volume, device: attached.volumeDevice)
            if attached.wasAlreadyAttached == false {
                try await engine.detach(volume, force: false)
            }
            try store.updateImageHealth(report.status == .clean ? .clean : .dirty, forVolumeUUID: record.volumeUUID)
            return report
        } catch {
            try? store.updateImageHealth(.dirty, forVolumeUUID: record.volumeUUID)
            throw error
        }
    }
}

extension SparseBundleRecoveryAdvisor {
    /// Presents the password sheet asynchronously so the modal loop never
    /// starts inside a SwiftUI button callback.
    @MainActor
    static func presentPassphraseSheet(
        purpose: SparseBundlePassphraseSheet.Purpose,
        completion: @escaping @MainActor (SparseBundlePassphraseSheet.Result) -> Void
    ) {
        let title = purpose == .migrate
            ? "为此应用数据启用 AES-256 独立加密".localized
            : "输入加密密码".localized
        AppModalPanel.present(title: title, width: 520, minHeight: 240) { stopModal in
            SparseBundlePassphraseSheet(
                purpose: purpose,
                onConfirm: { result in
                    stopModal(.OK)
                    DispatchQueue.main.async { completion(result) }
                },
                onCancel: { stopModal(.cancel) }
            )
        }
    }
}

/// Password sheet for encrypted standalone sparsebundle images. The passphrase
/// goes straight to the engine over stdin or to the keychain, never to a log.
struct SparseBundlePassphraseSheet: View {
    enum Purpose {
        /// Offers the optional per-app encryption switch for a new migration.
        case migrate
        /// Asks for the password of an existing encrypted image.
        case unlock
    }

    enum Result: Equatable {
        /// The user turned the optional switch off.
        case notEncrypted
        /// A fresh random passphrase is generated and stored in the keychain.
        case generated
        case passphrase(String)
    }

    let purpose: Purpose
    let onConfirm: (Result) -> Void
    let onCancel: () -> Void

    @State private var encryptionEnabled = true
    @State private var passphrase = ""
    @State private var validationMessage: String?
    @ObservedObject private var languageManager = LanguageManager.shared

    private var offersSwitch: Bool {
        if case .migrate = purpose { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(offersSwitch ? "为此应用数据启用 AES-256 独立加密".localized : "输入加密密码".localized)
                .font(.title3.weight(.semibold))
            Text(offersSwitch
                 ? "数据将保存在外部存储上的独立加密镜像里，没有密码无法读取。不需要时可以关闭。".localized
                 : "这个数据镜像受密码保护。输入密码后继续，密码会保存到本机钥匙串。".localized)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if offersSwitch {
                Toggle("为此应用数据启用 AES-256 独立加密".localized, isOn: $encryptionEnabled)
                    .accessibilityIdentifier("sparseBundleEncryptionSwitch")
            }

            if encryptionEnabled {
                SecureField(offersSwitch ? "密码（留空则自动生成）".localized : "密码".localized, text: $passphrase)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!encryptionEnabled)
                if offersSwitch {
                    Text("密码保存在本机钥匙串，可在「钥匙串访问」中查看。换 Mac 或删除钥匙串条目后，需要重新输入这个密码。".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let validationMessage {
                    Text(validationMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("不加密时，外部存储丢失后别人可以读取迁移过去的数据。".localized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("取消".localized, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("继续".localized, action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func confirm() {
        if !encryptionEnabled {
            onConfirm(.notEncrypted)
            return
        }
        if passphrase.isEmpty {
            if offersSwitch {
                onConfirm(.generated)
            } else {
                validationMessage = APFSVolumeEncryption.Failure.invalidPassphrase.localizedDescription
            }
            return
        }
        do {
            try APFSVolumeEncryption.validate(passphrase)
            onConfirm(.passphrase(passphrase))
        } catch {
            validationMessage = error.localizedDescription
        }
    }
}
