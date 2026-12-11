import AppKit
import SwiftUI

// MARK: - 单页共享视图

/// 单页新功能演示视图：上半区舞台 + 下半区配文 + 可选实时设置控件。
@MainActor
struct WhatsNewPageView: View {
    let page: WhatsNewPage
    var bundle: Bundle = .main

    @ObservedObject private var languageManager = LanguageManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var effectiveLanguage: String {
        if languageManager.language != "system" {
            return languageManager.language
        }
        return Locale.preferredLanguages.first ?? "zh-Hans"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            stageContainer

            VStack(alignment: .leading, spacing: 6) {
                Text(page.title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(page.detail)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            controlSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var stageContainer: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(BoundaryConsensusStyle.quoteSurface)

            stageContent
        }
        .frame(maxWidth: .infinity)
        .frame(height: stageHeight)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
        )
    }

    private var stageHeight: CGFloat {
        switch page.control {
        case .appIconPicker:
            return 160
        case .migrationNotificationToggle:
            return 214
        case .none:
            return 260
        }
    }

    @ViewBuilder
    private var stageContent: some View {
        switch page.stage {
        case .liveDemo(let kind):
            switch kind {
            case .appIconShowcase:
                AppIconShowcaseStage()
            case .volumeMountDropdown:
                VolumeMountDropdownStage()
            case .processOccupationGuard:
                ProcessOccupationGuardStage()
            case .migrationNotification:
                MigrationNotificationStage()
            case .diagnosticRedaction:
                DiagnosticRedactionStage()
            case .toolDirsCatalog:
                ToolDirsCatalogStage()
            }

        case let .bundledImage(baseName, subdirectory, fallbackSymbol, color):
            if let image = WhatsNewImageLoader.image(
                baseName: baseName,
                subdirectory: subdirectory,
                language: effectiveLanguage,
                bundle: bundle
            ) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(12)
                    .accessibilityHidden(true)
            } else {
                fallbackStageBadge(symbol: fallbackSymbol, color: color)
            }

        case let .bundledVideo(baseName, subdirectory, fallbackSymbol, color):
            if !reduceMotion,
               let url = WhatsNewImageLoader.videoURL(
                   baseName: baseName,
                   subdirectory: subdirectory,
                   language: effectiveLanguage,
                   bundle: bundle
               ) {
                LoopingVideoStageView(url: url)
                    .padding(8)
                    .accessibilityHidden(true)
            } else if let image = WhatsNewImageLoader.image(
                baseName: baseName,
                subdirectory: subdirectory,
                language: effectiveLanguage,
                bundle: bundle
            ) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(12)
                    .accessibilityHidden(true)
            } else {
                fallbackStageBadge(symbol: fallbackSymbol, color: color)
            }
        }
    }

    @ViewBuilder
    private var controlSection: some View {
        switch page.control {
        case .none:
            EmptyView()
        case .appIconPicker:
            AppIconPickerView()
                .editorialCardStyle(padding: 14)
        case .migrationNotificationToggle:
            WhatsNewNotificationToggleCard()
        }
    }

    private func fallbackStageBadge(symbol: String, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(color.opacity(0.12))
            .frame(width: 64, height: 64)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(color)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - 当页实时设置控件：迁移结果系统通知

@MainActor
struct WhatsNewNotificationToggleCard: View {
    @AppStorage(MigrationNotificationService.enabledDefaultsKey) private var migrationNotificationsEnabled = true
    @ObservedObject private var notifications = MigrationNotificationService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("迁移结果系统通知".localized)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Text("迁移完成或遇到异常需要处理时，通过 macOS 系统通知提醒你。".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle("迁移结果系统通知".localized, isOn: $migrationNotificationsEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .fixedSize()
            }

            if migrationNotificationsEnabled, notifications.authorizationStatus == .denied {
                Divider()
                HStack(alignment: .center, spacing: 10) {
                    Text("系统通知权限未开启，请前往系统设置允许 AppPorts 发送通知。".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button("打开系统通知设置".localized) {
                        MigrationNotificationService.openSystemNotificationSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
        .editorialCardStyle(padding: 14)
        .onAppear {
            notifications.refreshAuthorizationStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            notifications.refreshAuthorizationStatus()
        }
        .onChange(of: migrationNotificationsEnabled) { enabled in
            guard enabled else { return }
            Task { _ = await notifications.requestAuthorizationIfNeeded() }
        }
    }
}

// MARK: - 舞台 1：实时图标与程序坞预览

@MainActor
struct AppIconShowcaseStage: View {
    @ObservedObject private var appIconManager = AppIconManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseScale: CGFloat = 1.0
    @State private var pulseTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 12) {
            AppPortsBrandIconView()
                .frame(width: 68, height: 68)
                .scaleEffect(pulseScale)
                .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 5)

            // 模拟程序坞条：直观展示图标在运行期程序坞里的实际效果。
            HStack(spacing: 10) {
                dockPlaceholder(symbol: "folder")
                dockPlaceholder(symbol: "safari")

                VStack(spacing: 3) {
                    AppPortsBrandIconView()
                        .frame(width: 30, height: 30)
                        .scaleEffect(pulseScale)
                        .shadow(color: .black.opacity(0.16), radius: 3, x: 0, y: 1.5)
                    Circle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: 3.5, height: 3.5)
                }

                dockPlaceholder(symbol: "terminal")
                dockPlaceholder(symbol: "gearshape")
            }
            .padding(.horizontal, 14)
            .padding(.top, 7)
            .padding(.bottom, 5)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
            )
        }
        .accessibilityHidden(true)
        .onChange(of: appIconManager.selectedChoice) { _ in
            guard !reduceMotion else { return }
            pulseTask?.cancel()
            pulseTask = Task { @MainActor in
                withAnimation(.spring(response: 0.24, dampingFraction: 0.62)) {
                    pulseScale = 1.09
                }
                try? await Task.sleep(nanoseconds: 160_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                    pulseScale = 1.0
                }
            }
        }
        .onDisappear {
            pulseTask?.cancel()
            pulseTask = nil
        }
    }

    private func dockPlaceholder(symbol: String) -> some View {
        VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(width: 28, height: 28)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.65))
                }
            Color.clear.frame(width: 3.5, height: 3.5)
        }
    }
}

