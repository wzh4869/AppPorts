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

    /// 侧栏页面切换按钮。
    struct TabButton: View {
        let title: String
        var systemImage: String? = nil
        let isSelected: Bool
        var badgeCount: Int = 0
        var needsAttention: Bool = false
        let action: () -> Void

        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button(action: action) {
                HStack(spacing: 8) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(AppIconMetrics.sidebar)
                            .frame(width: 18)
                    }
                    Text(title)
                        .font(isSelected ? .system(size: 13, weight: .semibold) : AppTypography.rowTitle)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if needsAttention {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(AppTypography.secondary)
                            .foregroundStyle(AppPalette.warning)
                            .accessibilityLabel("需要处理".localized)
                            .help("需要处理".localized)
                    }
                    if badgeCount > 0 {
                        Text(badgeCount, format: .number)
                            .font(AppTypography.captionSemibold)
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.accentColor, in: Capsule())
                    }
                }
                .foregroundColor(isSelected ? .accentColor : .secondary)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                    } else {
                        RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous)
                            .fill(isHovered ? Color.primary.opacity(0.045) : .clear)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: AppMetrics.rowCornerRadius, style: .continuous))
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
        let action: () -> Void
        @ViewBuilder let label: () -> Label
        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                label()
                    .frame(width: AppMetrics.toolbarControlHeight, height: AppMetrics.toolbarControlHeight)
                    .background(
                        RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous)
                            .fill(!isDisabled && isHovered ? Color.primary.opacity(0.07) : .clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: AppMetrics.controlCornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .foregroundColor(isDisabled ? .secondary.opacity(0.45) : (isHovered ? .primary : .secondary))
            .disabled(isDisabled)
            .onHover { isHovered = $0 }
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
        let localApps: [AppItem]
        let localPreview: [AppItem]
        let localPendingIDs: Set<String>
        let localIsScanning: Bool
        let externalApps: [AppItem]
        let externalPreview: [AppItem]
        let externalPendingIDs: Set<String>
        let externalIsScanning: Bool
        let selectedLocalApps: Set<String>
        let selectedExternalApps: Set<String>
        let searchText: String
        let appConnectionFilter: AppConnectionFilter
        let localAppFilter: LocalAppFilter
        let localAppSort: AppListSort
        let externalAppSort: AppListSort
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
            if selectedAppsData.contains(where: { $0.status == AppStatus.linked }) { return "已链接".localized }
            return "迁移到外部".localized
        }

        if validApps.count == 1 {
            return "迁移到外部".localized
        }

        return "迁移 %lld 个应用".localizedFormat(Int64(validApps.count))
    }
}
