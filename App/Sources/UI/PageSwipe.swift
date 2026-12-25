// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI

/// 侧滑返回、前进的整个过程：当前页跟着手指走，底下露出要去的那一页；放手后滑到头换页，或者弹回来。
/// 换好页以后真页面还没画好的话，露出来的那一层挪到它上面盖着，画好了再撤。
/// 手势在 `PageSwipeInstaller`，什么样的滑动算数、弹簧的数值在 `MarkdownCore.PageSwipeRules`。每个窗口一份（`WorkspaceScreen`）。
///
/// 位移只有 `PageSwipeStage` 读：手指每动一下只重画那两层，不重算整个详情区。
@MainActor @Observable
final class PageSwipe {
    /// 露出来的那一页。起手时定下，换页以后、撤掉以前不跟着历史变。
    struct Destination {
        var isBack: Bool
        /// 编辑着地址栏时从左边缘滑是结束编辑，底下可能没有别的页。
        var page: TabPage?
        /// 要去的是打开这个标签页的那个标签页。
        var opener: BrowserTab?
        /// 离开那一页时留下的画面。没有合用的，用文字代替。
        var picture: PagePicture?
        /// 起手时页面怎么摆的。
        var layout: PageLayout

        /// 画面此刻还对得上：摆法没变，或者已经是滑过去以后的样子。滑到一半转了屏，就不能再摆着了。
        func picture(in layout: PageLayout) -> PagePicture? {
            picture.flatMap { layout == self.layout || layout == $0.facts.layout ? $0 : nil }
        }
    }

    /// 从手指动了到页面停稳、盖着的撤掉为止，其余时候为 nil。
    private(set) var destination: Destination?
    /// 手松开了、算走，要去的那个标签页停在哪一页。地址栏当场就写它，不等页面滑完（`WindowModel.addressTab`）。手指还按着、弹回去时为 nil。
    private(set) var heading: BrowserTab?
    /// 当前页挪开了多少，往右为正。
    private(set) var offset: CGFloat = 0
    /// 换好页了，露出来的那一层盖着哪一页。没换以前为 nil。
    private(set) var landing: Place?
    /// 盖在真页面上的那一层有多实。
    private(set) var cover: CGFloat = 1
    /// 真页面一直没画好，从放手算最多盖多久（WebKit 也是 3 秒）。
    @ObservationIgnored var longestCover: Duration = .seconds(3)
    @ObservationIgnored private var releasedAt = ContinuousClock.now
    @ObservationIgnored private var uncovering: Task<Void, Never>?

    struct Place: Equatable {
        var tab: UUID, index: Int, page: TabPage

        @MainActor init(_ model: WindowModel) {
            tab = model.selectedID
            index = model.currentTab.historyIndex
            page = model.currentPage
        }
    }

    /// 露出来的那一层此刻该不该在。没换好页以前一直在，画面对不上就画文字；换好以后又换了一页、转了屏，当场就不能再盖着。
    func isRevealing(at here: Place, in layout: PageLayout) -> Bool {
        guard let destination, let landing else { return destination != nil }
        return landing == here && (destination.picture == nil || destination.picture(in: layout) != nil)
    }

    /// 还没收尾，不许开始下一次。
    var isActive: Bool { destination != nil }
    /// 还没换好页：手指在拖，正在滑，或者在等存盘。
    var isTurning: Bool { isActive && landing == nil }

    /// `layout`：滑过去以后页面怎么摆。回来源标签页时少了一个标签页，标签条可能会收起来。
    func begin(back: Bool, in model: WindowModel, landingIn layout: PageLayout) {
        destination = Destination(
            isBack: back,
            page: back ? model.previousTrailPage : model.nextTrailPage,
            opener: back ? model.previousTrailOpener : nil,
            picture: model.trailPicture(back: back, landingIn: layout), layout: model.screen.layout
        )
        if destination?.picture == nil { model.beginTrailPreview() }
    }

    func move(to offset: CGFloat) { self.offset = offset }

    /// 放手了。手指往右、越来越快为正。`pageWidth` 见 `PageSwipeStage`：滑到头要整页都出去。
    func release(velocity: CGFloat, acceleration: CGFloat, pageWidth: CGFloat, in model: WindowModel) {
        guard let destination else { return }
        releasedAt = .now
        let sign: CGFloat = destination.isBack ? 1 : -1
        let canTurn = destination.isBack ? model.canGoBackAlongTrail : model.currentTab.canGoForwardInHistory
        guard canTurn, PageSwipeRules.turnsPage(
            offset: offset * sign, velocity: velocity * sign, acceleration: acceleration * sign, pageWidth: pageWidth
        ) else { return comeBack(velocity: velocity, in: model) }
        if model.isAddressEditing {
            stop(in: model)
            model.endAddressEditing()
            return
        }
        heading = model.trailTab(back: destination.isBack)
        // 趁还在滑，先把要去的那一篇打开
        model.openTrailDocument(destination.page, in: destination.opener)
        slide(to: pageWidth * sign, velocity: velocity) { $0.turnPage(in: model) }
    }

    /// 弹回原位，哪儿也不去。
    func comeBack(velocity: CGFloat = 0, in model: WindowModel) {
        heading = nil
        slide(to: 0, velocity: velocity) { $0.stop(in: model) }
    }

    private func slide(to target: CGFloat, velocity: CGFloat, then finish: @escaping (PageSwipe) -> Void) {
        let spring = PageSwipeRules.spring(from: offset, to: target, velocity: velocity)
        withAnimation(
            .interpolatingSpring(duration: spring.duration, bounce: spring.bounce, initialVelocity: spring.initialVelocity),
            completionCriteria: .logicallyComplete
        ) {
            offset = target
        } completion: { [weak self] in
            if let self { finish(self) }
        }
    }

    private func turnPage(in model: WindowModel) {
        guard let destination else { return }
        let place = Place(model)
        // 旧页已经滑出去了，换页本身不能再动
        withoutAnimation {
            if destination.isBack { model.goBackAlongTrail() } else { model.goForwardAlongTrail() }
        }
        // 有没存的字时要先存盘，这时还没换页：页面先留在外面，等这个标签页安顿完
        guard Place(model) == place, model.isSettlingTabs([place.tab]) else { return settle(from: place, in: model) }
        Task {
            for await isWaiting in Observations({ Place(model) == place && model.isSettlingTabs([place.tab]) }) where !isWaiting { break }
            settle(from: place, in: model)
        }
    }

    /// 换了页就落地；没换成（存不进、有冲突，已经在问用户）就滑回来。
    private func settle(from place: Place, in model: WindowModel) {
        if Place(model) != place { land(in: model) } else { comeBack(in: model) }
    }

    /// 页面归位。编辑区、起始页当场就画好了，不用盖；网页要等一会儿，读盘也要。
    /// 没有东西可盖的也不盖：文字还没读出来时，与其盖着一张白纸，不如照实显示「正在打开…」。
    private func land(in model: WindowModel) {
        heading = nil
        let here = Place(model)
        let text = destination?.page?.documentPath.map { model.trailSnippet(for: $0, opener: destination?.opener) } ?? ""
        guard !model.isCurrentPageFinished, destination?.picture != nil || !text.isEmpty else { return stop(in: model) }
        withoutAnimation {
            offset = 0
            landing = here
        }
        uncovering = Task {
            let deadline = releasedAt + longestCover
            while Place(model) == here, !model.isCurrentPageFinished, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(16))
                if Task.isCancelled { return }
            }
            uncover(in: model)
        }
    }

    /// 撤掉盖着的那一层：真页面画好了，到时候了，或者手指开始滚了。
    func uncover(in model: WindowModel) {
        guard landing != nil, cover == 1 else { return }
        uncovering?.cancel()
        // 这时又换了页，盖着的已经不是它了
        guard landing == Place(model) else { return stop(in: model) }
        withAnimation(.spring(response: 0.175, dampingFraction: 1), completionCriteria: .logicallyComplete) {
            cover = 0
        } completion: { [weak self] in
            self?.stop(in: model)
        }
    }

    private func stop(in model: WindowModel) {
        withoutAnimation {
            offset = 0
            destination = nil
            landing = nil
            cover = 1
            model.endTrailPreview()
        }
    }

    private func withoutAnimation(_ change: () -> Void) {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still, change)
    }
}

/// 侧滑时的上下两层：当前页在上面跟着手指走，底下是要去的那一页，慢慢跟过来、变亮。落地以后倒过来，底下那一层盖在真页面上。
struct PageSwipeStage<Page: View, Revealed: View>: View {
    let swipe: PageSwipe
    let layout: PageLayout
    /// 此刻停在哪一页
    let here: PageSwipe.Place
    /// 滑着的时候当前页带的圆角，停稳就没有了。
    let cornerRadius: CGFloat
    @ViewBuilder let page: Page
    /// 没有画面时的代替
    @ViewBuilder let revealed: (PageSwipe.Destination) -> Revealed

    /// 这个视图自己的左上角在窗口里的位置。竖屏手机的顶栏把它往下推了一截，还会随顶栏收起变，所以现量
    @State private var origin = CGPoint.zero

    var body: some View {
        let isBack = swipe.destination?.isBack ?? true, hasLanded = swipe.landing != nil
        let whole = layout.whole, frame = layout.visible, picture = swipe.destination?.picture(in: layout)
        let look = PageSwipeRules.revealed(progress: hasLanded ? 1 : abs(swipe.offset) / max(frame.width, 1)), shadow = PageSwipeRules.shadow
        ZStack {
            if let destination = swipe.destination, swipe.isRevealing(at: here, in: layout) {
                Group {
                    if let picture {
                        // 铺满整页再按窗口坐标摆：顶栏变高变矮时，它一动不动
                        Color.clear
                            .overlay(alignment: .topLeading) {
                                PagePictureView(picture: picture)
                                    .frame(width: picture.frame.width, height: picture.frame.height)
                                    .offset(x: picture.frame.minX - whole.minX, y: picture.frame.minY - whole.minY)
                            }
                            .ignoresSafeArea()
                    } else {
                        revealed(destination)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(PageShift(x: (isBack ? -1 : 1) * look.shift * frame.width, isStill: hasLanded).ignoredByLayout())
                .overlay(Color.black.opacity(look.dimming))
                .opacity(swipe.cover)
                // 盖着的时候触摸也穿过去，交给真页面
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                // 换先后，不另建一份：新建的滚动视图要过一帧才有顶栏后面的虚化
                .zIndex(hasLanded ? 1 : -1)
            }
            page
                // 裁成看得见的那一页：带着圆角走，压在边栏底下那一截不跟着走，页面从边栏旁边让开
                .clipShape(swipe.isTurning
                    ? CardClip(rect: frame.offsetBy(dx: -origin.x, dy: -origin.y), radius: cornerRadius)
                    : CardClip(rect: CGRect(x: -5000, y: -5000, width: 10000, height: 10000), radius: 0))
                .modifier(PageShift(
                    x: swipe.offset, range: isBack ? 0 ... .infinity : -.infinity ... 0, isStill: !swipe.isTurning
                ).ignoredByLayout())
                .shadow(color: .black.opacity(swipe.isTurning ? shadow.opacity : 0), radius: shadow.radius, y: shadow.y)
        }
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin = $0 }
    }
}

/// 整页平移，不参与排版。用 `.offset` 的话，页面一挪开就不再贴着屏幕边、边栏，`ignoresSafeArea` 伸出去的那一截当场缩回来：
/// 横屏手机的页面左边缘一下子跳出刘海那么宽，编辑区、网页跟着重排一次。
private nonisolated struct PageShift: GeometryEffect {
    var x: CGFloat
    /// 只能往哪边挪开。往回甩着松手，弹簧会冲过原位，不截住的话另一边会露出一条底下的页面
    var range: ClosedRange<CGFloat> = -.infinity ... .infinity
    /// 当场停在原位。落地时弹簧还剩一点尾巴（宽屏上约 1pt），带着它的话正文先偏一点再归位，盖着的那一层会和底下的真页面叠出重影
    var isStill = false
    var animatableData: CGFloat {
        get { x }
        set { x = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: isStill ? 0 : min(max(x, range.lowerBound), range.upperBound), y: 0))
    }
}
