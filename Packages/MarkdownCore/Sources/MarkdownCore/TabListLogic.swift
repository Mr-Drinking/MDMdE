// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 标签页列表的纯逻辑：拖动重排后的新顺序、关掉标签页后选中哪个（纯逻辑，配单元测试，AGENTS.md 第 1 条）。
// 只处理标识的顺序，不碰标签页内容；界面层按返回的顺序重排自己的数组。

public enum TabListLogic {

    /// 把 `sources` 里的条目挪到 `target` 之前，返回新的顺序。
    ///
    /// - 挪动的条目按 `sources` 给出的先后排列（系统的重排接口按用户选中的先后给出），重复的、不在列表里的忽略。
    /// - `target` 为 nil，或已经不在列表里，就放到末尾。
    /// - `target` 本身也在挪动之列时，改插到原列表里它后面第一个不挪动的条目之前；后面没有就放到末尾。
    public static func reordered<ID: Hashable>(_ ids: [ID], moving sources: [ID], before target: ID?) -> [ID] {
        let present = Set(ids)
        var seen = Set<ID>()
        let moving = sources.filter { present.contains($0) && seen.insert($0).inserted }
        guard !moving.isEmpty else { return ids }

        let movingSet = Set(moving)
        var remaining = ids.filter { !movingSet.contains($0) }

        var anchor = target
        if let target, movingSet.contains(target) {
            anchor = nil
            if let start = ids.firstIndex(of: target) {
                anchor = ids[(start + 1)...].first { !movingSet.contains($0) }
            }
        }

        if let anchor, let index = remaining.firstIndex(of: anchor) {
            remaining.insert(contentsOf: moving, at: index)
        } else {
            remaining.append(contentsOf: moving)
        }
        return remaining
    }

    /// 把 `item` 挪到第 `index` 位（从 0 数，超出两头的算两头），别的先后不变。不在列表里就原样返回。
    public static func placing<ID: Hashable>(_ item: ID, at index: Int, in ids: [ID]) -> [ID] {
        guard ids.contains(item) else { return ids }
        var order = ids.filter { $0 != item }
        order.insert(item, at: min(max(0, index), order.count))
        return order
    }

    /// 关掉 `closing` 之后应当选中哪个标签页。
    ///
    /// - 关的不是当前标签页：选中不变。
    /// - 关的是当前标签页：来源标签页（从它点链接新开的那一个）还在就回到来源；否则选原位置上补上来的右侧标签页，原来在最右就选左侧。
    /// - 关完列表空了返回 nil，由调用方新建起始页。
    /// - `closing` 不在列表里：选中不变。
    public static func selectionAfterClosing<ID: Hashable>(_ closing: ID, in ids: [ID], selected: ID, opener: ID?) -> ID? {
        var remaining = ids
        guard let index = remaining.firstIndex(of: closing) else { return selected }
        remaining.remove(at: index)
        guard !remaining.isEmpty else { return nil }
        guard closing == selected else { return selected }
        if let opener, remaining.contains(opener) {
            return opener
        }
        return remaining[min(index, remaining.count - 1)]
    }
}
