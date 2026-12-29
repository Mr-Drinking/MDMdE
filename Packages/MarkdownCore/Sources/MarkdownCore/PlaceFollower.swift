// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 正文换了一份（原件在别处改过、另一个窗口在写、整篇换文字），原来看着的那一行、光标现在在哪儿。
///
/// 改动以外的，照增减的长度平移。改了不止一处时，`edit` 是从头一处到末一处，中间没改的也算在里面：
/// 落在里面的按内容认，不能一律当成被换掉了。
public struct PlaceFollower {
    /// 差在哪一段；两份一样时是 nil。
    public let edit: TextEdit?
    private let old: NSString, new: NSString
    private let oldLines: LineIndex, newLines: LineIndex
    /// `edit` 是改的人说的，不是比出来的：里面的都换掉了，不用再按内容认。
    private let isEditKnown: Bool

    /// `edit`：知道改了哪一段时给它。两节开头写得一样、删掉前一节，光比两份正文会以为删的是后面几行。和两份正文对不上的不用。
    public init(from old: String, to new: String, edit known: TextEdit? = nil) {
        let known = known.flatMap { Self.fits($0, old as NSString, new as NSString) ? $0 : nil }
        isEditKnown = known != nil
        edit = known ?? TextEdit(from: old, to: new)
        self.old = old as NSString
        self.new = new as NSString
        oldLines = LineIndex(text: old)
        newLines = LineIndex(text: new)
    }

    /// 顶端是第 `line` 行（0 基，带小数）。停在最顶的还停在最顶：前面加了东西，要从加的那里看起。
    /// 这一行没了，就停到它下面头一行还在的。
    public func line(_ line: Double) -> Double {
        guard let edit, line > 0 else { return line }
        let base = Int(line), fraction = line - Double(base), start = oldLines.utf16Offset(forZeroBasedLine: base)
        if start < edit.range.location { return line }
        if start >= edit.oldEnd { return Double(newLines.zeroBasedLine(atUTF16Offset: start + edit.changeInLength)) + fraction }
        if isEditKnown { return Double(newLines.zeroBasedLine(atUTF16Offset: NSMaxRange(edit.range))) }
        let now = whereabouts(of: base, in: edit)
        return now.isGone ? Double(now.line) : Double(now.line) + fraction
    }

    /// 光标、选区的一头。
    public func offset(_ offset: Int) -> Int {
        guard let edit else { return offset }
        if !isEditKnown, edit.range.location...edit.oldEnd ~= offset, let kept = offsetBeforeSameWords(offset) { return kept }
        guard offset > edit.range.location, offset < edit.oldEnd else { return edit.mapEnd(offset) }
        if isEditKnown { return NSMaxRange(edit.range) }
        let line = oldLines.zeroBasedLine(atUTF16Offset: offset), now = whereabouts(of: line, in: edit)
        // 只改了这一处：停到换上的字后面
        guard now.isRecognized else { return edit.mapEnd(offset) }
        // 这一行自己也改了，就停在行首：照原来那一列放，可能把一个字从中间切开
        let start = newLines.utf16Offset(forZeroBasedLine: now.line)
        return now.isSame ? start + offset - oldLines.utf16Offset(forZeroBasedLine: line) : start
    }

    /// 一行不多一行不少，光标后面到行尾的字又和原来一样（统一格式只改行首的缩进、项目符号）：跟着它们走。不是这样的为空。
    private func offsetBeforeSameWords(_ offset: Int) -> Int? {
        guard oldLines.lineCount == newLines.lineCount else { return nil }
        let line = oldLines.zeroBasedLine(atUTF16Offset: offset)
        func end(in text: NSString, _ lines: LineIndex) -> Int {
            var end = line + 1 < lines.lineCount ? lines.utf16Offset(forZeroBasedLine: line + 1) : text.length
            while end > lines.utf16Offset(forZeroBasedLine: line), [0x0A, 0x0D].contains(text.character(at: end - 1)) { end -= 1 }
            return end
        }
        let before = end(in: old, oldLines), now = end(in: new, newLines), moved = now - max(0, before - offset), start = newLines.utf16Offset(forZeroBasedLine: line)
        // 在行尾的，看最后一个字
        let from = min(offset, before - 1)
        guard before > oldLines.utf16Offset(forZeroBasedLine: line), now - (before - from) >= start, moved >= start, DocumentSaveSnapshot.sameText(
            old.substring(with: NSRange(location: from, length: before - from)), new.substring(with: NSRange(location: now - (before - from), length: before - from))
        ) else { return nil }
        return moved
    }

    /// 除了 `edit` 那一段，两份正文一个字不差。
    private static func fits(_ edit: TextEdit, _ old: NSString, _ new: NSString) -> Bool {
        let start = edit.range.location, end = edit.oldEnd
        guard start >= 0, edit.range.length >= 0, end >= start, end <= old.length, old.length + edit.changeInLength == new.length else { return false }
        return DocumentSaveSnapshot.sameText(old.substring(to: start), new.substring(to: start))
            && DocumentSaveSnapshot.sameText(old.substring(from: end), new.substring(from: NSMaxRange(edit.range)))
    }

    private struct Whereabouts {
        var line: Int
        /// 这一行原样还在。
        var isSame = false
        /// 这一行没了，`line` 是它下面头一行还在的。
        var isGone = false
        /// 改动那一段里还有认得出来的行：改了不止一处。
        var isRecognized = false
    }

    /// 改动那一段里的第 `line` 行现在在哪儿。内容两边都只出现一次的行认得准；认不准的（空行、重复的、改过的），
    /// 夹在上下两行认得准的之间，从上面那一行往下数同样多行。
    private func whereabouts(of line: Int, in edit: TextEdit) -> Whereabouts {
        let oldRange = oldLines.zeroBasedLine(atUTF16Offset: edit.range.location)...oldLines.zeroBasedLine(atUTF16Offset: edit.oldEnd)
        let newRange = newLines.zeroBasedLine(atUTF16Offset: edit.range.location)...newLines.zeroBasedLine(atUTF16Offset: NSMaxRange(edit.range))
        let before = Self.linesFoundOnce(in: old, oldLines, oldRange), after = Self.linesFoundOnce(in: new, newLines, newRange)
        // 一行都认不出时，就夹在紧挨着改动的前后两行之间
        var above = (old: oldRange.lowerBound - 1, new: newRange.lowerBound - 1), below = (old: oldRange.upperBound + 1, new: newRange.upperBound + 1)
        for (text, index) in before {
            guard let now = after[text] else { continue }
            if index <= line, index > above.old { above = (index, now) }
            if index > line, index < below.old { below = (index, now) }
        }
        var found = Whereabouts(line: 0, isRecognized: oldRange.contains(above.old) || oldRange.contains(below.old))
        if above.new < below.new {
            let steps = line - above.old, room = below.new - above.new
            found.line = above.new + min(steps, room)
            found.isGone = steps >= room
        } else {
            // 上下两行调换过次序：照近的那一行
            found.line = line - above.old < below.old - line ? above.new + line - above.old : below.new - below.old + line
        }
        found.line = min(max(0, found.line), newLines.lineCount - 1)
        found.isSame = Self.content(of: line, in: old, oldLines) == Self.content(of: found.line, in: new, newLines)
        return found
    }

    private static func linesFoundOnce(in text: NSString, _ lines: LineIndex, _ range: ClosedRange<Int>) -> [String: Int] {
        var found: [String: Int] = [:], repeated: Set<String> = []
        for line in range {
            let content = content(of: line, in: text, lines)
            guard !content.allSatisfy(\.isWhitespace), !repeated.contains(content) else { continue }
            if found.removeValue(forKey: content) == nil { found[content] = line } else { repeated.insert(content) }
        }
        return found
    }

    /// 这一行的字，不算换行。
    private static func content(of line: Int, in text: NSString, _ lines: LineIndex) -> String {
        let start = lines.lineStarts[line], end = line + 1 < lines.lineCount ? lines.lineStarts[line + 1] : text.length
        return text.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .newlines)
    }
}
