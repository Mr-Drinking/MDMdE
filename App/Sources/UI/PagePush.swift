// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 点进一页、按按钮退回来的过场（作者定）：点进去，新的一页从右边压上来；退回来，眼前这一页往右让开。
// 和侧滑是同一套两层（`PageLayer`），哪些换页带它见 `WindowModel.turnPage`。

import MarkdownCore
import SwiftUI

/// 模型先换好页，画面随后才动。旧的一页是换页那一刻留下的快照，真的页面只有新的那一页：
/// 途中又换一页、开始侧滑、打开总览，把这一段当场收掉就行，不用等它走完。每个窗口一份（`WorkspaceScreen`）。
@MainActor @Observable
final class PagePush {
    struct Ride {
        let id = UUID()
        let isForward: Bool
        /// 旧的一页，铺满整页
        let old: UIView
        /// 换页时页面怎么摆的
        let layout: PageLayout
        /// 换到了哪一页
        fileprivate(set) var destination: PageSwipe.Place?

        /// 还对得上：没又换到别的页，也没转屏、拉窗口。
        func fits(_ here: PageSwipe.Place, in now: PageLayout) -> Bool {
            (destination ?? here) == here && now.whole == layout.whole && now.visible == layout.visible
        }
    }

    /// 改完再通知一次，见 `WindowModel.announceAgain`：漏画一次的话，旧的一页会一直盖着。
    private(set) var ride: Ride? { didSet { withMutation(keyPath: \.ride) {} } }
    /// 走了几成：0 是刚换页，1 是停稳。
    private(set) var progress: CGFloat = 1

    /// 换页以前调：旧的一页先盖好，新的停在外面，两件事要在同一帧里。快照排进画面以后（`depart`）才开始走。
    func begin(forward: Bool, over old: UIView, in layout: PageLayout) {
        still {
            ride = Ride(isForward: forward, old: old, layout: layout)
            progress = 0
        }
    }

    /// 换好页了。
    func arrive(at place: PageSwipe.Place) { ride?.destination = place }

    /// 快照排进画面了。
    func depart(_ id: UUID) {
        guard ride?.id == id, progress == 0 else { return }
        // 等弹簧真的走完：它算「差不多到了」的时候还差将近一个百分点，这时归位，宽屏上会跳 10pt
        withAnimation(PageSwipeRules.push.animation, completionCriteria: .removed) {
            progress = 1
        } completion: { [weak self] in
            if self?.ride?.id == id { self?.end() }
        }
    }

    /// 当场停稳。
    func end() {
        guard ride != nil else { return }
        still {
            ride = nil
            progress = 1
        }
    }

    private func still(_ change: () -> Void) {
        // 动画也写成空：外面套着 `withAnimation` 时，只写 `disablesAnimations` 挡不住
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}

/// 过场时的两层：点进去时新的一页在上，退回来时旧的一页在上。
struct PagePushStage<Page: View>: View {
    let push: PagePush
    let layout: PageLayout
    /// 此刻停在哪一页
    let here: PageSwipe.Place
    /// 走着的时候页面带的圆角，停稳就没有了。
    let cornerRadius: CGFloat
    @ViewBuilder let page: Page

    /// 这个视图自己的左上角在窗口里的位置，见 `PageSwipeStage`
    @State private var origin = CGPoint.zero

    var body: some View {
        let ride = push.ride.flatMap { $0.fits(here, in: layout) ? $0 : nil }, isForward = ride?.isForward ?? true
        let isTurning = ride != nil && push.progress == 0, away = isForward ? 1 - push.progress : push.progress
        let frame = layout.whole.offsetBy(dx: -origin.x, dy: -origin.y)
        ZStack {
            page
                // 换页本身不带动画：旧的一页已经另占一层，再淡入淡出就叠成重影
                .transaction { if isTurning { $0.animation = nil } }
                .modifier(PageLayer(place: ride == nil ? .still : isForward ? .above : .below, away: away, frame: frame, cornerRadius: cornerRadius))
            if let ride {
                OldPage(view: ride.old, offset: CGPoint(x: frame.minX, y: frame.minY))
                    .modifier(PageLayer(place: isForward ? .below : .above, away: away, frame: frame, cornerRadius: cornerRadius))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onAppear { push.depart(ride.id) }
                    .id(ride.id)
                    .zIndex(isForward ? -1 : 1)
            }
        }
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin = $0 }
        .onChange(of: ride == nil && push.ride != nil) { _, isStale in if isStale { push.end() } }
    }
}

/// 旧的一页的快照，照它在窗口里原来的位置摆，顶栏变高变矮时一动不动。
private struct OldPage: View {
    let view: UIView
    let offset: CGPoint

    var body: some View {
        Color.clear
            .overlay(alignment: .topLeading) {
                Snapshot(view: view).frame(width: view.bounds.width, height: view.bounds.height).offset(x: offset.x, y: offset.y)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct Snapshot: UIViewRepresentable {
        let view: UIView

        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ uiView: UIView, context: Context) {}
    }
}
