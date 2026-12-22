// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

#if canImport(Darwin)
import Foundation
import Synchronization
@testable import MarkdownCore

@available(macOS 15, iOS 18, *)
final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    @discardableResult func add() -> Int { count.withLock { $0 += 1; return $0 } }
}

/// 只开一次的门。协调块在队列的线程上同步等，测试在任务里异步等。
final class Gate: @unchecked Sendable {
    private let group = DispatchGroup()
    private let lock = NSLock()
    private var isOpen = false

    init() { group.enter() }

    func open() {
        lock.withLock {
            guard !isOpen else { return }
            isOpen = true
            group.leave()
        }
    }

    func wait() { _ = group.wait(timeout: .now() + 10) }

    func opened() async {
        await withCheckedContinuation { continuation in
            group.notify(queue: .global()) { continuation.resume() }
        }
    }
}

/// 假协调器的剧本：系统什么时候回、怎么回。协调器本身不能跨线程传，在用的地方现做一个（`coordinator()`）。
@available(macOS 15, iOS 18, *)
final class Script: Sendable {
    enum Reply: Sendable { case grant, grantTwice, fail(CocoaError), hold }
    typealias Accessor = @Sendable ((any Error)?) -> Void

    private struct State {
        var accessor: Accessor?
        var isReleased = false
        var cancellations = 0
        var announcements: [String] = []
        var duringRegistration: (@Sendable () -> Void)?
    }

    private let reply: Reply
    private let state = Mutex(State())
    private let registered = Gate()
    private let replies = OperationQueue()

    init(_ reply: Reply) { self.reply = reply }

    func coordinator() -> NSFileCoordinator { ScriptedCoordinator(self) }

    var cancellations: Int { state.withLock { $0.cancellations } }
    var announcements: [String] { state.withLock { $0.announcements } }

    /// 系统还没登记好的那一刻执行。
    func duringRegistration(_ action: @escaping @Sendable () -> Void) {
        state.withLock { $0.duringRegistration = action }
    }

    func register(_ accessor: @escaping Accessor) {
        state.withLock { $0.duringRegistration }?()
        switch reply {
        case .grant:
            replies.addOperation { accessor(nil) }
        case .grantTwice:
            replies.addOperation { accessor(nil) }
            replies.addOperation { accessor(nil) }
        case .fail(let error):
            replies.addOperation { accessor(error) }
        case .hold:
            let isReleased = state.withLock { state in
                state.accessor = accessor
                return state.isReleased
            }
            if isReleased { release() }
        }
        registered.open()
    }

    /// 只记数、不回复，相当于提供器不理会取消。
    func cancel() { state.withLock { $0.cancellations += 1 } }

    func announce(_ what: String, _ from: URL, _ to: URL) {
        state.withLock { $0.announcements.append("\(what) \(from.lastPathComponent) 到 \(to.lastPathComponent)") }
    }

    /// 让挂着的请求拿到访问。还没登记就先记着，登记时马上给。
    func release() {
        let accessor = state.withLock { state in
            state.isReleased = true
            defer { state.accessor = nil }
            return state.accessor
        }
        if let accessor { replies.addOperation { accessor(nil) } }
    }

    func waitUntilRegistered() async { await registered.opened() }

    /// 登记之前就取消了的不会再来登记，等到请求自己结束也算。
    func waitUntilRegistered(or task: Task<Int, any Error>) async {
        let done = Gate(), registered = registered
        Task { await registered.opened(); done.open() }
        Task { _ = await task.result; done.open() }
        await done.opened()
        registered.open()
    }

    /// 等已经发出的回复都跑完。登记那一步可能还在队列里，先等它过去。
    func settle() async {
        await FileCoordination.settleForTesting()
        await withCheckedContinuation { continuation in replies.addBarrierBlock { continuation.resume() } }
    }
}

@available(macOS 15, iOS 18, *)
final class ScriptedCoordinator: NSFileCoordinator {
    private let script: Script

    init(_ script: Script) {
        self.script = script
        super.init(filePresenter: nil)
    }

    override func coordinate(
        with intents: [NSFileAccessIntent], queue: OperationQueue,
        byAccessor accessor: @escaping @Sendable ((any Error)?) -> Void
    ) { script.register(accessor) }

    override func cancel() { script.cancel() }
    override func item(at oldURL: URL, willMoveTo newURL: URL) { script.announce("将移动", oldURL, newURL) }
    override func item(at oldURL: URL, didMoveTo newURL: URL) { script.announce("已移动", oldURL, newURL) }
}
#endif
