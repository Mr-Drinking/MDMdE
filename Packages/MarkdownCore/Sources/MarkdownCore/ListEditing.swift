// SPDX-License-Identifier: GPL-3.0-only AND MIT
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
//
// 在列表、引用里按回车、退格、Tab、Shift+Tab。作者要求照抄 VS Code（2026-12-24），规则移植自它内置的 Markdown 编辑器：
// npm 包 @vscode/markdown-editor 0.0.2-205 的 src/commands/editCommands.ts，取编辑状态（useSourceLineBreaks）那一路：
//   · insertSmartEnter、_listEnter、_lineBreakBeforeListMarker、_blockQuoteEnter、_exitToParagraph、_continuationMarker：回车；
//   · deleteLeft 用的 _listItemMarkerDeleteRange：退格；
//   · insertTab、outdent：Tab、Shift+Tab。
// 它在语法树上找列表项；编辑状态下只认标记就在光标这一行的，所以这里按行看，不建树。有意不一样的地方：
//   · 缩进多少：它固定两个空格，「1. 」底下要三个才算下一级，得按两次；这里缩到上一项的正文底下，项目符号照样是两个空格；
//   · 用 Tab 字符缩进的文稿照旧用 Tab 字符，它一律插空格；
//   · 光标在复选框里时和在标记里一样，整项往下挪；它会把复选框拆成两半。
//
// 以下是原代码的版权声明与许可证（MIT），移植的部分照它分发；App 内声明见 LegalInfoView.swift：
//
// Copyright (c) Microsoft Corporation
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import Foundation

public enum ListEditing {
    /// 按下这个键以后怎么办。
    public enum Outcome: Equatable, Sendable {
        /// 不归这里管，照系统的来。
        case system
        case edit(FormatEdit)
        /// 归这里管，但没有可做的（已经不能再缩进了）。
        case nothing
    }

    // MARK: 回车

    /// 光标在 `caret` 处按回车。列表项接着开下一项，光标后面的字跟过去；空的那一项先退一级，退到头了就结束列表。
    /// `codeQuoteDepth`：光标在代码里时，代码外面有几层引用。代码里的 `- `、`1. ` 不是列表，只把外面的引用接下去，空着的那一行也接。
    public static func enter(in text: NSString, caret: Int, codeQuoteDepth: Int? = nil) -> Outcome {
        if let codeQuoteDepth {
            let line = Line(at: caret, in: text, depthLimit: codeQuoteDepth)
            return line.quoteDepth > 0 && caret >= line.contentStart ? continueQuote(line, caret: caret, in: text) : .system
        }
        let line = Line(at: caret, in: text)
        guard let item = line.item else { return quoteEnter(line, caret: caret, in: text) }
        if caret < (item.isTask ? item.contentStart : item.markerEnd) {
            // 光标在标记前面：整项往下挪，不开新的一项
            return insert(trimmingTrailingBlanks(text.substring(from: line.start, to: item.markerStart)) + "\n", at: line.start, caret: caret, in: text)
        }
        if isEmpty(item, on: line, in: text) {
            if case .edit(let edit) = outdent(in: text, selection: NSRange(location: caret, length: 0)) { return .edit(edit) }
            return .edit(exitToParagraph(line, in: text))
        }
        var marker = item.marker
        if let delimiter = marker.last, delimiter == "." || delimiter == ")", let number = Int(marker.dropLast()) {
            marker = "\(number + 1)\(delimiter)"
        }
        let prefix = text.substring(from: line.start, to: item.markerStart)
        return insert("\n\(prefix)\(marker) \(item.isTask ? "[ ] " : "")", at: caret, caret: caret, in: text)
    }

    /// 引用里回车：下一行接着引用；只剩 `>` 的那一行结束引用。
    private static func quoteEnter(_ line: Line, caret: Int, in text: NSString) -> Outcome {
        guard line.quoteDepth > 0, caret >= line.indentEnd else { return .system }
        return line.isBlank ? .edit(exitToParagraph(line, in: text)) : continueQuote(line, caret: caret, in: text)
    }

    private static func continueQuote(_ line: Line, caret: Int, in text: NSString) -> Outcome {
        let prefix = trimmingTrailingBlanks(text.substring(from: line.start, to: line.contentStart))
        return insert("\n\(prefix) ", at: caret, caret: caret, in: text)
    }

    /// 去掉只剩标记的这一行，光标停在新的一段上。上下都留出空行：紧挨着列表写的字，在 Markdown 里还算上一项的。
    private static func exitToParagraph(_ line: Line, in text: NSString) -> FormatEdit {
        var end = line.end, breaks = 0
        while end < text.length, let length = lineBreakLength(at: end, in: text) {
            end += length
            breaks += 1
        }
        let hasTextBelow = end < text.length
        let below = hasTextBelow && breaks < 2 ? String(repeating: "\n", count: 2 - breaks) : ""
        if hasTextBelow { end = line.end }
        guard line.start > 0 else {
            return FormatEdit(replaceRange: NSRange(location: 0, length: end), replacement: below, newSelection: NSRange(location: 0, length: 0))
        }
        let start = previousLineBreak(before: line.start, in: text)
        let above = Line(at: start, in: text).start == start ? "\n" : "\n\n"
        return FormatEdit(
            replaceRange: NSRange(location: start, length: end - start), replacement: above + below,
            newSelection: NSRange(location: start + above.utf16.count, length: 0)
        )
    }

    // MARK: 退格

    /// 光标紧跟在标记（或复选框）后面按退格：整个标记一起删，不留一个孤零零的 `-`。
    public static func backspace(in text: NSString, caret: Int) -> Outcome {
        guard let item = Line(at: caret, in: text).item, caret == item.markerEnd || caret == item.contentStart else { return .system }
        return .edit(FormatEdit(
            replaceRange: NSRange(location: item.markerStart, length: caret - item.markerStart), replacement: "",
            newSelection: NSRange(location: item.markerStart, length: 0)
        ))
    }

    // MARK: Tab、Shift+Tab

    /// 列表项缩进一级，底下的子项跟着。每个列表的第一项上面没有可以进去的，不再缩。选中几行时每行都缩。
    public static func indent(in text: NSString, selection: NSRange) -> Outcome {
        let line = Line(at: selection.location, in: text)
        guard line.item != nil, let lines = affectedLines(from: line, selection: selection, in: text) else { return .system }
        guard let unit = indentUnit(for: line, in: text) else { return .nothing }
        return .edit(reindent(lines, selection: selection, in: text) { unit + $1 })
    }

    /// 缩进这一项要添的空白。不能再缩进的为 nil。
    private static func indentUnit(for line: Line, in text: NSString) -> String? {
        let (above, usesTabs) = itemAbove(line, in: text)
        if above == nil, line.indent >= defaultIndent { return nil }
        let columns = above.map { $0.contentColumn - line.indent } ?? defaultIndent
        return usesTabs ? "\t" : String(repeating: " ", count: columns)
    }

    /// 列表项退一级，底下的子项跟着。
    public static func outdent(in text: NSString, selection: NSRange) -> Outcome {
        let line = Line(at: selection.location, in: text)
        guard line.item != nil, let lines = affectedLines(from: line, selection: selection, in: text) else { return .system }
        guard line.indent >= defaultIndent else { return .nothing }
        let columns = parent(of: line, in: text).map { line.indent - $0.indent } ?? defaultIndent
        return .edit(reindent(lines, selection: selection, in: text) { removing(columns: columns, from: $1) })
    }

    private static let defaultIndent = 2

    // MARK: 格式栏的「项目符号列表」

    /// 轻点一下往里一级，最多两级，再点恢复成正文（作者定）：正文 → `- ` → 缩进的 `- ` → 正文。
    /// 缩进和 Tab 一样，底下的子项跟着。恢复成正文时子项退一级，接替它的位置；上面没有它归的那一项，或者中间空着一行、列表到这里就断了，
    /// 子项一直退到外面，不然会变成代码。编号、核对清单先换成项目符号，缩进不动。
    /// 选中几行时只看头一行，和格式栏别的按钮一样。
    public static func cycleBullet(in text: NSString, selection: NSRange) -> FormatEdit {
        let line = Line(at: selection.location, in: text)
        guard let item = line.item else {
            let paragraph = NSRange(location: line.start, length: line.next - line.start)
            let start = max(0, selection.location - line.start), end = min(NSMaxRange(selection) - line.start, paragraph.length)
            let edit = FormatToggle.toggleBlock(
                .bulletList, in: text.substring(with: paragraph), selection: NSRange(location: start, length: max(0, end - start))
            )
            return FormatEdit(
                replaceRange: NSRange(location: line.start + edit.replaceRange.location, length: edit.replaceRange.length),
                replacement: edit.replacement,
                newSelection: NSRange(location: line.start + edit.newSelection.location, length: edit.newSelection.length)
            )
        }
        let caret = NSRange(location: selection.location, length: 0)
        let lines = affectedLines(from: line, selection: caret, in: text) ?? [line]
        guard item.marker.count == 1, !item.isTask else {
            return reindent([line], cuttingFirstAt: item.contentStart, selection: selection, in: text) { $1 + "- " }
        }
        if line.indent < defaultIndent, let unit = indentUnit(for: line, in: text) {
            return reindent(lines, selection: selection, in: text) { unit + $1 }
        }
        let home = line.preceding(in: text)?.isBlank == false ? parent(of: line, in: text) : nil
        let columns = home.map { line.indent - $0.indent } ?? item.contentColumn
        return reindent(lines, cuttingFirstAt: item.markerEnd, selection: selection, in: text) { index, blanks in
            index == 0 ? "" : removing(columns: columns, from: blanks)
        }
    }

    /// 要一起动的那几行。没选中字时是这一项连同它底下的内容；选中的是一行里的几个字，不归这里管。
    private static func affectedLines(from first: Line, selection: NSRange, in text: NSString) -> [Line]? {
        var lines = [first]
        if selection.length > 0 {
            let end = NSMaxRange(selection)
            guard end > first.end || (selection.location == first.start && end == first.end) else { return nil }
            while let last = lines.last, last.next < end, let line = last.following(in: text) { lines.append(line) }
            return lines
        }
        guard let item = first.item else { return lines }
        while let line = lines.last?.following(in: text), line.quoteDepth == first.quoteDepth, line.isBlank || line.indent >= item.contentColumn {
            lines.append(line)
        }
        while lines.count > 1, lines.last?.isBlank == true { lines.removeLast() }
        return lines
    }

    /// 改这几行行首的空白（引用标记之后那一截），空行不动。`change` 拿到的是这几行里的第几行和原来的空白。选区两头跟着字走。
    /// `cuttingFirstAt`：头一行从空白后面一直去掉到这里，标记也算在内。
    private static func reindent(
        _ lines: [Line], cuttingFirstAt cut: Int? = nil, selection: NSRange, in text: NSString, _ change: (Int, String) -> String
    ) -> FormatEdit {
        let start = lines[0].start, end = lines[lines.count - 1].end
        var replacement = "", ends = [selection.location, NSMaxRange(selection)]
        let original = ends
        for (index, line) in lines.enumerated() {
            let blanks = text.substring(from: line.contentStart, to: line.indentEnd), new = line.isBlank ? blanks : change(index, blanks)
            let oldEnd = index == 0 ? cut ?? line.indentEnd : line.indentEnd
            replacement += text.substring(from: line.start, to: line.contentStart) + new
            replacement += text.substring(from: oldEnd, to: index == lines.count - 1 ? line.end : line.next)
            let delta = new.utf16.count - (oldEnd - line.contentStart)
            for (side, offset) in original.enumerated() where offset > line.contentStart || (offset == line.contentStart && selection.length == 0) {
                // 光标停在去掉的那一截里，退到剩下的那一截后面为止
                ends[side] += offset < oldEnd ? max(delta, line.contentStart - offset) : delta
            }
        }
        return FormatEdit(
            replaceRange: NSRange(location: start, length: end - start), replacement: replacement,
            newSelection: NSRange(location: ends[0], length: max(0, ends[1] - ends[0]))
        )
    }

    /// 上面同级的那一项，缩进以后就归它；编号底下接项目符号也算。`usesTabs`：这个列表是用 Tab 字符缩进的。
    private static func itemAbove(_ line: Line, in text: NSString) -> (item: Item?, usesTabs: Bool) {
        var usesTabs = line.isIndentedWithTab(in: text), current = line
        while let above = current.preceding(in: text) {
            defer { current = above }
            if above.isBlank { continue }
            guard above.quoteDepth == line.quoteDepth else { break }
            guard let item = above.item else {
                // 顶格的一段字，上面又空着一行：列表到这里断了。紧跟在列表项后面的还算那一项的，顶格的引用不算
                if above.indent < defaultIndent, above.startsQuote(in: text) || above.preceding(in: text)?.isBlank != false { break }
                continue
            }
            if above.indent > line.indent {
                usesTabs = usesTabs || above.isIndentedWithTab(in: text)
                continue
            }
            // 缩进到了它的正文底下，它是上一级
            return (line.indent < item.contentColumn ? item : nil, usesTabs)
        }
        return (nil, usesTabs)
    }

    /// 上一级列表项所在的那一行。
    private static func parent(of line: Line, in text: NSString) -> Line? {
        var current = line
        while let above = current.preceding(in: text) {
            defer { current = above }
            if above.isBlank { continue }
            guard above.quoteDepth == line.quoteDepth else { return nil }
            if let item = above.item, line.indent >= item.contentColumn { return above }
        }
        return nil
    }

    /// 从行首空白里去掉这么多列。Tab 字符去掉一半时，剩下的补成空格。
    private static func removing(columns: Int, from blanks: String) -> String {
        var rest = Substring(blanks), removed = 0
        while removed < columns, let blank = rest.first {
            removed += blank == "\t" ? tabWidth - removed % tabWidth : 1
            rest = rest.dropFirst()
        }
        return String(repeating: " ", count: max(0, removed - columns)) + rest
    }

    // MARK: 这一项空不空

    /// 只有标记（和复选框），下面也没有缩进进来的内容。
    private static func isEmpty(_ item: Item, on line: Line, in text: NSString) -> Bool {
        guard text.substring(from: item.contentStart, to: line.end).allSatisfy(\.isBlank) else { return false }
        guard let below = line.following(in: text), !below.isBlank, below.quoteDepth == line.quoteDepth else { return true }
        return below.indent < item.contentColumn
    }

    // MARK: 认行

    private static let tabWidth = 4

    private struct Item {
        /// `-`、`*`、`+`，或 `12.`、`3)`
        let marker: String
        let markerStart: Int
        /// 标记连同后面的空白
        let markerEnd: Int
        /// 正文开头：有复选框时在它后面
        let contentStart: Int
        let isTask: Bool
        /// 正文从第几列开始（引用标记之后数起）：缩进到这里就是它的下一级
        let contentColumn: Int
    }

    private struct Line {
        let start: Int
        /// 行尾，不含换行
        let end: Int
        let next: Int
        let quoteDepth: Int
        /// 从这一行往上、往下看时，引用标记最多认几层。更深的是列表项里面的引用，它前面的空白也是这一项的缩进
        let depthLimit: Int
        /// 引用标记之后
        let contentStart: Int
        /// 再跳过空白，第一个字
        let indentEnd: Int
        /// 引用标记之后空了几列
        let indent: Int
        let item: Item?

        var isBlank: Bool { indentEnd == end }

        init(at offset: Int, in text: NSString, depthLimit: Int? = nil) {
            var start = 0, end = 0, next = 0
            text.getLineStart(&start, end: &next, contentsEnd: &end, for: NSRange(location: min(offset, text.length), length: 0))
            func unit(_ index: Int) -> unichar? { index < end ? text.character(at: index) : nil }

            var cursor = start, depth = 0
            while depth < depthLimit ?? .max {
                var mark = cursor
                while mark < cursor + 3, unit(mark) == 0x20 { mark += 1 }
                guard unit(mark) == 0x3E else { break }
                cursor = mark + 1
                if unit(cursor)?.isBlank == true { cursor += 1 }
                depth += 1
            }
            let contentStart = cursor
            var indent = 0
            while let blank = unit(cursor), blank.isBlank {
                indent += blank == 0x09 ? tabWidth - indent % tabWidth : 1
                cursor += 1
            }
            (self.start, self.end, self.next) = (start, end, next)
            (quoteDepth, self.contentStart, indentEnd, self.indent) = (depth, contentStart, cursor, indent)
            self.depthLimit = depthLimit ?? depth
            item = Self.item(from: cursor, to: end, indent: indent, in: text)
        }

        /// 标记后面要有空白才算：`-不是列表`、`2026.12` 都不是。分隔线（`* * *`）也不是。
        private static func item(from start: Int, to end: Int, indent: Int, in text: NSString) -> Item? {
            func unit(_ index: Int) -> unichar? { index < end ? text.character(at: index) : nil }
            guard let first = unit(start) else { return nil }
            var cursor = start
            if first == 0x2D || first == 0x2A || first == 0x2B {
                guard !isThematicBreak(from: start, to: end, in: text) else { return nil }
                cursor += 1
            } else {
                while let digit = unit(cursor), (0x30...0x39).contains(digit), cursor - start < 9 { cursor += 1 }
                guard cursor > start, let delimiter = unit(cursor), delimiter == 0x2E || delimiter == 0x29 else { return nil }
                cursor += 1
            }
            guard unit(cursor)?.isBlank == true else { return nil }
            let marker = text.substring(from: start, to: cursor), afterMarker = cursor
            while unit(cursor)?.isBlank == true { cursor += 1 }
            // 空了五格以上的，后面是缩进代码，只有一格算标记的
            if cursor < end, cursor - afterMarker > 4 { cursor = afterMarker + 1 }
            let gap = cursor == end ? 1 : cursor - afterMarker
            var contentStart = cursor, isTask = false
            if unit(cursor) == 0x5B, let mark = unit(cursor + 1), mark == 0x20 || mark == 0x78 || mark == 0x58, unit(cursor + 2) == 0x5D,
               unit(cursor + 3)?.isBlank != false
            {
                isTask = true
                contentStart = min(end, cursor + 4)
            }
            return Item(
                marker: marker, markerStart: start, markerEnd: cursor, contentStart: contentStart, isTask: isTask,
                contentColumn: indent + marker.utf16.count + gap
            )
        }

        /// 一行只有三个以上同样的 `*`、`-`、`_`，中间可以有空白。
        private static func isThematicBreak(from start: Int, to end: Int, in text: NSString) -> Bool {
            let marks = (start..<end).map(text.character(at:)).filter { !$0.isBlank }
            return marks.count >= 3 && marks.allSatisfy { $0 == marks[0] }
        }

        func isIndentedWithTab(in text: NSString) -> Bool { indentEnd > contentStart && text.character(at: contentStart) == 0x09 }

        func startsQuote(in text: NSString) -> Bool { indentEnd < end && text.character(at: indentEnd) == 0x3E }

        func following(in text: NSString) -> Line? { next > end ? Line(at: next, in: text, depthLimit: depthLimit) : nil }

        func preceding(in text: NSString) -> Line? {
            start > 0 ? Line(at: ListEditing.previousLineBreak(before: start, in: text), in: text, depthLimit: depthLimit) : nil
        }
    }

    // MARK: 小工具

    private static func insert(_ string: String, at location: Int, caret: Int, in text: NSString) -> Outcome {
        .edit(FormatEdit(
            replaceRange: NSRange(location: location, length: 0), replacement: string,
            newSelection: NSRange(location: caret + string.utf16.count, length: 0)
        ))
    }

    private static func trimmingTrailingBlanks(_ string: String) -> String {
        String(string.reversed().drop(while: \.isBlank).reversed())
    }

    /// `offset` 处的换行有多长；不是换行时为 nil。
    private static func lineBreakLength(at offset: Int, in text: NSString) -> Int? {
        switch text.character(at: offset) {
        case 0x0A, 0x85, 0x2028, 0x2029: 1
        case 0x0D: offset + 1 < text.length && text.character(at: offset + 1) == 0x0A ? 2 : 1
        default: nil
        }
    }

    /// 行首 `lineStart` 前面那个换行从哪里开始。
    private static func previousLineBreak(before lineStart: Int, in text: NSString) -> Int {
        let isCRLF = lineStart > 1 && text.character(at: lineStart - 1) == 0x0A && text.character(at: lineStart - 2) == 0x0D
        return lineStart - (isCRLF ? 2 : 1)
    }
}

private extension unichar {
    var isBlank: Bool { self == 0x20 || self == 0x09 }
}

private extension Character {
    var isBlank: Bool { self == " " || self == "\t" }
}

private extension NSString {
    func substring(from start: Int, to end: Int) -> String { substring(with: NSRange(location: start, length: max(0, end - start))) }
}
