// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 在很多篇文稿的正文里查找。读的先后在 `DocumentSweep`。
@available(macOS 14, iOS 17, *)
public enum TextSearch {
    public struct Hit: Identifiable, Equatable, Sendable {
        public let path: String
        /// 从 1 数起。
        public let lineNumber: Int
        public let line: String
        public var id: String { "\(path)#\(lineNumber)" }

        public init(path: String, lineNumber: Int, line: String) {
            self.path = path
            self.lineNumber = lineNumber
            self.line = line
        }
    }

    public struct Report: Equatable, Sendable {
        /// 按路径的先后排。
        public var hits: [Hit] = []
        /// 读不出的有几篇。它们里面有没有，不知道。找够 `limit` 处就停了，后面的没有看，这时数不全。
        public var unread = 0

        public init(hits: [Hit] = [], unread: Int = 0) {
            self.hits = hits
            self.unread = unread
        }
    }

    /// 最多给多少处。
    public static let limit = 200

    /// 按路径的先后，一次次交出目前找到的全部；都读完了结束。不再要了（任务取消），在读的一起取消。
    /// `read`：读一篇的正文，读不出为空，取消了要马上返回。
    public static func reports(
        for needle: String, in sources: [DocumentSweep.Source], reading read: @escaping @Sendable (String) async -> String?
    ) -> AsyncMapSequence<AsyncStream<[Report]>, Report> {
        DocumentSweep.results(in: sources, limit: limit, counting: \.hits.count, reading: read) { path, text in
            guard let text else { return [Report(unread: 1)] }
            let hits = matches(for: needle, in: text, at: path)
            return hits.isEmpty ? [] : [Report(hits: hits)]
        }.map { reports in
            Report(hits: Array(reports.flatMap(\.hits).prefix(limit)), unread: reports.reduce(0) { $0 + $1.unread })
        }
    }

    /// 正文里有这个词的各行，不分大小写。
    static func matches(for needle: String, in text: String, at path: String) -> [Hit] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().compactMap { index, line in
            line.localizedCaseInsensitiveContains(needle) ? Hit(path: path, lineNumber: index + 1, line: String(line)) : nil
        }
    }
}
