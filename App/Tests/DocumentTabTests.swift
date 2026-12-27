// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import WebKit
import XCTest
@testable import MDMdE

/// 文稿页、预览标签页、并排预览标签页接到窗口上以后：怎么开、怎么关，会话、焦点、编辑器跟不跟得上。
/// 去哪一个标签页的规则在包里测（`DocumentTabRulesTests`）。
@MainActor
final class DocumentTabTests: SwipeTestCase {
    private let folder = WorkspaceStore.defaultWorkspaceName

    /// 作者报的：用「在新标签页预览」，反复开关预览会不停新建标签页（2026-12-24）；并排预览会生成新标签页（2026-12-25）。
    /// 只有「在新标签页预览」开着时多一个，关掉就回到原样。
    func testTogglingPreviewDoesNotPileUpTabs() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        win.openFile(doc)
        _ = try await loadedSession(doc, in: win)
        let before = win.tabs, home = win.selectedID
        for (mode, allowsSplit) in [(PreviewMode.newTab, false), (.newTab, true), (.auto, true), (.auto, false)] {
            for isLongPress in [false, true] {
                win.previewMode = isLongPress ? .inPlace : mode
                for round in 1...5 {
                    let what = "\(mode) 放得下并排\(allowsSplit) 长按\(isLongPress) 第\(round)次"
                    if isLongPress { win.showPreview(mode, allowsSplit: allowsSplit) } else { win.tapPreview(allowsSplit: allowsSplit) }
                    XCTAssertNotEqual(win.currentDisplay, .edit, what)
                    XCTAssertEqual(win.tabs.count, mode == .newTab ? 2 : 1, what)
                    win.tapPreview(allowsSplit: allowsSplit)
                    XCTAssertEqual(win.tabs, before, what)
                    XCTAssertEqual(win.selectedID, home, what)
                }
            }
        }
        XCTAssertTrue(win.recentlyClosed.isEmpty, "再点一下就回来，不占「最近关闭」")
    }

    /// 并排就在这个标签页里。正看着它时从文件列表再点这一篇，不会把并排弄没；点别的文稿，打开的也并排，再点回来还在并排里。
    func testSplitPreviewStaysInTheSameTab() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        let other = try await app.store.createDocument(in: folder, named: "乙")
        win.usesSidebarLayout = true
        win.openPlacement = .newTab
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win), home = win.selectedID
        win.tapPreview(allowsSplit: true)
        XCTAssertEqual(win.selectedID, home)
        XCTAssertEqual(win.tabs.map(\.currentPage), [.splitPreview(doc)])
        XCTAssertIdentical(win.documentSession(for: doc, tabID: home), session, "还是同一份文稿")
        XCTAssertTrue(win.showsEditor)

        win.openFile(doc)
        XCTAssertEqual(win.tabs.map(\.currentPage), [.splitPreview(doc)])
        win.openFile(other)
        XCTAssertEqual(win.currentPage, .splitPreview(other))
        win.openFile(doc)
        XCTAssertEqual(win.selectedID, home)
        XCTAssertEqual(win.tabs.map(\.currentPage), [.splitPreview(doc), .splitPreview(other)])

        // 转成竖屏，并排的只剩预览，这时从文件列表点它是要编辑：在那一页切回来，不另开
        win.usesSidebarLayout = false
        XCTAssertFalse(win.showsEditor, "「更多」里不该再有查找、行号")
        win.openFile(other)
        XCTAssertTrue(win.showsEditor)
        XCTAssertEqual(win.tabs.map(\.currentPage), [.splitPreview(doc), .document(other)])

        // 关掉并排再点别的文稿，照旧只是编辑
        win.usesSidebarLayout = true
        win.selectTab(home, animated: false)
        win.tapPreview(allowsSplit: true)
        XCTAssertEqual(win.currentPage, .document(doc))
        let third = try await app.store.createDocument(in: folder, named: "丙")
        win.openFile(third)
        XCTAssertEqual(win.currentPage, .document(third))
    }

    /// 从预览里点链接开出另一篇，再回来收起预览：收起的只是预览，那一篇的来源改认文稿页，关掉它回到这里，不跳到别的标签页。
    /// 收起以前就关掉了的也一样，重新打开还认得来源。
    func testATabOpenedFromThePreviewComesBackToTheDocument() async throws {
        for mode in [PreviewMode.split, .newTab] {
            let app = try makeTwoWindowApp(), win = app.first
            let doc = try await app.store.createDocument(in: folder, named: "甲"), other = try await app.store.createDocument(in: folder, named: "乙")
            win.usesSidebarLayout = true
            win.openFile(doc)
            _ = try await loadedSession(doc, in: win)
            let home = win.selectedID
            win.newTab()
            win.selectTab(home, animated: false)
            win.showPreview(mode, allowsSplit: true)
            let preview = win.selectedID
            XCTAssertEqual(preview == home, mode == .split)
            win.openMarkdownLink("乙.md", fromDocument: doc, inNewTab: true)
            XCTAssertEqual(win.currentDocument, other)
            let opened = win.selectedID
            win.selectTab(preview, animated: false)
            win.openFile(try await app.store.createDocument(in: folder, named: "丙"), inNewTab: true)
            let closed = win.selectedID
            win.closeTab(closed)
            XCTAssertEqual(win.selectedID, preview)
            win.tapPreview(allowsSplit: true)
            XCTAssertEqual(win.selectedID, home)
            XCTAssertEqual(win.tabs.contains { $0.id == preview }, mode == .split)
            win.selectTab(opened, animated: false)
            win.closeTab(opened)
            XCTAssertEqual(win.selectedID, home, "\(mode)")
            win.reopenClosedTab(closed)
            XCTAssertEqual(win.openerTab?.id, home, "\(mode)")
        }
    }

    /// 「<」只是拉出文件列表，页面没离开过：再点「>」还是原来那一页，并排着的还并排，不多开标签页。
    func testGoingToTheFolderAndBackKeepsThePage() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        win.navBehavior = .parentPath
        win.usesSidebarLayout = true
        win.openFile(doc)
        _ = try await loadedSession(doc, in: win)
        for mode in [PreviewMode.split, .newTab, .inPlace] {
            win.showPreview(mode, allowsSplit: true)
            let tabs = win.tabs.map(\.currentPage), page = win.currentPage, display = win.currentDisplay, selected = win.selectedID
            win.tapBack(usesSidebar: true)
            win.tapForward(usesSidebar: true)
            XCTAssertEqual(win.selectedID, selected, "\(mode)")
            XCTAssertEqual(win.currentPage, page, "\(mode)")
            XCTAssertEqual(win.currentDisplay, display, "\(mode)")
            XCTAssertEqual(win.tabs.map(\.currentPage), tabs, "\(mode)")
            win.tapPreview(allowsSplit: true)
        }
    }

    /// 从标签条上关掉、滑回去的，照常记进「最近关闭」：文稿页开着也找得回来，不是切到文稿页就算数。
    func testClosedPreviewTabsCanBeReopened() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        win.openFile(doc)
        _ = try await loadedSession(doc, in: win)
        win.showPreview(.newTab, allowsSplit: true)
        win.closeTab(win.selectedID)
        XCTAssertEqual(win.tabs.map(\.currentPage), [.document(doc)])
        XCTAssertEqual(win.recentlyClosed.map(\.currentPage), [.preview(doc)])
        win.reopenMostRecentlyClosedTab()
        XCTAssertEqual(win.tabs.map(\.currentPage), [.document(doc), .preview(doc)])
        XCTAssertEqual(win.currentPage, .preview(doc))
        XCTAssertTrue(win.recentlyClosed.isEmpty)
        win.tapPreview(allowsSplit: true)
        XCTAssertEqual(win.tabs.map(\.currentPage), [.document(doc)])
    }

    /// 链接带着 `#标题`：打开那一篇以后跳到那个标题，没开过的、开着的都一样，编辑着、看着预览也一样。
    /// 没有这个标题就停在上次看的地方，说一声。
    func testLinksWithAHeadingGoToIt() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let a = try await app.store.createDocument(in: folder, named: "甲"), b = try await app.store.createDocument(in: folder, named: "README")
        let filler = String(repeating: "正文。\n\n", count: 30)
        try Data("# 开头\n\n\(filler)## 第二节\n\n\(filler)<a id=\"老\"></a>\n".utf8).write(to: XCTUnwrap(app.store.url(for: b)))
        win.openFile(a)
        _ = try await loadedSession(a, in: win)
        func follow(_ link: String, inNewTab: Bool = true) async throws -> DocumentSession {
            win.openMarkdownLink(link, fromDocument: a, inNewTab: inNewTab)
            if let question = win.pendingMissingLocalLink { win.confirmMissingLink(question) }
            XCTAssertEqual(win.currentDocument, b, link)
            return try await loadedSession(b, in: win)
        }
        // 编辑区的插入点放在那一行的开头
        func caretLine(_ session: DocumentSession) -> Int? {
            session.existingEditorController(for: win.windowID).map { editor in
                LineIndex(text: session.currentText).zeroBasedLine(atUTF16Offset: editor.textView.primarySelectedRange.location)
            }
        }
        // 头一次没开过，往后都开着；大小写对不上、先问一句再打开的也一样
        for (link, line) in [
            ("README.md#第二节", 62), ("README.md#%E8%80%81", 124), ("README.md#开头", 0), ("readme.md#第二节", 62), ("README.md#top", 0), ("README#L5", 4),
        ] {
            let session = try await follow(link)
            try await waitUntil("\(link)跳到第\(line)行，停在\(caretLine(session) ?? -1)") { caretLine(session) == line }
            win.selectTab(win.tabs[0].id, animated: false)
        }
        win.toastMessage = nil
        let stayed = try await follow("README.md#没有的")
        try await waitUntil { win.toastMessage != nil }
        XCTAssertEqual(win.toastMessage, "“README.md”里没有标题“没有的”。")
        XCTAssertEqual(caretLine(stayed), 4, "停在原处")
        // 看着预览点的：打开的也是预览，记下的位置是那个标题
        win.selectTab(win.tabs[0].id, animated: false)
        win.tabs[0].display = .preview
        let previewed = try await follow("README.md#第二节")
        XCTAssertEqual(win.currentDisplay, .preview)
        try await waitUntil { previewed.readingLine(for: win.windowID, previewOnly: true) == 62 }
        // 又点了别的链接：前一个不再跳
        win.selectTab(win.tabs[0].id, animated: false)
        win.tabs[0].display = .edit
        win.openMarkdownLink("README.md#第二节", fromDocument: a, inNewTab: true)
        win.openMarkdownLink("README.md#开头", fromDocument: a, inNewTab: true)
        try await waitUntil { caretLine(previewed) == 0 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(caretLine(previewed), 0)
    }

    /// 那一篇还没载入完就关掉了：等着跳的跟着结束，不一直占着这个窗口。
    func testClosingTheTargetEndsTheJump() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let a = try await app.store.createDocument(in: folder, named: "甲"), b = try await app.store.createDocument(in: folder, named: "乙")
        win.openFile(a)
        _ = try await loadedSession(a, in: win)
        let release = await occupy(try XCTUnwrap(app.store.url(for: b)))
        win.openMarkdownLink("乙.md#第二节", fromDocument: a, inNewTab: true)
        XCTAssertEqual(win.currentDocument, b)
        let jump = try XCTUnwrap(win.fragmentJump), session = try XCTUnwrap(win.documentSession(for: b))
        XCTAssertFalse(session.isLoaded)
        win.closeTab(win.selectedID)
        release.signal()
        let ended = expectation(description: "不再等")
        Task { await jump.value; ended.fulfill() }
        await fulfillment(of: [ended], timeout: 10)
        XCTAssertNil(win.toastMessage)
        XCTAssertEqual(win.currentDocument, a)
    }

    /// 「## ⚙️ 设置」的锚点以变体选择符开头，HTML 里照原样写，和 `#` 凑成一个字符：本篇的不当成文件名去问要不要新建，别篇的照常打开。
    func testRawAnchorsThatStartWithAVariationSelector() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let a = try await app.store.createDocument(in: folder, named: "甲"), b = try await app.store.createDocument(in: folder, named: "乙")
        win.openFile(a)
        _ = try await loadedSession(a, in: win)
        for link in ["#\u{FE0F}-设置", WorkspaceAssetSchemeHandler.origin + "\(folder)/#\u{FE0F}-设置"] {
            win.openMarkdownLink(link, fromDocument: a, inNewTab: true)
            XCTAssertNil(win.pendingMissingLocalLink, link)
            XCTAssertEqual(win.tabs.map(\.currentPage), [.document(a)], link)
        }
        win.openMarkdownLink("乙.md#\u{FE0F}-设置", fromDocument: a, inNewTab: true)
        XCTAssertEqual(win.currentDocument, b)
    }

    /// 编辑着、看着预览、并排着，点链接打开的也是那个样子；大小写对不上、先问一句再打开的也一样。反复点同一个链接不越开越多。
    func testLinksOpenTheWayTheSourceIsShown() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let a = try await app.store.createDocument(in: folder, named: "甲"), b = try await app.store.createDocument(in: folder, named: "README")
        win.usesSidebarLayout = true
        win.openFile(a)
        _ = try await loadedSession(a, in: win)
        let home = win.selectedID
        func follow(_ link: String, inNewTab: Bool = true) {
            win.openMarkdownLink(link, fromDocument: a, inNewTab: inNewTab)
            if let question = win.pendingMissingLocalLink { win.confirmMissingLink(question) }
        }
        for link in ["README.md", "readme.md"] {
            for display in [DocDisplay.edit, .preview] {
                win.tabs[0].display = display
                follow(link)
                XCTAssertEqual(win.tabs.map(\.currentPage), [.document(a), .document(b)], "\(link) \(display)")
                XCTAssertEqual(win.currentDisplay, display, "\(link)")
                win.closeTab(win.selectedID)
                XCTAssertEqual(win.selectedID, home)
            }
            win.tabs[0].display = .edit
            win.tapPreview(allowsSplit: true)
            for _ in 1...3 {
                win.selectTab(home, animated: false)
                follow(link)
                XCTAssertEqual(win.tabs.map(\.currentPage), [.splitPreview(a), .splitPreview(b)], link)
                XCTAssertEqual(win.currentPage, .splitPreview(b), link)
            }
            win.closeTab(win.selectedID)
            win.tapPreview(allowsSplit: true)
            XCTAssertEqual(win.tabs.map(\.currentPage), [.document(a)])
        }

        // 在当前标签页打开的，后退记录里各是各的样子
        win.tapPreview(allowsSplit: true)
        follow("README.md", inNewTab: false)
        XCTAssertEqual(win.tabs.map(\.currentPage), [.splitPreview(b)])
        XCTAssertEqual(win.currentTab.historyEntries.map(\.page), [.startPage, .splitPreview(a), .splitPreview(b)])
        win.tapPreview(allowsSplit: true)
        XCTAssertEqual(win.currentTab.historyEntries.map(\.page), [.startPage, .splitPreview(a), .document(b)])
        XCTAssertEqual(win.currentDisplay, .edit)
    }

    /// 原件在别处移走、原来的地址又有了新的一篇，两篇都开着：旧页上开关预览，看的始终是原来那一份，回去的也是旧页；
    /// 旧的文稿页关掉了，预览标签页在原位变回文稿页，还是那一份。
    func testPreviewOfADetachedPageStaysWithItsOwnText() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "原稿")
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win), old = win.selectedID
        let url = try XCTUnwrap(app.store.url(for: doc))
        try await coordinatedMove(url, to: url.deletingLastPathComponent().appending(path: "移走了.md"))
        try await waitUntil { session.isDetached }
        try Data("新的一篇\n".utf8).write(to: url)
        await app.store.rescanAllWorkspacesAsync()
        win.openFile(doc, inNewTab: true)
        let fresh = try await loadedSession(doc, in: win), new = win.selectedID
        XCTAssertNotIdentical(fresh, session)

        for mode in [PreviewMode.split, .newTab] {
            for (tab, owner) in [(old, session), (new, fresh)] {
                win.selectTab(tab, animated: false)
                win.showPreview(mode, allowsSplit: true)
                XCTAssertEqual(win.tabs.count, mode == .newTab ? 3 : 2)
                XCTAssertIdentical(win.existingSession(for: win.currentTab), owner)
                win.tapPreview(allowsSplit: true)
                XCTAssertEqual(win.selectedID, tab)
                XCTAssertIdentical(win.existingSession(for: win.currentTab), owner)
            }
        }
        win.selectTab(old, animated: false)
        win.showPreview(.newTab, allowsSplit: true)
        let preview = win.selectedID
        win.closeTab(old)
        XCTAssertEqual(win.tabs.count, 2)
        win.tapPreview(allowsSplit: true)
        XCTAssertEqual(win.selectedID, preview)
        XCTAssertEqual(win.currentPage, .document(doc))
        XCTAssertIdentical(win.existingSession(for: win.currentTab), session)
        await session.discardAndCloseDocument()
    }

    /// 删掉文稿：文稿页换成起始页，它的预览标签页跟着关掉，不多留一张起始页。重开 App 才发现文稿没了，也一样。
    func testDeletingADocumentClosesItsPreviewTabs() async throws {
        let (root, defaults) = makeIsolatedStorage()
        func launch() -> (store: WorkspaceStore, shared: SharedAppStore, win: WindowModel) {
            let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory))
            let shared = SharedAppStore(store: store, defaults: defaults)
            return (store, shared, WindowModel(shared: shared, isPrimaryWindow: true))
        }
        let app = launch(), win = app.win
        let kept = try await app.store.createDocument(in: folder, named: "留着的"), doc = try await app.store.createDocument(in: folder, named: "甲")
        win.openFile(kept)
        for (mode, isSelected) in [(PreviewMode.split, true), (.newTab, false)] {
            win.openFile(doc, inNewTab: true)
            _ = try await loadedSession(doc, in: win)
            win.showPreview(mode, allowsSplit: true)
            if !isSelected { win.selectTab(win.tabs[0].id, animated: false) }
            app.shared.publishInternalDelete(doc)
            XCTAssertEqual(win.tabs.map(\.currentPage), [.document(kept), .startPage], "\(mode)")
            XCTAssertEqual(win.currentPage, isSelected ? .startPage : .document(kept), "\(mode)")
            XCTAssertTrue(win.recentlyClosed.isEmpty)
            win.closeTab(win.tabs[1].id)
        }

        win.openFile(doc, inNewTab: true)
        let home = win.selectedID
        win.showPreview(.newTab, allowsSplit: true)
        win.saveTabs()
        try FileManager.default.removeItem(at: try XCTUnwrap(app.store.url(for: doc)))
        let next = launch()
        XCTAssertEqual(next.win.tabs.map(\.currentPage), [.document(kept), .startPage])
        XCTAssertEqual(next.win.selectedID, home, "正看着的预览标签页关掉了，停在它的文稿页那里，不跳到别的文稿")
    }

    /// 横幅上的「打开新位置」：新位置还是原来那种页。没有要保留的字就换掉这一页，有就另开一页。
    func testOpeningTheNewLocationKeepsTheKindOfPage() async throws {
        for mode in [PreviewMode.split, .newTab] {
            for hasUnsavedText in [false, true] {
                let app = try makeTwoWindowApp(), win = app.first
                let doc = try await app.store.createDocument(in: folder, named: "旧名"), moved = "\(folder)/新名.md"
                win.openFile(doc)
                let session = try await loadedSession(doc, in: win)
                win.showPreview(mode, allowsSplit: true)
                let page = win.currentPage, url = try XCTUnwrap(app.store.url(for: doc))
                if hasUnsavedText { session.applyExternalBatchReplacement("没存进去的字\n") }
                try await coordinatedMove(url, to: url.deletingLastPathComponent().appending(path: "新名.md"))
                try await waitUntil { session.isDetached }
                await app.store.rescanAllWorkspacesAsync()
                win.openMovedDocument(from: win.selectedID, sessionID: session.id)
                try await waitUntil { win.currentDocument != doc }
                XCTAssertEqual(
                    win.tabs.map(\.currentPage), (mode == .newTab ? [.document(doc)] : []) + (hasUnsavedText ? [page] : []) + [page.showing(moved)],
                    "\(mode) 有没存的字\(hasUnsavedText)"
                )
                await session.discardAndCloseDocument()
            }
        }
    }

    /// 照SwiftUI的做法读窗口：一有通知当场重读、重新登记，不等新值写进去。
    @MainActor
    private final class EagerScreen {
        private let win: WindowModel
        private(set) var drawn = ""

        init(_ win: WindowModel) {
            self.win = win
            draw()
        }

        var current: String {
            "\(win.currentDocument ?? "起始页") \(win.currentDisplay) \(win.tabs.map { $0.documentPath ?? "起始页" }) 总览\(win.showsOverview) 地址栏\(win.isAddressEditing)"
        }

        private func draw() {
            drawn = withObservationTracking { current } onChange: { [weak self] in MainActor.assumeIsolated { self?.draw() } }
        }
    }

    /// 在「链接与引用」里点一行，切过去的标签页有时还画着原来那一篇。SwiftUI会赶在新值写进去之前先重画，读到的是旧的，
    /// 写进去以后要再告诉它一次：每做完一件事，画着的都得是最新的。
    func testPagesDrawnTooEarlyAreToldAgain() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "甲"), other = try await app.store.createDocument(in: folder, named: "乙")
        let screen = EagerScreen(win)
        func check(_ name: String, line: UInt = #line, _ action: () -> Void) {
            let before = screen.current
            action()
            XCTAssertNotEqual(screen.current, before, "\(name)：没有动", line: line)
            XCTAssertEqual(screen.drawn, screen.current, name, line: line)
        }
        check("打开文稿") { win.openFile(doc) }
        _ = try await loadedSession(doc, in: win)
        check("在新标签页打开") { win.openFile(other, inNewTab: true) }
        _ = try await loadedSession(other, in: win)
        check("切到开着的那一页") { win.openFile(doc) }
        check("开预览") { win.showPreview(.inPlace, allowsSplit: false) }
        check("关预览") { win.tapPreview(allowsSplit: false) }
        check("后退") { win.goBackAlongTrail() }
        check("前进") { win.goForwardAlongTrail() }
        check("打开总览") { win.openTabOverview() }
        check("关掉别的一页") { win.closeTab(win.tabs[1].id) }
        check("回到页面") { win.closeTabOverview() }
        check("编辑地址栏") { win.beginAddressEditing() }
        check("退出地址栏") { win.endAddressEditing() }
        check("新建标签页") { win.newTab() }
        check("关掉当前页") { win.closeTab(win.selectedID) }
    }

    /// 手滚到中间，反复开关并排，正文一点不漂，每一步都要守着最初那一行。只差一行看不出来，开关十次就差十行。
    /// 以前并排是另开的标签页，标签条先出来、顶部留白变高，再是编辑区变窄：升级后还开着的，来回切、从标签条上关掉，也一样。
    func testTogglingSplitPreviewDoesNotDriftTheText() async throws {
        let long = (1...200).map { "第\($0)段。" + String(repeating: "变窄以后换行会变，每段占的行数不一样。", count: $0 % 7 + 1) }
        for layout in [Layout.landscape, .wide] {
            let app = try await openInAWindow(layout, texts: [long.joined(separator: "\n\n")], displays: [.edit]), win = app.win
            let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
            let editor = try XCTUnwrap(session.existingEditorController(for: win.windowID)), text = editor.textView
            /// 换过去，等动画走完
            func change(_ what: String, _ change: () -> Void) async throws {
                let old = text.bounds.width
                change()
                try await waitUntil("\(what)换宽") { text.bounds.width != old }
                try await Task.sleep(for: .milliseconds(500))
            }
            text.delegate?.scrollViewWillBeginDragging?(text)
            text.contentOffset.y = 1500
            try await Task.sleep(for: .milliseconds(300))
            // 按行号比，不按点数：上面没排过版的段落高度是估的，换过宽再换回来，同一行的点数会变
            let line = editor.currentTopLine
            XCTAssertGreaterThan(line, 10)
            for round in 1...4 {
                let what = "\(layout.rawValue) 第\(round)次", isOldTab = round.isMultiple(of: 2)
                try await change("\(what)打开") {
                    if isOldTab { win.newTab(page: .splitPreview(app.docs[0]), openerID: win.selectedID) } else { win.tapPreview(allowsSplit: true) }
                }
                XCTAssertEqual(editor.currentTopLine, line, accuracy: 0.1, "\(what)打开")
                try await change("\(what)关掉") { if isOldTab { win.closeTab(win.selectedID) } else { win.tapPreview(allowsSplit: true) } }
                XCTAssertEqual(editor.currentTopLine, line, accuracy: 0.1, "\(what)关掉")
            }
            app.close()
        }
    }

    /// 开、关并排，编辑器还在原来的容器里，正在打的字接着打；关掉以后网页不留着。
    func testTogglingSplitPreviewKeepsTheEditorAndItsFocus() async throws {
        let app = try await openInAWindow(.wide, texts: ["# 甲\n\n正文\n"], displays: [.edit]), win = app.win
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab)), home = win.selectedID
        let editor = try XCTUnwrap(session.existingEditorController(for: win.windowID)), text = editor.textView
        let container = try XCTUnwrap(editor.parent), full = text.bounds.width
        func assertStillEditing(_ what: String, line: UInt = #line) {
            XCTAssertIdentical(editor.parent, container, "\(what)：编辑器换了容器", line: line)
            XCTAssertTrue(text.isFirstResponder, "\(what)：键盘收起来了", line: line)
        }

        XCTAssertTrue(text.becomeFirstResponder())
        win.tapPreview(allowsSplit: true)
        try await waitUntil("并排画好") { win.isCurrentPageDrawn && text.bounds.width < full * 0.7 }
        assertStillEditing("打开并排")
        XCTAssertEqual(win.tabs.map(\.id), [home])
        XCTAssertNotNil(first(WKWebView.self, in: app.window))

        win.tapPreview(allowsSplit: true)
        try await waitUntil("关掉并排") { text.bounds.width == full }
        assertStillEditing("关掉并排")
        try await waitUntil("网页撤掉") { self.first(WKWebView.self, in: app.window) == nil }
        XCTAssertEqual(win.tabs.map(\.id), [home])

        // 只剩预览的要收键盘，不然接着打的字都写进看不见的编辑区里
        for mode in [PreviewMode.newTab, .inPlace] {
            XCTAssertTrue(text.isFirstResponder || text.becomeFirstResponder())
            // 键盘收完才关窗口，不然下一条用例的窗口底下会少一截（docs/pitfalls/keyboard.md）
            let hidden = expectation(forNotification: UIResponder.keyboardDidHideNotification, object: nil)
            win.showPreview(mode, allowsSplit: true)
            XCTAssertFalse(text.isFirstResponder, "\(mode)")
            await fulfillment(of: [hidden], timeout: 10)
            win.tapPreview(allowsSplit: true)
            XCTAssertEqual(win.tabs.map(\.id), [home])
        }
    }

    /// 哪一种横幅出来，停在最顶的正文和预览都让到它下面，收起就还回去；滚到中间的画面不动。
    /// 以前只有恢复、iCloud那几种让，「以只读方式打开」一直压着开头几行，往下拉也拉不出来。
    func testEveryBannerMakesRoomForTheText() async throws {
        let long = (1...80).map { "第\($0)段。" }.joined(separator: "\n\n")
        for (layout, display) in [(.phone, .edit), (.phone, .preview), (.wide, .split)] as [(Layout, DocDisplay)] {
            let app = try await openInAWindow(layout, texts: [long], displays: [display]), win = app.win
            let session = try XCTUnwrap(win.existingSession(for: win.currentTab)), id = ObjectIdentifier(session)
            let text = try XCTUnwrap(session.existingEditorController(for: win.windowID)).textView
            let web = display == .edit ? nil : try XCTUnwrap(first(WKWebView.self, in: app.window))
            let pages: [UIView] = (display == .preview ? [] : [text]) + (web.map { [$0] } ?? [])
            let middle = pages.map { $0.convert($0.bounds, to: nil) }.reduce(CGRect.null) { $0.union($1) }.midX

            /// 第一段在窗口里多高的地方，看得见的每一边各一个
            func tops() async throws -> [CGFloat] {
                var tops: [CGFloat] = []
                if display != .preview { tops.append(text.convert(text.caretRect(for: text.beginningOfDocument), to: nil).minY) }
                if let web {
                    let raw = try await web.callAsyncJavaScript(
                        "return document.querySelector('p').getBoundingClientRect().top", arguments: [:], in: nil, contentWorld: .page
                    )
                    tops.append(web.convert(CGPoint(x: 0, y: try XCTUnwrap(raw as? Double)), to: nil).y)
                }
                return tops
            }
            /// 等它停稳：连着两次量到的一样
            func settled() async throws -> [CGFloat] {
                try await Task.sleep(for: .milliseconds(400))
                var last = try await tops()
                for _ in 0..<40 {
                    try await Task.sleep(for: .milliseconds(100))
                    let now = try await tops()
                    if now == last { return now }
                    last = now
                }
                return last
            }
            /// 横幅居中，所以在正中间按：第一段那一行点得到正文，就是没被盖住
            func isUncovered(_ y: CGFloat) -> Bool {
                guard let hit = app.window.hitTest(CGPoint(x: middle, y: y + 6), with: nil) else { return false }
                return pages.contains { hit.isDescendant(of: $0) }
            }
            func scroll(to y: CGFloat?) {
                for scroll in [text, web?.scrollView].compactMap(\.self) {
                    scroll.setContentOffset(CGPoint(x: 0, y: y ?? -scroll.adjustedContentInset.top), animated: false)
                }
            }

            var banners: [(name: String, show: () -> Void, hide: (() -> Void)?)] = [
                ("冲突", { session.hasExternalConflict = true }, { session.hasExternalConflict = false }),
                ("只读", { session.encoding = .legacy("GB18030") }, { session.encoding = .utf8 }),
            ]
            if web != nil { banners.append(("预览停下", { win.screen.previewStopped(id) }, { win.screen.previewStopped(nil) })) }
            // 断开了接不回来，放最后
            banners.append(("断开", { session.detach(.deletedRemotely) }, nil))
            // 滚到中间不动，各种横幅走的是同一段代码，量一种就够
            scroll(to: 700)
            let away = try await settled()
            session.hasExternalConflict = true
            let awayShown = try await settled()
            session.hasExternalConflict = false
            let awayHidden = try await settled()
            for (old, new) in zip(away + away, awayShown + awayHidden) {
                XCTAssertEqual(new, old, accuracy: 1, "\(layout.rawValue) \(display)，滚到中间，横幅出来、收起")
            }

            scroll(to: nil)
            let before = try await settled()
            XCTAssertTrue(before.allSatisfy(isUncovered), "\(layout.rawValue) \(display)，前提：没有横幅时看得见第一段")
            for (name, show, hide) in banners {
                let what = "\(layout.rawValue) \(display) \(name)"
                show()
                let shown = try await settled()
                for (old, new) in zip(before, shown) { XCTAssertGreaterThan(new, old + 50, "\(what)，让出地方") }
                XCTAssertTrue(shown.allSatisfy(isUncovered), "\(what)，第一段还压在横幅底下")
                guard let hide else { continue }
                hide()
                let after = try await settled()
                for (old, new) in zip(before, after) { XCTAssertEqual(new, old, accuracy: 1, "\(what)，收起还回去") }
            }
            await session.discardAndCloseDocument()
            app.close()
        }
    }

    /// 从大纲跳到的标题，看得见的那一边弹一下：只编辑、只看预览各弹各的，并排时两边都弹，窄屏排不下并排时只有预览。
    func testHeadingFromTheOutlinePopsWhereverItShows() async throws {
        let text = (1...20).map { "## 第\($0)节\n\n" + String(repeating: "一段字，把文稿撑长。\n\n", count: 20) }.joined()
        let heading = try XCTUnwrap(OutlineScanner.headings(in: text).first { $0.title == "第12节" })
        for (layout, display, inEditor, inPreview) in [
            (Layout.phone, DocDisplay.edit, true, false), (.phone, .preview, false, true), (.wide, .split, true, true), (.phone, .split, false, true),
        ] {
            let what = "\(layout.rawValue)，\(display)"
            let app = try await openInAWindow(layout, texts: [text], displays: [display]), win = app.win, path = app.docs[0]
            let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
            let web = inPreview ? try XCTUnwrap(first(WKWebView.self, in: app.window), what) : nil
            func script(_ body: String) async throws -> [String] {
                try await web?.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page) as? [String] ?? []
            }
            func highlightedInEditor() -> Int {
                guard let view = session.existingEditorController(for: win.windowID)?.viewIfLoaded, view.window != nil else { return 0 }
                return view.highlightedPoints
            }
            for _ in 0..<100 where web != nil {
                if try await script("return [...document.querySelectorAll('#content > h2')].map((el) => el.textContent.trim())").contains("第20节") { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            // 气泡半秒就收，机器忙时当场去看会错过：弹过哪些由网页自己记着，回头再读
            _ = try await script("""
                window.popped = [];
                new MutationObserver((changes) => {
                  for (const change of changes) for (const el of change.addedNodes) {
                    if (el.classList?.contains('heading-flash')) window.popped.push(el.textContent.trim());
                  }
                }).observe(document.getElementById('content'), { childList: true });
                return [];
                """)

            // 跳完当场就弹，中间不等
            win.jumpToHeading(line: heading.line, inDocument: path)
            win.flashHeading(heading, inDocument: "别的文稿.md")
            win.flashHeading(heading, inDocument: path)
            if inEditor {
                try await waitUntil("\(what)：编辑区弹出来", timeout: 5) { highlightedInEditor() > 500 }
            } else {
                for _ in 0..<5 {
                    XCTAssertEqual(highlightedInEditor(), 0, "\(what)：编辑区不弹")
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            try await waitUntil("\(what)：编辑区收掉", timeout: 5) { highlightedInEditor() == 0 }
            for _ in 0..<100 {
                if try await script("return [...document.querySelectorAll('.heading-flash')].map(() => '还在')").isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let left = try await script("return [...document.querySelectorAll('.heading-flash')].map(() => '还在')")
            XCTAssertEqual(left, [], "\(what)：预览收掉")
            let popped = try await script("return window.popped")
            XCTAssertEqual(popped, inPreview ? ["第12节"] : [], "\(what)：预览只弹这一篇的这一个")
            app.close()
        }
    }

    /// 键盘出来，外壳里的编辑区要知道它盖到哪儿，查找到的字、文末都让到它上面；去了别的文稿再回来也一样。
    /// 页面外面套着滑动返回、标签页总览的裁剪框，编辑器自己那一层的键盘布局指南是错的（0.4.0（47）里一直读成没盖住），单独把编辑器拿出来测不到。
    func testTextMakesWayForTheKeyboardInsideTheShell() async throws {
        let lines = (1...200).map { "第\($0)行" }.joined(separator: "\n")
        let app = try await openInAWindow(.phone, texts: [lines, lines]), win = app.win
        // 键盘贴着屏幕底边，窗口也要占满屏幕才碰得到
        app.window.frame = try XCTUnwrap(app.window.windowScene).screen.bounds
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
        let text = try XCTUnwrap(session.existingEditorController(for: win.windowID)).textView, bar = try XCTUnwrap(text.inputAccessoryView)
        func bottom(_ rect: CGRect) -> CGFloat { text.convert(rect, to: nil).maxY }
        for round in ["第一次上屏", "去了别的文稿再回来"] {
            if round != "第一次上屏" {
                win.goBackAlongTrail()
                try await waitUntil("到上一篇") { win.currentDocument == app.docs[0] && text.window == nil }
                win.goForwardAlongTrail()
                try await waitUntil("回来") { win.currentDocument == app.docs[1] && text.window != nil && win.isCurrentPageFinished }
            }
            XCTAssertTrue(text.becomeFirstResponder())
            // 接着实体键盘时只出来格式条，一样要让
            try await waitUntil("键盘出来") { bar.window != nil && bar.convert(bar.bounds, to: nil).minY < app.window.bounds.height - 40 }
            try await Task.sleep(for: .milliseconds(600))
            let top = bar.convert(bar.bounds, to: nil).minY

            text.setContentOffset(CGPoint(x: 0, y: -text.adjustedContentInset.top), animated: false)
            text.layoutIfNeeded()
            let last = try XCTUnwrap(text.closestPosition(to: CGPoint(x: 60, y: text.contentOffset.y + text.bounds.height - 20)))
            let covered = try XCTUnwrap(text.textRange(from: last, to: XCTUnwrap(text.position(from: last, offset: -1))))
            XCTAssertGreaterThan(bottom(text.firstRect(for: covered)), top, "\(round)，前提：这个字在键盘后面")
            text.scrollRangeToVisible(covered, inDocument: nil as (any NSCopying & NSObjectProtocol)?)
            XCTAssertLessThanOrEqual(bottom(text.firstRect(for: covered)), top, "\(round)，查找到的字")

            text.setContentOffset(CGPoint(x: 0, y: text.contentSize.height - text.bounds.height + text.adjustedContentInset.bottom), animated: false)
            text.layoutIfNeeded()
            XCTAssertLessThanOrEqual(bottom(text.caretRect(for: text.endOfDocument)), top, "\(round)，文末")

            // 键盘收完才关窗口（docs/pitfalls/keyboard.md）
            let hidden = expectation(forNotification: UIResponder.keyboardDidHideNotification, object: nil)
            text.resignFirstResponder()
            await fulfillment(of: [hidden], timeout: 10)
        }
    }

    /// 点靠下的一行，键盘出来、打拼音、上屏、换行，正在写的那一行都露在键盘上面（接着实体键盘时只有格式条，一样）。
    /// 本来就看得见的一点不动，停在文末时也不动；收起键盘，文末底下还是原来那么大的空。
    /// 都是系统自己滚的，它只看`contentInset`：键盘那一截算在正文边距里，它就当成看得见。
    func testTheLineBeingWrittenStaysAboveTheKeyboard() async throws {
        let app = try await openInAWindow(.phone, texts: [(1...200).map { "第\($0)行" }.joined(separator: "\n")]), win = app.win
        // 键盘贴着屏幕底边，窗口也要占满屏幕才碰得到
        app.window.frame = try XCTUnwrap(app.window.windowScene).screen.bounds
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
        let text = try XCTUnwrap(session.existingEditorController(for: win.windowID)).textView, bar = try XCTUnwrap(text.inputAccessoryView)
        try await waitUntil("占满屏幕") { text.bounds.height == app.window.bounds.height }
        let padding = text.textContainerInset.bottom
        XCTAssertGreaterThanOrEqual(padding, 140)

        func scroll(to y: CGFloat) {
            text.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            text.layoutIfNeeded()
        }
        func endOfText() -> CGFloat { text.contentSize.height - text.bounds.height + text.adjustedContentInset.bottom }
        /// 光标放到屏幕上这么高的那一行，叫出键盘，等它停稳。
        func startWriting(at y: CGFloat) async throws {
            let position = try XCTUnwrap(text.closestPosition(to: CGPoint(x: 60, y: text.contentOffset.y + y)))
            text.selectedTextRange = text.textRange(from: position, to: position)
            XCTAssertTrue(text.becomeFirstResponder())
            try await waitUntil("键盘出来") { bar.window != nil && bar.convert(bar.bounds, to: nil).minY < app.window.bounds.height - 40 }
            try await Task.sleep(for: .milliseconds(800))
        }
        func stopWriting() async {
            let hidden = expectation(forNotification: UIResponder.keyboardDidHideNotification, object: nil)
            text.resignFirstResponder()
            await fulfillment(of: [hidden], timeout: 10)
        }
        /// 光标露在顶栏和格式条之间。字框比那一行低不到1点。
        func assertCaretShows(_ what: String, line: UInt = #line) async throws {
            try await Task.sleep(for: .milliseconds(500))
            let caret = text.convert(text.caretRect(for: try XCTUnwrap(text.selectedTextRange).end), to: nil)
            XCTAssertLessThanOrEqual(caret.maxY, bar.convert(bar.bounds, to: nil).minY + 1, what, line: line)
            XCTAssertGreaterThanOrEqual(caret.minY, text.contentInset.top, what, line: line)
        }

        // 屏幕最底下的一行，只有格式条也盖得住。只有格式条时，第一次出来系统收得到键盘通知，以后常常没有，所以多点几次
        let top = -text.adjustedContentInset.top
        for round in 1...3 {
            if round > 1 { await stopWriting() }
            scroll(to: top)
            try await startWriting(at: text.bounds.height - 30)
            XCTAssertGreaterThan(text.contentOffset.y, top, "第\(round)次")
            try await assertCaretShows("第\(round)次，键盘出来")
        }
        text.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0))
        try await assertCaretShows("打拼音")
        text.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0))
        text.unmarkText()
        try await assertCaretShows("上屏")
        for _ in 1...4 { text.insertText("\n") }
        try await assertCaretShows("换行")
        await stopWriting()

        for (what, start) in [("开头", top), ("文末", endOfText())] {
            scroll(to: start)
            let y = text.contentOffset.y
            try await startWriting(at: 200)
            XCTAssertEqual(text.contentOffset.y, y, accuracy: 0.5, "停在\(what)，点看得见的一行")
            await stopWriting()
            XCTAssertEqual(text.contentOffset.y, y, accuracy: 0.5, "停在\(what)，收起键盘")
        }

        scroll(to: endOfText())
        try await startWriting(at: text.bounds.height - padding - 10)
        try await assertCaretShows("文末")
        await stopWriting()
        XCTAssertEqual(text.contentInset.bottom, 0)
        XCTAssertEqual(text.textContainerInset.bottom, padding)
        XCTAssertEqual(text.contentOffset.y, endOfText(), accuracy: 0.5)
    }

    /// 横屏手机打字时标签条收走了，正文顶上不给它留地方，和只开着一个标签页时一样；收起键盘再留。滚到中间时正文一点不动。
    /// 照样留着的话，顶栏和格式条之间放不下一行，点看得见的行也会被挪走，还压住半截。
    func testTypingInALandscapePhoneLeavesNoRoomForTheTabStrip() async throws {
        let lines = (1...200).map { "第\($0)行" }.joined(separator: "\n")
        let app = try await openInAWindow(.landscape, inNewTab: true, texts: [lines, lines]), win = app.win
        XCTAssertEqual(win.tabs.count, 2)
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
        let text = try XCTUnwrap(session.existingEditorController(for: win.windowID)).textView
        let expanded = text.contentInset.top, size = app.window.bounds.size
        text.setContentOffset(CGPoint(x: 0, y: 900), animated: false)

        // 测试窗口横着放在竖着的屏幕上，真键盘碰不到它，只发通知
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: size.height - 284, width: size.width, height: 284)),
        ])
        try await waitUntil("标签条的地方收走") { text.contentInset.top < expanded }
        let typing = text.contentInset.top
        XCTAssertEqual(text.contentOffset.y, 900)
        for name in [UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification] {
            NotificationCenter.default.post(name: name, object: nil)
        }
        try await waitUntil("标签条的地方回来") { text.contentInset.top == expanded }
        XCTAssertEqual(text.contentOffset.y, 900)

        win.closeTab(try XCTUnwrap(win.tabs.first { $0.id != win.selectedID }).id)
        try await waitUntil("只剩一个标签页") { text.contentInset.top < expanded }
        XCTAssertEqual(text.contentInset.top, typing)
    }

    /// 长文里贴着格式条一直打字、回车：光标一直在那个高度，正文在它上面一行一行往上走。
    /// 改字的同一刻就滚的话，十万字里打二十来个字，画面有四五次跑到几百段以外（docs/pitfalls/editor-layout.md）。
    func testTypingAboveTheFormatBarStaysPutInALongDocument() async throws {
        let long = (1...3600).map { "第\($0)段。这一段用来看光标停在哪儿，点一下就知道是第几段。" }.joined(separator: "\n\n")
        let app = try await openInAWindow(.phone, texts: [long]), win = app.win
        app.window.frame = try XCTUnwrap(app.window.windowScene).screen.bounds
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
        let text = try XCTUnwrap(session.existingEditorController(for: win.windowID)).textView, layout = try XCTUnwrap(text.textLayoutManager)
        try await waitUntil("占满屏幕") { text.bounds.height == app.window.bounds.height }
        func select(at y: CGFloat) throws {
            let position = try XCTUnwrap(text.closestPosition(to: CGPoint(x: 300, y: text.contentOffset.y + y)))
            text.selectedTextRange = text.textRange(from: position, to: position)
        }
        /// 画出来的是不是光标那一带
        func isCaretDrawn() -> Bool {
            guard let viewport = layout.textViewportLayoutController.viewportRange,
                  let caret = layout.location(layout.documentRange.location, offsetBy: text.primarySelectedRange.location) else { return false }
            return viewport.contains(caret) || viewport.endLocation.compare(caret) == .orderedSame
        }
        // 前面大半篇没排过版，高度是估的
        text.contentOffset.y = text.contentSize.height * 0.62
        try await Task.sleep(for: .milliseconds(500))
        try select(at: 300)
        XCTAssertTrue(text.becomeFirstResponder())
        try await waitUntil("键盘出来") { text.contentInset.bottom > 0 }
        try await Task.sleep(for: .milliseconds(1000))
        let edge = text.bounds.height - text.contentInset.bottom
        try select(at: edge - 12)
        try await Task.sleep(for: .milliseconds(500))

        for key in 1...24 {
            text.insertText(key.isMultiple(of: 3) ? "字" : "\n")
            for _ in 1...10 {
                try await Task.sleep(for: .milliseconds(16))
                XCTAssertTrue(isCaretDrawn(), "第\(key)个字，画面跑掉了")
            }
            let bottom = text.caretRect(for: try XCTUnwrap(text.selectedTextRange).end).maxY - text.contentOffset.y
            XCTAssertEqual(bottom, edge, accuracy: 1, "第\(key)个字")
        }
        // 键盘收完才关窗口（docs/pitfalls/keyboard.md）
        let hidden = expectation(forNotification: UIResponder.keyboardDidHideNotification, object: nil)
        text.resignFirstResponder()
        await fulfillment(of: [hidden], timeout: 10)
    }
}
