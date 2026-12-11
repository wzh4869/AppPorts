import AppKit
import SwiftUI

extension AppStoreSettingsView {
    @ViewBuilder
    var migrationSection: some View {
        if AppMigrationService.isMASExternalInstallSupported {
            AppStoreExternalInstallSection(settings: appStoreInstall)
        } else {
            AppSettingsGroup(title: "Migration behavior".localized) {
                AppSettingsToggle(
                    title: "允许迁移 Mac App Store 应用".localized,
                    detail: "启用后可以迁移来自 Mac App Store 的原生 Mac 应用".localized,
                    isOn: $allowAppStoreMigration
                )
                if allowAppStoreMigration {
                    Divider()
                    WarningBanner(
                        icon: "exclamationmark.triangle.fill",
                        color: AppPalette.warning,
                        text: "迁移后的 App Store 应用将无法自动更新，需要手动还原后才能更新".localized
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                    .padding(.vertical, 10)
                }
                Divider()
                AppSettingsToggle(
                    title: "允许迁移 iOS 应用".localized,
                    detail: "启用后可以迁移在 Mac 上运行的 iPhone 与 iPad 应用".localized,
                    isOn: $allowIOSAppMigration
                )
            }
        }
    }

    var classicModeSection: some View {
        AppSettingsGroup(title: "经典数据迁移模式（不推荐）".localized) {
            HStack(alignment: .center, spacing: AppSettingsStyle.gap) {
                VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
                    Text("开启经典模式".localized)
                        .font(AppSettingsStyle.rowFont)
                    Text((!MigrationPreferences.isMacOS27OrLater
                        ? "容器数据改回符号链接迁移，并允许对沙盒应用重签名。只适合暂不升级 macOS 27 且外置盘不是 APFS 的用户。"
                        : "在 macOS 27 上，被重签名的沙盒应用可能无法打开。仍可开启，但推荐挂载迁移。").localized)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Link("查看完整说明".localized,
                         destination: DocumentationLink.url(page: "settings", anchor: "classic-data-migration-mode"))
                        .font(AppSettingsStyle.secondaryFont)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle("开启经典模式".localized, isOn: Binding(
                    get: { classicDataMigrationEnabled && MigrationPreferences.isClassicModeSupported },
                    set: { enabled in
                        if enabled { classicModeAcknowledged = false; showClassicModeAcknowledgement = true }
                        else { classicDataMigrationEnabled = false; AppLogger.shared.log("经典数据迁移模式已关闭") }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .fixedSize()
                .disabled(!MigrationPreferences.isClassicModeSupported)
            }
            .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
            .padding(.vertical, AppSettingsStyle.rowVerticalPadding)
            .frame(minHeight: AppSettingsStyle.minimumRowHeight)

            if classicDataMigrationEnabled && MigrationPreferences.isClassicModeSupported {
                Divider()
                WarningBanner(
                    icon: "exclamationmark.triangle.fill",
                    color: AppPalette.danger,
                    text: "经典模式下迁移过容器数据并重签名的应用，升级 macOS 27 前应先还原容器数据，再恢复原始签名或重装。请先处理应用列表中带「签名需修复」标记的应用。".localized
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
        }
    }

    var logsSection: some View {
        AppSettingsGroup(title: "日志设置".localized) {
            AppSettingsToggle(
                title: "启用日志记录".localized,
                detail: "管理应用运行日志和诊断信息".localized,
                isOn: Binding(
                    get: { isLoggingEnabled },
                    set: {
                        AppLogger.shared.isLoggingEnabled = $0
                        refreshLogSettingsState()
                    }
                )
            )
            if isLoggingEnabled {
                Divider()
                AppSettingsRow(
                    title: "最大日志大小".localized,
                    detail: String(format: "当前大小: %@".localized, logSizeText)
                ) {
                    Picker("最大日志大小".localized, selection: Binding(
                        get: { maxLogSize },
                        set: { AppLogger.shared.maxLogSize = Int64($0) }
                    )) {
                        ForEach(AppLogger.selectableLogSizeMBOptions, id: \.self) { size in
                            Text(verbatim: "\(size) MB").tag(size * 1024 * 1024)
                        }
                        Divider()
                        Text("不限".localized).tag(Int(AppLogger.unlimitedMaxLogSizeBytes))
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                Divider()
                AppSettingsRow(
                    title: "日志位置".localized,
                    detail: abbreviatedLogDirectoryPath
                ) {
                    HStack(spacing: 6) {
                        if isUsingCustomLogPath {
                            Button("恢复默认".localized) {
                                AppLogger.shared.resetLogPathToDefault()
                                refreshLogSettingsState()
                            }
                        }
                        Button("更换位置".localized, action: chooseLogLocation)
                    }
                }
                .help(logDirectoryPath)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    logActionButtons
                    Text("对外反馈问题请使用「导出诊断包」（默认自动脱敏），避免直接发送本地原始日志。".localized)
                        .font(AppSettingsStyle.secondaryFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
            if !autoResignPolicyError.isEmpty {
                Divider()
                HStack(alignment: .center, spacing: AppSettingsStyle.gap) {
                    VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
                        Text("旧的登录重签任务尚未完全关闭，请重试。".localized).foregroundStyle(AppPalette.warning)
                        Text(verbatim: autoResignPolicyError).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试".localized, action: retryAutoResignCleanup)
                        .disabled(operationState.isBusy || isRetryingAutoResignCleanup)
                        .fixedSize()
                }
                .font(AppSettingsStyle.secondaryFont)
                .padding(.horizontal, AppSettingsStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
        }
    }

    private var abbreviatedLogDirectoryPath: String {
        (logDirectoryPath as NSString).abbreviatingWithTildeInPath
    }

    @ViewBuilder
    private var logActionButtons: some View {
        let singleRow = HStack(spacing: 8) {
            Button("在 Finder 中查看".localized) { AppLogger.shared.openLogInFinder() }
                .fixedSize(horizontal: true, vertical: false)
            Button("导出诊断包".localized) { AppLogger.shared.exportDiagnosticPackageInteractively() }
                .fixedSize(horizontal: true, vertical: false)
            Button("查看日志真实路径…".localized) {
                DiagnosticTokenLookupDialog.present(mapStore: AppLogger.shared.diagnosticRedactionMapStore)
            }
            .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Button("清空日志".localized, role: .destructive) {
                AppLogger.shared.confirmAndClearLog {
                    refreshLogSettingsState()
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        if #available(macOS 13.0, *) {
            ViewThatFits(in: .horizontal) {
                singleRow
                VStack(alignment: .leading, spacing: AppSettingsStyle.rowGap) {
                    HStack(spacing: 8) {
                        Button("在 Finder 中查看".localized) { AppLogger.shared.openLogInFinder() }
                        Button("导出诊断包".localized) { AppLogger.shared.exportDiagnosticPackageInteractively() }
                        Button("查看日志真实路径…".localized) {
                            DiagnosticTokenLookupDialog.present(mapStore: AppLogger.shared.diagnosticRedactionMapStore)
                        }
                    }
                    Button("清空日志".localized, role: .destructive) {
                        AppLogger.shared.confirmAndClearLog {
                            refreshLogSettingsState()
                        }
                    }
                }
            }
        } else {
            singleRow
        }
    }

    @MainActor
    func refreshLogSettingsState() {
        logDirectoryPath = AppLogger.shared.logFileURL.deletingLastPathComponent().path
        isUsingCustomLogPath = AppLogger.shared.isUsingCustomLogPath
        logSizeRefreshTask?.cancel()
        logSizeRefreshTask = Task.detached(priority: .utility) {
            let size = AppLogger.shared.getLogSizeString()
            guard !Task.isCancelled else { return }
            await MainActor.run {
                logSizeText = size
            }
        }
    }

    @MainActor
    private func chooseLogLocation() {
        let panel = NSOpenPanel()
        panel.prompt = "选择日志保存位置".localized
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = AppLogger.shared.logFileURL.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let logFile = url.appendingPathComponent("AppPorts_Log.txt")
        AppLogger.shared.setLogPath(logFile)
        refreshLogSettingsState()
    }

    @MainActor
    private func retryAutoResignCleanup() {
        isRetryingAutoResignCleanup = true
        Task {
            defer { isRetryingAutoResignCleanup = false }
            do {
                try await AutoResignInstaller.refreshInstalledScriptIfNeeded()
            } catch {
                AppLogger.shared.logError("重试关闭开机重签任务失败", error: error)
            }
        }
    }

    var classicModeAcknowledgementSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(AppIconMetrics.sheetHeader)
                    .foregroundColor(AppPalette.danger)
                Text("开启经典数据迁移模式前请确认".localized)
                    .font(AppDialogTypography.title)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 14)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                Text("经典模式会恢复 AppPorts 1.8.1 及以前的做法，包括它已知的风险：".localized)
                    .font(AppDialogTypography.body)

                VStack(alignment: .leading, spacing: 8) {
                    classicBulletRow(icon: "link", text: "容器目录（微信聊天记录等）用符号链接迁移；沙盒应用必须重签名才能读到数据。".localized)
                    classicBulletRow(icon: "seal", text: "重签名会移除应用的沙盒、应用组和钥匙串授权。新版会先完整备份原应用，以便恢复；旧版仅记录签名身份的备份无法直接恢复。".localized)
                    classicBulletRow(icon: "xmark.octagon", text: "升级到 macOS 27 后，被重签名的沙盒应用可能双击秒退，需要先还原容器数据，再恢复原始签名或重装。".localized)
                    classicBulletRow(icon: "checkmark.shield", text: "推荐做法是把外置盘格式化成 APFS 并使用挂载迁移，签名不需要任何改动。".localized)
                }

                Link(destination: DocumentationLink.url(page: "settings", anchor: "classic-data-migration-mode")) {
                    HStack(spacing: 4) {
                        Text("查看完整说明".localized)
                        Image(systemName: "arrow.up.right.square")
                    }
                    .font(AppDialogTypography.body)
                }
            }
            .padding(.vertical, 16)

            Toggle("我已了解以上风险".localized, isOn: $classicModeAcknowledged)
                .toggleStyle(.checkbox)
                .padding(.bottom, 12)

            Divider()

            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button("取消".localized) {
                    showClassicModeAcknowledgement = false
                }
                .keyboardShortcut(.cancelAction)
                Button("开启经典模式".localized) {
                    classicDataMigrationEnabled = true
                    showClassicModeAcknowledgement = false
                    AppLogger.shared.log("经典数据迁移模式已开启（用户已确认风险）", level: "WARN")
                }
                .buttonStyle(.borderedProminent)
                .tint(AppPalette.danger)
                .disabled(!classicModeAcknowledged)
            }
            .padding(.top, 14)
        }
        .padding(AppMetrics.dialogPadding)
        .appDialogTypography()
        .frame(width: 520)
    }

    private func classicBulletRow(icon: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .frame(width: 16)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(AppDialogTypography.body)
        .foregroundColor(.secondary)
    }
}

// MARK: - 警告横幅组件

struct WarningBanner: View {
    let icon: String
    let color: Color
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: AppIconMetrics.inlineControl))
                .foregroundColor(color)
            Text(text)
                .font(AppTypography.meta)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(color.opacity(0.20), lineWidth: 1)
        )
    }
}
