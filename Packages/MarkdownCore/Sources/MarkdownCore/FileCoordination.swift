// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 异步的文件协调。iCloud 或第三方文件提供器回应得慢时，同步的 `NSFileCoordinator.coordinate(…)` 会一直占着
// 调用它的线程；协作线程池只有几条线程，占满以后整个 App 的后台任务都停下。这里：
//   · 等待访问的时候不占任何线程，拿到访问以后在专用队列上执行；
//   · 成批在后台读的（全局搜索、反向链接）每一处另有一条队列：盘停住时，读到一半的取消不了、一直占着线程，
//     占满的只是那一处自己的队列，不耽误保存、新建和别处；
//   · 还没开始执行就能取消，马上返回；已经开始的执行完，照实返回结果；
//   · 不管系统怎么回调，操作最多执行一次，调用方只收到一次结果。
// 只有同步写法的系统调用（`setUbiquitous`、`trashItem`、扫目录）用 `offPool` 挪到另一条专用队列上，
// 其中会改磁盘的用 `offPoolUnlessCancelled`：还没开始就取消了便不做。

#if canImport(Darwin)
import Foundation
import Synchronization

@available(macOS 15, iOS 18, *)
public enum FileCoordination {
    /// 要协调的一个地址，和读写的方式。
    public enum Access: Sendable {
        case reading(URL, NSFileCoordinator.ReadingOptions = [])
        case writing(URL, NSFileCoordinator.WritingOptions = [])

        fileprivate var isWriting: Bool {
            if case .writing = self { true } else { false }
        }

        fileprivate var intent: NSFileAccessIntent {
            switch self {
            case .reading(let url, let options): .readingIntent(with: url, options: options)
            case .writing(let url, let options): .writingIntent(with: url, options: options)
            }
        }
    }

    /// 拿到的访问，只在操作里有效，操作返回就收回。
    public struct Grant {
        /// 协调以后的地址，和请求里的一一对应。等待期间文件可能换了位置，操作里只用这里的地址。
        public let urls: [URL]
        fileprivate let coordinator: NSFileCoordinator
        fileprivate let isCancelled: @Sendable () -> Bool

        /// 操作不在任务里跑，`Task.checkCancellation()` 在这里不起作用，要中途停下就调这个。
        public func checkCancellation() throws {
            if isCancelled() { throw CancellationError() }
        }

        /// 移动并通知呈现者。移动失败就不发「已移动」：文件还在原处，发了呈现者会跟到不存在的地址。
        public func moveItem(from source: URL, to destination: URL) throws {
            coordinator.item(at: source, willMoveTo: destination)
            try FileManager.default.moveItem(at: source, to: destination)
            coordinator.item(at: source, didMoveTo: destination)
        }

        /// 经同一个文件夹里的临时名改名：提供器不让原地只改大小写时用。两步连着做，中间不等、不能取消；
        /// 第二步不成就改回原名。呈现者只听到从原名到新名的一次移动。
        public func moveItem(from source: URL, through temporaryName: String, to destination: URL) throws {
            let temporary = source.deletingLastPathComponent().appendingPathComponent(temporaryName)
            coordinator.item(at: source, willMoveTo: destination)
            try FileManager.default.moveItem(at: source, to: temporary)
            do {
                try FileManager.default.moveItem(at: temporary, to: destination)
            } catch {
                // 连原名也改不回去：文件就在临时名上，让呈现者跟过去
                if (try? FileManager.default.moveItem(at: temporary, to: source)) == nil {
                    coordinator.item(at: source, didMoveTo: temporary)
                }
                throw error
            }
            coordinator.item(at: source, didMoveTo: destination)
        }
    }

    /// 等到访问以后执行 `operation`，返回它的结果。协调失败抛出系统的错误，这时 `operation` 没有执行。
    /// `presenter` 是发起这次读写的呈现者，系统不再反过来通知它。
    /// `cancellable` 为假时，外层任务取消了也照样等到做完：会话的读写、改名的收尾要这样，半途停下会留下错误的状态。
    /// `lane` 是成批读的在哪一处（`WorkspacePath.location(of:)`），排进那一处自己的队列。
    /// `operation` 里不要再发起别的协调，会互相等待。
    public static func coordinate<Value: Sendable>(
        _ accesses: [Access],
        presenter: (any NSFilePresenter)? = nil,
        cancellable: Bool = true,
        lane: String? = nil,
        isolation: isolated (any Actor)? = #isolation,
        _ operation: @escaping @Sendable (Grant) throws -> Value
    ) async throws -> Value {
        try await coordinate(
            accesses, with: NSFileCoordinator(filePresenter: presenter), cancellable: cancellable, lane: lane, operation
        )
    }

    /// 协调器可以换掉的那一个，测试里用来模拟系统一直不回、报错、重复回调。
    static func coordinate<Value: Sendable>(
        _ accesses: [Access],
        with coordinator: NSFileCoordinator,
        cancellable: Bool = true,
        lane: String? = nil,
        isolation: isolated (any Actor)? = #isolation,
        _ operation: @escaping @Sendable (Grant) throws -> Value
    ) async throws -> Value {
        let owner = cancellable && accesses.contains(where: \.isWriting) ? FileOperation.current : nil
        let request = Request<Value>(coordinator: coordinator, owner: owner), queue = lane.map(laneQueue) ?? accessQueue
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard request.begin(continuation) else { return }
                let job = Job(operation)
                // 登记也不在调用方的线程上做：调用方常常是主线程
                queue.addOperation { request.start(accesses, job, on: queue) }
            }
        } onCancel: {
            if cancellable { request.cancel() }
        }
    }

    /// 在专用队列上执行只有同步写法的系统调用，不占协作线程池。执行期间取消不了。
    public static func offPool<Value: Sendable, Failure: Error>(
        isolation: isolated (any Actor)? = #isolation,
        _ work: @escaping @Sendable () throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        let result: Result<Value, Failure> = await withCheckedContinuation { continuation in
            let job = Job(work)
            blockingQueue.addOperation {
                let result = Result(catching: job.take())
                continuation.resume(returning: result)
            }
        }
        return try result.get()
    }

    /// 同上，给会改磁盘的：还没开始就取消了，马上抛 `CancellationError`，以后也不做。已经开始的取消不了，做完照实返回结果。
    public static func offPoolUnlessCancelled<Value: Sendable>(
        isolation: isolated (any Actor)? = #isolation,
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        let request = Request<Value>(owner: FileOperation.current)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard request.begin(continuation) else { return }
                let job = Job(work)
                blockingQueue.addOperation { request.perform(job) }
            }
        } onCancel: {
            request.cancel()
        }
    }

    /// 等已经排进队列的登记都做完，只给测试用。
    static func settleForTesting() async {
        await withCheckedContinuation { continuation in
            accessQueue.addBarrierBlock { continuation.resume() }
        }
    }

    private static let accessQueue = queue("mdmde.file-coordination")
    /// 和上面分开：这里的调用可能一直不回，不能占住已经拿到访问的操作。
    private static let blockingQueue = queue("mdmde.file-blocking")
    /// 成批读的，每一处一条，用到才建。
    private static let laneQueues = Mutex<[String: OperationQueue]>([:])

    private static func laneQueue(_ lane: String) -> OperationQueue {
        laneQueues.withLock { queues in
            if let queue = queues[lane] { return queue }
            let queue = queue("mdmde.file-reading")
            queue.maxConcurrentOperationCount = 8
            queues[lane] = queue
            return queue
        }
    }

    private static func queue(_ name: String) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = name
        queue.qualityOfService = .userInitiated
        return queue
    }
}

/// 交给队列去做一次的事，取出来做完就放掉，再回复调用方。队列自己那一份放得晚：里面占着的访问凭据靠释放来结束，
/// 调用方一回来就会去看还占着哪些。
@available(macOS 15, iOS 18, *)
private final class Job<Work: Sendable>: Sendable {
    private let work: Mutex<Work?>

    init(_ work: Work) { self.work = Mutex(work) }

    /// 只取一次。
    func take() -> Work { work.withLock { $0.take() }! }
}

/// 一次协调、一次系统调用的状态。取消、系统的回调和登记分别在不同的线程上来，先到的算数。
@available(macOS 15, iOS 18, *)
private final class Request<Value: Sendable>: @unchecked Sendable {
    private enum Phase { case waiting, running, finished }

    private struct State {
        var phase = Phase.waiting
        var isCancelled = false
        var continuation: CheckedContinuation<Value, any Error>?
    }

    private let state = Mutex(State())
    /// `NSFileCoordinator` 没有标成 Sendable。它的 `cancel()` 按文档可以在任何线程上调，其余只在登记和回调里用。
    /// 系统自己协调的调用（`offPoolUnlessCancelled`）用不到它。
    private let coordinator: NSFileCoordinator
    /// 它是哪一笔文件操作里的一步。只有会改磁盘、能取消的才有。
    private let owner: FileOperation?

    init(coordinator: NSFileCoordinator = NSFileCoordinator(), owner: FileOperation?) {
        self.coordinator = coordinator
        self.owner = owner
    }

    /// 返回 false 是调用之前就取消了，已经按取消回复。
    func begin(_ continuation: CheckedContinuation<Value, any Error>) -> Bool {
        let isWaiting = state.withLock { state in
            guard state.phase == .waiting else { return false }
            state.continuation = continuation
            return true
        }
        if !isWaiting { continuation.resume(throwing: CancellationError()) }
        return isWaiting
    }

    func start(
        _ accesses: [FileCoordination.Access], _ job: Job<@Sendable (FileCoordination.Grant) throws -> Value>, on queue: OperationQueue
    ) {
        guard state.withLock({ $0.phase == .waiting }) else { return }
        let intents = accesses.map(\.intent)
        coordinator.coordinate(with: intents, queue: queue) { [self] error in
            // 已经取消，或者系统又叫了一次：什么都不做
            guard claim() else { return }
            if let error { return finish(.failure(error)) }
            finish(Result {
                try job.take()(FileCoordination.Grant(
                    urls: intents.map(\.url), coordinator: coordinator,
                    isCancelled: { [self] in state.withLock { $0.isCancelled } }
                ))
            })
        }
        // 取消落在上面的检查之后、系统登记之前时，那一次 `cancel()` 没有东西可取消，这里补一次
        if state.withLock({ $0.isCancelled }) { coordinator.cancel() }
    }

    func perform(_ job: Job<@Sendable () throws -> Value>) {
        guard claim() else { return }
        finish(Result { try job.take()() })
    }

    func cancel() {
        let continuation = state.withLock { state -> CheckedContinuation<Value, any Error>? in
            state.isCancelled = true
            guard state.phase == .waiting else { return nil }
            state.phase = .finished
            defer { state.continuation = nil }
            return state.continuation
        }
        // 不等系统回复：提供器一直不回时，调用方也要能马上离开
        continuation?.resume(throwing: CancellationError())
        coordinator.cancel()
    }

    private func claim() -> Bool {
        let isFirst = state.withLock { state in
            guard state.phase == .waiting else { return false }
            state.phase = .running
            return true
        }
        guard isFirst else { return false }
        // 轮到了，那笔操作却刚刚停住：不做
        guard owner?.enter() != false else {
            reply(.failure(CancellationError()))
            return false
        }
        return true
    }

    private func finish(_ result: Result<Value, any Error>) {
        if case .success = result { owner?.leave(changed: true) } else { owner?.leave(changed: false) }
        reply(result)
    }

    private func reply(_ result: Result<Value, any Error>) {
        let continuation = state.withLock { state in
            state.phase = .finished
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(with: result)
    }
}
#endif
