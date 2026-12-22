// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

private struct Question: Identifiable, Equatable {
    let id: Int
    var path = ""
}

final class DialogQueueTests: XCTestCase {
    private func queue(_ ids: Int...) -> DialogQueue<Question> {
        var queue = DialogQueue<Question>()
        for id in ids { queue.append(Question(id: id)) }
        return queue
    }

    func testOneAtATimeInOrder() {
        var queue = queue(1, 2)
        XCTAssertFalse(queue.isShowing)
        XCTAssertEqual(queue.step(canShow: true).shown, 1)
        queue.append(Question(id: 3))
        XCTAssertTrue(queue.step(canShow: true, presence: .arriving).isWaiting)
        XCTAssertFalse(queue.isShowing, "屏幕上还没有")
        XCTAssertTrue(queue.step(canShow: true, presence: .moving).isWaiting)
        XCTAssertTrue(queue.isShowing)
        XCTAssertTrue(queue.step(canShow: true, presence: .visible).isIdle, "前一个还在，后来的等着")
        XCTAssertEqual(queue.finish(1)?.id, 1)
        XCTAssertFalse(queue.isShowing)
        XCTAssertTrue(queue.step(canShow: true, presence: .moving).isWaiting, "前一个还没收完")
        XCTAssertEqual(queue.step(canShow: true, presence: .gone).shown, 2)
        XCTAssertEqual(queue.finish(2)?.id, 2)
        XCTAssertEqual(queue.step(canShow: true, presence: .gone).shown, 3)
        XCTAssertEqual(queue.finish(3)?.id, 3)
        XCTAssertTrue(queue.step(canShow: true, presence: .moving).isWaiting, "没有下一个，也要等屏幕上收干净")
        XCTAssertFalse(queue.isAtRest)
        XCTAssertTrue(queue.step(canShow: true, presence: .gone).isIdle)
        XCTAssertTrue(queue.isAtRest)
    }

    /// 按钮的动作、系统的收起回调、自动撤下可能都来：只有头一个算数。
    func testEachHasExactlyOneResult() {
        var queue = queue(1, 2)
        _ = queue.step(canShow: true)
        XCTAssertNotNil(queue.finish(1))
        XCTAssertNil(queue.finish(1))
        XCTAssertTrue(queue.withdraw { $0.id == 1 }.isEmpty)
        XCTAssertEqual(queue.all.map(\.id), [2])
    }

    /// 撤下正在显示的：还没弹上的直接收，弹到一半的等它弹完再收，收完才轮到下一个。
    func testWithdrawnOnesLetTheRestThrough() {
        for early in [true, false] {
            var queue = queue(1, 2, 3, 4)
            _ = queue.step(canShow: true)
            XCTAssertEqual(queue.withdraw { $0.id == 1 || $0.id == 3 }.map(\.id), [1, 3])
            if early {
                XCTAssertTrue(queue.step(canShow: true, presence: .arriving).isHiding)
            } else {
                XCTAssertTrue(queue.step(canShow: true, presence: .moving).isWaiting)
                XCTAssertTrue(queue.step(canShow: true, presence: .visible).isHiding)
                XCTAssertTrue(queue.step(canShow: true, presence: .moving).isWaiting)
            }
            XCTAssertEqual(queue.step(canShow: true, presence: .gone).shown, 2)
            _ = queue.withdraw { $0.id == 4 }
            XCTAssertTrue(queue.step(canShow: true, presence: .visible).isIdle, "撤下的是排着的，正在显示的不动")
        }
    }

    /// 总览、共享表单开着的时候不弹新的；已经弹出来的不动。
    func testWaitsWhileCovered() {
        var queue = queue(1, 2)
        XCTAssertTrue(queue.step(canShow: false).isIdle)
        XCTAssertFalse(queue.isShowing)
        XCTAssertEqual(queue.step(canShow: true).shown, 1)
        XCTAssertTrue(queue.step(canShow: false, presence: .visible).isIdle)
        _ = queue.finish(1)
        XCTAssertTrue(queue.step(canShow: false, presence: .visible).isHiding)
        XCTAssertTrue(queue.step(canShow: false, presence: .gone).isIdle)
        XCTAssertEqual(queue.all.map(\.id), [2])
        XCTAssertEqual(queue.step(canShow: true).shown, 2)
    }

    /// 没弹上，或者没有回答就被系统收走了：还没有结果，再弹一次。
    func testShownAgainUntilItHasAResult() {
        var queue = queue(1, 2)
        XCTAssertEqual(queue.step(canShow: true).shown, 1)
        XCTAssertEqual(queue.step(canShow: true, presence: .gone).shown, 1)
        _ = queue.finish(1)
        XCTAssertEqual(queue.step(canShow: true, presence: .gone).shown, 2)
    }

    func testUpdateKeepsShowing() {
        var queue = queue(1, 2)
        _ = queue.step(canShow: true)
        queue.update { $0.path = "新名字" }
        XCTAssertTrue(queue.step(canShow: true, presence: .visible).isIdle)
        XCTAssertEqual(queue.all, [Question(id: 1, path: "新名字"), Question(id: 2, path: "新名字")])
    }
}

extension DialogQueue.Step {
    fileprivate var shown: Dialog.ID? { if case .show(let dialog) = self { dialog.id } else { nil } }
    fileprivate var isWaiting: Bool { if case .wait = self { true } else { false } }
    fileprivate var isHiding: Bool { if case .hide = self { true } else { false } }
    fileprivate var isIdle: Bool { if case .idle = self { true } else { false } }
}

final class NoticeBoardTests: XCTestCase {
    func testSameSubjectIsOneNotice() {
        var board = NoticeBoard<String, String>()
        board.post("空间不足", about: "甲")
        board.post("没有权限", about: "乙")
        board.post("还是空间不足", about: "甲")
        XCTAssertEqual(board.entries.map(\.notice), ["还是空间不足", "没有权限"])
        let first = board.entries[0].id
        XCTAssertEqual(board.dismiss(first)?.subject, "甲")
        XCTAssertNil(board.dismiss(first))
        XCTAssertEqual(board.entries.map(\.subject), ["乙"])
        board.post("又空间不足", about: "甲")
        XCTAssertEqual(board.entries.map(\.subject), ["乙", "甲"], "关掉以后又出错，要再说一次")
    }

    /// 出错时没有窗口：留着。窗口露出来过才算看过，只告诉一次。
    func testSeenOnlyOnceItIsOnScreen() {
        var board = NoticeBoard<String, String>()
        board.post("空间不足", about: "甲")
        XCTAssertFalse(board.entries[0].isSeen)
        XCTAssertEqual(board.markSeen(board.entries[0].id)?.subject, "甲")
        XCTAssertNil(board.markSeen(board.entries[0].id))
        XCTAssertEqual(board.entries.count, 1, "看过不等于关掉")
    }

    /// 又出了一次就是新的一条：看过没有重新算。
    func testHappeningAgainIsNews() {
        var board = NoticeBoard<String, String>()
        board.post("空间不足", about: "甲")
        let first = board.entries[0].id
        XCTAssertNotNil(board.markSeen(first))
        board.post("空间不足", about: "甲")
        XCTAssertEqual(board.entries.count, 1)
        XCTAssertFalse(board.entries[0].isSeen)
        XCTAssertNil(board.dismiss(first), "关的是上一次那条")
        XCTAssertNotNil(board.markSeen(board.entries[0].id))
    }

    func testResolvedOnesGoAway() {
        var board = NoticeBoard<String, String>()
        for subject in ["甲", "乙", "丙"] { board.post("存不进", about: subject) }
        let id = board.entries[1].id
        board.resolve { $0 != "丙" }
        XCTAssertEqual(board.entries.map(\.subject), ["丙"])
        XCTAssertNil(board.markSeen(id))
    }

    /// 横幅：出错、看见、关掉、解决、窗口来去随机交错。同一件事最多一条；没关掉、没解决的一直在；看过只告诉一次。
    /// 重放一组：MDMDE_NOTICE_SEED=种子。
    func testRandomNoticeSequences() {
        for seed in SequenceRun.seeds("NOTICE") {
            let run = SequenceRun(seed: seed, verbose: false)
            var random = SeededGenerator(seed: seed)
            var board = NoticeBoard<Int, Int>()
            /// 还没有交代的事：最近一次说的是什么。
            var open: [Int: Int] = [:]
            var seen: Set<UUID> = []
            var windows = 0
            for step in 0..<40 {
                let subject = Int.random(in: 0..<4, using: &random)
                switch Int.random(in: 0..<10, using: &random) {
                case 0...3:
                    run.record("第\(subject)件事出错，窗口\(windows)个")
                    board.post(step, about: subject)
                    open[subject] = step
                case 4: windows += 1
                case 5: windows = max(0, windows - 1)
                case 6, 7:
                    // 显示哪一条由窗口按轻重取，不一定是最先来的
                    guard windows > 0, let shown = board.entries.randomElement(using: &random) else { continue }
                    let reported = board.markSeen(shown.id)
                    run.record("窗口里看见\(shown.subject)")
                    if reported?.id != (seen.insert(shown.id).inserted ? shown.id : nil) { return XCTFail(run.failure("看过没有只告诉一次")) }
                    if board.entries.contains(where: { $0.isSeen != seen.contains($0.id) }) { return XCTFail(run.failure("看过的记错了")) }
                case 8:
                    guard windows > 0, let shown = board.entries.randomElement(using: &random) else { continue }
                    run.record("关掉\(shown.subject)")
                    guard board.dismiss(shown.id)?.id == shown.id else { return XCTFail(run.failure("关不掉")) }
                    open[shown.subject] = nil
                default:
                    run.record("第\(subject)件事解决了")
                    board.resolve { $0 == subject }
                    open[subject] = nil
                }
                let shown = Dictionary(board.entries.map { ($0.subject, $0.notice) }) { first, _ in first }
                if shown.count != board.entries.count { return XCTFail(run.failure("同一件事有两条")) }
                if shown != open { return XCTFail(run.failure("该留着的\(open)，横幅上是\(shown)")) }
            }
        }
    }
}

// MARK: - 随机序列

/// 照模拟器上量到的样子演一个窗口的屏幕：弹出、收起都要几拍，选择器答应了弹还要等一阵才真的出来；弹到一半叫它收，它不听；
/// 上一个还在就再弹一个，后一个出不来。用户按了按钮，回答在它从屏幕上消失的那一刻才到。
private struct Screen {
    enum Answer { case confirm, cancel, close }
    private enum Phase: Equatable {
        case arriving(Int), presenting(Int), visible, leaving(Int)
    }

    private(set) var id: Int?
    private var phase: Phase?
    private var answer: Answer?
    /// 用户关掉的，没有别的回答。
    private(set) var isClosedByUser = false

    var canTap: Bool { phase == .visible }

    var presence: DialogQueue<World.Ask>.Presence? {
        guard id != nil else { return nil }
        return switch phase {
        case .arriving: .arriving
        case .presenting, .leaving: .moving
        case .visible: .visible
        case nil: .gone
        }
    }

    mutating func show(_ id: Int, delay: Int, length: Int) -> String? {
        guard phase == nil else { return "前一个还在屏幕上就弹，后一个会被系统丢掉" }
        self.id = id
        phase = delay > 0 ? .arriving(delay) : .presenting(length)
        isClosedByUser = false
        return nil
    }

    mutating func hide(length: Int) -> String? {
        switch phase {
        case .arriving: phase = nil
        case .visible: phase = .leaving(length)
        default: return "弹到一半、正在收的时候叫它收，系统不听"
        }
        return nil
    }

    mutating func tap(_ answer: Answer, length: Int) { (phase, self.answer) = (.leaving(length), answer) }

    /// 没弹上，或者被系统收走了。
    mutating func drop() { (phase, answer) = (nil, nil) }

    /// 队列看过了。
    mutating func acknowledge() { if phase == nil { id = nil } }

    /// 过一拍。收完的那一刻把回答交出来。
    mutating func tick() -> (id: Int, answer: Answer)? {
        switch phase {
        case .arriving(let left): phase = left > 1 ? .arriving(left - 1) : .presenting(2)
        case .presenting(let left): phase = left > 0 ? .presenting(left - 1) : .visible
        case .leaving(let left) where left > 0: phase = .leaving(left - 1)
        case .leaving:
            phase = nil
            defer { answer = nil }
            isClosedByUser = answer == .close
            if let id, let answer, answer != .close { return (id, answer) }
        case .visible, nil: break
        }
        return nil
    }
}

/// 几个窗口、一批文件。弹窗问的是某一个文件；回答的时候按 App 的写法核对路径上还是不是它。
private struct World {
    struct Ask: Identifiable {
        let id: Int
        /// 问的是哪一个文件，不管它后来叫什么。
        let file: Int
        var path: String
        /// 改了名跟着改（重新载入、转UTF-8），还是撤下（删除、改名）。
        let follows: Bool
    }

    enum Outcome { case confirmed, cancelled, withdrawn, refused }

    struct Window {
        var queue = DialogQueue<Ask>()
        var screen = Screen()
        var isCovered = false
    }

    var windows: [Int: Window] = [:]
    /// 路径 → 上面现在是哪个文件。
    var files: [String: Int] = [:]
    var outcomes: [Int: Outcome] = [:]
    var asked: [Int: Ask] = [:]
    /// 真的删掉的，记着是哪个弹窗删的。
    var deleted: [(file: Int, by: Int)] = []
    var nextID = 0

    mutating func newID() -> Int { nextID += 1; return nextID }

    mutating func settle(_ ask: Ask, _ outcome: Outcome) -> String? {
        if outcomes[ask.id] != nil { return "弹窗\(ask.id)有了第二个结果" }
        outcomes[ask.id] = outcome
        return nil
    }

    /// App里回答的那一步：队列交出来了才做，做之前再核对一次目标。
    mutating func confirm(_ id: Int, in window: Int) -> String? {
        guard let ask = windows[window]?.queue.finish(id) else { return nil }
        guard files[ask.path] == ask.file else { return settle(ask, .refused) }
        files[ask.path] = nil
        deleted.append((ask.file, id))
        return settle(ask, .confirmed)
    }

    mutating func cancel(_ id: Int, in window: Int) -> String? {
        guard let ask = windows[window]?.queue.finish(id) else { return nil }
        return settle(ask, .cancelled)
    }

    /// 文件变化通道：删掉的撤下；改了名的，跟着改或者撤下。
    mutating func announce(removed path: String, renamedTo new: String?) -> String? {
        for key in windows.keys.sorted() {
            if let new { windows[key]?.queue.update { if $0.path == path, $0.follows { $0.path = new } } }
            for ask in windows[key]?.queue.withdraw(where: { $0.path == path }) ?? [] {
                if let problem = settle(ask, .withdrawn) { return problem }
            }
        }
        return nil
    }

    /// 过一拍：屏幕的动画走一步，用户的回答到了就做，队列再看一眼屏幕，照它说的弹出、收起。
    mutating func tick(_ key: Int, delay: Int, length: Int, refuses: Bool = false) -> String? {
        if let (id, answer) = windows[key]?.screen.tick(),
           let problem = answer == .confirm ? confirm(id, in: key) : cancel(id, in: key) { return problem }
        // App里也是这样：没有回答就关掉了，当作取消
        if let screen = windows[key]?.screen, screen.presence == .gone, screen.isClosedByUser, let id = screen.id,
           let problem = cancel(id, in: key) { return problem }
        guard var window = windows[key] else { return nil }
        defer { windows[key] = window }
        let step = window.queue.step(canShow: !window.isCovered, presence: window.screen.presence)
        window.screen.acknowledge()
        switch step {
        case .idle, .wait:
            if window.screen.canTap, let id = window.screen.id, outcomes[id] != nil { return "弹窗\(id)有了结果还留在屏幕上" }
            return nil
        case .show(let ask):
            if window.isCovered { return "被盖住的时候弹了出来" }
            let problem = window.screen.show(ask.id, delay: delay, length: length)
            if refuses { window.screen.drop() }
            return problem
        case .hide: return window.screen.hide(length: length)
        }
    }
}

final class DialogSequenceTests: XCTestCase {
    /// 几个窗口里弹窗、回答、目标变化、被盖住、没弹上、窗口开关随机交错。每一步核对：一次只有一个；回答只落在当初问的那个文件上；
    /// 没回答的什么都不做；每个弹窗最多一个结果。最后都放开，剩下的一个个都出得来、都有结果。
    /// 重放一组：MDMDE_DIALOG_SEED=种子；改组数：MDMDE_DIALOG_SEQUENCES=n。
    func testRandomDialogSequences() {
        let seeds = SequenceRun.seeds("DIALOG")
        var shownInFull = 0, refused = 0, withdrawn = 0, cancelledByWindow = 0
        for seed in seeds {
            let run = SequenceRun(seed: seed, verbose: seeds.count == 1)
            var random = SeededGenerator(seed: seed)
            var world = World()
            world.windows = [0: .init(), 1: .init()]
            for name in ["甲", "乙", "丙"] { world.files[name] = world.newID() }

            func fail(_ problem: String) -> Never? { XCTFail(run.failure(problem)); return nil }
            func pickWindow() -> Int? { world.windows.keys.sorted().randomElement(using: &random) }
            func pickPath() -> String? { world.files.keys.sorted().randomElement(using: &random) }

            for _ in 0..<60 {
                var problem: String?
                switch Int.random(in: 0..<20, using: &random) {
                case 0...3:
                    guard let key = pickWindow(), let path = pickPath(), let file = world.files[path] else { continue }
                    let ask = World.Ask(id: world.newID(), file: file, path: path, follows: Bool.random(using: &random))
                    run.record("窗口\(key)问\(path)（文件\(file)），弹窗\(ask.id)")
                    world.asked[ask.id] = ask
                    world.windows[key]?.queue.append(ask)
                case 4...6:
                    guard let key = pickWindow(), let window = world.windows[key], window.screen.canTap, let id = window.screen.id else { continue }
                    let answer = [Screen.Answer.confirm, .confirm, .cancel, .close].randomElement(using: &random) ?? .cancel
                    run.record("窗口\(key)里弹窗\(id)点了\(answer)")
                    world.windows[key]?.screen.tap(answer, length: Int.random(in: 0...4, using: &random))
                case 7:
                    // 早就该没了的按钮又来一次
                    guard let key = pickWindow(), let id = world.outcomes.keys.sorted().randomElement(using: &random) else { continue }
                    run.record("窗口\(key)里弹窗\(id)晚到的确认")
                    problem = world.confirm(id, in: key)
                case 8, 9:
                    guard let path = pickPath(), let file = world.files.removeValue(forKey: path) else { continue }
                    let new = "\(path)改"
                    let announced = Int.random(in: 0..<4, using: &random) > 0
                    run.record("\(path)改名为\(new)\(announced ? "" : "，通知没到")")
                    world.files[new] = file
                    if announced { problem = world.announce(removed: path, renamedTo: new) }
                    if Bool.random(using: &random) {
                        world.files[path] = world.newID()
                        run.record("原来的位置来了同名的\(world.files[path] ?? 0)")
                    }
                case 10:
                    guard let path = pickPath() else { continue }
                    let announced = Int.random(in: 0..<4, using: &random) > 0
                    world.files[path] = Bool.random(using: &random) ? world.newID() : nil
                    run.record("\(path)被删掉\(world.files[path].map { "，换成了\($0)" } ?? "")\(announced ? "" : "，通知没到")")
                    if announced { problem = world.announce(removed: path, renamedTo: nil) }
                case 11:
                    guard let key = pickWindow() else { continue }
                    world.windows[key]?.isCovered.toggle()
                    run.record("窗口\(key)\(world.windows[key]?.isCovered == true ? "被总览盖住" : "总览收掉")")
                case 12:
                    guard let key = pickWindow(), let id = world.windows[key]?.screen.id else { continue }
                    run.record("窗口\(key)里弹窗\(id)没弹上，或者被系统收走了")
                    world.windows[key]?.screen.drop()
                case 13:
                    guard let key = pickWindow() else { continue }
                    run.record("窗口\(key)关了")
                    for ask in world.windows[key]?.queue.withdraw(where: { _ in true }) ?? [] where problem == nil {
                        problem = world.settle(ask, .cancelled)
                        cancelledByWindow += 1
                    }
                    world.windows[key] = nil
                case 14 where world.windows.count < 3:
                    let key = world.newID()
                    run.record("开了窗口\(key)")
                    world.windows[key] = .init()
                default:
                    guard let key = pickWindow() else { continue }
                    problem = world.tick(
                        key, delay: [0, 0, 1, 4].randomElement(using: &random) ?? 0, length: Int.random(in: 0...4, using: &random),
                        refuses: Int.random(in: 0..<8, using: &random) == 0
                    )
                }
                if let problem { _ = fail(problem); return }
                if let problem = check(world) { _ = fail(problem); return }
            }

            // 都放开：盖着的收掉，用户把剩下的一个个答完。不能卡住，也不能有没出来过就没了的。
            run.record("都放开")
            for key in world.windows.keys { world.windows[key]?.isCovered = false }
            for _ in 0..<400 where world.windows.values.contains(where: { !$0.queue.isAtRest }) {
                for key in world.windows.keys.sorted() {
                    if let problem = world.tick(key, delay: 1, length: 2) { _ = fail(problem); return }
                    guard world.windows[key]?.screen.canTap == true else { continue }
                    world.windows[key]?.screen.tap(.confirm, length: 1)
                    shownInFull += 1
                }
            }
            if let problem = check(world) { _ = fail(problem); return }
            if let stuck = world.windows.values.first(where: { !$0.queue.isAtRest }) {
                _ = fail("弹窗\(stuck.queue.all.map(\.id))一直出不来"); return
            }
            if let lost = world.asked.keys.sorted().first(where: { world.outcomes[$0] == nil }) {
                _ = fail("弹窗\(lost)没有结果"); return
            }
            refused += world.outcomes.values.count { $0 == .refused }
            withdrawn += world.outcomes.values.count { $0 == .withdrawn }
        }
        if seeds.count > 100 {
            for (name, count) in [("收尾时答完的", shownInFull), ("目标变了没做的", refused), ("自动撤下的", withdrawn), ("窗口关了取消的", cancelledByWindow)] {
                XCTAssertGreaterThan(count, seeds.count / 10, "\(name)太少，这一路没走到")
            }
        }
    }

    private func check(_ world: World) -> String? {
        for (key, window) in world.windows {
            if window.queue.isShowing, let id = window.screen.id, id != window.queue.all.first?.id { return "窗口\(key)显示的不是最前面那一个" }
            if window.queue.isAtRest, window.screen.id != nil { return "窗口\(key)的屏幕上还有，队列却说收干净了" }
            for ask in window.queue.all where world.outcomes[ask.id] != nil { return "弹窗\(ask.id)有了结果还排着" }
        }
        for (file, dialog) in world.deleted {
            if world.asked[dialog]?.file != file { return "弹窗\(dialog)问的是\(world.asked[dialog]?.file ?? 0)，删掉的是\(file)" }
            if world.outcomes[dialog] != .confirmed { return "没有回答的弹窗\(dialog)删了东西" }
        }
        return nil
    }
}
