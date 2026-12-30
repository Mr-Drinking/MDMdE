// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 重开App后正在恢复没存的字，还没打开完就来了要先关稿的文件操作（改名、移动，或者动它所在的文件夹）。
/// 打开停在哪一步由闸门定，不靠让出几拍去碰。
@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    /// 停住，等用例放行。
    @MainActor
    private final class Gate {
        private var waiting: CheckedContinuation<Void, Never>?
        private var isOpen = false
        private(set) var isReached = false

        func wait() async {
            isReached = true
            guard !isOpen else { return }
            await withCheckedContinuation { waiting = $0 }
        }

        func open() {
            isOpen = true
            waiting?.resume()
            waiting = nil
        }
    }

    /// 打开以前要先下载的一篇。
    private final class DownloadingSession: WatchedSession {
        var download: (() async throws -> Void)?
        private(set) var downloads = 0
        /// 关稿已经锁上编辑器，在等打开。先等附件，紧接着锁，锁的时候叫 `updateEditors`。
        private(set) var isClosingStarted = false
        private var hasWaitedForAttachments = false

        /// 关稿等完打开、还没往下走的那一刻。
        var afterOpening: (() -> Void)?

        override func waitForAttachments() async {
            if isClosingStarted {
                afterOpening?()
                afterOpening = nil
            }
            hasWaitedForAttachments = true
        }
        override func updateEditors(resignKeyboard: Bool) {
            if hasWaitedForAttachments, resignKeyboard { isClosingStarted = true }
        }
        func forgetClosing() { (hasWaitedForAttachments, isClosingStarted) = (false, false) }

        override func downloadBeforeOpening() -> Task<URL, Error>? {
            guard let download else { return nil }
            downloads += 1
            return Task { [originalURL] in
                try await download()
                return originalURL
            }
        }
    }

    /// 上次没存完就被结束，这次重开：备份在，原件是写备份时那一版，正在恢复。
    @MainActor
    private final class Recovery {
        let w = World()
        let path: WorkspacePath
        let url: URL
        let draft: SessionBackup
        let document: MemoryDocument
        private(set) var session: DownloadingSession!
        /// 系统文稿读完了，结果还没回到会话。
        let opening = Gate()
        private(set) var didRun = false
        private(set) var failure: (any Error)?

        init(cloud: Bool = false, account: Data? = nil, generation: UUID? = nil) async throws {
            let before = World()
            for world in [before, w] {
                // 和App一样：看不到的文件没有标识
                world.pool.backupOrigin = { [files = world.files] _, url in
                    BackupOrigin(url: url, fileID: files.fileExists(at: url) ? url.path : nil, account: account, generation: generation)
                }
            }
            let doc = try await before.open("夹/甲", cloud: cloud)
            doc.applyExternalBatchReplacement("没存的字\n")
            await before.files.clock.advance(by: 1000)
            await before.backups.drain()
            draft = try XCTUnwrap(before.disk.drafts[doc.id])
            path = doc.logicalPath
            url = doc.originalURL
            w.files.install("原文\n", at: url)
            w.disk.drafts[draft.id] = draft
            document = MemoryDocument(fileURL: url, files: w.files)
        }

        /// `holding`：停在系统文稿读完、结果还没回到会话的那一段。
        func restore(holding: Bool = true, download: (() async throws -> Void)? = nil) throws {
            if holding { document.beforeOpenCompletes = { [opening] in await opening.wait() } }
            session = DownloadingSession(id: draft.id, logicalPath: path, document: document, files: w.files, clock: w.files.clock)
            session.download = download
            XCTAssertNotNil(w.pool.restore(draft, at: url) { self.session })
        }

        /// 发起一笔要先关稿的操作，走到关稿在等打开为止。
        func operate(at target: WorkspacePath? = nil, _ body: @escaping @MainActor () async throws -> Void = {}) async -> Task<Void, Never> {
            didRun = false
            failure = nil
            session.forgetClosing()
            let task = Task {
                do {
                    try await w.pool.withClosedDocuments(at: [target ?? path]) {
                        didRun = true
                        try await body()
                    }
                } catch { failure = error }
            }
            for _ in 0..<1000 where !session.isClosingStarted { await Task.yield() }
            XCTAssertTrue(session.isClosingStarted, "没有走到关稿")
            return task
        }

        var blockedBy: UnsavedCloseReason? { (failure as? FileOperationBlocked)?.blockedBy?.reason }

        /// 字还在会话和备份里，会话没有离开池。
        func checkKept(_ label: String, file: StaticString = #filePath, line: UInt = #line) async {
            await w.backups.drain()
            XCTAssertFalse(didRun, "\(label)：操作做了", file: file, line: line)
            XCTAssertTrue(w.pool.session(id: draft.id) === session, "\(label)：会话离开了池", file: file, line: line)
            XCTAssertFalse(session.isClosed, "\(label)：关掉了", file: file, line: line)
            XCTAssertEqual(w.disk.drafts[draft.id]?.text, "没存的字\n", "\(label)：备份", file: file, line: line)
            // 冻结的iCloud路径本来就算忙
            XCTAssertEqual(w.pool.isBusy(path), session.isFrozen && path.isInICloud && w.pool.isICloudFrozen, "\(label)：还占着", file: file, line: line)
        }
    }

    // MARK: - 原件好好的

    /// 等恢复好、存进原件再关，操作照做。动的是它自己，或者它所在的文件夹；停在读盘上，或者读完了还没回到会话。
    func testFileOperationWaitsForRecoveryThenSavesAndCloses() async throws {
        for target: WorkspacePath in ["夹/甲.md", "夹"] {
            for isReading in [false, true] {
                let label = "动\(target.address)，\(isReading ? "停在读盘" : "读完了还没回来")"
                let r = try await Recovery()
                if isReading { r.w.files.holdCoordination() }
                try r.restore(holding: !isReading)
                for _ in 0..<1000 where !r.opening.isReached && r.w.files.heldCount == 0 { await Task.yield() }
                let moved = URL(fileURLWithPath: "/local/新夹/乙.md")
                let operation = await r.operate(at: target) { try await r.w.files.move(from: r.url, to: moved) }
                r.opening.open()
                r.w.files.releaseCoordination()
                await operation.value
                await r.w.backups.drain()
                XCTAssertNil(r.failure, label)
                XCTAssertTrue(r.didRun, label)
                XCTAssertFalse(r.session.isDetached, "\(label)：当成原件没了")
                XCTAssertTrue(r.session.isClosed, label)
                XCTAssertNil(r.w.pool.session(id: r.draft.id), label)
                XCTAssertEqual(r.w.files.text(at: moved), "没存的字\n", "\(label)：先存好再移动")
                XCTAssertNil(r.w.files.text(at: r.url), "\(label)：老地方又写出一份")
                XCTAssertNil(r.w.disk.drafts[r.draft.id], "\(label)：存进原件的备份该清掉")
            }
        }
    }

    /// 等的时候情况真的变了：照恢复的规矩办，操作拦下来、说对原因，原件一个字节也不动。
    func testRecoveryDuringClosingStillReportsWhatReallyHappened() async throws {
        let account = Data([1]), generation = UUID()
        let cases: [(label: String, reason: UnsavedCloseReason, original: String?, change: @MainActor (Recovery) throws -> Void)] = [
            ("原件真的没了", .deletedRemotely, nil, { $0.w.files.removeSilently(at: $0.url) }),
            ("读不出", .deletedRemotely, "原文\n", { $0.w.files.contentFailure = .permissionDenied }),
            ("换了账号", .deletedRemotely, "新账号\n", {
                $0.w.files.install("新账号\n", at: $0.url)
                $0.w.pool.backupOrigin = { BackupOrigin(url: $1, fileID: $1.path, account: Data([2]), generation: generation) }
            }),
            ("别处改过", .conflict(hasLocalChanges: true), "第二版\n", { $0.w.files.writeExternally("第二版\n", at: $0.url) }),
            ("写不进", .saveFailed, "原文\n", { $0.w.files.writeFailure = .noSpace }),
            ("冻结", .iCloudFrozen, "原文\n", {
                $0.w.pool.freezeICloudSessions(
                    generation: $0.w.files.iCloudFreeze.apply(.identityChanged(currentAccount: nil)).generation,
                    oldRoot: URL(fileURLWithPath: "/cloud"), activeTabSessionIDs: [$0.session.id]
                )
            }),
        ]
        for item in cases {
            let r = try await Recovery(cloud: true, account: account, generation: generation)
            r.w.files.holdCoordination()
            try r.restore(holding: false)
            for _ in 0..<1000 where r.w.files.heldCount == 0 { await Task.yield() }
            let operation = await r.operate()
            try item.change(r)
            r.w.files.releaseCoordination()
            await operation.value
            XCTAssertEqual(r.blockedBy, item.reason, item.label)
            XCTAssertEqual(r.session.isDetached, item.reason == .deletedRemotely, item.label)
            XCTAssertEqual(r.session.isFrozen, item.reason == .iCloudFrozen, item.label)
            XCTAssertTrue(r.session.isLoaded, item.label)
            XCTAssertEqual(r.session.currentText, "没存的字\n", item.label)
            await r.checkKept(item.label)
            await r.w.files.clock.advance(by: 3000)
            XCTAssertEqual(r.w.files.text(at: r.url), item.original, "\(item.label)：原件")
            guard item.label == "写不进" else { continue }
            // 能写了：接着能编辑，再来一次就做得成
            r.w.files.writeFailure = nil
            XCTAssertTrue(r.session.canEdit, item.label)
            await r.operate().value
            XCTAssertNil(r.failure, item.label)
            XCTAssertTrue(r.didRun, item.label)
            XCTAssertEqual(r.w.files.text(at: r.url), "没存的字\n", item.label)
        }
    }

    /// 上次其实存进去了，只是备份没来得及清：不再写一次，直接关。
    func testAlreadySavedDraftIsClosedWithoutWriting() async throws {
        let r = try await Recovery()
        r.w.files.install("没存的字\n", at: r.url)
        try r.restore()
        let operation = await r.operate()
        r.opening.open()
        await operation.value
        await r.w.backups.drain()
        XCTAssertNil(r.failure)
        XCTAssertTrue(r.didRun)
        XCTAssertTrue(r.w.files.writeLog.isEmpty)
        XCTAssertNil(r.w.disk.drafts[r.draft.id])
    }

    // MARK: - 还在下载

    private struct DownloadFailed: Error {}

    /// 关稿取消了下载：读不读得出还不知道，不当成没了。操作当场拦下，下载重新发起，下完照常接着写、再来一次做得成。
    /// 下载那边报的不一定是取消，也可能晚一步报成失败，或者已经下完了。
    func testCancelledDownloadKeepsRecovering() async throws {
        for (label, error) in [("报取消", CancellationError() as any Error), ("报成下载失败", DownloadFailed())] {
            let r = try await Recovery(cloud: true)
            let second = Gate()
            var attempts = 0
            try r.restore(holding: false) {
                attempts += 1
                guard attempts == 1 else { return await second.wait() }
                while !Task.isCancelled { await Task.yield() }
                throw error
            }
            for _ in 0..<1000 where !r.session.isDownloadingFromICloud { await Task.yield() }
            await r.operate().value
            XCTAssertEqual(r.blockedBy, .saveFailed, label)
            XCTAssertFalse(r.session.isDetached, "\(label)：当成原件没了")
            XCTAssertNil(r.session.loadError, label)
            XCTAssertTrue(r.session.needsAttentionBeforeLeaving, "\(label)：还有没存的字，不能不问就关")
            await r.checkKept(label)
            for _ in 0..<1000 where !second.isReached { await Task.yield() }
            XCTAssertEqual(r.session.downloads, 2, "\(label)：没有重新下载")
            second.open()
            await r.session.waitForOpening()
            XCTAssertTrue(r.session.canEdit, label)
            XCTAssertTrue(r.session.showsRecoveryNotice, label)
            XCTAssertEqual(r.session.currentText, "没存的字\n", label)
            await r.operate().value
            XCTAssertNil(r.failure, label)
            XCTAssertTrue(r.didRun, label)
            XCTAssertEqual(r.w.files.text(at: r.url), "没存的字\n", label)
        }
    }

    /// 取消的时候已经下完了：接着打开、存好、关掉。
    func testDownloadThatFinishesAnywayLetsTheOperationGoOn() async throws {
        let r = try await Recovery(cloud: true)
        try r.restore(holding: false) { while !Task.isCancelled { await Task.yield() } }
        for _ in 0..<1000 where !r.session.isDownloadingFromICloud { await Task.yield() }
        await r.operate().value
        XCTAssertNil(r.failure)
        XCTAssertTrue(r.didRun)
        XCTAssertEqual(r.w.files.text(at: r.url), "没存的字\n")
    }

    /// 真的下载不了：照旧是只读页。关稿取消过一次、重新下载又下不来的也一样，不是关稿取消的也要有结论，不会一直停在打开。
    func testFailedDownloadStillRecoversAsReadOnly() async throws {
        for (label, isOperating, error) in [
            ("没有操作", false, DownloadFailed() as any Error), ("取消过一次", true, DownloadFailed()),
            ("没有操作，报取消", false, CancellationError()),
        ] {
            let r = try await Recovery(cloud: true)
            var attempts = 0
            try r.restore(holding: false) {
                attempts += 1
                if isOperating, attempts == 1 { while !Task.isCancelled { await Task.yield() } }
                throw error
            }
            if isOperating {
                for _ in 0..<1000 where !r.session.isDownloadingFromICloud { await Task.yield() }
                await r.operate().value
            }
            await r.session.waitForOpening()
            XCTAssertTrue(r.session.isDetached, label)
            XCTAssertEqual(r.session.currentText, "没存的字\n", label)
            await r.checkKept(label)
            XCTAssertEqual(r.w.files.text(at: r.url), "原文\n", label)
        }
    }

    /// 下载取消了、还没重新发起，这时冻结或者断开：不会再打开了，当场恢复出来，说对原因。
    func testFreezeOrDetachRightAfterTheDownloadIsCancelled() async throws {
        for isFreezing in [true, false] {
            let label = isFreezing ? "冻结" : "断开"
            let r = try await Recovery(cloud: true)
            try r.restore(holding: false) {
                while !Task.isCancelled { await Task.yield() }
                throw CancellationError()
            }
            for _ in 0..<1000 where !r.session.isDownloadingFromICloud { await Task.yield() }
            let session = r.session!
            var isReached = false
            session.afterOpening = {
                isReached = true
                if isFreezing { session.freeze(generation: 1) } else { session.detach(.deletedRemotely) }
            }
            await r.operate().value
            XCTAssertTrue(isReached, label)
            XCTAssertEqual(r.blockedBy, isFreezing ? .iCloudFrozen : .deletedRemotely, label)
            XCTAssertTrue(session.isLoaded, label)
            XCTAssertTrue(session.hasUnsavedChanges, label)
            XCTAssertEqual(session.currentText, "没存的字\n", label)
            XCTAssertEqual(session.downloads, 1, label)
            await r.checkKept(label)
        }
    }

    // MARK: - 用户取消了操作

    /// 打开还停着就取消：打开完照常恢复，能接着写，不用再打字，没存的字自己会存进去。
    @available(macOS 15, iOS 18, *)
    func testStoppedOperationLeavesTheRecoveredPageEditable() async throws {
        let r = try await Recovery()
        try r.restore()
        let operation = FileOperation()
        r.session.forgetClosing()
        let task = operation.start { try? await r.w.pool.withClosedDocuments(at: [r.path]) { XCTFail("操作做了") } }
        for _ in 0..<1000 where !r.session.isClosingStarted { await Task.yield() }
        XCTAssertTrue(operation.cancel())
        XCTAssertFalse(r.w.pool.isBusy(r.path))
        r.opening.open()
        await task.value
        XCTAssertFalse(r.session.isDetached)
        XCTAssertTrue(r.session.canEdit)
        XCTAssertEqual(r.session.currentText, "没存的字\n")
        await r.checkKept("取消")
        await r.w.files.clock.advance(by: 2100)
        XCTAssertEqual(r.w.files.text(at: r.url), "没存的字\n")
        XCTAssertFalse(r.session.hasExternalConflict)
    }

    // MARK: - 打开途中正在核对原件还在不在

    /// 恢复完的那一刻核对还没有结论。原来的地址上看得到原件，就不当成没了：是同一个文件接着写，换成了另一个文件进冲突。
    func testRecoveryKeepsAnOriginalThatIsStillInPlaceDuringARemovalCheck() async throws {
        for isOther in [false, true] {
            let label = isOther ? "换成了另一个文件" : "原样写了一遍"
            let r = try await Recovery()
            try r.restore()
            for _ in 0..<1000 where !r.opening.isReached { await Task.yield() }
            try r.w.files.deleteExternally(at: r.url)
            r.w.files.writeExternally("原文\n", at: r.url)
            if isOther { r.w.pool.backupOrigin = { BackupOrigin(url: $1, fileID: "另一个文件") } }
            await r.w.files.clock.advance(by: 50)
            XCTAssertTrue(r.session.isCheckingExternalRemoval, "\(label)：没有走到核对")
            r.opening.open()
            await r.session.waitForOpening()
            XCTAssertFalse(r.session.isDetached, label)
            XCTAssertEqual(r.session.currentText, "没存的字\n", label)
            await r.checkKept(label)
            await r.w.files.clock.advance(by: 100)
            await r.session.waitForChecks()
            XCTAssertFalse(r.session.isDetached, label)
            XCTAssertFalse(r.session.isCheckingExternalRemoval, label)
            XCTAssertEqual(r.session.hasExternalConflict, isOther, label)
            await r.w.files.clock.advance(by: 3000)
            XCTAssertEqual(r.w.files.text(at: r.url), isOther ? "原文\n" : "没存的字\n", "\(label)：自动保存")
        }
    }

    /// 看不到原件：照旧是只读页，操作拦下。备份留着，哪怕那些字上次其实存进去过：原件没了，它就是最后一份。
    func testRecoveryIsReadOnlyWhenTheOriginalIsNotInPlace() async throws {
        let cases: [(label: String, change: @MainActor (Recovery) async throws -> Void)] = [
            ("删了", { try $0.w.files.deleteExternally(at: $0.url) }),
            ("移走了", { try await $0.w.files.move(from: $0.url, to: URL(fileURLWithPath: "/local/夹/乙.md")) }),
            ("移走了，同名位置上是别的文件", {
                try await $0.w.files.move(from: $0.url, to: URL(fileURLWithPath: "/local/夹/乙.md"))
                $0.w.files.install("原文\n", at: $0.url)
            }),
            ("文件夹读不出", {
                try $0.w.files.deleteExternally(at: $0.url)
                $0.w.files.inaccessibleParentURLs = [$0.url.deletingLastPathComponent()]
            }),
        ]
        for item in cases {
            for isSaved in [false, true] {
                let label = "\(item.label)，\(isSaved ? "其实存过" : "没存过")"
                let r = try await Recovery()
                if isSaved { r.w.files.install("没存的字\n", at: r.url) }
                try r.restore()
                for _ in 0..<1000 where !r.opening.isReached { await Task.yield() }
                let operation = await r.operate()
                try await item.change(r)
                let before = r.w.files.text(at: r.url)
                await r.w.files.clock.advance(by: 50)
                XCTAssertTrue(r.session.isCheckingExternalRemoval, "\(label)：没有走到核对")
                r.opening.open()
                await operation.value
                XCTAssertEqual(r.blockedBy, .deletedRemotely, label)
                XCTAssertTrue(r.session.isDetached, label)
                XCTAssertTrue(r.session.needsAttentionBeforeLeaving, "\(label)：不能不问就关")
                XCTAssertEqual(r.session.currentText, "没存的字\n", label)
                await r.w.files.clock.advance(by: 3000)
                await r.checkKept(label)
                XCTAssertEqual(r.w.files.text(at: r.url), before, label)
            }
        }
    }

    // MARK: - 随机序列

    /// 恢复的每一步都有长有短，途中随机来文件操作、取消、外部修改、删除、冻结和故障，先后不定。
    /// 字一直在；原件从没离开过就不能断开；信号停下以后一定走得完，能存、能关。
    @available(macOS 15, iOS 18, *)
    func testRandomRecoveryInterruptions() async throws {
        let seeds = SequenceRun.seeds("RECOVERY")
        for seed in seeds {
            let trace = SequenceRun(seed: seed, verbose: seeds.lowerBound == seeds.upperBound)
            var rng = SeededGenerator(seed: seed)
            let r = try await Recovery(cloud: true)
            let (files, text) = (r.w.files, "没存的字\n")
            /// 原件没了、读不出过，断开是对的。
            var mayDetach = false
            var isFrozen = false, isChanged = false
            var stepViolation: String?

            let openings = (0..<4).map { _ in Int.random(in: 0...40, using: &rng) }
            var opened = 0
            r.document.beforeOpenCompletes = {
                opened += 1
                for _ in 0..<openings[opened % openings.count] { await Task.yield() }
            }
            let downloads = (0..<4).map { _ in (turns: Int.random(in: 0...40, using: &rng), ending: Int.random(in: 0..<3, using: &rng)) }
            var started = 0
            let isDownloading = Bool.random(using: &rng)
            if Int.random(in: 0..<3, using: &rng) == 0 {
                trace.record("协调一开始就挂住")
                files.holdCoordination()
            }
            trace.record("开始恢复，\(isDownloading ? "要先下载" : "不用下载")")
            try r.restore(holding: false, download: isDownloading ? {
                let plan = downloads[started % downloads.count]
                started += 1
                for _ in 0..<plan.turns where !Task.isCancelled { await Task.yield() }
                guard Task.isCancelled else { return }
                // 取消了：报取消、报成下载失败，或者已经下完了
                if plan.ending == 0 { throw CancellationError() }
                if plan.ending == 1 { throw DownloadFailed() }
            } : nil)
            let session = r.session!
            var operation: (running: FileOperation, task: Task<Void, Never>)?
            var isOperating = false, didRun = false

            func violation() async -> String? {
                if let stepViolation { return stepViolation }
                await r.w.backups.drain()
                let isWritten = files.writeLog.contains { $0.text == text }
                if session.isClosed {
                    if !isWritten { return "没存就关了" }
                } else {
                    if r.w.pool.session(id: r.draft.id) !== session { return "没关就离开了池" }
                    // 存进去以后别处又改，页面跟着换是对的
                    if !isWritten, session.isLoaded, session.currentText != text { return "屏幕上的字不对：\(session.currentText)" }
                    if !isWritten, r.w.disk.drafts[r.draft.id]?.text != text { return "没存进去，备份却没了" }
                }
                if session.isDetached, !mayDetach { return "原件好好的，却断开了" }
                if r.document.opensWhileOpen + r.document.readCollisions > 0 { return "同一篇同时打开了两次" }
                // 没存的字是照“原文”写的，只能盖掉它，或者自己存过的
                if files.overwritten.contains(where: { !["原文\n", text].contains(String(decoding: $0, as: UTF8.self)) }) {
                    return "盖掉了外部修改"
                }
                return nil
            }

            for step in 0..<16 where !session.isClosed {
                switch Int.random(in: 0..<16, using: &rng) {
                case 0...3 where !isOperating && !didRun:
                    let target = Bool.random(using: &rng) ? r.path : r.path.container
                    trace.record("要先关稿的操作，动\(target.address)")
                    isOperating = true
                    let running = FileOperation()
                    operation = (running, running.start {
                        defer { isOperating = false }
                        do {
                            try await r.w.pool.withClosedDocuments(at: [target]) {
                                didRun = true
                                if !session.isClosed { stepViolation = "没关稿就做了操作" }
                            }
                        } catch let blocked as FileOperationBlocked {
                            if blocked.blockedBy?.reason == .deletedRemotely, !mayDetach { stepViolation = "说成已经删除" }
                        } catch {}
                    })
                case 4 where isOperating:
                    trace.record("取消操作：\(operation!.running.cancel())")
                case 5:
                    trace.record("外部\(step)")
                    isChanged = true
                    files.writeExternally("外部\(step)", at: r.url)
                case 6 where files.fileExists(at: r.url):
                    trace.record("原样整份换过")
                    let same = files.data(at: r.url)!
                    try files.deleteExternally(at: r.url)
                    files.writeExternally(same, at: r.url)
                case 7 where Int.random(in: 0..<4, using: &rng) == 0 && files.fileExists(at: r.url):
                    trace.record("在别处删了")
                    mayDetach = true
                    try files.deleteExternally(at: r.url)
                case 8 where Int.random(in: 0..<4, using: &rng) == 0:
                    trace.record("读不出")
                    mayDetach = true
                    files.contentFailure = .permissionDenied
                case 9 where Int.random(in: 0..<4, using: &rng) == 0 && !isFrozen:
                    trace.record("冻结")
                    isFrozen = true
                    r.w.pool.freezeICloudSessions(
                        generation: files.iCloudFreeze.apply(.identityChanged(currentAccount: nil)).generation,
                        oldRoot: URL(fileURLWithPath: "/cloud"), activeTabSessionIDs: [session.id]
                    )
                case 10:
                    let fault: MemoryFileSystem.Failure? = Bool.random(using: &rng) ? .noSpace : nil
                    trace.record("写入故障\(fault == nil ? "清除" : "")")
                    files.writeFailure = fault
                case 11:
                    trace.record("挂住协调")
                    files.holdCoordination()
                case 12:
                    trace.record("放开协调")
                    files.releaseCoordination()
                case 13:
                    let milliseconds = Int.random(in: 0...2600, using: &rng)
                    trace.record("推进\(milliseconds)毫秒")
                    await files.clock.advance(by: milliseconds, waiting: false)
                default:
                    let turns = Int.random(in: 1...30, using: &rng)
                    trace.record("过\(turns)拍")
                    for _ in 0..<turns { await Task.yield() }
                }
                if let found = await violation() {
                    files.releaseCoordination()
                    return XCTFail(trace.failure(found))
                }
            }

            trace.record("信号停下")
            files.releaseCoordination()
            (files.writeFailure, files.contentFailure) = (nil, nil)
            await operation?.task.value
            await session.waitForOpening()
            await files.clock.advance(by: 5000)
            for task in files.clock.startedActions { await task.value }
            await session.waitForChecks()
            await files.clock.advance(by: 5000)
            await session.waitForChecks()
            var found = await violation()
            if found == nil, !session.isClosed {
                if !session.isLoaded {
                    found = "一直停在打开"
                } else if !session.isDetached, !isFrozen, !session.hasExternalConflict {
                    let isSaved = await session.flushSaveIfNeeded()
                    let isClosed = await session.closeDocument()
                    if !isSaved || !isClosed || (!isChanged && files.text(at: r.url) != text) { found = "存不进、关不掉" }
                }
            }
            if let found { return XCTFail(trace.failure(found)) }
        }
    }
}
