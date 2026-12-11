//
//  WelcomeView.swift
//  AppPorts
//
//  Created by shimoko.com on 2025/11/18.
//

import SwiftUI

// MARK: - 欢迎界面

/// 四步式欢迎界面与升级老用户一次性「新版本说明 / 边界与共识」引导页。
///
/// - `.fullOnboarding`（全新用户）：① 核心能力概览 → ② 选择应用图标 → ③ 边界与共识（勾选确认） → ④ 准备情况
/// - `.upgrade(steps:)`（升级老用户）：按版本差距展示一次「新版本说明」与/或「边界与共识」，完成后不改动 `welcomeCompleted`
struct WelcomeView: View {
    /// 完成完整欢迎引导后写入的键，供 `LegacyPermissionResetter` 区分新老用户。
    static let completionDefaultsKey = WelcomeLaunchPolicy.welcomeCompletedDefaultsKey

    let mode: WelcomePresentationMode
    let onComplete: () -> Void

    @ObservedObject private var languageManager = LanguageManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step = 0
    @State private var boundaryConsensusAcknowledged = false
    @State private var contentIn = false

    private let contentMaxWidth: CGFloat = 620

    private var steps: [WelcomeStep] { mode.steps }
    private var stepCount: Int { steps.count }

    private var currentStep: WelcomeStep {
        guard steps.indices.contains(step) else { return .intro }
        return steps[step]
    }

    private var isBoundaryStep: Bool { currentStep == .boundaryConsensus }
    private var isHeroStep: Bool { currentStep == .intro }
    private var isPrimaryButtonDisabled: Bool { isBoundaryStep && !boundaryConsensusAcknowledged }

    var body: some View {
        VStack(spacing: 0) {
            switch currentStep {
            case .boundaryConsensus:
                boundaryPageBody
            case .whatsNew(let pageIndex):
                whatsNewPageBody(pageIndex: pageIndex)
            case .intro, .appIcon, .readiness:
                standardPageBody
            }

            actionBar
        }
        .background(AppSurfaceColors.content)
        .frame(
            minWidth: 560,
            idealWidth: 930,
            maxWidth: .infinity,
            minHeight: 620,
            idealHeight: 760,
            maxHeight: .infinity
        )
        .overlay(alignment: .topTrailing) {
            LanguageSwitcher(languageManager: languageManager)
                .padding(.top, 16)
                .padding(.trailing, 18)
                .opacity(contentIn ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.45).delay(0.35), value: contentIn)
        }
        .onAppear {
            contentIn = true
        }
    }

    // MARK: - 新版本说明页

    private func whatsNewPageBody(pageIndex: Int) -> some View {
        let release = WhatsNewCatalog.current
        let safeIndex = release.pages.indices.contains(pageIndex) ? pageIndex : 0
        let page = release.pages[safeIndex]

        return GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center, spacing: 10) {
                        AppPortsBrandIconView()
                            .frame(width: 30, height: 30)
                            .accessibilityHidden(true)

                        Text(String(format: "AppPorts %@ 更新内容".localized, release.version))
                            .font(AppTypography.cardTitle)
                            .foregroundStyle(.secondary)

                        Spacer(minLength: 0)
                    }
                    .padding(.trailing, 120)

                    WhatsNewPageView(page: page)
                        .id(page.id)
                }
                .frame(maxWidth: contentMaxWidth, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .center)
            }
        }
        .transition(.opacity)
        .opacity(contentIn ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: contentIn)
    }

    // MARK: - 边界与共识页

    private var boundaryPageBody: some View {
        GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center, spacing: 12) {
                        AppPortsBrandIconView()
                            .frame(width: 40, height: 40)
                            .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 3)
                            .accessibilityHidden(true)

                        Text("关于 AppPorts 的边界与共识".localized)
                            .font(AppTypography.heroTitle)
                            .foregroundStyle(.primary)

                        Spacer(minLength: 0)
                    }
                    .padding(.trailing, 120)

                    BoundaryConsensusContentView()
                }
                .frame(maxWidth: contentMaxWidth, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .center)
            }
        }
        .transition(.opacity)
        .opacity(contentIn ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: contentIn)
    }

    // MARK: - 概览与准备情况页

    private var standardPageBody: some View {
        GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    standardHeader
                    standardStepContent
                        .padding(.top, isHeroStep ? 26 : 20)
                }
                .frame(maxWidth: contentMaxWidth)
                .padding(.horizontal, 36)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .center)
            }
        }
        .transition(.opacity)
    }

    @ViewBuilder
    private var standardHeader: some View {
        switch currentStep {
        case .intro:
            VStack(spacing: 12) {
                HeroIcon()

                VStack(spacing: 6) {
                    Text("欢迎使用 AppPorts".localized)
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.primary)

                    Text("大应用，搬出去。好空间，留给你。".localized)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
            .opacity(contentIn ? 1 : 0)
            .offset(y: (contentIn || reduceMotion) ? 0 : 10)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.5).delay(0.12), value: contentIn)

        case .appIcon:
            HStack(alignment: .center, spacing: 14) {
                AppPortsBrandIconView()
                    .frame(width: 56, height: 56)
                    .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 4)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("选择应用图标".localized)
                        .font(AppTypography.heroTitle)
                        .foregroundStyle(.primary)

                    Text("挑选一款喜欢的图标风格，之后随时可在「设置」中更换。".localized)
                        .font(AppTypography.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(.trailing, 120)
            .frame(maxWidth: .infinity, alignment: .leading)

        case .readiness, .whatsNew, .boundaryConsensus:
            HStack(alignment: .center, spacing: 12) {
                AppPortsBrandIconView()
                    .frame(width: 52, height: 52)
                    .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 4)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("准备情况".localized)
                        .font(AppTypography.heroTitle)
                        .foregroundStyle(.primary)

                    Text("AppPorts 需要这些系统权限才能迁移应用与数据；容器挂载迁移需要 APFS 外部存储。".localized)
                        .font(AppTypography.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(.trailing, 120)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var standardStepContent: some View {
        Group {
            switch currentStep {
            case .intro:
                introCards
            case .appIcon:
                appIconCard
            case .readiness, .whatsNew, .boundaryConsensus:
                readinessCards
            }
        }
        .opacity(contentIn ? 1 : 0)
        .offset(y: (contentIn || reduceMotion) ? 0 : 12)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.48).delay(0.24), value: contentIn)
    }

    private var appIconCard: some View {
        AppIconPickerView()
            .editorialCardStyle(padding: 18)
    }

    private var introCards: some View {
        VStack(spacing: 12) {
            FeatureCard(
                icon: "externaldrive.badge.plus",
                color: BoundaryConsensusStyle.mutedSlateBlue,
                title: "应用迁移与无角标入口".localized,
                detail: "将大型应用迁往外置硬盘或 APFS 应用库映像，本机保留轻量启动壳（Stub Portal），从访达与程序坞照常打开。".localized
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

    private var readinessCards: some View {
        ReadinessCheckView(
            refreshPlacement: .bottom,
            footnote: "完成后可在「设置」中重新检查".localized,
            showsLegacyPermissionReset: false
        )
    }

    // MARK: - 底部操作栏

    private var actionBar: some View {
        VStack(spacing: 12) {
            if isBoundaryStep {
                HStack(spacing: 8) {
                    Toggle(isOn: $boundaryConsensusAcknowledged) {
                        Text("我已阅读并了解以上使用边界与数据风险".localized)
                            .font(AppTypography.rowTitle)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)

                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }

            HStack(spacing: 12) {
                if stepCount > 1 {
                    pageIndicator
                } else {
                    Text("确认后将不再重复弹出，可随时在「设置」中重看".localized)
                        .font(AppTypography.secondary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                if stepCount > 1 && step > 0 {
                    Button(action: goBack) {
                        Text("上一步".localized)
                            .font(AppTypography.cardTitle)
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                Button(action: advance) {
                    HStack(spacing: 6) {
                        Text(primaryButtonTitle)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .font(AppTypography.cardTitle)
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.accentColor)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .disabled(isPrimaryButtonDisabled)
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: contentMaxWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 36)
        .padding(.top, 10)
        .padding(.bottom, 18)
        .background(AppSurfaceColors.content)
        .opacity(contentIn ? 1 : 0)
        .offset(y: (contentIn || reduceMotion) ? 0 : 8)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.45).delay(0.32), value: contentIn)
    }

    private var primaryButtonTitle: String {
        guard step == stepCount - 1 else {
            return "继续".localized
        }
        switch mode {
        case .fullOnboarding:
            return "开始使用".localized
        case .upgrade:
            return isBoundaryStep ? "确认并进入 AppPorts".localized : "进入 AppPorts".localized
        }
    }

    private var pageIndicator: some View {
        HStack(spacing: 6) {
            ForEach(0..<stepCount, id: \.self) { index in
                Capsule()
                    .fill(index == step ? Color.accentColor : Color.primary.opacity(0.16))
                    .frame(width: index == step ? 18 : 6, height: 6)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: step)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: "%lld / %lld".localized, step + 1, stepCount))
    }

    // MARK: - 行为

    private func advance() {
        guard !isPrimaryButtonDisabled else { return }
        guard step < stepCount - 1 else {
            finish()
            return
        }
        if reduceMotion {
            step += 1
        } else {
            withAnimation(.easeInOut(duration: 0.26)) {
                step += 1
            }
        }
    }

    private func goBack() {
        guard step > 0 else { return }
        if reduceMotion {
            step -= 1
        } else {
            withAnimation(.easeInOut(duration: 0.26)) {
                step -= 1
            }
        }
    }

    private func finish() {
        switch mode {
        case .fullOnboarding:
            WelcomeLaunchPolicy.recordFullOnboardingCompleted()
            AppLogger.shared.log("已完成欢迎引导与边界共识确认")
        case .upgrade(let upgradeSteps):
            WelcomeLaunchPolicy.recordUpgradeCompleted(steps: upgradeSteps)
            let hasWhatsNew = upgradeSteps.contains(where: \.isWhatsNew)
            if hasWhatsNew && upgradeSteps.contains(.boundaryConsensus) {
                AppLogger.shared.log("升级老用户已完成新版本说明与边界共识确认")
            } else if hasWhatsNew {
                AppLogger.shared.log("升级老用户已确认新版本说明")
            } else {
                AppLogger.shared.log("升级老用户已确认边界与共识")
            }
        }

        if reduceMotion {
            onComplete()
        } else {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.78)) {
                onComplete()
            }
        }
    }
}
