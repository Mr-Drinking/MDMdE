// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 里和页面的画面有关的：什么时候拍，留给谁用，侧滑时怎么取。怎么拍在 TabContentSnapshot.swift。
//   · 离开一页时拍一张，总览的缩略图和侧滑垫底的画面都从这一张来；
//   · 停在一页上时，画好了、转了屏、换了深浅色，隔一会儿补拍总览的缩略图（`TabDetailWorkspace.scheduleSnapshotRefresh`）。

import MarkdownCore
import UIKit
import WebKit

extension WindowModel {
    // MARK: 拍

    /// 标签页停的那一页画在屏幕上了：文稿读出来了，有预览的，网页也换上这一篇的字了（公式和图随后补）。
    /// 打不开的、在等下载的，屏幕上的说明就是它的画面。
    private func isDrawn(_ tab: BrowserTab) -> Bool {
        guard tab.currentPage != .startPage, let session = existingSession(for: tab),
              session.loadError == nil, !session.isDownloadingFromICloud else { return true }
        guard session.isLoaded else { return false }
        return tab.display == .edit || screen.renderedPreview?.document == ObjectIdentifier(session)
    }

    var isCurrentPageDrawn: Bool { isDrawn(currentTab) }

    /// 预览停下了，屏幕上只剩横幅：不拍（网页是空的），也不用等它画好。
    private var hasCurrentPreviewStopped: Bool {
        guard currentDisplay != .edit, let session = existingSession(for: currentTab) else { return false }
        return screen.stoppedPreview == ObjectIdentifier(session)
    }

    /// 不会再变样了：预览里公式和图也补上了。侧滑落地时盖着的画面等到这时才撤，不然先露出没排好的公式。
    var isCurrentPageFinished: Bool {
        if hasCurrentPreviewStopped { return true }
        guard isCurrentPageDrawn else { return false }
        guard currentDisplay != .edit, let session = existingSession(for: currentTab), session.isLoaded, session.loadError == nil else { return true }
        return screen.isPreviewTypeset
    }

    /// 从总览回来时，盖在页面上的缩略图可以撤了：页面画好了，或者没有这一页的画面，盖着的只是个替身。
    var canUncoverPage: Bool { isCurrentPageDrawn || hasCurrentPreviewStopped || tabSnapshots[selectedID]?.page != currentPage }

    /// 放不下并排时（竖屏手机），选了并排的看得见的只有预览。
    private func shownDisplay(_ display: DocDisplay) -> DocDisplay {
        display.showsPreviewOnly(allowsSplit: usesSidebarLayout) ? .preview : display
    }

    /// 当前页的滚动视图，顶栏跟着它收。并排时是编辑区。
    var currentScrollView: UIScrollView? {
        let views = existingSession(for: currentTab)?.pageViews(display: shownDisplay(currentTab.display), windowID: windowID)
        return (views?.first as? WKWebView)?.scrollView
            ?? existingSession(for: currentTab)?.existingEditorController(for: windowID).flatMap { $0.isViewLoaded ? $0.textView : nil }
    }

    /// 顶栏往下翻时收矮，当前页的滚动条跟着它的下沿走，不跳，也不钻到小胶囊后面（并排时编辑区的滚动条正好在窗口正中）。
    /// 逐帧来，直接设到滚动视图上，整页不跟着重算。
    func moveScrollIndicators(below top: CGFloat) {
        screen.indicatorTop = top
        guard let session = existingSession(for: currentTab) else { return }
        session.existingEditorController(for: windowID)?.moveScrollIndicator(below: top)
        for case let web as PreviewPageWebView in session.pageViews(display: shownDisplay(currentTab.display), windowID: windowID) ?? [] {
            web.indicatorEnds.top = top
        }
    }

    private func shoot(_ tab: BrowserTab) -> PageShot? {
        let views: [UIView]? = switch tab.currentPage {
        case .startPage: screen.startPageView?().map { [$0] }
        case .settings(let place): screen.settingsPageViews[place]?().map { [$0] }
        case .document, .preview, .splitPreview: existingSession(for: tab)?.pageViews(display: shownDisplay(tab.display), windowID: windowID)
        }
        return views.flatMap { TabContentSnapshotter.shoot($0, in: screen.layout) }
    }

    /// 给当前这一页拍一张，存给总览的卡片。拍不到时保留上一张。
    /// `openingOverview`：接着可能从总览切走，那时不再拍，侧滑要用的画面也在这里留。
    func captureCurrentTabSnapshot(openingOverview: Bool = false) {
        // 进出总览的那半秒不拍：拍一张要占住主线程两帧，动画会顿。侧滑没收尾时也一样，停下来再补。
        // 只有刚切过来、一张都没拍过就又打开总览的照拍：没有画面可盖，飞着的页面上会叠一层文字替身。
        // 没画好的不拍：拍到的是白页，或者上一篇
        let isNeverShot = openingOverview && tabSnapshots[selectedID]?.page != currentPage
        guard !overview.isMounted || isNeverShot, openingOverview || !screen.swipe.isActive, isCurrentPageDrawn else { return }
        if let path = currentDocument {
            let session = existingSession(for: currentTab)
            guard let session, session.isLoaded else {
                // 打不开、找不到了，不再摆着原来的画面。还在等的（连 iCloud、下载）留着
                let isGone = session.map { $0.loadError != nil } ?? !(store.isFile(path) || store.mayStillExist(path))
                if isGone { setThumbnail(nil, for: selectedID) }
                return
            }
        }
        let shot = shoot(currentTab)
        if let shot { keepThumbnail(from: shot, of: currentTab) }
        if openingOverview, canSwipeBack(to: currentTab) { keepPicture(shot, of: currentTab) }
    }

    /// 换了页，离开了 `old` 停的那一页。模型先变，视图树后变，这时屏幕上还是它，当场拍。
    /// 打开文稿、点链接、按钮、菜单、侧滑、切标签页都要改 `tabs` 或 `selectedID`，在那两处的 `didSet` 里过，不用各自去拍。
    func pageLeft(_ old: BrowserTab) {
        // 标签页关掉了，不会再滑回来，也没有卡片了。从总览里切走的，打开总览时拍过
        guard let now = tabs.first(where: { $0.id == old.id }), !overview.isMounted, isDrawn(old) else { return }
        let isStillThere = now.currentPage == old.currentPage
        // 不在记录里了，是文稿改了名、删掉了，不是离开
        let isReachable = old.documentPath != nil && (isStillThere ? canSwipeBack(to: old) : now.historyEntries.contains(old.currentEntry))
        guard isStillThere || isReachable else { return }
        let shot = shoot(old)
        if isStillThere, let shot { keepThumbnail(from: shot, of: old) }
        if isReachable { keepPicture(shot, of: old) }
    }

    // MARK: 总览的缩略图

    /// 先用刚拍的那张顶上，总览可能这就要；在后台缩小了再换，磁盘上只存小的。
    private func keepThumbnail(from shot: PageShot, of tab: BrowserTab) {
        let large = TabContentSnapshotter.thumbnail(of: shot, page: tab.currentPage, in: screen.layout.content)
        adoptStoredThumbnails([tab.id: large])
        Task {
            let small = await TabContentSnapshotter.shrunk(large.image)
            // 这期间可能又拍了一张，作废了，标签页关掉了，换了页：都不能再存。改了名的照用
            guard let small, var latest = tabSnapshots[tab.id], latest.image === large.image,
                  tabs.contains(where: { $0.id == tab.id && $0.currentPage == latest.page }) else { return }
            latest.image = small
            setThumbnail(latest, for: tab.id)
        }
    }

    // MARK: 侧滑时垫底的画面

    /// 从这个标签页开出去的，还有开着的：在那边一直往回滑，会滑回这里。
    private func canSwipeBack(to tab: BrowserTab) -> Bool { tabs.contains { $0.openerID == tab.id } }

    /// 没拍成、拍出来是一片空白的，原来那张也不留：它是滚到别处时的样子。
    private func keepPicture(_ shot: PageShot?, of tab: BrowserTab) {
        let key = PagePictureKey(window: windowID, entry: tab.currentEntry)
        guard let shot, !shot.isBlank, let session = existingSession(for: tab) else {
            shared.pagePictures.removeAll { $0 == key }
            return
        }
        let picture = PagePicture(
            image: shot.image, frame: shot.frame, hasEdgeEffect: screen.isTopChromeExpanded && !screen.swipe.isTurning,
            facts: facts(of: session, display: tab.display, in: screen.layout)
        )
        shared.pagePictures.insert(picture, bytes: picture.bytes, for: key)
    }

    private func facts(of session: DocumentSession, display: DocDisplay, in layout: PageLayout) -> PageFacts {
        PageFacts(
            session: session.id, textRevision: session.textRevision,
            scroll: session.scrollPlace(display: shownDisplay(display), windowID: windowID), layout: layout,
            preferences: session.editorPreferences(basedOn: editorPreferences), bodySize: editorPreferences.resolvedBodyPointSize, remoteMedia: remoteMedia
        )
    }

    /// 往回滑、往前滑要露出来的那一页，离开时留下的画面。和它现在的样子对不上的不给。
    /// `layout`：滑过去以后页面怎么摆。回来源标签页时少了一个标签页，标签条可能会收起来。
    func trailPicture(back: Bool, landingIn layout: PageLayout) -> PagePicture? {
        let opener = back ? previousTrailOpener : nil
        guard let entry = opener?.currentEntry ?? (back ? currentTab.history.previousPage : currentTab.history.nextPage),
              let path = entry.page.documentPath,
              let session = opener.map({ existingSession(for: $0) }) ?? sessions.existingSession(for: path),
              session.isLoaded, session.loadError == nil,
              let picture = shared.pagePictures.value(for: PagePictureKey(window: windowID, entry: entry)),
              picture.facts == facts(of: session, display: entry.display, in: layout) else { return nil }
        return picture
    }
}
