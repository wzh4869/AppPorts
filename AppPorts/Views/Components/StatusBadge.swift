//
//  StatusBadge.swift
//  AppPorts
//
//  Created by shimoko.com on 2026/2/6.
//

import SwiftUI

/// 应用状态徽章视图（统一使用极简语义色盘与 `AppTagBadge`）
struct StatusBadge: View {
    let app: AppItem
    var onRepairSignature: ((AppItem) -> Void)? = nil
    var showsCachedBadges = false
    @Environment(\.updateRecommendation) private var updateContext
    @Environment(\.isEnabled) private var isEnabled

    private var presentation: AppBadgePresentation {
        AppBadgePresentation(app: app, updateContext: updateContext)
    }

    private func badgeInfoMessage(for badge: BadgeConfig) -> String? {
        switch badge.text {
        case "锁定迁移":
            return "此应用当前已固定版本，禁止应用内自动更新以防破坏外置盘文件。如需更新，请先通过 AppPorts 迁回本机后再更新。".localized
        case "非锁定迁移":
            return "此应用允许直接使用应用内更新。在设置中开启“应用更新守护”后，AppPorts 可在更新异常时协助恢复。".localized
        case "商店" where presentation.updateAvailability == .store && !app.willMigrateToStoreDirectory:
            return "此应用位于外部磁盘的 Applications 目录，由 macOS 原生管理（macOS 15.1+ 功能）。App Store 可直接在此目录进行增量更新，无需通过 AppPorts 迁回。".localized
        default:
            return nil
        }
    }

    private func readOnlyBadge(_ label: AppBadgeLayout.Label) -> some View {
        let parts = label.displayParts
        return AppTagBadge(
            icon: label.displayIcon,
            prefix: parts.prefix,
            text: parts.text,
            tone: label.tone
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label.accessibilityTitle)
    }

    var body: some View {
        Group {
            if #available(macOS 13.0, *) {
                BadgeFlowLayout(spacing: 5) { content }
            } else {
                VStack(alignment: .leading, spacing: 5) { content }
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var content: some View {
        if showsCachedBadges {
            let layout = AppBadgeLayout(previewing: app, context: updateContext)
            if app.cachedBadgeLayout != nil || app.hasVerifiedUpdateInspection {
                readOnlyBadges(layout)
            } else {
                readOnlyBadges(layout).hidden()
            }
        } else if !isEnabled {
            readOnlyBadges(AppBadgeLayout(app: app, context: updateContext))
        } else {
            badgeContent
        }
    }

    @ViewBuilder private func readOnlyBadges(_ layout: AppBadgeLayout) -> some View {
        if let update = layout.update { readOnlyBadge(update) }
        ForEach(layout.status.indices, id: \.self) { readOnlyBadge(layout.status[$0]) }
        if let signature = layout.signature { readOnlyBadge(signature) }
    }

    private var badgeContent: some View {
        let badges = presentation.badges
        return Group {
            if let updateBadge = badges.update {
                TappableBadge(badge: updateBadge, message: presentation.updateAvailability.explanation)
            }

            ForEach(badges.status) { badge in
                if badge.isTappable, let message = badgeInfoMessage(for: badge) {
                    TappableBadge(badge: badge, message: message)
                } else {
                    readOnlyBadge(badge.label)
                }
            }

            if let signature = presentation.signature {
                if signature.isTappable, let onRepairSignature {
                    TappableBadge(
                        badge: signature,
                        action: { onRepairSignature(app) },
                        actionHelp: app.signatureReplaced ? "查看修复步骤".localized : "检查签名".localized
                    )
                } else {
                    readOnlyBadge(signature.label)
                }
            }
        }
    }
}

/// 应用迁移独立「状态」列徽章，承载迁出/正常链接/异常及进行中任务状态，支持悬停说明与点击查看进度。
struct AppRowStatusBadge: View {
    let app: AppItem
    let pane: ContentView.AppsPaneMode
    var showsInteractive: Bool = true
    var activeTaskStatus: String? = nil
    var onViewTask: (() -> Void)? = nil

    var body: some View {
        let resolved = AppStatusColumnPresentation.resolve(
            app: app,
            pane: pane,
            activeTaskStatus: activeTaskStatus
        )
        if showsInteractive, resolved.triggersTaskDetail, let onViewTask {
            InteractiveTagBadge(
                icon: resolved.icon,
                prefix: nil,
                text: resolved.title,
                tone: resolved.tone,
                accessibilityTitle: resolved.title,
                action: onViewTask,
                actionHelp: "查看进度".localized
            )
        } else if showsInteractive, let explanation = resolved.explanation {
            InteractiveTagBadge(
                icon: resolved.icon,
                prefix: nil,
                text: resolved.title,
                tone: resolved.tone,
                accessibilityTitle: resolved.title,
                message: explanation
            )
        } else {
            AppTagBadge(
                icon: resolved.icon,
                text: resolved.title,
                tone: resolved.tone
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(resolved.title)
        }
    }
}

private struct TappableBadge: View {
    let badge: BadgeConfig
    var message: String? = nil
    var action: (() -> Void)? = nil
    var actionHelp: String = "查看修复步骤".localized

    @ViewBuilder
    var body: some View {
        let label = badge.label
        let parts = label.displayParts
        if message != nil || action != nil {
            InteractiveTagBadge(
                icon: label.displayIcon,
                prefix: parts.prefix,
                text: parts.text,
                tone: label.tone,
                accessibilityTitle: label.accessibilityTitle,
                message: message,
                action: action,
                actionHelp: actionHelp
            )
        } else {
            AppTagBadge(
                icon: label.displayIcon,
                prefix: parts.prefix,
                text: parts.text,
                tone: label.tone
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label.accessibilityTitle)
        }
    }
}

private struct InteractiveTagBadge: View {
    let icon: String?
    let prefix: String?
    let text: String
    let tone: AppSemanticTone
    let accessibilityTitle: String
    var message: String? = nil
    var action: (() -> Void)? = nil
    var actionHelp: String = "查看修复步骤".localized
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isPageActive) private var isPageActive
    @State private var isPresented = false
    @State private var hoverPreview = false
    @State private var overBadge = false
    @State private var overMessage = false
    @State private var pendingHover: Task<Void, Never>?

    var body: some View {
        Button {
            pendingHover?.cancel()
            activate(onHover: false)
        } label: {
            AppTagBadge(
                icon: icon,
                prefix: prefix,
                text: text,
                tone: tone
            )
            .contentShape(RoundedRectangle(cornerRadius: AppMetrics.badgeCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityHint(action == nil ? (message ?? "") : actionHelp)
        .onScrollAwareHover { inside in
            guard isPageActive else {
                if overBadge { overBadge = false }
                return
            }
            if overBadge != inside {
                overBadge = inside
                updateHover()
            }
        }
        .background {
            if isPresented, let message {
                Color.clear.popover(isPresented: $isPresented) {
                    Text(message)
                        .font(AppTypography.secondary)
                        .padding(12)
                        .frame(maxWidth: 300)
                        .fixedSize(horizontal: false, vertical: true)
                        .onHover { inside in
                            overMessage = inside
                            updateHover()
                        }
                }
            }
        }
        .onChange(of: isPageActive) { active in
            if !active {
                pendingHover?.cancel()
                overBadge = false
                overMessage = false
                hoverPreview = false
                isPresented = false
            }
        }
        .onChange(of: isPresented) { presented in
            if !presented {
                pendingHover?.cancel()
                hoverPreview = false
                overMessage = false
            }
        }
        .onDisappear {
            pendingHover?.cancel()
            overBadge = false
            overMessage = false
            isPresented = false
        }
    }

    private func activate(onHover: Bool) {
        guard isEnabled, isPageActive else { return }
        if let action {
            action()
        } else if message != nil {
            hoverPreview = onHover
            isPresented = true
        }
    }

    private func updateHover() {
        pendingHover?.cancel()
        if overBadge && !isPresented && isEnabled && isPageActive && (message != nil || action != nil) {
            pendingHover = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, isPageActive else { return }
                activate(onHover: true)
            }
        } else if hoverPreview && isPresented && !overBadge && !overMessage {
            pendingHover = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                isPresented = false
            }
        }
    }
}

@available(macOS 13.0, *)
struct BadgeFlowLayout: Layout {
    let spacing: CGFloat

    struct Cache {
        var idealSizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(idealSizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews, cache: &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let result = arrangement(width: bounds.width, subviews: subviews, cache: &cache)
        for index in subviews.indices {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + result.positions[index].x, y: bounds.minY + result.positions[index].y),
                anchor: .topLeading,
                proposal: ProposedViewSize(result.sizes[index])
            )
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> (size: CGSize, positions: [CGPoint], sizes: [CGSize]) {
        if cache.idealSizes.count != subviews.count {
            cache.idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        }
        let limit = max(1, width ?? .greatestFiniteMagnitude)
        var positions: [CGPoint] = []
        var sizes: [CGSize] = []
        positions.reserveCapacity(subviews.count)
        sizes.reserveCapacity(subviews.count)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for index in subviews.indices {
            let ideal = cache.idealSizes[index]
            let size = ideal.width <= limit
                ? ideal
                : subviews[index].sizeThatFits(ProposedViewSize(width: limit, height: nil))
            if x > 0 && x + size.width > limit {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            sizes.append(size)
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), positions, sizes)
    }
}
