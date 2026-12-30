// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 打开途中原件在别处改了，或者打开到一半离开又回来。系统文稿读完、结果还没回到会话的那一段，用`beforeOpenCompletes`停住。
@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    @MainActor
    private final class Opening {
        let w = World()
        let url: URL
        let document: MemoryDocument
        let draft: WatchedSession

        init(_ name: String, path: WorkspacePath? = nil, at url: URL? = nil) {
            let address = url ?? URL(fileURLWithPath: "/local/\(name).md")
            self.url = address
            w.files.install("第一版\n", at: address)
            document = MemoryDocument(fileURL: address, files: w.files)
            draft = WatchedSession(
                logicalPath: path ?? WorkspacePath(test: "\(name).md"), document: document, files: w.files, clock: w.files.clock
            )
        }

        @discardableResult
        func borrow() -> DocumentSessionCore? {
            w.pool.obtain(path: draft.logicalPath, fileURL: url, reuse: { _ in }, create: { draft })
        }

        /// 送到通知、走完核对原件的100毫秒、做完会话自己排的检查。不另外叫它查：漏了的会被那一次补上。
        func settle(milliseconds: Int = 5000) async {
            await w.files.clock.advance(by: milliseconds)
            await draft.waitForChecks()
        }

        /// 通知一条也不来。
        func writeSilently(_ text: String) {
            w.files.deliveryDelays = [[]]
            w.files.writeExternally(text, at: url)
        }

        func check(_ text: String, conflict: Bool = false, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(draft.currentText, text, "\(label)：屏幕上的字", file: file, line: line)
            XCTAssertEqual(draft.hasExternalConflict, conflict, "\(label)：冲突", file: file, line: line)
            XCTAssertTrue(draft.isLoaded, "\(label)：载入", file: file, line: line)
            XCTAssertFalse(draft.isCheckingExternalRemoval, "\(label)：还停在核对原件", file: file, line: line)
            XCTAssertEqual(document.opensWhileOpen, 0, "\(label)：已经开着又打开", file: file, line: line)
            XCTAssertEqual(document.readCollisions, 0, "\(label)：同时读了两次", file: file, line: line)
        }
    }

    // MARK: - 打开还没完成时别处存了

    func testChangeWhileOpeningIsPickedUp() async throws {
        let changes: [(String, @MainActor (Opening) async throws -> Void)] = [
            ("通知在载入以前到", {
                $0.w.files.writeExternally("第二版\n", at: $0.url)
                await $0.settle(milliseconds: 0)
            }),
            ("通知在载入以后到", {
                $0.w.files.deliveryDelays = [[500]]
                $0.w.files.writeExternally("第二版\n", at: $0.url)
            }),
            ("没有通知", { $0.writeSilently("第二版\n") }),
            ("通知到了，修改时间没变", {
                $0.w.files.writeExternallyPreservingTimestamp("第二版\n", at: $0.url, notifies: true)
                await $0.settle(milliseconds: 0)
            }),
            ("系统自己重读到了", {
                $0.writeSilently("第二版\n")
                await $0.document.rereadBySystem()
                await $0.draft.waitForChecks()
            }),
            ("整份换过，载入以前核对完", {
                try $0.w.files.deleteExternally(at: $0.url)
                $0.w.files.writeExternally("第二版\n", at: $0.url)
                await $0.settle(milliseconds: 200)
            }),
            ("整份换过，载入以后才核对完", {
                try $0.w.files.deleteExternally(at: $0.url)
                $0.w.files.writeExternally("第二版\n", at: $0.url)
                await $0.settle(milliseconds: 50)
            }),
        ]
        for (label, change) in changes {
            let o = Opening("打开途中")
            var failure: Error?
            o.document.beforeOpenCompletes = { [unowned o] in
                do { try await change(o) } catch { failure = error }
            }
            o.borrow()
            await o.draft.waitForOpening()
            await o.settle()
            if let failure { throw failure }
            o.check("第二版\n", label)
            XCTAssertFalse(o.draft.hasUnsavedChanges, label)
            // 记下的时间是读到的那一版的：再改一次、没有通知，回前台巡检也认得出
            o.writeSilently("第三版\n")
            await o.w.pool.checkExternalModifications().value
            o.check("第三版\n", "\(label)，以后巡检")
        }
    }

    /// 载入以后马上接着写，那次补查才轮到：两边都改了，进冲突，字和外面那一版都在。
    func testTypingOnTheOldVersionBeforeTheMissedCheckConflicts() async throws {
        let o = Opening("接着写")
        o.document.beforeOpenCompletes = { [unowned o] in
            o.w.files.writeExternally("第二版\n", at: o.url)
            await o.settle(milliseconds: 0)
            o.w.files.holdCoordination()
        }
        o.borrow()
        await o.draft.waitForOpening()
        o.draft.applyExternalBatchReplacement("没存的字\n")
        o.w.files.releaseCoordination()
        await o.draft.waitForChecks()
        o.check("没存的字\n", conflict: true, "接着写")
        let isSaved = await o.draft.flushSaveIfNeeded()
        XCTAssertFalse(isSaved)
        XCTAssertEqual(o.w.files.text(at: o.url), "第二版\n")
    }

    /// 没有人在外面改：不多读，不进冲突，打的字照常存进去。原样写了一遍的也一样。
    func testOpeningWithoutChangesReadsOnceAndSavesTyping() async throws {
        for (label, rewrites) in [("没有动静", false), ("原样写了一遍", true)] {
            let o = Opening("照常")
            if rewrites {
                o.document.beforeOpenCompletes = { [unowned o] in
                    o.w.files.writeExternally("第一版\n", at: o.url)
                    await o.settle(milliseconds: 0)
                }
            }
            o.borrow()
            await o.draft.waitForOpening()
            o.draft.applyExternalBatchReplacement("没存的字\n")
            await o.draft.waitForChecks()
            o.check("没存的字\n", label)
            XCTAssertEqual(o.w.files.reads(at: o.url), rewrites ? 2 : 1, "\(label)：读盘次数")
            XCTAssertEqual(o.w.files.history(at: o.url).filter { $0 == .adopted("第一版\n") }.count, 1, label)
            let isSaved = await o.draft.flushSaveIfNeeded()
            XCTAssertTrue(isSaved, label)
            XCTAssertEqual(o.w.files.text(at: o.url), "没存的字\n", label)
        }
    }

    // MARK: - 打开到一半离开，又点回来

    /// 系统文稿其实已经开着：接着用它，不再打开一次。
    func testReturningToAHalfOpenedDocumentDoesNotOpenItTwice() async throws {
        for change in ["没改", "没有通知", "通知到了", "正在自己重读", "自己重读完了"] {
            let o = Opening("又点回来")
            var reread: Task<Void, Never>?
            var isAway = false
            o.document.beforeOpenCompletes = { [unowned o] in
                guard !isAway else { return }
                isAway = true
                o.w.pool.pruneUnused(keeping: [], activeWindowIDs: [])
                // 修剪轮到了，正等着打开结束
                for _ in 0..<1000 where o.draft.canPrune { await Task.yield() }
                XCTAssertFalse(o.draft.canPrune, "没有走到修剪途中")
                switch change {
                case "没有通知": o.writeSilently("第二版\n")
                case "通知到了":
                    o.w.files.writeExternally("第二版\n", at: o.url)
                    await o.w.files.clock.advance(by: 0)
                case "正在自己重读":
                    o.writeSilently("第二版\n")
                    o.w.files.holdCoordination()
                    reread = Task { await o.document.rereadBySystem() }
                    for _ in 0..<1000 where o.w.files.heldCount == 0 { await Task.yield() }
                    XCTAssertEqual(o.w.files.heldCount, 1, "系统没有在重读")
                case "自己重读完了":
                    o.writeSilently("第二版\n")
                    await o.document.rereadBySystem()
                default: break
                }
                XCTAssertTrue(o.borrow() === o.draft, change)
            }
            o.borrow()
            for _ in 0..<5000 where !o.draft.isLoaded && o.document.readCollisions == 0 { await Task.yield() }
            // 系统已经读到的，载入时就是新的，不先露出旧的
            if change == "自己重读完了" { XCTAssertEqual(o.draft.currentText, "第二版\n", "刚载入时") }
            o.w.files.releaseCoordination()
            await reread?.value
            await o.draft.waitForOpening()
            await o.settle()
            o.check(change == "没改" ? "第一版\n" : "第二版\n", change)
            XCTAssertFalse(o.document.isOriginalClosed, change)
            XCTAssertEqual(o.w.files.history(at: o.url).filter { $0 == .adopted("第一版\n") }.count, 1, "\(change)：旧的只载入一次")
            o.draft.applyExternalBatchReplacement("没存的字\n")
            let isSaved = await o.draft.flushSaveIfNeeded()
            XCTAssertTrue(isSaved, change)
            XCTAssertEqual(o.w.files.text(at: o.url), "没存的字\n", change)
        }
    }

    /// 没载入就关上了，关的途中又点回来：要重新打开，拿重新读到的那一版，不先露出旧的。
    func testReturningWhileAHalfOpenedDocumentClosesShowsTheNewVersion() async throws {
        let o = Opening("关上又回来")
        var isAway = false
        o.document.beforeOpenCompletes = { [unowned o] in
            guard !isAway else { return }
            isAway = true
            o.w.pool.pruneUnused(keeping: [], activeWindowIDs: [])
            for _ in 0..<1000 where o.draft.canPrune { await Task.yield() }
        }
        o.document.beforeCloseCompletes = { [unowned o] in
            o.document.beforeCloseCompletes = {}
            XCTAssertTrue(o.borrow() === o.draft)
            o.writeSilently("第二版\n")
        }
        o.borrow()
        for _ in 0..<5000 where !o.draft.isLoaded { await Task.yield() }
        XCTAssertEqual(o.draft.currentText, "第二版\n", "刚载入时")
        await o.settle()
        o.check("第二版\n", "关上又回来")
        XCTAssertFalse(o.document.isOriginalClosed)
    }

    /// 载入好的一篇，修剪到关上了又被借走、重新打开。重新打开途中的更改同样要认得出，没存的字不动。
    func testChangeWhileReopeningAfterARefusedCloseIsPickedUp() async throws {
        for typed in [false, true] {
            for notified in [false, true] {
                let label = "重新打开，\(typed ? "有" : "没有")没存的字，通知\(notified ? "来了" : "没来")"
                let o = Opening("重新打开")
                o.borrow()
                await o.draft.waitForOpening()
                await o.settle()
                o.document.beforeCloseCompletes = { [unowned o] in
                    o.document.beforeCloseCompletes = {}
                    o.borrow()
                    o.document.beforeOpenCompletes = { [unowned o] in
                        o.document.beforeOpenCompletes = {}
                        if notified {
                            o.w.files.writeExternally("第二版\n", at: o.url)
                            await o.w.files.clock.advance(by: 0)
                        } else {
                            o.writeSilently("第二版\n")
                        }
                        // 真的系统文稿这时还没放开编辑，听写、写作工具照样送得进来
                        if typed { o.draft.userEdited("没存的字\n", synchronizeEditors: {}) }
                    }
                }
                await o.w.pool.closeUnusedSession(o.draft.id)
                await o.draft.waitForChecks()
                o.check(typed ? "没存的字\n" : "第二版\n", conflict: typed, label)
                XCTAssertFalse(o.document.isOriginalClosed, label)
                XCTAssertEqual(o.w.files.text(at: o.url), "第二版\n", label)
            }
        }
    }

    // MARK: - 外部文件夹上次扫描列不出，后来恢复了

    /// 原件就在原来的地址上、读得到，不等下一次扫描。
    func testReplacedOriginalIsReadThoughTheLastScanCouldNotListTheFolder() async throws {
        for typed in [false, true] {
            let o = Opening("外接", path: "External://外接/甲.md", at: URL(fileURLWithPath: "/external/外接/甲.md"))
            o.borrow()
            await o.draft.waitForOpening()
            await o.settle()
            o.w.pool.isWorkspaceInaccessible = { _ in true }
            try o.w.files.deleteExternally(at: o.url)
            o.w.files.writeExternally("第二版\n", at: o.url)
            if typed { o.draft.applyExternalBatchReplacement("没存的字\n") }
            await o.settle(milliseconds: 1000)
            o.check(typed ? "没存的字\n" : "第二版\n", conflict: typed, "整份换过，没存的字\(typed)")
            XCTAssertEqual(o.w.files.text(at: o.url), "第二版\n")
        }
    }

    /// 说原件没了、移走了，仍要等文件夹扫到：原件看不到，或者父目录读不出，都停着。看得到了，来一条通知就接着核对。
    func testMissingOriginalStillWaitsForTheFolder() async throws {
        let o = Opening("外接", path: "External://外接/甲.md", at: URL(fileURLWithPath: "/external/外接/甲.md"))
        o.borrow()
        await o.draft.waitForOpening()
        await o.settle()
        o.draft.applyExternalBatchReplacement("没存的字\n")
        o.w.pool.isWorkspaceInaccessible = { _ in true }
        try o.w.files.deleteExternally(at: o.url)
        await o.settle(milliseconds: 1000)
        XCTAssertTrue(o.draft.isCheckingExternalRemoval, "原件看不到：停着")
        XCTAssertFalse(o.draft.isDetached)
        o.w.files.inaccessibleParentURLs = [o.url.deletingLastPathComponent()]
        o.w.files.writeExternally("第一版\n", at: o.url)
        await o.settle(milliseconds: 1000)
        XCTAssertTrue(o.draft.isCheckingExternalRemoval, "父目录读不出：停着")
        XCTAssertEqual(o.w.files.text(at: o.url), "第一版\n", "停着不写")
        o.w.files.inaccessibleParentURLs = []
        o.document.onPresentedItemDidChange?()
        await o.settle()
        o.check("没存的字\n", "恢复以后")
        let isSaved = await o.draft.flushSaveIfNeeded()
        XCTAssertTrue(isSaved)
        XCTAssertEqual(o.w.files.text(at: o.url), "没存的字\n")
    }

    /// 移走的不算看得到：同名位置上又有了别的文件，也不接回去。
    func testMovedOriginalStillWaitsForTheFolder() async throws {
        let o = Opening("外接", path: "External://外接/甲.md", at: URL(fileURLWithPath: "/external/外接/甲.md"))
        o.borrow()
        await o.draft.waitForOpening()
        await o.settle()
        o.w.pool.isWorkspaceInaccessible = { _ in true }
        try await o.w.files.move(from: o.url, to: URL(fileURLWithPath: "/external/外接/乙.md"))
        o.w.files.install("别的文件\n", at: o.url)
        await o.settle(milliseconds: 1000)
        XCTAssertEqual(o.draft.currentText, "第一版\n")
        XCTAssertTrue(o.document.isWriteLockedPermanently)
        XCTAssertTrue(o.draft.isCheckingExternalRemoval)
        o.w.pool.isWorkspaceInaccessible = { _ in false }
        o.w.pool.retryRemovalChecks()
        XCTAssertTrue(o.draft.isDetached)
        XCTAssertEqual(o.w.files.text(at: o.url), "别的文件\n")
    }
}
