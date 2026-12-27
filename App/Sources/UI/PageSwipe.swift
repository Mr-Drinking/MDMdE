// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI

/// 侧滑返回、前进的整个过程：返回时当前页跟着手指走，底下露出要去的那一页；前进时要去的那一页从右边压上来。放手后滑到头换页，或者弹回来。
/// 换好页以后真页面还没画好的话，露出来的那一层挪到它上面盖着，画好了再撤。盖着的时候照样能接着滑，那一层跟着页面一起走。
/// 手势在 `PageSwipeInstaller`，什么样的滑动算数、弹簧的数值在 `MarkdownCore.PageSwipeRules`。每个窗口一份（`WorkspaceScreen`）。
///
/// 位移只有 `PageSwipeStage` 读：手指每动一下只重画那两层，不重算整个详情区。
@MainActor @Observable
final class PageSwipe {
    /// 露出来的那一页。起手时定下，换页以后、撤掉以前不跟着历史变。
    struct Destination: Identifiable {
        let id = UUID()
        var isBack: Bool
        /// 编辑着地址栏时从左边缘滑是结束编辑，底下可能没有别的页。
        var page: TabPage?
        /// 离开那一页时留下的画面。没有合用的，用文字代替。
        var picture: PagePicture?
        /// 那一页的底色。画面只有看得见的那一块，iPad 上边栏底下的靠它补齐
        var background: Color
        /// 起手时页面怎么摆的。
        var layout: PageLayout

        /// 滑到一半转了屏，画面就对不上了，不能再摆着。
        func picture(in layout: PageLayout) -> PagePicture? { layout == self.layout ? picture : nil }
    }

    /// 从手指动了到换好页、弹回来为止，其余时候为 nil。
    private(set) var destination: Destination? { didSet { withMutation(keyPath: \.destination) {} } }
    /// 手松开了、算走，要去的那个标签页停在哪一页。地址栏当场就写它，不等页面滑完（`WindowModel.addressTab`）。手指还按着、弹回去时为 nil。
    private(set) var heading: BrowserTab?
    /// 当前页挪开了多少，往右为正。
    private(set) var offset: CGFloat = 0
    /// 换好页了，真页面还没画好：露出来的那一层盖着它，`place` 是哪一页。
    /// 它和 `destination` 改完都再通知一次，见 `WindowModel.announceAgain`：漏画一次的话，画面会一直盖着。
    private(set) var covering: (shown: Destination, place: Place)? { didSet { withMutation(keyPath: \.covering) {} } }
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

    /// 盖着的还是不是此刻这一页：又换了一页、转了屏，当场就不能再盖着。
    func isCovering(_ here: Place, in layout: PageLayout) -> Bool {
        guard let covering else { return false }
        return covering.place == here && (covering.shown.picture == nil || covering.shown.picture(in: layout) != nil)
    }

    /// 还没换好页：手指在拖，正在滑，或者在等存盘。不许开始下一次。
    var isTurning: Bool { destination != nil }
    /// 还没收尾：没换好页，或者真页面还盖着。
    var isActive: Bool { isTurning || covering != nil }

    func begin(back: Bool, in model: WindowModel) {
        destination = Destination(
            isBack: back, page: back ? model.previousTrailPage : model.nextTrailPage, picture: model.trailPicture(back: back),
            background: model.pageBackground(of: model.trailTab(back: back)), layout: model.screen.layout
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
        model.openTrailDocument(destination.page)
        let place = Place(model)
        slide(to: pageWidth * sign, velocity: velocity) { $0.turnPage(from: place, in: model) }
    }

    /// 弹回原位，哪儿也不去。
    func comeBack(velocity: CGFloat = 0, in model: WindowModel) {
        heading = nil
        slide(to: 0, velocity: velocity) { $0.stop(in: model) }
    }

    private func slide(to target: CGFloat, velocity: CGFloat, then finish: @escaping (PageSwipe) -> Void) {
        let spring = PageSwipeRules.spring(from: offset, to: target, velocity: velocity)
        withAnimation(spring.animation, completionCriteria: .logicallyComplete) {
            offset = target
        } completion: { [weak self] in
            if let self { finish(self) }
        }
    }

    /// `place`：放手时停在哪一页。
    private func turnPage(from place: Place, in model: WindowModel) {
        guard let destination else { return }
        // 滑出去的这一会儿里点了别的标签页、又换了一页：这一次作罢，不能去退那一页
        guard Place(model) == place else { return abandon(in: model) }
        // 旧页已经滑出去了，换页本身不能再动
        withoutAnimation {
            if destination.isBack { model.goBackAlongTrail(animated: false) } else { model.goForwardAlongTrail(animated: false) }
        }
        // 有没存的字时要先存盘，这时还没换页：页面先留在外面，等这个标签页安顿完
        guard Place(model) == place, model.isSettlingTabs([place.tab]) else { return settle(from: place, in: model) }
        Task {
            for await isWaiting in Observations({ Place(model) == place && model.isSettlingTabs([place.tab]) }) where !isWaiting { break }
            settle(from: place, in: model)
        }
    }

    /// 换了页就落地；没换成（存不进、有冲突，已经在问用户）就滑回来；等的时候切到了别的标签页，作罢，画面不能盖到那一页上。
    private func settle(from place: Place, in model: WindowModel) {
        let here = Place(model)
        if here == place { comeBack(in: model) } else if here.tab == place.tab { land(in: model) } else { abandon(in: model) }
    }

    private func abandon(in model: WindowModel) {
        heading = nil
        stop(in: model)
    }

    /// 页面归位。编辑区、起始页当场就画好了，不用盖；网页要等一会儿，读盘也要。
    /// 没有东西可盖的也不盖：文字还没读出来时，与其盖着一张白纸，不如照实显示「正在打开…」。
    private func land(in model: WindowModel) {
        heading = nil
        let text = destination?.page?.documentPath.map(model.trailSnippet) ?? ""
        if let destination, !model.isCurrentPageFinished, destination.picture != nil || !text.isEmpty { cover(with: destination, in: model) }
        stop(in: model)
    }

    /// 按钮退一步、进一步，已经换好页了：真页面没画好以前，和侧滑落地一样，用离开它时的画面盖着。
    func cover(with picture: PagePicture, in model: WindowModel) {
        guard !model.isCurrentPageFinished else { return }
        releasedAt = .now
        cover(with: Destination(
            isBack: true, page: model.currentPage, picture: picture, background: model.pageBackground(of: model.currentTab), layout: model.screen.layout
        ), in: model)
    }

    private func cover(with shown: Destination, in model: WindowModel) {
        let here = Place(model)
        withoutAnimation {
            covering = (shown, here)
            cover = 1
        }
        uncovering?.cancel()
        uncovering = Task {
            let deadline = releasedAt + longestCover
            while !Task.isCancelled, Place(model) == here, !model.isCurrentPageFinished, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { uncover(in: model) }
        }
    }

    /// 真页面上此刻盖着的画面。
    func coveringPicture(at here: Place, in layout: PageLayout) -> PagePicture? {
        isCovering(here, in: layout) ? covering?.shown.picture : nil
    }

    /// 撤掉盖着的那一层：真页面画好了，到时候了，或者手指开始滚了。
    func uncover(in model: WindowModel) {
        guard let covering, cover == 1 else { return }
        uncovering?.cancel()
        // 这时又换了页，盖着的已经不是它了
        guard covering.place == Place(model) else { return dropCover(in: model) }
        withAnimation(.spring(response: 0.175, dampingFraction: 1), completionCriteria: .logicallyComplete) {
            cover = 0
        } completion: { [weak self] in
            if let self, self.covering?.shown.id == covering.shown.id { dropCover(in: model) }
        }
    }

    private func dropCover(in model: WindowModel) {
        withoutAnimation {
            covering = nil
            cover = 1
        }
        if !isActive { model.endTrailPreview() }
    }

    /// 手上这一次结束了，页面当场归位。盖着的不归它管。
    private func stop(in model: WindowModel) {
        withoutAnimation {
            offset = 0
            destination = nil
        }
        if !isActive { model.endTrailPreview() }
    }

    private func withoutAnimation(_ change: () -> Void) {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still, change)
    }
}

/// 侧滑时的上下两层。返回时当前页在上面往右走，要去的那一页在底下；前进时倒过来，要去的那一页从右边压上来，和点进去一样。
/// 落地以后，要去的那一层盖在真页面上。
struct PageSwipeStage<Page: View, Revealed: View>: View {
    let swipe: PageSwipe
    let layout: PageLayout
    /// 此刻停在哪一页
    let here: PageSwipe.Place
    /// 滑着的时候页面带的圆角，停稳就没有了。
    let cornerRadius: CGFloat
    @ViewBuilder let page: Page
    /// 没有画面时的代替
    @ViewBuilder let revealed: (PageSwipe.Destination) -> Revealed

    /// 这个视图自己的左上角在窗口里的位置。竖屏手机的顶栏把它往下推了一截，还会随顶栏收起变，所以现量
    @State private var origin = CGPoint.zero

    var body: some View {
        let isBack = swipe.destination?.isBack ?? true, isTurning = swipe.isTurning
        let whole = layout.whole, frame = whole.offsetBy(dx: -origin.x, dy: -origin.y)
        let turned = abs(swipe.offset) / max(whole.width, 1), away = isBack ? turned : 1 - turned
        // 当前页和盖着它的那一层一起走，要去的那一页走另一边
        let mine = PageLayer(place: !isTurning ? .still : isBack ? .above : .below, away: away, frame: frame, cornerRadius: cornerRadius)
        let other = PageLayer(place: isBack ? .below : .above, away: away, frame: frame, cornerRadius: cornerRadius)
        let covering = swipe.isCovering(here, in: layout) ? swipe.covering?.shown : nil
        // 落地那一刻两边是同一份，只画一份
        let coming = swipe.destination.flatMap { $0.id == covering?.id ? nil : $0 }
        ZStack {
            // 落地时只换先后，不另建一份：新建的滚动视图要过一帧才有顶栏后面的虚化
            ForEach([coming, covering].compactMap(\.self)) { shown in
                let isCover = shown.id == covering?.id
                Group {
                    if let picture = shown.picture(in: layout) {
                        // 铺满整页再按窗口坐标摆：顶栏变高变矮时，它一动不动
                        shown.background
                            .overlay(alignment: .topLeading) {
                                PagePictureView(picture: picture)
                                    .frame(width: picture.frame.width, height: picture.frame.height)
                                    .offset(x: picture.frame.minX - whole.minX, y: picture.frame.minY - whole.minY)
                            }
                            .ignoresSafeArea()
                    } else {
                        revealed(shown)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(isCover ? mine : other)
                // 紧挨着淡出先合成一层：底色和画面各淡各的话，字会先浅一下
                .compositingGroup()
                .opacity(isCover ? swipe.cover : 1)
                // 盖着的时候触摸也穿过去，交给真页面
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .zIndex(isCover ? 1 : isBack ? -1 : 2)
            }
            page.modifier(mine)
        }
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin = $0 }
    }
}

/// 换页时的一层，侧滑（`PageSwipeStage`）和点着走（`PagePushStage`）共用，照系统导航：
/// 上面那一页整页平移，带着屏幕的圆角，投影很淡；底下那一页往左错开一点、压暗，跟着慢慢归位。iPad 上从边栏底下穿过去，也照系统。
struct PageLayer: ViewModifier {
    enum Place { case still, above, below }

    let place: Place
    /// 上面那一页让出了几成：0 是盖满，1 是整页出去了
    let away: CGFloat
    /// 整页在这个视图里的位置
    let frame: CGRect
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let look = PageSwipeRules.revealed(progress: away), shadow = PageSwipeRules.shadow
        content
            .clipShape(place == .still
                ? CardClip(rect: CGRect(x: -5000, y: -5000, width: 10000, height: 10000), radius: 0)
                : CardClip(rect: frame, radius: cornerRadius))
            .overlay(Color.black.opacity(place == .below ? look.dimming : 0).ignoresSafeArea().allowsHitTesting(false))
            .modifier(PageShift(
                x: place == .above ? away * frame.width : place == .below ? -look.shift * frame.width : 0,
                // 弹簧会冲过头：上面的不能冲出左边，底下的不能冲出右边，不截住的话会露出一条缝
                range: place == .below ? -.infinity ... 0 : 0 ... .infinity, isStill: place == .still
            ).ignoredByLayout())
            .shadow(color: .black.opacity(place == .above ? shadow.opacity : 0), radius: shadow.radius, y: shadow.y)
    }
}

extension PageSwipeRules.Spring {
    var animation: Animation { .interpolatingSpring(duration: duration, bounce: bounce, initialVelocity: initialVelocity) }
}

/// 整页平移，不参与排版。用 `.offset` 的话，页面一挪开就不再贴着屏幕边、边栏，`ignoresSafeArea` 伸出去的那一截当场缩回来：
/// 横屏手机的页面左边缘一下子跳出刘海那么宽，编辑区、网页跟着重排一次。
private nonisolated struct PageShift: GeometryEffect {
    var x: CGFloat
    /// 只能挪到哪里
    let range: ClosedRange<CGFloat>
    /// 当场停在原位。落地时弹簧还剩一点尾巴（宽屏上约 1pt），带着它的话正文先偏一点再归位，盖着的那一层会和底下的真页面叠出重影
    let isStill: Bool
    var animatableData: CGFloat {
        get { x }
        set { x = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: isStill ? 0 : min(max(x, range.lowerBound), range.upperBound), y: 0))
    }
}
