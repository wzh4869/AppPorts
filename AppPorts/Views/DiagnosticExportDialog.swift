import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum DiagnosticExportDialog {
    struct Options {
        let destinationURL: URL
        let includeAppInventory: Bool
        let includeFullFileNames: Bool
    }

    static func run(defaultFileName: String) -> Options? {
        let layoutDirection: NSUserInterfaceLayoutDirection =
            LanguageManager.shared.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "导出诊断包".localized
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        var selectedOptions: Options?
        let delegate = ModalCloseDelegate()
        let initialURL = defaultDestinationURL(fileName: defaultFileName)

        let rootView = DiagnosticExportSheetView(
            defaultFileName: defaultFileName,
            initialDestinationURL: initialURL,
            onCancel: {
                NSApp.stopModal(withCode: .cancel)
            },
            onConfirm: { url, includeAppInventory, includeFullFileNames in
                selectedOptions = Options(
                    destinationURL: url,
                    includeAppInventory: includeAppInventory,
                    includeFullFileNames: includeFullFileNames
                )
                NSApp.stopModal(withCode: .OK)
            }
        )

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.userInterfaceLayoutDirection = layoutDirection
        panel.contentView = hostingView
        panel.delegate = delegate
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        panel.setContentSize(NSSize(width: 520, height: max(fitting.height, 360)))
        panel.center()
        defer { panel.orderOut(nil) }

        guard NSApp.runModal(for: panel) == .OK else { return nil }
        return selectedOptions
    }

    static func defaultDestinationURL(fileName: String) -> URL? {
        let fileManager = FileManager.default
        let candidates = [
            fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first,
            fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first,
            fileManager.homeDirectoryForCurrentUser
        ].compactMap { $0 }
        for directory in candidates where fileManager.isWritableFile(atPath: directory.path) {
            return directory.appendingPathComponent(fileName)
        }
        return nil
    }

    private final class ModalCloseDelegate: NSObject, NSWindowDelegate {
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            NSApp.stopModal(withCode: .cancel)
            return true
        }
    }
}

/// 导出诊断包弹窗主视图，复用全应用 `WarningSheet` 的图标标题 + 要点列表 + 文档链接排版。
@MainActor
struct DiagnosticExportSheetView: View {
    let defaultFileName: String
    let onCancel: () -> Void
    let onConfirm: (URL, Bool, Bool) -> Void

    @State private var destinationURL: URL?
    @State private var includeAppInventory = false
    @State private var includeFullFileNames = false
    @ObservedObject private var languageManager = LanguageManager.shared

    private let sheetWidth: CGFloat = 520
    private let contentPadding: CGFloat = 24

    init(
        defaultFileName: String,
        initialDestinationURL: URL?,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (URL, Bool, Bool) -> Void
    ) {
        self.defaultFileName = defaultFileName
        self._destinationURL = State(initialValue: initialDestinationURL)
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        let docsURL = DocumentationLink.url(page: "principles/logging")

        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            VStack(alignment: .leading, spacing: 14) {
                Text("打包运行日志、系统信息与近期操作记录，用于排查迁移与挂载问题。诊断包仅保存到你选择的位置，不会自动上传。".localized)
                    .font(AppDialogTypography.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)

                VStack(alignment: .leading, spacing: 8) {
                    bulletRow(
                        icon: "eye.slash",
                        text: "默认隐藏用户名、外置盘名、社交账号与个人目录/文件名，仅保留应用名与扩展名".localized
                    )
                    bulletRow(
                        icon: "list.bullet.rectangle",
                        text: "默认不包含本机应用列表，可在下方按需勾选放开".localized
                    )
                    bulletRow(
                        icon: "magnifyingglass",
                        text: "收到维护者指出的脱敏代号后，可通过菜单栏「日志 → 查找脱敏代号…」在本机还原对应文件".localized
                    )
                    bulletRow(
                        icon: "exclamationmark.circle",
                        text: "对外分享前仍建议快速浏览确认内容符合你的隐私预期".localized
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

                savePathRow

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("允许包含本机应用列表".localized, isOn: $includeAppInventory)
                        .toggleStyle(.checkbox)
                    Toggle("允许包含完整文件名与子目录路径".localized, isOn: $includeFullFileNames)
                        .toggleStyle(.checkbox)
                }
                .font(AppDialogTypography.body)
            }
            .padding(.vertical, 16)

            Divider()
            actionBar
        }
        .padding(contentPadding)
        .appDialogTypography()
        .frame(width: sheetWidth)
        .environment(\.layoutDirection, languageManager.layoutDirection)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.shield.fill")
                .font(.title2)
                .foregroundColor(.accentColor)

            Text("导出诊断包".localized)
                .font(AppDialogTypography.title)

            Spacer(minLength: 0)
        }
        .padding(.bottom, 14)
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

    private var savePathRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("保存路径".localized)
                .font(AppDialogTypography.body)
                .fixedSize()

            Text(destinationURL?.path ?? "请选择保存路径".localized)
                .font(AppDialogTypography.body)
                .foregroundColor(destinationURL == nil ? .secondary : .primary)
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
                .help(destinationURL?.path ?? "")

            Button("选择路径…".localized, action: chooseDestination)
                .buttonStyle(.bordered)
                .fixedSize()
        }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)

            Button("取消".localized, action: onCancel)
                .keyboardShortcut(.cancelAction)

            Button("导出".localized) {
                guard let destinationURL else { return }
                onConfirm(destinationURL, includeAppInventory, includeFullFileNames)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(destinationURL == nil)
        }
        .padding(.top, 14)
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.title = "选择诊断包保存路径".localized
        panel.prompt = "选择".localized
        panel.allowedContentTypes = [UTType.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = destinationURL?.lastPathComponent ?? defaultFileName
        panel.directoryURL = destinationURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destinationURL = url
    }
}
