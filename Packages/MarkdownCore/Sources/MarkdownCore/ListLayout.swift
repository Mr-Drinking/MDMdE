// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 一篇文稿里的列表排成什么样：每一项的标记在第几列、正文在第几列、套在哪一项里。
// 接着写时照它找先例（`ListEditing`），统一格式时照它算每一行该挪到哪儿（`ListFormat.unified`）。
// 列数从这一层引用里面数起：行首的 `>` 不动，它后面的空白才归里面的列表管。

struct ListLayout {
    struct Item {
        /// 这一项、它所在的列表在 `BlockDocument.blocks` 里第几个。
        let block, list: Int
        /// 套在哪一项里，不管隔着什么，没有是 -1。
        let outer: Int
        /// 套着它的那一项在同一层引用里，缩进要跟着它算。
        let isNested: Bool
        /// 在脚注里，从第几列算起说不准，只跟着外面的整块挪。
        let isRigid: Bool
        /// 最外面的那个列表，紧挨着的几个算同一个：改坏了一起退回去。
        let root: Int
        let quotes: Int
        let line: Int
        /// 标记，不含后面的空白。
        let marker: Range<Int>
        let column, contentColumn: Int
        let isOrdered: Bool
    }

    private let document: BlockDocument
    private let units: [UInt16]
    private(set) var items: [Item] = []

    init(_ document: BlockDocument, units: [UInt16]) {
        self.document = document
        self.units = units
        enum Container { case quote, footnote, list(Int), item(Int) }
        // 列表项和它的标记一一对应，次序也一样
        var markers = document.markers.lazy.filter { $0.kind == .list }.makeIterator()
        var open: [(level: Int, kind: Container)] = [], roots: [Int: Int] = [:]
        let above = Self.blocksAbove(in: document)
        for (index, block) in document.blocks.enumerated() {
            while let last = open.last, last.level >= block.level { open.removeLast() }
            if block.kind.isList { roots[index] = roots[above[index]] ?? index }
            switch block.kind {
            case .blockquote: open.append((block.level, .quote))
            case .footnote: open.append((block.level, .footnote))
            case .bulletList, .orderedList: open.append((block.level, .list(index)))
            case .listItem:
                guard let marker = markers.next(), case .list(let list)? = open.last?.kind else { continue }
                var outer = -1, isNested = true, isInFootnote = false
                search: for container in open.reversed() {
                    switch container.kind {
                    case .item(let item): outer = item; break search
                    case .quote: isNested = false
                    case .footnote: if isNested { isInFootnote = true }
                    case .list: break
                    }
                }
                isNested = isNested && outer >= 0
                let place = place(of: marker, quotes: block.quotes)
                items.append(Item(
                    block: index, list: list, outer: outer, isNested: isNested, isRigid: isInFootnote || isNested && items[outer].isRigid,
                    root: outer >= 0 ? items[outer].root : roots[list]!, quotes: block.quotes, line: marker.line, marker: marker.start..<marker.end,
                    column: place.column, contentColumn: place.contentColumn, isOrdered: document.blocks[list].kind != .bulletList
                ))
                open.append((block.level, .item(items.count - 1)))
            default: break
            }
        }
    }

    /// 每一块上面紧挨着的是哪一块，同一层、同在一处的才算，没有是 -1。
    private static func blocksAbove(in document: BlockDocument) -> [Int] {
        var last: [Int] = []
        return document.blocks.enumerated().map { index, block in
            let above = last.count > block.level ? last[block.level] : -1
            last.removeLast(max(0, last.count - block.level))
            while last.count < block.level { last.append(-1) }
            last.append(index)
            return above
        }
    }

    // MARK: 数列数

    private static func isBlank(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 }

    /// 从 `start` 到 `end` 占几列，`start` 在行里的第 `column` 列。Tab 字符跳到下一个四的倍数。
    private func width(_ start: Int, _ end: Int, at column: Int) -> Int {
        guard start < end else { return 0 }
        return units[start..<end].reduce(column) { $1 == 0x09 ? $0 / 4 * 4 + 4 : $0 + 1 } - column
    }

    private func lineEnd(_ line: Int) -> Int { document.lineEnd(line, units.count) }

    private func skipBlanks(_ start: Int, to end: Int) -> Int {
        var offset = start
        while offset < end, Self.isBlank(units[offset]) { offset += 1 }
        return offset
    }

    /// 这一行里第 `quotes` 层引用的里面从哪儿开始；行首没有写这么多个 `>` 的为 nil。
    /// `column` 是里面的第 0 列在整行的第几列。`>` 后面的一格归它自己：写成 Tab 字符的只用掉一格，剩下的算里面的，`start` 停在它前面。
    private func inside(quotes: Int, on line: Int) -> (start: Int, column: Int, gap: UInt16)? {
        let start = document.lineStarts[line]
        guard quotes > 0 else { return (start, 0, 0x20) }
        let marks = document.markers(on: line).filter { $0.kind == .quote }
        guard marks.count >= quotes else { return nil }
        let end = marks[quotes - 1].end, column = width(start, end, at: 0), gap = end < lineEnd(line) ? units[end] : 0
        return (gap == 0x20 ? end + 1 : end, Self.isBlank(gap) ? column + 1 : column, gap)
    }

    /// `offset` 在这一层引用里的第几列。
    private func column(of offset: Int, on line: Int, inside column: Int) -> Int { width(document.lineStarts[line], offset, at: 0) - column }

    private func place(of marker: BlockMarker, quotes: Int) -> (column: Int, contentColumn: Int) {
        guard let inside = inside(quotes: quotes, on: marker.line) else { return (0, 0) }
        let column = column(of: marker.start, on: marker.line, inside: inside.column)
        return (column, column + width(ofMarker: marker.start..<marker.end, on: marker.line, at: inside.column + column))
    }

    /// 标记连同后面的空白占几列。后面空了五格以上的是缩进代码，没写字的说不准会空几格，都只算空一格。
    private func width(ofMarker marker: Range<Int>, on line: Int, at column: Int) -> Int {
        let end = lineEnd(line), text = skipBlanks(marker.upperBound, to: end)
        let gap = width(marker.upperBound, text, at: column + marker.count)
        return marker.count + (text == end || gap > 4 ? 1 : gap)
    }
}

// MARK: - 先例

extension ListLayout {
    /// 离 `line` 行最近的项目符号用的哪个字符，先找顶层的。
    func bullet(near line: Int, quotes: Int) -> ListFormat.Bullet? {
        func nearest(_ items: [Item]) -> Item? { items.min { abs($0.line - line) < abs($1.line - line) } }
        let bullets = items.filter { !$0.isOrdered && $0.quotes == quotes }
        return (nearest(bullets.filter { !$0.isNested }) ?? nearest(bullets)).flatMap(bullet)
    }

    private func bullet(of item: Item) -> ListFormat.Bullet? { ListFormat.Bullet.allCases.first { $0.unit == units[item.marker.lowerBound] } }

    /// 离 `line` 行最近的一对上下级差多少。`10. ` 底下缩四格，看不出是对齐正文还是固定四格，有别的先看别的。
    func step(near line: Int) -> ListStep? {
        var found: [(step: ListStep, distance: Int, isUnclear: Bool)] = []
        for item in items where item.isNested && !item.isRigid {
            let outer = items[item.outer]
            guard outer.line < item.line, let inside = inside(quotes: item.quotes, on: item.line) else { continue }
            let columns = item.column - outer.column, isContent = item.column == outer.contentColumn
            let step: ListStep = units[inside.start..<item.marker.lowerBound].contains(0x09) ? .tab : isContent ? .content : .columns(columns)
            found.append((step, abs(item.line - line), step == .content && columns == 4))
        }
        return found.min { ($0.isUnclear ? 1 : 0, $0.distance) < ($1.isUnclear ? 1 : 0, $1.distance) }?.step
    }
}

// MARK: - 写在一项底下的

extension ListLayout {
    /// 从上面开到 `line` 行的几项，从外到里。这一行自己开的、引用里的不算。
    func items(reaching line: Int) -> [Item] { items.filter { $0.quotes == 0 && $0.line < line && line < document.blocks[$0.block].end } }

    /// 这一行写在 `outers` 哪一项底下，里面的字从哪儿开始；都不在的，从行首开始。
    func contentStart(on line: Int, in outers: [Item]) -> Int {
        let start = document.lineStarts[line], text = skipBlanks(start, to: lineEnd(line)), indent = column(of: text, on: line, inside: 0)
        guard let outer = outers.last(where: { line < document.blocks[$0.block].end && indent >= $0.contentColumn }) else { return start }
        var offset = start
        while column(of: offset, on: line, inside: 0) < outer.contentColumn { offset += 1 }
        return offset
    }
}

// MARK: - 改成一种写法

extension ListLayout {
    struct Change {
        let root: Int
        let range: Range<Int>
        let text: [UInt16]
    }

    static func applying(_ changes: [Change], to units: [UInt16]) -> [UInt16] {
        var new: [UInt16] = [], end = 0
        new.reserveCapacity(units.count + changes.count * 2)
        for change in changes {
            new += units[end..<change.range.lowerBound]
            new += change.text
            end = change.range.upperBound
        }
        return new + units[end...]
    }

    /// 要改的几处，从前到后。`unfit` 这几个最外层的列表不动。
    func changes(to style: ListFormat, except unfit: Set<Int> = []) -> [Change] {
        let bullets = bullets(for: style.bullet, except: unfit), columns = columns(for: ListStep(style.indentation))
        var changes: [Change] = []
        // 每一行在哪一项里，说的是最里面的；在哪一块里，说的是装着字的那一块
        var innermost = [Int](repeating: -1, count: document.lineStarts.count), leaves = innermost, index = 0
        for (number, block) in document.blocks.enumerated() {
            switch block.kind {
            case .listItem:
                for line in block.start..<block.end { innermost[line] = index }
                index += 1
            case .blockquote, .bulletList, .orderedList, .footnote, .tableRow: continue
            default: for line in block.start..<block.end { leaves[line] = number }
            }
        }
        for line in innermost.indices where innermost[line] >= 0 && !unfit.contains(items[innermost[line]].root) {
            // 从外到里。隔着引用的，各管各的那一截空白
            var chain: [Int] = [], next = innermost[line]
            while next >= 0 { chain.append(next); next = items[next].outer }
            chain.reverse()
            for quotes in Set(chain.map { items[$0].quotes }).sorted() {
                let here = chain.filter { items[$0].quotes == quotes }
                if let change = blanks(on: line, in: here, leaf: leaves[line], columns, style.indentation) { changes.append(change) }
                for item in here where items[item].line == line {
                    guard let bullet = bullets[items[item].list], units[items[item].marker.lowerBound] != bullet.unit else { continue }
                    changes.append(Change(root: items[item].root, range: items[item].marker, text: [bullet.unit]))
                }
            }
        }
        return changes
    }

    /// 各个项目符号列表用哪个字符。
    private func bullets(for bullet: ListFormat.Bullet, except unfit: Set<Int>) -> [Int: ListFormat.Bullet] {
        var chosen: [Int: ListFormat.Bullet] = [:]
        for item in items where unfit.contains(item.root) && !item.isOrdered { chosen[item.list] = self.bullet(of: item) }
        for (index, above) in Self.blocksAbove(in: document).enumerated() where document.blocks[index].kind == .bulletList && chosen[index] == nil {
            chosen[index] = chosen[above] == bullet ? bullet.alternative : bullet
        }
        return chosen
    }

    /// 改完以后每一项的标记、正文各在第几列，它底下的内容该从第几列开始。
    private struct Columns { var marker, content, inside: [Int] }

    private func columns(for style: ListStep) -> Columns {
        var new = Columns(marker: [], content: [], inside: [])
        // 每个列表从第几列开始。编号有靠右对齐的，参差照旧：只比最靠左的那一项多缩几列
        var starts: [Int: Int] = [:], leftmost: [Int: Int] = [:]
        for item in items where item.isOrdered { leftmost[item.list] = min(leftmost[item.list] ?? .max, item.column) }
        for item in items {
            // 引用里数不准 Tab 字符跳到哪儿，用空格
            let step = style == .tab && item.quotes > 0 ? .columns(4) : style
            let shift = item.isNested ? new.content[item.outer] - items[item.outer].contentColumn : 0
            var column = item.column + shift
            if !item.isRigid {
                let ragged = item.column - (leftmost[item.list] ?? item.column)
                // 顶层的、和上一级写在同一行的，头一项留在原处
                let isFree = !item.isNested || items[item.outer].line == item.line
                let start = starts[item.list] ?? (isFree ? column - ragged : new.inside[item.outer])
                starts[item.list] = start
                // 比上一级的正文多缩进四格就成了代码
                column = start + ragged <= (item.isNested ? new.content[item.outer] : 0) + 3 ? start + ragged : start
            }
            let base = inside(quotes: item.quotes, on: item.line)?.column ?? 0
            let content = column + width(ofMarker: item.marker, on: item.line, at: base + column)
            new.marker.append(column)
            new.content.append(content)
            new.inside.append(item.isRigid ? content : step.column(under: column, contentColumn: content))
        }
        return new
    }

    /// 这一行里，`here` 这几项（同一层引用里的，从外到里）管的那一截空白要换成什么。
    private func blanks(on line: Int, in here: [Int], leaf: Int, _ new: Columns, _ indentation: ListFormat.Indentation) -> Change? {
        guard let first = here.first, let inside = inside(quotes: items[first].quotes, on: line) else { return nil }
        let end = lineEnd(line), text = skipBlanks(inside.start, to: end), column = column(of: text, on: line, inside: inside.column)
        func change(_ item: Int, _ new: [UInt16], upTo end: Int) -> Change? {
            // `>` 自己的那一格也在这一截里，或者本来就没写
            let new = inside.gap == 0x20 || new.isEmpty && inside.gap != 0x09 ? new : [0x20] + new
            return units[inside.start..<end].elementsEqual(new) ? nil : Change(root: items[item].root, range: inside.start..<end, text: new)
        }
        if let item = here.first(where: { items[$0].line == line }) {
            guard items[item].marker.lowerBound == text, !items[item].isRigid || new.marker[item] != column else { return nil }
            return change(item, blanks(new.marker[item], item, new, indentation, isAligned: true), upTo: text)
        }
        let owner = here.last!, old = items[owner].contentColumn, extra = new.inside[owner] - new.content[owner]
        let block = leaf >= 0 ? document.blocks[leaf] : nil
        // 头一行就写在标记后面的，下面几行和它对齐
        let isBeside = block?.start == items[owner].line
        /// 段落、标题、表格这些，多空几格都一样：对齐这一项里的内容。
        func aligned() -> Change? {
            // 没有缩进到正文底下，是接着上一行写的。正文往左挪以后够得到了，就和别的行一样
            guard column >= min(old, new.content[owner]) else { return nil }
            if block.map({ $0.start != line && document.keepsLineStarts($0, units) }) == true { return column >= old ? kept(0, 0) : nil }
            // 空了四格以上的，靠左以后可能变成别的块
            if column >= old + 4 {
                let wanted = new.content[owner] + column - old
                return wanted == column ? nil : change(owner, blanks(wanted, owner, new, indentation, isAligned: false), upTo: text)
            }
            return isBeside && extra > 0 ? kept(0, 0) : change(owner, blanks(new.content[owner] + (isBeside ? 0 : extra), owner, new, indentation, isAligned: true), upTo: text)
        }
        /// 一格都不能差的：正文底下再去掉 `from` 列是缩进，换成 `to` 列，后面的空白原样留着。Tab 字符只用掉一半的，剩下的补成空格。
        func kept(_ from: Int, _ to: Int, isAligned: Bool = false) -> Change? {
            let wanted = new.content[owner] + to
            guard wanted != old + from else { return nil }
            guard column >= old + from else {
                // 缩进不够的，前面没有空白算里面的字，挪了以后也不能有
                let wanted = column >= old ? new.content[owner] + min(column - old, to) : min(column, wanted)
                return wanted == column ? nil : change(owner, blanks(wanted, owner, new, indentation, isAligned: isAligned), upTo: text)
            }
            var cut = inside.start, used = 0
            while used < old + from { cut += 1; used = self.column(of: cut, on: line, inside: inside.column) }
            return change(owner, blanks(wanted, owner, new, indentation, isAligned: isAligned) + spaces(used - old - from), upTo: cut)
        }
        guard text < end || block?.kind.keepsBlanks == true else { return nil }
        if items[owner].isRigid { return new.content[owner] == old ? nil : kept(0, 0) }
        if document.markers(on: line).filter({ $0.kind == .quote }).count > items[first].quotes {
            let isBeside = document.markers(on: items[owner].line).contains { $0.kind == .quote && $0.start > items[owner].marker.lowerBound }
            return isBeside && extra > 0 ? kept(0, 0) : aligned()
        }
        switch block?.kind {
        case .paragraph, .heading, .underlinedHeading, .table, .hr:
            return aligned()
        case .fence(let isClosed):
            guard !isBeside, let block, let opening = self.inside(quotes: items[first].quotes, on: block.start) else { return kept(0, 0) }
            if line == block.start || isClosed && line == block.end - 1 { return aligned() }
            let indent = self.column(of: skipBlanks(opening.start, to: lineEnd(block.start)), on: block.start, inside: opening.column) - old
            return kept(indent, extra, isAligned: true)
        case .codeBlock:
            return kept(4, 4)
        default:
            return kept(0, 0)
        }
    }

    private func spaces(_ count: Int) -> [UInt16] { [UInt16](repeating: 0x20, count: max(0, count)) }

    /// 空 `column` 列。用 Tab 字符时，对着制表位的整个用它，别的只有这一项自己的缩进用它。
    private func blanks(_ column: Int, _ item: Int, _ new: Columns, _ indentation: ListFormat.Indentation, isAligned: Bool) -> [UInt16] {
        guard indentation == .tab, items[item].quotes == 0 else { return spaces(column) }
        let tabs = (isAligned ? column : min(column, new.marker[item])) / 4
        return [UInt16](repeating: 0x09, count: tabs) + spaces(column - tabs * 4)
    }
}

extension Block.Kind {
    var isList: Bool {
        switch self {
        case .bulletList, .orderedList: true
        default: false
        }
    }

    /// 里面的空白也是字，空行也一样。
    fileprivate var keepsBlanks: Bool {
        switch self {
        case .fence, .codeBlock, .html, .math: true
        default: false
        }
    }
}
