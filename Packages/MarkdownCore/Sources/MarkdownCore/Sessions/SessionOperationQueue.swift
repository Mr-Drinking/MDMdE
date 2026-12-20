// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 每个会话独有。等待者轮到时继续在自己的任务里执行，取消信号能传到写入前。
@MainActor
final class SessionOperationQueue {
    @TaskLocal private static var held: Set<UUID> = []

    // 同步回调不会等待队列。回调里另起的共享、拷贝等任务必须能排队，不能继承这次操作的占用标记。
    nonisolated static func inSynchronousCallback<T>(_ body: () -> T) -> T {
        $held.withValue([], operation: body)
    }

    private var owner: UUID?
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var isBusy: Bool { owner != nil }
    var isReentrant: Bool { owner.map(Self.held.contains) ?? false }

    /// 相邻且还没开始的保存共用一次结果（包括失败）。中间有别的操作时不能越过它合并。
    private final class Batch {
        var result: Bool?
    }
    private var pending: Batch?

    func save(_ action: @MainActor () async -> Bool) async -> Bool {
        guard !isReentrant, !Task.isCancelled else { return false }
        let batch = pending ?? Batch()
        pending = batch
        return await takeTurn {
            if pending === batch { pending = nil }
            guard !Task.isCancelled else { return false }
            if let result = batch.result { return result }
            let result = await action()
            // 发起人取消不等于其他窗口也取消了。
            if !Task.isCancelled { batch.result = result }
            return result
        }
    }

    func run<T: Sendable>(rejectingWith fallback: T, _ action: @MainActor () async -> T) async -> T {
        guard !isReentrant else { return fallback }
        pending = nil
        return await takeTurn(action)
    }

    private func takeTurn<T: Sendable>(_ action: @MainActor () async -> T) async -> T {
        if isBusy {
            await withCheckedContinuation { waiting.append($0) }
        }
        let token = UUID()
        owner = token
        defer {
            // 交接期间也占着位置，新请求不能抢在被唤醒的等待者前面。
            if waiting.isEmpty { owner = nil }
            else { waiting.removeFirst().resume() }
        }
        return await Self.$held.withValue(Self.held.union([token])) { await action() }
    }
}
