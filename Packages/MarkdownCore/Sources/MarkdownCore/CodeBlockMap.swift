// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 整篇文档里「不做行内解析」的区间（开头的 YAML 头、围栏代码块），以及文本改动之后哪些地方要重新套样式。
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

    /// 改动之前的文本里，被替换掉的那一段的终点。
    var oldEnd: Int { NSMaxRange(range) - changeInLength }

    /// 先发生 self、再发生 next，合成一次改动。范围取两者的并集：宁可多算，不能少算。
    /// 输入法组字时，一个词提交之前会有好几次改动，要合起来判断。
    public func followed(by next: TextEdit) -> TextEdit {
        let lower = min(next.mapStart(range.location), next.range.location)
        let upper = max(next.mapEnd(NSMaxRange(range)), NSMaxRange(next.range))
        return TextEdit(range: NSRange(location: lower, length: upper - lower),
                        changeInLength: changeInLength + next.changeInLength)
    }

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

/// 整篇文档里「不做行内解析」的区间：开头的 YAML 头、围栏代码块与 `$$` 块级公式，按位置排好序。
/// 每次文本变化后整篇重新扫描（线性时间）。规则：识别行首的 ```、~~~、$$ 及文首 YAML 头，不认缩进代码块。
public struct CodeBlockMap: Equatable, Sendable {
    public private(set) var ranges: [NSRange] = []

    public init(text: String) {
        let content = text as NSString
        var location = 0
        var lineNumber = 0
        var fenceStart: Int?
        var fenceMarker = ""
        var inFrontMatter = false

        while location < content.length {
            let lineRange = content.lineRange(for: NSRange(location: location, length: 0))
            let line = content.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)

            if lineNumber == 0, line == "---" {
                inFrontMatter = true
                fenceStart = 0
            } else if inFrontMatter {
                if line == "---" || line == "..." {
                    ranges.append(NSRange(location: 0, length: NSMaxRange(lineRange)))
                    inFrontMatter = false
                    fenceStart = nil
                }
            } else if let start = fenceStart {
                if fenceMarker == "$$" {
                    if Self.isClosingDollarFence(line) {
                        ranges.append(NSRange(location: start, length: NSMaxRange(lineRange) - start))
                        fenceStart = nil
                    }
                } else if line.hasPrefix(fenceMarker), line.allSatisfy({ $0 == fenceMarker.first }) {
                    ranges.append(NSRange(location: start, length: NSMaxRange(lineRange) - start))
                    fenceStart = nil
                }
            } else if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let marker = line.first!
                fenceMarker = String(line.prefix(while: { $0 == marker }))
                fenceStart = lineRange.location
            } else if line.hasPrefix("$$") {
                if Self.isSingleLineDollarBlock(line) {
                    ranges.append(lineRange)
                } else {
                    fenceMarker = "$$"
                    fenceStart = lineRange.location
                }
            }
            location = NSMaxRange(lineRange)
            lineNumber += 1
        }
        // 没有闭合的围栏（或 YAML 头）一直延伸到文末
        if let start = fenceStart { ranges.append(NSRange(location: start, length: content.length - start)) }
    }

    /// 独立一行的 `$$ ... $$` 公式块（不含 `$$$$` 空块或被反斜杠转义的 `\$$`）。
    private static func isSingleLineDollarBlock(_ trimmedLine: String) -> Bool {
        guard trimmedLine.count > 4, trimmedLine.hasPrefix("$$"), trimmedLine.hasSuffix("$$") else { return false }
        let beforeClose = trimmedLine.dropLast(2)
        return !hasOddTrailingBackslashes(beforeClose)
    }

    private static func isClosingDollarFence(_ trimmedLine: String) -> Bool {
        guard trimmedLine.hasSuffix("$$") else { return false }
        let beforeClose = trimmedLine.dropLast(2)
        return !hasOddTrailingBackslashes(beforeClose)
    }

    private static func hasOddTrailingBackslashes<S: StringProtocol>(_ text: S) -> Bool {
        var count = 0
        for scalar in text.unicodeScalars.reversed() {
            if scalar == "\\" { count += 1 } else { break }
        }
        return (count & 1) == 1
    }

    /// 这个位置是否在代码块或 YAML 头里。
    public func isCode(at location: Int) -> Bool {
        range(containing: location) != nil
    }

    /// 包含这个位置的代码块（或 YAML 头）的区间；不在任何代码块里返回 nil。区间按位置有序，二分查找。
    public func range(containing location: Int) -> NSRange? {
        var low = 0
        var high = ranges.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = ranges[mid]
            if location < range.location {
                high = mid - 1
            } else if location >= NSMaxRange(range) {
                low = mid + 1
            } else {
                return range
            }
        }
        return nil
    }

    /// 文本改动之后，哪一段文字「是不是代码」可能和改动之前不同，需要重新套样式；没有返回 nil。
    ///
    /// `previous` 是改动之前的区间表，`edit` 是这期间的改动（可以是几次改动合成的）。
    /// 只是整体平移（在代码块前面打字）或者只在代码块里面打字，都不算变化。
    /// 改动之前的文字状态不会变（扫描是从前往后的），所以返回的范围从改动处开始，不会伸到上面去：
    /// 让上面的段落失效，TextKit 2 会重新估算视口外的高度，滚动位置就会乱跳。
    public func restyleRange(comparedTo previous: CodeBlockMap, edit: TextEdit) -> NSRange? {
        let mapped = previous.ranges.map { range -> NSRange in
            let start = edit.mapStart(range.location)
            let end = max(start, edit.mapEnd(NSMaxRange(range)))
            return NSRange(location: start, length: end - start)
        }
        if mapped == ranges { return nil }

        // 去掉首尾相同的区间，剩下的就是变了的
        var head = 0
        while head < mapped.count, head < ranges.count, mapped[head] == ranges[head] { head += 1 }
        var mappedTail = mapped.count - 1
        var currentTail = ranges.count - 1
        while mappedTail >= head, currentTail >= head, mapped[mappedTail] == ranges[currentTail] {
            mappedTail -= 1
            currentTail -= 1
        }
        var changed: [NSRange] = []
        if head <= mappedTail { changed += mapped[head...mappedTail] }
        if head <= currentTail { changed += ranges[head...currentTail] }
        guard let lowest = changed.map(\.location).min(), let highest = changed.map(NSMaxRange).max() else { return nil }

        let lower = max(lowest, edit.range.location)
        guard highest > lower else { return nil }
        return NSRange(location: lower, length: highest - lower)
    }
}
