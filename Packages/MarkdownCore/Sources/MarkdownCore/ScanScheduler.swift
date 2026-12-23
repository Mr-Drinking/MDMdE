// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文件索引分成几份（本机文稿目录、iCloud 容器、每个外部文件夹），各扫各的。这里只管先后，不知道扫的是什么：
//   · 一份同时只扫一次。扫着的时候又要求扫的，合成一次排在后面：在扫的那一次可能没看到刚才的改动；
//   · 一份卡住，只有等它的人等着，别的份照常；
//   · 每一次都有依据（iCloud 容器的代次、外部文件夹的书签）。扫着的时候依据变了，这一次就不作数：不等它回来，
//     马上按新的重扫，等着的人改等新的这一次。所以提供器卡住，挡不住换地址、移除文件夹、关掉 iCloud；
//   · 依据没有了（文件夹移除了），等着的人马上放行；
//   · 等的人可以带一张票：票作废了（iCloud 换了代次）马上放行，不等扫描，别的人照样等着。

import Foundation

/// 分份扫描的先后。
@available(macOS 15, iOS 18, *)
@MainActor
public final class ScanScheduler<Part: Hashable & Sendable, Basis: Equatable & Sendable, Output: Sendable> {
    private struct Queue {
        /// 要求到第几号、扫完到第几号。等的人记着自己要等到第几号。
        var requested = 0
        var finished = 0
        var running: (number: Int, basis: Basis)?
        var waiters: [(number: Int, ticket: UUID?, resume: CheckedContinuation<Void, Never>)] = []
    }

    private var queues: [Part: Queue] = [:]
    /// 各份共用、只增不减：移除了又挂回来的，不作数的旧扫描回来也对不上号。
    private var issued = 0
    private let basis: @MainActor (Part) -> Basis?
    private let scan: @MainActor (Part, Basis) async -> Output
    private let apply: @MainActor (Part, Output) -> Void

    /// - `basis`：这一份现在该按什么扫；这一份没有了为 nil。
    /// - `scan`：扫一次。费时的部分自己挪到后台，可以一直不回来。
    /// - `apply`：扫完、依据没变，把结果换上。
    public init(
        basis: @escaping @MainActor (Part) -> Basis?,
        scan: @escaping @MainActor (Part, Basis) async -> Output,
        apply: @escaping @MainActor (Part, Output) -> Void
    ) {
        self.basis = basis
        self.scan = scan
        self.apply = apply
    }

    /// 要求重新扫这一份，不等。返回要等到第几号，交给 `wait`。
    @discardableResult
    public func request(_ part: Part) -> Int {
        guard let current = basis(part) else {
            queues.removeValue(forKey: part)?.waiters.forEach { $0.resume.resume() }
            return 0
        }
        var queue = queues[part] ?? Queue()
        if let running = queue.running, running.basis == current {
            if queue.requested == running.number { queue.requested = nextNumber() }
            queues[part] = queue
        } else {
            queue.requested = nextNumber()
            queue.running = (queue.requested, current)
            queues[part] = queue
            start(part, queue.requested, current)
        }
        return queue.requested
    }

    /// 等这一份扫到第 `number` 号，或者这一份没有了，或者票作废了（`giveUp`）。
    public func wait(for part: Part, until number: Int, ticket: UUID? = nil) async {
        guard let queue = queues[part], queue.finished < number else { return }
        await withCheckedContinuation { queues[part]?.waiters.append((number, ticket, $0)) }
    }

    /// 票作废了：拿着它等的人马上放行。扫描照常，不拿票的、拿别的票的照样等着。
    public func giveUp(_ ticket: UUID) {
        for part in Array(queues.keys) {
            let released = queues[part]?.waiters.filter { $0.ticket == ticket } ?? []
            queues[part]?.waiters.removeAll { $0.ticket == ticket }
            released.forEach { $0.resume.resume() }
        }
    }

    /// 重新扫这几份，等它们都换上。
    public func rescan(_ parts: some Collection<Part>) async {
        for (part, number) in parts.map({ ($0, request($0)) }) { await wait(for: part, until: number) }
    }

    private func nextNumber() -> Int {
        issued += 1
        return issued
    }

    private func start(_ part: Part, _ number: Int, _ basis: Basis) {
        // 不算在要求扫描的那笔文件操作里：它停住了，扫描、换上和由此引起的事都照常
        FileOperation.$current.withValue(nil) {
            _ = Task { [weak self, scan] in
                let output = await scan(part, basis)
                self?.finish(part, number, output)
            }
        }
    }

    private func finish(_ part: Part, _ number: Int, _ output: Output) {
        // 不作数的那几次回来得晚，不理它
        guard let running = queues[part]?.running, running.number == number else { return }
        guard basis(part) == running.basis else {
            request(part)
            return
        }
        apply(part, output)
        // 换上的那一下可能又要求了扫描，或者把这一份移除了
        guard var queue = queues[part], queue.running?.number == number else { return }
        queue.running = nil
        queue.finished = number
        let done = queue.waiters.filter { $0.number <= number }
        queue.waiters.removeAll { $0.number <= number }
        queues[part] = queue
        if queue.requested > number, let next = basis(part) {
            queues[part]?.running = (queue.requested, next)
            start(part, queue.requested, next)
        }
        done.forEach { $0.resume.resume() }
    }
}
