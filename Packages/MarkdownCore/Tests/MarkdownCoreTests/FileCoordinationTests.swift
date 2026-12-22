// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 异步文件协调（重构 G2）。前半用假协调器控制系统什么时候回、怎么回；后半用系统的协调器和临时目录里的真文件。

#if canImport(Darwin)
import Foundation
import Synchronization
import XCTest
@testable import MarkdownCore

@available(macOS 15, iOS 18, *)
private let anywhere = FileCoordination.Access.reading(URL(filePath: "/tmp/不会真的读"))

@available(macOS 15, iOS 18, *)
final class FileCoordinationTests: XCTestCase {
    // MARK: - 系统的回调

    func testSystemErrorReachesTheCallerAndTheOperationDoesNotRun() async {
        let fake = Script(.fail(CocoaError(.userCancelled)))
        let ran = Counter()
        do {
            _ = try await FileCoordination.coordinate([anywhere], with: fake.coordinator()) { _ in ran.add() }
            XCTFail("协调失败要抛错")
        } catch {
            // App 挂起时系统会取消等待中的请求，报的就是这个错，不能换成 CancellationError
            XCTAssertEqual((error as? CocoaError)?.code, .userCancelled)
        }
        XCTAssertEqual(ran.value, 0)
    }

    func testOperationErrorReachesTheCaller() async {
        do {
            try await FileCoordination.coordinate([anywhere], with: Script(.grant).coordinator()) { _ in
                throw CocoaError(.fileWriteOutOfSpace)
            }
            XCTFail("操作里的错要传出来")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace)
        }
    }

    func testRepeatedCallbackRunsTheOperationOnce() async throws {
        let fake = Script(.grantTwice)
        let ran = Counter()
        let value = try await FileCoordination.coordinate([anywhere], with: fake.coordinator()) { _ in ran.add() }
        XCTAssertEqual(value, 1)
        await fake.settle()
        XCTAssertEqual(ran.value, 1)
    }

    // MARK: - 取消

    func testCancellingWhileWaitingReturnsRightAwayAndALateGrantDoesNothing() async {
        let fake = Script(.hold)
        let ran = Counter()
        let task = Task { try await FileCoordination.coordinate([anywhere], with: fake.coordinator()) { _ in ran.add() } }
        await fake.waitUntilRegistered()
        task.cancel()
        // 假协调器不理会取消，相当于提供器一直不回；这里能返回就说明没有等它
        await assertCancelled(task)
        XCTAssertEqual(fake.cancellations, 1, "也要告诉系统不用再等")
        fake.release()
        await fake.settle()
        XCTAssertEqual(ran.value, 0, "取消以后才拿到访问，不能再动文件")
    }

    func testCancelledBeforeStartingNeverRuns() async {
        let fake = Script(.grant)
        let ran = Counter()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await FileCoordination.coordinate([anywhere], with: fake.coordinator()) { _ in ran.add() }
        }
        await assertCancelled(task)
        await fake.settle()
        XCTAssertEqual(ran.value, 0)
    }

    /// 取消落在「看过还没取消」和「系统登记好」之间：第一次 `cancel()` 是空的，登记完要补一次，不然系统一直替它排着。
    func testCancellationDuringRegistrationIsRepeatedAfterwards() async {
        let fake = Script(.hold)
        let task = TaskSlot()
        fake.duringRegistration { [task] in task.cancel() }
        let started = task.start { try await FileCoordination.coordinate([anywhere], with: fake.coordinator()) { _ in 1 } }
        await assertCancelled(started)
        await fake.settle()
        XCTAssertEqual(fake.cancellations, 2)
    }

    func testCancellingARunningOperationStillReportsWhatItDid() async throws {
        let running = Gate(), release = Gate()
        let task = Task {
            try await FileCoordination.coordinate([anywhere], with: Script(.grant).coordinator()) { _ in
                running.open()
                release.wait()
                return "做完了"
            }
        }
        await running.opened()
        task.cancel()
        release.open()
        let result = try await task.value
        XCTAssertEqual(result, "做完了")
    }

    /// 协调块不在任务里跑，`Task.checkCancellation()` 在里面永远不抛。长操作靠访问上的那一个停下。
    func testRunningOperationCanAskWhetherItWasCancelled() async {
        let running = Gate(), release = Gate()
        let task = Task {
            try await FileCoordination.coordinate([anywhere], with: Script(.grant).coordinator()) { grant in
                try grant.checkCancellation()
                running.open()
                release.wait()
                try Task.checkCancellation()
                try grant.checkCancellation()
                return 1
            }
        }
        await running.opened()
        task.cancel()
        release.open()
        await assertCancelled(task)
    }

    func testUncancellableOperationOutlivesItsTask() async throws {
        let fake = Script(.hold)
        let task = Task {
            try await FileCoordination.coordinate([anywhere], with: fake.coordinator(), cancellable: false) { grant in
                try grant.checkCancellation()
                return "写完了"
            }
        }
        await fake.waitUntilRegistered()
        task.cancel()
        fake.release()
        let result = try await task.value
        XCTAssertEqual(result, "写完了")
        XCTAssertEqual(fake.cancellations, 0)
    }

    // MARK: - 移动通知

    func testMoveIsAnnouncedBeforeAndAfter() async throws {
        let folder = try makeFolder(["甲.md": "字"])
        let from = folder.appending(path: "甲.md"), to = folder.appending(path: "乙.md")
        let fake = Script(.grant)
        try await FileCoordination.coordinate([.writing(from, .forMoving), .writing(to, .forReplacing)], with: fake.coordinator()) { grant in
            try grant.moveItem(from: grant.urls[0], to: grant.urls[1])
        }
        XCTAssertEqual(fake.announcements, ["将移动 甲.md 到 乙.md", "已移动 甲.md 到 乙.md"])
        XCTAssertEqual(try String(contentsOf: to, encoding: .utf8), "字")
    }

    func testFailedMoveIsNotAnnouncedAsDone() async throws {
        let folder = try makeFolder(["甲.md": "字", "乙.md": "占着"])
        let from = folder.appending(path: "甲.md"), to = folder.appending(path: "乙.md")
        let fake = Script(.grant)
        do {
            try await FileCoordination.coordinate([.writing(from, .forMoving), .writing(to, .forReplacing)], with: fake.coordinator()) { grant in
                try grant.moveItem(from: grant.urls[0], to: grant.urls[1])
            }
            XCTFail("目标被占着，移动要失败")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
        }
        XCTAssertEqual(fake.announcements, ["将移动 甲.md 到 乙.md"])
    }

    /// 经临时名改名：做成了呈现者只听到一次移动；目标被占着就改回原名，不算移动过。都不停在临时名上。
    func testRenameThroughATemporaryName() async throws {
        for isTaken in [false, true] {
            let folder = try makeFolder(isTaken ? ["甲.md": "字", "乙.md": "占着"] : ["甲.md": "字"])
            let from = folder.appending(path: "甲.md"), to = folder.appending(path: "乙.md")
            let fake = Script(.grant)
            do {
                try await FileCoordination.coordinate([.writing(from, .forMoving), .writing(to, .forMoving)], with: fake.coordinator()) { grant in
                    try grant.moveItem(from: grant.urls[0], through: "临时", to: grant.urls[1])
                }
                XCTAssertFalse(isTaken, "目标被占着，改名要失败")
            } catch {
                XCTAssertTrue(isTaken, "\(error)")
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
            }
            XCTAssertEqual(fake.announcements, ["将移动 甲.md 到 乙.md"] + (isTaken ? [] : ["已移动 甲.md 到 乙.md"]))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), isTaken ? ["乙.md", "甲.md"] : ["乙.md"])
            XCTAssertEqual(try String(contentsOf: isTaken ? from : to, encoding: .utf8), "字")
        }
    }

    // MARK: - 系统的协调器

    func testWaitsForAnotherWriterThenSeesItsResult() async throws {
        let folder = try makeFolder(["甲.md": "旧"])
        let url = folder.appending(path: "甲.md")
        let holder = try await FileHolder.hold(url) { try? Data("新".utf8).write(to: $0) }
        async let text = FileCoordination.coordinate([.reading(url)]) { grant in
            try String(contentsOf: grant.urls[0], encoding: .utf8)
        }
        holder.release()
        let value = try await text
        XCTAssertEqual(value, "新")
    }

    func testCancellingARealWaitLeavesTheFileAloneAndItCanBeRetried() async throws {
        let folder = try makeFolder(["甲.md": "旧"])
        let url = folder.appending(path: "甲.md")
        let holder = try await FileHolder.hold(url)
        let task = Task {
            try await FileCoordination.coordinate([.writing(url, .forReplacing)]) { try Data("新".utf8).write(to: $0.urls[0]) }
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await assertCancelled(task)
        holder.release()
        await holder.finished()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "旧")
        try await FileCoordination.coordinate([.writing(url, .forReplacing)]) { try Data("新".utf8).write(to: $0.urls[0]) }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "新")
    }

    func testPresenterHearsAboutSuccessfulMovesOnly() async throws {
        let folder = try makeFolder(["甲.md": "字", "占着.md": "别的"])
        let from = folder.appending(path: "甲.md")
        let presenter = MoveListener(from)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        func move(to name: String) async throws {
            let to = folder.appending(path: name)
            try await FileCoordination.coordinate([.writing(from, .forMoving), .writing(to, .forReplacing)]) { grant in
                try grant.moveItem(from: grant.urls[0], to: grant.urls[1])
            }
        }
        do {
            try await move(to: "占着.md")
            XCTFail("目标被占着，移动要失败")
        } catch {}
        await presenter.drain()
        XCTAssertEqual(presenter.moves, [])
        try await move(to: "乙.md")
        await presenter.drain()
        XCTAssertEqual(presenter.moves, ["乙.md"])
    }

    /// 同时等着的比协作线程多好几倍，别的后台任务照常执行。同步写法会把线程占满，这里就等到超时。
    func testManyStuckWaitsLeaveTheCooperativePoolFree() async throws {
        let folder = try makeFolder(["甲.md": "字"])
        let url = folder.appending(path: "甲.md")
        let holder = try await FileHolder.hold(url)
        let count = ProcessInfo.processInfo.activeProcessorCount * 4
        let waits = (0..<count).map { _ in
            Task.detached { try await FileCoordination.coordinate([.reading(url)]) { try Data(contentsOf: $0.urls[0]).count } }
        }
        // 读不出目录时的同步重读也不占
        let blocked = (0..<8).map { _ in
            Task.detached { await FileCoordination.offPool { holder.blockUntilReleased() } }
        }
        try await Task.sleep(for: .milliseconds(100))
        let free = expectation(description: "别的后台任务照常执行")
        Task.detached { free.fulfill() }
        await fulfillment(of: [free], timeout: 2)
        holder.release()
        for wait in waits {
            let bytes = try await wait.value
            XCTAssertEqual(bytes, 3)
        }
        for wait in blocked { await wait.value }
    }

    /// 只有同步写法的调用（`offPool`）占住的比协作线程还多，别的后台任务照常执行。
    /// 写成同步用例，测试自己不占协作线程：异步用例会跟着一起停住，等占着的到了时限放开，又全都通过。
    func testBlockingCallsLeaveTheCooperativePoolFree() {
        let gate = Gate()
        for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount * 2) {
            // 协作线程的上限按优先级分开算，占的和试的要同一档，不然占满了也看不出来
            Task.detached(priority: .userInitiated) { await FileCoordination.offPool { gate.wait() } }
        }
        Thread.sleep(forTimeInterval: 0.2)
        let free = expectation(description: "别的后台任务照常执行")
        Task.detached(priority: .userInitiated) { free.fulfill() }
        wait(for: [free], timeout: 2)
        gate.open()
    }

    /// 会改磁盘的系统调用：还没开始就取消了，不做；已经在做的取消不了，照实返回做成的结果。
    func testBlockingChangeIsCancelledOnlyBeforeItStarts() async throws {
        let ran = Counter()
        let early = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await FileCoordination.offPoolUnlessCancelled { _ = ran.add() }
        }
        do {
            try await early.value
            XCTFail("取消了还说做成了")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        let gate = Gate(), started = expectation(description: "开始了")
        let running = Task {
            try await FileCoordination.offPoolUnlessCancelled {
                started.fulfill()
                gate.wait()
                ran.add()
                return "做完了"
            }
        }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(ran.value, 0, "开始以前取消的那一次又做了")
        running.cancel()
        gate.open()
        let result = try await running.value
        XCTAssertEqual(result, "做完了")
        XCTAssertEqual(ran.value, 1)
    }

    /// 调用方一回来，那一步占着的东西已经放掉：访问凭据靠释放来结束，回来马上就会去看还占着哪些。
    /// 让调用方在回复它的那个线程上当场接着跑：这时队列里那一块还没收拾，放得晚一定看得出来。
    func testWhatAStepHoldsIsReleasedBeforeItReturns() async throws {
        let file = try makeFolder(["稿.md": "旧"]).appending(path: "稿.md")
        let steps: [(String, @Sendable (Held) async throws -> Void)] = [
            ("offPool", { held in await FileCoordination.offPool { held.use() } }),
            ("offPoolUnlessCancelled", { held in try await FileCoordination.offPoolUnlessCancelled { held.use() } }),
            ("coordinate", { held in try await FileCoordination.coordinate([.reading(file)]) { _ in held.use() } }),
        ]
        for (name, step) in steps {
            let released = Counter()
            let seen = try await Task(executorPreference: InlineExecutor()) {
                try await step(Held(released))
                return released.value
            }.value
            XCTAssertEqual(seen, 1, "\(name)：回来的时候还占着")
        }
    }

    // MARK: - 随机序列

    /// 取消、登记、系统回复、操作执行随机交错。每组收尾都让系统回复一次，检查：
    ///   · 调用方一定收到结果，而且只有一次（多一次 `CheckedContinuation` 会直接中止）；
    ///   · 操作最多执行一次；说成功或操作自己的错时执行过，说取消或协调失败时没执行过；
    ///   · 不可取消的从不报取消。
    func testRandomCallbackAndCancellationOrder() async {
        let seeds = SequenceRun.seeds("COORDINATION")
        for seed in seeds {
            var random = SeededGenerator(seed: seed)
            let run = SequenceRun(seed: seed, verbose: seeds.count == 1)
            let reply = [Script.Reply.grant, .grantTwice, .fail(CocoaError(.fileReadUnknown)), .hold].randomElement(using: &random)!
            let cancellable = Int.random(in: 0..<4, using: &random) != 0
            let operationFails = Bool.random(using: &random)
            let cancelsDuringRegistration = Int.random(in: 0..<4, using: &random) == 0
            run.record("系统\(reply)，\(cancellable ? "可取消" : "不可取消")，操作\(operationFails ? "报错" : "成功")\(cancelsDuringRegistration ? "，登记时取消" : "")")
            let fake = Script(reply), ran = Counter()
            let slot = TaskSlot()
            if cancelsDuringRegistration { fake.duringRegistration { slot.cancel() } }
            let task = slot.start {
                try await FileCoordination.coordinate([anywhere], with: fake.coordinator(), cancellable: cancellable) { _ in
                    ran.add()
                    if operationFails { throw CocoaError(.fileWriteUnknown) }
                    return 1
                }
            }
            for _ in 0..<Int.random(in: 0..<4, using: &random) {
                switch Int.random(in: 0..<3, using: &random) {
                case 0: run.record("取消"); task.cancel()
                case 1: run.record("系统回复"); fake.release()
                default: run.record("让出"); await Task.yield()
                }
            }
            await fake.waitUntilRegistered(or: task)
            fake.release()
            let result = await task.result
            await fake.settle()
            let executions = ran.value
            switch result {
            case .success:
                XCTAssertEqual(executions, 1, run.failure("报成功却没有执行一次"))
                XCTAssertFalse(operationFails, run.failure("操作的错没有传出来"))
            case .failure(is CancellationError):
                XCTAssertEqual(executions, 0, run.failure("报取消却执行了"))
                XCTAssertTrue(cancellable, run.failure("不可取消的报了取消"))
            case .failure(let error as CocoaError) where error.code == .fileWriteUnknown:
                XCTAssertEqual(executions, 1, run.failure("操作的错只能来自执行"))
            case .failure:
                XCTAssertEqual(executions, 0, run.failure("协调失败却执行了"))
            }
            // 还在跑的时候`hasSucceeded`总是false，要看失败数
            if (testRun?.totalFailureCount ?? 0) > 0 { return }
        }
    }

    // MARK: - 辅助

    private func assertCancelled<Value: Sendable>(
        _ task: Task<Value, any Error>, file: StaticString = #filePath, line: UInt = #line
    ) async {
        switch await task.result {
        case .success: XCTFail("应当报取消", file: file, line: line)
        case .failure(let error): XCTAssertTrue(error is CancellationError, "\(error)", file: file, line: line)
        }
    }

    private func makeFolder(_ files: [String: String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FileCoordination-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        return folder
    }
}

// MARK: - 替身

/// 谁叫醒任务，任务就在谁的线程上当场接着跑。
@available(macOS 15, iOS 18, *)
private final class InlineExecutor: TaskExecutor {
    func enqueue(_ job: consuming ExecutorJob) {
        UnownedJob(job).runSynchronously(on: asUnownedTaskExecutor())
    }
}

/// 占着什么的一份凭据，放掉的时候记一笔。
@available(macOS 15, iOS 18, *)
private final class Held: Sendable {
    private let released: Counter
    init(_ released: Counter) { self.released = released }
    func use() {}
    deinit { released.add() }
}

@available(macOS 15, iOS 18, *)
private final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    @discardableResult func add() -> Int { count.withLock { $0 += 1; return $0 } }
}

/// 让登记途中的回调取消还没赋值完的任务：起任务时一直拿着锁，回调来取消就等它放好。
@available(macOS 15, iOS 18, *)
private final class TaskSlot: Sendable {
    private let task = Mutex<Task<Int, any Error>?>(nil)

    func start(_ body: @escaping @Sendable () async throws -> Int) -> Task<Int, any Error> {
        task.withLock { slot in
            let created = Task { try await body() }
            slot = created
            return created
        }
    }

    func cancel() { task.withLock { $0 }?.cancel() }
}

/// 只开一次的门。协调块在队列的线程上同步等，测试在任务里异步等。
private final class Gate: @unchecked Sendable {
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
private final class Script: Sendable {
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
private final class ScriptedCoordinator: NSFileCoordinator {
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

/// 用系统的协调器在自己的线程上占住一个文件，直到放开。
private final class FileHolder: @unchecked Sendable {
    private let released = Gate(), done = Gate()

    static func hold(_ url: URL, _ beforeEnding: @escaping @Sendable (URL) -> Void = { _ in }) async throws -> FileHolder {
        let holder = FileHolder(), held = Gate()
        Thread.detachNewThread {
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { coordinated in
                held.open()
                holder.released.wait()
                beforeEnding(coordinated)
            }
            holder.done.open()
        }
        await held.opened()
        return holder
    }

    func release() { released.open() }
    func finished() async { await done.opened() }
    func blockUntilReleased() { released.wait() }
}

@available(macOS 15, iOS 18, *)
private final class MoveListener: NSObject, NSFilePresenter, Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let destinations = Mutex<[String]>([])

    init(_ url: URL) { presentedItemURL = url }

    var moves: [String] { destinations.withLock { $0 } }
    func presentedItemDidMove(to newURL: URL) { destinations.withLock { $0.append(newURL.lastPathComponent) } }

    func drain() async {
        try? await Task.sleep(for: .milliseconds(100))
        await withCheckedContinuation { continuation in
            presentedItemOperationQueue.addBarrierBlock { continuation.resume() }
        }
    }
}
#endif
