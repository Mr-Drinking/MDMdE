// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
import XCTest

/// 同一篇文稿开着几个标签页时去哪一个，开、关预览时标签页怎么增减。
final class DocumentTabRulesTests: XCTestCase {
    /// 标签页按规则算出来的那一步变成什么样，和 `WindowModel` 做的一样，只是没有会话和界面。
    private struct Window {
        var tabs: [BrowserTab]
        var selected: UUID
        var mode = PreviewMode.auto
        var allowsSplit = true

        init(_ tabs: BrowserTab...) {
            self.tabs = tabs
            selected = tabs[0].id
        }

        var index: Int { tabs.firstIndex { $0.id == selected }! }
        var current: BrowserTab { tabs[index] }
        var pages: [TabPage] { tabs.map(\.currentPage) }
        func on(_ path: WorkspacePath?) -> [BrowserTab] { tabs.filter { $0.documentPath == path } }

        mutating func tapPreview() {
            apply(DocumentTabRules.togglingPreview(of: current, among: on(current.documentPath), mode: mode, allowsSplit: allowsSplit))
        }

        mutating func show(_ mode: PreviewMode) {
            apply(DocumentTabRules.showingPreview(mode, of: current, among: on(current.documentPath), allowsSplit: allowsSplit))
        }

        /// 从文件列表、链接打开，设置是新开标签页。
        mutating func open(_ path: WorkspacePath, _ display: DocDisplay = .edit) {
            if let tab = DocumentTabRules.tab(showing: display, among: on(path), selected: selected, allowsSplit: allowsSplit) {
                selected = tab.id
                if !DocumentTabRules.shows(display, tab, allowsSplit: allowsSplit) { tabs[index].display = display }
            } else {
                insert(BrowserTab(page: .document(path), display: display, openerID: selected))
            }
        }

        mutating func close(_ id: UUID) {
            let next = TabListLogic.selectionAfterClosing(
                id, in: tabs.map(\.id), selected: selected, opener: tabs.first { $0.id == id }?.openerID
            )
            tabs.removeAll { $0.id == id }
            if let next { selected = next } else {
                tabs = [BrowserTab()]
                selected = tabs[0].id
            }
        }

        private mutating func insert(_ tab: BrowserTab) {
            tabs.insert(tab, at: index + 1)
            selected = tab.id
        }

        private mutating func apply(_ step: DocumentTabRules.PreviewStep?) {
            switch step {
            case nil: break
            case .change(let display): tabs[index].display = display
            case .select(let id): selected = id
            case .open(let page): insert(BrowserTab(page: page, openerID: selected))
            case .close(let home, let display):
                tabs.remove(at: index)
                selected = home
                tabs[index].display = display
            }
        }
    }

    private let a: WorkspacePath = "笔记/甲.md", b: WorkspacePath = "笔记/乙.md"

    // MARK: 反复开关

    /// 不管用哪种方式，开了再关，和没开过一样：标签页一个不多，还是原来那一个，还在编辑。
    func testTogglingPreviewAnyNumberOfTimesLeavesTheTabsAsTheyWere() {
        for mode in PreviewMode.allCases {
            for allowsSplit in [true, false] {
                var window = Window(BrowserTab(page: .document(a)), BrowserTab(page: .document(b)))
                (window.mode, window.allowsSplit) = (mode, allowsSplit)
                let before = window.tabs, home = window.selected
                for round in 1...20 {
                    let what = "\(mode) 放得下\(allowsSplit) 第\(round)次"
                    window.tapPreview()
                    XCTAssertNotEqual(window.current.display, .edit, what)
                    XCTAssertEqual(window.current.documentPath, a, what)
                    window.tapPreview()
                    XCTAssertEqual(window.tabs, before, what)
                    XCTAssertEqual(window.selected, home, what)
                }
            }
        }
    }

    /// 只有 Markdown 和 TextBundle 能预览。别的文稿点「预览」、长按、从预览着的页面打开，都还是编辑着的文稿页。
    func testOnlyMarkdownAndTextBundleCanBePreviewed() {
        for path: WorkspacePath in ["稿.md", "稿.MARKDOWN", "夹/稿.mkd", "iCloud://稿.md", "稿.textbundle", "稿.TextBundle"] {
            XCTAssertTrue(DocDisplay.canPreview(path), path.address)
        }
        for path: WorkspacePath in ["稿.txt", "设置.json", "脚本.py", "README", "稿.md.txt", "稿.md/图.png", "md", "textbundle"] {
            XCTAssertFalse(DocDisplay.canPreview(path), path.address)
            for allowsSplit in [true, false] {
                var window = Window(BrowserTab(page: .document(path)))
                window.allowsSplit = allowsSplit
                window.tapPreview()
                for mode in [PreviewMode.auto, .inPlace, .split, .newTab] { window.show(mode) }
                XCTAssertEqual(window.pages, [.document(path)], path.address)
                XCTAssertEqual(window.current.display, .edit, path.address)
                XCTAssertEqual(DocumentTabRules.previewAlternatives(
                    to: .auto, of: window.current, among: window.tabs, allowsSplit: allowsSplit
                ), [], path.address)
            }
        }
    }

    func testEachModeOpensItsOwnKindOfPage() {
        let expected: [(PreviewMode, Bool, [TabPage])] = [
            (.auto, true, [.splitPreview(a)]), (.auto, false, [.document(a)]),
            (.split, true, [.splitPreview(a)]), (.split, false, [.document(a)]),
            (.newTab, true, [.document(a), .preview(a)]), (.newTab, false, [.document(a), .preview(a)]),
            (.inPlace, true, [.document(a)]), (.inPlace, false, [.document(a)]),
        ]
        for (mode, allowsSplit, pages) in expected {
            var window = Window(BrowserTab(page: .document(a)))
            let home = window.selected
            (window.mode, window.allowsSplit) = (mode, allowsSplit)
            window.tapPreview()
            XCTAssertEqual(window.pages, pages, "\(mode) \(allowsSplit)")
            XCTAssertEqual(window.current.display, pages.last == .splitPreview(a) ? .split : .preview, "\(mode) \(allowsSplit)")
            XCTAssertEqual(window.selected == home, mode != .newTab, "只有「在新标签页预览」才离开这个标签页")
            if mode == .newTab { XCTAssertEqual(window.tabs[0].display, .edit, "原来那一页还在编辑") }
        }
    }

    /// 并排是这个标签页自己换个样子：来回换多少次都是它，后退记录、来源都不动，也不管旁边开着同一篇的别的标签页。
    func testSplitPreviewStaysInTheSameTab() {
        var tab = BrowserTab(page: .document(b))
        tab.navigate(to: .document(a))
        tab.openerID = UUID()
        for others in [[], [BrowserTab(page: .document(a))], [BrowserTab(page: .splitPreview(a))]] {
            var window = Window(tab)
            window.tabs += others
            let before = window.tabs
            for how in 1...6 {
                if how.isMultiple(of: 2) { window.tapPreview() } else { window.show(.split) }
                XCTAssertEqual(window.current.id, tab.id)
                XCTAssertEqual(window.current.currentPage, .splitPreview(a))
                XCTAssertEqual(window.tabs.count, before.count)
                XCTAssertEqual(window.current.history.previousPage?.page, .document(b))
                // 并排里再换成只看预览，也还是它
                if how > 3 { window.show(.inPlace) }
                XCTAssertEqual(window.tabs.count, before.count)
                window.tapPreview()
                XCTAssertEqual(window.tabs, before)
            }
        }
    }

    /// 点标签条回到文稿页，预览标签页还开着：再开预览是切过去，不另开。
    func testAnOpenPreviewTabIsReused() {
        var window = Window(BrowserTab(page: .document(a)))
        window.mode = .newTab
        window.tapPreview()
        let preview = window.selected
        for _ in 1...5 {
            window.selected = window.tabs[0].id
            window.tapPreview()
            XCTAssertEqual(window.selected, preview)
            XCTAssertEqual(window.tabs.count, 2)
        }
    }

    /// 文稿页关掉了，预览标签页在原位变回文稿页，不另开；开在它前面的别的文稿不算。
    func testLeavingAPreviewTabWithoutItsDocumentPageEditsInPlace() {
        for page in [TabPage.preview(a), .splitPreview(a)] {
            let other = BrowserTab(page: .document(b))
            var window = Window(BrowserTab(page: page, openerID: other.id), other)
            let tab = window.selected
            window.tapPreview()
            XCTAssertEqual(window.pages, [.document(a), .document(b)])
            XCTAssertEqual(window.selected, tab)
            XCTAssertEqual(window.current.display, .edit)
        }
    }

    /// 复制出来的标签页，来源是原来那一个：在它里面开了并排再关掉，还是这一页，不当成另开的预览关掉。
    func testLeavingSplitInACopiedTabKeepsTheTab() {
        let original = BrowserTab(page: .document(a)), copy = BrowserTab(page: .document(a), openerID: original.id)
        var window = Window(original, copy)
        (window.mode, window.selected) = (.split, copy.id)
        window.tapPreview()
        XCTAssertEqual(window.pages, [.document(a), .splitPreview(a)])
        window.tapPreview()
        XCTAssertEqual(window.tabs, [original, copy])
        XCTAssertEqual(window.selected, copy.id)
    }

    /// 开着几个文稿页的（复制过标签页）：回到打开它的那一个，不是排在最前面的。
    func testLeavingAPreviewTabReturnsToTheTabThatOpenedIt() {
        let first = BrowserTab(page: .document(a)), second = BrowserTab(page: .document(a)), third = BrowserTab(page: .document(a))
        for mode in [PreviewMode.split, .newTab] {
            var window = Window(first, second, third)
            (window.mode, window.selected) = (mode, second.id)
            window.tapPreview()
            XCTAssertEqual(window.tabs.count, mode == .split ? 3 : 4)
            window.tapPreview()
            XCTAssertEqual(window.selected, second.id, "\(mode)")
            XCTAssertEqual(window.tabs, [first, second, third], "\(mode)")
        }
    }

    /// 在原位切换的只管这一页：旁边有同一篇的另一个文稿页，也不跳过去、不关自己。
    func testSwitchingInPlaceNeverTouchesOtherTabs() {
        var copy = BrowserTab(page: .document(b))
        copy.navigate(to: .document(a))
        var window = Window(copy, BrowserTab(page: .document(a)))
        window.mode = .inPlace
        let before = window.tabs
        window.tapPreview()
        XCTAssertEqual(window.current.id, copy.id)
        XCTAssertEqual(window.current.display, .preview)
        XCTAssertTrue(window.current.canGoBackInHistory)
        window.tapPreview()
        XCTAssertEqual(window.tabs, before)
    }

    /// 另开了预览标签页，再关掉它回来：原来并排着的还并排；在原位看预览的、放不下并排的，回来是编辑着的。
    func testReturningFromAPreviewTabShowsTheEditor() {
        for (display, allowsSplit, expected) in [
            (DocDisplay.edit, true, DocDisplay.edit), (.preview, true, .edit), (.split, true, .split), (.split, false, .edit),
        ] {
            var window = Window(BrowserTab(page: .document(a), display: display))
            window.allowsSplit = allowsSplit
            let home = window.selected
            window.show(.newTab)
            XCTAssertEqual(window.tabs.count, 2)
            window.tapPreview()
            XCTAssertEqual(window.tabs.map(\.id), [home])
            XCTAssertEqual(window.current.display, expected, "\(display) \(allowsSplit)")
        }
    }

    /// 在另开的预览标签页里长按选「并排预览」：关掉它，回文稿页去并排，不留下两个能编辑同一篇的。文稿页关掉了就在原位并排。
    func testSplittingFromAPreviewTabGoesBackToTheDocumentPage() {
        var window = Window(BrowserTab(page: .document(a)))
        let home = window.selected
        window.show(.newTab)
        window.show(.split)
        XCTAssertEqual(window.tabs.map(\.id), [home])
        XCTAssertEqual(window.pages, [.splitPreview(a)])

        window = Window(BrowserTab(page: .preview(a)))
        window.show(.split)
        XCTAssertEqual(window.pages, [.splitPreview(a)])
        window.tapPreview()
        XCTAssertEqual(window.pages, [.document(a)])
    }

    // MARK: 长按菜单

    /// 列出的每一项选了都有变化；轻点就会用的、放不下的不列。
    func testAlternativesAreTheOtherWaysThatChangeSomething() {
        func alternatives(_ page: TabPage, _ display: DocDisplay? = nil, to mode: PreviewMode, allowsSplit: Bool) -> [PreviewMode] {
            let tab = BrowserTab(page: page, display: display)
            return DocumentTabRules.previewAlternatives(to: mode, of: tab, among: [tab], allowsSplit: allowsSplit)
        }
        // 编辑着：轻点会用的那种以外的
        XCTAssertEqual(alternatives(.document(a), to: .auto, allowsSplit: true), [.inPlace, .newTab])
        XCTAssertEqual(alternatives(.document(a), to: .auto, allowsSplit: false), [.newTab])
        XCTAssertEqual(alternatives(.document(a), to: .split, allowsSplit: false), [.newTab])
        XCTAssertEqual(alternatives(.document(a), to: .inPlace, allowsSplit: true), [.split, .newTab])
        XCTAssertEqual(alternatives(.document(a), to: .newTab, allowsSplit: false), [.inPlace])
        XCTAssertEqual(alternatives(.document(a), to: .newTab, allowsSplit: true), [.inPlace, .split])
        // 看着预览：轻点是关掉，换一种看法的都列，已经是的不列
        for mode in PreviewMode.allCases {
            XCTAssertEqual(alternatives(.document(a), .preview, to: mode, allowsSplit: true), [.split, .newTab], "\(mode)")
            XCTAssertEqual(alternatives(.document(a), .preview, to: mode, allowsSplit: false), [.newTab], "\(mode)")
            XCTAssertEqual(alternatives(.splitPreview(a), to: mode, allowsSplit: true), [.inPlace, .newTab], "\(mode)")
            XCTAssertEqual(alternatives(.splitPreview(a), to: mode, allowsSplit: false), [.newTab], "\(mode)")
            XCTAssertEqual(alternatives(.preview(a), to: mode, allowsSplit: true), [.split], "\(mode)")
            XCTAssertEqual(alternatives(.preview(a), to: mode, allowsSplit: false), [], "\(mode)")
            for page in [TabPage.startPage, .settings(.main)] {
                XCTAssertEqual(alternatives(page, to: mode, allowsSplit: true), [], "\(page) \(mode)")
                let tab = BrowserTab(page: page)
                XCTAssertNil(DocumentTabRules.togglingPreview(of: tab, among: [tab], mode: mode, allowsSplit: true), "\(page) \(mode)")
            }
        }
    }

    // MARK: 打开文稿

    /// 并排里就能编辑：再从文件列表点这一篇，还并排着。放不下并排时只看得见预览，那就在这一页切回编辑，不管正看着的是不是它，都不另开。
    func testOpeningADocumentStaysWhereItCanBeEdited() {
        for isElsewhere in [false, true] {
            var window = Window(BrowserTab(page: .document(a)), BrowserTab(page: .document(b)))
            window.tapPreview()
            let split = window.selected
            for allowsSplit in [true, false] {
                window.allowsSplit = allowsSplit
                if isElsewhere { window.selected = window.tabs[1].id }
                window.open(a)
                XCTAssertEqual(window.selected, split)
                XCTAssertEqual(window.pages, [allowsSplit ? .splitPreview(a) : .document(a), .document(b)])
                XCTAssertEqual(window.current.display, allowsSplit ? .split : .edit)
            }
        }
    }

    /// 从别的文稿回来：先去文稿页；没有文稿页就去并排着的那一页，放不下时在那里切回编辑；只有预览标签页就另开文稿页，预览标签页不改。
    func testOpeningADocumentPrefersItsDocumentPageAndLeavesPreviewTabsAlone() {
        let other = BrowserTab(page: .document(b))
        var window = Window(other, BrowserTab(page: .splitPreview(a)), BrowserTab(page: .preview(a)), BrowserTab(page: .document(a), display: .preview))
        window.open(a)
        XCTAssertEqual(window.current.currentPage, .splitPreview(a), "看得到编辑区的优先，不用去改文稿页")
        window.tabs[3].display = .edit
        window.selected = other.id
        window.open(a)
        XCTAssertEqual(window.selected, window.tabs[3].id)
        window.close(window.tabs[3].id)

        for allowsSplit in [true, false] {
            window.allowsSplit = allowsSplit
            window.selected = other.id
            window.open(a)
            XCTAssertEqual(window.selected, window.tabs[1].id)
            XCTAssertEqual(window.current.display, allowsSplit ? .split : .edit)
        }
        XCTAssertEqual(window.pages, [.document(b), .document(a), .preview(a)])
        window.close(window.tabs[1].id)
        window.selected = other.id
        window.open(a)
        XCTAssertEqual(window.pages, [.document(b), .document(a), .preview(a)])
    }

    /// 正看着预览标签页，文稿页已经关了：从文件列表再点这一篇，就在这一页编辑，不另开一个、留下没人看的预览。
    func testOpeningADocumentFromItsOnlyPreviewTabEditsInPlace() {
        for page in [TabPage.preview(a), .splitPreview(a)] {
            var window = Window(BrowserTab(page: page), BrowserTab(page: .document(b)))
            window.allowsSplit = false
            window.open(a)
            XCTAssertEqual(window.pages, [.document(a), .document(b)])
            XCTAssertEqual(window.current.currentPage, .document(a))
            XCTAssertEqual(window.current.display, .edit)
        }
    }

    /// 文稿页正在原位看预览，再从文件列表点它是要编辑：在原位切回来。
    func testOpeningADocumentBeingPreviewedInPlaceStartsEditing() {
        var window = Window(BrowserTab(page: .document(b)), BrowserTab(page: .document(a), display: .preview))
        window.open(a)
        XCTAssertEqual(window.selected, window.tabs[1].id)
        XCTAssertEqual(window.current.display, .edit)
        XCTAssertEqual(window.tabs.count, 2)
    }

    /// 点链接照原来那一页的样子打开；已经开着那个样子的就切过去，反复点也不越开越多。
    func testFollowingLinksReusesTabsThatAlreadyLookRight() {
        for display in [DocDisplay.edit, .preview, .split] {
            var window = Window(BrowserTab(page: .document(a), display: display))
            let source = window.selected
            for _ in 1...5 {
                window.selected = source
                window.open(b, display)
                XCTAssertEqual(window.current.display, display)
                XCTAssertEqual(window.tabs.count, 2, "\(display)")
            }
        }
        // 只开着编辑的：要并排、要预览，都在它那一页里换
        var window = Window(BrowserTab(page: .splitPreview(a)), BrowserTab(page: .document(b)))
        window.open(b, .split)
        XCTAssertEqual(window.pages, [.splitPreview(a), .splitPreview(b)])
        window = Window(BrowserTab(page: .preview(a)), BrowserTab(page: .document(b)))
        window.open(b, .preview)
        XCTAssertEqual(window.pages, [.preview(a), .document(b)])
        XCTAssertEqual(window.current.display, .preview)
    }

    // MARK: 文稿没了

    /// 删掉文稿，文稿页换成起始页，预览标签页跟着关掉、去文稿页那里；还能退回别的文稿的留着；没有文稿页的留一个；别的文稿的不动。
    func testPreviewTabsCloseWhenTheirDocumentIsGone() {
        /// 第几个关掉，去第几个
        func emptied(_ tabs: [BrowserTab]) -> [Int: Int] {
            var after = tabs
            for index in after.indices { after[index].removeDocuments { $0 == a } }
            let closed = DocumentTabRules.emptiedPreviewTabs(before: tabs, after: after)
            func index(_ id: UUID) -> Int { tabs.firstIndex { $0.id == id }! }
            return Dictionary(uniqueKeysWithValues: closed.map { (index($0.key), index($0.value)) })
        }
        func walked(to page: TabPage) -> BrowserTab {
            var tab = BrowserTab(page: .splitPreview(b))
            tab.navigate(to: page)
            return tab
        }
        let split = BrowserTab(page: .splitPreview(a)), preview = BrowserTab(page: .preview(a)), document = BrowserTab(page: .document(a))
        XCTAssertEqual(emptied([split, document, preview]), [0: 1, 2: 1])
        XCTAssertEqual(emptied([walked(to: .document(a)), split]), [1: 0], "文稿页还能后退，也是留它")
        XCTAssertEqual(emptied([document, walked(to: .splitPreview(a))]), [:], "预览标签页还能退回别的文稿")
        XCTAssertEqual(emptied([split, preview]).count, 1)
        XCTAssertEqual(emptied([split]), [:])
        XCTAssertEqual(
            emptied([split, BrowserTab(), BrowserTab(page: .settings(.legal)), BrowserTab(page: .document(b)), BrowserTab(page: .splitPreview(b))]),
            [:], "别的起始页、设置不算"
        )
        XCTAssertEqual(emptied([document, BrowserTab(page: .document(a))]), [:], "复制出来的文稿页照旧各自换成起始页")
    }

    // MARK: 随机操作

    /// 随便怎么开、关、切、打开、转屏：同一篇能编辑的（文稿页或并排着的）最多一个，另开的预览标签页最多一个；只有「在新标签页预览」多出标签页。
    /// 「预览」轻点一下，看着预览就看得到编辑区，编辑着就看得到预览。
    func testRandomOperationsNeverPileUpTabs() {
        var random = SeededGenerator(seed: 20_261_224)
        for run in 0..<300 {
            var window = Window(BrowserTab(page: .document(a)))
            var log: [String] = []
            for _ in 0..<40 {
                switch Int.random(in: 0..<10, using: &random) {
                case 0...3:
                    guard window.current.documentPath != nil else { continue }
                    let wasEditing = window.current.display == .edit, path = window.current.documentPath, count = window.tabs.count
                    window.tapPreview()
                    log.append("轻点")
                    if wasEditing { XCTAssertNotEqual(window.current.display, .edit, "第\(run)轮 \(log)") }
                    if !wasEditing { XCTAssertTrue(DocumentTabRules.shows(.edit, window.current, allowsSplit: window.allowsSplit), "第\(run)轮 \(log)") }
                    if window.mode != .newTab { XCTAssertLessThanOrEqual(window.tabs.count, count, "第\(run)轮 \(log)") }
                    XCTAssertEqual(window.current.documentPath, path, "第\(run)轮 \(log)")
                case 4, 5:
                    let mode = PreviewMode.allCases.randomElement(using: &random)!, count = window.tabs.count
                    window.show(mode)
                    log.append("长按选\(mode)")
                    if mode != .newTab { XCTAssertLessThanOrEqual(window.tabs.count, count, "第\(run)轮 \(log)") }
                case 6:
                    window.selected = window.tabs.randomElement(using: &random)!.id
                    log.append("切到\(window.index)")
                case 7:
                    let path = [a, b].randomElement(using: &random)!
                    let display = [DocDisplay.edit, .preview, .split].randomElement(using: &random)!
                    window.open(path, display)
                    log.append("打开\(path)\(display)")
                    XCTAssertTrue(DocumentTabRules.shows(display, window.current, allowsSplit: window.allowsSplit), "第\(run)轮 \(log)")
                case 8:
                    window.close(window.tabs.randomElement(using: &random)!.id)
                    log.append("关一个")
                default:
                    window.allowsSplit.toggle()
                    window.mode = PreviewMode.allCases.randomElement(using: &random)!
                    log.append("放得下\(window.allowsSplit)，默认\(window.mode)")
                }
                let documents = window.pages.compactMap { page in
                    page.documentPath.map { page == .preview($0) ? "预览\($0)" : "编辑\($0)" }
                }
                XCTAssertEqual(Set(documents).count, documents.count, "第\(run)轮有重复的页：\(window.pages) \(log)")
            }
        }
    }
}
