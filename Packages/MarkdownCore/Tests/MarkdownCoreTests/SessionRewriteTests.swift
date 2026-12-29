// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 「统一所有文稿的格式」轮到打开着的一篇：先留原件再改，任何一步不成都不丢字，也不写错。
@MainActor
final class SessionRewriteTests: XCTestCase {
    private let style = ListFormat(bullet: .dash)
    private var kept: [(original: String, written: String)] = []

    private func rewrite(_ session: DocumentSessionCore, keeping: @MainActor () async -> Bool = { true }) async -> DocumentSessionCore.RewriteOutcome {
        await session.rewrite({ self.style.unified($0) }) { original, written in
            guard await keeping() else { return false }
            self.kept.append((String(decoding: original, as: UTF8.self), String(decoding: written, as: UTF8.self)))
            return true
        }
    }

    /// 没存的字先存进去，留下的原件里也有；改完存好，没有要存的。
    func testKeepsTheOriginalThenSaves() async throws {
        let w = SessionTimingTests.World(), session = try await w.open("甲", text: "* 甲\n")
        session.applyExternalBatchReplacement("* 甲\n* 刚打的")
        let outcome = await rewrite(session)
        XCTAssertEqual(outcome, .rewritten)
        XCTAssertEqual(kept.map(\.original), ["* 甲\n* 刚打的\n"])
        XCTAssertEqual(kept.map(\.written), ["- 甲\n- 刚打的\n"])
        XCTAssertEqual(w.files.text(at: session.fileURL), "- 甲\n- 刚打的\n")
        XCTAssertEqual(session.currentText, "- 甲\n- 刚打的")
        XCTAssertFalse(session.hasUnsavedChanges || session.hasExternalConflict)
        await w.files.clock.advance(by: 20_000)
        await w.backups.drain()
        XCTAssertTrue(w.disk.drafts.isEmpty && w.files.copies.isEmpty)
    }

    /// 不用改的一个字节都不写，也不留原件；换行、文末的空行照原来的。
    func testLeavesDocumentsAloneWhenNothingChanges() async throws {
        let w = SessionTimingTests.World(), session = try await w.open("甲", text: "- 甲\r\n\r\n\r\n")
        let writes = w.files.writeLog.count, outcome = await rewrite(session)
        XCTAssertEqual(outcome, .unchanged)
        await w.files.clock.advance(by: 20_000)
        XCTAssertEqual(w.files.writeLog.count, writes)
        XCTAssertEqual(w.files.text(at: session.fileURL), "- 甲\r\n\r\n\r\n")
        XCTAssertTrue(kept.isEmpty)
    }

    /// 留不下原件的不改；留得下了照常能改。
    func testDoesNothingWithoutACopy() async throws {
        let w = SessionTimingTests.World(), session = try await w.open("甲", text: "* 甲\n")
        let failed = await rewrite(session) { false }
        XCTAssertEqual(failed, .copyFailed)
        await w.files.clock.advance(by: 20_000)
        XCTAssertEqual(w.files.text(at: session.fileURL), "* 甲\n")
        XCTAssertEqual(session.currentText, "* 甲\n")
        let again = await rewrite(session)
        XCTAssertEqual(again, .rewritten)
    }

    /// 留原件的时候又打了字：照新的重来，字不丢，留下的是最后那一版的原件。
    func testTypingWhileTheOriginalIsKept() async throws {
        let w = SessionTimingTests.World(), session = try await w.open("甲", text: "* 甲\n")
        var turns = 0
        let outcome = await rewrite(session) {
            turns += 1
            if turns == 1 { session.applyExternalBatchReplacement("* 甲\n* 又打了一行") }
            return true
        }
        XCTAssertEqual(outcome, .rewritten)
        XCTAssertEqual(kept.last?.original, "* 甲\n* 又打了一行\n")
        XCTAssertEqual(w.files.text(at: session.fileURL), "- 甲\n- 又打了一行\n")
        // 一直在打字的让给用户，一个字没动
        session.applyExternalBatchReplacement("* 甲")
        let busy = await rewrite(session) {
            session.applyExternalBatchReplacement(session.currentText + "字")
            return true
        }
        XCTAssertEqual(busy, .refused)
        XCTAssertEqual(session.currentText, "* 甲字字字")
    }

    /// 原件刚在别处改过，通知还没到：载入新的再改，不盖掉。留的原件也是新的那一版。
    func testOriginalChangedElsewhere() async throws {
        let w = SessionTimingTests.World(), session = try await w.open("甲", text: "* 甲\n")
        w.files.writeExternally("* 别处改的\n", at: session.fileURL)
        let outcome = await rewrite(session)
        XCTAssertEqual(outcome, .rewritten)
        XCTAssertEqual(kept.map(\.original), ["* 别处改的\n"])
        XCTAssertEqual(w.files.text(at: session.fileURL), "- 别处改的\n")
        // 两边都改过的是冲突，不动
        let other = try await w.open("乙", text: "* 乙\n")
        other.applyExternalBatchReplacement("* 乙\n* 本机的")
        w.files.writeExternally("* 别处的\n", at: other.fileURL)
        let conflicted = await rewrite(other)
        XCTAssertEqual(conflicted, .refused)
        XCTAssertTrue(other.hasExternalConflict)
        XCTAssertEqual(w.files.text(at: other.fileURL), "* 别处的\n")
        XCTAssertEqual(other.currentText, "* 乙\n* 本机的")
    }

    /// 存不进：字留在编辑器和备份里，原件不变；能存了照平常的办法存进去。
    func testSaveFails() async throws {
        let w = SessionTimingTests.World(), session = try await w.open("甲", text: "* 甲\n")
        let outcome = await rewrite(session) {
            w.files.writeFailure = .noSpace
            return true
        }
        XCTAssertEqual(outcome, .notSaved)
        XCTAssertEqual(w.files.text(at: session.fileURL), "* 甲\n")
        XCTAssertEqual(session.currentText, "- 甲\n")
        XCTAssertTrue(session.hasUnsavedChanges)
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[session.id]?.text, "- 甲\n")
        w.files.writeFailure = nil
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(w.files.text(at: session.fileURL), "- 甲\n")
    }

    /// 只读的旧编码不改；读不出原件的不改，读得出了照常能改。
    func testRefusesWhatCannotBeEdited() async throws {
        let w = SessionTimingTests.World()
        let legacy = try await w.open("旧编码", text: "* 甲\n")
        legacy.encoding = .damaged
        let refused = await rewrite(legacy)
        XCTAssertEqual(refused, .refused)

        let session = try await w.open("甲", text: "* 甲\n")
        w.files.contentFailure = .permissionDenied
        let unreadable = await rewrite(session)
        XCTAssertEqual(unreadable, .refused)
        XCTAssertEqual(session.currentText, "* 甲\n")
        w.files.contentFailure = nil
        let readable = await rewrite(session)
        XCTAssertEqual(readable, .rewritten)
        XCTAssertEqual(kept.count, 1)
    }

    /// 留着的原件：上次统一以后没有再改过的，留更早的那一份；改过的换成新的。认不出的不盖掉。
    func testKeptOriginals() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("原件-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let originals = KeptOriginals(directory: folder), path: WorkspacePath = "库/甲.md"
        func data(_ text: String) -> Data { Data(text.utf8) }
        XCTAssertEqual(originals.count, 0)
        try originals.keep(data("* 甲\r\n"), of: path, rewrittenAs: data("- 甲\n"))
        try originals.keep(data("- 甲\n"), of: path, rewrittenAs: data("+ 甲\n"))
        XCTAssertEqual(originals.all(), [.init(path: path, original: data("* 甲\r\n"), rewritten: SessionBackup.digest(data("+ 甲\n")))])
        try originals.keep(data("+ 甲\n+ 又写的\n"), of: path, rewrittenAs: data("- 甲\n- 又写的\n"))
        XCTAssertEqual(originals.all().map(\.original), [data("+ 甲\n+ 又写的\n")])
        try originals.keep(data("* 乙\n"), of: "iCloud://库/甲.md", rewrittenAs: data("- 乙\n"))
        XCTAssertEqual(originals.count, 2)
        try originals.remove("iCloud://库/甲.md")
        try originals.remove("没有的.md")
        XCTAssertEqual(originals.all().map(\.path), [path])

        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try data("坏了").write(to: file)
        XCTAssertTrue(originals.all().isEmpty)
        try originals.keep(data("* 新\n"), of: path, rewrittenAs: data("- 新\n"))
        XCTAssertEqual(originals.all().map(\.original), [data("* 新\n")])
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(names.count, 2, "坏的那份挪到一边，没有盖掉")
        XCTAssertFalse(names.contains { $0.hasSuffix(".tmp") })
        try originals.removeAll()
        XCTAssertEqual(originals.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "挪到一边的也一起删")
        try originals.removeAll()
    }
}
