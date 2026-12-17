// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 标签页里记的路径怎么跟着文稿、文件夹的改名、移动、删除变（修复重构计划 3C）。
/// 存进偏好的格式由 App 侧的 `WindowModelTests.testSavedTabFormatStaysReadable` 钉着。
final class BrowserTabTests: XCTestCase {
    func testBatchRewritePreservesOnlyCurrentOccurrenceOfTheSamePath() {
        let a = "Device:Notes/a.md"
        let b = "Device:Notes 2/a.md"
        let mappings = ["Device:Notes": "Device:Notes 2", "Device:Notes 2": "Device:Notes 3"]
        var tab = BrowserTab(page: .document(a), display: .edit)
        tab.navigate(to: .document(b), display: .preview)
        tab.navigate(to: .document(a), display: .split)
        tab.rewriteDocumentPaths(currentDocument: a) { WorkspacePathMigration.rewritten($0, using: mappings) }
        XCTAssertEqual(tab.historyEntries.map(\.page), [.document(b), .document("Device:Notes 3/a.md"), .document(a)])
        XCTAssertEqual(tab.display, .split)
        tab.replaceDocumentsWithStartPage(preservingCurrentPage: true) { $0 == a || $0 == b }
        XCTAssertEqual(tab.historyEntries.map(\.page), [.startPage, .document("Device:Notes 3/a.md"), .document(a)])
    }

    func testCurrentPageFollowsItsSessionEvenWhenOpenedAtAnIntermediatePath() {
        var tab = BrowserTab(page: .document("乙.md"), display: .preview)
        tab.pathForwardStack = ["甲.md", "乙.md"]
        tab.rewriteDocumentPaths(currentDocument: "丙.md") {
            WorkspacePathMigration.rewritten($0, using: ["甲.md": "丙.md"])
        }
        XCTAssertEqual(tab.documentPath, "丙.md")
        XCTAssertEqual(tab.display, .preview)
        XCTAssertEqual(tab.pathForwardStack, ["丙.md", "乙.md"])
        tab.removeDocuments(preservingCurrentPage: true) { _ in true }
        XCTAssertEqual(tab.documentPath, "丙.md")
        XCTAssertTrue(tab.pathForwardStack.isEmpty)
    }

    func testLongestOriginalPrefixWinsWithoutChaining() {
        let moves = ["笔记": "旧笔记", "笔记/日记": "归档", "归档": "其他"]
        XCTAssertEqual(WorkspacePathMigration.rewritten("笔记/日记/一.md", using: moves), "归档/一.md")
        XCTAssertEqual(WorkspacePathMigration.rewritten("笔记/日记本", using: moves), "旧笔记/日记本")
        XCTAssertNil(WorkspacePathMigration.rewritten("笔记本", using: moves))
    }

    private func entry(_ page: TabPage, _ display: DocDisplay = .edit) -> TabHistoryEntry {
        TabHistoryEntry(page: page, display: display)
    }

    private func makeTab() -> BrowserTab {
        BrowserTab(
            historyEntries: [
                entry(.startPage),
                entry(.document("笔记/旧/甲.md"), .preview),
                entry(.document("笔记/别的.md"), .split),
                entry(.document("笔记/旧/乙.md"), .split),
            ],
            historyIndex: 3,
            openerID: UUID(),
            pathForwardStack: ["笔记/旧/丙.md", "笔记/旧", "笔记/别的.md"]
        )
    }

    // MARK: 不变量

    func testHistoryIsNeverEmptyAndIndexStaysInRange() {
        XCTAssertEqual(BrowserTab().historyEntries, [.startPage])
        XCTAssertEqual(BrowserTab(historyEntries: [], historyIndex: 5).historyEntries, [.startPage])
        XCTAssertEqual(BrowserTab(historyEntries: [], historyIndex: 5).historyIndex, 0)
        let entries = [entry(.startPage), entry(.document("甲.md"))]
        XCTAssertEqual(BrowserTab(historyEntries: entries, historyIndex: 9).historyIndex, 1)
        XCTAssertEqual(BrowserTab(historyEntries: entries, historyIndex: -3).historyIndex, 0)
        XCTAssertEqual(TabHistoryEntry.startPage, entry(.startPage, .edit))
    }

    // MARK: 空的起始页

    /// 停在起始页、没有可以后退的记录才算空的（修复重构计划 3E-6 补：从文件列表打开和「打开文稿」共用这一条）。
    func testEmptyStartPageIsAStartPageWithNothingToGoBackTo() {
        XCTAssertTrue(BrowserTab().isEmptyStartPage, "新开的标签页")
        XCTAssertFalse(BrowserTab(page: .document("甲.md")).isEmptyStartPage, "停在文稿上的，没有可以后退的记录也不算")

        // 开过的文稿被删了，那一页换成了起始页：停在起始页，但能后退，不算空的
        var reverted = BrowserTab()
        reverted.navigate(to: .document("甲.md"), display: .edit)
        XCTAssertFalse(reverted.isEmptyStartPage)
        reverted.removeDocuments { $0 == "甲.md" }
        XCTAssertEqual(reverted.currentPage, .startPage)
        XCTAssertTrue(reverted.canGoBackInHistory)
        XCTAssertFalse(reverted.isEmptyStartPage)

        // 后退回到最前面的起始页：只看能不能后退，前进的记录不算（从文件列表打开时原来就是这样判断的）
        var wentBack = BrowserTab()
        wentBack.navigate(to: .document("甲.md"), display: .preview)
        var history = wentBack.history
        XCTAssertTrue(history.goBack())
        wentBack.history = history
        XCTAssertTrue(wentBack.canGoForwardInHistory)
        XCTAssertTrue(wentBack.isEmptyStartPage)
    }

    // MARK: 按映射改路径

    func testRewriteChangesHistoryAndForwardStackButNothingElse() {
        let original = makeTab()
        var tab = original
        tab.rewriteDocumentPaths { WorkspacePathMigration.rewritten($0, from: "笔记/旧", to: "归档/新") }

        XCTAssertEqual(tab.historyEntries, [
            entry(.startPage),
            entry(.document("归档/新/甲.md"), .preview),
            entry(.document("笔记/别的.md"), .split),
            entry(.document("归档/新/乙.md"), .split),
        ])
        XCTAssertEqual(tab.pathForwardStack, ["归档/新/丙.md", "归档/新", "笔记/别的.md"])
        XCTAssertEqual(tab.id, original.id)
        XCTAssertEqual(tab.historyIndex, original.historyIndex)
        XCTAssertEqual(tab.openerID, original.openerID)
        XCTAssertEqual(tab.documentPath, "归档/新/乙.md")
        XCTAssertEqual(tab.display, .split)
    }

    func testRewriteReturningNilLeavesPathAlone() {
        let original = makeTab()
        var tab = original
        tab.rewriteDocumentPaths { _ in nil }
        XCTAssertEqual(tab, original)

        // 名字只是以同样的字开头的不算在这个文件夹里
        var sibling = BrowserTab(page: .document("笔记/旧的.md"))
        sibling.pathForwardStack = ["笔记/旧的"]
        let before = sibling
        sibling.rewriteDocumentPaths { WorkspacePathMigration.rewritten($0, from: "笔记/旧", to: "归档/新") }
        XCTAssertEqual(sibling, before)
    }

    func testRewriteAppliesToEveryPathWhenTransformAlwaysAnswers() {
        var tab = makeTab()
        tab.rewriteDocumentPaths { "Device:" + $0 }
        XCTAssertEqual(tab.historyEntries.compactMap(\.page.documentPath), [
            "Device:笔记/旧/甲.md", "Device:笔记/别的.md", "Device:笔记/旧/乙.md",
        ])
        XCTAssertEqual(tab.pathForwardStack, ["Device:笔记/旧/丙.md", "Device:笔记/旧", "Device:笔记/别的.md"])
        XCTAssertEqual(tab.historyEntries.first, .startPage, "起始页不是文稿，不问")
    }

    // MARK: 换成起始页

    func testReplaceTurnsMatchingDocumentsIntoStartPageAndKeepsPosition() {
        let original = makeTab()
        var tab = original
        let replaced = tab.replaceDocumentsWithStartPage { WorkspacePathMigration.matches($0, prefix: "笔记/旧") }

        XCTAssertTrue(replaced)
        XCTAssertEqual(tab.historyEntries, [
            entry(.startPage),
            entry(.startPage),
            entry(.document("笔记/别的.md"), .split),
            entry(.startPage),
        ], "换成起始页的那几页显示方式回到编辑，别的页不动")
        XCTAssertEqual(tab.historyIndex, 3, "位置不动：后退还是回到「别的」")
        XCTAssertEqual(tab.currentPage, .startPage)
        XCTAssertTrue(tab.canGoBackInHistory)
        XCTAssertEqual(tab.pathForwardStack, original.pathForwardStack, "「前进」栈不归它管")
    }

    func testReplaceReportsWhetherAnythingChangedAndAsksInOrder() {
        var tab = makeTab()
        var asked: [String] = []
        let replaced = tab.replaceDocumentsWithStartPage { path in
            asked.append(path)
            return false
        }
        XCTAssertFalse(replaced)
        XCTAssertEqual(tab.historyEntries, makeTab().historyEntries)
        XCTAssertEqual(asked, ["笔记/旧/甲.md", "笔记/别的.md", "笔记/旧/乙.md"], "按记录的先后每个文稿问一次，起始页不问")
    }

    // MARK: 文稿不在了

    func testRemoveDocumentsAlsoDropsThemFromForwardStack() {
        var tab = makeTab()
        let replaced = tab.removeDocuments { WorkspacePathMigration.matches($0, prefix: "笔记/旧") }

        XCTAssertTrue(replaced)
        XCTAssertEqual(tab.historyEntries, [
            entry(.startPage),
            entry(.startPage),
            entry(.document("笔记/别的.md"), .split),
            entry(.startPage),
        ])
        XCTAssertEqual(tab.pathForwardStack, ["笔记/别的.md"], "栈里被删的文稿和文件夹都去掉")
    }

    func testRemoveDocumentsReturnsFalseWhenOnlyForwardStackChanged() {
        var tab = BrowserTab(page: .document("笔记/别的.md"), display: .preview)
        tab.pathForwardStack = ["笔记/旧/丙.md"]
        let replaced = tab.removeDocuments { WorkspacePathMigration.matches($0, prefix: "笔记/旧") }

        XCTAssertFalse(replaced, "返回的是前进后退记录里有没有换掉的")
        XCTAssertEqual(tab.pathForwardStack, [])
        XCTAssertEqual(tab.currentEntry, entry(.document("笔记/别的.md"), .preview))
    }

    // MARK: 存取

    func testCodingRoundTripKeepsEverything() throws {
        let tab = makeTab()
        let decoded = try JSONDecoder().decode(BrowserTab.self, from: JSONEncoder().encode(tab))
        XCTAssertEqual(decoded, tab)
    }
}
