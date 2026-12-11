import AppKit
import SwiftUI

// MARK: - 舞台 3：数据迁移/还原前进程占用拦截弹窗动画

@MainActor
struct ProcessOccupationGuardStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0: 弹出占用列表（默认勾选），1: 光标移至「结束所选并继续」并点击，2: 正在结束…，3: 复检通过清空
    @State private var phase = 0
    @State private var pointerTarget = "process-list"
    @State private var tapPulse = false

    private var effectivePhase: Int {
        reduceMotion ? 0 : phase
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Image(systemName: effectivePhase == 3 ? "checkmark.circle.fill" : "hand.raised.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(effectivePhase == 3 ? BoundaryConsensusStyle.mutedTeal : BoundaryConsensusStyle.mutedAmber)

                    Text(effectivePhase == 3 ? "当前没有进程占用这个目录。".localized : "以下进程正在使用这个目录".localized)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)

                    Spacer(minLength: 0)
                }

                Text(verbatim: "~/Library/Caches/dev-workspace")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Group {
                if effectivePhase == 3 {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(BoundaryConsensusStyle.mutedTeal)
                        Text("继续迁移".localized)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(BoundaryConsensusStyle.mutedTeal.opacity(0.08))
                    )
                    .transition(.opacity)
                } else {
                    VStack(spacing: 0) {
                        demoProcessRow(name: "Code Helper (4812)", path: "workspace.db-wal")
                        Divider().opacity(0.55)
                        demoProcessRow(name: "node (5104)", path: "cache/index.pack")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.03))
                    )
                    .demoPointerTarget("process-list")
                    .transition(.opacity)
                }
            }
            .frame(height: 82)

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Text("取消".localized)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .opacity(effectivePhase == 3 ? 0 : 1)

                HStack(spacing: 5) {
                    if effectivePhase == 2 {
                        ProgressView()
                            .controlSize(.mini)
                            .environment(\.colorScheme, .dark)
                    } else if effectivePhase == 3 {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                    }
                    Text(primaryButtonTitle)
                        .lineLimit(1)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(effectivePhase == 3 ? BoundaryConsensusStyle.mutedTeal : Color.accentColor)
                )
                .demoPointerTarget("terminate-btn")
            }
        }
        .padding(16)
        .frame(maxWidth: 440)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(BoundaryConsensusStyle.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 10, x: 0, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.54, y: size.height * 0.50) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.35)) {
                    phase = 0
                    pointerTarget = "process-list"
                    tapPulse = false
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.45)) {
                    phase = 1
                    pointerTarget = "terminate-btn"
                }
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { break }

                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.25)) { phase = 2 }
                try? await Task.sleep(nanoseconds: 950_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.35)) { phase = 3 }
                try? await Task.sleep(nanoseconds: 1_750_000_000)
            }
        }
    }

    private var primaryButtonTitle: String {
        switch effectivePhase {
        case 2:
            return "正在结束…".localized
        case 3:
            return "继续迁移".localized
        default:
            return "结束所选并继续".localized
        }
    }

    private func demoProcessRow(name: String, path: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.square.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Text(verbatim: path)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
    }
}

// MARK: - 舞台 4：迁移结果 macOS 系统通知横幅动画

@MainActor
struct MigrationNotificationStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0.35
    @State private var isCompleted = false
    @State private var showBanner = false
    @State private var isDetailFocused = false
    @State private var pointerTarget = "idle"
    @State private var tapPulse = false

    private var effectiveProgress: CGFloat {
        reduceMotion ? 1.0 : progress
    }

    private var effectiveCompleted: Bool {
        reduceMotion ? true : isCompleted
    }

    private var effectiveShowBanner: Bool {
        reduceMotion ? true : showBanner
    }

    private var effectiveDetailFocused: Bool {
        reduceMotion ? false : isDetailFocused
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 底部：任务中心进度卡片
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(effectiveDetailFocused ? Color.accentColor : .secondary)
                    Text("任务中心".localized)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(effectiveDetailFocused ? Color.accentColor : .secondary)
                    Spacer(minLength: 0)
                    if effectiveCompleted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(BoundaryConsensusStyle.mutedTeal)
                    }
                }

                Text(verbatim: "Xcode · 14.2 GB")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(effectiveCompleted ? BoundaryConsensusStyle.mutedTeal : Color.accentColor)
                            .frame(width: proxy.size.width * effectiveProgress)
                    }
                }
                .frame(height: 6)

                HStack(spacing: 6) {
                    Text("已完成".localized)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(BoundaryConsensusStyle.mutedTeal)
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        Text("查看任务详情".localized)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
                .opacity(effectiveDetailFocused ? 1 : 0)
            }
            .padding(12)
            .frame(width: 266)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(effectiveDetailFocused ? Color.accentColor.opacity(0.06) : BoundaryConsensusStyle.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        effectiveDetailFocused ? Color.accentColor : BoundaryConsensusStyle.cardBorder,
                        lineWidth: effectiveDetailFocused ? 1.5 : 1
                    )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 24)
            .padding(.bottom, 16)

            // 右上角：macOS 系统通知横幅
            if effectiveShowBanner {
                HStack(alignment: .center, spacing: 10) {
                    AppPortsBrandIconView()
                        .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("迁移任务已完成".localized)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.88)

                            Spacer(minLength: 4)

                            Text(verbatim: "10:15")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }

                        Text(verbatim: "Xcode · 14.2 GB")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(width: 288)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 5)
                .opacity(effectiveDetailFocused ? 0.88 : 1.0)
                .demoPointerTarget("notification-banner")
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 14)
                .padding(.trailing, 18)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: max(size.width * 0.54, 120), y: size.height * 0.46) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                progress = 0.35
                isCompleted = false
                showBanner = false
                isDetailFocused = false
                pointerTarget = "idle"
                tapPulse = false

                withAnimation(.easeInOut(duration: 0.75)) {
                    progress = 1.0
                }
                try? await Task.sleep(nanoseconds: 780_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.25)) {
                    isCompleted = true
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                    showBanner = true
                }
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.4)) {
                    pointerTarget = "notification-banner"
                }
                try? await Task.sleep(nanoseconds: 420_000_000)
                guard !Task.isCancelled else { break }

                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.28)) {
                    isDetailFocused = true
                }
                try? await Task.sleep(nanoseconds: 1_750_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.25)) {
                    showBanner = false
                    isDetailFocused = false
                    pointerTarget = "idle"
                }
                try? await Task.sleep(nanoseconds: 320_000_000)
            }
        }
    }
}

