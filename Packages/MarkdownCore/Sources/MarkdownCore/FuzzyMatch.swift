// SPDX-License-Identifier: GPL-3.0-only AND MIT
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
//
// 打的字和名字对不对得上、对得多好、对上了哪几个字。写链接时筛候选用（LinkCompletion.swift）。
// 移植自 VS Code 1.151.1 的 src/vs/base/common/filters.ts：fuzzyScore、fuzzyScoreGracefulAggressive 和它们用到的几个小函数，
// 选项照它筛补全列表时给的（boostFullMatch 开、firstMatchCanBeWeak 关）。算出来的分数、位置和它逐条一样，对照数据是用它的源码跑出来的
// （FuzzyMatchTests，scripts/gen-fuzzy-fixtures.mjs）。大小写按单个字转，不整串转：整串转可能变长，位置就错开了。
//
// 以下是原代码的版权声明与许可证（MIT），移植的部分照它分发；App 内声明见 LegalInfoView.swift：
//
// Copyright (c) 2015 - present Microsoft Corporation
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

public struct FuzzyMatch: Equatable, Sendable {
    /// 越大对得越好。
    public let score: Int
    /// 名字里对上的是第几个，按 UTF-16 数，从小到大。
    public let positions: [Int]

    /// 一串字，连同它的小写。太长的只留前面一截。
    struct Units: Sendable {
        fileprivate let raw: [UInt16]
        fileprivate let low: [UInt16]

        init(_ text: String) {
            var raw: [UInt16] = [], low: [UInt16] = []
            for scalar in text.unicodeScalars where raw.count <= maxLength {
                let units = Array(String(scalar).utf16), lowered = Array(scalar.properties.lowercaseMapping.utf16)
                raw += units
                low += lowered.count == units.count ? lowered : units
            }
            (self.raw, self.low) = (raw, low)
        }

        /// 第 `index` 个和它后面那个对调。
        fileprivate init(swapping index: Int, of other: Units) {
            var raw = other.raw, low = other.low
            raw.swapAt(index, index + 1)
            low.swapAt(index, index + 1)
            (self.raw, self.low) = (raw, low)
        }

        fileprivate func isUpper(_ index: Int) -> Bool { raw[index] != low[index] }
        fileprivate func isBlank(_ index: Int) -> Bool { index >= 0 && index < low.count && (low[index] == 0x20 || low[index] == 0x09) }

        fileprivate func isSeparator(_ index: Int) -> Bool {
            guard index >= 0, index < low.count else { return false }
            var value = UInt32(low[index])
            if UTF16.isLeadSurrogate(low[index]), index + 1 < low.count, UTF16.isTrailSurrogate(low[index + 1]) {
                value = 0x10000 + (value - 0xD800) << 10 + UInt32(low[index + 1]) - 0xDC00
            }
            return Self.separators.contains(value) || Self.isEmoji(value)
        }

        private static let separators = Set("_-. /\\'\":$<>()[]{}".unicodeScalars.map(\.value))

        /// 原代码的 isEmojiImprecise。
        private static func isEmoji(_ value: UInt32) -> Bool {
            switch value {
            case 0x1F1E6...0x1F1FF, 8986, 8987, 9200, 9203, 9728...10175, 11088, 11093, 127744...128591, 128640...128764, 128992...129008,
                 129280...129535, 129648...129782: true
            default: false
            }
        }
    }

    /// 打的字。按一次键要和几千个名字比，先拆好，不用每个名字都拆一遍。
    struct Query {
        fileprivate let typed: Units
        /// 相邻两个字打反了的几种。
        fileprivate let swapped: [Units]
        fileprivate let startsAnywhere: Bool

        init(_ text: String, startsAnywhere: Bool = false, allowsSwaps: Bool = true) {
            let typed = Units(text), units = typed.raw
            swapped = allowsSwaps && units.count >= 3
                ? (1..<min(7, units.count - 1)).filter { units[$0] != units[$0 + 1] }.map { Units(swapping: $0, of: typed) } : []
            (self.typed, self.startsAnywhere) = (typed, startsAnywhere)
        }
    }

    private enum Step { case match, left, leftLeft }

    /// 太长的只看前面这么多。
    static let maxLength = 128

    /// `typed` 里的字要按先后都在 `name` 里，中间可以隔着别的字；不分大小写，相邻两个字打反了也认。对不上、什么都没打为空。
    ///
    /// 头一个字要落在 `name` 的开头，或者紧跟在空格、`-`、`_`、`.` 这些后面。汉字之间没有空格，`startsAnywhere` 给真就不管这一条，
    /// 落在中间的分数低，排在后面。
    public init?(_ typed: String, in name: String, startsAnywhere: Bool = false) {
        self.init(Query(typed, startsAnywhere: startsAnywhere), in: Units(name))
    }

    init?(_ query: Query, in name: Units) {
        var best = Self.match(query.typed, name, query.startsAnywhere)
        for typed in query.swapped {
            guard let swapped = Self.match(typed, name, query.startsAnywhere), best.map({ swapped.score - 3 > $0.score }) ?? true else { continue }
            best = (swapped.score - 3, swapped.positions)
        }
        guard let best else { return nil }
        (score, positions) = best
    }

    private static func match(_ typed: Units, _ name: Units, _ startsAnywhere: Bool) -> (score: Int, positions: [Int])? {
        let count = min(maxLength, typed.raw.count), length = min(maxLength, name.raw.count)
        guard count > 0, count <= length else { return nil }

        // 每个字最左、最右能落在哪儿
        var first = [Int](), last = [Int](repeating: 0, count: count)
        for index in 0..<length where first.count < count && typed.low[first.count] == name.low[index] { first.append(index) }
        guard first.count == count else { return nil }
        var left = count - 1
        for index in (0..<length).reversed() where left >= 0 && typed.low[left] == name.low[index] {
            last[left] = index
            left -= 1
        }

        // 行是打的第几个字，列是名字里的第几个，都空出第 0 行、第 0 列
        let width = length + 1
        var table = [Int](repeating: 0, count: (count + 1) * width), run = table
        var steps = [Step](repeating: .match, count: (count + 1) * width)
        var startsWell = false

        /// 第 `row` 个字落在名字的第 `column` 个上得几分，字不一样为空。
        func score(_ row: Int, _ column: Int, startsRun: Bool) -> Int? {
            guard typed.low[row] == name.low[column] else { return nil }
            let exact = typed.raw[row] == name.raw[column] ? 7 : 5
            var score = 1, isGap = false
            if column == row {
                score = exact
            } else if name.isUpper(column), column == 0 || !name.isUpper(column - 1) {
                (score, isGap) = (exact, true)
            } else if name.isSeparator(column), column == 0 || !name.isSeparator(column - 1) {
                score = 5
            } else if name.isSeparator(column - 1) || name.isBlank(column - 1) {
                (score, isGap) = (5, true)
            }
            if score > 1, row == 0 { startsWell = true }
            isGap = isGap || name.isUpper(column) || name.isSeparator(column - 1) || name.isBlank(column - 1)
            if row == 0 {
                if column > 0 { score -= isGap ? 3 : 5 }
            } else if startsRun {
                score += isGap ? 2 : 0
            } else {
                score += isGap ? 0 : 1
            }
            if column + 1 == length { score -= isGap ? 3 : 5 }
            return score
        }

        for row in 1...count {
            for column in (first[row - 1] + 1)...(row < count ? last[row] : length) {
                let cell = row * width + column, above = cell - width - 1, index = column - 1
                let match = index > last[row - 1] ? nil : score(row - 1, index, startsRun: run[above] == 0).map { $0 + table[above] }
                let left = index > first[row - 1] ? table[cell - 1] - (run[cell - 1] > 0 ? 5 : 0) : nil
                let leftLeft = index > first[row - 1] + 1 && run[cell - 1] > 0 ? table[cell - 2] - (run[cell - 2] > 0 ? 5 : 0) : nil
                if let leftLeft, leftLeft >= left ?? .min, leftLeft >= match ?? .min {
                    (table[cell], steps[cell]) = (leftLeft, .leftLeft)
                } else if let left, left >= match ?? .min {
                    (table[cell], steps[cell]) = (left, .left)
                } else if let match {
                    (table[cell], steps[cell], run[cell]) = (match, .match, run[above] + 1)
                }
            }
        }
        guard startsWell || startsAnywhere else { return nil }

        // 从右下角往回走，找出每个字落在哪儿
        var total = table[count * width + length], positions = [Int]()
        var column = length, together = 0, end = 0
        for row in (1...count).reversed() {
            var found = column
            while found >= 1, steps[row * width + found] != .match { found -= steps[row * width + found] == .left ? 1 : 2 }
            // 后面的字已经连着对上了，能接着连就接着连
            if together > 1, typed.low[row - 1] == name.low[column - 1], !name.isUpper(found - 1), together + 1 > run[row * width + found] {
                found = column
            }
            together = found == column ? together + 1 : 1
            if end == 0 { end = found }
            positions.append(found - 1)
            column = found - 1
        }
        if length == count { total += 2 }
        return (total - (end - count), positions.reversed())
    }
}
