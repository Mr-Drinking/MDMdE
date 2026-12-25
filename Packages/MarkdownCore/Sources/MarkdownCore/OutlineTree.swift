// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 大纲面板的层级：标题排成树，有下级的可以收起；收起以后「当前位置」标在还看得见的那一行上。

import Foundation

/// 大纲里的一个标题，连同它下面的各级标题。
public struct OutlineNode: Identifiable, Equatable, Sendable {
    /// 是全文第几个标题（从 0 数），和 `OutlineScanner.headings(in:)` 的下标一致
    public let index: Int
    public let heading: Heading
    /// 记「收起了哪几个」用，见 `OutlineTree`
    public let key: String
    public let children: [OutlineNode]

    public var id: Int { index }
}

/// 把标题按级别排成树：每个标题挂在它上面离得最近、级别更高的那个下面。跳级（一级下面直接是三级）只算深一层，
/// 开头就是二、三级标题的，从它排起，不空出缩进。
///
/// 收起了哪几个按 `OutlineNode.key` 记，不按行号或第几个：在前面加几行、加一节以后，收起的还是原来那几个。
/// `key` 只有标题自己的级别和文字，不带上级的：改一次书名，下面收起的各章不能全展开。改了自己的字就当成新的标题，回到展开。
/// 级别和文字都一样的按先后编号，在前面加一个一样的会错开一个。
public struct OutlineTree: Equatable, Sendable {
    public let roots: [OutlineNode]
    /// 每个标题的上级是第几个，最外层的为 nil
    private let parents: [Int?]
    private let keys: [String]

    public init(_ headings: [Heading]) {
        var parents: [Int?] = []
        var keys: [String] = []
        parents.reserveCapacity(headings.count)
        keys.reserveCapacity(headings.count)
        var sameName: [String: Int] = [:]

        // 每往里一层级别至少大一，最多套六层
        func nodes(under parent: Int?) -> [OutlineNode] {
            var result: [OutlineNode] = []
            let parentLevel = parent.map { headings[$0].level } ?? 0
            while parents.count < headings.count, headings[parents.count].level > parentLevel {
                let index = parents.count
                let heading = headings[index]
                let name = "\(heading.level) \(heading.title)"
                let order = sameName[name, default: 0]
                sameName[name] = order + 1
                let key = "\(name)\n\(order)"
                parents.append(parent)
                keys.append(key)
                result.append(OutlineNode(index: index, heading: heading, key: key, children: nodes(under: index)))
            }
            return result
        }
        roots = nodes(under: nil)
        self.parents = parents
        self.keys = keys
    }

    /// 第 `index` 个标题收在哪一行里：没收起来就是它自己，收起来了是最外面那个收起的上级。
    public func visibleIndex(of index: Int, collapsed: Set<String>) -> Int {
        var visible = index
        var ancestor = parents[index]
        while let current = ancestor {
            if collapsed.contains(keys[current]) { visible = current }
            ancestor = parents[current]
        }
        return visible
    }

    /// 此刻看得见的各行，从上到下。最外层的深度是 0。
    public func visibleRows(collapsed: Set<String>) -> [(index: Int, depth: Int)] {
        var rows: [(index: Int, depth: Int)] = []
        func append(_ nodes: [OutlineNode], depth: Int) {
            for node in nodes {
                rows.append((node.index, depth))
                if !collapsed.contains(node.key) { append(node.children, depth: depth + 1) }
            }
        }
        append(roots, depth: 0)
        return rows
    }

    /// 每一行底下的分隔线要往左退几级，才和下一行对齐。规则同文件面板（`FileTreeSeparatorRules`）。
    public func separatorOutdents(collapsed: Set<String>) -> [Int: Int] {
        let rows = visibleRows(collapsed: collapsed)
        let outdents = FileTreeSeparatorRules.outdentLevelsByPath(
            for: rows.map { FileTreeSeparatorRules.VisibleRow(path: keys[$0.index], depth: $0.depth) }
        )
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.index, outdents[keys[$0.index]] ?? 0) })
    }
}
