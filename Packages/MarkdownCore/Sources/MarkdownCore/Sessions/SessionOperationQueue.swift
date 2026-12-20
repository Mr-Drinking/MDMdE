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

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var owner: UUID?
    private var waiting: [Waiter] = []

    var isBusy: Bool { owner != nil }
    var isReentrant: Bool { owner.map(Self.held.contains) ?? false }

    /// 相邻且还没开始的保存共用一次失败结果；成功时不跳过后续等待者的状态复核，
    /// 避免交接间隙的新输入、冲突或断开被过时的true掩盖。中间有别的操作时不越过它合并。
    private final class Batch {
        var failed = false
    }
    private var pending: Batch?

    func save(_ action: @MainActor () async -> Bool) async -> Bool {
        guard !isReentrant, !Task.isCancelled else { return false }
        let batch = pending ?? Batch()
        pending = batch
        return await takeTurn(cancellable: true, cancelledValue: { false }) {
            if pending === batch { pending = nil }
            guard !Task.isCancelled else { return false }
            if batch.failed { return false }
            let result = await action()
            // 发起人取消不等于其他窗口也取消了；只共享未取消的失败结果。
            if !result, !Task.isCancelled { batch.failed = true }
            return result
        }
    }

    func run<T: Sendable>(
        cancellable: Bool = false, rejectingWith fallback: T, _ action: @MainActor () async -> T
    ) async -> T {
        guard !isReentrant else { return fallback }
        if cancellable, Task.isCancelled { return fallback }
        pending = nil
        return await takeTurn(cancellable: cancellable, cancelledValue: { fallback }, action)
    }

    private func takeTurn<T: Sendable>(
        cancellable: Bool = false,
        cancelledValue: (() -> T)? = nil,
        _ action: @MainActor () async -> T
    ) async -> T {
        if isBusy {
            if cancellable {
                guard !Task.isCancelled else { return cancelledValue!() }
                let waiterID = UUID()
                let granted = await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        if Task.isCancelled {
                            continuation.resume(returning: false)
                        } else {
                            waiting.append(Waiter(id: waiterID, continuation: continuation))
                        }
                    }
                } onCancel: {
                    Task.detached { @MainActor [weak self] in
                        self?.cancelWaiter(id: waiterID)
                    }
                }
                guard granted else { return cancelledValue!() }
            } else {
                _ = await withCheckedContinuation { continuation in
                    waiting.append(Waiter(id: UUID(), continuation: continuation))
                }
            }
        }
        let token = UUID()
        owner = token
        defer {
            // 交接期间也占着位置，新请求不能抢在被唤醒的等待者前面。
            if waiting.isEmpty { owner = nil }
            else { waiting.removeFirst().continuation.resume(returning: true) }
        }
        return await Self.$held.withValue(Self.held.union([token])) { await action() }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiting.remove(at: index)
        waiter.continuation.resume(returning: false)
    }
}
