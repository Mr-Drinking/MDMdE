// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 旁路段落结构索引（ADR-002）：
// 严格遵守「文本存储只放纯文本」，不向 NSTextStorage 写自定义属性。
// 内部组合：全篇 CodeBlockMap + UTF-16 行起始索引 LineIndex + 按段缓存的 ParsedParagraph。

import Foundation

/// UTF-16 行起始偏移索引。按 UTF-16 码元扫描 `\n`（0x0A），线性构建、二分查找。
public struct LineIndex: Equatable, Sendable {
    /// 每行起始的 UTF-16 偏移（下标即从 0 数的行号）。
    public private(set) var lineStarts: [Int]

    public var lineCount: Int { lineStarts.count }

    public init(text: String) {
        var starts: [Int] = [0]
        starts.reserveCapacity(max(16, text.utf16.count / 32))
        var offset = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A {
                starts.append(offset)
            }
        }
        self.lineStarts = starts
    }

    /// 从 0 数的行号（与 `OutlineScanner` 和预览页 `data-line` 一致）。
    public func zeroBasedLine(atUTF16Offset offset: Int) -> Int {
        guard !lineStarts.isEmpty else { return 0 }
        let clamped = max(0, offset)
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= clamped {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    /// 从 1 数的行号（行号栏显示用）。
    public func oneBasedLine(atUTF16Offset offset: Int) -> Int {
        zeroBasedLine(atUTF16Offset: offset) + 1
    }

    /// 给定从 0 数的行号，返回该行起始的 UTF-16 偏移。
    public func utf16Offset(forZeroBasedLine line: Int) -> Int {
        guard !lineStarts.isEmpty else { return 0 }
        let idx = min(max(0, line), lineStarts.count - 1)
        return lineStarts[idx]
    }
}

/// 编辑器旁路结构索引：跨段代码块区间 + 行号索引 + 按段落缓存的行内结构。
/// 非 UIKit 纯值类型，可在任何线程构建和单测。
public struct ParagraphIndex: Sendable {
    public private(set) var codeBlocks: CodeBlockMap
    public private(set) var lineIndex: LineIndex
    public let punctuationRule: PunctuationRule

    private struct CacheEntry: Sendable {
        let text: String
        let edges: CodeBlockEdges?
        let parsed: ParsedParagraph
    }

    private var cache: [Int: CacheEntry] = [:]
    private let maxCacheEntries: Int

    public init(text: String = "", punctuationRule: PunctuationRule = .spec031, maxCacheEntries: Int = 2000) {
        self.codeBlocks = CodeBlockMap(text: text)
        self.lineIndex = LineIndex(text: text)
        self.punctuationRule = punctuationRule
        self.maxCacheEntries = maxCacheEntries
    }

    /// 重载整篇文档时调用。
    public mutating func reset(text: String) {
        codeBlocks = CodeBlockMap(text: text)
        lineIndex = LineIndex(text: text)
        cache.removeAll(keepingCapacity: true)
    }

    /// 文本存储发生改动后同步更新索引，并平移或局部失效段落缓存。
    public mutating func update(after edit: TextEdit, newText: String) {
        codeBlocks = CodeBlockMap(text: newText)
        lineIndex = LineIndex(text: newText)

        guard !cache.isEmpty else { return }
        let dirtyStart = edit.range.location
        let dirtyOldEnd = edit.oldEnd
        let delta = edit.changeInLength

        var nextCache: [Int: CacheEntry] = [:]
        nextCache.reserveCapacity(cache.count)
        for (loc, entry) in cache {
            let oldEnd = loc + entry.parsed.utf16Length
            if oldEnd <= dirtyStart {
                // 改动点之前的段落位置不变
                nextCache[loc] = entry
            } else if loc >= dirtyOldEnd {
                // 改动点之后的段落只需平移偏移（如果代码块状态变了，查询时会因 edges 不匹配自动重算）
                let shifted = loc + delta
                if shifted >= 0 {
                    nextCache[shifted] = entry
                }
            }
            // 与改动区间重叠的段落自然丢弃，等下次需要时重算
        }
        cache = nextCache
    }

    /// 计算某个段落在整篇代码块区间里的边缘标记；不在代码块里返回 nil。
    public func codeBlockEdges(for location: Int, utf16Length: Int) -> CodeBlockEdges? {
        guard let block = codeBlocks.range(containing: location) else { return nil }
        var edges: CodeBlockEdges = []
        if location == block.location { edges.insert(.top) }
        if location + utf16Length >= NSMaxRange(block) { edges.insert(.bottom) }
        return edges
    }

    /// 查询或懒解析单个段落的结构（按位置缓存，并校验文本与代码块边缘防失步）。
    public mutating func parsedParagraph(text: String, at location: Int) -> ParsedParagraph {
        let utf16Len = text.utf16.count
        let edges = codeBlockEdges(for: location, utf16Length: utf16Len)

        if let hit = cache[location], hit.edges == edges, hit.text == text {
            return hit.parsed
        }

        let parsed = InlineParser.parse(text, codeBlockEdges: edges, rule: punctuationRule)
        if cache.count >= maxCacheEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[location] = CacheEntry(text: text, edges: edges, parsed: parsed)
        return parsed
    }

    /// 只读解析（不修改缓存，供无可变权限的查询使用）。
    public func inspectParagraph(text: String, at location: Int) -> ParsedParagraph {
        let utf16Len = text.utf16.count
        let edges = codeBlockEdges(for: location, utf16Length: utf16Len)
        if let hit = cache[location], hit.edges == edges, hit.text == text {
            return hit.parsed
        }
        return InlineParser.parse(text, codeBlockEdges: edges, rule: punctuationRule)
    }

    /// 供单元测试核对缓存命中与失效行为。
    public var cachedParagraphCount: Int { cache.count }
}
