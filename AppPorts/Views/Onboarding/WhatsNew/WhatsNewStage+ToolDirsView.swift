import SwiftUI

@MainActor
extension ToolDirsCatalogStage {
    private var catalogCount: Int {
        if reduceMotion { return 53 }
        guard isLocalSplit else { return 33 }
        return min(53, 33 + insertedCount)
    }

    private var currentRows: [DemoToolRow] {
        if reduceMotion {
            return [
                DemoToolRow(
                    id: "rm-rustup",
                    name: "Rust 工具链".localized,
                    path: "~/.rustup",
                    size: "11.2 GB",
                    badge: .recommended,
                    status: .local,
                    iconColor: AppPalette.warning
                ),
                DemoToolRow(
                    id: "rm-huggingface",
                    name: "Hugging Face 模型".localized,
                    path: "~/.cache/huggingface",
                    size: "18.6 GB",
                    badge: .recommended,
                    status: .local,
                    iconColor: AppPalette.warning
                ),
                DemoToolRow(
                    id: "rm-opencode",
                    name: "OpenCode 会话数据".localized,
                    path: "~/.local/share/opencode/storage",
                    size: "20.1 GB",
                    badge: .recommended,
                    status: .mountAction,
                    iconColor: AppPalette.warning
                ),
                DemoToolRow(
                    id: "rm-local-lib",
                    name: ".local（其余）".localized,
                    path: "~/.local/lib",
                    size: "1.8 GB",
                    badge: .optional,
                    status: .nonMigratable,
                    iconColor: .secondary
                )
            ]
        }
        guard isLocalSplit else { return [Self.legacyLocalRow] }
        let stream = Self.expandedStreamRows
        return Array(stream.prefix(min(insertedCount, stream.count)))
    }

    private var scrollOffset: CGFloat {
        guard !reduceMotion else { return 0 }
        let overflow = max(0, currentRows.count - Self.visibleWindowRows)
        return CGFloat(overflow) * Self.rowStride
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider().opacity(0.7)

            Spacer(minLength: 0)

            ZStack(alignment: .top) {
                VStack(spacing: Self.rowSpacing) {
                    ForEach(currentRows) { row in
                        toolRowView(row)
                            .frame(height: Self.rowHeight)
                            .transition(
                                .asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity),
                                    removal: .opacity
                                )
                            )
                    }
                }
                .offset(y: -scrollOffset)
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.viewportHeight, alignment: .top)
            .clipped()
            .padding(.horizontal, 18)
            .opacity(reduceMotion ? 1 : (contentVisible ? 1 : 0))

            Spacer(minLength: 0)
        }
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            let totalRows = Self.expandedStreamRows.count
            while !Task.isCancelled {
                isLocalSplit = false
                insertedCount = 0
                contentVisible = true
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard !Task.isCancelled else { break }

                // 第 1 步：~/.local 拆分为 4 行细分目录（33 → 37）
                withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                    isLocalSplit = true
                    insertedCount = 4
                }
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { break }

                // 第 2 步：快速边往下滚动边逐条插入其余 16 项新增工具目录（38 → 53）
                for count in 5...totalRows {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        insertedCount = count
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    guard !Task.isCancelled else { return }
                }

                // 抵达 53 项后短暂定格，再柔和淡出复位循环
                try? await Task.sleep(nanoseconds: 1_450_000_000)
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.22)) {
                    contentVisible = false
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { break }
            }
        }
    }

    private var titleBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)

            Text("工具目录".localized)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 0)

            Text(verbatim: "\(catalogCount)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(catalogCount == 53 ? Color.accentColor : Color.secondary)
                .monospacedDigit()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: catalogCount)
        }
        .padding(.horizontal, 18)
        .frame(height: 28)
    }

    private func toolRowView(_ row: DemoToolRow) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(row.iconColor.opacity(0.12))
                .frame(width: 28, height: 28)
                .overlay {
                    Image(systemName: row.status == .nonMigratable ? "lock.fill" : "folder.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(row.iconColor)
                }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(row.status == .nonMigratable ? .secondary : .primary)
                        .lineLimit(1)
                        .layoutPriority(1)

                    priorityPill(row.badge)
                }

                Text(verbatim: row.path)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Text(verbatim: row.size)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)

                statusBadge(row.status)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(BoundaryConsensusStyle.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(BoundaryConsensusStyle.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func priorityPill(_ badge: BadgeKind) -> some View {
        switch badge {
        case .none:
            EmptyView()
        case .recommended:
            HStack(spacing: 4) {
                Circle()
                    .fill(AppPalette.warning)
                    .frame(width: 5, height: 5)
                Text("推荐".localized)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(AppPalette.warning)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(AppPalette.warning.opacity(0.11)))
            .fixedSize(horizontal: true, vertical: false)
        case .optional:
            HStack(spacing: 4) {
                Circle()
                    .fill(BoundaryConsensusStyle.mutedSlateBlue)
                    .frame(width: 5, height: 5)
                Text("可选".localized)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(BoundaryConsensusStyle.mutedSlateBlue)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(BoundaryConsensusStyle.mutedSlateBlue.opacity(0.11)))
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: StatusKind) -> some View {
        switch status {
        case .nonMigratable:
            HStack(spacing: 4) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8.5))
                Text("不可迁移".localized)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        case .mountAction:
            HStack(spacing: 4) {
                Image(systemName: "externaldrive.fill.badge.plus")
                    .font(.system(size: 9.5))
                Text("挂载迁移".localized)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor))
        case .local:
            HStack(spacing: 4) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 8.5))
                Text("本地".localized)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
    }
}
