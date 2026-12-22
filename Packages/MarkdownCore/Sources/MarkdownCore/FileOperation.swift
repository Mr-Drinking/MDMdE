// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 用户发起的一笔文件操作（改名、移动、导入……），做到哪了，还停不停得下来。
//
// 里面每一步要改磁盘之前都先问它（`FileCoordination`）：停住了的不放行，放行了的记着正在改。所以：
//   · `cancel()` 返回 true，这笔操作从此不会再动磁盘，哪怕它还停在列目录这类停不下来的等待上。它占着的文稿、
//     界面上的转圈当场就能放开，不用等它回来；
//   · 返回 false 是来不及了：正在改，或者这一项已经改过一步。照常做完，结果照实算数。
// 一项里改过一步就不再停：同名替换移走了原件，新的一定要放进去。一次做几项的，每一项开始前又停得下来（`beginItem`）。
// 不能半途停的那些协调（`cancellable: false`，会话写副本等）不归它管，停住了照样做完。

import Synchronization

@available(macOS 15, iOS 18, *)
public final class FileOperation: Sendable {
    /// 正在做的是哪一笔，里面的每一步协调自己取。
    @TaskLocal public static var current: FileOperation?

    private struct State {
        var task: Task<Void, Never>?
        var changing = 0
        var hasChanged = false
        var isCancelled = false
        var isOver = false
        var releases: [@MainActor @Sendable () -> Void] = []

        var canCancel: Bool { changing == 0 && !hasChanged && !isCancelled && !isOver }
    }

    private let state = Mutex(State())
    private let onChange: @Sendable () -> Void

    /// `onChange`：停不停得下来可能变了。可能在任何线程上叫。
    public init(onChange: @escaping @Sendable () -> Void = {}) { self.onChange = onChange }

    /// 开始做。只叫一次。
    @MainActor @discardableResult
    public func start(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let task = Task {
            await Self.$current.withValue(self) { await work() }
            end()
        }
        state.withLock { $0.task = task }
        return task
    }

    public var canCancel: Bool { state.withLock { $0.canCancel } }
    public var isCancelled: Bool { state.withLock { $0.isCancelled } }

    /// 停下来。返回停住了没有。
    @MainActor
    public func cancel() -> Bool {
        let stopped = state.withLock { state -> State? in
            guard state.canCancel else { return nil }
            state.isCancelled = true
            defer { state.releases = [] }
            return state
        }
        guard let stopped else { return false }
        stopped.task?.cancel()
        for release in stopped.releases { release() }
        onChange()
        return true
    }

    /// 停住的那一刻要放开的，比如被它占着的文稿。已经停住了的当场就放。
    @MainActor
    func whenCancelled(_ release: @escaping @MainActor @Sendable () -> Void) {
        let isCancelled = state.withLock { state in
            if !state.isCancelled { state.releases.append(release) }
            return state.isCancelled
        }
        if isCancelled { release() }
    }

    /// 一次做几项的，轮到下一项：它还没开始改，又停得下来。
    public func beginItem() {
        state.withLock { $0.hasChanged = false }
        onChange()
    }

    /// 做完了。里面另起的任务可能还带着它，从此不再拦谁。
    private func end() {
        state.withLock {
            $0.isOver = true
            $0.task = nil
            $0.releases = []
        }
        onChange()
    }

    /// 要改磁盘了，返回放不放行。放行了要配一次 `leave`。
    func enter() -> Bool {
        let isAllowed = state.withLock { state in
            guard !state.isCancelled || state.isOver else { return false }
            state.changing += 1
            return true
        }
        if isAllowed { onChange() }
        return isAllowed
    }

    func leave(changed: Bool) {
        state.withLock {
            $0.changing -= 1
            if changed { $0.hasChanged = true }
        }
        onChange()
    }
}
