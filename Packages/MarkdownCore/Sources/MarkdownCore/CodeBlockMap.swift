// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 整篇文档里哪些是代码（已闭合的 YAML 头、围栏代码块、缩进代码块、独占几行的公式），以及一次文本改动怎么记。
// 坐标一律是 UTF-16 偏移，与 NSString、NSRange、NSTextStorage 一致。

import Foundation

/// 一次文本改动。`range` 是改动之后、新文本里被替换进来的那一段；`changeInLength` 是整篇长度的变化。
/// 两者的含义与 NSTextStorage 的 `editedRange`、`changeInLength` 相同。
public struct TextEdit: Equatable, Sendable {
    public var range: NSRange
    public var changeInLength: Int

    public init(range: NSRange, changeInLength: Int) {
        self.range = range
        self.changeInLength = changeInLength
    }

    /// 从 `old` 变成 `new`，差在哪一段：去掉两头一样的，剩下的那一段。两篇一样时是 nil。不把代理对（emoji、扩展区汉字）从中间切开。
    public init?(from old: String, to new: String) {
        let old = old as NSString, new = new as NSString, shorter = min(old.length, new.length)
        var prefix = 0
        while prefix < shorter, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        if prefix > 0, prefix < shorter, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) { prefix -= 1 }
        var suffix = 0
        while suffix < shorter - prefix, old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        if suffix > 0, suffix < shorter - prefix, UTF16.isTrailSurrogate(old.character(at: old.length - suffix)) { suffix -= 1 }
        self.init(range: NSRange(location: prefix, length: new.length - prefix - suffix), changeInLength: new.length - old.length)
        if range.length == 0, oldRange.length == 0 { return nil }
    }

    /// 改动之前的文本里，被替换掉的那一段。
    public var oldRange: NSRange { NSRange(location: range.location, length: range.length - changeInLength) }

    /// 改动之前的文本里，被替换掉的那一段的终点。
    var oldEnd: Int { NSMaxRange(range) - changeInLength }

    /// 把改动之前的一个区间起点换算到改动之后。落在被替换掉的那段里的，夹到改动的起点。
    func mapStart(_ position: Int) -> Int {
        if position >= oldEnd { return position + changeInLength }
        return min(position, range.location)
    }

    /// 把改动之前的一个区间终点换算到改动之后。落在被替换掉的那段里的，夹到改动的终点。
    func mapEnd(_ position: Int) -> Int {
        if position <= range.location { return position }
        if position >= oldEnd { return position + changeInLength }
        return NSMaxRange(range)
    }
}

/// 整篇文档里不当 Markdown 看的区间：已闭合的 YAML 头、围栏代码块、缩进代码块与独占几行的公式，按位置排好序。
/// 哪些算由 `BlockParser` 定，和预览一样；引用、列表里面的也在内。
public struct CodeBlockMap: Equatable, Sendable {
    public enum BlockKind: Equatable, Sendable {
        case frontmatter
        case fencedCode
        case indentedCode
        case mathBlock
    }

    public struct Entry: Equatable, Sendable {
        /// 整行整行的，连同末尾的换行。和引用、列表的标记写在同一行的，头一行从代码那里起，`1. ```sh` 的 `1. ` 不算。
        public let range: NSRange
        public let kind: BlockKind
        /// 在几层引用里。
        public let quoteDepth: Int
    }

    public private(set) var entries: [Entry] = []
    /// 文末是没有闭合的围栏，接着往下写的还是代码。引用、列表里的不算：换一行就出来了。
    public private(set) var isUnclosedAtEnd: Bool = false
    public var ranges: [NSRange] { entries.map(\.range) }

    public init(text: String) {
        let units = text.utf16Units
        self.init(BlockDocument(units: units), units: units)
    }

    init(_ document: BlockDocument, units: [UInt16]) {
        for block in document.blocks {
            let kind: BlockKind, starts = document.lineStarts
            var end = block.end < starts.count ? starts[block.end] : units.count
            switch block.kind {
            case .frontMatter: kind = .frontmatter
            case .codeBlock: kind = .indentedCode
            case .math: kind = .mathBlock
            case .fence(let isClosed):
                kind = .fencedCode
                if !isClosed, block.level == 0 { (isUnclosedAtEnd, end) = (true, units.count) }
            default: continue
            }
            var start = starts[block.start]
            if let marker = document.markers(on: block.start).last {
                start = marker.end
                while start < end, units[start] == 0x20 || units[start] == 0x09 { start += 1 }
            }
            entries.append(Entry(range: NSRange(location: start, length: end - start), kind: kind, quoteDepth: block.quotes))
        }
    }

    /// 这个位置是否在代码块或 YAML 头里。
    public func isCode(at location: Int) -> Bool {
        range(containing: location) != nil
    }

    /// 插入点停在 `location`，接着写的字在哪一块代码里。在文末时看前面的字：已经换了行的，只有没闭合的围栏还算。`text` 是建这份结果的正文。
    public func entry(atCaret location: Int, in text: NSString) -> Entry? {
        guard location >= text.length, text.length > 0 else { return entry(containing: location) }
        let last = text.character(at: text.length - 1)
        if last == 0x0A || last == 0x0D { return isUnclosedAtEnd ? entries.last : nil }
        return entry(containing: text.length - 1)
    }

    /// 包含这个位置的代码块（或 YAML 头）的区间；不在任何代码块里返回 nil。
    public func range(containing location: Int) -> NSRange? {
        entry(containing: location)?.range
    }

    /// 区间按位置有序，二分查找。
    public func entry(containing location: Int) -> Entry? {
        var low = 0
        var high = entries.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = entries[mid].range
            if location < range.location {
                high = mid - 1
            } else if location >= NSMaxRange(range) {
                low = mid + 1
            } else {
                return entries[mid]
            }
        }
        return nil
    }
}
