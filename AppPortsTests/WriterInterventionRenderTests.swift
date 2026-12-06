import AppKit
import SwiftUI
import XCTest
@testable import AppPorts

final class WriterInterventionRenderTests: XCTestCase {
    /// UI 变更需要视觉证据；设置 APPPORTS_RENDER_UI_OUTPUT 后运行即可重新生成。
    @MainActor
    func testRenderWriterSheet() async throws {
        guard let path = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], path.hasPrefix("/") else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let plain = [
            WriterProcess(pid: 79085, name: "python3",
                          paths: ["/Users/me/.appports-writer-sim/data.db"])
        ]
        let managed = [
            WriterProcess(pid: 29142, name: "opencode-cli",
                          paths: ["/Users/me/.local/share/opencode/opencode.db"],
                          parentPID: 28829, parentName: "OpenCode", parentIsApplication: true),
            WriterProcess(pid: 40211, name: "codebuddy",
                          paths: ["/Users/me/.local/share/opencode/log/opencode.log"])
        ]

        try await render(WriterResolutionSheet(targetPath: "/Users/me/.appports-writer-sim",
                                               processes: plain, onFinished: { _ in }),
                         name: "writer-sheet-plain", dark: true, to: output)
        try await render(WriterResolutionSheet(targetPath: "/Users/me/.local/share/opencode",
                                               processes: managed, onFinished: { _ in }),
                         name: "writer-sheet-managed", dark: true, to: output)
        try await render(WriterResolutionSheet(targetPath: "/Users/me/.appports-writer-sim",
                                               processes: plain, onFinished: { _ in }),
                         name: "writer-sheet-light", dark: false, to: output)
    }

    @MainActor
    func testRenderDiagnosticExportDialog() async throws {
        guard let path = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], path.hasPrefix("/") else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let originalLang = LanguageManager.shared.language
        LanguageManager.shared.language = "zh-Hans"
        defer { LanguageManager.shared.language = originalLang }

        let sampleURL = URL(fileURLWithPath: "/Users/alex/Desktop/AppPorts-Diagnostic-20261205-150500.zip")
        let sheet = DiagnosticExportSheetView(
            defaultFileName: "AppPorts-Diagnostic-20261205-150500.zip",
            initialDestinationURL: sampleURL,
            onCancel: {},
            onConfirm: { _, _, _ in }
        )

        try await renderSheetCard(sheet, name: "diagnostic-export-light", dark: false, to: output)
        try await renderSheetCard(sheet, name: "diagnostic-export-dark", dark: true, to: output)
    }

    @MainActor
    func testRenderUpdatedFiveDialogs() async throws {
        guard let path = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], path.hasPrefix("/") else {
            throw XCTSkip("Set APPPORTS_RENDER_UI_OUTPUT")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let originalLang = LanguageManager.shared.language
        LanguageManager.shared.language = "zh-Hans"
        defer { LanguageManager.shared.language = originalLang }

        // 1. 自选目录「选择迁移方式」（改造后 WarningSheet）
        let carrierSheet = WarningSheet(
            CustomDirsView.makeCarrierChoiceRequest(onLink: {}, onVolume: {}, onCancel: {})
        )
        try await renderSheetCard(carrierSheet, name: "updated-1-carrier-choice", dark: false, to: output)

        // 2.「保留副本并结束清理？」（改造后 WarningSheet）
        let keepSheet = WarningSheet(
            DataCleanupResolutionSheet.makeKeepConfirmationRequest {}
        )
        try await renderSheetCard(keepSheet, name: "updated-2-keep-cleanup", dark: false, to: output)

        // 3.「请先将 AppPorts 放入“应用程序”文件夹」（改造后 WarningSheet）
        let installSheet = WarningSheet(
            AppInstallationLocation.makeGuidanceRequest {}
        )
        try await renderSheetCard(installSheet, name: "updated-3-install-location", dark: false, to: output)

        // 4.「创建 APFS 映像」（改造后 AppLibraryImageCreationSheet）
        let imageSheet = AppLibraryImageCreationSheet(
            initialDirectory: nil,
            onCreate: { _, _, _ in },
            onUseDirectory: { _ in }
        )
        try await renderSheetCard(imageSheet, name: "updated-4-create-apfs-image", dark: false, to: output)

        // 5a.「查找脱敏代号」（改造后 DiagnosticTokenLookupSheetView，附带一条真实示例映射以便看清结果卡片）
        let tempMapDir = FileManager.default.temporaryDirectory.appendingPathComponent("RenderTokenMap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempMapDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempMapDir) }
        let mapStore = DiagnosticRedactionMapStore(directoryURL: tempMapDir)
        try mapStore.save(
            DiagnosticRedactionMapRecord(
                exportID: "20261205-155000-3f8a",
                createdAt: "2026-12-05 15:50:00",
                tokens: ["<item_9c12>": "2026-review"],
                paths: [.init(redactedPath: "~/Documents/<item_9c12>.xlsx", originalPath: "/Users/alex/Documents/2026-review.xlsx")]
            )
        )
        let lookupSheet = DiagnosticTokenLookupSheetView(
            mapStore: mapStore,
            initialQuery: "~/Documents/<item_9c12>.xlsx"
        )
        try await renderSheetCard(lookupSheet, name: "updated-5a-token-lookup", dark: false, to: output)

        // 5b.「确定要清空日志吗？」（改造后 WarningSheet）
        let clearLogsSheet = WarningSheet(
            AppLogger.makeClearLogConfirmationRequest {}
        )
        try await renderSheetCard(clearLogsSheet, name: "updated-5b-clear-logs", dark: false, to: output)

        // 5c.「确定要清除所有本机脱敏对照记录吗？」（改造后 WarningSheet）
        let clearRecordsSheet = WarningSheet(
            DiagnosticTokenLookupDialog.makeClearRecordsRequest {}
        )
        try await renderSheetCard(clearRecordsSheet, name: "updated-5c-clear-token-records", dark: false, to: output)
    }

    @MainActor
    func testModalPanelHasNoTopSafeAreaForehead() async throws {
        let suite = "AppPortsPanelAudit-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempMapDir = FileManager.default.temporaryDirectory.appendingPathComponent("PanelAudit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempMapDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempMapDir) }
        let mapStore = DiagnosticRedactionMapStore(directoryURL: tempMapDir)

        let baselineView = DiagnosticTokenLookupSheetView(mapStore: mapStore)
            .defaultAppStorage(defaults)
        let baselineHost = NSHostingView(rootView: baselineView)
        baselineHost.layoutSubtreeIfNeeded()
        let baselineHeight = baselineHost.fittingSize.height

        let panel = AppModalPanel.makePanel(title: "查找脱敏代号".localized, width: 540, minHeight: 220)
        let hostingView = AppModalPanel.makeHostingView(
            rootView: DiagnosticTokenLookupSheetView(mapStore: mapStore)
                .defaultAppStorage(defaults)
        )
        panel.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        let panelHeight = hostingView.fittingSize.height
        panel.setContentSize(NSSize(width: 540, height: max(220, panelHeight)))
        panel.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        panel.orderFront(nil)
        defer { panel.close() }
        hostingView.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 150_000_000)
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertEqual(hostingView.safeAreaInsets.top, 0, accuracy: 0.5)
        XCTAssertEqual(panel.contentView?.frame.height ?? 0, baselineHeight, accuracy: 2.0)

        if let outputPath = ProcessInfo.processInfo.environment["APPPORTS_RENDER_UI_OUTPUT"], !outputPath.isEmpty {
            let dir = URL(fileURLWithPath: outputPath, isDirectory: true)
            let bitmap = try XCTUnwrap(hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds))
            hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent("updated-5a-live-panel.png"))
        }
    }

    @MainActor
    private func renderSheetCard<V: View>(_ view: V, name: String, dark: Bool, to dir: URL) async throws {
        let suite = "AppPortsRender-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        let original = NSApp.appearance
        NSApp.appearance = appearance
        defer { NSApp.appearance = original }

        let card = view
            .defaultAppStorage(defaults)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(dark ? 0.14 : 0.08), lineWidth: 1)
            )
            .shadow(color: .black.opacity(dark ? 0.45 : 0.18), radius: 18, x: 0, y: 10)
            .padding(28)
            .background(dark ? Color(white: 0.10) : Color(white: 0.94))

        let host = NSHostingView(rootView: card)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        defer { window.close() }
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        window.orderFront(nil)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 250_000_000)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        appearance.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: dir.appendingPathComponent("\(name).png"))
        print("Rendered \(name).png")
    }

    @MainActor
    private func render<V: View>(_ view: V, name: String, dark: Bool, to dir: URL) async throws {
        let suite = "AppPortsRender-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        let original = NSApp.appearance
        NSApp.appearance = appearance
        defer { NSApp.appearance = original }

        let host = NSHostingView(rootView: view.defaultAppStorage(defaults)
            .background(dark ? Color(white: 0.12) : Color(white: 0.96)))
        let size = NSSize(width: 600, height: 640)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        defer { window.close() }
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        window.orderFront(nil)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 250_000_000)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        appearance.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: dir.appendingPathComponent("\(name).png"))
        print("Rendered \(name).png")
    }
}
