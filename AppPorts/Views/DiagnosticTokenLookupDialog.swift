import AppKit
import Darwin

@MainActor
enum DiagnosticTokenLookupDialog {
    enum PathPresence: Sendable, Equatable {
        case exists
        case permissionDenied
        case missing
    }

    struct DisplaySelection: Sendable, Equatable {
        let primaryPath: String
        let revealPath: String?
        let additionalPaths: [String]
        let showsMissingPathWarning: Bool
    }

    /// 使用 lstat 检测路径存在性，避免将悬空软链或无权限父目录下的真实文件误判为“不存在”。
    nonisolated static func inspectPathPresence(at path: String) -> PathPresence {
        var st = stat()
        if Darwin.lstat(path, &st) == 0 {
            return .exists
        }
        if errno == EACCES || errno == EPERM {
            return .permissionDenied
        }
        return .missing
    }

    nonisolated static func nearestAccessibleAncestor(
        of path: String,
        inspectPresence: (String) -> PathPresence
    ) -> String? {
        var current = URL(fileURLWithPath: path).deletingLastPathComponent().path
        while !current.isEmpty, current != "/" {
            if inspectPresence(current) == .exists {
                return current
            }
            let next = URL(fileURLWithPath: current).deletingLastPathComponent().path
            if next == current { break }
            current = next
        }
        return nil
    }

    nonisolated static func resolveDisplaySelection(
        result: DiagnosticTokenLookupResult,
        maxAdditionalPaths: Int = 4,
        inspectPresence: (String) -> PathPresence = DiagnosticTokenLookupDialog.inspectPathPresence(at:)
    ) -> DisplaySelection {
        let paths = result.resolvedPaths
        guard !paths.isEmpty else {
            return DisplaySelection(
                primaryPath: result.restoredText,
                revealPath: nil,
                additionalPaths: [],
                showsMissingPathWarning: false
            )
        }
        let evaluated = paths.map { ($0, inspectPresence($0)) }
        if let existing = evaluated.first(where: { $0.1 == .exists })?.0 {
            let remaining = paths.filter { $0 != existing }
            return DisplaySelection(
                primaryPath: existing,
                revealPath: existing,
                additionalPaths: Array(remaining.prefix(max(0, maxAdditionalPaths))),
                showsMissingPathWarning: false
            )
        }
        if let denied = evaluated.first(where: { $0.1 == .permissionDenied })?.0 {
            let remaining = paths.filter { $0 != denied }
            let fallbackReveal = nearestAccessibleAncestor(of: denied, inspectPresence: inspectPresence)
            return DisplaySelection(
                primaryPath: denied,
                revealPath: fallbackReveal,
                additionalPaths: Array(remaining.prefix(max(0, maxAdditionalPaths))),
                showsMissingPathWarning: false
            )
        }
        let primary = paths[0]
        let remaining = paths.filter { $0 != primary }
        return DisplaySelection(
            primaryPath: primary,
            revealPath: nil,
            additionalPaths: Array(remaining.prefix(max(0, maxAdditionalPaths))),
            showsMissingPathWarning: true
        )
    }

    static func run(mapStore: DiagnosticRedactionMapStore) {
        let layoutDirection: NSUserInterfaceLayoutDirection =
            LanguageManager.shared.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "查找脱敏代号".localized
        panel.isReleasedWhenClosed = false
        let contentView = DiagnosticTokenLookupView(mapStore: mapStore)
        contentView.userInterfaceLayoutDirection = layoutDirection
        panel.contentView = contentView
        panel.delegate = contentView
        contentView.layoutSubtreeIfNeeded()
        panel.setContentSize(NSSize(width: 540, height: max(360, contentView.fittingSize.height)))
        panel.center()
        defer { panel.orderOut(nil) }
        _ = NSApp.runModal(for: panel)
    }
}

@MainActor
private final class DiagnosticTokenLookupView: NSView, NSWindowDelegate, NSTextFieldDelegate {
    private let mapStore: DiagnosticRedactionMapStore
    private var records: [DiagnosticRedactionMapRecord] = []
    private var currentResult: DiagnosticTokenLookupResult?
    private var primaryDisplayText: String = ""
    private var primaryExistingPath: String?

    private let batchPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let queryField = NSTextField(frame: .zero)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let restoredTextLabel = NSTextField(wrappingLabelWithString: "")
    private let tokenDetailsLabel = NSTextField(wrappingLabelWithString: "")
    private let missingPathLabel = NSTextField(wrappingLabelWithString: "该路径当前不存在，文件可能已被移动或删除。".localized)
    private let revealButton = NSButton(title: "在 Finder 中显示".localized, target: nil, action: nil)
    private let copyButton = NSButton(title: "复制".localized, target: nil, action: nil)
    private let clearButton = NSButton(title: "清除本机对照记录".localized, target: nil, action: nil)
    private let closeButton = NSButton(title: "关闭".localized, target: nil, action: nil)

    init(mapStore: DiagnosticRedactionMapStore) {
        self.mapStore = mapStore
        super.init(frame: NSRect(x: 0, y: 0, width: 540, height: 380))
        setupUI()
        reloadRecords()
    }

    required init?(coder: NSCoder) { return nil }

    private func setupUI() {
        let introLabel = NSTextField(
            wrappingLabelWithString: "粘贴诊断包里的代号（如 <item_3f8a>）或整行脱敏路径，即可对照本机记录还原真实路径。本机对照表不会包含在导出的诊断包中。".localized
        )
        introLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        introLabel.preferredMaxLayoutWidth = 500

        let batchLabel = NSTextField(labelWithString: "导出批次".localized)
        batchLabel.setContentHuggingPriority(.required, for: .horizontal)
        batchLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        batchPopup.target = self
        batchPopup.action = #selector(batchSelectionChanged)
        batchPopup.setAccessibilityLabel("导出批次".localized)

        let queryLabel = NSTextField(labelWithString: "脱敏代号或路径".localized)
        queryLabel.setContentHuggingPriority(.required, for: .horizontal)
        queryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        queryField.placeholderString = "粘贴代号或整行脱敏路径…".localized
        queryField.delegate = self
        queryField.lineBreakMode = .byTruncatingHead
        queryField.setAccessibilityLabel("脱敏代号或路径".localized)

        let resultCard = NSBox()
        resultCard.titlePosition = .noTitle
        resultCard.boxType = .custom
        resultCard.borderType = .lineBorder
        resultCard.borderWidth = 1
        resultCard.cornerRadius = 8
        resultCard.borderColor = .separatorColor
        resultCard.fillColor = .controlBackgroundColor
        resultCard.contentViewMargins = NSSize(width: 12, height: 12)

        let resultTitle = NSTextField(labelWithString: "还原结果".localized)
        resultTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        resultTitle.textColor = .secondaryLabelColor

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.preferredMaxLayoutWidth = 472

        restoredTextLabel.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        restoredTextLabel.textColor = .labelColor
        restoredTextLabel.isSelectable = true
        restoredTextLabel.preferredMaxLayoutWidth = 472

        tokenDetailsLabel.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        tokenDetailsLabel.textColor = .secondaryLabelColor
        tokenDetailsLabel.isSelectable = true
        tokenDetailsLabel.preferredMaxLayoutWidth = 472

        missingPathLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        missingPathLabel.textColor = .systemOrange
        missingPathLabel.preferredMaxLayoutWidth = 472
        missingPathLabel.isHidden = true

        revealButton.bezelStyle = .rounded
        revealButton.target = self
        revealButton.action = #selector(revealInFinder)
        revealButton.isEnabled = false

        copyButton.bezelStyle = .rounded
        copyButton.target = self
        copyButton.action = #selector(copyRestoredResult)
        copyButton.isEnabled = false

        let cardStack = NSStackView(views: [
            resultTitle,
            statusLabel,
            restoredTextLabel,
            tokenDetailsLabel,
            missingPathLabel
        ])
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 6
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        let cardActionRow = NSStackView(views: [revealButton, copyButton])
        cardActionRow.orientation = .horizontal
        cardActionRow.spacing = 8
        cardActionRow.translatesAutoresizingMaskIntoConstraints = false

        if let cardContent = resultCard.contentView {
            cardContent.addSubview(cardStack)
            cardContent.addSubview(cardActionRow)
            NSLayoutConstraint.activate([
                cardStack.topAnchor.constraint(equalTo: cardContent.topAnchor),
                cardStack.leadingAnchor.constraint(equalTo: cardContent.leadingAnchor),
                cardStack.trailingAnchor.constraint(equalTo: cardContent.trailingAnchor),
                cardActionRow.topAnchor.constraint(equalTo: cardStack.bottomAnchor, constant: 10),
                cardActionRow.leadingAnchor.constraint(equalTo: cardContent.leadingAnchor),
                cardActionRow.bottomAnchor.constraint(equalTo: cardContent.bottomAnchor)
            ])
        }

        clearButton.bezelStyle = .rounded
        clearButton.target = self
        clearButton.action = #selector(confirmClearRecords)

        closeButton.bezelStyle = .rounded
        closeButton.target = self
        closeButton.action = #selector(closePanel)
        closeButton.keyEquivalent = "\u{1b}"

        let views: [NSView] = [
            introLabel, batchLabel, batchPopup, queryLabel, queryField,
            resultCard, clearButton, closeButton
        ]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 540),

            introLabel.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            introLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            introLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            batchLabel.topAnchor.constraint(equalTo: introLabel.bottomAnchor, constant: 16),
            batchLabel.leadingAnchor.constraint(equalTo: introLabel.leadingAnchor),
            batchPopup.centerYAnchor.constraint(equalTo: batchLabel.centerYAnchor),
            batchPopup.leadingAnchor.constraint(equalTo: queryField.leadingAnchor),
            batchPopup.trailingAnchor.constraint(equalTo: introLabel.trailingAnchor),

            queryLabel.topAnchor.constraint(equalTo: batchPopup.bottomAnchor, constant: 12),
            queryLabel.leadingAnchor.constraint(equalTo: introLabel.leadingAnchor),
            queryField.centerYAnchor.constraint(equalTo: queryLabel.centerYAnchor),
            queryField.leadingAnchor.constraint(equalTo: queryLabel.trailingAnchor, constant: 12),
            queryField.trailingAnchor.constraint(equalTo: introLabel.trailingAnchor),

            resultCard.topAnchor.constraint(equalTo: queryField.bottomAnchor, constant: 16),
            resultCard.leadingAnchor.constraint(equalTo: introLabel.leadingAnchor),
            resultCard.trailingAnchor.constraint(equalTo: introLabel.trailingAnchor),

            clearButton.topAnchor.constraint(equalTo: resultCard.bottomAnchor, constant: 16),
            clearButton.leadingAnchor.constraint(equalTo: introLabel.leadingAnchor),
            clearButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),

            closeButton.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: introLabel.trailingAnchor),
            closeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80)
        ])
    }

    private func reloadRecords() {
        records = mapStore.listRecords()
        batchPopup.removeAllItems()
        batchPopup.addItem(withTitle: "全部本机记录（优先匹配最新）".localized)
        for record in records {
            batchPopup.addItem(withTitle: "\(record.exportID) (\(record.createdAt))")
        }
        let hasRecords = !records.isEmpty
        batchPopup.isEnabled = hasRecords
        queryField.isEnabled = hasRecords
        clearButton.isEnabled = hasRecords
        performLookup()
    }

    private func selectedExportID() -> String? {
        let index = batchPopup.indexOfSelectedItem
        guard index > 0, index - 1 < records.count else { return nil }
        return records[index - 1].exportID
    }

    private func performLookup() {
        currentResult = nil
        primaryDisplayText = ""
        primaryExistingPath = nil
        missingPathLabel.isHidden = true

        guard !records.isEmpty else {
            statusLabel.stringValue = "尚未找到本机脱敏对照记录。请先导出一次默认脱敏诊断包。".localized
            restoredTextLabel.stringValue = ""
            tokenDetailsLabel.stringValue = ""
            revealButton.isEnabled = false
            copyButton.isEnabled = false
            resizeHostingPanelIfNeeded()
            return
        }

        let query = queryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            statusLabel.stringValue = "请输入诊断包中的代号或整行脱敏路径。".localized
            restoredTextLabel.stringValue = ""
            tokenDetailsLabel.stringValue = ""
            revealButton.isEnabled = false
            copyButton.isEnabled = false
            resizeHostingPanelIfNeeded()
            return
        }

        guard let result = mapStore.lookup(query: query, preferredExportID: selectedExportID()) else {
            statusLabel.stringValue = "未在本机对照记录中找到匹配的代号。请确认该诊断包是在当前设备导出的。".localized
            restoredTextLabel.stringValue = ""
            tokenDetailsLabel.stringValue = ""
            revealButton.isEnabled = false
            copyButton.isEnabled = false
            resizeHostingPanelIfNeeded()
            return
        }

        currentResult = result
        statusLabel.stringValue = String(format: "匹配记录：%@（%@）".localized, result.exportID, result.createdAt)
        let selection = DiagnosticTokenLookupDialog.resolveDisplaySelection(result: result)
        primaryDisplayText = selection.primaryPath
        primaryExistingPath = selection.revealPath
        restoredTextLabel.stringValue = selection.primaryPath

        var detailLines: [String] = []
        if !result.matchedTokens.isEmpty {
            detailLines.append(contentsOf: result.matchedTokens.map { "\($0.token) -> \($0.originalValue)" })
        }
        if !selection.additionalPaths.isEmpty {
            detailLines.append(contentsOf: selection.additionalPaths)
        }
        tokenDetailsLabel.stringValue = detailLines.joined(separator: "\n")

        revealButton.isEnabled = selection.revealPath != nil
        missingPathLabel.isHidden = !selection.showsMissingPathWarning
        copyButton.isEnabled = !selection.primaryPath.isEmpty
        resizeHostingPanelIfNeeded()
    }

    private func resizeHostingPanelIfNeeded() {
        guard let panel = window else { return }
        layoutSubtreeIfNeeded()
        let targetHeight = max(360, min(620, fittingSize.height))
        var frame = panel.frame
        let contentHeight = panel.contentRect(forFrameRect: frame).height
        let delta = targetHeight - contentHeight
        guard abs(delta) > 2 else { return }
        frame.origin.y -= delta
        frame.size.height += delta
        panel.setFrame(frame, display: true)
    }

    func controlTextDidChange(_ obj: Notification) {
        performLookup()
    }

    @objc private func batchSelectionChanged() {
        performLookup()
    }

    @objc private func revealInFinder() {
        guard let path = primaryExistingPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    @objc private func copyRestoredResult() {
        guard !primaryDisplayText.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(primaryDisplayText, forType: .string)
    }

    @objc private func confirmClearRecords() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确定要清除所有本机脱敏对照记录吗？".localized
        alert.informativeText = "清除后将无法通过本机查找历史诊断包中的脱敏代号，不影响已导出的诊断包和本地日志文件。".localized
        if LanguageManager.shared.layoutDirection == .rightToLeft {
            alert.window.contentView?.userInterfaceLayoutDirection = .rightToLeft
        }
        let confirmButton = alert.addButton(withTitle: "清除本机对照记录".localized)
        confirmButton.hasDestructiveAction = true
        confirmButton.keyEquivalent = ""
        let cancelButton = alert.addButton(withTitle: "取消".localized)
        cancelButton.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        mapStore.clearAll()
        queryField.stringValue = ""
        reloadRecords()
    }

    @objc private func closePanel() {
        NSApp.stopModal(withCode: .OK)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.stopModal(withCode: .OK)
        return true
    }
}
