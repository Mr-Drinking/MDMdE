// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 大纲面板的层级：标题排成树，有下级的可以收起；收起以后「当前位置」标在还看得见的那一行上。
// 一节从哪一行到哪一行、拷贝和删掉一节也在这里。

import Foundation

/// 大纲里的一个标题，连同它下面的各级标题。
public struct OutlineNode: Identifiable, Equatable, Sendable {
    /// 是全文第几个标题（从 0 数），和 `OutlineScanner.headings(in:)` 的下标一致
    public let index: Int
    public let heading: Heading
    /// 记「收起了哪几个」用，见 `OutlineTree`。也当列表里那一行的身份：删掉一节，动的是那一行，不是最后一行
    public let key: String
    public let children: [OutlineNode]

    public var id: String { key }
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
    public let keys: [String]
    private let headings: [Heading]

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
        self.headings = headings
    }

    /// 第 `index` 个标题那一节是哪几行（从 0 数），从标题到下一个标题前面，中间的空行也算。
    /// `withSubsections` 连同它下面的各级标题；不带时只到它的头一个下级标题。`lineCount` 是全文几行（`OutlineSection.lineCount(of:)`）。
    public func lines(of index: Int, withSubsections: Bool, lineCount: Int) -> Range<Int> {
        let start = headings[index].line
        let next = headings[(index + 1)...].first { !withSubsections || $0.level <= headings[index].level }
        return start..<max(start + 1, next?.line ?? lineCount)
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

    /// 删掉 `lines` 那几行以后，收起的还是原来那几个：重名的按先后编号，前面少了一个，后面的号都变了。`new` 是删掉以后的大纲。
    public func collapsed(_ collapsed: Set<String>, afterRemoving lines: Range<Int>, in new: OutlineTree) -> Set<String> {
        let kept = headings.indices.filter { !lines.contains(headings[$0].line) }
        guard kept.count == new.keys.count else { return collapsed }
        return Set(zip(kept, new.keys).filter { collapsed.contains(keys[$0.0]) }.map(\.1))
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

/// 拷贝、删掉大纲里的一节，都按行算（`OutlineTree.lines(of:withSubsections:lineCount:)`）。
public enum OutlineSection {
    /// 全文几行。末尾的换行后面没有字，不多算一行。
    public static func lineCount(of text: String) -> Int {
        let count = LineIndex(text: text).lineCount
        return text.unicodeScalars.last.map { $0 == "\n" || $0 == "\r" } == true ? count - 1 : count
    }

    /// 这几行的原文，连同末尾的换行：拷贝、删掉、再粘到别处，就是把这一节挪了过去。
    public static func source(of lines: Range<Int>, in text: String) -> String {
        (text as NSString).substring(with: range(of: lines, in: text))
    }

    /// 删掉一节以后的全文，和改动的地方。
    public struct Removal: Equatable, Sendable {
        public let text: String
        public let edit: TextEdit
    }

    /// 删掉这几行。`keepingBlankLine` 在原处留一个空行，换行符照上一行的。
    static func removal(of lines: Range<Int>, from text: String, keepingBlankLine: Bool = false) -> Removal {
        let ns = text as NSString, range = range(of: lines, in: text)
        let before = ns.substring(to: range.location)
        let newline = !keepingBlankLine ? "" : before.hasSuffix("\r\n") ? "\r\n" : before.hasSuffix("\r") ? "\r" : "\n"
        let edit = TextEdit(range: NSRange(location: range.location, length: newline.utf16.count), changeInLength: newline.utf16.count - range.length)
        return Removal(text: before + newline + ns.substring(from: NSMaxRange(range)), edit: edit)
    }

    /// 删掉大纲里的一节，前后都照预览认的标题核对。对不上、核对不了时为 nil，不能删。
    ///
    /// 删掉几行以后，留下的字会重新接上：上面没配上的 `$$`，中间一节没了，就可能和下面的配上，后面几节都成了公式。所以删完再认一遍，别的标题要一个不多、一个不少。
    /// 大纲和预览照同一套规则认标题（`BlockParser`），删之前也对一遍：万一两边认得不一样，漏掉的标题会被算进上一节，照着删就连后面几节一起没了。
    /// 上一段字和下面的下划线式标题会并在一起时，中间留一个空行，此外一个字不动。
    /// `headings` 交回预览认的标题（`LinkAnalyzer`），认不出为 nil。
    public static func checkedRemoval(
        of lines: Range<Int>, from text: String, headings: @Sendable (String) async -> [LinkAnalysis.Heading]?
    ) async -> Removal? {
        guard let seen = await headings(text) else { return nil }
        let listed = Set(OutlineScanner.headings(in: text).map(\.line).filter(lines.contains))
        let shown = Set(seen.map(\.line))
        // 套在引用、列表里的，大纲不都列，它们也不是一节的边界
        let outermost = Set(seen.filter { !$0.isNested }.map(\.line).filter(lines.contains))
        guard listed.contains(lines.lowerBound), listed.isSubset(of: shown), outermost.isSubset(of: listed) else { return nil }

        for keepsBlankLine in [false, true] {
            let removal = removal(of: lines, from: text, keepingBlankLine: keepsBlankLine)
            let shift = lines.count - (keepsBlankLine ? 1 : 0)
            let expected = seen.filter { !lines.contains($0.line) }
                .map { LinkAnalysis.Heading(line: $0.line < lines.lowerBound ? $0.line : $0.line - shift, isNested: $0.isNested) }
            if await headings(removal.text) == expected { return removal }
        }
        return nil
    }

    private static func range(of lines: Range<Int>, in text: String) -> NSRange {
        let index = LineIndex(text: text), length = (text as NSString).length
        func offset(_ line: Int) -> Int { line < index.lineCount ? index.utf16Offset(forZeroBasedLine: line) : length }
        let start = offset(lines.lowerBound)
        return NSRange(location: start, length: offset(lines.upperBound) - start)
    }
}
