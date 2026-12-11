import SwiftUI
import AppKit

/// 应用数据目录树与底部可拖拽详情面板（统一 SF Symbols 图标与排版层级）
struct AppDataDirectoryBrowser<Actions: View>: View {
    let groups: [DataDirGroup]
    let matchingItemIDs: Set<String>
    let isFiltering: Bool
    var showLockedStructure: Bool = false
    var revealRequest: DataDirTree.RevealRequest? = nil
    var statusOverride: ((DataDirItem) -> String?)? = nil
    let actions: (DataDirItem) -> Actions

    @State var selectedItemID: String?
    @State var collapsedDirectoryIDs: Set<String> = []
    @State var collapsedGroups: Set<DataDirType> = []
    @AppStorage("appDataDirectoryInformationPanelHeight") private var savedInformationPanelHeight = Double(DirectoryPanelLayout.minimumInformationHeight)
    @State private var informationResizeStartHeight: CGFloat?
    @Environment(\.isPageActive) private var isPageActive
    @State private var isInformationHandleHovered = false
    @FocusState private var isOutlineFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var informationPanelHeight: CGFloat {
        get { savedInformationPanelHeight.isFinite ? CGFloat(savedInformationPanelHeight) : DirectoryPanelLayout.minimumInformationHeight }
        nonmutating set { savedInformationPanelHeight = Double(newValue) }
    }

    var allRows: [DataDirTree.Row] {
        groups.flatMap { DataDirTree.rows(in: $0.items) }
    }

    var visibleRows: [DataDirTree.Row] {
        groups.filter { !collapsedGroups.contains($0.type) }
            .flatMap { DataDirTree.rows(in: $0.items, collapsedIDs: collapsedDirectoryIDs) }
    }

    private var selectedItem: DataDirItem? {
        allRows.first { $0.id == selectedItemID }?.item
    }

    private var isFullyExpanded: Bool {
        groups.allSatisfy { !collapsedGroups.contains($0.type) }
            && allRows.allSatisfy { $0.item.children.isEmpty || !collapsedDirectoryIDs.contains($0.id) }
    }

    var outlineAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.22)
    }

    var body: some View {
        GeometryReader { geometry in
            let panelHeight = clampedInformationHeight(informationPanelHeight, availableHeight: geometry.size.height)

            VStack(spacing: 0) {
                directoryOutline
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                informationResizeHandle(panelHeight: panelHeight, availableHeight: geometry.size.height)

                informationPanel(height: panelHeight)
                    .frame(height: panelHeight)
            }
            .coordinateSpace(name: "directoryInformationResize")
        }
        .frame(minHeight: DirectoryPanelLayout.minimumOutlineHeight + DirectoryPanelLayout.minimumInformationHeight + DirectoryPanelLayout.handleHeight)
        .onChange(of: isFiltering) { isFiltering in
            if isFiltering { expandAll() }
        }
        .onChange(of: showLockedStructure) { show in
            if show { expandAll() }
        }
        .onChange(of: matchingItemIDs) { _ in
            if selectedItem == nil { selectedItemID = nil }
        }
    }

    private func clampedInformationHeight(_ height: CGFloat, availableHeight: CGFloat) -> CGFloat {
        let maximum = max(
            DirectoryPanelLayout.minimumInformationHeight,
            min(DirectoryPanelLayout.maximumInformationHeight,
                availableHeight - DirectoryPanelLayout.minimumOutlineHeight - DirectoryPanelLayout.handleHeight)
        )
        return min(max(height, DirectoryPanelLayout.minimumInformationHeight), maximum)
    }

    private func informationResizeHandle(panelHeight: CGFloat, availableHeight: CGFloat) -> some View {
        Capsule()
            .fill(Color.primary.opacity(isInformationHandleHovered || informationResizeStartHeight != nil ? 0.40 : 0.18))
            .frame(width: 32, height: 3)
            .frame(maxWidth: .infinity)
            .frame(height: DirectoryPanelLayout.handleHeight)
            .background(AppPalette.subtleFill)
            .overlay(alignment: .top) { Divider().opacity(0.6) }
            .contentShape(Rectangle())
            .onHover { hovering in
                guard isPageActive else {
                    if isInformationHandleHovered {
                        isInformationHandleHovered = false
                        NSCursor.arrow.set()
                    }
                    return
                }
                isInformationHandleHovered = hovering
                if hovering { NSCursor.resizeUpDown.set() }
                else { NSCursor.arrow.set() }
            }
            .onChange(of: isPageActive) { active in
                if !active, isInformationHandleHovered {
                    isInformationHandleHovered = false
                    NSCursor.arrow.set()
                }
            }
            .onDisappear {
                if isInformationHandleHovered { NSCursor.arrow.set() }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("directoryInformationResize"))
                    .onChanged { value in
                        let startHeight = informationResizeStartHeight ?? panelHeight
                        informationResizeStartHeight = startHeight
                        informationPanelHeight = clampedInformationHeight(
                            startHeight - value.translation.height,
                            availableHeight: availableHeight
                        )
                    }
                    .onEnded { _ in informationResizeStartHeight = nil }
            )
            .help("调整信息栏高度".localized)
            .accessibilityElement()
            .accessibilityLabel("调整信息栏高度".localized)
            .accessibilityValue(Text(verbatim: String(Int(panelHeight))))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    informationPanelHeight = clampedInformationHeight(panelHeight + 20, availableHeight: availableHeight)
                case .decrement:
                    informationPanelHeight = clampedInformationHeight(panelHeight - 20, availableHeight: availableHeight)
                @unknown default: break
                }
            }
    }

    private var directoryOutline: some View {
        let rowsByGroup: [DataDirType: (matchingCount: Int, visible: [DataDirTree.Row])] = Dictionary(
            uniqueKeysWithValues: groups.map { group in
                let isCollapsed = collapsedGroups.contains(group.type)
                let allGroupRows = DataDirTree.rows(in: group.items)
                let matchingCount = allGroupRows.reduce(into: 0) { count, row in
                    if matchingItemIDs.contains(row.id) { count += 1 }
                }
                let visible: [DataDirTree.Row] = isCollapsed
                    ? []
                    : (collapsedDirectoryIDs.isEmpty
                        ? allGroupRows
                        : DataDirTree.rows(in: group.items, collapsedIDs: collapsedDirectoryIDs))
                return (group.type, (matchingCount, visible))
            }
        )

        return VStack(spacing: 0) {
            columnHeader

            ScrollViewReader { proxy in
                List(selection: $selectedItemID) {
                    ForEach(groups, id: \.type) { group in
                        let entry = rowsByGroup[group.type]
                        Section {
                            ForEach(entry?.visible ?? []) { row in
                                AppDataDirectoryRow(
                                    row: row,
                                    isExpanded: !collapsedDirectoryIDs.contains(row.id),
                                    isContext: !matchingItemIDs.contains(row.id),
                                    isSelected: selectedItemID == row.id,
                                    isOutlineFocused: isOutlineFocused,
                                    activeStatus: statusOverride?(row.item),
                                    onToggle: { toggleDirectory(row.item) },
                                    actions: actions(row.item)
                                )
                                .tag(row.id)
                                .contextMenu {
                                    Button("在 Finder 中显示".localized) { reveal(row.item) }
                                    Button("复制路径".localized) { copyPath(row.item) }
                                }
                                .listRowInsets(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
                                .modifier(AppListRowAppearance(
                                    isSelected: selectedItemID == row.id,
                                    index: 0,
                                    showsTopDivider: false
                                ))
                                .modifier(DirectorySeparatorVisibility())
                            }
                        } header: {
                            groupHeader(group, matchingCount: entry?.matchingCount ?? 0)
                        }
                        .modifier(DirectorySeparatorVisibility())
                    }
                }
                .listStyle(.inset)
                .background(AppListSelectionAppearance(onClearSelection: {
                    withAnimation(outlineAnimation) {
                        selectedItemID = nil
                    }
                }))
                .modifier(ContentView.TransparentListBackground())
                .focused($isOutlineFocused)
                .modifier(DirectoryOutlineKeyboardNavigation { direction in
                    moveSelection(direction)
                    if let selectedItemID {
                        proxy.scrollTo(selectedItemID)
                    }
                })
                .task(id: revealRequest?.id) {
                    guard let request = revealRequest,
                          let plan = DataDirTree.revealPlan(in: groups.flatMap(\.items), matchingIDs: request.itemIDs) else { return }
                    collapsedGroups.subtract(plan.expandedGroups)
                    collapsedDirectoryIDs.subtract(plan.expandedDirectoryIDs)
                    selectedItemID = plan.selectedID
                    isOutlineFocused = true
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        DispatchQueue.main.async { continuation.resume() }
                    }
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(plan.selectedID, anchor: .center)
                }
                .onCopyCommand {
                    selectedItem.map { [NSItemProvider(object: $0.path.path as NSString)] } ?? []
                }
                .onChange(of: selectedItemID) { id in
                    if id != nil { isOutlineFocused = true }
                }
            }
        }
    }

    private func informationPanel(height: CGFloat) -> some View {
        Group {
            if let selectedItem {
                details(for: selectedItem, isCompact: height < 88)
            } else {
                HStack(spacing: 8) {
                    Label("选择目录以查看完整路径".localized, systemImage: "info.circle")
                        .font(AppTypography.caption)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                    informationExpandButton(isCompact: height < 88)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.subtleFill)
    }

    private func informationExpandButton(isCompact: Bool) -> some View {
        Button {
            withAnimation(outlineAnimation) {
                informationPanelHeight = isCompact ? 180 : DirectoryPanelLayout.minimumInformationHeight
            }
        } label: {
            Image(systemName: isCompact ? "chevron.up" : "chevron.down")
                .font(AppIconMetrics.chevron)
                .foregroundColor(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("调整信息栏高度".localized)
        .accessibilityLabel("调整信息栏高度".localized)
    }

    private var columnHeader: some View {
        AppTableColumnHeaderBar(leadingInset: 12, trailingInset: 12, horizontalMargin: 8, topPadding: 6) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Button {
                        if isFullyExpanded { collapseAll() }
                        else { expandAll() }
                    } label: {
                        Label(
                            isFullyExpanded ? "折叠全部".localized : "展开全部".localized,
                            systemImage: isFullyExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                        )
                        .labelStyle(.iconOnly)
                        .font(AppIconMetrics.action)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isFullyExpanded ? "折叠全部".localized : "展开全部".localized)
                    Text("名称".localized)
                }
                Spacer(minLength: 4)
                Text("大小".localized + " · " + "状态".localized)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: DirectoryRowColumns.metadataWidth, alignment: .trailing)
                Text("操作".localized)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: DirectoryRowColumns.actionsWidth, alignment: .trailing)
            }
        }
    }

    private func groupHeader(_ group: DataDirGroup, matchingCount: Int) -> some View {
        Button {
            withAnimation(outlineAnimation) {
                if collapsedGroups.contains(group.type) {
                    collapsedGroups.remove(group.type)
                } else {
                    collapsedGroups.insert(group.type)
                    if DataDirTree.rows(in: group.items).contains(where: { $0.id == selectedItemID }) {
                        selectedItemID = nil
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(AppIconMetrics.chevron)
                    .foregroundColor(.secondary)
                    .rotationEffect(.degrees(collapsedGroups.contains(group.type) ? 0 : 90))
                    .frame(width: 14)
                Image(systemName: group.type.icon)
                    .font(AppIconMetrics.toolbar)
                    .foregroundColor(.secondary)
                    .frame(width: 16)
                Text(group.type.localizedTitle)
                    .font(AppTypography.groupHeader)
                    .foregroundColor(.primary)
                Text(verbatim: "\(matchingCount)")
                    .font(AppTypography.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                Spacer()
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(collapsedGroups.contains(group.type) ? "展开目录".localized : "折叠目录".localized)
    }

    private func details(for item: DataDirItem, isCompact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(AppIconMetrics.row)
                    .foregroundColor(.accentColor)
                Text(verbatim: isCompact ? item.path.path : item.path.lastPathComponent)
                    .font(isCompact ? AppTypography.caption : AppTypography.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(item.path.path)
                if !isCompact {
                    PriorityBadge(priority: item.priority)
                }
                Spacer(minLength: 4)
                informationExpandButton(isCompact: isCompact)
                Button { reveal(item) } label: {
                    Label("在 Finder 中显示".localized, systemImage: "folder")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("在 Finder 中显示".localized)
                Button { copyPath(item) } label: {
                    Label("复制路径".localized, systemImage: "doc.on.doc")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("复制路径".localized)
                Button { selectedItemID = nil } label: {
                    Image(systemName: "xmark")
                        .font(AppIconMetrics.chevron)
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .help("关闭".localized)
                .accessibilityLabel("关闭".localized)
            }

            if !isCompact {
                detailContent(for: item)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, isCompact ? 8 : 10)
    }

    private func detailContent(for item: DataDirItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                pathLine(item.path, label: "本地路径".localized)
                ForEach(item.weChatSplitMembers) { member in
                    pathLine(member.path, label: PartialWeChatMigrationPolicy.displayMemberLabel(for: member.path))
                }
                if let destination = item.linkedDestination, destination != item.path {
                    pathLine(destination, label: "链接目标".localized)
                }
                Text(item.sizeScopeExplanation)
                    .font(AppTypography.secondary)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.description)
                    .font(AppTypography.secondary)
                    .foregroundColor(.secondary)
                if item.isMigrationUnsupported {
                    Label((item.nonMigratableReason ?? "此目录不支持迁移").localized, systemImage: "lock")
                        .font(AppTypography.secondary)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .id(item.id)
    }
}
