// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
import UIKit
import XCTest
@testable import MDMdE

/// 设置各级在真窗口里：切走再回来停在原处，几个标签页各翻各的，和起始页摆在同一处，总览、侧滑露出来的就是它自己。
/// 开在哪里、返回去哪里、路径怎么写在 `WindowModelTests`。
@MainActor
final class SettingsPageTests: SwipeTestCase {
    /// 最长的一级，翻得动
    private static let long = SettingsPlace.thirdParty

    /// 切到文稿、往里走一级再回来，都停在原处，来回切得多快都不会空着；关掉以后另开的从头开始，从「最近关闭」里重新打开的还在原处。
    func testSettingsKeepTheirPlace() async throws {
        let app = try await openInAWindow(.phone), win = app.win, document = win.selectedID
        win.openPlacement = .newTab
        let spot = try await scrollDown(open(Self.long, in: app)), settings = win.selectedID
        win.selectTab(document)
        try await waitUntil("离开设置") { self.page(Self.long, in: app) == nil }
        win.selectTab(settings)
        try await expect(spot, at: Self.long, in: app, "切走再回来")

        _ = try await open(.component(XCTUnwrap(LegalResources.thirdPartyNotices?.components.first).id), in: app)
        try await waitUntil("进了下一级") { self.page(Self.long, in: app) == nil }
        win.goBackAlongTrail()
        try await expect(spot, at: Self.long, in: app, "往里走一级再退回来")

        // 比换页的动画还快
        for pause in [0, 10, 40, 90, 150, 240] {
            for tab in [document, settings] {
                win.selectTab(tab)
                if pause > 0 { try await Task.sleep(for: .milliseconds(pause)) }
            }
        }
        try await Task.sleep(for: .milliseconds(600))
        try await expect(spot, at: Self.long, in: app, "来回切")
        let view = try XCTUnwrap(page(Self.long, in: app))
        XCTAssertEqual(view.convert(view.bounds, to: nil), app.window.bounds)

        win.closeTab(settings)
        try await waitUntil("关掉了") { win.selectedID == document && self.page(Self.long, in: app) == nil }
        try await Task.sleep(for: .milliseconds(400))
        let fresh = try await open(Self.long, in: app), other = win.selectedID
        XCTAssertEqual(fresh.contentOffset.y, -fresh.adjustedContentInset.top, accuracy: 1, "另开的从头开始")
        win.reopenMostRecentlyClosedTab()
        try await waitUntil("重新打开") { win.selectedID != other && self.page(Self.long, in: app) != nil }
        try await expect(spot, at: Self.long, in: app, "重新打开的")

        // 都关掉、清掉以后不留着
        win.closeAllTabs()
        win.recentlyClosed.removeAll()
        win.newTab()
        XCTAssertTrue(win.screen.settingsPages.isEmpty && win.screen.settingsPositions.isEmpty)
    }

    /// 能同时开几个设置（作者定）：停在同一级的也各翻各的、各筛各的，来回切都在原处；关掉一个，另一个不受影响。
    func testTwoSettingsTabsKeepToThemselves() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        win.openPlacement = .newTab
        let spot = try await scrollDown(open(Self.long, in: app)), scrolled = win.selectedID
        win.presentSettings()
        let other = win.selectedID
        XCTAssertNotEqual(other, scrolled)
        let top = try await open(Self.long, in: app)
        XCTAssertEqual(win.selectedID, other, "正看着设置，点里面的一行不另开")
        XCTAssertEqual(top.contentOffset.y, -top.adjustedContentInset.top, accuracy: 1, "从头开始")
        win.screen.componentQueries[other] = "mermaid"

        for tab in [scrolled, other, scrolled] {
            win.selectTab(tab)
            try await waitUntil("切过去") { self.page(Self.long, in: app) != nil }
            try await Task.sleep(for: .milliseconds(400))
        }
        try await expect(spot, at: Self.long, in: app, "停在同一级的切来切去")
        XCTAssertNil(win.screen.componentQueries[scrolled])
        XCTAssertEqual(win.screen.componentQueries[other], "mermaid")

        // 复制出来的停在同一处，之后各走各的
        win.duplicateTab(scrolled)
        let copy = win.tabs[win.tabs.firstIndex { $0.id == scrolled }! + 1].id
        win.selectTab(copy)
        try await waitUntil("切到复制的") { self.page(Self.long, in: app) != nil }
        try await Task.sleep(for: .milliseconds(400))
        try await expect(spot, at: Self.long, in: app, "复制的")
        win.closeTab(copy)
        win.closeTab(other)
        try await waitUntil { win.tabs.count == 2 }
        win.reopenMostRecentlyClosedTab()
        XCTAssertEqual(win.screen.componentQueries[win.selectedID], "mermaid", "重新打开，筛着的字也还在")
        win.closeCurrentTab()
        win.selectTab(scrolled)
        try await expect(spot, at: Self.long, in: app, "另外两个关掉以后")
    }

    /// 在「第三方组件」里筛过的，点进一个组件再回来还筛着；另开的不带着。
    func testComponentQueryStaysWhileSettingsAreOpen() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        win.openPlacement = .newTab
        _ = try await open(Self.long, in: app)
        let settings = win.selectedID
        win.screen.componentQueries[settings] = "mermaid"
        _ = try await open(.component(XCTUnwrap(LegalResources.thirdPartyNotices?.components.first { $0.name == "mermaid" }).id), in: app)
        win.goBackAlongTrail()
        XCTAssertEqual(win.screen.componentQueries[settings], "mermaid")
        win.closeCurrentTab()
        _ = try await open(Self.long, in: app)
        XCTAssertNil(win.screen.componentQueries[win.selectedID])
    }

    /// 只有设置首页顶上有大标题「设置」；内页不放大标题，小标题照系统默认往里缩，不贴到卡片边上。
    func testOnlyMainShowsLargeTitleAndSubpageHeadingsIndent() async throws {
        let app = try await openInAWindow(.phone, texts: [nil], displays: [.edit])
        let main = try await open(.main, in: app)
        try await Task.sleep(for: .milliseconds(400))
        let mainCardMinX = cardSides(main)[0]
        XCTAssertEqual(main.numberOfItems(inSection: 0), 0, "设置首页顶上有单独的大标题节")
        let mainHeaderX = try XCTUnwrap(headerTextMinX(in: main, section: 0), "首页应有大标题视图")
        XCTAssertEqual(mainHeaderX - mainCardMinX, StartPageView.headingIndent, accuracy: 2, "大标题离卡片边 4pt")

        for place in [SettingsPlace.appearance, .about, .legal] {
            let subpage = try await open(place, in: app)
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertGreaterThan(subpage.numberOfItems(inSection: 0), 0, "\(place) 顶上不再有单独的大标题节")
            XCTAssertNil(headerTextMinX(in: subpage, section: 0), "\(place) 第一节没有顶部标题")
        }

        for place in [SettingsPlace.editor, .preview, .tabs, .attachments] {
            let subpage = try await open(place, in: app)
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertGreaterThan(subpage.numberOfItems(inSection: 0), 0, "\(place) 顶上不再有单独的大标题节")
            let cardMinX = cardSides(subpage)[0]
            let headingX = try XCTUnwrap(headerTextMinX(in: subpage, section: 0), "\(place) 第一节应有小标题")
            XCTAssertGreaterThan(headingX - cardMinX, StartPageView.headingIndent + 8, "\(place) 的小标题应按系统默认缩进")
        }
    }

    /// 顶栏、底栏、左右边让开的和起始页一样，有没有输入框都一样。
    func testSettingsSitWhereTheStartPageDoes() async throws {
        for layout in Layout.allCases {
            let app = try await openInAWindow(layout, texts: [nil], displays: [.edit]), win = app.win
            win.newTab()
            try await waitUntil("起始页") { win.screen.startPage?()?.view.window != nil }
            let start = try XCTUnwrap(first(UICollectionView.self, in: XCTUnwrap(win.screen.startPage?()?.view)))
            try await waitUntil("起始页排好") { !start.visibleCells.isEmpty }
            try await Task.sleep(for: .milliseconds(400))
            let insets = start.adjustedContentInset, sides = cardSides(start)
            for place in [SettingsPlace.main, Self.long] {
                let settings = try await open(place, in: app)
                try await Task.sleep(for: .milliseconds(400))
                XCTAssertEqual(settings.adjustedContentInset, insets, "\(layout.rawValue)，\(place)")
                XCTAssertEqual(cardSides(settings), sides, "\(layout.rawValue)，\(place)")
            }
            app.close()
        }
    }

    /// 总览的卡片是拍下来的设置页。放掉以后写这一级的名字，不画成起始页；底色都是分组列表的灰底。
    func testOverviewCardShowsSettings() async throws {
        let app = try await openInAWindow(.phone, texts: [nil], displays: [.edit]), win = app.win
        for (place, name) in [(SettingsPlace.main, "设置"), (.about, "关于斟酌")] {
            _ = try await open(place, in: app)
            try await waitUntil("拍好") { win.tabSnapshots[win.selectedID]?.page == .settings(place) }
            let isDark = win.tabSnapshots[win.selectedID]?.isDark == true
            if case .shot = win.overviewPicture(of: win.currentTab, isDark: isDark).content {} else { XCTFail("应是截图：\(name)") }
            win.releaseThumbnails()
            let picture = win.overviewPicture(of: win.currentTab, isDark: isDark)
            if case .name(name, symbol: "gearshape") = picture.content {} else { XCTFail("\(picture.content)") }
            XCTAssertEqual(win.pageBackgroundColor(of: win.currentTab), .systemGroupedBackground)
        }
    }

    /// 替换当前标签页时，从设置里打开的文稿往回滑，露出来的就是设置自己，停在原处，半路放弃也不丢。再往回滑，回到打开设置的那一页；
    /// 往前滑又是设置，还在原处。
    func testSwipingBackToAndFromSettings() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        let spot = try await scrollDown(open(Self.long, in: app))
        win.openFile(app.docs[0])
        XCTAssertEqual(win.tabs.count, 1)
        try await waitUntil("文稿画好") {
            win.currentDocument == app.docs[0] && win.isCurrentPageFinished && self.page(Self.long, in: app) == nil
        }
        try await Task.sleep(for: .milliseconds(400))

        app.hand.onBegan(.content)
        try await drag(app.hand, to: 120)
        try await expect(spot, at: Self.long, in: app, "露出来的是设置")
        app.hand.onCancelled()
        try await waitUntil { !app.swipe.isActive }
        XCTAssertEqual(win.currentDocument, app.docs[0])

        try await swipe(app)
        XCTAssertEqual(win.currentPage, .settings(Self.long))
        try await Task.sleep(for: .milliseconds(600))
        try await expect(spot, at: Self.long, in: app, "滑回来了")

        try await swipe(app)
        XCTAssertEqual(win.currentDocument, app.docs[1])
        try await Task.sleep(for: .milliseconds(400))
        try await swipe(app, back: false)
        XCTAssertEqual(win.currentPage, .settings(Self.long))
        try await Task.sleep(for: .milliseconds(600))
        try await expect(spot, at: Self.long, in: app, "往前滑回设置")
    }

    /// 在里面右滑退回上一级，露出来的就是那一级，落地以后还是它，往前滑又进去。
    func testSwipingBetweenLevels() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        _ = try await open(.main, in: app)
        let settings = win.selectedID
        _ = try await open(.about, in: app)
        try await waitUntil("进了下一级") { self.page(.main, in: app) == nil }
        try await Task.sleep(for: .milliseconds(400))
        app.hand.onBegan(.content)
        try await drag(app.hand, to: 120)
        XCTAssertNotNil(page(.main, in: app), "露出来的是上一级")
        app.hand.onCancelled()
        try await waitUntil { !app.swipe.isActive }
        XCTAssertEqual(win.currentPage, .settings(.about))

        try await swipe(app)
        XCTAssertEqual(win.selectedID, settings)
        XCTAssertEqual(win.currentPage, .settings(.main))
        try await waitUntil("落地") { self.page(.main, in: app) != nil && self.page(.about, in: app) == nil }
        XCTAssertTrue(win.currentTab.canGoForwardInHistory)
    }

    /// 正看着的那个根文件夹没有了，自己退回「附件」。
    func testPageOfARemovedFolderCloses() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        let made = try await win.store.createFolder(in: WorkspacePath(.local), named: "要删的")
        let place = SettingsPlace.assetFolder(.folder(try XCTUnwrap(win.store.workspace(at: made)).id))
        _ = try await open(place, in: app)
        try FileManager.default.removeItem(at: XCTUnwrap(win.store.url(for: made)))
        await win.store.rescanAllWorkspacesAsync()
        try await waitUntil("退回附件") { win.currentPage == .settings(.attachments) }
        XCTAssertFalse(win.currentTab.canGoForwardInHistory)
    }

    // MARK: - 工具

    /// 窗口上沿对着哪一行，在它里面往下多少。没排过的行高度是估的，滚动距离比不了。
    private struct Spot { let row: IndexPath, offset: CGFloat }

    private func spot(in list: UICollectionView) throws -> Spot {
        let top = list.contentOffset.y + list.adjustedContentInset.top
        let rows = list.indexPathsForVisibleItems.sorted().compactMap { list.layoutAttributesForItem(at: $0) }
        let row = try XCTUnwrap(rows.first { $0.frame.maxY > top })
        return Spot(row: row.indexPath, offset: top - row.frame.minY)
    }

    /// 当前标签页的那一级，没有露面的为 nil。
    private func page(_ place: SettingsPlace, in app: App) -> UIView? {
        app.win.screen.settingsPages[SettingsPageID(tab: app.win.selectedID, place: place)]?().flatMap { $0.view.window === app.window ? $0.view : nil }
    }

    private func list(_ place: SettingsPlace, in app: App) async throws -> UICollectionView {
        var found: UICollectionView?
        try await waitUntil("\(place)排好") {
            found = self.page(place, in: app).flatMap { self.first(UICollectionView.self, in: $0) }
            return found?.visibleCells.isEmpty == false && app.push.ride == nil
        }
        return try XCTUnwrap(found)
    }

    private func open(_ place: SettingsPlace, in app: App) async throws -> UICollectionView {
        app.win.presentSettings(at: place)
        return try await list(place, in: app)
    }

    private func scrollDown(_ list: UICollectionView) async throws -> Spot {
        list.setContentOffset(CGPoint(x: 0, y: 1420), animated: false)
        try await Task.sleep(for: .milliseconds(300))
        let spot = try spot(in: list)
        XCTAssertGreaterThan(spot.row.item, 10, "翻得动")
        return spot
    }

    private func expect(_ spot: Spot, at place: SettingsPlace, in app: App, _ note: String) async throws {
        let now = try self.spot(in: try await list(place, in: app))
        XCTAssertEqual(now.row, spot.row, note)
        XCTAssertEqual(now.offset, spot.offset, accuracy: 1, note)
    }

    /// 卡片的左右两边在窗口里的位置。
    private func cardSides(_ list: UICollectionView) -> [CGFloat] {
        let frames = list.visibleCells.map { $0.convert($0.bounds, to: nil) }
        return [frames.map(\.minX).min() ?? .nan, frames.map(\.maxX).max() ?? .nan]
    }

    /// 第 `section` 节分区标题文字在窗口里的左缘；没有标题返回 nil。
    /// `UICollectionViewListCell` 自己还挂着铺满卡片宽度的底色视图，只在 `contentView` 里找文字的叶子视图。
    private func headerTextMinX(in list: UICollectionView, section: Int) -> CGFloat? {
        guard let header = list.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: section)
        ) else { return nil }
        let root = (header as? UICollectionViewCell)?.contentView ?? header
        func leaves(in view: UIView) -> [CGRect] {
            if view.subviews.isEmpty {
                let rect = view.convert(view.bounds, to: nil)
                return rect.width > 1 && rect.height > 1 ? [rect] : []
            }
            return view.subviews.flatMap(leaves)
        }
        return leaves(in: root).map(\.minX).min()
    }
}
