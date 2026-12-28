// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 在很多篇文稿的正文里查找。读的先后在 `DocumentSweep`。
@available(macOS 14, iOS 17, *)
public enum TextSearch {
    /// 有这个词的一篇。
    public struct Hit: Identifiable, Equatable, Sendable {
        public let path: WorkspacePath
        public let first: Line
        /// 第一处后面的，展开才看得见。
        public let others: [Line]
        /// 有这个词的行比 `linesPerDocument` 还多，再后面的没有列。
        public let isCutOff: Bool
        public var id: WorkspacePath { path }

        /// 文稿改名、挪走以后的同一篇。
        public func moved(to path: WorkspacePath) -> Hit { Hit(path: path, first: first, others: others, isCutOff: isCutOff) }
    }

    /// 有这个词的一行。同一行里有几次也只算一处。
    public struct Line: Identifiable, Equatable, Sendable {
        /// 从 1 数起。
        public let number: Int
        public let excerpt: Excerpt
        public var id: Int { number }
    }

    /// 命中的那一行里拿来显示的一截。只显示一行，命中的字太靠后时把前面截掉，让它露出来。
    public struct Excerpt: Equatable, Sendable {
        public let text: String
        /// `text` 里命中的字，按先后排，不重叠。
        public let matches: [Range<String.Index>]

        /// 命中的字前面最多留多宽，汉字算 2，西文算 1：最窄的手机上一行约 34。
        static let widthBefore = 16
        /// 后面最多留几个字：一段就是一行，长的有几万字，界面不用全排一遍。
        static let countAfter = 120

        /// 这一行里没有这个词时为空。不分大小写。
        init?(of line: Substring, finding needle: String) {
            guard let found = line.range(of: needle, options: .caseInsensitive, locale: .current) else { return nil }
            // 命中的可能是组合表情的后半个（👩‍💻里的💻），按整个算
            let first = line.rangeOfComposedCharacterSequences(for: found)
            // 往前数只在这一截里走：在整行里数，不在字的边界上时会退过行首，闪退
            let before = line[..<first.lowerBound]
            let lineStart = before.firstIndex { !$0.isWhitespace } ?? before.endIndex
            var start = before.endIndex, width = 0
            while start > lineStart {
                let previous = before.index(before: start)
                width += before[previous].isASCII ? 1 : 2
                if width > Self.widthBefore { break }
                start = previous
            }
            if start > lineStart {
                // 不从一个英文单词中间开始
                func isWord(_ character: Character) -> Bool { character.isASCII && (character.isLetter || character.isNumber) }
                if isWord(before[before.index(before: start)]), let end = before[start...].firstIndex(where: { !isWord($0) }) { start = end }
                start = before[start...].firstIndex { !$0.isWhitespace } ?? before.endIndex
            }
            let end = line.index(first.upperBound, offsetBy: Self.countAfter, limitedBy: line.endIndex) ?? line.endIndex
            let head = start > lineStart ? "…" : "", tail = end < line.endIndex ? "…" : ""
            let text = head + line[start..<end] + tail
            self.text = text

            // 省略号是另加的，不算命中
            var matches: [Range<String.Index>] = [], rest = text.index(text.startIndex, offsetBy: head.count)
            let last = text.index(text.endIndex, offsetBy: -tail.count)
            while rest < last, let match = text.range(of: needle, options: .caseInsensitive, range: rest..<last, locale: .current) {
                let whole = text.rangeOfComposedCharacterSequences(for: match)
                matches.append(whole)
                rest = whole.upperBound
            }
            self.matches = matches
        }
    }

    public struct Report: Equatable, Sendable {
        /// 按路径的先后排。
        public var hits: [Hit] = []
        /// 读不出的有几篇。它们里面有没有，不知道。找够 `limit` 篇就停了，后面的没有看，这时数不全。
        public var unread = 0

        public init(hits: [Hit] = [], unread: Int = 0) {
            self.hits = hits
            self.unread = unread
        }
    }

    /// 最多给多少篇。按篇数，不按处数：按处数的话，一篇长文就占满了，后面的文稿查都不查。
    public static let limit = 200
    /// 一篇最多列多少处。很大的文本文件里搜一个字，能有几万行。
    public static let linesPerDocument = 200

    /// 按路径的先后，一次次交出目前找到的全部；都读完了结束。不再要了（任务取消），在读的一起取消。
    /// `patience`：一处这么久没有回应就不等了，见 `DocumentSweep.results`。`read`：读一篇的正文，读不出为空，取消了要马上返回。
    public static func reports(
        for needle: String, in sources: [DocumentSweep.Source], names: ExternalFolderNames, patience: Duration? = nil,
        reading read: @escaping @Sendable (WorkspacePath) async -> String?
    ) -> AsyncMapSequence<AsyncStream<[Report]>, Report> {
        DocumentSweep.results(in: sources, names: names, limit: limit, counting: \.hits.count, patience: patience, reading: read) { path, text in
            guard let text else { return [Report(unread: 1)] }
            return hit(for: needle, in: text, at: path).map { [Report(hits: [$0])] } ?? []
        }.map { reports in
            Report(hits: Array(reports.flatMap(\.hits).prefix(limit)), unread: reports.reduce(0) { $0 + $1.unread })
        }
    }

    /// 正文里有这个词的各行，不分大小写。一行都没有时为空。
    static func hit(for needle: String, in text: String, at path: WorkspacePath) -> Hit? {
        var lines: [Line] = [], isCutOff = false
        for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            guard let excerpt = Excerpt(of: line, finding: needle) else { continue }
            isCutOff = lines.count == linesPerDocument
            if isCutOff { break }
            lines.append(Line(number: index + 1, excerpt: excerpt))
        }
        return lines.first.map { Hit(path: path, first: $0, others: Array(lines.dropFirst()), isCutOff: isCutOff) }
    }
}
