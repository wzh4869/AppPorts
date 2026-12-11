import SwiftUI

struct WeChatAccountMigrationSheet: View {
    let item: DataDirItem
    let containerIdentifier: String
    let onConfirm: (WeChatAccountMigrationService.Mode, WeChatAccountMigrationService.Sizing?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode: WeChatAccountMigrationService.Mode = .split
    @State private var sizing: WeChatAccountMigrationService.Sizing?
    @State private var errorMessage: String?

    private func sizeRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit()
        }
    }

    private var canStartSelectedMode: Bool {
        guard let sizing else { return false }
        switch mode {
        case .whole: return sizing.total.isComplete
        case .split: return sizing.isComplete
        case .filesAndVideos: return sizing.isFilesAndVideosComplete
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "message")
                    .font(AppIconMetrics.sheetHeader)
                    .foregroundColor(.accentColor)
                Text("选择微信数据迁移范围".localized)
                    .font(AppDialogTypography.title)
                Spacer()
                Text(item.path.lastPathComponent)
                    .font(AppTypography.secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.bottom, 14)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                Picker("迁移方式".localized, selection: $mode) {
                    Text("迁移全部账号数据".localized).tag(WeChatAccountMigrationService.Mode.whole)
                    Text("仅迁移聊天图片、视频与文件（推荐）".localized).tag(WeChatAccountMigrationService.Mode.split)
                    Text("仅迁移收发文件与视频".localized).tag(WeChatAccountMigrationService.Mode.filesAndVideos)
                }
                .pickerStyle(.radioGroup)

                Group {
                    if let sizing {
                        switch mode {
                        case .whole:
                            sizeRow("迁移整个账号目录".localized, value: sizing.total.formattedSize)
                            Text("外置盘未连接时，微信可能无法启动。".localized)
                                .font(AppDialogTypography.body).foregroundStyle(.secondary)
                            if !sizing.total.isComplete {
                                Text("目录大小未能完整读取，请检查访问权限后重试。".localized)
                                    .foregroundStyle(AppPalette.warning)
                            }
                        case .split:
                            sizeRow("聊天图片、视频与文件（msg + business）".localized, value: sizing.media.formattedSize)
                            sizeRow("本地保留数据库等数据".localized,
                                    value: LocalizedByteCountFormatter.string(fromByteCount: sizing.retainedBytes))
                            Text("仅迁移媒体文件，数据库和配置留在本地。外置盘未连接时的文字消息可用性取决于微信版本。".localized)
                                .font(AppDialogTypography.body).foregroundStyle(.secondary)
                            if !sizing.isComplete {
                                Text("目录大小未能完整读取，请检查访问权限后重试。".localized)
                                    .foregroundStyle(AppPalette.warning)
                            }
                        case .filesAndVideos:
                            if sizing.filesAndVideosCount == 0 {
                                Text("未在账号下找到可迁移的 msg/file 或 msg/video 目录。".localized)
                                    .foregroundStyle(AppPalette.warning)
                            } else {
                                sizeRow("收发文件与视频（msg/file + msg/video）".localized, value: sizing.filesAndVideos.formattedSize)
                                Text("聊天附件和数据库留在本地。与聊天附件共享的文件会在外盘另存一份，仍占用原来的内盘空间。".localized)
                                    .font(AppDialogTypography.body).foregroundStyle(.secondary)
                                if !sizing.filesAndVideos.isComplete {
                                    Text("目录大小未能完整读取，请检查访问权限后重试。".localized)
                                        .foregroundStyle(AppPalette.warning)
                                }
                            }
                        }
                    } else if let errorMessage {
                        Text(errorMessage).foregroundStyle(AppPalette.warning)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在计算目录大小…".localized)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppPalette.subtleFill)
                .clipShape(RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                        .strokeBorder(AppPalette.hairline, lineWidth: 1)
                )

                Text("切换迁移方式前，需要先完整还原。其他微信数据不受此操作影响。".localized)
                    .font(AppTypography.secondary)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 16)

            Divider()

            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button("取消".localized) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("开始迁移".localized) { onConfirm(mode, sizing) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStartSelectedMode)
            }
            .padding(.top, 14)
        }
        .padding(AppMetrics.sheetPadding)
        .appDialogTypography()
        .frame(width: 520)
        .task {
            let account = item.path
            let identifier = containerIdentifier
            let worker = Task.detached(priority: .userInitiated) {
                try WeChatAccountMigrationService(containerIdentifier: identifier).measure(account)
            }
            await withTaskCancellationHandler {
                do {
                    let result = try await worker.value
                    guard !Task.isCancelled else { return }
                    sizing = result
                } catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
            } onCancel: { worker.cancel() }
        }
    }
}
