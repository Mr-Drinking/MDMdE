// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import SwiftUI
import UIKit

/// 一套工作区布局在屏幕上摆成什么样：页面占哪一块、滑到哪儿了、预览画好了哪一篇。
///
/// iPhone 横竖屏是两套布局，转屏时整棵视图树换掉。旧的那棵退场前还会按新的安全区再排一次、再报一次位置，
/// 可能报在新的那棵后面。所以两套布局各记各的，窗口按此刻用的那一套取（`WindowModel.screen`），另一份爱报什么报什么。
@MainActor
@Observable
final class WorkspaceScreen {
    /// 页面在窗口里怎么摆的。视图树更新完才报，换页那一刻读到的还是原来那一页的
    @ObservationIgnored var layout = PageLayout()
    /// 侧滑返回、前进走到哪一步
    let swipe = PageSwipe()
    /// 顶栏此刻占多高，往下翻时会收矮。轻提示排在它下面。不参与观察：滚动时它逐帧在变
    @ObservationIgnored var topChromeHeight: CGFloat = 0
    @ObservationIgnored var isTopChromeExpanded = true
    /// 起始页的视图，拍画面用（`StartPageSnapshotHost` 登记）
    @ObservationIgnored var startPageView: (() -> UIView?)?
    /// 预览里画好的是哪一篇（会话的标识），由哪个网页视图画的。换文稿要重新渲染，画好以前还是上一篇
    private(set) var renderedPreview: (document: ObjectIdentifier, view: ObjectIdentifier)?
    /// 预览里公式和图也补上了。不参与观察：并排打字时每敲一下都要重排一遍
    @ObservationIgnored var isPreviewTypeset = false

    /// 网页视图报上来的：画好了哪一篇；重新载入、拆掉时报 nil，只作废它自己画的
    func previewRendered(_ document: ObjectIdentifier?, in view: ObjectIdentifier) {
        if let document {
            if renderedPreview?.document != document || renderedPreview?.view != view { renderedPreview = (document, view) }
        } else if renderedPreview?.view == view {
            renderedPreview = nil
        }
    }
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
