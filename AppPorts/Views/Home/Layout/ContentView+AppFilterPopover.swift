import SwiftUI

/// 应用迁移页的多维筛选状态：同组内为「或 (OR)」，跨组间为「且 (AND)」。
struct AppListFilterState: Equatable, Sendable {
    enum LocalStatus: CaseIterable, Hashable, Sendable {
        case migrated, local, pendingMoveOut, abnormal

        var title: String {
            switch self {
            case .migrated: return "已迁出".localized
            case .local: return "本地".localized
            case .pendingMoveOut: return "待迁出".localized
            case .abnormal: return "异常".localized
            }
        }

        var icon: String {
            switch self {
            case .migrated: return "link"
            case .local: return "house"
            case .pendingMoveOut: return "arrow.up.right.circle"
            case .abnormal: return "exclamationmark.triangle"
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

    enum ExternalStatus: CaseIterable, Hashable, Sendable {
        case normalLink, abnormal

        var title: String {
            switch self {
            case .normalLink: return "正常链接".localized
            case .abnormal: return "异常".localized
            }
        }

        var icon: String {
            switch self {
            case .normalLink: return "link"
            case .abnormal: return "exclamationmark.triangle"
            }
        }

        func matches(_ app: AppItem) -> Bool {
            switch self {
            case .normalLink: return app.status == AppStatus.linked
            case .abnormal: return app.status != AppStatus.linked
            }
        }
    }

    enum RunningBadge: CaseIterable, Hashable, Sendable {
        case running

        var title: String { "运行中".localized }
        var icon: String { "play.circle" }

        func matches(_ layout: AppBadgeLayout) -> Bool {
            layout.status.contains { $0.text == "运行中" }
        }
    }

    enum UpdateBadge: CaseIterable, Hashable, Sendable {
        case supported, unsupported, versionLocked, inAppUpdatable, localOnly

        var isConditional: Bool { self == .inAppUpdatable || self == .localOnly }

        var title: String {
            switch self {
            case .supported: return "支持自更新".localized
            case .unsupported: return "不支持自更新".localized
            case .versionLocked: return "已固定版本".localized
            case .inAppUpdatable: return "可应用内更新".localized
            case .localOnly: return "仅限本机".localized
            }
        }

        var icon: String {
            switch self {
            case .supported: return "arrow.triangle.2.circlepath"
            case .unsupported: return "minus.circle"
            case .versionLocked: return "lock"
            case .inAppUpdatable: return "lock.open"
            case .localOnly: return "house"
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

    enum TypeBadge: CaseIterable, Hashable, Sendable {
        case appStore, system, iosApp

        var title: String {
            switch self {
            case .appStore: return "商店".localized
            case .system: return "系统".localized
            case .iosApp: return "iOS 应用".localized
            }
        }

        var icon: String {
            switch self {
            case .appStore: return "applelogo"
            case .system: return "lock"
            case .iosApp: return "iphone"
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

    enum SignatureBadge: CaseIterable, Hashable, Sendable {
        case needsRepair, checkPending, locallySigned

        var title: String {
            switch self {
            case .needsRepair: return "签名需修复".localized
            case .checkPending: return "签名待检查".localized
            case .locallySigned: return "已本地签名".localized
            }
        }

        var icon: String {
            switch self {
            case .needsRepair: return "exclamationmark.triangle"
            case .checkPending: return "questionmark.circle"
            case .locallySigned: return "checkmark.seal"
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
        if !runningBadges.isEmpty && !runningBadges.contains(where: { $0.matches(layout) }) { return false }
        if !updateBadges.isEmpty && !updateBadges.contains(where: { $0.matches(layout) }) { return false }
        if !typeBadges.isEmpty && !typeBadges.contains(where: { $0.matches(layout) }) { return false }
        if !signatureBadges.isEmpty && !signatureBadges.contains(where: { $0.matches(layout) }) { return false }
        return true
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
            for option in AppListFilterState.LocalStatus.allCases where option.matches(app) {
                localStatuses[option, default: 0] += 1
            }
            for option in AppListFilterState.ExternalStatus.allCases where option.matches(app) {
                externalStatuses[option, default: 0] += 1
            }
            let layout = AppListFilterState.badgeLayout(
                for: app,
                isPendingPreview: pendingIDs.contains(app.id),
                updateContext: updateContext
            )
            for option in AppListFilterState.RunningBadge.allCases where option.matches(layout) {
                runningBadges[option, default: 0] += 1
            }
            for option in AppListFilterState.UpdateBadge.allCases where option.matches(layout) {
                updateBadges[option, default: 0] += 1
            }
            for option in AppListFilterState.TypeBadge.allCases where option.matches(layout) {
                typeBadges[option, default: 0] += 1
            }
            for option in AppListFilterState.SignatureBadge.allCases where option.matches(layout) {
                signatureBadges[option, default: 0] += 1
            }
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

    private var hasClearableFilters: Bool {
        filterState.hasAnyFilterAtAll || localAppFilter != .all
    }

    var body: some View {
        let counts = AppListFilterCounts(apps: baseApps, pendingIDs: pendingIDs, updateContext: updateContext)
        let visibleUpdateOptions = AppListFilterState.UpdateBadge.allCases.filter {
            !$0.isConditional || (counts.updateBadges[$0] ?? 0) > 0 || filterState.updateBadges.contains($0)
        }

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("筛选应用".localized)
                    .font(AppTypography.cardTitle)
                Spacer()
                if hasClearableFilters {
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
                        filterSection(
                            title: "迁移状态".localized,
                            options: AppListFilterState.LocalStatus.allCases,
                            selection: $filterState.localStatuses,
                            titleFor: \.title,
                            iconFor: \.icon,
                            countFor: { counts.localStatuses[$0] ?? 0 }
                        )
                    } else {
                        filterSection(
                            title: "链接状态".localized,
                            options: AppListFilterState.ExternalStatus.allCases,
                            selection: $filterState.externalStatuses,
                            titleFor: \.title,
                            iconFor: \.icon,
                            countFor: { counts.externalStatuses[$0] ?? 0 }
                        )
                    }

                    filterSection(
                        title: "运行状态".localized,
                        options: AppListFilterState.RunningBadge.allCases,
                        selection: $filterState.runningBadges,
                        titleFor: \.title,
                        iconFor: \.icon,
                        countFor: { counts.runningBadges[$0] ?? 0 }
                    )

                    filterSection(
                        title: "更新能力".localized,
                        options: visibleUpdateOptions,
                        selection: $filterState.updateBadges,
                        titleFor: \.title,
                        iconFor: \.icon,
                        countFor: { counts.updateBadges[$0] ?? 0 }
                    )

                    filterSection(
                        title: "应用类型".localized,
                        options: AppListFilterState.TypeBadge.allCases,
                        selection: $filterState.typeBadges,
                        titleFor: \.title,
                        iconFor: \.icon,
                        countFor: { counts.typeBadges[$0] ?? 0 }
                    )

                    filterSection(
                        title: "签名状态".localized,
                        options: AppListFilterState.SignatureBadge.allCases,
                        selection: $filterState.signatureBadges,
                        titleFor: \.title,
                        iconFor: \.icon,
                        countFor: { counts.signatureBadges[$0] ?? 0 }
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 420)
        }
        .padding(16)
        .frame(width: 340)
    }

    @ViewBuilder
    private func filterSection<Option: Hashable>(
        title: String,
        options: [Option],
        selection: Binding<Set<Option>>,
        titleFor: (Option) -> String,
        iconFor: (Option) -> String,
        countFor: (Option) -> Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(AppTypography.captionSemibold)
                .foregroundColor(.secondary)
            BadgeFlowLayout(spacing: 6) {
                ForEach(options, id: \.self) { option in
                    let isSelected = selection.wrappedValue.contains(option)
                    FilterBadgeChip(
                        icon: iconFor(option),
                        title: titleFor(option),
                        count: countFor(option),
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
        if isSelected {
            return Color.accentColor.opacity(isHovered ? 0.18 : 0.12)
        }
        if colorScheme == .dark {
            return Color.white.opacity(isHovered ? 0.10 : 0.06)
        }
        return Color.primary.opacity(isHovered ? 0.07 : 0.04)
    }

    private var borderColor: Color {
        if isSelected {
            return Color.accentColor.opacity(0.35)
        }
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
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 1)
            )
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
