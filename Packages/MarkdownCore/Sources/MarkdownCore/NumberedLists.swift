// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 编号列表怎么对齐（ADR-002「编号列表」）：同一个列表里各项的正文从同一条竖线开始，按最宽的编号留位置，窄的整项往右挪，
// 列表外面有引用的，`>` 留在原处，从它后面开始挪。
// 挪多少要量字才知道，这里没有字体，只交出这一项行首的字和列表里最宽的，由编辑器的样式模块去量。

/// 一行要往右挪的一截。
public struct NumberGap: Equatable, Hashable, Sendable {
    /// 它所在的那一项，行首到正文的字。数字都写成 0：编号用等宽数字画，位数一样就一样宽。
    public let prefix: String
    /// 同一个列表里最宽的，写法同上。一般只有一个；光看字比不出宽窄的（多一位数字，还是多两个空格）都在里面。
    public let widest: Set<String>
    /// 这个列表在几层引用里：从行首第几个 `>` 后面开始挪，0 是整行一起挪。
    public let quotes: Int
}

/// 一篇里的编号列表，按列表算一次，各行共用。
struct NumberedLists: Sendable {
    private struct Item: Sendable {
        /// 行首到正文。
        let prefix: Range<Int>
        /// 在第几个编号列表里。
        let list: Int
        /// 套在哪一项里面，没有是 -1。
        let outer: Int
        /// 这一项连同它外面的，要挪哪几截，合成一个数。不用挪是 0。
        var role: UInt64 = 0
    }

    private let units: [UInt16]
    private var items: [Item] = []
    /// 各个编号列表里最宽的前缀，和它在几层引用里。
    private var widest: [[Range<Int>]] = [], quotes: [Int] = []
    /// 每一行在第几项里，说的是最里面的那一项。不在编号列表里的、空行是 -1。没有编号列表时整个是空的。
    private var itemOfLine: [Int] = []

    init(_ document: BlockDocument, units: [UInt16]) {
        self.units = units
        // 列表项和它的标记一一对应，次序也一样
        var markers = document.markers.lazy.filter { $0.kind == .list }.makeIterator()
        /// 正在哪几个列表里，从外到里：第几层，第几个编号列表。项目符号列表是 -1
        var open: [(level: Int, list: Int)] = []
        func leave(_ level: Int) { while let last = open.last, last.level >= level { open.removeLast() } }
        for block in document.blocks {
            switch block.kind {
            case .bulletList:
                leave(block.level)
                open.append((block.level, -1))
            case .orderedList:
                leave(block.level)
                open.append((block.level, widest.count))
                widest.append([])
                quotes.append(block.quotes)
            case .listItem:
                leave(block.level)
                guard let marker = markers.next(), let list = open.last?.list, list >= 0 else { continue }
                if itemOfLine.isEmpty { itemOfLine = Array(repeating: -1, count: document.lineStarts.count) }
                let prefix = document.lineStarts[block.start]..<marker.content
                if !widest[list].contains(where: { Self.covers($0, prefix, in: units) }) {
                    widest[list].removeAll { Self.covers(prefix, $0, in: units) }
                    widest[list].append(prefix)
                }
                items.append(Item(prefix: prefix, list: list, outer: itemOfLine[block.start]))
                for line in block.start..<block.end where !document.isBlank(line) { itemOfLine[line] = items.count - 1 }
            default: continue
            }
        }
        let mix = ParagraphIndex.Structure.mix, roles = zip(widest, quotes).map { $0.reduce(UInt64($1)) { $0 &+ role(of: $1) } }
        for index in items.indices {
            let item = items[index], outer = item.outer >= 0 ? items[item.outer].role : 0
            items[index].role = isWidest(item) ? outer : mix(mix(outer, role(of: item.prefix)), roles[item.list])
        }
    }

    /// 这一行要往右挪哪几截，合成一个数。两份里这个数相同，挪的就相同。
    func role(on line: Int) -> UInt64 { itemOfLine.isEmpty || itemOfLine[line] < 0 ? 0 : items[itemOfLine[line]].role }

    /// 这一行要往右挪哪几截：它在哪几个编号列表里，一个列表最多一截。
    func gaps(on line: Int) -> [NumberGap] {
        var found: [NumberGap] = [], index = itemOfLine.isEmpty ? -1 : itemOfLine[line]
        while index >= 0 {
            let item = items[index]
            if !isWidest(item) { found.append(NumberGap(prefix: text(item.prefix), widest: Set(widest[item.list].map(text)), quotes: quotes[item.list])) }
            index = item.outer
        }
        return found
    }

    private func isWidest(_ item: Item) -> Bool { widest[item.list].count == 1 && Self.covers(item.prefix, widest[item.list][0], in: units) }

    // MARK: 行首到正文的那一截

    /// `wide` 就是 `narrow`，或者比它多几个字：不管什么字体，都不会比它窄。
    private static func covers(_ wide: Range<Int>, _ narrow: Range<Int>, in units: [UInt16]) -> Bool {
        var next = narrow.lowerBound
        for offset in wide where next < narrow.upperBound && unit(offset, in: units) == unit(next, in: units) { next += 1 }
        return next == narrow.upperBound
    }

    private func role(of prefix: Range<Int>) -> UInt64 { prefix.reduce(0) { ParagraphIndex.Structure.mix($0, UInt64(Self.unit($1, in: units))) } }

    private func text(_ prefix: Range<Int>) -> String { String(decoding: prefix.map { Self.unit($0, in: units) }, as: UTF16.self) }

    /// 数字都当成 0。编号写到行尾的，正文的位置在换行后面，换行当成空格。
    private static func unit(_ offset: Int, in units: [UInt16]) -> UInt16 {
        guard offset < units.count else { return 0x20 }
        switch units[offset] {
        case 0x30...0x39: return 0x30
        case 0x0A, 0x0D: return 0x20
        case let other: return other
        }
    }
}
