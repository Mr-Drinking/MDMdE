// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 在后台一篇篇看很多文稿的正文。同时读几篇，读到一篇看一篇；读得慢的让出位置，一篇卡在提供器上不挡着别的。
/// 全局搜索、反向链接、断链检查都用它。磁盘怎么读由调用方给，这里只管先后。
@available(macOS 14, iOS 17, *)
public enum DocumentSweep {
    /// 要看的一篇。打开着的给编辑器里的正文，`text` 为空的要读盘。
    public struct Source: Sendable {
        public let path: String
        public let text: String?

        public init(path: String, text: String?) {
            self.path = path
            self.text = text
        }
    }

    /// 同时读几篇。
    static let concurrentReads = 8
    /// 读了这么久还没读到，就不再占位置，接着读别的；它读到了照样算。
    static let slowRead = Duration.seconds(1)
    /// 隔这么久交出一次新找到的，不逐篇刷新界面。
    static let publishInterval = Duration.milliseconds(100)

    /// 按路径的先后，一次次交出目前找到的全部；都看完了，或者找够 `limit` 个就结束。不再要了（任务取消），在读的一起取消。
    /// - Parameters:
    ///   - size: 一个算 `limit` 里的几个。算 0 个的有多少交多少。
    ///   - time: 最多看这么久，到时限就交出已经找到的、马上结束，不等在读、在看的那几篇。不给就等到都看完。
    ///   - read: 读一篇的正文，读不出为空，取消了要马上返回。
    ///   - look: 从一篇的正文里找要的东西。读不出的，正文是空的。
    public static func results<Item: Sendable>(
        in sources: [Source], limit: Int = .max, counting size: @escaping @Sendable (Item) -> Int = { _ in 1 }, within time: Duration? = nil,
        reading read: @escaping @Sendable (String) async -> String?,
        looking look: @escaping @Sendable (_ path: String, _ text: String?) async -> [Item]
    ) -> AsyncStream<[Item]> {
        AsyncStream { continuation in
            let task = Task { await run(sources, limit, size, time, read, look, continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private enum Event<Item: Sendable> {
        case tick
        case looked(Int, [Item])
    }

    private static func run<Item: Sendable>(
        _ sources: [Source], _ limit: Int, _ size: @Sendable (Item) -> Int, _ time: Duration?,
        _ read: @escaping @Sendable (String) async -> String?,
        _ look: @escaping @Sendable (String, String?) async -> [Item], _ results: AsyncStream<[Item]>.Continuation
    ) async {
        let start = ContinuousClock.now
        let ordered = sources.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let (events, feed) = AsyncStream<Event<Item>>.makeStream()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(for: publishInterval)
                    feed.yield(.tick)
                }
            }
            var next = 0
            var reading: [Int: ContinuousClock.Instant] = [:]
            var found: [Int: [Item]] = [:]
            var total = 0
            // 第一次交出的可能是空的：上一次的结果到此为止
            var hasNews = true
            func readMore() {
                let now = ContinuousClock.now
                var busy = reading.values.count { $0.duration(to: now) < slowRead }
                while next < ordered.count, busy < concurrentReads, total < limit, !Task.isCancelled {
                    let index = next, source = ordered[index]
                    next += 1
                    reading[index] = now
                    busy += 1
                    group.addTask {
                        let text = if let text = source.text { text } else { await read(source.path) }
                        feed.yield(.looked(index, await look(source.path, text)))
                    }
                }
            }
            func publishNews() {
                guard hasNews else { return }
                hasNews = false
                var left = limit
                results.yield(found.sorted { $0.key < $1.key }.flatMap(\.value).filter { item in
                    let size = size(item)
                    defer { left -= size }
                    return size == 0 || left > 0
                })
            }

            readMore()
            if !reading.isEmpty {
                for await event in events {
                    switch event {
                    case .tick: publishNews()
                    case .looked(let index, let items):
                        reading[index] = nil
                        if !items.isEmpty {
                            found[index] = items
                            total += items.reduce(0) { $0 + size($1) }
                            hasNews = true
                        }
                    }
                    if let time, start.duration(to: .now) >= time { break }
                    readMore()
                    // 够数了：开着的不用读盘，等它们看完，留下的总是排在前面的那几篇；在读的不等
                    if reading.isEmpty || total >= limit && !reading.keys.contains(where: { ordered[$0].text != nil }) { break }
                }
            }
            if !Task.isCancelled { publishNews() }
            // 先结束，要的人不用等下面收尾：在算的取消不了，要等它算完
            results.finish()
            group.cancelAll()
        }
    }
}
