// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 显不显示行号每篇文稿各记各的（ADR-006「预览与编辑区」）：记下来的跟着文稿走，不串到别的文稿上。
@available(macOS 14, iOS 17, *)
@MainActor
final class DocumentLineNumbersTests: XCTestCase {
    @MainActor
    private final class World {
        let clock = ManualSessionClock()
        let files: MemoryFileSystem
        let channel = FileChangeChannel()
        /// 存盘的那一份，重开时从这里读。
        private(set) var saved: [WorkspacePath: Bool] = [:]
        private(set) var places: [WorkspacePath: SavedViewportSnapshot] = [:]
        private(set) var pool: SessionPool<DocumentSessionCore>!

        init() {
            files = MemoryFileSystem(clock: clock)
            relaunch()
        }

        /// 关掉 App 再打开：只剩磁盘上的文件和存下来的记录。
        func relaunch() {
            pool = SessionPool(
                workspace: files, files: files, snapshots: places, lineNumbers: saved, fileChanges: channel,
                persist: { [weak self] in self?.places = $0 }, persistLineNumbers: { [weak self] in self?.saved = $0 }
            )
        }

        func open(_ path: WorkspacePath) async throws -> DocumentSessionCore {
            let url = try XCTUnwrap(files.candidateFileAddress(for: path))
            if !files.fileExists(at: url) { files.install("原文\n", at: url) }
            let session = try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                DocumentSessionCore(logicalPath: path, document: MemoryDocument(fileURL: url, files: files), files: files, clock: clock)
            })
            await session.waitForOpening()
            XCTAssertTrue(session.isLoaded)
            return session
        }

        func freeze(_ session: DocumentSessionCore) {
            pool.freezeICloudSessions(generation: 1, oldRoot: nil, activeTabSessionIDs: [session.id])
            XCTAssertTrue(session.isFrozen)
        }

        func reload(accountChanged: Bool) async -> [SessionID: DocumentSessionCore.ReloadFrozenOutcome] {
            await pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: accountChanged,
                resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                makeFreshDocument: { [files] _, url in (MemoryDocument(fileURL: url, files: files), files) }
            )
        }
    }

    func testEachDocumentKeepsItsOwnChoiceAcrossRelaunches() async throws {
        let w = World()
        let shown = try await w.open("笔记/甲.md"), hidden = try await w.open("笔记/乙.md"), untouched = try await w.open("笔记/丙.md")
        XCTAssertNil(shown.showsLineNumbers, "没设过的照设置里的来")
        w.pool.setShowsLineNumbers(true, for: shown)
        w.pool.setShowsLineNumbers(false, for: hidden)
        XCTAssertNil(untouched.showsLineNumbers)
        XCTAssertEqual(w.saved, ["笔记/甲.md": true, "笔记/乙.md": false], "当场存下，不等关稿；没设过的不记")

        w.relaunch()
        for (path, expected) in [("笔记/甲.md", true), ("笔记/乙.md", false), ("笔记/丙.md", nil)] as [(WorkspacePath, Bool?)] {
            let session = try await w.open(path)
            XCTAssertEqual(session.showsLineNumbers, expected, path.address)
        }
        w.pool.setShowsLineNumbers(false, for: try await w.open("笔记/甲.md"))
        XCTAssertEqual(w.saved["笔记/甲.md"], false, "改回去的也记")
    }

    /// 放弃更改时光标位置作废，行号和正文无关，留着。
    func testDiscardingChangesKeepsTheChoice() async throws {
        let w = World()
        let session = try await w.open("甲.md")
        w.pool.setShowsLineNumbers(true, for: session)
        w.pool.snapshotAllAndPersist()
        XCTAssertNotNil(w.places["甲.md"])
        session.applyExternalBatchReplacement("不要了")
        await w.pool.discardAndWait(id: session.id, revision: session.mutationRevision)
        XCTAssertNil(w.pool.session(id: session.id))
        w.pool.snapshotAllAndPersist()
        XCTAssertNil(w.places["甲.md"])
        let reopened = try await w.open("甲.md")
        XCTAssertEqual(reopened.showsLineNumbers, true)
    }

    func testTheChoiceFollowsRenamesMovesAndDeletions() async throws {
        let w = World()
        for (path, shows) in [("旧/甲.md", true), ("旧/深/乙.md", false), ("旧名/丙.md", true), ("删/丁.md", true)] as [(WorkspacePath, Bool)] {
            w.pool.setShowsLineNumbers(shows, for: try await w.open(path))
        }
        // 文件夹改名，里面的跟着；名字只是开头一样的不动
        w.channel.publish(FileChangeBatch(internalRewrites: ["旧": "新"]))
        XCTAssertEqual(w.saved, ["新/甲.md": true, "新/深/乙.md": false, "旧名/丙.md": true, "删/丁.md": true])
        w.channel.publish(FileChangeBatch(caseOrNFCRenames: ["新/甲.md": "新/甲.MD"]))
        XCTAssertEqual(w.saved["新/甲.MD"], true)
        XCTAssertNil(w.saved["新/甲.md"])
        // 在 App 里删掉的不留给以后的同名文稿；外部的删除不知道是不是真删了，不凭它清
        w.channel.publish(FileChangeBatch(changes: [FileChange(path: "删", kind: .deleted, isDirectory: true, operationID: UUID())]))
        w.channel.publish(FileChangeBatch(changes: [FileChange(path: "旧名/丙.md", kind: .deleted)]))
        XCTAssertEqual(w.saved, ["新/甲.MD": true, "新/深/乙.md": false, "旧名/丙.md": true])
        // 关掉iCloud云盘、换了账号，云端的都清掉
        w.pool.setShowsLineNumbers(true, for: try await w.open("iCloud://戊.md"))
        w.pool.forgetRecords(matching: \.isInICloud)
        XCTAssertEqual(w.saved, ["新/甲.MD": true, "新/深/乙.md": false, "旧名/丙.md": true])
    }

    /// 和原件断开的旧页还能开关，但它的路径现在可能是另一篇的，不记。
    func testDetachedPageChangesOnlyItself() async throws {
        let w = World()
        let old = try await w.open("甲.md")
        w.pool.setShowsLineNumbers(false, for: old)
        old.applyExternalBatchReplacement("没存的字")
        old.detach(.deletedRemotely)
        let replacement = try await w.open("甲.md")
        XCTAssertNotEqual(replacement.id, old.id)

        w.pool.setShowsLineNumbers(true, for: old)
        XCTAssertEqual(old.showsLineNumbers, true)
        XCTAssertEqual(replacement.showsLineNumbers, false)
        XCTAssertEqual(w.saved, ["甲.md": false])
    }

    /// iCloud冻结着的时候也能开关，重新载入以后还在。换了账号，同一个路径是另一篇：清掉以后，开着的那一页和记录都从头算。
    func testChoiceMadeWhileFrozenSurvivesReloadUntilTheAccountChanges() async throws {
        for accountChanged in [false, true] {
            let what = "换号\(accountChanged)"
            let w = World()
            let session = try await w.open("iCloud://甲.md"), local = try await w.open("乙.md")
            w.pool.setShowsLineNumbers(false, for: local)
            w.freeze(session)
            w.pool.setShowsLineNumbers(true, for: session)
            if accountChanged { w.pool.forgetRecords(matching: \.isInICloud) }
            let outcomes = await w.reload(accountChanged: accountChanged)
            XCTAssertEqual(outcomes[session.id], .reloadedClean, what)
            XCTAssertEqual(session.showsLineNumbers, accountChanged ? nil : true, what)
            XCTAssertEqual(w.saved, accountChanged ? ["乙.md": false] : ["iCloud://甲.md": true, "乙.md": false], what)
            XCTAssertEqual(local.showsLineNumbers, false, what)
        }
    }

    /// 改名、移动到一个以前有过同名文稿的位置：带着自己的过去，自己没设过的也不接着用别人的。
    func testMovedDocumentsIgnoreLeftoversAtTheNewPath() async throws {
        let w = World()
        for path: WorkspacePath in ["旧.md", "夹/旧.md"] { w.pool.setShowsLineNumbers(false, for: try await w.open(path)) }
        w.pool.setShowsLineNumbers(true, for: try await w.open("设过.md"))
        w.relaunch()
        w.channel.publish(FileChangeBatch(internalRewrites: ["设过.md": "旧.md"]))
        XCTAssertEqual(w.saved, ["旧.md": true, "夹/旧.md": false])
        w.channel.publish(FileChangeBatch(internalRewrites: ["没设过的文件夹": "夹"]))
        XCTAssertEqual(w.saved, ["旧.md": true])
    }

    /// 几篇互相顶替着改名，各跟各的。
    func testRecordsFollowABatchThatSwapsNames() {
        var records = PathRecords(["甲.md": 1, "乙.md": 2, "丙.md": 3])
        XCTAssertTrue(records.follow(["甲.md": "乙.md", "乙.md": "甲.md"]))
        XCTAssertEqual(records.byPath, ["甲.md": 2, "乙.md": 1, "丙.md": 3])
        XCTAssertTrue(records.follow(["甲.md": "丙.md"]))
        XCTAssertEqual(records.byPath, ["乙.md": 1, "丙.md": 2])
        XCTAssertFalse(records.follow(["丁.md": "戊.md"]))
        XCTAssertFalse(records.remove { $0 == "丁.md" })
        XCTAssertTrue(records.remove { $0 == "乙.md" })
        XCTAssertEqual(records.byPath, ["丙.md": 2])
    }

    /// 两行外部文件夹并成一行：没有了的那一行里记着的跟过去，留下的那一行里自己记过的一条不动。移动不一样，目标那里剩下的是以前别的文稿的。
    func testRecordsOfTheSurvivingFolderStayOnAMerge() {
        let saved: [WorkspacePath: Int] = ["External://甲/稿.md": 1, "External://甲/只有甲.md": 2, "External://乙/稿.md": 3, "External://乙/只有乙.md": 4]
        var records = PathRecords(saved)
        XCTAssertTrue(records.follow(["External://甲": "External://乙"], mergesIntoExisting: true))
        XCTAssertEqual(records.byPath, ["External://乙/稿.md": 3, "External://乙/只有甲.md": 2, "External://乙/只有乙.md": 4])
        XCTAssertFalse(records.follow(["External://甲": "External://乙"], mergesIntoExisting: true), "再来一次什么都不动")
        records = PathRecords(saved)
        XCTAssertTrue(records.follow(["External://甲": "External://乙"]))
        XCTAssertEqual(records.byPath, ["External://乙/稿.md": 1, "External://乙/只有甲.md": 2])
    }

    /// NFC、NFD是同一篇，存的是最后一次的写法。
    func testRecordsTreatUnicodeSpellingsAsOneDocument() throws {
        let composed: WorkspacePath = "caf\u{E9}.md", decomposed: WorkspacePath = "cafe\u{301}.md"
        var records = PathRecords([composed: true])
        XCTAssertEqual(records[decomposed], true)
        records.respell(composed, as: decomposed)
        XCTAssertEqual(records.byPath.count, 1)
        let path = try XCTUnwrap(records.byPath.keys.first)
        XCTAssertTrue(path.isSpelledLike(decomposed))
    }
}
