// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
import UIKit

/// 这个窗口的页面在屏幕上摆成什么样：页面占哪一块、滑到哪儿了、预览画好了哪一篇。每个窗口一份（`WindowModel.screen`）：
/// 手机横竖屏、iPad 宽窄都是同一棵视图树（WorkspaceShell.swift），转屏时还是它在报。
@MainActor
@Observable
final class WorkspaceScreen {
    /// 页面在窗口里怎么摆的。视图树更新完才报，换页那一刻读到的还是原来那一页的
    @ObservationIgnored var layout = PageLayout()
    /// 侧滑返回、前进走到哪一步
    let swipe = PageSwipe()
    /// 点进一页、按按钮退回来的过场
    let push = PagePush()
    /// 顶栏此刻占多高，往下翻时会收矮。滚动条从它下面开始。不参与观察：滚动时它逐帧在变
    @ObservationIgnored var topChromeHeight: CGFloat = 0
    /// 滚动条的上端离页面顶边多远：贴着顶栏此刻的下沿，有横幅时在横幅下面。同样逐帧在变（`WindowModel.moveScrollIndicators`）
    @ObservationIgnored var indicatorTop: CGFloat = 0
    @ObservationIgnored var isTopChromeExpanded = true
    /// 起始页的控制器，拍画面、收顶栏用（`StartPageSnapshotHost` 登记）
    @ObservationIgnored var startPage: (() -> ListPageController?)?
    /// 设置各页的控制器，用处同上（`SettingsPageHost` 登记）
    @ObservationIgnored var settingsPages: [SettingsPageID: () -> ListPageController?] = [:]
    /// 设置各页翻到了哪里，切走、往里走再回来还停在原处。回不去的由 `WindowModel.tabs` 放掉。
    /// 不留着整个页面：托管控制器换一个 SwiftUI 父层，里面的视图全部重建（docs/pitfalls/layout-and-sizing.md）
    @ObservationIgnored var settingsPositions: [SettingsPageID: ListPageController.Position] = [:]
    /// 各个设置标签页的「第三方组件」里筛着的字，点进一个组件再回来还在
    var componentQueries: [UUID: String] = [:]
    /// 预览里画好的是哪一篇（会话的标识），由哪个网页视图画的。没画好、正在换成另一篇时为 nil
    var renderedPreview: (document: ObjectIdentifier, view: ObjectIdentifier)? {
        access(keyPath: \.renderedPreview)
        return drawnPreview
    }
    @ObservationIgnored private var drawnPreview: (document: ObjectIdentifier, view: ObjectIdentifier)?
    /// 预览里网页接连没了两次、停下了的是哪一篇（会话的标识）。屏幕上只剩横幅，不会自己再画
    private(set) var stoppedPreview: ObjectIdentifier?
    /// 预览里公式和图也补上了。不参与观察：并排打字时停一次笔就重排一遍
    @ObservationIgnored var isPreviewTypeset = false

    /// 网页视图报上来的：画好了哪一篇；网页没了、重新载入、换文稿、拆掉时报 nil，只作废它自己画的。
    /// 多半报在更新视图的途中，那时不能惊动界面：当场记下，晚一轮再通知。记也晚一轮的话，旧网页拆了、
    /// 新的还是空的，这几十毫秒里来问，答的还是「画好了」
    func previewRendered(_ document: ObjectIdentifier?, in view: ObjectIdentifier) {
        if let document {
            guard drawnPreview?.document != document || drawnPreview?.view != view else { return }
            drawnPreview = (document, view)
        } else {
            guard drawnPreview?.view == view else { return }
            drawnPreview = nil
        }
        Task { withMutation(keyPath: \.renderedPreview) {} }
    }

    /// 网页视图报上来的：停下了的是哪一篇，没停下、又载入了为 nil
    func previewStopped(_ document: ObjectIdentifier?) {
        if stoppedPreview != document { stoppedPreview = document }
    }
}

/// 哪个标签页里的设置，停在哪一级。设置能开几个标签页，停在同一级的也各翻各的。
struct SettingsPageID: Hashable {
    let tab: UUID
    let place: SettingsPlace
}

/// 总览里各张卡片的缩略图在哪儿，由 `TabOverviewView` 报。滚动、重排、转屏都跟着变。
@MainActor
@Observable
final class OverviewCards {
    /// 各张在网格里的位置，和网格在窗口里的位置。滚动时只有后一个变
    private var inGrid: [UUID: CGRect] = [:]
    private var gridOrigin: CGPoint?

    /// 这个标签页的缩略图在窗口里的位置。还没排出来时为 nil
    func frame(of id: UUID?) -> CGRect? {
        guard let id, let gridOrigin, let card = inGrid[id], !card.isEmpty else { return nil }
        return card.offsetBy(dx: gridOrigin.x, dy: gridOrigin.y)
    }

    func moved(_ id: UUID, to frame: CGRect) {
        if inGrid[id] != frame { inGrid[id] = frame }
    }

    func gridMoved(to origin: CGPoint) {
        if gridOrigin != origin { gridOrigin = origin }
    }

    func keep(_ ids: Set<UUID>) {
        inGrid = inGrid.filter { ids.contains($0.key) }
    }

    /// 总览收起了
    func forget() {
        inGrid = [:]
        gridOrigin = nil
    }
}
