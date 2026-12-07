//
//  DataDirItemSorter.swift
//  AppPorts
//

import Foundation

/// 数据目录列表的排序方式。
///
/// 应用数据与工具目录共用同一套语义，避免两个页面各自维护一份排序分支。
enum DataDirSortMode: String, CaseIterable {
    /// 已迁移的排在前面，同组内按大小降序。应用数据的既有默认。
    case defaultOrder = "默认"
    /// 纯按大小降序，大小相同再按名称。工具目录的默认。
    case size = "按大小"
    /// 按名称。
    case alphabetical = "按首字母"

    var localizedTitle: String {
        switch self {
        case .defaultOrder: return "默认".localized
        case .size: return "按大小".localized
        case .alphabetical: return "按首字母".localized
        }
    }
}

/// 数据目录排序器。
///
/// 提取自应用数据原先内联在视图里的三段排序，供应用数据与工具目录共用。
/// 名称比较统一用 `localizedStandardCompare`：目录名多为 `.cache`、`node_modules`
/// 这类包含数字与符号的字符串，本地化比较才能得到用户预期的大小写与数字顺序。
enum DataDirItemSorter {
    static func ordered(_ items: [DataDirItem],
                        mode: DataDirSortMode,
                        statusPriority: [String]) -> [DataDirItem] {
        switch mode {
        case .defaultOrder:
            return items.sorted { lhs, rhs in
                let lhsKey = statusKey(lhs, priority: statusPriority)
                let rhsKey = statusKey(rhs, priority: statusPriority)
                if lhsKey != rhsKey { return lhsKey < rhsKey }
                return isSizeDescendingThenName(lhs, rhs)
            }
        case .size:
            return items.sorted(by: isSizeDescendingThenName)
        case .alphabetical:
            return items.sorted { $0.compareName(ascendingTo: $1) }
        }
    }

    private static func statusKey(_ item: DataDirItem, priority: [String]) -> Int {
        priority.firstIndex(of: item.displayedStatus) ?? priority.count
    }

    /// 大小降序；相等时按名称，保证同尺寸条目的顺序稳定、不会每次刷新乱跳。
    private static func isSizeDescendingThenName(_ lhs: DataDirItem, _ rhs: DataDirItem) -> Bool {
        if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
        return lhs.compareName(ascendingTo: rhs)
    }
}

private extension DataDirItem {
    /// 用路径末段比较：`name` 是本地化展示名，排序应按稳定的目录名而非译文。
    func compareName(ascendingTo other: DataDirItem) -> Bool {
        path.lastPathComponent.localizedStandardCompare(other.path.lastPathComponent) == .orderedAscending
    }
}
