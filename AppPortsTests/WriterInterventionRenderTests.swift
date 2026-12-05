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
                          parentPID: 28829, parentName: "OpenCode"),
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
