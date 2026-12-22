// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 在很多篇文稿的正文里查找。同时读几篇，读到一篇出一篇；读得慢的让出位置，一篇卡在提供器上不挡着别的。
/// 磁盘怎么读由调用方给，这里只管先后。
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

    /// 要查的一篇。打开着的给编辑器里的正文，`text` 为空的要读盘。
    public struct Source: Sendable {
        public let path: String
        public let text: String?

        public init(path: String, text: String?) {
            self.path = path
            self.text = text
        }
    }

    /// 最多给多少处。
    public static let limit = 200
    /// 同时读几篇。
    static let concurrentReads = 8
    /// 读了这么久还没读到，就不再占位置，接着读别的；它读到了照样算。
    static let slowRead = Duration.seconds(1)
    /// 隔这么久交出一次新找到的，不逐篇刷新界面。
    static let publishInterval = Duration.milliseconds(100)

    /// 按路径的先后，一次次交出目前找到的全部；都读完了结束。不再要了（任务取消），在读的一起取消。
    /// `read`：读一篇的正文，读不出为空，取消了要马上返回。
    public static func hits(
        for needle: String, in sources: [Source], reading read: @escaping @Sendable (String) async -> String?
    ) -> AsyncStream<[Hit]> {
        AsyncStream { continuation in
            let task = Task {
                await run(needle, sources, read) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private enum Event {
        case tick
        case read(Int, [Hit])
    }

    private static func run(
        _ needle: String, _ sources: [Source], _ read: @escaping @Sendable (String) async -> String?, _ publish: ([Hit]) -> Void
    ) async {
        let ordered = sources.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let (events, feed) = AsyncStream<Event>.makeStream()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(for: publishInterval)
                    feed.yield(.tick)
                }
            }
            var next = 0
            var reading: [Int: ContinuousClock.Instant] = [:]
            var found: [Int: [Hit]] = [:]
            var total = 0
            // 第一次交出的可能是空的：上一个词的结果到此为止
            var hasNews = true
            func add(_ hits: [Hit], at index: Int) {
                guard !hits.isEmpty else { return }
                found[index] = hits
                total += hits.count
                hasNews = true
            }
            func readMore() {
                let now = ContinuousClock.now
                var busy = reading.values.count { $0.duration(to: now) < slowRead }
                while next < ordered.count, busy < concurrentReads, total < limit, !Task.isCancelled {
                    let index = next, source = ordered[index]
                    next += 1
                    if let text = source.text {
                        add(matches(for: needle, in: text, at: source.path), at: index)
                        continue
                    }
                    reading[index] = now
                    busy += 1
                    group.addTask {
                        let text = await read(source.path)
                        feed.yield(.read(index, text.map { matches(for: needle, in: $0, at: source.path) } ?? []))
                    }
                }
            }
            func publishNews() {
                guard hasNews else { return }
                hasNews = false
                publish(Array(found.sorted { $0.key < $1.key }.flatMap(\.value).prefix(limit)))
            }

            readMore()
            if !reading.isEmpty {
                for await event in events {
                    switch event {
                    case .tick: publishNews()
                    case .read(let index, let hits):
                        reading[index] = nil
                        add(hits, at: index)
                    }
                    readMore()
                    if reading.isEmpty || total >= limit { break }
                }
            }
            if !Task.isCancelled { publishNews() }
            group.cancelAll()
        }
    }

    /// 正文里有这个词的各行，不分大小写。
    static func matches(for needle: String, in text: String, at path: String) -> [Hit] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().compactMap { index, line in
            line.localizedCaseInsensitiveContains(needle) ? Hit(path: path, lineNumber: index + 1, line: String(line)) : nil
        }
    }
}
