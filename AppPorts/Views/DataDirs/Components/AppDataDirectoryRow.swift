import AppKit
import SwiftUI

enum DirectoryRowColumns {
    static let metadataWidth: CGFloat = 158
    static let actionsWidth: CGFloat = 156
}

enum DirectoryPanelLayout {
    static let minimumOutlineHeight: CGFloat = 160
    static let minimumInformationHeight: CGFloat = 44
    static let maximumInformationHeight: CGFloat = 480
    static let handleHeight: CGFloat = 12
}

struct AppDataDirectoryRow<Actions: View>: View {
    let row: DataDirTree.Row
    let isExpanded: Bool
    let isContext: Bool
    let isSelected: Bool
    let isOutlineFocused: Bool
    var activeStatus: String? = nil
    let onToggle: () -> Void
    let actions: Actions
    @Environment(\.controlActiveState) private var controlActiveState

    private var isEmphasized: Bool { false }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                if row.item.children.isEmpty {
                    Color.clear.frame(width: 14, height: 26)
                } else {
                    Button(action: onToggle) {
                        Image(systemName: "chevron.right")
                            .font(AppIconMetrics.chevron)
                            .foregroundColor(isEmphasized ? .white.opacity(0.85) : .secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 14, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isExpanded ? "折叠目录".localized : "展开目录".localized)
                    .accessibilityLabel(isExpanded ? "折叠目录".localized : "展开目录".localized)
                }

                AppGlassIconTile(
                    systemName: "folder",
                    size: 26,
                    cornerRadius: 6,
                    iconFont: AppIconMetrics.toolbar,
                    foreground: isEmphasized ? .white : (isContext ? .secondary.opacity(0.6) : .accentColor.opacity(0.9))
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(verbatim: row.item.path.lastPathComponent)
                            .font(AppTypography.rowTitle)
                            .foregroundColor(isEmphasized ? .white : (isContext ? .secondary : .primary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if row.item.isMigrationUnsupported {
                            Image(systemName: row.item.pathPolicy?.reason == .retainedOriginal ? "doc.on.doc" : "lock")
                                .font(AppTypography.caption)
                                .foregroundColor(isEmphasized ? .white.opacity(0.85) : .secondary)
                                .help((row.item.nonMigratableReason ?? "此目录不支持迁移").localized)
                        }
                    }
                    if let contextPath = row.contextPath {
                        Text(verbatim: contextPath)
                            .font(AppTypography.caption)
                            .foregroundColor(isEmphasized ? .white.opacity(0.85) : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(row.level) * 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(row.item.path.path)

            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    if !row.item.weChatSplitMembers.isEmpty || row.item.isUserDirectoryLink {
                        Text(row.item.sizeScopeLabel)
                            .font(.system(size: 10))
                            .foregroundColor(isEmphasized ? .white.opacity(0.85) : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .help(row.item.sizeScopeExplanation)
                        Text(verbatim: "·")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary.opacity(0.45))
                    }
                    Text(row.item.size ?? "计算中...".localized)
                        .font(AppTypography.secondaryMedium)
                        .monospacedDigit()
                        .lineLimit(1)
                        .foregroundColor(isEmphasized ? .white : ((row.item.size == nil || row.item.size == "—") ? .secondary : .primary))
                        .help(row.item.sizeScopeExplanation)
                }
                HStack(spacing: 4) {
                    DataDirStatusBadge(status: activeStatus ?? row.item.displayedStatus, isEmphasized: isEmphasized)
                    if activeStatus == nil, row.item.autoMountPaused {
                        DataDirStatusBadge(status: DataDirStatus.mountPaused, isEmphasized: isEmphasized)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .help(ManualMountPauseError.paused.localizedDescription)
                    }
                }
            }
            .frame(width: DirectoryRowColumns.metadataWidth, alignment: .trailing)

            HStack(spacing: 6) { actions }
                .frame(width: DirectoryRowColumns.actionsWidth, alignment: .trailing)
        }
        .appMeasureTableColumns()
        .frame(height: 50)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }
}

struct DirectorySeparatorVisibility: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content
                .listRowSeparator(.hidden)
                .listSectionSeparator(.hidden)
        } else {
            content
        }
    }
}

struct DirectoryOutlineKeyboardNavigation: ViewModifier {
    let move: (MoveCommandDirection) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content
                .onKeyPress(.leftArrow) {
                    move(.left)
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    move(.right)
                    return .handled
                }
        } else {
            content.onMoveCommand(perform: move)
        }
    }
}

extension AppDataDirectoryBrowser {
    func pathLine(_ url: URL, label: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(AppTypography.caption)
                .foregroundColor(.secondary)
                .fixedSize()
            Text(verbatim: url.path)
                .font(AppTypography.monoPath)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func toggleDirectory(_ item: DataDirItem) {
        withAnimation(outlineAnimation) {
            if collapsedDirectoryIDs.contains(item.id) {
                collapsedDirectoryIDs.remove(item.id)
            } else {
                collapsedDirectoryIDs.insert(item.id)
                if let selectedItemID, selectedItemID.hasPrefix(item.id + "/") {
                    self.selectedItemID = item.id
                }
            }
        }
    }

    func expandAll() {
        withAnimation(outlineAnimation) {
            collapsedGroups.removeAll()
            collapsedDirectoryIDs.removeAll()
        }
    }

    func collapseAll() {
        withAnimation(outlineAnimation) {
            collapsedGroups = Set(groups.map(\.type))
            collapsedDirectoryIDs = Set(allRows.filter { !$0.item.children.isEmpty }.map(\.id))
            selectedItemID = nil
        }
    }

    func moveSelection(_ direction: MoveCommandDirection) {
        let rows = visibleRows
        guard !rows.isEmpty else { return }
        guard let index = rows.firstIndex(where: { $0.id == selectedItemID }) else {
            selectedItemID = rows[0].id
            return
        }
        let row = rows[index]
        switch direction {
        case .up: selectedItemID = rows[max(0, index - 1)].id
        case .down: selectedItemID = rows[min(rows.count - 1, index + 1)].id
        case .left:
            if !row.item.children.isEmpty && !collapsedDirectoryIDs.contains(row.id) {
                toggleDirectory(row.item)
            } else if let parentID = row.parentID {
                selectedItemID = parentID
            }
        case .right:
            if collapsedDirectoryIDs.contains(row.id) {
                toggleDirectory(row.item)
            } else if let child = row.item.children.first {
                selectedItemID = child.id
            }
        @unknown default: break
        }
    }

    func reveal(_ item: DataDirItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.linkedDestination ?? item.path])
    }

    func copyPath(_ item: DataDirItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.path.path, forType: .string)
    }
}
