import SwiftUI

// MARK: - 舞台 5：诊断包隐私字段一键全灭

@MainActor
struct DiagnosticRedactionStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// 0: 日志逐行出现，1: 荧光笔逐个划上隐私值，2: 敏感值突然全部换成代号
    @State private var phase = 0
    @State private var revealedLines = 0
    @State private var markedCount = 0
    @State private var killFlash = false

    private enum Fragment {
        case plain(String)
        case sensitive(plain: String, redacted: String, order: Int)
    }

    private struct LogLine: Identifiable {
        let id: Int
        let time: String
        let level: String
        let fragments: [Fragment]
    }

    /// 七行真实日志覆盖脱敏引擎当前能隐藏的十类隐私字段，仅高亮真正被替换的隐私片段；`order` 是荧光笔的划过顺序。
    private static let lines: [LogLine] = [
        LogLine(id: 0, time: "10:15:02", level: "INFO", fragments: [
            .plain("mounted /Volumes/"),
            .sensitive(plain: "WorkDrive", redacted: "<redacted-volume>", order: 0),
            .plain(" (AppPorts-"),
            .sensitive(plain: "ClientDocs", redacted: "<item_7b3e>", order: 1),
            .plain("-3f9a2c)")
        ]),
        LogLine(id: 1, time: "10:15:03", level: "INFO", fragments: [
            .plain("target /Users/"),
            .sensitive(plain: "alex", redacted: "<redacted-user>", order: 2),
            .plain("/Library/Containers/com.tencent.xinWeChat")
        ]),
        LogLine(id: 2, time: "10:15:04", level: "WARN", fragments: [
            .plain("blocked ~/Documents/"),
            .sensitive(plain: "2026-review", redacted: "<item_9c12>", order: 3),
            .plain(".xlsx item_name="),
            .sensitive(plain: "ClientContracts", redacted: "<item_6e08>", order: 4)
        ]),
        LogLine(id: 3, time: "10:15:05", level: "DIAG", fragments: [
            .plain("account dir xwechat_files/"),
            .sensitive(plain: "wxid_8f2k3m9x1q", redacted: "<account_4f7a>", order: 5)
        ]),
        LogLine(id: 4, time: "10:15:06", level: "DIAG", fragments: [
            .plain("share smb://"),
            .sensitive(plain: "192.168.1.8/share", redacted: "<redacted-share>", order: 6),
            .plain(" from "),
            .sensitive(plain: "MacBook-Pro.local", redacted: "<redacted-host>", order: 7)
        ]),
        LogLine(id: 5, time: "10:15:07", level: "ERROR", fragments: [
            .plain("open file:///Users/"),
            .sensitive(plain: "alex", redacted: "<redacted-user>", order: 8),
            .plain("/"),
            .sensitive(plain: "tax", redacted: "<item_c41d>", order: 8),
            .plain(".pdf")
        ]),
        LogLine(id: 6, time: "10:15:08", level: "INFO", fragments: [
            .plain("output {\"src\":\"\\/Users\\/"),
            .sensitive(plain: "alex", redacted: "<redacted-user>", order: 9),
            .plain("\\/"),
            .sensitive(plain: "Photos", redacted: "<item_2a9f>", order: 9),
            .plain("\"}")
        ])
    ]

    private static let sensitiveCount = 10

    private var effectivePhase: Int {
        reduceMotion ? 2 : phase
    }

    private var isRedacted: Bool {
        effectivePhase >= 2
    }

    private var visibleLines: Int {
        reduceMotion ? Self.lines.count : revealedLines
    }

    private var effectiveMarkedCount: Int {
        reduceMotion ? Self.sensitiveCount : markedCount
    }

    var body: some View {
        GeometryReader { geo in
            let isCompact = geo.size.width < 535
            let logFontSize: CGFloat = isCompact ? 9 : 10
            let horizontalInset: CGFloat = isCompact ? 12 : 18

            VStack(spacing: 0) {
                titleBar(horizontalInset: horizontalInset)
                Divider().opacity(0.7)

                Spacer(minLength: 0)
                logLines(fontSize: logFontSize)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, horizontalInset)
                Spacer(minLength: 0)

                statusBar(horizontalInset: horizontalInset)
            }
        }
        .overlay(BoundaryConsensusStyle.mutedTeal.opacity(killFlash ? 0.14 : 0))
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                phase = 0
                revealedLines = 0
                markedCount = 0
                killFlash = false
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard !Task.isCancelled else { break }

                for index in 1...Self.lines.count {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        revealedLines = index
                    }
                    try? await Task.sleep(nanoseconds: 110_000_000)
                    guard !Task.isCancelled else { return }
                }
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.2)) { phase = 1 }
                for index in 1...Self.sensitiveCount {
                    withAnimation(.easeOut(duration: 0.16)) { markedCount = index }
                    try? await Task.sleep(nanoseconds: 70_000_000)
                    guard !Task.isCancelled else { return }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.12)) {
                    killFlash = true
                    phase = 2
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { break }
                withAnimation(.easeOut(duration: 0.3)) { killFlash = false }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { break }

                // 先保持脱敏态淡出，彻底不可见后再静默重置回初始态，避免重循环前闪回明文。
                withAnimation(.easeInOut(duration: 0.28)) {
                    revealedLines = 0
                }
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled else { break }
            }
        }
    }

    private func titleBar(horizontalInset: CGFloat) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.text")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(verbatim: "AppPorts_Log.txt")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, horizontalInset)
        .frame(height: 26)
    }

    private func logLines(fontSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.lines) { line in
                lineRow(line, fontSize: fontSize)
                    .opacity(line.id < visibleLines ? 1 : 0)
                    .offset(y: line.id < visibleLines ? 0 : 4)
            }
        }
    }

    private func lineRow(_ line: LogLine, fontSize: CGFloat) -> some View {
        let paddedLevel = line.level.padding(toLength: 5, withPad: " ", startingAt: 0)
        return HStack(spacing: 0) {
            Text(verbatim: line.time)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: true, vertical: false)
            Text(verbatim: " \(paddedLevel) ")
                .foregroundStyle(levelColor(line.level))
                .fixedSize(horizontal: true, vertical: false)

            ForEach(Array(line.fragments.enumerated()), id: \.offset) { _, fragment in
                fragmentView(fragment)
            }

            Spacer(minLength: 0)
        }
        .font(.system(size: fontSize, design: .monospaced))
        .lineLimit(1)
    }

    @ViewBuilder
    private func fragmentView(_ fragment: Fragment) -> some View {
        switch fragment {
        case .plain(let text):
            Text(verbatim: text)
                .foregroundStyle(.primary)
        case .sensitive(let plain, let redacted, let order):
            let marked = effectiveMarkedCount > order
            let highlightOpacity = colorScheme == .dark ? 0.28 : 0.36
            Text(verbatim: isRedacted ? redacted : plain)
                .foregroundStyle(isRedacted ? BoundaryConsensusStyle.mutedTeal : Color.primary)
                .padding(.horizontal, 3)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(
                            isRedacted
                                ? BoundaryConsensusStyle.mutedTeal.opacity(0.15)
                                : Color(nsColor: .systemYellow).opacity(highlightOpacity)
                        )
                        .scaleEffect(x: marked ? 1 : 0, y: 1, anchor: .leading)
                )
                .scaleEffect(isRedacted && killFlash ? 1.04 : 1.0)
        }
    }

    private func levelColor(_ level: String) -> Color {
        switch level {
        case "WARN":
            return BoundaryConsensusStyle.mutedAmber
        case "ERROR":
            return Color(nsColor: .systemRed)
        default:
            return .secondary
        }
    }

    private func statusBar(horizontalInset: CGFloat) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: "1.2 MB · 7 lines · 20261205-101508-3f8a")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, horizontalInset)
        .padding(.bottom, 10)
    }
}

