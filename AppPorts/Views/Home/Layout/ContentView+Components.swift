import SwiftUI
import AppKit

extension ContentView {
    struct HeaderView: View {
        let title: String
        let subtitle: String // subtitle 可能是路径，也可能是 "未选择"
        let icon: String
        var iconColumnWidth: CGFloat = 32
        var appCount: Int? = nil
        var sizeSummary: String? = nil
        var tint: Color = .accentColor
        var actionButtonText: String? = nil
        var onAction: (() -> Void)? = nil
        var onRefresh: (() -> Void)? = nil
        var isRefreshing = false
        var accessory: AnyView? = nil
        
        var body: some View {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tint.opacity(0.11))
                    .frame(width: 34, height: 34)
                    .overlay(
                        Image(systemName: icon)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(tint)
                    )
                    .frame(width: iconColumnWidth, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .layoutPriority(1)
                        Spacer(minLength: 8)

                        HStack(spacing: 8) {
                            if let btnText = actionButtonText, let action = onAction {
                                Button(action: action) {
                                    Text(btnText)
                                        .font(.system(size: btnText == "＋" ? 17 : 13, weight: .medium))
                                        .foregroundColor(.accentColor)
                                        .padding(.horizontal, 6)
                                        .frame(minWidth: 28, minHeight: 28)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(AppPressButtonStyle())
                            }

                            if let accessory {
                                accessory
                            }

                            if let onRefresh {
                                Button(action: onRefresh) {
                                    Group {
                                        if isRefreshing {
                                            ProgressView()
                                                .controlSize(.small)
                                        } else {
                                            Image(systemName: "arrow.clockwise")
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(AppPressButtonStyle())
                                .disabled(isRefreshing)
                                .accessibilityLabel(isRefreshing ? "正在扫描...".localized : "刷新列表".localized)
                                .help(isRefreshing ? "正在扫描...".localized : "刷新列表".localized)
                            }
                        }
                        .fixedSize()
                    }
                    .frame(height: 28)

                    HStack(spacing: 6) {
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(subtitle)
                        }
                        if let appCount {
                            if !subtitle.isEmpty { Text(verbatim: "·") }
                            Text("%lld 个应用".localizedFormat(Int64(appCount)))
                                .fixedSize()
                        }
                        if let sizeSummary, !sizeSummary.isEmpty {
                            if !subtitle.isEmpty || appCount != nil { Text(verbatim: "·") }
                            Text(sizeSummary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(sizeSummary)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.primary.opacity(0.65))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // 与列表行图标对齐：系统外边距 8 + 行 inset 4 + 行内边距 12。
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .frame(height: 54)
            .padding(.horizontal, 12)
            .padding(.bottom, 2)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
    
    struct ActionFooter: View {
        let title: String
        let icon: String
        let isEnabled: Bool
        var columnTrailingInset: CGFloat? = nil
        let action: () -> Void

        var body: some View {
                Button(action: action) {
                    HStack(spacing: 6) {
                        Text(title)
                        Image(systemName: icon)
                    }
                    .frame(minWidth: 112, minHeight: 22)
                }
                .buttonStyle(AppListPrimaryButtonStyle())
                .disabled(!isEnabled)

            .modifier(AppListFooterStyle(columnTrailingInset: columnTrailingInset))
        }
    }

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
            VStack(spacing: 10) {
                Image(systemName: icon)
                .font(.largeTitle)
                .foregroundColor(.secondary.opacity(0.3))

                Text(text)
                .foregroundColor(.secondary.opacity(0.7))
            }
            .accessibilityElement(children: .combine)
        }
    }


    /// 侧栏页面导航项。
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
            Button(action: action, label: buttonLabel)
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : AppMotion.interaction, value: isHovered)
        }

        private func buttonLabel() -> some View {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 20)
                }
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if needsAttention {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(Color.orange)
                        .accessibilityLabel("需要处理".localized)
                        .help("需要处理".localized)
                }
                if badgeCount > 0 {
                    Text(badgeCount, format: .number)
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor, in: Capsule())
                }
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(backgroundFillColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }

        private var backgroundFillColor: Color {
            if isSelected {
                Color.accentColor.opacity(0.12)
            } else if isHovered {
                Color.primary.opacity(0.04)
            } else {
                .clear
            }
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
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(!isDisabled && isHovered ? Color.primary.opacity(0.08) : .clear)
                    )
                    .contentShape(Circle())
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
        let appDataSizes: [String: AppDataRowSizeSummary]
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
        // 获取所有选中且可迁移的应用
        let validApps = selectedLocalApps.compactMap { id in
            localApps.first { $0.id == id }
        }.filter { !$0.isSystemApp && !$0.isRunning && $0.status != AppStatus.linked && activeJob(for: $0) == nil }
        
        if selectedLocalApps.isEmpty {
            return "迁移到外部".localized
        }

        if validApps.isEmpty {
            // 检查是否全是不可迁移的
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
