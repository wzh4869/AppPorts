import SwiftUI
import XCTest
@testable import AppPorts

/// 警示弹窗「关得掉」的审计。
///
/// `.sheet(item:)` 不会因为点了弹窗内部的按钮就自动关闭 —— item 必须显式置回 nil。
/// 漏掉这一步的症状是「按钮点了没反应」：动作其实执行了，但弹窗留在屏幕上，
/// 再点一次又会撞上 `AppOperationState` 的忙碌判断被静默忽略，整个弹窗看上去是死的。
///
/// 修法是把「关闭」收进 `WarningSheet` 自己（`onResolve`）并用 `.warningSheet(_:)` 展示。
/// 这个测试守住那条规则，防止以后有人再手写 `.sheet { WarningSheet(...) }`。
final class WarningSheetDismissalAuditTests: XCTestCase {

    func testWarningSheetsAreAlwaysPresentedThroughTheDismissingModifier() throws {
        let sourceFiles = try swiftSourceFiles(
            in: try repositoryRootURL().appendingPathComponent("AppPorts")
        )

        var findings: [String] = []

        for fileURL in sourceFiles.sorted(by: { $0.path < $1.path }) {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let relativePath = try relativeSourcePath(for: fileURL)

            for block in sheetPresentationBlocks(in: content) {
                guard block.text.contains("WarningSheet(") else { continue }
                findings.append(
                    "\(relativePath):\(block.line) 手写的 .sheet 直接构造了 WarningSheet，"
                        + "没有绑定 onResolve，弹窗点按钮后关不掉。改用 .warningSheet($绑定)。"
                )
            }
        }

        XCTAssertTrue(findings.isEmpty, findings.joined(separator: "\n"))

    }

    func testEveryWarningRequestStateHasANonNilAssignmentInItsFile() throws {
        // 静态检查仅证明所属视图源码范围内有非 nil 赋值表达式，不证明运行时一定触发弹窗。
        let appPortsRoot = try repositoryRootURL().appendingPathComponent("AppPorts")
        let sourceFiles = try swiftSourceFiles(in: appPortsRoot)

        var findings: [String] = []
        let declarationPattern = try NSRegularExpression(
            pattern: #"@State\s+(?:private\s+)?var\s+(\w+):\s*WarningSheetRequest\?"#
        )
        let contents = try sourceFiles.map { (url: $0, content: try String(contentsOf: $0, encoding: .utf8)) }
        let contentViewCorpus = try combinedSwiftSources(in: [
            appPortsRoot.appendingPathComponent("ContentView.swift"),
            appPortsRoot.appendingPathComponent("Views/Home")
        ])
        let dataDirsViewCorpus = try combinedSwiftSources(in: [
            appPortsRoot.appendingPathComponent("Views/DataDirsView.swift"),
            appPortsRoot.appendingPathComponent("Views/DataDirs")
        ])
        let customDirsViewCorpus = try combinedSwiftSources(in: [
            appPortsRoot.appendingPathComponent("Views/CustomDirsView.swift"),
            appPortsRoot.appendingPathComponent("Views/CustomDirs")
        ])

        for (fileURL, content) in contents {
            let relativePath = try relativeSourcePath(for: fileURL)
            let searchCorpus: String
            if relativePath == "ContentView.swift" || relativePath.hasPrefix("Views/Home/") {
                searchCorpus = contentViewCorpus
            } else if relativePath == "Views/DataDirsView.swift" || relativePath.hasPrefix("Views/DataDirs/") {
                searchCorpus = dataDirsViewCorpus
            } else if relativePath == "Views/CustomDirsView.swift" || relativePath.hasPrefix("Views/CustomDirs/") {
                searchCorpus = customDirsViewCorpus
            } else {
                searchCorpus = content
            }

            let range = NSRange(content.startIndex..<content.endIndex, in: content)
            for match in declarationPattern.matches(in: content, range: range) {
                guard let nameRange = Range(match.range(at: 1), in: content) else { continue }
                let name = String(content[nameRange])
                if try !hasNonNilAssignment(to: name, in: searchCorpus) {
                    findings.append("\(relativePath): \(name) 在所属视图文件中没有非 nil 赋值表达式")
                }
            }
        }

        XCTAssertTrue(findings.isEmpty, findings.joined(separator: "\n"))
    }

    func testAssignmentAuditRejectsDismissalOnlyAndComparison() throws {
        for source in ["request = nil", "request =\n nil", "request == candidate",
                       "otherRequest = candidate", "// request = candidate"] {
            XCTAssertFalse(try hasNonNilAssignment(to: "request", in: source), source)
        }
        for source in ["request = WarningSheetRequest()", "self.request = candidate",
                       "request =\n makeRequest()"] {
            XCTAssertTrue(try hasNonNilAssignment(to: "request", in: source), source)
        }
    }

    func testStorageLimitationConfirmationSkipsCapabilityRecheck() throws {
        let appPortsRoot = try repositoryRootURL().appendingPathComponent("AppPorts")
        let content = try combinedSwiftSources(in: [
            appPortsRoot.appendingPathComponent("ContentView.swift"),
            appPortsRoot.appendingPathComponent("Views/Home")
        ])

        let declarationRegex = try NSRegularExpression(pattern: #"(?m)^\s*(?:private\s+)?func\s+makeStorageLimitationRequest\("#)
        let fullRange = NSRange(content.startIndex..<content.endIndex, in: content)
        guard let match = declarationRegex.firstMatch(in: content, range: fullRange),
              let matchRange = Range(match.range, in: content) else {
            XCTFail("未找到 ContentView.makeStorageLimitationRequest")
            return
        }
        let afterHeader = content[matchRange.upperBound...]
        let nextFuncRegex = try NSRegularExpression(pattern: #"\n    (?:private\s+)?func\s+"#)
        let tailRange = NSRange(afterHeader.startIndex..<afterHeader.endIndex, in: afterHeader)
        let methodBody: String
        if let nextMatch = nextFuncRegex.firstMatch(in: String(afterHeader), range: tailRange),
           let nextRange = Range(nextMatch.range, in: String(afterHeader)) {
            methodBody = String(String(afterHeader)[..<nextRange.lowerBound])
        } else {
            methodBody = String(afterHeader)
        }

        XCTAssertTrue(
            methodBody.contains("skipStorageLimitationCheck: true"),
            "makeStorageLimitationRequest 的「仍要迁移」回调在关闭弹窗（storageLimitationRequest = nil）后"
                + "调用 proceedWithMigration 时必须传入 skipStorageLimitationCheck: true，否则会再次触发存储能力弹窗死循环"
        )
    }

    func testNoDirectNSAppRunModalOutsideAppModalPanel() throws {
        let sourceFiles = try swiftSourceFiles(
            in: try repositoryRootURL().appendingPathComponent("AppPorts")
        )
        let directModalPattern = try NSRegularExpression(
            pattern: #"\b(?:NSApp|NSApplication\.shared)\.runModal\s*\("#
        )
        var findings: [String] = []

        for fileURL in sourceFiles.sorted(by: { $0.path < $1.path }) {
            let relativePath = try relativeSourcePath(for: fileURL)
            guard relativePath != "Views/WarningSheet.swift" else { continue }
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            for (index, rawLine) in content.components(separatedBy: .newlines).enumerated() {
                let codeLine = rawLine.components(separatedBy: "//")[0]
                let range = NSRange(codeLine.startIndex..<codeLine.endIndex, in: codeLine)
                if directModalPattern.firstMatch(in: codeLine, range: range) != nil {
                    findings.append(
                        "\(relativePath):\(index + 1) 直接调用了 NSApp.runModal，可能从 SwiftUI 回调栈同步重入并锁死弹窗；改走 AppModalPanel.present。"
                    )
                }
            }
        }

        XCTAssertTrue(findings.isEmpty, findings.joined(separator: "\n"))
    }

    @MainActor
    func testAppModalPanelPresentDefersExecutionAndRejectsReentrancy() {
        var scheduledWork: [() -> Void] = []
        var modalRunCount = 0
        var firstResponses: [NSApplication.ModalResponse] = []
        var secondResponses: [NSApplication.ModalResponse] = []
        var thirdResponses: [NSApplication.ModalResponse] = []

        AppModalPanel.present(
            title: "First",
            width: 320,
            minHeight: 160,
            schedule: { work in scheduledWork.append(work) },
            runModal: { _ in
                modalRunCount += 1
                return .OK
            },
            hasActiveModal: { false },
            content: { _ in Text(verbatim: "First") },
            completion: { firstResponses.append($0) }
        )

        // 必须异步推迟到调用方返回后再进入模态循环。
        XCTAssertEqual(modalRunCount, 0)
        XCTAssertEqual(scheduledWork.count, 1)
        XCTAssertTrue(firstResponses.isEmpty)

        // 第一个弹窗尚未结束前，连点触发的第二次请求必须被拒绝，防止叠加或嵌套。
        AppModalPanel.present(
            title: "Second",
            width: 320,
            minHeight: 160,
            schedule: { work in scheduledWork.append(work) },
            runModal: { _ in
                modalRunCount += 1
                return .OK
            },
            hasActiveModal: { false },
            content: { _ in Text(verbatim: "Second") },
            completion: { secondResponses.append($0) }
        )

        XCTAssertEqual(modalRunCount, 0)
        XCTAssertEqual(scheduledWork.count, 1)
        XCTAssertEqual(secondResponses, [.abort])

        // 放行第一次调度后，面板运行完成并释放状态。
        scheduledWork.removeFirst()()
        XCTAssertEqual(modalRunCount, 1)
        XCTAssertEqual(firstResponses, [.OK])

        // 结束后可以再次正常弹出。
        AppModalPanel.present(
            title: "Third",
            width: 320,
            minHeight: 160,
            schedule: { work in scheduledWork.append(work) },
            runModal: { _ in
                modalRunCount += 1
                return .cancel
            },
            hasActiveModal: { false },
            content: { _ in Text(verbatim: "Third") },
            completion: { thirdResponses.append($0) }
        )
        XCTAssertEqual(scheduledWork.count, 1)
        scheduledWork.removeFirst()()
        XCTAssertEqual(modalRunCount, 2)
        XCTAssertEqual(thirdResponses, [.cancel])
    }

    @MainActor
    func testAppModalPanelPresentAbortsCleanlyWhenSystemModalAppearsBeforeRun() {
        var scheduledWork: [() -> Void] = []
        var activeModal = false
        var modalRunCount = 0
        var responses: [NSApplication.ModalResponse] = []

        AppModalPanel.present(
            title: "Deferred",
            width: 320,
            minHeight: 160,
            schedule: { work in scheduledWork.append(work) },
            runModal: { _ in
                modalRunCount += 1
                return .OK
            },
            hasActiveModal: { activeModal },
            content: { _ in Text(verbatim: "Deferred") },
            completion: { responses.append($0) }
        )

        // 在异步派发尚未执行前，系统已弹出其他模态窗口。
        activeModal = true
        scheduledWork.removeFirst()()
        XCTAssertEqual(modalRunCount, 0)
        XCTAssertEqual(responses, [.abort])

        // 状态已释放，系统模态结束后可以重新正常展示。
        activeModal = false
        AppModalPanel.present(
            title: "Recovered",
            width: 320,
            minHeight: 160,
            schedule: { work in scheduledWork.append(work) },
            runModal: { _ in
                modalRunCount += 1
                return .OK
            },
            hasActiveModal: { activeModal },
            content: { _ in Text(verbatim: "Recovered") },
            completion: { responses.append($0) }
        )
        scheduledWork.removeFirst()()
        XCTAssertEqual(modalRunCount, 1)
        XCTAssertEqual(responses, [.abort, .OK])
    }

    private func hasNonNilAssignment(to name: String, in source: String) throws -> Bool {
        // This is a source audit, not a Swift parser or a reachability proof.
        let code = source.components(separatedBy: .newlines)
            .map { String($0.components(separatedBy: "//")[0]) }.joined(separator: "\n")
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = try NSRegularExpression(pattern: "\\b" + escaped + #"\s*=(?!=)\s*(?!nil\b)(?=\S)"#)
        return pattern.firstMatch(in: code, range: NSRange(code.startIndex..<code.endIndex, in: code)) != nil
    }

    // MARK: - 源码扫描辅助

    private struct SheetBlock {
        let line: Int
        let text: String
    }

    /// 抓出每个 `.sheet(item:)` / `.sheet(isPresented:)` 从起始行到配对大括号的全部文本。
    private func sheetPresentationBlocks(in content: String) -> [SheetBlock] {
        let lines = content.components(separatedBy: .newlines)
        var blocks: [SheetBlock] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(".sheet(item:") || trimmed.hasPrefix(".sheet(isPresented:") else {
                index += 1
                continue
            }

            let indent = line.prefix { $0 == " " }.count
            // 单行写法：开括号和闭括号在同一行
            if let openIndex = line.lastIndex(of: "{"), line[line.index(after: openIndex)...].contains("}") {
                blocks.append(SheetBlock(line: index + 1, text: line))
                index += 1
                continue
            }

            var buffer = [line]
            var cursor = index + 1
            while cursor < lines.count {
                let candidate = lines[cursor]
                let candidateIndent = candidate.prefix { $0 == " " }.count
                if candidate.trimmingCharacters(in: .whitespaces) == "}", candidateIndent <= indent {
                    break
                }
                buffer.append(candidate)
                cursor += 1
            }
            blocks.append(SheetBlock(line: index + 1, text: buffer.joined(separator: "\n")))
            index = cursor + 1
        }

        return blocks
    }

    private func repositoryRootURL() throws -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func relativeSourcePath(for fileURL: URL) throws -> String {
        let sourceRootPath = try repositoryRootURL()
            .appendingPathComponent("AppPorts")
            .standardizedFileURL.path + "/"
        return fileURL.standardizedFileURL.path.replacingOccurrences(of: sourceRootPath, with: "")
    }

    private func swiftSourceFiles(in rootURL: URL) throws -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        var result: [URL] = []
        while let item = enumerator?.nextObject() as? URL {
            guard item.pathExtension == "swift" else { continue }
            result.append(item)
        }
        return result
    }

    private func combinedSwiftSources(in targets: [URL]) throws -> String {
        var chunks: [String] = []
        for target in targets {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) else { continue }
            let files = isDir.boolValue ? try swiftSourceFiles(in: target).sorted(by: { $0.path < $1.path }) : [target]
            for file in files {
                chunks.append(try String(contentsOf: file, encoding: .utf8))
            }
        }
        return chunks.joined(separator: "\n")
    }
}
