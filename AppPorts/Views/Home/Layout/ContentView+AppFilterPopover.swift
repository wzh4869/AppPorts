import SwiftUI

protocol AppListFilterOption: CaseIterable, Hashable, Sendable {
    var presentation: (title: String, icon: String) { get }
}

/// 应用迁移页的多维筛选状态：同组内为「或 (OR)」，跨组间为「且 (AND)」。
struct AppListFilterState: Equatable, Sendable {
    enum LocalStatus: AppListFilterOption {
        case migrated, local, pendingMoveOut, abnormal

        var presentation: (title: String, icon: String) {
            switch self {
            case .migrated: return ("已迁出".localized, "link")
            case .local: return ("本地".localized, "house")
            case .pendingMoveOut: return ("待迁出".localized, "arrow.up.right.circle")
            case .abnormal: return ("异常".localized, "exclamationmark.triangle")
            }
        }

        func matches(_ app: AppItem) -> Bool {
            switch self {
            case .migrated: return app.status == AppStatus.linked
            case .local: return app.status == AppStatus.local
            case .pendingMoveOut: return app.status == AppStatus.pendingMoveOut
            case .abnormal: return app.status == AppStatus.orphanedLink
            }
        }
    }

    enum ExternalStatus: AppListFilterOption {
        case normalLink, abnormal

        var presentation: (title: String, icon: String) {
            switch self {
            case .normalLink: return ("正常链接".localized, "link")
            case .abnormal: return ("异常".localized, "exclamationmark.triangle")
            }
        }

        func matches(_ app: AppItem) -> Bool {
            switch self {
            case .normalLink: return app.status == AppStatus.linked
            case .abnormal: return app.status != AppStatus.linked
            }
        }
    }

    enum RunningBadge: AppListFilterOption {
        case running
        var presentation: (title: String, icon: String) { ("运行中".localized, "play.circle") }
        func matches(_ layout: AppBadgeLayout) -> Bool {
            layout.status.contains { $0.text == "运行中" }
        }
    }

    enum UpdateBadge: AppListFilterOption {
        case supported, unsupported, versionLocked, inAppUpdatable, localOnly

        var isConditional: Bool { self == .inAppUpdatable || self == .localOnly }

        var presentation: (title: String, icon: String) {
            switch self {
            case .supported: return ("支持自更新".localized, "arrow.triangle.2.circlepath")
            case .unsupported: return ("不支持自更新".localized, "minus.circle")
            case .versionLocked: return ("已固定版本".localized, "lock")
            case .inAppUpdatable: return ("可应用内更新".localized, "lock.open")
            case .localOnly: return ("仅限本机".localized, "house")
            }
        }

        func matches(_ layout: AppBadgeLayout) -> Bool {
            switch self {
            case .supported: return layout.update?.text == "可用"
            case .unsupported: return layout.update?.text == "未知" || layout.update?.text == "检测中"
            case .versionLocked: return layout.status.contains { $0.text == "锁定迁移" }
            case .inAppUpdatable: return layout.status.contains { $0.text == "非锁定迁移" }
            case .localOnly: return layout.update?.text == "自有"
            }
        }
    }

    enum TypeBadge: AppListFilterOption {
        case appStore, system, iosApp

        var presentation: (title: String, icon: String) {
            switch self {
            case .appStore: return ("商店".localized, "applelogo")
            case .system: return ("系统".localized, "lock")
            case .iosApp: return ("iOS 应用".localized, "iphone")
            }
        }

        func matches(_ layout: AppBadgeLayout) -> Bool {
            switch self {
            case .appStore: return layout.status.contains { $0.text == "商店" }
            case .system: return layout.status.contains { $0.text == "系统" }
            case .iosApp: return layout.status.contains { $0.text == "非原生" }
            }
        }
    }

    enum SignatureBadge: AppListFilterOption {
        case needsRepair, checkPending, locallySigned

        var presentation: (title: String, icon: String) {
            switch self {
            case .needsRepair: return ("签名需修复".localized, "exclamationmark.triangle")
            case .checkPending: return ("签名待检查".localized, "questionmark.circle")
            case .locallySigned: return ("已本地签名".localized, "checkmark.seal")
            }
        }

        func matches(_ layout: AppBadgeLayout) -> Bool {
            switch self {
            case .needsRepair: return layout.signature?.text == "签名已替换"
            case .checkPending: return layout.signature?.text == "签名待检查"
            case .locallySigned: return layout.signature?.text == "已重签名"
            }
        }
    }

    var localStatuses: Set<LocalStatus> = []
    var externalStatuses: Set<ExternalStatus> = []
    var runningBadges: Set<RunningBadge> = []
    var updateBadges: Set<UpdateBadge> = []
    var typeBadges: Set<TypeBadge> = []
    var signatureBadges: Set<SignatureBadge> = []

    var hasAnyBadgeFilter: Bool {
        !runningBadges.isEmpty || !updateBadges.isEmpty || !typeBadges.isEmpty || !signatureBadges.isEmpty
    }

    var hasAnyFilterAtAll: Bool {
        !localStatuses.isEmpty || !externalStatuses.isEmpty || hasAnyBadgeFilter
    }

    func activeCount(for pane: ContentView.AppsPaneMode) -> Int {
        let statusCount = pane == .local ? localStatuses.count : externalStatuses.count
        return statusCount + runningBadges.count + updateBadges.count + typeBadges.count + signatureBadges.count
    }

    mutating func clearAll() {
        localStatuses.removeAll()
        externalStatuses.removeAll()
        runningBadges.removeAll()
        updateBadges.removeAll()
        typeBadges.removeAll()
        signatureBadges.removeAll()
    }

    static func badgeLayout(
        for app: AppItem,
        isPendingPreview: Bool,
        updateContext: UpdateRecommendationContext
    ) -> AppBadgeLayout {
        isPendingPreview
            ? AppBadgeLayout(previewing: app, context: updateContext)
            : AppBadgeLayout(app: app, context: updateContext)
    }

    func matches(
        _ app: AppItem,
        pane: ContentView.AppsPaneMode,
        isPendingPreview: Bool,
        updateContext: UpdateRecommendationContext
    ) -> Bool {
        switch pane {
        case .local:
            if !localStatuses.isEmpty && !localStatuses.contains(where: { $0.matches(app) }) { return false }
        case .external:
            if !externalStatuses.isEmpty && !externalStatuses.contains(where: { $0.matches(app) }) { return false }
        }
        guard hasAnyBadgeFilter else { return true }

        let layout = Self.badgeLayout(for: app, isPendingPreview: isPendingPreview, updateContext: updateContext)
        return (runningBadges.isEmpty || runningBadges.contains { $0.matches(layout) })
            && (updateBadges.isEmpty || updateBadges.contains { $0.matches(layout) })
            && (typeBadges.isEmpty || typeBadges.contains { $0.matches(layout) })
            && (signatureBadges.isEmpty || signatureBadges.contains { $0.matches(layout) })
    }
}

/// 单次扫描计算当前页各状态及徽章选项的匹配计数，供筛选浮层实时展示。
struct AppListFilterCounts {
    private(set) var localStatuses: [AppListFilterState.LocalStatus: Int] = [:]
    private(set) var externalStatuses: [AppListFilterState.ExternalStatus: Int] = [:]
    private(set) var runningBadges: [AppListFilterState.RunningBadge: Int] = [:]
    private(set) var updateBadges: [AppListFilterState.UpdateBadge: Int] = [:]
    private(set) var typeBadges: [AppListFilterState.TypeBadge: Int] = [:]
    private(set) var signatureBadges: [AppListFilterState.SignatureBadge: Int] = [:]

    init(apps: [AppItem], pendingIDs: Set<String>, updateContext: UpdateRecommendationContext) {
        for app in apps {
            Self.tally(app, into: &localStatuses) { $0.matches($1) }
            Self.tally(app, into: &externalStatuses) { $0.matches($1) }
            let layout = AppListFilterState.badgeLayout(
                for: app,
                isPendingPreview: pendingIDs.contains(app.id),
                updateContext: updateContext
            )
            Self.tally(layout, into: &runningBadges) { $0.matches($1) }
            Self.tally(layout, into: &updateBadges) { $0.matches($1) }
            Self.tally(layout, into: &typeBadges) { $0.matches($1) }
            Self.tally(layout, into: &signatureBadges) { $0.matches($1) }
        }
    }

    private static func tally<Option: CaseIterable & Hashable, Input>(
        _ input: Input,
        into counts: inout [Option: Int],
        matches: (Option, Input) -> Bool
    ) {
        for option in Option.allCases where matches(option, input) {
            counts[option, default: 0] += 1
        }
    }
}

/// 应用迁移顶栏「筛选」按钮弹出的分组多选徽章浮层。
struct AppListFilterPopover: View {
    let pane: ContentView.AppsPaneMode
    let baseApps: [AppItem]
    let pendingIDs: Set<String>
    let updateContext: UpdateRecommendationContext
    @Binding var filterState: AppListFilterState
    @Binding var localAppFilter: ContentView.LocalAppFilter

    var body: some View {
        let counts = AppListFilterCounts(apps: baseApps, pendingIDs: pendingIDs, updateContext: updateContext)
        let visibleUpdateOptions = AppListFilterState.UpdateBadge.allCases.filter {
            !$0.isConditional || (counts.updateBadges[$0] ?? 0) > 0 || filterState.updateBadges.contains($0)
        }

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("筛选应用".localized).font(AppTypography.cardTitle)
                Spacer()
                if filterState.hasAnyFilterAtAll || localAppFilter != .all {
                    Button("清除筛选".localized) {
                        filterState.clearAll()
                        localAppFilter = .all
                    }
                    .buttonStyle(.link)
                    .font(AppTypography.meta)
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if pane == .local {
                        filterSection("迁移状态".localized, options: AppListFilterState.LocalStatus.allCases,
                                      selection: $filterState.localStatuses, counts: counts.localStatuses)
                    } else {
                        filterSection("链接状态".localized, options: AppListFilterState.ExternalStatus.allCases,
                                      selection: $filterState.externalStatuses, counts: counts.externalStatuses)
                    }
                    filterSection("运行状态".localized, options: AppListFilterState.RunningBadge.allCases,
                                  selection: $filterState.runningBadges, counts: counts.runningBadges)
                    filterSection("更新能力".localized, options: visibleUpdateOptions,
                                  selection: $filterState.updateBadges, counts: counts.updateBadges)
                    filterSection("应用类型".localized, options: AppListFilterState.TypeBadge.allCases,
                                  selection: $filterState.typeBadges, counts: counts.typeBadges)
                    filterSection("签名状态".localized, options: AppListFilterState.SignatureBadge.allCases,
                                  selection: $filterState.signatureBadges, counts: counts.signatureBadges)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 420)
        }
        .padding(16)
        .frame(width: 340)
    }

    private func filterSection<Option: AppListFilterOption>(
        _ title: String,
        options: [Option],
        selection: Binding<Set<Option>>,
        counts: [Option: Int]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(AppTypography.captionSemibold)
                .foregroundColor(.secondary)
            if #available(macOS 13.0, *) {
                BadgeFlowLayout(spacing: 6) {
                    filterChips(options: options, selection: selection, counts: counts)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    filterChips(options: options, selection: selection, counts: counts)
                }
            }
        }
    }

    @ViewBuilder
    private func filterChips<Option: AppListFilterOption>(
        options: [Option],
        selection: Binding<Set<Option>>,
        counts: [Option: Int]
    ) -> some View {
        ForEach(options, id: \.self) { option in
            let isSelected = selection.wrappedValue.contains(option)
            let info = option.presentation
            FilterBadgeChip(
                icon: info.icon,
                title: info.title,
                count: counts[option] ?? 0,
                isSelected: isSelected
            ) {
                if isSelected {
                    selection.wrappedValue.remove(option)
                } else {
                    selection.wrappedValue.insert(option)
                }
            }
        }
    }
}

private struct FilterBadgeChip: View {
    let icon: String
    let title: String
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var foregroundColor: Color {
        if isSelected { return .accentColor }
        if isHovered { return .primary }
        return count == 0 ? .secondary.opacity(0.6) : .secondary
    }

    private var backgroundColor: Color {
        if isSelected { return Color.accentColor.opacity(isHovered ? 0.18 : 0.12) }
        if colorScheme == .dark { return Color.white.opacity(isHovered ? 0.10 : 0.06) }
        return Color.primary.opacity(isHovered ? 0.07 : 0.04)
    }

    private var borderColor: Color {
        if isSelected { return Color.accentColor.opacity(0.35) }
        return Color.primary.opacity(isHovered ? 0.20 : 0.12)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isSelected ? "checkmark" : icon)
                    .font(AppIconMetrics.badge)
                    .frame(width: 11, height: 11)
                Text(title)
                    .font(AppTypography.metaMedium)
                    .lineLimit(1)
                Text("\(count)")
                    .font(AppTypography.caption)
                    .monospacedDigit()
                    .opacity(0.75)
            }
            .foregroundColor(foregroundColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(backgroundColor)
            .overlay(Capsule().strokeBorder(borderColor, lineWidth: 1))
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityValue("\(count)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
