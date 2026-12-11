import SwiftUI

/// 首屏的一张能力卡片：左侧低饱和线性图标徽标 + 右侧标题与正文，与边界共识卡片保持同一视觉语言。
struct FeatureCard: View {
    let icon: String
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(0.10))
                .frame(width: 34, height: 34)
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(color)
                }
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(AppTypography.sectionTitle)
                    .foregroundStyle(.primary)

                Text(detail)
                    .font(AppTypography.body)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .editorialCardStyle(padding: 15)
    }
}

/// 首屏的英雄镜头：图标落位后带光晕呼吸、缓慢漂浮，并划过一道高光。
struct HeroIcon: View {
    private let size: CGFloat = 92
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appeared = false
    @State private var glowExpanded = false
    @State private var floating = false
    @State private var shineOffset: CGFloat = -70
    @State private var shineOpacity: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.accentColor.opacity(0.24),
                            Color.accentColor.opacity(0)
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: size * 0.76
                    )
                )
                .frame(width: size * 1.85, height: size * 1.85)
                .scaleEffect(glowExpanded ? 1.1 : 0.88)
                .blur(radius: 6)

            iconImage
                .shadow(color: .black.opacity(0.2), radius: 14, x: 0, y: 8)
                .overlay(shine)
        }
        .frame(width: size * 1.4, height: size * 1.25)
        .scaleEffect((appeared || reduceMotion) ? 1 : 0.72)
        .opacity((appeared || reduceMotion) ? 1 : 0)
        .blur(radius: (appeared || reduceMotion) ? 0 : 12)
        .offset(y: ((appeared || reduceMotion) ? 0 : 16) + (floating ? -4 : 0))
        .onAppear(perform: start)
    }

    private var iconImage: some View {
        AppPortsBrandIconView()
            .frame(width: size, height: size)
    }

    private var shine: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0),
                        Color.white.opacity(0.55),
                        Color.white.opacity(0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(width: 36, height: size * 1.6)
            .rotationEffect(.degrees(22))
            .offset(x: shineOffset)
            .opacity(shineOpacity)
            .blendMode(.plusLighter)
            .mask(iconImage)
    }

    private func start() {
        if reduceMotion {
            appeared = true
            return
        }
        withAnimation(.spring(response: 0.9, dampingFraction: 0.7)) {
            appeared = true
        }
        withAnimation(.easeInOut(duration: 3.4).repeatForever(autoreverses: true).delay(0.8)) {
            glowExpanded = true
        }
        withAnimation(.easeInOut(duration: 4.6).repeatForever(autoreverses: true).delay(0.9)) {
            floating = true
        }
        withAnimation(.easeOut(duration: 1.05).delay(0.42)) {
            shineOpacity = 1
            shineOffset = size * 0.9
        }
        withAnimation(.easeOut(duration: 0.5).delay(1.5)) {
            shineOpacity = 0
        }
    }
}

// MARK: - 语言切换

struct LanguageSwitcher: View {
    @ObservedObject var languageManager: LanguageManager
    @ObservedObject private var operationState = AppOperationState.shared

    var body: some View {
        Menu {
            Button(AppLanguageCatalog.systemOptionTitle) {
                withAnimation { languageManager.language = "system" }
            }

            ForEach(AppLanguageCatalog.primaryLanguages) { option in
                Button(option.menuTitle) {
                    withAnimation { languageManager.language = option.code }
                }
            }

            Divider()
            Section(AppLanguageCatalog.aiSectionTitle) {
                ForEach(AppLanguageCatalog.aiTranslatedLanguages) { option in
                    Button(option.menuTitle) {
                        withAnimation { languageManager.language = option.code }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let flag = currentLanguageOption?.flag {
                    Text(flag)
                        .font(AppTypography.secondary)
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: AppIconMetrics.inlineControl, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Text(currentLanguageName)
                    .font(AppTypography.secondaryMedium)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(AppSurfaceColors.canvas)
            )
            .overlay(
                Capsule()
                    .strokeBorder(AppPalette.controlBorder, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .disabled(operationState.isBusy)
    }

    var currentLanguageOption: AppLanguageOption? {
        AppLanguageCatalog.option(for: languageManager.language)
    }

    var currentLanguageName: String {
        currentLanguageOption?.selectionTitle ?? AppLanguageCatalog.automaticSelectionTitle
    }
}

/// 欢迎引导首屏三张核心能力介绍卡片。
struct WelcomeIntroCardsView: View {
    var body: some View {
        VStack(spacing: 12) {
            FeatureCard(
                icon: "server.rack",
                color: BoundaryConsensusStyle.mutedSlateBlue,
                title: "大型应用无感迁出".localized,
                detail: "将大型应用迁往外置硬盘或专用存储空间，本机仅保留轻量本地入口，在访达与程序坞中照常打开。".localized
            )

            FeatureCard(
                icon: "cylinder.split.1x2",
                color: BoundaryConsensusStyle.mutedTeal,
                title: "容器与数据分离迁移".localized,
                detail: "适用的容器数据默认通过 APFS 卷挂载迁移，保留应用原始签名；普通数据、开发工具与自选目录支持按需选择符号链接或 APFS 卷挂载迁移。".localized
            )

            FeatureCard(
                icon: "arrow.uturn.backward.circle",
                color: BoundaryConsensusStyle.mutedAmber,
                title: "任务中心与随时还原".localized,
                detail: "支持任务排队、暂停与异常恢复；需要时可随时将应用本体或数据完整迁回本机，也可独立接回或解绑本地入口。".localized
            )

            Text("应用本体与数据各自独立管理；外部存储不满足挂载条件时，容器数据可继续留在本机。".localized)
                .font(AppTypography.secondary)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
    }
}
