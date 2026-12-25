// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class DiskReloadResultTests: XCTestCase {

    private func classify(
        disk: String,
        diskEncoding: DocumentEncoding = .utf8,
        saved: DocumentSaveSnapshot,
        savedEncoding: DocumentEncoding = .utf8,
        editor: String,
        dirty: Bool = false
    ) -> DiskReloadResult {
        DiskReloadResult.classify(
            diskText: disk,
            diskEncoding: diskEncoding,
            saved: saved,
            savedEncoding: savedEncoding,
            editorText: editor,
            documentIsDirty: dirty
        )
    }

    // MARK: 只改了修改时间，内容没变

    func testSameContentIsUnchangedEvenWithUnsavedEdits() {
        let saved = DocumentSaveSnapshot(loadedText: "原文。\n")
        // 干净的文稿
        XCTAssertEqual(classify(disk: "原文。\n", saved: saved, editor: "原文。\n"), .unchanged)
        // 有没保存的输入：不能当成「磁盘变了」去重载，更不能报冲突
        XCTAssertEqual(classify(disk: "原文。\n", saved: saved, editor: "新输入。", dirty: true), .unchanged)
        XCTAssertEqual(classify(disk: "原文。\n", saved: saved, editor: "新输入。", dirty: false), .unchanged)
    }

    func testSavedMarkdownKeepsEditorTrailingBlankLines() {
        // 编辑器里文末留着空行，磁盘上归一成一个换行：磁盘内容和存下去的一样，算没变
        let saved = DocumentSaveSnapshot(editorText: "第一段。\n\n", isMarkdown: true)
        XCTAssertEqual(saved.diskText, "第一段。\n")
        XCTAssertEqual(classify(disk: "第一段。\n", saved: saved, editor: "第一段。\n\n"), .unchanged)
    }

    // MARK: 内容变了

    func testChangedContentReloadsCleanDocument() {
        let saved = DocumentSaveSnapshot(loadedText: "原文。\n")
        XCTAssertEqual(classify(disk: "磁盘更新。\n", saved: saved, editor: "原文。\n"), .reloaded)
    }

    func testChangedContentConflictsWithUnsavedEdits() {
        let saved = DocumentSaveSnapshot(loadedText: "原文。\n")
        XCTAssertEqual(classify(disk: "磁盘更新。\n", saved: saved, editor: "未保存的输入。", dirty: true), .conflict)
        // 文字不一样就算有改动，不靠脏标记
        XCTAssertEqual(classify(disk: "磁盘更新。\n", saved: saved, editor: "未保存的输入。", dirty: false), .conflict)
        // 文字改回了原样但脏标记还在：仍然当作有改动
        XCTAssertEqual(classify(disk: "磁盘更新。\n", saved: saved, editor: "原文。\n", dirty: true), .conflict)
    }

    func testEditorAlreadyMatchingDiskIsNotAConflict() {
        // 本机改成的正好就是磁盘上的新内容
        let saved = DocumentSaveSnapshot(loadedText: "原文。\n")
        XCTAssertEqual(classify(disk: "两边一样。\n", saved: saved, editor: "两边一样。\n", dirty: true), .reloaded)
    }

    // MARK: 编码

    func testEncodingChangeCountsAsChanged() {
        let saved = DocumentSaveSnapshot(loadedText: "原文。\n")
        // 文字一样，但磁盘上换了编码
        XCTAssertEqual(
            classify(disk: "原文。\n", diskEncoding: .legacy("UTF-16"), saved: saved, editor: "原文。\n"),
            .reloaded
        )
        XCTAssertEqual(
            classify(disk: "原文。\n", diskEncoding: .legacy("UTF-16"), saved: saved, editor: "原文。\n", dirty: true),
            .conflict
        )
        // 编码没变、文字没变
        XCTAssertEqual(
            classify(disk: "原文。\n", diskEncoding: .legacy("GB18030"), saved: saved, savedEncoding: .legacy("GB18030"), editor: "原文。\n"),
            .unchanged
        )
    }

    // MARK: 按字节比较

    func testComparesBytesNotCanonicalEquivalence() {
        // 预组合的 é 与 e 加组合重音在 Swift 里 == 为真，但写到磁盘上是两串不同的字节
        let precomposed = "caf\u{00E9}\n"
        let decomposed = "cafe\u{0301}\n"
        XCTAssertEqual(precomposed, decomposed)
        XCTAssertFalse(DocumentSaveSnapshot.sameText(precomposed, decomposed))
        XCTAssertTrue(DocumentSaveSnapshot.sameText(decomposed, decomposed))
        let saved = DocumentSaveSnapshot(loadedText: precomposed)
        XCTAssertEqual(classify(disk: decomposed, saved: saved, editor: precomposed), .reloaded)
        XCTAssertEqual(classify(disk: decomposed, saved: saved, editor: precomposed + "x", dirty: true), .conflict)
    }
}
