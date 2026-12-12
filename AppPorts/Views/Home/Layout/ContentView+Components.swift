import SwiftUI
import AppKit

extension ContentView {
    struct RowSeparatorVisibility: ViewModifier {
        @ViewBuilder
        func body(content: Content) -> some View {
            if #available(macOS 13.0, *) {
                content.listRowSeparator(.hidden)
            } else {
                content
            }
        }
    }

    struct TransparentListBackground: ViewModifier {
        @ViewBuilder
        func body(content: Content) -> some View {
            if #available(macOS 13.0, *) {
                content.scrollContentBackground(.hidden)
            } else {
                content
            }
        }
    }

    struct EmptyStateView: View {
        let icon: String
        let text: String

        var body: some View {
            AppEmptyStateView(icon: icon, title: text)
        }
    }

    struct HeaderView: View {
        let title: String
        var subtitle: String = ""
        let icon: String
        var tint: Color = .accentColor
        var actionButtonText: String? = nil
        var onAction: (() -> Void)? = nil
        var onRefresh: (() -> Void)? = nil
        var accessory: AnyView? = nil

        var body: some View {
            AppPaneHeader(
                title: title,
                subtitle: subtitle,
                icon: icon,
                onRefresh: onRefresh,
                accessory: accessory
            )
        }
    }

    enum SidebarNavID: Hashable {
        case overview
        case apps
        case appDirs
        case toolDirs
        case customDirs
        case tasks
    }

    struct SidebarNavFramesKey: PreferenceKey {
        static var defaultValue: [SidebarNavID: CGRect] = [:]

        static func reduce(value: inout [SidebarNavID: CGRect], nextValue: () -> [SidebarNavID: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
        }
    }

    /// 承载侧栏五大主导航与任务中心的共享液态玻璃滑动轨道。
    struct SidebarNavigationTrack<Content: View>: View {
        let activeID: SidebarNavID?
        @ViewBuilder let content: (_ hasMeasuredActiveFrame: Bool, _ coordinateSpaceName: String) -> Content

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var frames: [SidebarNavID: CGRect] = [:]
        @State private var dropletEnergy: CGFloat = 0
        @State private var settleTask: Task<Void, Never>?
        @State private var coordinateSpaceName = "SidebarNavTrack-\(UUID().uuidString)"

        var body: some View {
            let activeRect = activeID.flatMap { frames[$0] }

            content(activeRect != nil, coordinateSpaceName)
                .background(alignment: .topLeading) {
                    if let rect = activeRect {
                        let energy = reduceMotion ? 0 : dropletEnergy
                        AppLiquidGlassSlidingThumb(
                            style: .sidebarNavigation,
                            cornerRadius: 9,
                            dropletEnergy: energy
                        )
                        .frame(width: rect.width, height: rect.height)
                        .scaleEffect(
                            x: 1.0 + 0.016 * energy,
                            y: 1.0 + 0.05 * energy
                        )
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                    }
                }
                .coordinateSpace(name: coordinateSpaceName)
                .onPreferenceChange(SidebarNavFramesKey.self) { updated in
                    frames = updated
                }
                .onChange(of: activeID) { newValue in
                    guard newValue != nil, !reduceMotion else {
                        dropletEnergy = 0
                        return
                    }
                    settleTask?.cancel()
                    withAnimation(AppMotion.liquidDroplet) {
                        dropletEnergy = 0.9
                    }
                    settleTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 185_000_000)
                        guard !Task.isCancelled else { return }
                        withAnimation(AppMotion.liquidSlide) {
                            dropletEnergy = 0
                        }
                    }
                }
                .onDisappear {
                    settleTask?.cancel()
                    settleTask = nil
                }
        }
    }

    /// 侧栏页面切换按钮（支持共享液态玻璃滑块连续移动动画）。
    struct TabButton: View {
        var navID: SidebarNavID? = nil
        var coordinateSpaceName: String? = nil
        var showsFallbackSelectedBackground: Bool = true
        let title: String
        var systemImage: String? = nil
        let isSelected: Bool
        var badgeCount: Int = 0
        var needsAttention: Bool = false
        let action: () -> Void

        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.appGlassTheme) private var glassTheme
        @Environment(\.appVisualStyle) private var visualStyle

        var body: some View {
            Button {
                if reduceMotion {
                    action()
                } else {
                    withAnimation(AppMotion.liquidSlide) {
                        action()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(AppIconMetrics.sidebar)
                            .foregroundColor(isSelected ? glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle) : (isHovered ? .primary : .secondary))
                            .frame(width: 18)
                    }
                    Text(title)
                        .font(isSelected ? AppTypography.cardTitle : AppTypography.rowTitle)
                        .foregroundColor(isSelected ? .primary : (isHovered ? .primary.opacity(0.88) : .secondary))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if needsAttention {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(AppIconMetrics.action)
                            .foregroundStyle(AppPalette.danger)
                            .accessibilityLabel("需要处理".localized)
                            .help("需要处理".localized)
                    }
                    if badgeCount > 0 {
                        Text(badgeCount, format: .number)
                            .font(AppTypography.captionSemibold)
                            .monospacedDigit()
                            .foregroundStyle(glassTheme.solidAccentForeground(for: colorScheme))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle), in: Capsule())
                    }
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: 33)
                .background {
                    if isSelected && showsFallbackSelectedBackground {
                        AppLiquidGlassSlidingThumb(style: .sidebarNavigation, cornerRadius: 9, dropletEnergy: 0)
                    } else if !isSelected && isHovered {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    }
                }
                .background {
                    if let navID, let coordinateSpaceName {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: SidebarNavFramesKey.self,
                                value: [navID: proxy.frame(in: .named(coordinateSpaceName))]
                            )
                        }
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : AppMotion.interaction, value: isHovered)
        }
    }

    struct ToolbarIconButton<Label: View>: View {
        let help: String
        let accessibilityLabel: String
        let isDisabled: Bool
        var usesLiquidGlass: Bool = false
        let action: () -> Void
        @ViewBuilder let label: () -> Label
        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button(action: action) {
                if usesLiquidGlass {
                    label()
                        .frame(width: AppMetrics.toolbarControlHeight, height: AppMetrics.toolbarControlHeight)
                        .appLiquidGlassCapsule(
                            interactive: true,
                            isHovered: !isDisabled && isHovered,
                            isEnabled: !isDisabled
                        )
                        .contentShape(Capsule())
                } else {
                    label()
                        .frame(width: AppMetrics.toolbarControlHeight, height: AppMetrics.toolbarControlHeight)
                        .background(
                            RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                                .fill(!isDisabled && isHovered ? Color.primary.opacity(0.07) : .clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
                }
            }
            .buttonStyle(AppPressButtonStyle())
            .foregroundColor(isDisabled ? .secondary.opacity(0.45) : (isHovered ? .primary : .secondary))
            .disabled(isDisabled)
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : AppMotion.interaction, value: isHovered)
            .help(help)
            .accessibilityLabel(accessibilityLabel)
        }
    }

    struct ActiveJobSignature: Equatable {
        let id: UUID
        let status: MigrationJob.Status
        let badgeStatus: String
    }

    struct AppsPageRenderKey: Equatable {
        let selectedAppsPane: AppsPaneMode
        let apps: [AppItem]
        let preview: [AppItem]
        let pendingIDs: Set<String>
        let isScanning: Bool
        let selectedApps: Set<String>
        let searchText: String
        let appFilterState: AppListFilterState
        let localAppFilter: LocalAppFilter
        let appSort: AppListSort
        let externalDriveURL: URL?
        let customLocalScanPaths: [String]
        let activeJobSignatures: [ActiveJobSignature]
        let isBusy: Bool
        let blocksInteraction: Bool
        let guardianEnabled: Bool
        let guardianReady: Bool
        let appStoreInstallState: AppStoreExternalInstallSettings.State
        let localeIdentifier: String
    }

    struct EquatableAppsPage<Content: View>: View, Equatable {
        let key: AppsPageRenderKey
        let content: () -> Content

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.key == rhs.key
        }

        var body: some View {
            content()
        }
    }

    // MARK: - 逻辑函数

    func activeJob(for app: AppItem) -> MigrationJob? {
        migrationTasks.activeJob(overlappingAllPaths: [app.path, app.displayURL], includeObserved: true)
    }

    var localMoveSelection: [AppItem] {
        localApps.filter { selectedLocalApps.contains($0.id) }
    }

    func getMoveButtonTitle() -> String {
        if localMoveSelection.contains(where: { $0.bodyMigrationPolicy == .localOnly }) { return "迁移到外部".localized }
        let validApps = selectedLocalApps.compactMap { id in
            localApps.first { $0.id == id }
        }.filter { !$0.isSystemApp && !$0.isRunning && $0.status != AppStatus.linked && activeJob(for: $0) == nil }

        if selectedLocalApps.isEmpty {
            return "迁移到外部".localized
        }

        if validApps.isEmpty {
            let selectedAppsData = selectedLocalApps.compactMap { id in localApps.first { $0.id == id } }
            if selectedAppsData.contains(where: { activeJob(for: $0) != nil }) { return "查看进度".localized }
            if selectedAppsData.contains(where: { $0.isSystemApp }) { return "含系统应用".localized }
            if selectedAppsData.contains(where: { $0.isRunning }) { return "含运行中应用".localized }
            if selectedAppsData.contains(where: { $0.status == AppStatus.linked }) { return "已迁出".localized }
            return "迁移到外部".localized
        }

        if validApps.count == 1 {
            return "迁移到外部".localized
        }

        return "迁移 %lld 个应用".localizedFormat(Int64(validApps.count))
    }
}
