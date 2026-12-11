import SwiftUI

// MARK: - 舞台 2：按外置盘格式智能切换主按钮（「挂载迁移」↔「迁移」）动画

@MainActor
struct VolumeMountDropdownStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAPFS = true
    @State private var isMounted = false
    @State private var isMenuOpen = false
    @State private var pointerTarget = "primary-btn"
    @State private var tapPulse = false

    private var effectiveAPFS: Bool {
        reduceMotion ? true : isAPFS
    }

    private var effectiveMounted: Bool {
        reduceMotion ? false : isMounted
    }

    private var effectiveMenuOpen: Bool {
        reduceMotion ? true : isMenuOpen
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            // 顶部外置盘格式指示条：直观展示按钮随盘格式自动切换
            HStack(spacing: 6) {
                driveBadge(name: "SSD", format: "APFS", active: effectiveAPFS)
                    .demoPointerTarget("apfs-badge")
                driveBadge(name: "USB", format: "ExFAT", active: !effectiveAPFS)
                    .demoPointerTarget("exfat-badge")
                Spacer(minLength: 0)
            }

            // 模拟开发工具 / 普通数据目录列表行
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(BoundaryConsensusStyle.mutedSlateBlue.opacity(0.12))
                    .frame(width: 34, height: 34)
                    .overlay {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(BoundaryConsensusStyle.mutedSlateBlue)
                    }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: "Homebrew")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        statusPill
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(verbatim: "~/Library/Caches/Homebrew · 12.4 GB")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                if effectiveMounted {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "eject.fill")
                                .font(.system(size: 10.5))
                            Text("卸载".localized).lineLimit(1)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.gray))

                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .font(.system(size: 11))
                            Text("还原".localized).lineLimit(1)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(AppPalette.warning)
                        )
                        .overlay(
                            Capsule()
                                .fill(pointerTarget == "restore-btn" && tapPulse ? Color.white.opacity(0.22) : Color.clear)
                        )
                        .demoPointerTarget("restore-btn")
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    // 1:1 复刻自适应两段式按钮：APFS 盘主按钮「挂载迁移」，ExFAT 盘自动回退「迁移」
                    HStack(spacing: 0) {
                        HStack(spacing: 5) {
                            Image(systemName: effectiveAPFS ? "externaldrive.fill.badge.plus" : "arrow.right.circle.fill")
                            Text(effectiveAPFS ? "挂载迁移".localized : "迁移".localized).lineLimit(1)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.leading, 10)
                        .padding(.trailing, 6)
                        .padding(.vertical, 6)
                        .background(pointerTarget == "primary-btn" && tapPulse ? Color.white.opacity(0.22) : Color.clear)
                        .demoPointerTarget("primary-btn")

                        Rectangle()
                            .fill(Color.white.opacity(0.4))
                            .frame(width: 1, height: 14)

                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                            .frame(width: 22, height: 26)
                            .background(effectiveMenuOpen ? Color.white.opacity(0.20) : Color.clear)
                            .demoPointerTarget("chevron-btn")
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(BoundaryConsensusStyle.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
            )

            // 1:1 复刻自适应下拉备选面板
            if effectiveMenuOpen {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: effectiveAPFS ? "link" : "externaldrive.fill.badge.plus")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 20, height: 20)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(effectiveAPFS ? "符号链接迁移".localized : "挂载迁移".localized)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)

                        Text(
                            effectiveAPFS
                                ? "不新建 APFS 卷，以符号链接指向外置存储；适合需与外盘项目同卷硬链接等场景".localized
                                : "在外置存储上创建 APFS 卷并挂载到此目录，路径保持唯一".localized
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(minWidth: 280, maxWidth: 340, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.10))
                )
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: 5)
                .transition(.opacity.combined(with: .offset(y: -4)))
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .demoPointerOverlay(
            enabled: !reduceMotion,
            targetID: pointerTarget,
            isTapping: tapPulse,
            fallbackPoint: { size in CGPoint(x: size.width * 0.78, y: 74) }
        )
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                isAPFS = true
                isMounted = false
                isMenuOpen = false
                pointerTarget = "primary-btn"
                tapPulse = false

                try? await Task.sleep(nanoseconds: 720_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.34)) { isMounted = true }
                try? await Task.sleep(nanoseconds: 1_250_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.38)) { pointerTarget = "restore-btn" }
                try? await Task.sleep(nanoseconds: 380_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.34)) { isMounted = false }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.32)) { pointerTarget = "chevron-btn" }
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.3)) { isMenuOpen = true }
                try? await Task.sleep(nanoseconds: 1_450_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.22)) { isMenuOpen = false }
                withAnimation(.easeInOut(duration: 0.42)) { pointerTarget = "exfat-badge" }
                try? await Task.sleep(nanoseconds: 360_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.32)) { isAPFS = false }
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.42)) { pointerTarget = "chevron-btn" }
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.3)) { isMenuOpen = true }
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.22)) { isMenuOpen = false }
                withAnimation(.easeInOut(duration: 0.42)) { pointerTarget = "apfs-badge" }
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { break }

                await performDemoTap($tapPulse)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.3)) { isAPFS = true }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
    }

    private func driveBadge(name: String, format: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "externaldrive.fill")
                .font(.system(size: 10.5))
            Text(verbatim: "\(name) · \(format)")
                .font(.system(size: 11, weight: active ? .semibold : .medium))
        }
        .foregroundStyle(active ? Color.accentColor : Color.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(active ? Color.accentColor.opacity(0.12) : BoundaryConsensusStyle.cardFill)
        )
        .overlay(
            Capsule()
                .strokeBorder(active ? Color.accentColor.opacity(0.45) : BoundaryConsensusStyle.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusPill: some View {
        if effectiveMounted {
            HStack(spacing: 4) {
                Image(systemName: "externaldrive.fill.badge.checkmark")
                    .font(.system(size: 9))
                Text("已挂载".localized)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(AppPalette.success)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(AppPalette.success.opacity(0.12)))
        } else {
            HStack(spacing: 4) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 9))
                Text("本地".localized)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
    }
}

