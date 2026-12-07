import XCTest
@testable import AppPorts

final class DataDirItemSorterTests: XCTestCase {
    private func makeItem(_ name: String, bytes: Int64, status: String = "本地") -> DataDirItem {
        var item = DataDirItem(name: name,
                               path: URL(fileURLWithPath: "/Users/test/\(name)"),
                               type: .dotFolder,
                               priority: .recommended,
                               description: "")
        item.sizeBytes = bytes
        item.status = status
        return item
    }

    /// 工具目录默认排序必须是大小降序：用户打开这一页就是要看谁占空间。
    func testSizeModeSortsLargestFirst() {
        let items = [makeItem("small", bytes: 10),
                     makeItem("huge", bytes: 9_000),
                     makeItem("medium", bytes: 500)]
        let ordered = DataDirItemSorter.ordered(items, mode: .size, statusPriority: [])
        XCTAssertEqual(ordered.map(\.name), ["huge", "medium", "small"])
    }

    /// 大小相同时按名称，保证顺序稳定，不会每次刷新乱跳。
    func testSizeModeIsStableForEqualSizes() {
        let items = [makeItem("b-dir", bytes: 100),
                     makeItem("a-dir", bytes: 100),
                     makeItem("c-dir", bytes: 100)]
        let first = DataDirItemSorter.ordered(items, mode: .size, statusPriority: [])
        XCTAssertEqual(first.map(\.name), ["a-dir", "b-dir", "c-dir"])
        // 同一输入重复排序结果一致。
        let second = DataDirItemSorter.ordered(items.shuffled(), mode: .size, statusPriority: [])
        XCTAssertEqual(second.map(\.name), first.map(\.name))
    }

    /// 默认顺序保持应用数据的既有语义：状态优先级在前，组内按大小降序。
    func testDefaultOrderGroupsByStatusThenSize() {
        let priority = ["已链接", "本地"]
        let items = [makeItem("local-small", bytes: 10, status: "本地"),
                     makeItem("linked-small", bytes: 1, status: "已链接"),
                     makeItem("local-big", bytes: 9_000, status: "本地"),
                     makeItem("linked-big", bytes: 5_000, status: "已链接")]
        let ordered = DataDirItemSorter.ordered(items, mode: .defaultOrder, statusPriority: priority)
        XCTAssertEqual(ordered.map(\.name),
                       ["linked-big", "linked-small", "local-big", "local-small"])
    }

    func testAlphabeticalModeIgnoresSize() {
        // 字节数刻意与名称顺序相反：若实现退回按大小排序，结果会变成
        // ["zebra", "alpha"] 而失败。两者顺序一致时这个用例是假绿灯。
        let items = [makeItem("zebra", bytes: 9_000), makeItem("alpha", bytes: 1)]
        let ordered = DataDirItemSorter.ordered(items, mode: .alphabetical, statusPriority: [])
        XCTAssertEqual(ordered.map(\.name), ["alpha", "zebra"])
    }

    /// 零字节目录也要稳稳排在末尾，不能因为相等而打乱。
    func testZeroByteItemsSinkToBottom() {
        let items = [makeItem("empty", bytes: 0),
                     makeItem("has-data", bytes: 42)]
        let ordered = DataDirItemSorter.ordered(items, mode: .size, statusPriority: [])
        XCTAssertEqual(ordered.map(\.name), ["has-data", "empty"])
    }
}
