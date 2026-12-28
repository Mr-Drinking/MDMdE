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
        public let path: WorkspacePath
        public let text: String?

        public init(path: WorkspacePath, text: String?) {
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
    ///   - names: 外部文件夹各叫什么，先后照它们的名字。
    ///   - isFirst: 哪些先看，找到的也排在前面，它们之间照路径的先后。前面的都开始读了，才轮到剩下的。
    ///   - size: 一个算 `limit` 里的几个。算 0 个的有多少交多少。
    ///   - time: 最多看这么久，到时限就交出已经找到的、马上结束，不等在读、在看的那几篇。不给就等到都看完。
    ///   - patience: 一处（`WorkspacePath.location`）这么久没有回应，在等的都当作读不出；要是开始等以后一篇都没读到，那里剩下的也不再去读。
    ///     一直有回应的不算，读得多慢都等：排在后面的要等前面的读完。不给就一直等。两个时限都不算 App 挂起的时候（`AwakeTime`）。
    ///   - read: 读一篇的正文，读不出为空，取消了要马上返回。
    ///   - look: 从一篇的正文里找要的东西。读不出的，正文是空的。
    public static func results<Item: Sendable>(
        in sources: [Source], names: ExternalFolderNames, startingWith isFirst: @escaping @Sendable (_ path: WorkspacePath) -> Bool = { _ in false },
        limit: Int = .max, counting size: @escaping @Sendable (Item) -> Int = { _ in 1 }, within time: Duration? = nil, patience: Duration? = nil,
        reading read: @escaping @Sendable (WorkspacePath) async -> String?,
        looking look: @escaping @Sendable (_ path: WorkspacePath, _ text: String?) async -> [Item]
    ) -> AsyncStream<[Item]> {
        AsyncStream { continuation in
            let task = Task { await run(sources, names, isFirst, limit, size, time, patience, read, look, continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 醒着过了多久，靠一直有人来报时。App 挂起时钟照走，读却停着，照钟算的话一回来就当成等够了，好好的几处全都放弃。
    /// `SuspendingClock` 只在整台设备睡眠时才停。
    struct AwakeTime {
        private(set) var elapsed = Duration.zero
        private var last: ContinuousClock.Instant

        init(at now: ContinuousClock.Instant) { last = now }

        /// 隔得比这还久的，是挂起了，或者忙得顾不上，不全算。
        mutating func tick(at now: ContinuousClock.Instant) {
            elapsed += min(last.duration(to: now), .seconds(1))
            last = now
        }
    }

    private enum Event<Item: Sendable> {
        case tick
        /// 有回应了，读不出也算。往下是看，看得慢不算读得慢
        case answered(Int)
        case looked(Int, [Item], isGivenUp: Bool)
    }

    private static func run<Item: Sendable>(
        _ sources: [Source], _ names: ExternalFolderNames, _ isFirst: @Sendable (WorkspacePath) -> Bool, _ limit: Int, _ size: @Sendable (Item) -> Int, _ time: Duration?, _ patience: Duration?,
        _ read: @escaping @Sendable (WorkspacePath) async -> String?,
        _ look: @escaping @Sendable (WorkspacePath, String?) async -> [Item], _ results: AsyncStream<[Item]>.Continuation
    ) async {
        var timeAwake = AwakeTime(at: .now)
        let ordered = sources.map { (source: $0, isFirst: isFirst($0.path), order: ShownPath.ListingOrder(names.shown($0.path))) }.sorted {
            $0.isFirst == $1.isFirst ? $0.order.isBefore($1.order) : $0.isFirst
        }.map(\.source)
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
            /// 还没有回应的，各从什么时候开始等；等不及、当作读不出的
            var waiting: [Int: Duration] = [:], givenUp: Set<Int> = []
            /// 每一处最近一次有回应是什么时候；整个不回应的几处
            var lastAnswers: [WorkspacePath: Duration] = [:], silent: Set<WorkspacePath> = []
            func giveUp(on index: Int) {
                let path = ordered[index].path
                waiting[index] = nil
                givenUp.insert(index)
                group.addTask { feed.yield(.looked(index, await look(path, nil), isGivenUp: true)) }
            }
            func giveUpOnSilentPlaces() {
                guard let patience else { return }
                for (index, start) in waiting {
                    let place = ordered[index].path.location, answer = lastAnswers[place]
                    guard timeAwake.elapsed - max(start, answer ?? start) >= patience else { continue }
                    // 开始等它以后，别的有回应的，只是这一篇卡住了
                    if answer.map({ $0 < start }) ?? true { silent.insert(place) }
                    giveUp(on: index)
                }
            }
            func readMore() {
                let now = ContinuousClock.now
                var busy = reading.values.count { $0.duration(to: now) < slowRead }
                while next < ordered.count, busy < concurrentReads, total < limit, !Task.isCancelled {
                    let index = next, source = ordered[index]
                    next += 1
                    if source.text == nil, !silent.isEmpty, silent.contains(source.path.location) {
                        // 没有真的去读，不占位置
                        reading[index] = now - slowRead
                        giveUp(on: index)
                        continue
                    }
                    reading[index] = now
                    busy += 1
                    if source.text == nil { waiting[index] = timeAwake.elapsed }
                    group.addTask {
                        var text = source.text
                        if text == nil {
                            text = await read(source.path)
                            feed.yield(.answered(index))
                        }
                        feed.yield(.looked(index, await look(source.path, text), isGivenUp: false))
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
                    case .tick:
                        timeAwake.tick(at: .now)
                        giveUpOnSilentPlaces()
                        publishNews()
                    case .answered(let index):
                        waiting[index] = nil
                        lastAnswers[ordered[index].path.location] = timeAwake.elapsed
                    // 等不及以后才读到的，不算了
                    case .looked(let index, _, isGivenUp: false) where givenUp.contains(index): break
                    case .looked(let index, let items, _):
                        reading[index] = nil
                        if !items.isEmpty {
                            found[index] = items
                            total += items.reduce(0) { $0 + size($1) }
                            hasNews = true
                        }
                    }
                    if let time, timeAwake.elapsed >= time { break }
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
