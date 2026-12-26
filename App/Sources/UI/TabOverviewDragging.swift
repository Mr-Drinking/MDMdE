// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 总览里拖动卡片换次序（照 Safari，docs/safari-tabs.md「标签页总览」）：
//   · 拿起来、拖着走是系统的拖放，和长按菜单怎么分先后也由系统管；
//   · 落在哪一格自己算（MarkdownCore.OverviewGridCells）：手指到了哪一格，拖着的那张当场占住它，别的让开；
//   · 松手后，抬着的那张从手指处落进空着的那一格，落稳了才换成网格里真正的那一张。
// 不用系统的 `.reorderable()`：它按卡片画面上此刻的位置认手指底下是谁，让位的卡片从手指底下滑过去又算碰到一次，空位就停在旁边不动了；
// 松手才挪过来，飞回去的画面却停在半路，过一会儿跳到位。放在自定义 `Layout`、`LazyVGrid` 里都这样（iOS 27.3 模拟器）。
// 也不用 `.onDrag`：它没法要求原尺寸，拖起来先缩到八成，从长按菜单里拖出来的半路又变回原来那么大。

import MarkdownCore
import SwiftUI
import UIKit

/// 正在拖的卡片占着哪一格。松手才把新次序交给模型；拖到外面、取消了就回到原来的地方。
struct OverviewDrag: Equatable {
    let tab: UUID
    var slot: Int
    /// 松手了，正在落进格子
    var isLanding = false
}

/// 手指按着、可以拖起来的一张卡片。
struct OverviewDragCard {
    let tab: UUID
    /// 缩略图在网格里的哪儿
    let frame: CGRect
    let cornerRadius: CGFloat
    /// 抬着的画面。只有缩略图，名称留在原地
    let picture: UIImage
}

/// 垫在网格底下、和它一样大，管拿起来和放下去。
struct OverviewDragAndDrop: UIViewRepresentable {
    /// 手指底下是哪张卡片，网格有多大
    let card: (CGPoint, CGSize) -> OverviewDragCard?
    /// 是不是这个窗口的标签页
    let accepts: (UUID) -> Bool
    /// 手指到了网格里的哪儿
    let moved: (UUID, CGPoint, CGSize) -> Void
    /// 拖到外面去了，或者取消了
    let left: () -> Void
    /// 松手了。返回那一格缩略图的中心，抬着的画面往那儿落
    let dropped: (CGSize) -> CGPoint?
    /// 落稳了，或者飞回去了
    let finished: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> GridView {
        let view = GridView()
        view.isUserInteractionEnabled = false
        view.drag = UIDragInteraction(delegate: context.coordinator)
        view.drop = UIDropInteraction(delegate: context.coordinator)
        context.coordinator.grid = view
        return view
    }

    func updateUIView(_ view: GridView, context: Context) { context.coordinator.parent = self }

    final class GridView: UIView {
        var drag: UIDragInteraction?
        var drop: UIDropInteraction?
        /// 总览开着时从那一层拿下来的
        private var others: [UIDragInteraction] = []
        var scrollView: UIView? { ancestor { $0 is UIScrollView } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let drag, let drop else { return }
            if let host = drag.view {
                host.removeInteraction(drag)
                others.forEach { host.addInteraction($0) }
                others = []
            }
            drop.view?.removeInteraction(drop)
            guard window != nil else { return }
            // 挂在外面的滚动视图上，手指停在卡片之间、网格下面的空处也接得住
            scrollView?.addInteraction(drop)
            // 和卡片的长按菜单挂在同一层，系统才会先出菜单、手指一动再换成拖着走。菜单这时还没挂上去，等一轮
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil, drag.view == nil,
                    let host = ancestor(where: { $0.interactions.contains { $0 is UIContextMenuInteraction } }) ?? scrollView
                else { return }
                // 标签条的 `.reorderable()` 也在这一层挂了一个，菜单已经和它配了对，拖卡片时去问它，拖不起来。
                // 总览开着时用不着它：先拿下来，收起总览再放回去
                others = host.interactions.compactMap { $0 as? UIDragInteraction }
                others.forEach { host.removeInteraction($0) }
                host.addInteraction(drag)
            }
        }

        private func ancestor(where matches: (UIView) -> Bool) -> UIView? {
            sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 }.first(where: matches)
        }
    }

    final class Coordinator: NSObject, UIDragInteractionDelegate, UIDropInteractionDelegate {
        var parent: OverviewDragAndDrop
        weak var grid: GridView?
        private var landing: CGPoint?

        init(_ parent: OverviewDragAndDrop) { self.parent = parent }

        // MARK: 拿起来

        func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
            // 滚到顶栏底下的卡片也在这个位置上，要看手指按到的是不是网格
            guard let grid, let host = interaction.view, let scrollView = grid.scrollView,
                host.hitTest(session.location(in: host), with: nil)?.isDescendant(of: scrollView) == true,
                let card = parent.card(session.location(in: grid), grid.bounds.size)
            else { return [] }
            // 只在App里认，拖到别的App里什么也没有
            let item = UIDragItem(itemProvider: NSItemProvider())
            item.localObject = card
            return [item]
        }

        func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: any UIDragSession) -> UITargetedDragPreview? {
            guard let card = item.localObject as? OverviewDragCard, let place = place(of: card, in: interaction) else { return nil }
            let view = UIImageView(image: card.picture)
            view.frame.size = card.frame.size
            let parameters = UIDragPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(cgPath: Path(roundedRect: view.bounds, cornerRadius: card.cornerRadius, style: .continuous).cgPath)
            return UITargetedDragPreview(view: view, parameters: parameters, target: place)
        }

        /// 这张卡片原来那一格此刻在哪儿。拖着的时候可能滚过
        private func place(of card: OverviewDragCard, in interaction: UIDragInteraction) -> UIDragPreviewTarget? {
            guard let grid, let host = interaction.view else { return nil }
            return UIDragPreviewTarget(container: host, center: grid.convert(CGPoint(x: card.frame.midX, y: card.frame.midY), to: host))
        }

        /// 拖着时和卡片一样大（照 Safari），系统默认会缩小
        func dragInteraction(_ interaction: UIDragInteraction, prefersFullSizePreviewsFor session: any UIDragSession) -> Bool { true }

        func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: any UIDragSession) -> Bool { true }

        func dragInteraction(_ interaction: UIDragInteraction, session: any UIDragSession, willEndWith operation: UIDropOperation) {
            if operation != .move { parent.left() }
        }

        func dragInteraction(
            _ interaction: UIDragInteraction, previewForCancelling item: UIDragItem, withDefault defaultPreview: UITargetedDragPreview
        ) -> UITargetedDragPreview? {
            (item.localObject as? OverviewDragCard).flatMap { place(of: $0, in: interaction) }.map(defaultPreview.retargetedPreview(with:)) ?? defaultPreview
        }

        /// 飞回去的到这时才停稳。放下了的一松手就来，那时画面还在落，等 `concludeDrop`
        func dragInteraction(_ interaction: UIDragInteraction, session: any UIDragSession, didEndWith operation: UIDropOperation) {
            if operation != .move { parent.finished() }
        }

        // MARK: 放下去

        private func tab(in session: any UIDropSession) -> UUID? {
            (session.items.first?.localObject as? OverviewDragCard).map(\.tab).flatMap { parent.accepts($0) ? $0 : nil }
        }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool { tab(in: session) != nil }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
            guard let grid, let tab = tab(in: session) else { return UIDropProposal(operation: .cancel) }
            parent.moved(tab, session.location(in: grid), grid.bounds.size)
            return UIDropProposal(operation: .move)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) { parent.left() }

        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
            landing = grid.flatMap { parent.dropped($0.bounds.size) }
        }

        func dropInteraction(
            _ interaction: UIDropInteraction, previewForDropping item: UIDragItem, withDefault defaultPreview: UITargetedDragPreview
        ) -> UITargetedDragPreview? {
            // 放在滚动视图里，不放在网格底下那块里：那样会从别的卡片后面飞过去
            guard let grid, let scrollView = interaction.view, let landing else { return defaultPreview }
            return defaultPreview.retargetedPreview(with: UIDragPreviewTarget(container: scrollView, center: grid.convert(landing, to: scrollView)))
        }

        func dropInteraction(_ interaction: UIDropInteraction, concludeDrop session: any UIDropSession) { parent.finished() }
    }
}
