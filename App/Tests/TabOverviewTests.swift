// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import MDMdE

/// 标签页总览：进出走到哪一步、卡片上的画面是谁的、重开 App 以后画面还在。转屏、改窗口尺寸的用例也在这里，要把整个外壳挂进真窗口。
/// 位置怎么算在 MarkdownCore 的 `OverviewGeometryTests`，磁盘上怎么放在 `TabThumbnailFilesTests`。
@MainActor
final class TabOverviewTests: XCTestCase {

    // MARK: - 什么时候离开总览

    /// 要到某一页上去做的事，快捷键在总览开着时照样按得到：做完人已经在那一页上，不留在总览里。
    func testActionsThatNeedAPageLeaveTheOverview() async throws {
        let app = launch(try makeEnvironment())
        let docA = try await app.store.createDocument(in: folder, named: "甲"), docB = try await app.store.createDocument(in: folder, named: "乙")
        app.win.openPlacement = .newTab
        app.win.openFile(docA)
        app.win.openFile(docB)
        app.win.closeTab(app.win.selectedID)
        try await waitUntil("关掉乙") { app.win.recentlyClosed.count == 1 }
        app.win.recentlyClosed.insert(BrowserTab(page: .document("\(folder)/不在了.md")), at: 0)
        app.win.openTabOverview()
        app.win.reopenMostRecentlyClosedTab()
        XCTAssertTrue(app.win.showsOverview, "没有那一页可去，留在总览里")
        app.win.closeTabOverview()

        func check(_ name: String, line: UInt = #line, _ action: () -> Void) {
            app.win.openTabOverview()
            XCTAssertTrue(app.win.showsOverview, "先开着总览", line: line)
            action()
            XCTAssertFalse(app.win.showsOverview, "\(name)以后还留在总览里", line: line)
        }
        check("重新打开关闭的标签页") { app.win.reopenMostRecentlyClosedTab() }
        XCTAssertEqual(app.win.currentDocument, docB)
        check("打开已经开着的文稿") { app.win.openFile(docA) }
        XCTAssertEqual(app.win.currentDocument, docA)
        for name in ["设置", "再开一个设置"] {
            check(name) { app.win.presentSettings() }
            XCTAssertEqual(app.win.currentPage, .settings(.main), name)
        }
        app.win.closeCurrentTab()
        check("新建标签页") { app.win.newTab() }
        XCTAssertEqual(app.win.currentPage, .startPage)
        check("在当前页打开文稿") { app.win.openFile(docB, inNewTab: false) }
        check("地址栏") { app.win.beginAddressEditing() }
        app.win.endAddressEditing()
        app.win.selectTab(try XCTUnwrap(app.win.tabs.first { $0.documentPath == docA }).id)
        check("返回") { app.win.goBackAlongTrail() }
        XCTAssertEqual(app.win.currentPage, .startPage)
        check("前进") { app.win.goForwardAlongTrail() }
        XCTAssertEqual(app.win.currentDocument, docA)
        // 窄屏的文件面板这时是总览的底栏
        check("显示文件") { app.win.toggleSidebarFromCommand() }
        XCTAssertTrue(app.win.isFileSheetExpanded)
        check("在文件列表里显示") { app.win.revealInFileTree(docA, usesSidebar: false) }
        check("再按一次快捷键") { app.win.toggleTabOverview() }
    }

    /// 在总览里做的事不离开；iPad 的边栏在总览旁边，照样能用。
    func testActionsInsideTheOverviewStayThere() async throws {
        let app = launch(try makeEnvironment())
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        app.win.openFile(doc)
        app.win.newTab()
        app.win.openTabOverview()
        app.win.openTabOverview()
        XCTAssertTrue(app.win.showsOverview, "已经开着，再要它打开，不能反而收起来")
        app.win.duplicateTab(app.win.tabs[0].id)
        app.win.selectAdjacentTab(offset: 1)
        app.win.selectTab(atPosition: 1)
        app.win.reorderTabs(sources: [app.win.tabs[2].id], before: app.win.tabs[0].id)
        app.win.closeTab(app.win.tabs[1].id)
        app.win.revealInFileTree(doc, usesSidebar: true)
        XCTAssertTrue(app.win.showsOverview)
        XCTAssertEqual(app.win.overview.heroID, app.win.selectedID, "落进去、放大出来的一直是选中的那一页")
        app.win.closeOtherTabs(except: app.win.selectedID)
        XCTAssertTrue(app.win.showsOverview, "还剩一个标签页")
        app.win.closeAllTabs()
        try await waitUntil("一个都没有了就回到起始页") { !app.win.showsOverview }
    }

    // MARK: - 关标签页

    /// 只看换了标签页的那一刻带着什么动画。
    private struct ClosingProbe: View {
        let win: WindowModel
        let record: (Animation?) -> Void
        var body: some View {
            let tabs = win.tabs.map(\.id)
            Text(tabs.description).transaction(value: tabs) { record($0.animation) }
        }
    }

    /// 没存的字要先存盘，存好才拿掉那一页，那时已经出了按钮的动作：照样带着动画，总览里和页面上各是各的。一次关掉几个也一样。
    /// 总览里一个都不剩时，起始页在原处换上再放大，旧的不能边缩边淡叠在上面。
    func testClosingTabsAnimatesEvenAfterSaving() async throws {
        let app = launch(try makeEnvironment()), win = app.win
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene), window = UIWindow(windowScene: scene)
        var animations: [Animation?] = []
        window.rootViewController = UIHostingController(rootView: ClosingProbe(win: win) { animations.append($0) })
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func check(
            _ name: String, inOverview: Bool, isDirty: Bool, isLast: Bool = false, expected: Animation?, line: UInt = #line, _ close: (UUID) -> Void
        ) async throws {
            let doc = try await app.store.createDocument(in: folder, named: name), other = try await app.store.createDocument(in: folder, named: name + "旁边")
            if !isLast { win.openFile(other, inNewTab: true) }
            win.openFile(doc, inNewTab: !isLast)
            let session = try await loadedSession(doc, in: win), before = win.tabs.map(\.id)
            if isDirty { session.applyExternalBatchReplacement("改过还没存") }
            if inOverview { win.openTabOverview() }
            try await Task.sleep(for: .milliseconds(100))
            animations = []
            close(win.selectedID)
            if isDirty { XCTAssertEqual(win.tabs.map(\.id), before, "\(name)：先存盘", line: line) }
            try await waitUntil("\(name)：拿掉") { win.tabs.map(\.id) != before && !animations.isEmpty }
            XCTAssertEqual(animations, [expected], name, line: line)
            win.closeTabOverview()
        }
        let onPage = Animation.snappy(duration: 0.22)
        try await check("总览里关存过的", inOverview: true, isDirty: false, expected: .overviewClose) { win.closeTab($0) }
        try await check("总览里关没存的", inOverview: true, isDirty: true, expected: .overviewClose) { win.closeTab($0) }
        try await check("总览里关掉别的", inOverview: true, isDirty: false, expected: .overviewClose) { win.closeOtherTabs(except: $0) }
        try await check("页面上关没存的", inOverview: false, isDirty: true, expected: onPage) { win.closeTab($0) }
        try await check("总览里全关掉", inOverview: true, isDirty: true, expected: nil) { _ in win.closeAllTabs() }
        try await check("总览里从菜单全关掉", inOverview: true, isDirty: false, expected: nil) { _ in withAnimation { win.closeAllTabs() } }
        try await check("总览里关最后一个", inOverview: true, isDirty: false, isLast: true, expected: nil) { win.closeTab($0) }
        try await check("页面上关最后一个", inOverview: false, isDirty: true, isLast: true, expected: onPage) { win.closeTab($0) }
    }

    /// 宽屏上关到一个不剩，标签条也跟着收走。它自己的那条动画不能带到总览里：旧卡片当场就没了，不边缩边淡叠在放大的页面上。
    func testTheTabStripDoesNotAnimateTheOverview() async throws {
        let app = try await launchInAWindow(tabs: 2, shape: .unfoldedSideways)
        app.win.openTabOverview()
        try await waitUntil("总览开好") { app.win.overview.isLanded }
        // 看选中的第二张卡片的右半边，那里只有它的蓝框是蓝的
        let card = try XCTUnwrap(app.win.overview.cardFrame), half = CGRect(x: card.midX, y: card.minY, width: card.width / 2, height: card.height)
        func blue() -> Int { app.window.countPoints(in: half) { $0 < 120 && $1 < 170 && $2 > 200 } }
        let before = blue()
        XCTAssertGreaterThan(before, 100, "看得到蓝框")
        app.win.closeAllTabs()
        var seen: [Int] = []
        for _ in 0..<24 {
            seen.append(blue())
            try await Task.sleep(for: .milliseconds(15))
        }
        // 放大着的页面经过时可能带进来几个点
        XCTAssertLessThan(seen[23], 20, "卡片还在")
        XCTAssertEqual(seen.filter { $0 != before && $0 > before / 10 }, [], "蓝框一点点没的，原来有\(before)")
    }

    /// 长按「✓」和标签页按钮，写明要关掉几个；只剩一个起始页就没有可关的，只剩设置还能关。
    func testClosingAllSaysHowMany() async throws {
        let app = launch(try makeEnvironment())
        XCTAssertFalse(app.win.hasClosableTab)
        app.win.presentSettings()
        app.win.closeOtherTabs(except: app.win.selectedID)
        XCTAssertEqual(app.win.tabs.map(\.currentPage), [.settings(.main)])
        XCTAssertTrue(app.win.hasClosableTab)
        app.win.closeCurrentTab()
        XCTAssertEqual(app.win.tabs.map(\.currentPage), [.startPage])
        app.win.openFile(try await app.store.createDocument(in: folder, named: "甲"))
        XCTAssertTrue(app.win.hasClosableTab)
        XCTAssertEqual(app.win.closeAllTabsTitle, "关闭标签页")
        app.win.newTab()
        app.win.newTab()
        XCTAssertEqual(app.win.closeAllTabsTitle, "关闭所有3个标签页")
        app.win.closeAllTabs()
        try await waitUntil("都关了") { app.win.tabs.count == 1 }
        XCTAssertFalse(app.win.hasClosableTab)
    }

    // MARK: - 卡片上的画面

    /// 标签页换了页，原来的画面不是它的；换回来又是。
    func testThumbnailBelongsToThePageItWasTakenOf() {
        let app = launchInMemory()
        var tab = BrowserTab(page: .document("笔记/甲.md"))
        app.win.tabs = [tab]
        app.win.setThumbnail(TabThumbnail(image: picture(), page: .document("笔记/甲.md")), for: tab.id)
        XCTAssertNotNil(app.win.thumbnail(of: tab, isDark: false))
        tab.navigate(to: .document("笔记/乙.md"), display: .edit)
        XCTAssertNil(app.win.thumbnail(of: tab, isDark: false))
        var history = tab.history
        XCTAssertTrue(history.goBack())
        tab.history = history
        XCTAssertNotNil(app.win.thumbnail(of: tab, isDark: false))
    }

    /// 换过深浅色：打开着的有字可画，不拿颜色不对的画面；刚重开 App、还没打开过的，有画面总比空卡片强。起始页一直有替身可画。
    func testThumbnailOfTheOtherAppearanceIsOnlyALastResort() async throws {
        let app = launch(try makeEnvironment())
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        let page = BrowserTab(page: .document(doc)), start = BrowserTab()
        app.win.tabs = [page, start]
        app.win.selectedID = start.id
        for tab in [page, start] {
            app.win.setThumbnail(TabThumbnail(image: picture(), page: tab.currentPage, isDark: true), for: tab.id)
        }
        XCTAssertNotNil(app.win.thumbnail(of: page, isDark: true))
        XCTAssertNotNil(app.win.thumbnail(of: page, isDark: false), "还没打开过")
        XCTAssertNil(app.win.thumbnail(of: start, isDark: false))
        let session = try XCTUnwrap(app.win.documentSession(for: doc, tabID: page.id))
        try await waitUntil("读出来") { session.isLoaded }
        XCTAssertNil(app.win.thumbnail(of: page, isDark: false), "有字可画")
        XCTAssertNotNil(app.win.thumbnail(of: page, isDark: true))
    }

    /// 缩略图盖到页面画好为止；没有这一页的画面可盖时不等。打不开的，屏幕上的说明就是画面。
    func testPageCountsAsDrawnOnceItsTextIsThere() async throws {
        let app = launch(try makeEnvironment())
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        XCTAssertTrue(app.win.isCurrentPageDrawn, "起始页一直在")
        app.win.openFile(doc)
        let session = try XCTUnwrap(app.win.documentSession(for: doc))
        XCTAssertFalse(session.isLoaded)
        XCTAssertFalse(app.win.isCurrentPageDrawn, "还在读盘")
        XCTAssertTrue(app.win.canUncoverPage, "没有画面可盖")
        app.win.setThumbnail(TabThumbnail(image: picture(), page: .document(doc)), for: app.win.selectedID)
        XCTAssertFalse(app.win.canUncoverPage)
        try await waitUntil("读出来") { session.isLoaded }
        XCTAssertTrue(app.win.isCurrentPageDrawn)

        // 有预览的等网页画好这一篇，别的网页报的、画的别的文稿都不算
        app.win.tabs[0].display = .preview
        let web = NSObject(), oldWeb = NSObject(), other = NSObject()
        XCTAssertFalse(app.win.isCurrentPageDrawn)
        app.win.screen.previewRendered(ObjectIdentifier(other), in: ObjectIdentifier(web))
        XCTAssertFalse(app.win.isCurrentPageDrawn, "还是上一篇")
        app.win.screen.previewRendered(ObjectIdentifier(session), in: ObjectIdentifier(web))
        XCTAssertTrue(app.win.isCurrentPageDrawn)
        app.win.screen.previewRendered(nil, in: ObjectIdentifier(oldWeb))
        XCTAssertTrue(app.win.isCurrentPageDrawn, "退场的那个网页拆掉，不作废新的这个画好的")
        app.win.screen.previewRendered(nil, in: ObjectIdentifier(web))
        XCTAssertFalse(app.win.isCurrentPageDrawn)
        XCTAssertFalse(app.win.canUncoverPage, "网页没了，正在重新载入")

        // 预览停下了，只剩横幅：不等它画好，不然回来隔着旧画面点不动；也不拍，网页是空的
        app.win.screen.previewStopped(ObjectIdentifier(other))
        XCTAssertFalse(app.win.canUncoverPage, "停下的是别的文稿")
        app.win.screen.previewStopped(ObjectIdentifier(session))
        XCTAssertTrue(app.win.canUncoverPage)
        XCTAssertTrue(app.win.isCurrentPageFinished)
        XCTAssertFalse(app.win.isCurrentPageDrawn)
        app.win.tabs[0].display = .edit
        XCTAssertTrue(app.win.isCurrentPageDrawn)
    }

    // MARK: - 重开 App 以后画面还在

    func testReopenedAppShowsStoredThumbnails() async throws {
        let env = try makeEnvironment()
        let first = launch(env)
        let docA = try await first.store.createDocument(in: folder, named: "甲"), docB = try await first.store.createDocument(in: folder, named: "乙")
        first.win.openFile(docA)
        first.win.openFile(docB, inNewTab: true)
        first.win.newTab()
        let tabs = first.win.tabs
        for (tab, color) in zip(tabs, [UIColor.red, .blue, .green]) {
            first.win.setThumbnail(TabThumbnail(image: picture(color), page: tab.currentPage, isDark: color == .blue), for: tab.id)
        }
        try await stored(in: env, 2)
        let written = try modificationDates(in: env)

        let second = launch(env)
        XCTAssertTrue(second.win.tabSnapshots.isEmpty, "打开总览才去取")
        second.win.openTabOverview()
        try await waitUntil("取回来") { second.win.tabSnapshots.count == 2 }
        XCTAssertEqual(try average(second.win.thumbnail(of: tabs[0], isDark: false)), .init(red: 255, green: 0, blue: 0))
        XCTAssertEqual(try average(second.win.thumbnail(of: tabs[1], isDark: true)), .init(red: 0, green: 0, blue: 255))
        XCTAssertNil(second.win.tabSnapshots[tabs[2].id], "起始页的内容老在变，不存")
        // 取回来的不再存一遍：编一次就糊一点。后台按先后做，甲重存完时，排在它前面的都做完了
        second.win.setThumbnail(TabThumbnail(image: picture(.black), page: tabs[0].currentPage), for: tabs[0].id)
        try await waitUntil("甲重新存了") { (try? self.modificationDates(in: env))?[tabs[0].id] != written[tabs[0].id] }
        XCTAssertEqual(try modificationDates(in: env)[tabs[1].id], written[tabs[1].id])
    }

    /// 内存吃紧时只放掉内存里的，下次打开总览再从磁盘取回来。
    func testMemoryWarningKeepsTheStoredThumbnails() async throws {
        let env = try makeEnvironment(), app = launch(env)
        let tabs = try await openTwoDocuments(in: app)
        for tab in tabs { app.win.setThumbnail(TabThumbnail(image: picture(), page: tab.currentPage), for: tab.id) }
        try await stored(in: env, 2)
        app.shared.handleMemoryWarning()
        XCTAssertTrue(app.win.tabSnapshots.isEmpty)
        app.win.openTabOverview()
        try await waitUntil("取回来") { app.win.tabSnapshots.count == 2 }
        try await stored(in: env, 2)
    }

    /// 改「外观」不清画面，它们记着自己是深是浅；改「纯黑背景」只作废打开着的文稿的深色画面，没打开过的没有字可画，留着。
    func testAppearanceSettingsKeepThumbnailsThatAreStillUseful() async throws {
        let env = try makeEnvironment(), app = launch(env)
        let tabs = try await openTwoDocuments(in: app)
        let session = try XCTUnwrap(app.win.documentSession(for: XCTUnwrap(tabs[0].documentPath), tabID: tabs[0].id))
        try await waitUntil("甲读出来") { session.isLoaded }
        for tab in tabs { app.win.setThumbnail(TabThumbnail(image: picture(), page: tab.currentPage, isDark: true), for: tab.id) }
        try await stored(in: env, 2)
        app.win.editorPreferences.theme = app.win.editorPreferences.theme == .dark ? .light : .dark
        XCTAssertEqual(app.win.tabSnapshots.count, 2)
        app.win.editorPreferences.usesOLEDBlack.toggle()
        XCTAssertEqual(Set(app.win.tabSnapshots.keys), [tabs[1].id])
        try await stored(in: env, 1)
    }

    /// 刚重开 App、还没打开过总览就给文件夹改名：画面还只在磁盘上，也要跟着换名，不能当成换了页清掉。
    func testRenamingBeforeTheFirstOverviewKeepsThumbnails() async throws {
        let env = try makeEnvironment(), first = launch(env)
        let tabs = try await openTwoDocuments(in: first)
        for tab in tabs { first.win.setThumbnail(TabThumbnail(image: picture(.blue), page: tab.currentPage), for: tab.id) }
        try await stored(in: env, 2)

        let second = launch(env)
        second.shared.publishInternalRewrites([folder: "换了名字的文件夹"])
        XCTAssertEqual(second.win.tabs.compactMap(\.documentPath).filter { $0.isDescendant(of: "换了名字的文件夹") }.count, 2)
        second.win.openTabOverview()
        try await waitUntil("两张都取得回来") { second.win.tabSnapshots.count == 2 }
        XCTAssertEqual(try average(second.win.thumbnail(of: second.win.tabs[0], isDark: false)), .init(red: 0, green: 0, blue: 255))
    }

    /// 别的设备把名字换成另一种 Unicode 写法（看着一样）：磁盘上的文件名按字节算，也要跟着换。
    func testRespellingTheNameKeepsThumbnails() async throws {
        let env = try makeEnvironment(), first = launch(env)
        let composed = try await first.store.createDocument(in: folder, named: "caf\u{E9}")
        let decomposed = composed.container.appending(composed.name.decomposedStringWithCanonicalMapping)
        XCTAssertFalse(composed.isSpelledLike(decomposed))
        first.win.openFile(composed)
        first.win.setThumbnail(TabThumbnail(image: picture(.blue), page: first.win.currentPage), for: first.win.selectedID)
        try await stored(in: env, 1)

        let second = launch(env)
        second.win.rewriteWindowReferences(using: [composed: decomposed])
        XCTAssertEqual(second.win.currentDocument?.isSpelledLike(decomposed), true)
        second.win.openTabOverview()
        try await waitUntil("取得回来") { second.win.tabSnapshots.count == 1 }
    }

    /// 在「文件」App 里删掉的文稿：没打开过的，页面已经是「找不到文稿」，卡片不能还摆着它的内容。打开着的内容还在，画面留着。
    func testDeletingOutsideTheAppDropsThumbnailsOfUnopenedDocuments() async throws {
        let env = try makeEnvironment(), app = launch(env)
        let tabs = try await openTwoDocuments(in: app)
        let session = try XCTUnwrap(app.win.documentSession(for: XCTUnwrap(tabs[0].documentPath), tabID: tabs[0].id))
        try await waitUntil("甲读出来") { session.isLoaded }
        for tab in tabs { app.win.setThumbnail(TabThumbnail(image: picture(), page: tab.currentPage), for: tab.id) }
        try await stored(in: env, 2)
        for tab in tabs { try FileManager.default.removeItem(at: XCTUnwrap(app.store.url(for: XCTUnwrap(tab.documentPath)))) }
        app.store.requestRescan()
        try await waitUntil("乙的作废") { app.win.tabSnapshots[tabs[1].id] == nil }
        XCTAssertNotNil(app.win.tabSnapshots[tabs[0].id])
        try await stored(in: env, 1)
    }

    /// 顶上有横幅时页面整个往下让了一截，缩略图上也空着同样高的一截底色。贴着顶放的话，进出总览时字会上下跳。
    func testThumbnailKeepsItsPlaceUnderABanner() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // 蓝的是底色，正文从 160 开始
        let whole = CGRect(x: 0, y: 0, width: 60, height: 240)
        let shot = PageShot(image: UIGraphicsImageRenderer(size: whole.size, format: format).image {
            UIColor.blue.setFill()
            $0.fill(whole)
            UIColor.red.setFill()
            $0.fill(CGRect(x: 0, y: 160, width: 60, height: 80))
        }, frame: whole)
        func thumbnail(from top: CGFloat) -> UIImage {
            TabContentSnapshotter.thumbnail(of: shot, page: .startPage, in: CGRect(x: 0, y: top, width: 60, height: 240 - top)).image
        }
        XCTAssertEqual(thumbnail(from: 160).size, CGSize(width: 60, height: 80), "没有横幅")
        let shifted = thumbnail(from: 100)
        XCTAssertEqual(shifted.size, CGSize(width: 60, height: 140))
        for (y, color) in [(0, RGB(red: 0, green: 0, blue: 255)), (60, RGB(red: 255, green: 0, blue: 0))] {
            let part = try XCTUnwrap(shifted.cgImage?.cropping(to: CGRect(x: 0, y: y, width: 60, height: 60)))
            XCTAssertEqual(try average(TabThumbnail(image: UIImage(cgImage: part), page: .startPage)), color)
        }
    }

    /// 并排时少了哪一半都不要：App 退到后台，网页已经不画了，只剩编辑区的半张不能盖掉原来完整的。
    /// 选了并排、放不下时（竖屏手机），看得见的只有预览，照样拍得到。
    func testSideBySideNeedsBothHalves() async throws {
        let app = try await launchInAWindow(tabs: 1)
        app.win.tabs[0].display = .split
        for landscape in [false, true] {
            turn(app.window, landscape: landscape)
            try await waitUntil("画好") { app.win.usesSidebarLayout == landscape && app.win.isCurrentPageDrawn }
            try await waitUntil(landscape ? "横屏拍到两边" : "竖屏拍到预览") {
                app.win.setThumbnail(nil, for: app.win.selectedID)
                app.win.captureCurrentTabSnapshot()
                return app.win.tabSnapshots[app.win.selectedID] != nil
            }
        }
        // 先是全倍率的，后台缩小了再换
        try await waitUntil("缩小") { app.win.tabSnapshots[app.win.selectedID]?.image.scale == app.window.traitCollection.displayScale / 2 }
        let whole = try XCTUnwrap(app.win.tabSnapshots[app.win.selectedID]).image
        app.win.existingSession(for: app.win.currentTab)?.setPreviewView({ nil }, for: app.win.windowID)
        app.win.captureCurrentTabSnapshot()
        XCTAssertIdentical(app.win.tabSnapshots[app.win.selectedID]?.image, whole)
    }

    /// 系统说没画全的不要：App 退到后台时网页已经不画了，拍到的是一片黑，不能盖掉原来那张。
    func testIncompleteCapturesAreDropped() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene), view = UIView(frame: window.bounds)
        view.backgroundColor = .red
        window.addSubview(view)
        let layout = PageLayout(whole: window.bounds, visible: window.bounds, content: window.bounds)
        XCTAssertNil(TabContentSnapshotter.shoot([view], in: layout), "窗口从来没有显示过")
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let shot = try XCTUnwrap(TabContentSnapshotter.shoot([view], in: layout))
        XCTAssertEqual(shot.frame, window.bounds)
        XCTAssertEqual(try average(TabThumbnail(image: shot.image, page: .startPage)), .init(red: 255, green: 0, blue: 0))
    }

    /// 拍下来的先在后台缩小了再存。这期间标签页关掉了就不存，不然关掉以后磁盘上还留着它的画面；没关的照常存。
    func testThumbnailTakenJustBeforeClosingIsNotStored() async throws {
        let app = try await launchInAWindow(tabs: 2), win = app.win
        let disk = try XCTUnwrap(app.shared.thumbnailDisk), closing = win.currentTab
        win.captureCurrentTabSnapshot()
        XCTAssertNotNil(win.tabSnapshots[closing.id])
        // 一口气关掉，赶在缩小之前
        win.tabs.removeAll { $0.id == closing.id }
        win.selectedID = win.tabs[0].id
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            let stored = await disk.load([closing.id: closing.currentPage])
            XCTAssertTrue(stored.isEmpty, "关掉以后又存了一张")
        }
        let kept = await disk.load(win.documentsByTab)
        XCTAssertEqual(Set(kept.keys), Set(win.tabs.map(\.id)))
    }

    /// 关掉标签页、文稿改名、换页，磁盘上的都跟着；第二个窗口的不存，主窗口关掉以后由它接手。
    func testStoredThumbnailsFollowTheTabs() async throws {
        let env = try makeEnvironment()
        let app = launch(env)
        let docs = try await [
            app.store.createDocument(in: folder, named: "甲"), app.store.createDocument(in: folder, named: "乙"),
            app.store.createDocument(in: folder, named: "丙"),
        ]
        let tabs = [BrowserTab(page: .document(docs[0])), BrowserTab(page: .splitPreview(docs[1])), BrowserTab(page: .preview(docs[2]))]
        app.win.tabs = tabs
        app.win.selectedID = tabs[0].id
        for tab in tabs { app.win.setThumbnail(TabThumbnail(image: picture(), page: tab.currentPage), for: tab.id) }
        try await stored(in: env, 3)

        app.win.closeTab(tabs[2].id)
        try await stored(in: env, 2)
        app.shared.publishInternalRewrites([docs[1]: "\(folder)/换了名字.md"])
        app.win.duplicateTab(tabs[1].id)
        try await stored(in: env, 3)

        // 别的窗口的标签页重开 App 时不恢复，不存
        let other = WindowModel(shared: app.shared, isPrimaryWindow: false)
        other.tabs = [BrowserTab(page: .document(docs[0]))]
        other.selectedID = other.tabs[0].id
        other.setThumbnail(TabThumbnail(image: picture(.blue), page: other.currentPage), for: other.selectedID)
        // 后台按先后做，这一次取完，排在前面的都存完了
        _ = await app.shared.thumbnailDisk?.load([:])
        try await stored(in: env, 3)

        let renamed = try XCTUnwrap(app.win.tabs.first { $0.id == tabs[1].id })
        XCTAssertEqual(renamed.currentPage, .splitPreview("\(folder)/换了名字.md"))
        let found = await TabThumbnailDisk(folder: env.thumbnails).load(app.win.documentsByTab)
        XCTAssertEqual(found.mapValues(\.page), app.win.documentsByTab, "改了名的、复制出来的都认得回来")

        app.shared.unregisterWindow(app.win.windowID)
        XCTAssertTrue(other.isPrimaryTabPersistence)
        // 旧的三张一张张删完才存新的，删到一半也正好剩一张：等排着的都做完再数
        _ = await app.shared.thumbnailDisk?.load([:])
        try await stored(in: env, 1)
        let taken = await TabThumbnailDisk(folder: env.thumbnails).load(other.documentsByTab)
        XCTAssertEqual(try average(taken[other.selectedID]), .init(red: 0, green: 0, blue: 255))
    }

    /// 没开 App 的时候换了 Apple 账号：旧账号的标签页清成了起始页，它们的画面启动时就从磁盘上删掉。
    func testThumbnailsOfScrubbedTabsAreDeletedAtLaunch() async throws {
        let env = try makeEnvironment()
        let first = launch(env)
        let local = try await first.store.createDocument(in: folder, named: "甲")
        first.win.tabs = [BrowserTab(page: .document("iCloud://随笔/旧账号.md")), BrowserTab(page: .document(local))]
        first.win.selectedID = first.win.tabs[1].id
        for tab in first.win.tabs { first.win.setThumbnail(TabThumbnail(image: picture(), page: tab.currentPage), for: tab.id) }
        try await stored(in: env, 2)
        WindowModel.scrubPersistedICloudTabs(in: env.defaults)
        let second = launch(env)
        try await stored(in: env, 1)
        // 还没打开过总览、画面还在磁盘上时关掉标签页，也当场删
        second.win.closeTab(second.win.selectedID)
        try await stored(in: env, 0)
    }

    // MARK: - 进出走到哪一步

    /// 不挂视图，自己替画面报走到哪儿了。这几个标签页的卡片都排好了，第一个是当前标签页。
    private func overview(of tabs: UUID...) -> OverviewTransition {
        let overview = OverviewTransition()
        overview.heroID = tabs[0]
        layOutCards(of: tabs, in: overview)
        return overview
    }

    private func layOutCards(of tabs: [UUID], in overview: OverviewTransition) {
        overview.cards.gridMoved(to: CGPoint(x: 16, y: 100))
        for (index, tab) in tabs.enumerated() { overview.cards.moved(tab, to: CGRect(x: 194 * CGFloat(index), y: 0, width: 180, height: 240)) }
    }

    /// 页面真走到头才收尾。要去哪儿的值一开始动就已经是终点，盖着的缩略图又先撤完，按这两样收会把最后一截跳过去。
    func testOverviewIsRemovedOnlyAfterThePageComesToRest() async throws {
        let card = UUID(), overview = overview(of: card)
        overview.follow(isOpen: true, isPageDrawn: true)
        let flight = overview.flight(of: card)
        try await waitUntil("开始缩") { flight.progress == 1 }
        overview.moved(flight, to: .init(progress: 0.99))
        XCTAssertTrue(overview.isMounted)
        XCTAssertFalse(overview.isLanded, "还在路上")
        overview.moved(flight, to: .init(progress: 1))
        XCTAssertTrue(overview.isLanded)

        overview.follow(isOpen: false, isPageDrawn: true)
        XCTAssertFalse(overview.isLanded, "网格里那一张马上让出来")
        try await waitUntil("开始放大") { flight.progress == 0 && flight.cover == 0 }
        overview.moved(flight, to: .init(progress: 0.01, cover: 0))
        XCTAssertTrue(overview.isMounted, "页面还在路上，总览不能拿掉")
        overview.moved(flight, to: .init(progress: 0, landingScale: 0.99, cover: 0))
        XCTAssertTrue(overview.isMounted, "点开又马上点回去时页面不动，手指还按着「✓」，不能当场拿掉")
        overview.moved(flight, to: .page)
        XCTAssertFalse(overview.isMounted)
        XCTAssertNil(overview.cardFrame, "下次打开重新等卡片排出来")
    }

    /// 网页画得慢：缩略图一直盖着，页面早就停好了总览也不拿掉。
    func testThumbnailStaysUntilThePageIsDrawn() async throws {
        let card = UUID(), overview = overview(of: card)
        overview.follow(isOpen: true, isPageDrawn: true)
        let flight = overview.flight(of: card)
        try await waitUntil("缩略图盖上") { flight.cover == 1 }
        overview.moved(flight, to: .init())
        overview.follow(isOpen: false, isPageDrawn: false)
        try await waitUntil("开始放大") { flight.progress == 0 }
        overview.moved(flight, to: .init(progress: 0))
        XCTAssertEqual(flight.cover, 1)
        XCTAssertTrue(overview.isMounted)
        overview.isPageDrawn = true
        XCTAssertEqual(flight.cover, 0, "画好就撤")
        XCTAssertTrue(overview.isMounted, "还没淡完")
        overview.moved(flight, to: .page)
        XCTAssertFalse(overview.isMounted)
    }

    /// 网页一直画不出来（出错、崩溃）：盖够了就撤，总览照样拿得掉。
    func testThumbnailIsNotKeptForever() async throws {
        let card = UUID(), overview = overview(of: card)
        overview.longestCover = .milliseconds(400)
        overview.follow(isOpen: true, isPageDrawn: true)
        let flight = overview.flight(of: card)
        try await waitUntil("缩略图盖上") { flight.cover == 1 }
        overview.moved(flight, to: .init())
        overview.follow(isOpen: false, isPageDrawn: false)
        try await waitUntil("开始放大") { flight.progress == 0 }
        overview.moved(flight, to: .init(progress: 0))
        XCTAssertTrue(overview.isCovered)
        try await waitUntil("到时候就撤") { !overview.isCovered }
        XCTAssertFalse(overview.isPageDrawn)
        overview.moved(flight, to: .page)
        XCTAssertFalse(overview.isMounted)
    }

    /// 排不出卡片时原地淡入淡出。半路掉头不换画法，换了整页会突然变成一张小卡片。
    func testDrawingStyleIsKeptWhenTurningBackHalfway() async throws {
        let card = UUID(), overview = OverviewTransition()
        overview.heroID = card
        overview.follow(isOpen: true, isPageDrawn: true)
        let flight = overview.flight(of: card)
        try await waitUntil("开始淡出") { flight.progress == 1 }
        XCTAssertTrue(overview.isFading, "没有卡片可去")
        overview.moved(flight, to: .init(progress: 0.5))
        layOutCards(of: [card], in: overview)
        overview.follow(isOpen: false, isPageDrawn: true)
        try await waitUntil("掉头") { flight.progress == 0 }
        XCTAssertTrue(overview.isFading, "还在路上")
        overview.moved(flight, to: .page)
        XCTAssertFalse(overview.isMounted)
        layOutCards(of: [card], in: overview)
        overview.follow(isOpen: true, isPageDrawn: true)
        try await waitUntil("重新打开") { overview.flight(of: card).progress == 1 }
        XCTAssertFalse(overview.isFading, "停好了再打开，照此刻有没有卡片重新定")
    }

    /// 缩到一半点了另一张卡片：旧的接着飞回去，新的同时从自己的卡片里出来，谁也不从半空开始。
    func testEachPageFliesOnItsOwn() async throws {
        let old = UUID(), new = UUID(), overview = overview(of: old, new)
        overview.follow(isOpen: true, isPageDrawn: true)
        let leaving = overview.flight(of: old), coming = overview.flight(of: new)
        try await waitUntil("开始缩") { leaving.progress == 1 }
        overview.moved(leaving, to: .init(progress: 0.4))
        overview.heroID = new
        overview.follow(isOpen: false, isPageDrawn: true)
        try await waitUntil("新的出来") { coming.progress == 0 }
        XCTAssertEqual(leaving.progress, 1, "旧的接着往回落")
        XCTAssertEqual(overview.page.progress, 1, "活的页面换到新的那一张上，从它的卡片里开始")
        XCTAssertTrue(overview.isAway(old), "还没落回去，网格里它那一格空着")
        overview.moved(leaving, to: .init())
        XCTAssertFalse(overview.isAway(old))
        XCTAssertTrue(overview.isAway(new))
        overview.moved(coming, to: .page)
        XCTAssertFalse(overview.isMounted)
    }

    /// 不管怎么连着点：打开、收起、点别的卡片、用快捷键换页、关掉飞着的那一张，也不管点在哪一步，最后都停在该停的地方。
    /// 总览开着，全在自己的卡片里；收起了，当前标签页铺满，总览拿掉。
    func testEveryPageEndsUpWhereItBelongs() async throws {
        for seed in 0..<60 {
            var random = SplitMix(state: UInt64(seed))
            var tabs = [UUID(), UUID(), UUID(), UUID()], isOpen = false, steps: [String] = []
            let overview = OverviewTransition()
            overview.heroID = tabs[0]
            layOutCards(of: tabs, in: overview)

            /// 画面往要去的地方走一截，报一次。只有正在动的才报，和真的一样
            func fly(toTheEnd: Bool) {
                for flight in tabs.shuffled(using: &random).map(overview.flight(of:)) {
                    func next(_ now: CGFloat, _ end: CGFloat) -> CGFloat {
                        toTheEnd || abs(end - now) < 0.1 ? end : now + (end - now) * .random(in: 0...1, using: &random)
                    }
                    let shown = flight.shown, moved = OverviewFlight.Shown(
                        progress: next(shown.progress, flight.progress), landingScale: next(shown.landingScale, flight.landingScale),
                        cover: next(shown.cover, flight.cover)
                    )
                    if overview.isMounted, moved != shown { overview.moved(flight, to: moved) }
                }
            }

            for _ in 0..<14 {
                switch Int.random(in: 0..<5, using: &random) {
                case 0, 1:
                    isOpen.toggle()
                    steps.append(isOpen ? "打开" : "收起")
                    overview.follow(isOpen: isOpen, isPageDrawn: true)
                    // 收好时忘掉了卡片的位置，重新打开会再排出来
                    layOutCards(of: tabs, in: overview)
                case 2:
                    let index = Int.random(in: 0..<tabs.count, using: &random)
                    steps.append("换到\(index)")
                    overview.heroID = tabs[index]
                case 3 where tabs.count > 2:
                    steps.append("关掉当前页")
                    tabs.removeAll { $0 == overview.heroID }
                    overview.heroID = tabs[0]
                    overview.keep(Set(tabs))
                default: break
                }
                if Bool.random(using: &random) { try await Task.sleep(for: .milliseconds(1)) }
                if Bool.random(using: &random) { steps.append("走一截"); fly(toTheEnd: false) }
            }
            // 等最后一次开合动起来，再都走到头
            try await Task.sleep(for: .milliseconds(3))
            fly(toTheEnd: true)

            let story = "种子\(seed)：\(steps.joined(separator: "、"))"
            XCTAssertEqual(overview.isMounted, isOpen, story)
            XCTAssertEqual(overview.isLanded, isOpen, story)
            XCTAssertEqual(overview.page, isOpen ? .init() : .page, story)
            if isOpen { XCTAssertFalse(tabs.contains(where: overview.isAway), "有一格一直空着，\(story)") }
        }
    }

    // MARK: - 真窗口：转屏、改窗口尺寸

    /// 所有尺寸共用一棵视图树：手机转屏、窗口拉窄拉宽、折叠屏展开合上，编辑器的容器、预览的网页都还是原来那个，一个也不新建；
    /// 手机转屏时编辑区的宽度一步到位，不被界面自己的动画带着一帧帧地变。分栏就地换样式靠的事没有文档保证（`SplitStyle`），系统哪天变了，这里会报出来。
    func testTurningAndResizingKeepsThePage() async throws {
        let app = try await launchInAWindow(tabs: 2)
        app.win.tabs[app.win.currentIndex].display = .split
        try await waitUntil("预览画好") { app.win.isCurrentPageDrawn }
        let editor = try currentEditor(of: app)
        let container = try XCTUnwrap(editor.parent), web = try currentWeb(of: app)
        XCTAssertEqual(app.win.columnVisibility, .all)

        for (step, shape) in [Shape.landscape, .portrait, .unfolded, .portrait, .landscape, .unfolded, .landscape, .portrait].enumerated() {
            if step == 4 {
                // 这一次拉开着文件面板转：面板收回去带着动画，不能把整页也带上
                app.win.fileTreeDetent = .medium
                try await Task.sleep(for: .milliseconds(500))
            }
            var widths = [editor.textView.bounds.width]
            resize(app.window, to: shape)
            // 动画走完之前一直看着
            for _ in 0..<50 {
                try await Task.sleep(for: .milliseconds(15))
                if editor.textView.bounds.width != widths.last { widths.append(editor.textView.bounds.width) }
            }
            XCTAssertEqual(app.win.usesSidebarLayout, shape != .portrait, "\(shape)")
            XCTAssertIdentical(editor.parent, container, "\(shape)：编辑器换了容器")
            XCTAssertIdentical(container.view.window, app.window, "\(shape)")
            XCTAssertEqual(views(WKWebView.self, in: app.window), [web], "\(shape)：网页重建了")
            if shape != .unfolded { XCTAssertLessThan(widths.count, 4, "\(shape)：编辑区一帧帧地改宽度，\(widths)") }
            if shape == .portrait {
                let page = try XCTUnwrap(app.window.rootViewController?.view)
                XCTAssertEqual(views(UICollectionView.self, in: page), [], "文件列表在常驻面板里，收着的边栏里不能还有一份")
            }
        }
        XCTAssertEqual(app.win.columnVisibility, .all, "窄的时候系统把边栏收着，不能记成用户收的")
    }

    /// 只看编辑区，转屏、反复开关并排，都还停在刚才看的那一行。并排的开合带着动画，编辑区一帧帧地换宽，每一步都不能丢。
    func testTurningAndSplittingKeepsTheEditorsPlace() async throws {
        let app = try await launchInAWindow(tabs: 1, text: Self.wrappingText), editor = try currentEditor(of: app)
        let path = try XCTUnwrap(app.win.currentDocument)
        for line in [300, 150] {
            app.win.jumpToHeading(line: line, inDocument: path)
            let place = try await settledTopLine(of: editor)
            XCTAssertEqual(place, Double(line), accuracy: 1)
            for shape in [Shape.landscape, .portrait, .landscape, .unfolded, .unfoldedSideways, .portrait, .landscape] {
                let now = try await settledTopLine(of: editor) { self.resize(app.window, to: shape) }
                XCTAssertEqual(now, place, accuracy: 1, "\(shape)")
            }
            for round in 1...3 {
                for step in ["打开并排", "关掉并排"] {
                    let now = try await settledTopLine(of: editor) { app.win.tapPreview(allowsSplit: true) }
                    XCTAssertEqual(now, place, accuracy: 1, "第\(round)次\(step)")
                }
            }
            resize(app.window, to: .portrait)
        }
    }

    /// 划掉 App：先断开窗口、拆编辑器，「即将退出」再存一次。
    private func quit(_ app: App) {
        app.win.saveTabs()
        app.shared.unregisterWindow(app.win.windowID)
        app.shared.sessions.snapshotAllAndPersist()
        app.window.isHidden = true
        app.window.rootViewController = nil
    }

    /// 重开 App 以后还停在退出时看的那一行，编辑区、只看预览都是。
    func testLaunchingAgainGoesBackToThePlace() async throws {
        let env = try makeEnvironment()
        var app = try await launchInAWindow(tabs: 1, text: Self.wrappingText, in: env)
        let path = try XCTUnwrap(app.win.currentDocument)
        app.win.jumpToHeading(line: 300, inDocument: path)
        let editing = try await settledTopLine(of: try currentEditor(of: app))
        quit(app)

        app = try await launchInAWindow(tabs: 0, in: env)
        XCTAssertEqual(app.win.currentDocument, path)
        try await waitUntil("编辑区出来") { app.win.existingSession(for: app.win.currentTab)?.isLoaded == true }
        let reopened = try await settledTopLine(of: try currentEditor(of: app))
        XCTAssertEqual(reopened, editing, accuracy: 0.5)

        // 改成只看预览，滚到别处，再重开
        app.win.tabs[app.win.currentIndex].display = .preview
        try await waitUntil("预览画好") { app.win.isCurrentPageDrawn }
        app.win.jumpToHeading(line: 420, inDocument: path)
        _ = try await settledTopLine(of: try currentWeb(of: app))
        quit(app)

        app = try await launchInAWindow(tabs: 0, in: env)
        XCTAssertEqual(app.win.currentTab.display, .preview)
        try await waitUntil("预览画好") { app.win.isCurrentPageDrawn }
        let preview = try await settledTopLine(of: try currentWeb(of: app))
        XCTAssertEqual(preview, 420, accuracy: 1)
        let behind = try await settledTopLine(of: try currentEditor(of: app))
        XCTAssertEqual(behind, editing, accuracy: 0.5, "编辑区停的地方分开记")
    }

    /// 竖着退出、横着打开，也停在那一行。选了并排、窗口窄得只显示预览的，横着打开时变成并排，两边都从预览看着的那一行起。
    func testLaunchingAgainSidewaysGoesBackToThePlace() async throws {
        let env = try makeEnvironment()
        var app = try await launchInAWindow(tabs: 1, text: Self.wrappingText, in: env)
        let path = try XCTUnwrap(app.win.currentDocument)
        app.win.jumpToHeading(line: 300, inDocument: path)
        let editing = try await settledTopLine(of: try currentEditor(of: app))
        quit(app)

        app = try await launchInAWindow(tabs: 0, in: env, shape: .unfoldedSideways)
        let turned = try await settledTopLine(of: try currentEditor(of: app))
        XCTAssertEqual(turned, editing, accuracy: 1)
        quit(app)

        app = try await launchInAWindow(tabs: 0, in: env)
        app.win.tabs[app.win.currentIndex].display = .split
        try await waitUntil("预览画好") { app.win.isCurrentPageDrawn }
        app.win.jumpToHeading(line: 150, inDocument: path)
        session(of: app)?.setPreviewScrolledLine(420, for: app.win.windowID)
        quit(app)

        app = try await launchInAWindow(tabs: 0, in: env, shape: .unfoldedSideways)
        XCTAssertEqual(app.win.currentTab.display, .split)
        try await waitUntil("预览画好") { app.win.isCurrentPageDrawn }
        try await waitUntil("对过了") { self.session(of: app)?.previewScrolledLine(for: app.win.windowID) == nil }
        let preview = try await settledTopLine(of: try currentWeb(of: app))
        XCTAssertEqual(preview, 420, accuracy: 1, "预览")
        let editor = try await settledTopLine(of: try currentEditor(of: app))
        XCTAssertEqual(editor, 420, accuracy: 1, "编辑区")
    }

    /// 编辑区顶端是第几行，等宽度连着几次读数不变再读。`change` 会让它换宽，先等它换起来。
    private func settledTopLine(of editor: EditorViewController, after change: (() -> Void)? = nil) async throws -> Double {
        let view = editor.textView, before = view.bounds.width
        change?()
        try await waitUntil("编辑区排好") { view.window != nil && view.bounds.width > 0 && (change == nil || view.bounds.width != before) }
        var width = view.bounds.width, stableReads = 0
        let deadline = Date().addingTimeInterval(6)
        while stableReads < 3, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            stableReads = view.bounds.width == width ? stableReads + 1 : 0
            width = view.bounds.width
        }
        // 先排一次再读：没排过的视口照着要去的那一行答，不是真停着的地方
        view.textViewportLayoutControllerReceivedSetNeedsLayout(view.textLayoutManager!.textViewportLayoutController)
        view.layoutIfNeeded()
        return editor.currentTopLine
    }

    /// 600 行，每段占的行数随宽度变。
    private static let wrappingText = (1...300).map {
        "第\($0)段。" + String(repeating: "转屏以后换行会变，同一段在横屏、竖屏、并排时各占几行都不一样。", count: 3)
    }.joined(separator: "\n\n") + "\n"

    /// 换了宽度以后还停在刚才看的那一行。并排着转成竖屏只剩预览，再转回来，两边都还在；只看预览时从大纲跳过去、自己滚过去，再转屏也一样，
    /// iPad 转屏、开关边栏也一样。编辑区、网页都没有重建，停着的地方要自己对回去；藏在下面的编辑区停在别处，不能把预览带走。
    func testTurningKeepsTheReadingPosition() async throws {
        let app = try await launchInAWindow(tabs: 1, text: Self.wrappingText)
        let path = try XCTUnwrap(app.win.currentDocument), session = try XCTUnwrap(app.win.existingSession(for: app.win.currentTab))
        let editor = try currentEditor(of: app)
        func show(_ display: DocDisplay) { app.win.tabs[app.win.currentIndex].display = display }
        /// 停稳以后，看得见的那几边都在这一行
        func check(_ line: Double, _ what: String, editorToo: Bool = false, at place: UInt = #line) async throws {
            let preview = try await settledTopLine(of: try currentWeb(of: app))
            XCTAssertEqual(preview, line, accuracy: 1, "\(what)：预览", line: place)
            if editorToo { XCTAssertEqual(editor.currentTopLine, line, accuracy: 1, "\(what)：编辑区", line: place) }
        }

        resize(app.window, to: .landscape)
        show(.split)
        try await waitUntil("预览画好") { app.win.isCurrentPageDrawn }
        app.win.jumpToHeading(line: 300, inDocument: path)
        try await check(300, "横屏并排，跳过去", editorToo: true)
        resize(app.window, to: .portrait)
        try await check(300, "转成竖屏，只剩预览")
        XCTAssertNil(session.previewScrolledLine(for: app.win.windowID), "网页自己挪的，不能当成人滚的")
        resize(app.window, to: .landscape)
        try await check(300, "又转回横屏并排", editorToo: true)

        // 只看预览，藏着的编辑区还停在第 300 行
        resize(app.window, to: .portrait)
        try await check(300, "再转成竖屏")
        show(.preview)
        app.win.jumpToHeading(line: 120, inDocument: path)
        try await check(120, "竖屏从大纲跳过去")
        for shape in [Shape.landscape, .portrait] {
            resize(app.window, to: shape)
            try await check(120, "\(shape)")
            XCTAssertEqual(session.previewScrolledLine(for: app.win.windowID), 120, "\(shape)")
        }
        // 人滚了一段，再转成横屏并排：两边都接着刚才看的地方
        let web = try currentWeb(of: app)
        _ = try await web.callAsyncJavaScript(
            "document.documentElement.dataset.ignoreScrollUntil = '0'; window.scrollBy(0, 4000)", arguments: [:], in: nil, contentWorld: .page
        )
        let scrolled = try await settledTopLine(of: web)
        XCTAssertGreaterThan(scrolled, 130)
        show(.split)
        resize(app.window, to: .landscape)
        try await check(scrolled, "滚过一段再转成横屏并排", editorToo: true)

        // 只看预览，在一直放得下并排的尺寸之间换（iPad 转屏）、开关边栏：外壳不来对，网页自己守住
        show(.preview)
        resize(app.window, to: .unfolded)
        app.win.jumpToHeading(line: 300, inDocument: path)
        try await check(300, "展开以后跳过去")
        for shape in [Shape.unfoldedSideways, .unfolded] {
            resize(app.window, to: shape)
            try await check(300, "\(shape)")
        }
        for visibility in [NavigationSplitViewVisibility.detailOnly, .all] {
            app.win.persistSidebarVisibility(visibility)
            try await check(300, "边栏\(visibility == .all ? "打开" : "收起")")
        }
    }

    /// 在总览里转屏：还是同一个网格，卡片走到新的位置，底下的页面也没有重建。位置不对的话，点别的卡片时页面就从不相干的地方冒出来。
    func testTurningInsideTheOverviewMovesTheCards() async throws {
        let app = try await launchInAWindow(tabs: 4)
        let editor = try currentEditor(of: app), container = try XCTUnwrap(editor.parent)
        app.win.openTabOverview()
        try await waitUntil("总览开好") { app.win.overview.isLanded }
        for landscape in [true, false, true, false] {
            turn(app.window, landscape: landscape)
            // 手机竖屏 2 列、横屏 3 列，左右各留 16pt
            let columns = landscape ? 3 : 2
            try await waitUntilItStays(landscape ? "转成横屏，排成三列" : "转成竖屏，排成两列") {
                let insets = landscape ? app.window.safeAreaInsets : .zero
                let width = (app.window.bounds.width - insets.left - insets.right - 32 - 14 * CGFloat(columns - 1)) / CGFloat(columns)
                return app.win.usesSidebarLayout == landscape && app.win.tabs.enumerated().allSatisfy { index, tab in
                    guard let frame = app.win.overview.cards.frame(of: tab.id) else { return false }
                    return abs(frame.width - width) < 1 && abs(frame.minX - insets.left - 16 - CGFloat(index % columns) * (width + 14)) < 1
                }
            }
        }
        XCTAssertIdentical(editor.parent, container)
        app.win.closeTabOverview(selecting: app.win.tabs[1].id)
        try await waitUntil("回到页面") { !app.win.overview.isMounted }
        XCTAssertEqual(app.win.selectedID, app.win.tabs[1].id)
    }

    /// 在总览里转过去再转回来，回到页面以后横竖屏的顶栏都还和原来一样。顶栏在卡片里还是卡片外随宽窄变，总览开着时转屏它就搬一次家；
    /// 那时卡片要是还缩着，系统会记住那个比例，下次转成横屏，顶栏就照卡片的大小缩在角上。
    func testTurningInsideTheOverviewLeavesTheBarsAlone() async throws {
        let app = try await launchInAWindow(tabs: 2)
        /// 转好、停稳以后的顶栏
        func bar(landscape: Bool) async throws -> [UInt8] {
            turn(app.window, landscape: landscape)
            try await waitUntil("换了布局") { app.win.usesSidebarLayout == landscape }
            return try await settledPixels(of: app.window, in: CGRect(x: 0, y: 0, width: app.window.bounds.width, height: 110))
        }
        let sideways = try await bar(landscape: true), upright = try await bar(landscape: false)
        app.win.openTabOverview()
        try await waitUntil("总览开好") { app.win.overview.isLanded }
        for landscape in [true, false] { _ = try await bar(landscape: landscape) }
        app.win.closeTabOverview(selecting: app.win.selectedID)
        try await waitUntil("回到页面") { !app.win.overview.isMounted }
        let uprightAgain = try await bar(landscape: false), sidewaysAgain = try await bar(landscape: true)
        XCTAssertLessThan(changed(from: upright, to: uprightAgain), 0.002, "竖屏的顶栏变了样")
        XCTAssertLessThan(changed(from: sideways, to: sidewaysAgain), 0.002, "横屏的顶栏变了样")
    }

    /// 真的转屏，次序才和用户转手机时一样：页面还是原来那个，拍到的正好是新的内容区，从顶栏下面到屏幕底边。
    /// 内容区认错了，竖屏的卡片就只剩上半截。
    func testSnapshotAfterTurningCoversTheContentRegion() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        try XCTSkipIf(scene.traitCollection.userInterfaceIdiom == .pad, "iPad 转屏不换布局")
        addTeardownBlock { @MainActor in
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            try? await Task.sleep(for: .milliseconds(600))
        }
        // 横着开窗、第一次转成竖屏最容易错
        for _ in 0..<3 {
            try await rotate(scene, landscape: true)
            let app = try await launchInAWindow(tabs: 2, fillsScreen: true)
            let editor = try currentEditor(of: app), container = try XCTUnwrap(editor.parent)
            for landscape in [false, true, false] {
                try await rotate(scene, landscape: landscape)
                try await waitUntilItStays(landscape ? "转成横屏的内容区" : "转成竖屏的内容区") {
                    let screen = app.window.bounds, region = app.win.screen.layout.content
                    return (screen.width > screen.height) == landscape && app.win.usesSidebarLayout == landscape
                        && abs(region.width - screen.width) < 0.5 && abs(region.maxY - screen.maxY) < 0.5
                }
                XCTAssertIdentical(editor.parent, container)
                XCTAssertEqual(editor.view.bounds.width, app.window.bounds.width)
                let region = app.win.screen.layout.content
                app.win.setThumbnail(nil, for: app.win.selectedID)
                app.win.captureCurrentTabSnapshot()
                let shot = try XCTUnwrap(app.win.thumbnail(of: app.win.currentTab, isDark: app.window.traitCollection.userInterfaceStyle == .dark))
                XCTAssertEqual(shot.image.size.width / shot.image.size.height, region.width / region.height, accuracy: 0.01)
            }
            app.window.isHidden = true
        }
    }

    /// 「＋」「✓」是系统的玻璃按钮，多大靠系统的留白凑出来。留白变了，横屏、iPad 上就和边栏的「＋」（44pt）不一样大，
    /// 竖屏手机上的圆也不再和胶囊同心。
    func testRoundButtonsKeepTheirSize() throws {
        let app = launch(try makeEnvironment())
        let inCapsule = WindowModel.collapsedFileSheetHeight - 2 * OverviewButtonSize.bottomBarInset
        for (size, side) in [(OverviewButtonSize.topBar, 44), (.bottomBar, inCapsule)] {
            for (name, button) in [("＋", AnyView(OverviewNewTabButton(size: size))), ("✓", AnyView(OverviewDoneButton(size: size)))] {
                let fitted = UIHostingController(rootView: button.environment(app.win)).sizeThatFits(in: CGSize(width: 300, height: 300))
                XCTAssertEqual(fitted.width, side, accuracy: 0.5, "\(name)的宽，\(size)")
                XCTAssertEqual(fitted.height, side, accuracy: 0.5, "\(name)的高，\(size)")
            }
        }
    }

    /// 轻提示画在页面和总览上面，开着总览照样看得见，转过屏也一样。
    func testToastIsVisibleOverTheOverview() async throws {
        let app = try await launchInAWindow(tabs: 2)
        app.win.openTabOverview()
        try await waitUntil("总览开好") { app.win.overview.isLanded }
        for landscape in [false, true] {
            turn(app.window, landscape: landscape)
            try await waitUntil("换了布局") { app.win.usesSidebarLayout == landscape }
            // 提示在上半截居中
            let place = CGRect(x: app.window.bounds.midX - 60, y: 0, width: 120, height: min(360, app.window.bounds.height))
            let before = try await settledPixels(of: app.window, in: place)
            app.win.showToast("已保存到“斟酌笔记”")
            try await waitUntil(landscape ? "横屏看得见提示" : "竖屏看得见提示") {
                (try? changed(from: before, to: pixels(of: app.window, in: place))) ?? 0 > 0.02
            }
            try await waitUntil("提示收走") { app.win.toastMessage == nil }
            try await waitUntil("收走以后和原来一样") {
                (try? changed(from: before, to: pixels(of: app.window, in: place))) ?? 1 < 0.002
            }
        }
    }

    /// 轻提示紧贴着顶栏。页面上有提示卡片时排在它下面，不盖住字和按钮。横竖屏都一样。
    func testToastSitsRightBelowTheBarAndTheCards() async throws {
        let app = try await launchInAWindow(tabs: 1)
        let session = try XCTUnwrap(session(of: app)), editor = try currentEditor(of: app).textView
        for landscape in [false, true] {
            turn(app.window, landscape: landscape)
            try await waitUntil("换了布局") { app.win.usesSidebarLayout == landscape }
            // 先看有卡片的：头一回弹轻提示时，外壳也要知道卡片有多高
            for hasCard in [true, false] {
                session.hasExternalConflict = hasCard
                let column = CGRect(x: app.window.bounds.midX - 60, y: 0, width: 120, height: app.window.bounds.height)
                let before = try await settledPixels(of: app.window, in: column)
                let width = Int(column.width), place = "\(landscape ? "横屏" : "竖屏")，\(hasCard ? "有" : "没有")卡片"
                var rows: [Int] = [], last: [Int] = []
                app.win.showToast("无法写入原文件")
                try await waitUntil("\(place)，提示停稳") {
                    let after = (try? pixels(of: app.window, in: column)) ?? before
                    last = rows
                    rows = (0..<Int(column.height)).filter { row in
                        (row * width..<(row + 1) * width).contains { abs(Int(before[$0]) - Int(after[$0])) > 24 }
                    }
                    return !rows.isEmpty && rows == last
                }
                // 正文让到哪儿，顶栏和卡片就到哪儿。胶囊的边很淡，量到的是里面的字，比顶边低十来点
                let top = Int(editor.contentInset.top) + 6
                XCTAssertTrue((top...top + 18).contains(rows[0]), "\(place)：从\(rows[0])开始，应在\(top)")
                XCTAssertLessThan(rows[rows.count - 1], top + 60, place)
                try await waitUntil("提示收走") { app.win.toastMessage == nil }
            }
        }
        session.hasExternalConflict = false
    }

    /// 正在打字时用快捷键打开总览：打字时面板是收起来的，竖屏的「＋」「✓」在面板里，它得回来，不然总览退不出去。
    /// 哪怕这时有个标签页正在关、存盘一直不回来，面板被钉在收起的样子上。
    func testControlsComeBackWhenOpenedWhileTyping() async throws {
        let app = try await launchInAWindow(tabs: 2)
        let editor = try XCTUnwrap(app.win.existingSession(for: app.win.currentTab)?.existingEditorController(for: app.win.windowID))
        editor.textView.becomeFirstResponder()
        try await waitUntil("面板给键盘让位") { !app.win.isPersistentSheetMounted }
        let closing: Set = [app.win.tabs[0].id]
        app.win.beginSettlingTabs(closing)
        app.win.openTabOverview()
        try await waitUntil("总览开好") { app.win.overview.isLanded }
        try await waitUntil("面板回来当底栏") { app.win.isPersistentSheetMounted }
        XCTAssertFalse(editor.textView.isFirstResponder)
        app.win.endSettlingTabs(closing)
        app.win.closeTabOverview()
        try await waitUntil("收好") { !app.win.overview.isMounted }
        XCTAssertTrue(app.win.isPersistentSheetMounted)
    }

    /// 总览开着时，窄屏的常驻面板是它的底栏：不管被拽得多高，都不露出里面的文件列表。收起以后照常看得见。
    func testPanelNeverShowsFilesUnderTheOverview() async throws {
        let app = try await launchInAWindow(tabs: 2)
        let panel = try XCTUnwrap(app.window.rootViewController?.presentedViewController?.view)
        app.win.openTabOverview()
        try await waitUntil("总览开好") { app.win.overview.isLanded }
        app.win.fileTreeDetent = .medium
        try await waitUntil("面板变高") { panel.bounds.height > 300 }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(try colors(in: panel), 1, "上半截应该是空的")
        app.win.closeTabOverview()
        try await waitUntil("收好") { !app.win.overview.isMounted }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertGreaterThan(try colors(in: panel), 5)
    }

    /// 从总览回来时连点两下卡片，第二下不能点进正在放大的页面：页面大致到位了才接触摸（`takesTouches`）。
    /// 界面测试连点的两下只隔几毫秒，第二下还落在卡片上，测不到，所以在这里看手指底下是谁。
    func testPageTakesTouchesOnlyWhenNearlyInPlace() async throws {
        let app = try await launchInAWindow(tabs: 2)
        let page = try XCTUnwrap(app.win.existingSession(for: app.win.currentTab)?.existingEditorController(for: app.win.windowID)?.view)
        app.win.openTabOverview()
        try await waitUntil("总览开好") { app.win.overview.isLanded }
        let card = try XCTUnwrap(app.win.overview.cardFrame), finger = CGPoint(x: card.midX, y: card.midY)
        func isOnThePage() -> Bool { app.window.hitTest(finger, with: nil)?.isDescendant(of: page) == true }
        XCTAssertFalse(isOnThePage(), "总览开着时点到了底下的页面")
        app.win.closeTabOverview()
        try await waitUntil("页面接得到触摸") { isOnThePage() }
        let scale = page.convert(page.bounds, to: nil).width / app.window.bounds.width
        XCTAssertGreaterThan(scale, 0.9, "页面才放大到这么大就接触摸了")
    }

    /// 总览一挂上，卡片就点得到。这时网格还淡得几乎看不见，底下不透明的底色不能把这一下接走。
    func testCardsTakeTouchesFromTheFirstFrame() async throws {
        let app = try await launchInAWindow(tabs: 2)
        for shape in [Shape.portrait, .landscape] {
            resize(app.window, to: shape)
            try await Task.sleep(for: .milliseconds(600))
            app.win.openTabOverview()
            // 当场排好，不让出主线程：动画还没开始，网格停在最淡的样子
            app.window.layoutIfNeeded()
            XCTAssertEqual(app.win.overview.gridOpacity, OverviewTransition.faintest, "\(shape)：动画已经开始了，看不到最淡的那一刻")
            let card = try XCTUnwrap(app.win.overview.cardFrame, "\(shape)：卡片还没排出来")
            let hit = app.window.hitTest(CGPoint(x: card.midX, y: card.midY), with: nil)
            // 卡片自己没有单独的视图，点到它时返回的是网格的滚动视图里面的
            let isInTheGrid = sequence(first: hit, next: { $0?.superview }).prefix { $0 != nil }.contains { $0 is UIScrollView && !($0 is UITextView) }
            XCTAssertTrue(isInTheGrid, "\(shape)：点到的是\(hit.map { "\(type(of: $0))" } ?? "空的")")
            try await waitUntil("总览开好") { app.win.overview.isLanded }
            app.win.closeTabOverview()
            try await waitUntil("收好") { !app.win.overview.isMounted }
        }
    }

    /// 横屏、iPad 过渡途中，手指停在切换按钮停稳的那一处接着点：按钮还没飞到就点空，什么也不做，不能点到底下的正文、弹出键盘。
    /// 返回时页面一接触摸，那一处就得是「标签页」。
    func testTappingTheToggleSpotHalfwayNeverReachesThePage() async throws {
        let app = try await launchInAWindow(tabs: 3)
        // 第一张卡片离右上角最远，按钮飞得也最远
        app.win.selectTab(app.win.tabs[0].id)
        try await waitUntil("换过去") { session(of: app)?.existingEditorController(for: app.win.windowID)?.viewIfLoaded?.window != nil }
        let overview = app.win.overview, page = try XCTUnwrap(currentEditor(of: app).view)
        // 机器忙的时候一趟只赶得上几帧，几种布局合起来算
        var empty = 0, taken = 0
        for shape in [Shape.landscape, .unfolded, .unfoldedSideways] {
            resize(app.window, to: shape)
            try await waitUntil("换了布局") { app.win.usesSidebarLayout }
            try await Task.sleep(for: .milliseconds(300))
            // 「标签页」是顶栏最右边的系统按钮
            let toggle = try XCTUnwrap(views(UIButton.self, in: app.window).max { $0.convert($0.bounds, to: nil).maxX < $1.convert($1.bounds, to: nil).maxX })
            let resting = toggle.convert(toggle.bounds, to: nil), finger = CGPoint(x: resting.midX, y: resting.midY)
            let text = page.convert(CGPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil)
            for isOpen in [true, false] {
                isOpen ? app.win.openTabOverview() : app.win.closeTabOverview()
                while overview.isMoving {
                    let progress = overview.page.progress
                    if progress > 0, progress < 1 {
                        let hit = app.window.hitTest(finger, with: nil)
                        if app.window.hitTest(text, with: nil)?.isDescendant(of: page) == true {
                            taken += 1
                            XCTAssertTrue(hit?.isDescendant(of: toggle) == true, "\(shape)，页面接触摸了，走到\(progress)，点到的是\(hit.map { "\(type(of: $0))" } ?? "空的")")
                        } else {
                            empty += 1
                            XCTAssertFalse(hit?.isDescendant(of: page) == true, "\(shape)，走到\(progress)就点到了正文")
                        }
                    }
                    try await Task.sleep(for: .milliseconds(4))
                }
            }
        }
        XCTAssertGreaterThan(empty, 0, "没赶上页面还不接触摸的那一截")
        XCTAssertGreaterThan(taken, 0, "没赶上页面刚接触摸的那一截")
    }

    /// 连着开合，不等动画走完，最后都停在最后一下要的那一头。弹簧半路换了目标，末了也得正好走到头，不然收不了尾。
    func testTogglingHalfwayAlwaysComesToRest() async throws {
        let app = try await launchInAWindow(tabs: 3)
        var random = SplitMix(state: 20_261_224)
        for (shape, taps) in [(Shape.portrait, 5), (.portrait, 6), (.landscape, 7), (.landscape, 6)] {
            resize(app.window, to: shape)
            var waits: [Int] = []
            for _ in 0..<taps {
                app.win.toggleTabOverview()
                waits.append(.random(in: 0...220, using: &random))
                try await Task.sleep(for: .milliseconds(waits.last!))
            }
            let isOpen = app.win.showsOverview, overview = app.win.overview
            try await waitUntil("\(shape)停稳，隔\(waits)毫秒", timeout: 5) { isOpen ? overview.isLanded : !overview.isMounted }
            XCTAssertEqual(overview.page.progress, isOpen ? 1 : 0)
            if isOpen { app.win.closeTabOverview() }
            try await waitUntil("收好") { !overview.isMounted }
        }
        // 一打开就新建：新标签页的画面还没进视图树，它要去哪儿已经定了
        app.win.openTabOverview()
        app.win.newTab()
        try await waitUntil("新建以后收好", timeout: 5) { !app.win.overview.isMounted }
        XCTAssertEqual(app.win.currentPage, .startPage)
    }

    // MARK: - 工具

    private let folder = WorkspaceStore.defaultWorkspacePath

    private struct Environment {
        let documents: URL
        let thumbnails: URL
        let defaults: UserDefaults
    }

    private struct App {
        let store: WorkspaceStore
        let shared: SharedAppStore
        let win: WindowModel
        var window: UIWindow!
    }

    private func makeEnvironment() throws -> Environment {
        let (root, defaults) = makeIsolatedStorage()
        return Environment(
            documents: root.appending(path: "Documents", directoryHint: .isDirectory), thumbnails: root.appending(path: "Thumbnails"),
            defaults: defaults
        )
    }

    /// 相当于启动一次 App。窗口是主窗口，不挂到屏幕上。
    private func launch(_ env: Environment) -> App {
        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.documents)
        let shared = SharedAppStore(store: store, defaults: env.defaults, thumbnailDirectory: env.thumbnails)
        return App(store: store, shared: shared, win: WindowModel(shared: shared, isPrimaryWindow: true))
    }

    private func launchInMemory() -> App { launch(try! makeEnvironment()) }

    /// 开着甲、乙两篇，停在一个起始页上。返回甲、乙的标签页。
    private func openTwoDocuments(in app: App) async throws -> [BrowserTab] {
        let docs = try await [app.store.createDocument(in: folder, named: "甲"), app.store.createDocument(in: folder, named: "乙")]
        let tabs = docs.map { BrowserTab(page: .document($0)) }, start = BrowserTab()
        app.win.tabs = tabs + [start]
        app.win.selectedID = start.id
        return tabs
    }

    /// 整个外壳挂进真窗口，手机竖屏，开着这么多篇文稿，最后一篇是当前页。给了 `env` 就是在那个环境里再启动一次，标签页接着上次的。
    /// `shape` 不是手机竖屏的，没有常驻面板，不等它。
    private func launchInAWindow(
        tabs: Int, text: String? = nil, fillsScreen: Bool = false, in env: Environment? = nil, shape: Shape = .portrait
    ) async throws -> App {
        var app = launch(try env ?? makeEnvironment())
        for index in 0..<tabs {
            let doc = try await app.store.createDocument(in: folder, named: "第\(index)篇")
            try Data((text ?? "# 第\(index)篇\n\n正文\n").utf8).write(to: try XCTUnwrap(app.store.url(for: doc)))
            app.win.openFile(doc, inNewTab: index > 0)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        app.win.windowScene = scene
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WorkspaceShell().environment(app.win))
        app.win.isSceneActive = true
        if !fillsScreen { resize(window, to: shape) }
        window.makeKeyAndVisible()
        app.window = window
        addTeardownBlock { @MainActor [window] in
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        let win = app.win
        try await waitUntil("面板和文稿都出来") {
            guard win.isCurrentPageDrawn, !win.usesSidebarLayout else {
                // 看着编辑区时「画好」一开始就成立，要看编辑器真的到了窗口里
                let editor = win.existingSession(for: win.currentTab)?.existingEditorController(for: win.windowID)
                return win.isCurrentPageDrawn && (fillsScreen || shape != .portrait) && editor?.viewIfLoaded?.window != nil
            }
            return win.isPersistentSheetMounted && window.rootViewController?.presentedViewController?.isBeingPresented == false
        }
        return app
    }

    private func rotate(_ scene: UIWindowScene, landscape: Bool) async throws {
        try await rotate(scene, to: landscape ? .landscapeRight : .portrait)
    }

    /// 窗口摆成什么样。竖屏手机（窄窗口也一样）是常驻面板，横屏手机是浮层边栏，展开的折叠屏（iPad 也一样）是并排的边栏，竖着、横着都是。
    private enum Shape {
        case portrait, landscape, unfolded, unfoldedSideways

        var isRegularWidth: Bool { self == .unfolded || self == .unfoldedSideways }

        var size: CGSize {
            switch self {
            case .portrait: CGSize(width: 402, height: 874)
            case .landscape: CGSize(width: 874, height: 402)
            case .unfolded: CGSize(width: 834, height: 1110)
            case .unfoldedSideways: CGSize(width: 1110, height: 834)
            }
        }
    }

    /// 换窗口的大小，连尺寸类一起换，相当于转屏、改窗口尺寸、展开合上，哪台模拟器上都测得到。
    /// 一步换到位，系统真转屏时编辑区、网页的宽度也是一步到位的；包在 `UIView.animate` 里换，SwiftUI 会把整页的宽度也一帧帧地动过去，和真的不一样。
    private func resize(_ window: UIWindow, to shape: Shape) {
        window.frame = CGRect(origin: .zero, size: shape.size)
        window.rootViewController?.traitOverrides.horizontalSizeClass = shape.isRegularWidth ? .regular : .compact
        window.rootViewController?.traitOverrides.verticalSizeClass = shape == .landscape ? .compact : .regular
        window.layoutIfNeeded()
    }

    /// 手机转屏，带着动画：总览里的卡片要自己走过去。
    private func turn(_ window: UIWindow, landscape: Bool, animated: Bool = true) {
        UIView.animate(withDuration: animated ? 0.3 : 0) { resize(window, to: landscape ? .landscape : .portrait) }
    }

    private func session(of app: App) -> DocumentSession? { app.win.existingSession(for: app.win.currentTab) }

    private func currentEditor(of app: App) throws -> EditorViewController {
        try XCTUnwrap(session(of: app)?.existingEditorController(for: app.win.windowID))
    }

    private func currentWeb(of app: App) throws -> WKWebView { try XCTUnwrap(views(WKWebView.self, in: app.window).first) }

    /// 这个视图里面所有这一种的（找到了就不再往它里面找）。
    private func views<V: UIView>(_ type: V.Type, in view: UIView) -> [V] {
        (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    /// 等预览停稳（排版、按行号滚动都是异步的），读它最上面是源码第几行。
    private func settledTopLine(of web: WKWebView) async throws -> Double {
        var last = -1.0, stableReads = 0
        let deadline = Date().addingTimeInterval(6)
        // 转屏以后等 0.3 秒才对，先放过这一段
        try await Task.sleep(for: .milliseconds(500))
        while stableReads < 3, Date() < deadline {
            try await Task.sleep(for: .milliseconds(150))
            let raw = try await web.callAsyncJavaScript("return MDPreview.topLine()", arguments: [:], in: nil, contentWorld: .page)
            let line = (raw as? NSNumber)?.doubleValue ?? -1
            stableReads = abs(line - last) < 0.01 ? stableReads + 1 : 0
            last = line
        }
        return last
    }

    /// 视图上面 200pt 里有几种颜色：只有一种就是什么都没画。
    private func colors(in view: UIView) throws -> Int {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: view.bounds.width, height: 200)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
        let picture = try XCTUnwrap(image.cgImage), data = try XCTUnwrap(picture.dataProvider?.data as Data?)
        var found = Set<[UInt8]>()
        for y in stride(from: 0, to: picture.height, by: 2) {
            for x in stride(from: 0, to: picture.width, by: 2) {
                let start = y * picture.bytesPerRow + x * picture.bitsPerPixel / 8
                found.insert(data[start..<start + 4].map { $0 & 0xF0 })
            }
        }
        return found.count
    }

    /// 窗口里这一块此刻的画面，每个点一个字节的灰度。
    private func pixels(of window: UIWindow, in place: CGRect) throws -> [UInt8] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: place, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        var gray = [UInt8](repeating: 0, count: Int(place.width) * Int(place.height))
        let context = try XCTUnwrap(CGContext(
            data: &gray, width: Int(place.width), height: Int(place.height), bitsPerComponent: 8, bytesPerRow: Int(place.width),
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.draw(try XCTUnwrap(image.cgImage), in: CGRect(origin: .zero, size: place.size))
        return gray
    }

    /// 停稳以后的画面：隔一会儿取一次，连着几次都不变才算。机器忙的时候动画、滚动条收得慢，掐着时间取会取到半路上的。
    private func settledPixels(of window: UIWindow, in place: CGRect) async throws -> [UInt8] {
        var last = try pixels(of: window, in: place), unchanged = 0
        for _ in 0..<40 where unchanged < 3 {
            try await Task.sleep(for: .milliseconds(200))
            let now = try pixels(of: window, in: place)
            unchanged = now == last ? unchanged + 1 : 0
            last = now
        }
        return last
    }

    /// 两张画面差了多少个点（占几分之几）。
    private func changed(from old: [UInt8], to new: [UInt8]) -> Double {
        Double(zip(old, new).filter { abs(Int($0) - Int($1)) > 24 }.count) / Double(max(1, old.count))
    }

    private func picture(_ color: UIColor = .red) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 60, height: 80), format: format).image {
            color.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
        }
    }

    private struct RGB: Equatable { let red, green, blue: Int }

    /// 平均颜色，按 32 取整：HEIC 编过以后差一点。
    private func average(_ thumbnail: TabThumbnail?) throws -> RGB {
        let image = try XCTUnwrap(thumbnail?.image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        func near(_ value: UInt8) -> Int { value > 223 ? 255 : value < 32 ? 0 : Int(value) }
        return RGB(red: near(pixel[0]), green: near(pixel[1]), blue: near(pixel[2]))
    }

    /// 等后台存完、删完，磁盘上正好这么多张。
    private func stored(in env: Environment, _ count: Int, line: UInt = #line) async throws {
        try await waitUntil("磁盘上应该有\(count)张", line: line) {
            (try? self.storedFiles(in: env).count) ?? 0 == count
        }
    }

    /// 存好了的那些。正在写的另有一个临时文件（`….heic.sb-…`），写完就没了，不能算。
    private func storedFiles(in env: Environment) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: env.thumbnails, includingPropertiesForKeys: nil).filter { $0.pathExtension == "heic" }
    }

    /// 各标签页的那一张是什么时候写的。文件名以标签页的标识开头。
    private func modificationDates(in env: Environment) throws -> [UUID: Date] {
        try storedFiles(in: env).reduce(into: [:]) { dates, url in
            guard let tab = UUID(uuidString: String(url.lastPathComponent.prefix(36))) else { return }
            dates[tab] = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        }
    }

    /// 等到它成立，再过半秒看它有没有变回去：转屏的动画走完之前还会再报。
    private func waitUntilItStays(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        try await waitUntil(what, line: line, condition)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(condition(), "\(what)：后来又变了", line: line)
    }
}
