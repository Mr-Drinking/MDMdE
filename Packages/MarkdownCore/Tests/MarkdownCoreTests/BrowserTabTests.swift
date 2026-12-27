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
        let a = "External:Notes/a.md"
        let b = "External:Notes 2/a.md"
        let mappings = ["External:Notes": "External:Notes 2", "External:Notes 2": "External:Notes 3"]
        var tab = BrowserTab(page: .document(a), display: .edit)
        tab.navigate(to: .document(b), display: .preview)
        tab.navigate(to: .document(a), display: .split)
        tab.rewriteDocumentPaths(currentDocument: a) { WorkspacePathMigration.rewritten($0, using: mappings) }
        XCTAssertEqual(tab.historyEntries.map(\.page), [.document(b), .document("External:Notes 3/a.md"), .splitPreview(a)])
        XCTAssertEqual(tab.display, .split)
        tab.replaceDocumentsWithStartPage(preservingCurrentPage: true) { $0 == a || $0 == b }
        XCTAssertEqual(tab.historyEntries.map(\.page), [.startPage, .document("External:Notes 3/a.md"), .splitPreview(a)])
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

    private func entry(_ page: TabPage, _ display: DocDisplay? = nil) -> TabHistoryEntry {
        TabHistoryEntry(page: page, display: display)
    }

    private func makeTab() -> BrowserTab {
        BrowserTab(
            historyEntries: [
                entry(.startPage),
                entry(.document("笔记/旧/甲.md"), .preview),
                entry(.preview("笔记/别的.md")),
                entry(.splitPreview("笔记/旧/乙.md")),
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

    // MARK: 在原位换样子

    /// 在编辑、预览、并排之间换，还是那一篇、还在记录里的老地方；从并排换成预览是文稿页，不是另开的预览标签页。
    func testChangingTheDisplayStaysOnTheSameEntry() {
        var tab = BrowserTab(historyEntries: [entry(.startPage), entry(.document("甲.md")), entry(.document("乙.md"))], historyIndex: 1)
        let steps: [(DocDisplay, TabPage)] = [
            (.preview, .document("甲.md")), (.edit, .document("甲.md")), (.split, .splitPreview("甲.md")), (.preview, .document("甲.md")),
            (.split, .splitPreview("甲.md")), (.edit, .document("甲.md")), (.preview, .document("甲.md")), (.split, .splitPreview("甲.md")),
        ]
        for (display, page) in steps {
            tab.display = display
            XCTAssertEqual(tab.display, display)
            XCTAssertEqual(tab.historyEntries.map(\.page), [.startPage, page, .document("乙.md")])
            XCTAssertEqual(tab.historyIndex, 1)
        }
        tab.display = .edit
        XCTAssertEqual(tab.currentEntry, entry(.document("甲.md")), "从并排预览回来，不留着「正在预览」")

        var preview = BrowserTab(page: .preview("甲.md"))
        preview.display = .preview
        XCTAssertEqual(preview.currentPage, .preview("甲.md"))

        for page in [TabPage.startPage, .settings(.main)] {
            for display in [DocDisplay.preview, .split, .edit] {
                var tab = BrowserTab(page: page)
                tab.display = display
                XCTAssertEqual(tab, BrowserTab(id: tab.id, historyEntries: [entry(page)]), "\(page)没有可换的")
            }
        }
    }

    // MARK: 设置

    /// 设置没有文稿：不算文稿页，也不算预览标签页；文稿改名、删掉都碰不到它。
    func testSettingsHasNoDocument() {
        for place in [SettingsPlace.main, .legal, .legalText(.gpl)] {
            let page = TabPage.settings(place)
            XCTAssertEqual(page.settingsPlace, place)
            XCTAssertTrue(page.isSettings)
            XCTAssertNil(page.documentPath)
            XCTAssertFalse(page.isDocumentPage || page.isPreviewTab)
            XCTAssertEqual(page.showing("甲.md"), page)
        }
        XCTAssertFalse(TabPage.startPage.isSettings || TabPage.document("甲.md").isSettings)

        var original = BrowserTab(page: .settings(.main), openerID: UUID())
        original.navigate(to: .settings(.legal))
        var tab = original
        tab.rewriteDocumentPaths { "归档/" + $0 }
        tab.replaceDocumentsWithStartPage { _ in true }
        tab.removeDocuments { _ in true }
        XCTAssertEqual(tab, original)
    }

    /// 每一级都退得到第一级，路径从第一级写起。
    func testSettingsLevels() {
        let trails: [[SettingsPlace]] = [
            [.main],
            [.main, .attachments, .assetFolder(.folder(UUID()))],
            [.main, .attachments, .assetFolder(.localRoot)],
            [.main, .about, .legal, .legalText(.gpl)],
            [.main, .about, .legal, .thirdParty, .component("mermaid")],
        ]
        for trail in trails {
            for (index, place) in trail.enumerated() {
                XCTAssertEqual(place.trail, Array(trail.prefix(index + 1)))
                XCTAssertEqual(place.parent, index > 0 ? trail[index - 1] : nil)
            }
        }
    }

    /// 隔着几级往上走，往前一级一级回到刚退出来的；不是上级的不动。
    func testGoingUpInSettings() {
        var tab = BrowserTab(page: .settings(.thirdParty))
        tab.goUpInSettings(to: .main)
        XCTAssertEqual(tab.historyEntries.map(\.page), [.settings(.main), .settings(.about), .settings(.legal), .settings(.thirdParty)])
        XCTAssertEqual(tab.historyIndex, 0)
        let there = tab
        for place in [SettingsPlace.main, .editor, .thirdParty] { tab.goUpInSettings(to: place) }
        XCTAssertEqual(tab, there)
        var document = BrowserTab(page: .document("甲.md"))
        document.goUpInSettings(to: .main)
        XCTAssertEqual(document.currentPage, .document("甲.md"))
    }

    /// 那一级没有了，记录里换成它的上一级，不留下点了没反应的一步；正停在哪里还停在哪里。
    func testRemovingASettingsLevel() {
        let gone = SettingsPlace.assetFolder(.folder(UUID())), other = SettingsPlace.assetFolder(.localRoot)
        let cases: [(before: [SettingsPlace], at: Int, after: [SettingsPlace], now: Int)] = [
            ([.main, .attachments, gone], 2, [.main, .attachments], 1),
            ([.main, .attachments, gone], 1, [.main, .attachments], 1),
            ([gone], 0, [.attachments], 0),
            ([gone, .editor], 1, [.attachments, .editor], 1),
            ([.main, gone, .editor, gone], 0, [.main, .attachments, .editor, .attachments], 0),
            ([.attachments, other], 1, [.attachments, other], 1),
        ]
        for (index, item) in cases.enumerated() {
            var tab = BrowserTab(historyEntries: item.before.map { entry(.settings($0)) }, historyIndex: item.at)
            tab.removeSettings(gone)
            XCTAssertEqual(tab.historyEntries.map(\.page), item.after.map(TabPage.settings), "第\(index)种")
            XCTAssertEqual(tab.historyIndex, item.now, "第\(index)种")
        }
    }

    /// 停在设置的哪一级都只存第一级，来源照存；以后的版本多存了什么也读得进来。
    func testSettingsAreSavedAsTheFirstLevel() throws {
        var tab = BrowserTab(page: .settings(.main), openerID: UUID())
        let first = tab
        tab.navigate(to: .settings(.legal))
        tab.navigate(to: .settings(.thirdParty))
        var history = tab.history
        XCTAssertTrue(history.goBack())
        tab.history = history
        XCTAssertEqual(try JSONDecoder().decode(BrowserTab.self, from: JSONEncoder().encode(tab)), first)
        for value in [#""以后才有的一级""#, #"{"level":"legal"}"#] {
            let entry = try JSONDecoder().decode(TabHistoryEntry.self, from: Data(#"{"display":"edit","page":{"settings":{"_0":\#(value)}}}"#.utf8))
            XCTAssertEqual(entry.page, .settings(.main), value)
        }
    }

    /// 设置和文稿记在同一个标签页里：文稿一条不少，挨着的几级设置并成一条，停在的还是那一条。
    func testSettingsBetweenDocumentsAreSaved() throws {
        let first = TabPage.document("斟酌笔记/甲.md"), second = TabPage.document("斟酌笔记/乙.md")
        let before = [.startPage, first, .settings(.main), .settings(.legal), second, .settings(.about), .settings(.about), first]
        let after = [.startPage, first, .settings(.main), second, .settings(.main), first], places = [0, 1, 2, 2, 3, 4, 4, 5]
        for (index, expected) in places.enumerated() {
            let tab = BrowserTab(historyEntries: before.map { entry($0) }, historyIndex: index)
            let saved = try JSONDecoder().decode(BrowserTab.self, from: JSONEncoder().encode(tab))
            XCTAssertEqual(saved.historyEntries.map(\.page), after, "停在第\(index)条")
            XCTAssertEqual(saved.historyIndex, expected, "停在第\(index)条")
        }
    }

    // MARK: 空的起始页

    /// 停在起始页、没有可以后退的记录才算空的（修复重构计划 3E-6 补：从文件列表打开和「打开文稿」共用这一条）。
    /// 「最近关闭」（作者定）：关的时候停在哪一页就记哪一页，设置、预览都算，起始页不记。被替换掉的不算，还能从这个标签页里退回去。
    /// 新的在前，同一页只留最近一次，最多 12 个。
    func testClosedTabsAreListedByThePageTheyWereOn() {
        var closed: [BrowserTab] = []
        var replaced = BrowserTab(page: .document("甲.md"))
        replaced.navigate(to: .document("乙.md"))
        replaced.navigate(to: .settings(.appearance))
        closed.recordClosed(replaced)
        XCTAssertEqual(closed, [replaced])

        let pages: [TabPage] = [.settings(.main), .document("甲.md"), .preview("甲.md"), .splitPreview("甲.md")]
        for page in pages { closed.recordClosed(BrowserTab(page: page)) }
        // 从文稿退回起始页再关的也算起始页
        for tab in [BrowserTab(), BrowserTab(historyEntries: [.startPage, entry(.document("丙.md"))], historyIndex: 0)] { closed.recordClosed(tab) }
        XCTAssertEqual(closed.map(\.currentPage), pages.reversed() + [.settings(.appearance)])

        let again = BrowserTab(page: .settings(.appearance))
        closed.recordClosed(again)
        XCTAssertEqual(closed.first, again)
        XCTAssertEqual(closed.map(\.currentPage), [.settings(.appearance)] + pages.reversed())

        for index in 0..<20 { closed.recordClosed(BrowserTab(page: .document("\(index).md"))) }
        XCTAssertEqual(closed.compactMap(\.documentPath), (8..<20).reversed().map { "\($0).md" })
    }

    func testTabsFollowTheirOpenerToItsNewID() {
        let old = UUID(), new = UUID(), other = UUID()
        var tabs = [
            BrowserTab(page: .document("甲.md"), openerID: old), BrowserTab(page: .document("乙.md"), openerID: other),
            BrowserTab(id: new, openerID: old), BrowserTab(page: .document("丙.md")),
        ]
        tabs.replaceOpener(old, with: new)
        XCTAssertEqual(tabs.map(\.openerID), [new, other, nil, nil], "自己不能是自己的来源")
    }

    func testEmptyStartPageIsAStartPageWithNothingToGoBackTo() {
        XCTAssertTrue(BrowserTab().isEmptyStartPage, "新开的标签页")
        XCTAssertFalse(BrowserTab(page: .document("甲.md")).isEmptyStartPage, "停在文稿上的，没有可以后退的记录也不算")
        XCTAssertFalse(BrowserTab(page: .settings(.main)).isEmptyStartPage, "打开文稿时不能把设置当成空的用掉")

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
            entry(.preview("笔记/别的.md")),
            entry(.splitPreview("归档/新/乙.md")),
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
        tab.rewriteDocumentPaths { "External:" + $0 }
        XCTAssertEqual(tab.historyEntries.compactMap(\.page.documentPath), [
            "External:笔记/旧/甲.md", "External:笔记/别的.md", "External:笔记/旧/乙.md",
        ])
        XCTAssertEqual(tab.pathForwardStack, ["External:笔记/旧/丙.md", "External:笔记/旧", "External:笔记/别的.md"])
        XCTAssertEqual(tab.historyEntries.first, .startPage, "起始页不是文稿，不问")
    }

    // MARK: 换成起始页

    func testReplaceTurnsMatchingDocumentsIntoStartPageAndKeepsPosition() {
        let original = makeTab()
        var tab = original
        tab.replaceDocumentsWithStartPage { WorkspacePathMigration.matches($0, prefix: "笔记/旧") }

        XCTAssertEqual(tab.historyEntries, [
            entry(.startPage),
            entry(.startPage),
            entry(.preview("笔记/别的.md")),
            entry(.startPage),
        ], "别的页不动")
        XCTAssertEqual(tab.historyIndex, 3, "位置不动：后退还是回到「别的」")
        XCTAssertEqual(tab.currentPage, .startPage)
        XCTAssertTrue(tab.canGoBackInHistory)
        XCTAssertEqual(tab.pathForwardStack, original.pathForwardStack, "「前进」栈不归它管")
    }

    // MARK: 文稿不在了

    func testRemoveDocumentsAlsoDropsThemFromForwardStack() {
        var tab = makeTab()
        tab.removeDocuments { WorkspacePathMigration.matches($0, prefix: "笔记/旧") }

        XCTAssertEqual(tab.historyEntries, [
            entry(.startPage),
            entry(.startPage),
            entry(.preview("笔记/别的.md")),
            entry(.startPage),
        ])
        XCTAssertEqual(tab.pathForwardStack, ["笔记/别的.md"], "栈里被删的文稿和文件夹都去掉")
    }

    // MARK: 存取

    /// 0.3.10 以前并排是文稿页的一种显示方式，读进来是并排预览标签页，再存就是新的写法。文稿页、起始页的写法没变。
    func testSplitSavedAsADocumentDisplayBecomesASplitTab() throws {
        func decode(_ json: String) throws -> TabHistoryEntry { try JSONDecoder().decode(TabHistoryEntry.self, from: Data(json.utf8)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let unchanged: [(String, TabHistoryEntry)] = [
            (#"{"display":"edit","page":{"startPage":{}}}"#, entry(.startPage)),
            (#"{"display":"edit","page":{"settings":{"_0":"main"}}}"#, entry(.settings(.main))),
            (#"{"display":"edit","page":{"document":{"_0":"笔记/甲.md"}}}"#, entry(.document("笔记/甲.md"))),
            (#"{"display":"preview","page":{"document":{"_0":"笔记/甲.md"}}}"#, entry(.document("笔记/甲.md"), .preview)),
            (#"{"display":"preview","page":{"preview":{"_0":"笔记/甲.md"}}}"#, entry(.preview("笔记/甲.md"))),
            (#"{"display":"split","page":{"splitPreview":{"_0":"笔记/甲.md"}}}"#, entry(.splitPreview("笔记/甲.md"))),
        ]
        for (json, expected) in unchanged {
            XCTAssertEqual(try decode(json), expected)
            XCTAssertEqual(String(decoding: try encoder.encode(expected), as: UTF8.self), json)
        }
        XCTAssertEqual(try decode(#"{"display":"split","page":{"document":{"_0":"笔记/甲.md"}}}"#), entry(.splitPreview("笔记/甲.md")))
    }

    /// 旧版本读到认不得的页：那一个标签页换成起始页、标识不变，别的标签页照旧。所以设置不和文稿记在同一个标签页里。
    func testUnknownPageOnlyAffectsItsOwnTab() throws {
        let ids = [UUID(), UUID()]
        let json = """
        [{"id":"\(ids[0])","historyEntries":[{"page":{"document":{"_0":"甲.md"}},"display":"edit"}],"historyIndex":0,"pathForwardStack":[]},
         {"id":"\(ids[1])","historyEntries":[{"page":{"以后才有的页":{}},"display":"edit"}],"historyIndex":0,"pathForwardStack":[]}]
        """
        let tabs = try JSONDecoder().decode([BrowserTab].self, from: Data(json.utf8))
        XCTAssertEqual(tabs, [BrowserTab(id: ids[0], historyEntries: [entry(.document("甲.md"))]), BrowserTab(id: ids[1])])
    }

    /// 不能预览的文稿怎么都停在编辑着的文稿页：直接要预览、旧版本存下的预览页、看着预览时改了扩展名。改回来也不自己变回预览。
    func testDocumentsThatCannotBePreviewedAlwaysEdit() throws {
        let pages: [(TabPage, DocDisplay?)] = [
            (.document("甲.txt"), .preview), (.document("甲.txt"), .split), (.preview("甲.txt"), nil), (.splitPreview("甲.txt"), nil), (.preview("甲.txt"), .preview),
        ]
        for (page, display) in pages {
            let tab = BrowserTab(page: page, display: display)
            XCTAssertEqual(tab.currentPage, .document("甲.txt"), "\(page)")
            XCTAssertEqual(tab.display, .edit, "\(page)")
        }
        let saved = Data(#"{"historyEntries":[{"page":{"preview":{"_0":"甲.txt"}},"display":"preview"},{"page":{"document":{"_0":"乙.md"}},"display":"preview"}],"historyIndex":1}"#.utf8)
        var tab = try JSONDecoder().decode(BrowserTab.self, from: saved)
        XCTAssertEqual(tab.historyEntries.map(\.page), [.document("甲.txt"), .document("乙.md")])
        XCTAssertEqual(tab.historyEntries.map(\.display), [.edit, .preview], "能预览的照旧")

        for page in [TabPage.document("稿.md"), .preview("稿.md"), .splitPreview("稿.md")] {
            tab = BrowserTab(page: page, display: page.isDocumentPage ? .preview : nil)
            tab.rewriteDocumentPaths { $0 == "稿.md" ? "稿.txt" : nil }
            XCTAssertEqual(tab.currentPage, .document("稿.txt"), "\(page)")
            XCTAssertEqual(tab.display, .edit, "\(page)")
            tab.rewriteDocumentPaths { $0 == "稿.txt" ? "稿.md" : nil }
            XCTAssertEqual(tab.display, .edit, "\(page)")
        }
    }

    func testCodingRoundTripKeepsEverything() throws {
        let tab = makeTab()
        let decoded = try JSONDecoder().decode(BrowserTab.self, from: JSONEncoder().encode(tab))
        XCTAssertEqual(decoded, tab)
    }
}
