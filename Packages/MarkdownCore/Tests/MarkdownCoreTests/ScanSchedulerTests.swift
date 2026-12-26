// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 分份扫描的先后：每次扫描停在手里，由用例决定什么时候回来、回不回来。
@available(macOS 15, *)
@MainActor
final class ScanSchedulerTests: XCTestCase {
    func testOneStuckPartDoesNotHoldTheOthers() async {
        let disk = FakeDisk()
        let everything = disk.waiter(for: ["本机", "网盘"])
        let local = disk.waiter(for: ["本机"])
        await disk.settle()
        await disk.finish("本机")
        await disk.finish("本机")
        XCTAssertTrue(local.isDone)
        XCTAssertFalse(everything.isDone, "要求等网盘的才等它")
        XCTAssertEqual(disk.applied["本机"], [0, 0])
        await disk.finish("网盘")
        XCTAssertTrue(everything.isDone)
    }

    /// 扫着的时候要求的几次合成一次，要等到下一次：在扫的那一次可能没看到刚才的改动。
    func testRequestsDuringAScanShareTheNextOne() async {
        let disk = FakeDisk()
        let first = disk.waiter(for: ["本机"])
        await disk.settle()
        disk.contents = 1
        let later = (0..<3).map { _ in disk.waiter(for: ["本机"]) }
        await disk.settle()
        XCTAssertEqual(disk.running["本机"]?.count, 1)
        await disk.finish("本机")
        XCTAssertTrue(first.isDone)
        XCTAssertFalse(later.contains(where: \.isDone))
        await disk.finish("本机")
        XCTAssertTrue(later.allSatisfy(\.isDone))
        XCTAssertEqual(disk.applied["本机"], [0, 1], "后来的三次只多扫一次")
        XCTAssertNil(disk.running["本机"])
    }

    /// 卡住的时候换了地址：不等它回来，马上按新的扫，原来等着的人跟过去。它后来回来也不套上。
    func testChangedBasisStartsOverAtOnceAndTheWaitersFollow() async {
        let disk = FakeDisk()
        let before = disk.waiter(for: ["网盘"])
        await disk.settle()
        disk.bases["网盘"] = "新地址"
        let after = disk.waiter(for: ["网盘"])
        await disk.settle()
        XCTAssertEqual(disk.running["网盘"]?.map(\.basis), ["原地址", "新地址"])
        await disk.finish("网盘", last: true)
        XCTAssertTrue(before.isDone && after.isDone)
        XCTAssertEqual(disk.appliedBases["网盘"], ["新地址"])
        await disk.finish("网盘")
        XCTAssertEqual(disk.appliedBases["网盘"], ["新地址"], "旧地址的结果不要")
    }

    /// 依据变了，但没有人再要求扫：回来的结果不套上，自己按新的重扫。
    func testResultWithAnOldBasisIsScannedAgain() async {
        let disk = FakeDisk()
        let waiter = disk.waiter(for: ["网盘"])
        await disk.settle()
        disk.bases["网盘"] = "新地址"
        await disk.finish("网盘")
        XCTAssertFalse(waiter.isDone)
        await disk.finish("网盘")
        XCTAssertTrue(waiter.isDone)
        XCTAssertEqual(disk.appliedBases["网盘"], ["新地址"])
    }

    func testRemovingAStuckPartReleasesEveryone() async {
        let disk = FakeDisk()
        let waiters = [disk.waiter(for: ["网盘"]), disk.waiter(for: ["网盘"])]
        await disk.settle()
        disk.remove("网盘")
        await disk.settle()
        XCTAssertTrue(waiters.allSatisfy(\.isDone))
        // 又挂回来，移除以前的那一次这时才回来：不套上，等新的
        disk.bases["网盘"] = "原地址"
        disk.contents = 1
        let again = disk.waiter(for: ["网盘"])
        await disk.settle()
        await disk.finish("网盘")
        XCTAssertNil(disk.applied["网盘"])
        XCTAssertFalse(again.isDone)
        await disk.finish("网盘")
        XCTAssertTrue(again.isDone)
        XCTAssertEqual(disk.applied["网盘"], [1])
    }

    /// 票作废了：拿着它的马上放行，不拿票的、拿别的票的照样等着，扫描也照常。
    func testGivingUpATicketReleasesOnlyItsHolders() async {
        let disk = FakeDisk()
        let old = UUID(), new = UUID()
        let plain = disk.waiter(for: ["网盘"]), first = disk.waiter(for: ["网盘"], ticket: old), second = disk.waiter(for: ["网盘"], ticket: new)
        await disk.settle()
        disk.giveUp(old)
        await disk.settle()
        XCTAssertTrue(first.isDone)
        XCTAssertFalse(plain.isDone || second.isDone)
        for _ in 0..<2 { await disk.finish("网盘") }
        XCTAssertTrue(plain.isDone && second.isDone)
        XCTAssertEqual(disk.problems, [])
    }

    /// 换上的那一下里又要求扫描、又移除了它，都不能乱。
    func testApplyingCanRequestOrRemove() async {
        let disk = FakeDisk()
        disk.onApply = { part in
            disk.onApply = nil
            disk.scheduler.request(part)
        }
        let waiter = disk.waiter(for: ["本机"])
        await disk.settle()
        await disk.finish("本机")
        XCTAssertTrue(waiter.isDone)
        disk.onApply = { disk.remove($0) }
        await disk.finish("本机")
        XCTAssertEqual(disk.applied["本机"]?.count, 2)
        await disk.settle()
        XCTAssertNil(disk.running["本机"])
    }

    /// 随机地改磁盘、要求扫描、换地址、移除、挂回来、作废票，让扫描按任意先后回来。每个等的人放行时，或者它要的那一份没有了、
    /// 它的票作废了，或者换上过一次在它要求以后才开始的扫描；换上的总是现在的地址。最后所有扫描都回来，没有人还等着。
    func testRandomInterleavings() async {
        for seed in SequenceRun.seeds("SCAN") {
            var random = SeededGenerator(seed: seed)
            let disk = FakeDisk()
            var waiters: [FakeDisk.Waiter] = []
            let parts = ["本机", "网盘"]
            var ticket = UUID()
            for step in 0..<40 {
                let part = parts[Int(random.next() % 2)]
                switch random.next() % 9 {
                case 0: disk.contents = step
                case 1, 2: waiters.append(disk.waiter(for: [part]))
                case 3: disk.bases["网盘"] = "地址\(step)"
                case 4:
                    if disk.bases["网盘"] == nil { disk.bases["网盘"] = "挂回来\(step)" } else { disk.remove("网盘") }
                case 5: waiters.append(disk.waiter(for: [part], ticket: ticket))
                case 6:
                    // 换了代次以后还拿旧票来等的，一开始就不等（`WorkspaceStore.rescan(touching:generation:)`）
                    disk.giveUp(ticket)
                    ticket = UUID()
                default: await disk.finish(part, last: random.next() % 2 == 0)
                }
                if random.next() % 2 == 0 { await disk.settle() }
            }
            for _ in 0..<60 {
                for part in parts { await disk.finish(part) }
            }
            XCTAssertTrue(waiters.allSatisfy(\.isDone), "种子 \(seed)：还有人等着")
            XCTAssertEqual(disk.problems, [], "种子 \(seed)")
        }
    }
}

@available(macOS 15, *)
@MainActor
private final class FakeDisk {
    @MainActor final class Waiter { var isDone = false }

    struct Running {
        let basis: String
        let contents: Int
        let resume: CheckedContinuation<Int, Never>
    }

    var contents = 0
    var bases: [String: String] = ["本机": "文稿目录", "网盘": "原地址"]
    var running: [String: [Running]] = [:]
    var applied: [String: [Int]] = [:]
    var appliedBases: [String: [String]] = [:]
    var problems: [String] = []
    var onApply: ((String) -> Void)?
    private var starts: [String: Int] = [:]
    private var lastAppliedStart: [String: Int] = [:]
    private var order = 0
    private(set) lazy var scheduler = ScanScheduler<String, String, (start: Int, basis: String, contents: Int)>(
        basis: { [unowned self] in bases[$0] },
        scan: { [unowned self] part, basis in
            order += 1
            let start = order
            if running[part]?.contains(where: { $0.basis == basis }) == true, (removals[part] ?? -1) < 0 {
                problems.append("\(part)同一个地址同时扫两次")
            }
            let seen = await withCheckedContinuation { running[part, default: []].append(Running(basis: basis, contents: contents, resume: $0)) }
            return (start, basis, seen)
        },
        apply: { [unowned self] part, output in
            if output.basis != bases[part] { problems.append("\(part)套上了\(output.basis)") }
            applied[part, default: []].append(output.contents)
            appliedBases[part, default: []].append(output.basis)
            lastAppliedStart[part] = output.start
            onApply?(part)
        }
    )

    /// 要求扫这几份，等它们换上；放行时核对。
    func waiter(for parts: [String], ticket: UUID? = nil) -> Waiter {
        let waiter = Waiter()
        let asked = order
        let wanted = parts.map { ($0, scheduler.request($0)) }
        Task { @MainActor in
            for (part, number) in wanted {
                guard ticket.map(givenUp.contains) != true else { break }
                await scheduler.wait(for: part, until: number, ticket: ticket)
                guard ticket.map(givenUp.contains) != true else { break }
                let wasRemoved = number == 0 || (removals[part] ?? -1) >= asked
                if !wasRemoved, (lastAppliedStart[part] ?? 0) <= asked { problems.append("\(part)没扫到就放行了") }
            }
            waiter.isDone = true
        }
        return waiter
    }

    private var removals: [String: Int] = [:]
    private var givenUp: Set<UUID> = []

    func giveUp(_ ticket: UUID) {
        givenUp.insert(ticket)
        scheduler.giveUp(ticket)
    }

    func remove(_ part: String) {
        bases[part] = nil
        removals[part] = order
        scheduler.request(part)
    }

    /// 让这一份正在扫的（最早或最晚的）一次回来。
    func finish(_ part: String, last: Bool = false) async {
        await settle()
        guard var list = running[part], !list.isEmpty else { return }
        let done = last ? list.removeLast() : list.removeFirst()
        running[part] = list.isEmpty ? nil : list
        done.resume.resume(returning: done.contents)
        await settle()
    }

    /// 主线程上排着的都轮过去：每一步（开始扫、换上、放行）都是主线程上接着排的一件事。
    func settle() async {
        for _ in 0..<12 {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
    }
}
