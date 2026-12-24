// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 进出标签页总览的过渡（照 Safari，docs/safari-tabs.md「标签页总览」）：
//   · 总览垫在页面下面，从第一帧起就不透明；动的是活着的页面本身，不是截图：
//     打开时它缩进自己的卡片，返回时先无动画切好标签页，再从那张卡片里放大出来。iPad 的边栏全程不动；
//   · 横屏、iPad：页面连同顶栏一起当一张卡片缩；竖屏手机：只缩页面，顶栏和底栏留在原地，和总览的底栏互相模糊着换；
//   · 每个标签页各有一张画面，各飞各的（`OverviewFlight`）；活的页面只有一份，贴着当前标签页的画面走。缩到一半点了另一张卡片，
//     旧的那张接着飞回去，新的同时放大出来；
//   · 一样东西一条弹簧（`OverviewTransition.animate`）。半路点「完成」或又打开，各条弹簧接着现在的位置和速度走，不设阶段、不上锁；
//   · 只用不参与排版的变换（`ignoredByLayout`）：编辑器、预览的尺寸和安全区在过渡中不变，不会重排；
//   · 切换按钮停稳的那一处一直接触摸：「标签页」和「✓」在同一个角上，连点几下就掉头几次（照 Safari，`OverviewTurnArea`）；
//   · 总览一出来就接触摸；页面、竖屏的地址栏到位了才接（`takesTouches`）：连点两下卡片时，第二下不能点进刚换上来的页面。
// 页面缩到某一步在哪儿、多大，由 MarkdownCore 的 OverviewGeometry.swift 算。

import MarkdownCore
import SwiftUI
import UIKit

// MARK: - 状态

/// 一个标签页的画面飞到哪儿了。每个标签页各有一份，各跑各的弹簧，谁也不用等谁。
@MainActor
@Observable
final class OverviewFlight {
    /// 0 = 铺满，1 = 落在自己的卡片上
    struct Shown: Equatable {
        var progress: CGFloat = 1
        /// 往哪儿落：打开时网格从小变大，落点的中心跟着它走；返回时不跟
        var landingScale: CGFloat = 1
        /// 缩略图有多实，盖不盖得住底下的活页面
        var cover: CGFloat = 1

        static let page = Shown(progress: 0, cover: 0)
    }

    // 要去哪儿。一样东西一条弹簧，各存各的：存在一起时，后来的弹簧会把先来的也换掉
    fileprivate(set) var progress: CGFloat
    fileprivate(set) var landingScale: CGFloat
    fileprivate(set) var cover: CGFloat
    /// 此刻在屏幕上是什么样，画面自己逐帧报（`OverviewFlightView`）。活的页面照它摆，收尾也只看它：
    /// 上面几个一开始动就已经是终点的值，拿来判断会提前收，页面最后一截就跳过去了
    fileprivate(set) var shown: Shown

    init(at start: Shown = Shown()) {
        (progress, landingScale, cover, shown) = (start.progress, start.landingScale, start.cover, start)
    }
}

/// 总览开合走到哪一步。每个窗口一份。
@MainActor
@Observable
final class OverviewTransition {
    // 正在动的值，各有各的弹簧，用它们的修饰符一个只读一个
    /// 总览那一层（卡片、标题、按钮）的大小、模糊、不透明度
    private(set) var gridScale: CGFloat = 1
    private(set) var gridBlur: CGFloat = 0
    private(set) var gridOpacity: CGFloat = 0
    /// 页面自己的顶栏、底栏按钮：1 = 在，0 = 走了
    private(set) var chrome: CGFloat = 1

    /// 系统不把触摸送给完全透明的东西。过渡途中最淡也留这么一点，看不出来，但是从第一帧起就点得到
    static let faintest: CGFloat = 0.02
    /// 还在过渡，没停稳
    var isMoving: Bool { isMounted && !isLanded }

    /// 总览那一层在不在视图树里。返回的动画走完才拿掉
    private(set) var isMounted = false
    /// 正往总览走（或已经到了）
    private(set) var isOpen = false
    /// 总览开好了，页面已经落进卡片，换成网格里真正的那一张
    private(set) var isLanded = false
    /// 不缩放，原地淡入淡出：开了「减弱动态效果」，或者排不出当前卡片在哪里
    private(set) var isFading = false
    /// 各张卡片在哪儿
    @ObservationIgnored let cards = OverviewCards()
    /// 各个标签页的画面。没飞过的都在自己的卡片里
    @ObservationIgnored private var flights: [UUID: OverviewFlight] = [:]
    /// 当前标签页：活的页面贴着它的画面走，打开时缩进去，返回时放大出来
    var heroID: UUID? {
        didSet {
            // 正在返回，又换到别的页：那一页从自己的卡片里出来
            if heroID != oldValue, isMounted, !isOpen { follow(isOpen: false, isPageDrawn: isPageDrawn) }
        }
    }
    /// 它的卡片在窗口里的位置，滚动、重排、转屏都跟着变。还没排出来时为 nil
    var cardFrame: CGRect? { cards.frame(of: heroID) }
    /// 横屏、iPad 顶栏里的「✓」停稳时在窗口里的位置，「标签页」按钮停稳了也在这一处。竖屏时在屏幕外面
    var doneFrame: CGRect = .zero
    /// 过渡途中切换按钮的点按区（窗口坐标）。「标签页」比「✓」偏左 4pt，手指连点时也会挪一点；旁边的「＋」隔着 10pt，不碰到它
    var turnArea: CGRect { doneFrame.insetBy(dx: -8, dy: -8) }
    /// 窗口的圆角
    var pageRadius: CGFloat = 0

    /// 顶栏跟着页面一起缩（横屏、iPad），还是留在原地（竖屏手机）。每次开合前由窗口按此刻的布局定
    @ObservationIgnored var scalesChrome = false
    /// 页面画好了没有。没画好时缩略图一直盖着，不露出上一页的内容
    @ObservationIgnored var isPageDrawn = true {
        didSet {
            guard isPageDrawn != oldValue, isMounted, !isOpen else { return }
            if isPageDrawn { uncover() } else { hero.cover = 1 }
        }
    }

    func flight(of tab: UUID) -> OverviewFlight {
        if let flight = flights[tab] { return flight }
        let flight = OverviewFlight()
        flights[tab] = flight
        return flight
    }

    private var hero: OverviewFlight { heroID.map(flight(of:)) ?? OverviewFlight(at: .page) }
    /// 活的页面此刻该摆成什么样
    var page: OverviewFlight.Shown { isMounted ? hero.shown : .page }
    /// 缩略图还盖着、或者又要盖上
    var isCovered: Bool { isMounted && hero.cover > 0 }

    /// 这个标签页还在飞，网格里它那一格先空着
    func isAway(_ tab: UUID) -> Bool {
        guard !isFading else { return false }
        return tab == heroID ? !isLanded : flight(of: tab).shown.progress != 1
    }

    /// 画面逐帧报来此刻的样子
    func moved(_ flight: OverviewFlight, to shown: OverviewFlight.Shown) {
        guard flight.shown != shown else { return }
        flight.shown = shown
        settle()
    }

    /// 还开着这些标签页。飞到一半被关掉的不会再报到位，不等它
    func keep(_ tabs: Set<UUID>) {
        cards.keep(tabs)
        flights = flights.filter { tabs.contains($0.key) }
        settle()
    }

    /// 页面一直没画好，缩略图最多盖多久
    @ObservationIgnored var longestCover: Duration = .seconds(3)
    @ObservationIgnored private var starting: Task<Void, Never>?

    /// 跟上 `WindowModel.showsOverview`。
    func follow(isOpen: Bool, isPageDrawn: Bool) {
        starting?.cancel()
        let isLeavingOverview = isLanded
        self.isOpen = isOpen
        self.isPageDrawn = isPageDrawn
        if !isOpen { isLanded = false } else if !isMounted { mount() }
        starting = Task { [weak self] in
            // 卡片排出来才知道往哪儿缩、从哪儿放大，正常一两帧
            for _ in 0..<8 where self?.cardFrame == nil {
                try? await Task.sleep(for: .milliseconds(8))
            }
            guard !Task.isCancelled, let self else { return }
            // 半路掉头时不换画法，换了会跳
            if self.page.progress == 0 || self.page.progress == 1 {
                self.isFading = self.cardFrame == nil || UIAccessibility.isReduceMotionEnabled
            }
            self.animate(isOpen: isOpen, isLeavingOverview: isLeavingOverview)
            // 点过又马上点回去，页面还没动过，没有人再来报停稳
            self.settle()
            AccessibilityNotification.ScreenChanged().post()
            // 网页一直没画出来（出错、崩溃）：缩略图不能老盖着
            try? await Task.sleep(for: self.longestCover)
            if !Task.isCancelled, !isOpen, self.isCovered { self.uncover() }
        }
    }

    /// 总览从这个样子开始出来。
    private func mount() {
        let isReduced = UIAccessibility.isReduceMotionEnabled
        gridScale = isReduced ? 1 : 0.9
        flights = [:]
        if let heroID { flights[heroID] = OverviewFlight(at: .init(progress: 0, landingScale: gridScale, cover: 0)) }
        gridBlur = isReduced ? 0 : 16
        gridOpacity = Self.faintest
        isMounted = true
    }

    /// 弹簧的数值照 Safari：iOS 27.3 模拟器放慢 10 倍录下来，逐帧量四条边、模糊和不透明度再拟合，误差在 0.5pt 以内。
    private func animate(isOpen: Bool, isLeavingOverview: Bool) {
        func spring(_ response: Double, _ damping: Double = 1) -> Animation {
            isFading ? .easeInOut(duration: 0.25) : .spring(response: response, dampingFraction: damping)
        }
        let hero = hero
        // 只有返回时的当前标签页出来，别的都落回自己的卡片，不管它们原来往哪儿飞
        for flight in flights.values {
            if isOpen || flight !== hero {
                withAnimation(spring(0.37, 0.87)) { flight.progress = 1 }
                withAnimation(spring(0.65, 0.9)) { flight.landingScale = 1 }
                withAnimation(spring(0.175)) { flight.cover = 1 }
            } else {
                withAnimation(spring(0.337, 1.04)) { flight.progress = 0 }
                withAnimation(spring(0.337, 1.04)) { flight.landingScale = 1 }
                if isPageDrawn { uncover() }
            }
        }
        withAnimation(spring(0.65, 0.9)) { gridScale = isOpen || isFading ? 1 : 0.9 }
        withAnimation(spring(isOpen ? 0.4 : 0.46)) { gridBlur = isOpen || isFading ? 0 : 16 }
        // 返回时淡得很慢：主要靠页面盖住它
        withAnimation(spring(isOpen ? 0.4 : 1.06)) { gridOpacity = isOpen ? 1 : 0 }

        // 卡片里的顶栏和页面一起让给缩略图。留在原地的两条栏，从开好的总览返回时晚一点再出来，先让页面长大；
        // 半路掉头时不等：等的那一会儿旧弹簧还在走，刚点过的按钮会先接着淡掉再回来
        let chromeSpring = scalesChrome ? spring(0.175) : isOpen ? spring(0.36)
            : spring(0.337, 1.04).delay(isLeavingOverview && !isFading ? 0.1 : 0)
        withAnimation(chromeSpring) { chrome = isOpen ? 0 : 1 }
    }

    private func uncover() {
        withAnimation(.spring(response: 0.175, dampingFraction: 1)) { hero.cover = 0 }
    }

    /// 到了要去的那一头才收尾：都落进卡片了，或者当前标签页铺满了、把总览拿掉。
    private func settle() {
        guard isMounted else { return }
        if isOpen, !isLanded, flights.values.allSatisfy({ $0.shown.progress == 1 }) { isLanded = true }
        // 几条弹簧都走完才算。点开又马上点回去，页面可能一步没动，当场拿掉的话，手指正按着的「✓」也没了，这一下就丢了
        if !isOpen, page == .page {
            isMounted = false
            // 下次打开重新等卡片排出来：那时总览已经照起始的样子画过一帧，弹簧才有起点
            cards.forget()
        }
    }
}

private extension View {
    /// 正在进出的东西，出来了九成以上才接触摸，约 0.2 到 0.3 秒。卡片和换上来的页面、竖屏的地址栏在同一个地方，
    /// 连点两下卡片不拦的话，第二下会点进页面。
    func takesTouches(whenShown shown: CGFloat) -> some View { allowsHitTesting(shown > 0.9) }
}

private extension CGFloat {
    /// 从 `a` 走到 `b` 的那一段映射到 0...1，两头平缓
    func ramp(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let t = Swift.min(1, Swift.max(0, (self - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}

// MARK: - 半路掉头

/// 横屏、iPad 过渡途中切换按钮的点按区：摆在「✓」停稳的位置，自己不动，点一下就掉头（照 Safari）。停稳了由按钮自己接。
/// 过渡途中「标签页」跟着页面、「✓」跟着网格缩在半空，在停稳处点，它们自己接不全（docs/pitfalls/tabs-and-overview.md）。
/// 竖屏的两个按钮不挪地方，一直自己接。
struct OverviewTurnArea: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        let overview = model.overview
        GeometryReader { geometry in
            let origin = geometry.frame(in: .global).origin, area = overview.turnArea
            // 一直留在视图树里，只开关触摸：按下时还在动、抬起时停稳了，这时拿掉它，这一下就丢了
            Color.clear
                .frame(width: max(0, area.width), height: max(0, area.height))
                .contentShape(Rectangle())
                .onTapGesture { model.toggleTabOverview() }
                .position(x: area.midX - origin.x, y: area.midY - origin.y)
                .allowsHitTesting(overview.isMoving)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 页面这一层

/// 页面当卡片缩放。`thumbnail` 是它自己的缩略图：打开时很快盖住页面，返回时页面画好了就撤。
struct OverviewPageCard<Thumbnail: View>: ViewModifier {
    let overview: OverviewTransition
    let stage: OverviewStage
    let cardRadius: CGFloat
    /// 卡片上有没有「×」
    let isClosable: Bool
    let isPageDrawn: Bool
    @ViewBuilder let thumbnail: () -> Thumbnail

    /// 页面视图自己的左上角在窗口里的位置。竖屏手机的顶栏把它往下推了一截，还会随顶栏收起变，所以现量
    @State private var originInWindow: CGPoint?

    func body(content: Content) -> some View {
        let origin = originInWindow.map {
            CGPoint(x: $0.x - stage.originInWindow.x, y: $0.y - stage.originInWindow.y)
        } ?? stage.safeOrigin
        let card = overview.isFading ? nil : overview.cardFrame?.offsetBy(dx: -stage.originInWindow.x, dy: -stage.originInWindow.y)
        content
            .overlay(alignment: .topLeading) {
                if overview.isMounted {
                    thumbnail()
                        .frame(width: stage.content.width, height: stage.content.height)
                        .offset(x: stage.content.minX - origin.x, y: stage.content.minY - origin.y)
                        .modifier(OverviewCoverOpacity(overview: overview))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .modifier(PageRide(overview: overview) { shown in
                OverviewPageEffect(
                    progress: shown.progress,
                    stage: stage,
                    origin: origin,
                    card: card.map { stage.landing(on: $0, gridScale: shown.landingScale) },
                    pageRadius: overview.pageRadius,
                    cardRadius: cardRadius,
                    isClosable: isClosable,
                    isSelected: true,
                    isLanded: overview.isLanded
                )
            })
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { originInWindow = $0 }
            .onChange(of: isPageDrawn) { _, isDrawn in overview.isPageDrawn = isDrawn }
            // 缩略图还盖着时，底下是还没换掉的上一页
            .allowsHitTesting(!overview.isCovered)
    }
}

/// 活的页面自己不跑动画，照当前那张画面报来的样子摆，同一帧就跟上。
/// 要是让它自己跑，缩到一半换成另一张卡片时会从半空开始：不带动画地改值，打断不了正在走的弹簧。
private struct PageRide<Inner: ViewModifier>: ViewModifier {
    let overview: OverviewTransition
    let inner: (OverviewFlight.Shown) -> Inner
    func body(content: Content) -> some View { content.modifier(inner(overview.page)) }
}

/// 一个标签页的画面。弹簧在这里跑，逐帧报出去。当前标签页有活的页面贴着，它自己不画；别的标签页还没落回卡片时由它画，
/// 样子和页面缩到同一步时一样，只是画的是缩略图。
struct OverviewFlightView<Thumbnail: View>: View {
    let overview: OverviewTransition
    let tab: UUID
    let flight: OverviewFlight
    let stage: OverviewStage
    let cardRadius: CGFloat
    let isClosable: Bool
    @ViewBuilder let thumbnail: () -> Thumbnail

    var body: some View {
        Color.clear
            .modifier(Animated(of: flight, \.progress) { progress in
                Animated(of: flight, \.landingScale) { landingScale in
                    Animated(of: flight, \.cover) { cover in
                        Report(shown: .init(progress: progress, landingScale: landingScale, cover: cover)) { overview.moved(flight, to: $0) }
                    }
                }
            })
            .overlay(alignment: .topLeading) {
                if tab != overview.heroID, overview.isAway(tab), let card = overview.cards.frame(of: tab) {
                    thumbnail()
                        .frame(width: stage.content.width, height: stage.content.height)
                        .offset(x: stage.content.minX, y: stage.content.minY)
                        .frame(width: stage.size.width, height: stage.size.height, alignment: .topLeading)
                        .modifier(OverviewPageEffect(
                            progress: flight.shown.progress, stage: stage, origin: .zero,
                            card: stage.landing(on: card.offsetBy(dx: -stage.originInWindow.x, dy: -stage.originInWindow.y), gridScale: flight.shown.landingScale),
                            pageRadius: overview.pageRadius, cardRadius: cardRadius, isClosable: isClosable, isSelected: false, isLanded: false
                        ))
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct Report: ViewModifier {
        let shown: OverviewFlight.Shown
        let action: (OverviewFlight.Shown) -> Void
        // 一出现就先报一次：刚新建的标签页，画面进视图树以前可能已经定了要去哪儿，一上来就在终点，不会再动
        func body(content: Content) -> some View { content.onChange(of: shown, initial: true) { action($1) } }
    }
}

/// 把一个正在动的值逐帧交给 `inner`。几条弹簧一层套一层：放进同一个 `animatableData` 的话，后来的弹簧会把先来的也换掉。
private struct Animated<Root: Observable & AnyObject, Inner: ViewModifier>: ViewModifier {
    let root: Root
    let value: KeyPath<Root, CGFloat>
    let inner: (CGFloat) -> Inner

    init(of root: Root, _ value: KeyPath<Root, CGFloat>, inner: @escaping (CGFloat) -> Inner) {
        (self.root, self.value, self.inner) = (root, value, inner)
    }

    func body(content: Content) -> some View {
        content.modifier(PerFrame(value: root[keyPath: value], inner: inner))
    }

    private struct PerFrame: ViewModifier, Animatable {
        var value: CGFloat
        let inner: (CGFloat) -> Inner
        var animatableData: CGFloat {
            get { value }
            set { value = newValue }
        }

        func body(content: Content) -> some View { content.modifier(inner(value)) }
    }
}

/// 页面在某一帧的样子。
private struct OverviewPageEffect: ViewModifier {
    let progress: CGFloat
    let stage: OverviewStage
    /// 页面视图自己的左上角（舞台坐标）
    let origin: CGPoint
    let card: CGRect?
    let pageRadius: CGFloat
    let cardRadius: CGFloat
    let isClosable: Bool
    let isSelected: Bool
    let isLanded: Bool

    func body(content: Content) -> some View {
        let isAtRest = progress <= 0
        let place = OverviewCardPlacement(
            progress: progress, stage: stage, card: card, pageRadius: pageRadius, cardRadius: cardRadius
        )
        let clip = place.clip.offsetBy(dx: -origin.x, dy: -origin.y)
        content
            // 总览开好以后页面看不见，就不缩着了。这时转屏，顶栏会搬进、搬出这一层，`safeAreaBar` 底下的系统视图记着搬走那一刻的缩放，
            // 下次搬回来还照那个比例画，横屏的顶栏就缩在角上（iOS 27.3 模拟器）
            .modifier(CardTransform(
                scale: isLanded ? 1 : place.scale, offset: isLanded ? .zero : place.offset, origin: origin
            ).ignoredByLayout())
            // 只返回一个矩形或圆角矩形，落到图层上是圆角加裁切，不是遮罩层；平时只剩一个比屏幕大的矩形
            .clipShape(CardClip(
                rect: isAtRest || card == nil ? CGRect(x: -5000, y: -5000, width: 10000, height: 10000) : clip,
                radius: isAtRest || card == nil ? 0 : place.radius
            ))
            .background(alignment: .topLeading) {
                if !isAtRest, !isLanded, card != nil {
                    RoundedRectangle(cornerRadius: place.radius, style: .continuous)
                        .fill(Color(.systemBackground))
                        .overviewCardShadow(isSelected: isSelected)
                        .frame(width: clip.width, height: clip.height)
                        .offset(x: clip.minX, y: clip.minY)
                }
            }
            .overlay(alignment: .topLeading) {
                // 卡片的边框、「×」：移动途中就有细边（深色下全靠它分开），快落定时换成选中的蓝框
                if !isAtRest, !isLanded, card != nil {
                    ZStack(alignment: .topTrailing) {
                        OverviewCardBorder(isSelected: false, cornerRadius: place.radius)
                            .opacity(progress.ramp(0, 0.1))
                        if isSelected { OverviewCardBorder(isSelected: true, cornerRadius: place.radius).opacity(progress.ramp(0.7, 0.98)) }
                        if isClosable { OverviewCloseBadge().opacity(progress.ramp(0.5, 0.9)) }
                    }
                    .frame(width: clip.width, height: clip.height)
                    .offset(x: clip.minX, y: clip.minY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            // 没有卡片可以贴靠（减弱动态效果、排不出来）：原地淡出
            .opacity(isLanded ? 0 : (card == nil ? 1 - progress : 1))
            .takesTouches(whenShown: 1 - progress)
    }
}

private struct OverviewCoverOpacity: ViewModifier {
    let overview: OverviewTransition
    /// 先合成一整块再淡：不然底色和截图各自半透明，叠出一块偏白的矩形
    func body(content: Content) -> some View { content.compositingGroup().opacity(overview.page.cover) }
}

/// 以舞台左上角为原点缩放、平移。视图自己的左上角在舞台里的 `origin`。
private nonisolated struct CardTransform: GeometryEffect {
    var scale: CGFloat
    var offset: CGSize
    var origin: CGPoint

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: scale * origin.x + offset.width - origin.x,
            ty: scale * origin.y + offset.height - origin.y
        ))
    }
}

nonisolated struct CardClip: Shape {
    var rect: CGRect
    var radius: CGFloat

    func path(in _: CGRect) -> Path {
        radius > 0 ? Path(roundedRect: rect, cornerRadius: radius, style: .continuous) : Path(rect)
    }
}

// MARK: - 总览和两条栏

extension View {
    /// 总览这一层：从小一圈、模糊、透明到清楚。底色不在里面，它从第一帧起就不透明。
    /// `center`：绕哪一点缩放（这个视图自己的坐标）。
    func overviewReveal(_ overview: OverviewTransition, around center: CGPoint) -> some View {
        modifier(OverviewGridScale(overview: overview, center: center))
            .modifier(OverviewGridBlur(overview: overview))
            .modifier(OverviewGridOpacity(overview: overview))
    }

    /// 页面的顶栏、底栏按钮：打开总览时让开。`holdsToggle`：切换按钮在不在里面，竖屏手机的底栏才是。
    func overviewChrome(_ overview: OverviewTransition, _ style: OverviewChromeStyle, holdsToggle: Bool = false) -> some View {
        modifier(Animated(of: overview, \.chrome) { shown in
            OverviewChromeEffect(shown: shown, style: overview.isFading ? .fades : style, holdsToggle: holdsToggle && overview.isMoving)
        })
    }

    /// 总览的底栏（竖屏手机，在面板的胶囊里）：和页面的底栏按钮此消彼长。它不会被页面盖住，不能跟着总览那一层慢慢淡。
    func overviewControls(_ overview: OverviewTransition) -> some View {
        modifier(Animated(of: overview, \.chrome) { shown in
            OverviewChromeEffect(shown: 1 - shown, style: overview.isFading ? .fades : .blurs, holdsToggle: overview.isMoving)
        })
    }

    /// 还在飞的标签页，网格里它那一格先空着，落进来才显出来。
    func overviewSlot(_ overview: OverviewTransition, of tab: UUID) -> some View {
        opacity(overview.isAway(tab) ? 0 : 1)
    }

    /// 卡片的投影。飞着的页面和网格里的卡片用同一个，落定换过去时看不出来。
    func overviewCardShadow(isSelected: Bool) -> some View {
        shadow(color: .black.opacity(isSelected ? 0.18 : 0.10), radius: isSelected ? 12 : 7, y: isSelected ? 5 : 2)
    }
}

enum OverviewChromeStyle {
    /// 竖屏手机的顶栏：边淡边糊，往上飘一点
    case drifts
    /// 收在胶囊里的按钮：在原地边淡边糊
    case blurs
    /// 跟着卡片一起缩的顶栏：只淡
    case fades
}

private struct OverviewChromeEffect: ViewModifier {
    let shown: CGFloat
    let style: OverviewChromeStyle
    /// 正在过渡，而且装着切换按钮：不等它出来就接触摸，最淡也留一点，半路才能掉头。别的都等，竖屏的地址栏和第一排卡片在同一个地方
    let holdsToggle: Bool

    func body(content: Content) -> some View {
        let gone = 1 - shown
        content
            .modifier(CardTransform(
                scale: style == .drifts ? 1 + 0.05 * gone : 1,
                offset: CGSize(width: 0, height: style == .drifts ? -22 * gone : 0), origin: .zero
            ).ignoredByLayout())
            .blur(radius: style == .fades ? 0 : 4.5 * gone)
            .opacity(holdsToggle ? max(shown, OverviewTransition.faintest) : shown)
            .takesTouches(whenShown: holdsToggle ? 1 : shown)
    }
}

private struct OverviewGridScale: ViewModifier {
    let overview: OverviewTransition
    let center: CGPoint
    func body(content: Content) -> some View {
        content.modifier(ScaleAround(center: center, scale: overview.gridScale).ignoredByLayout())
    }
}

private struct OverviewGridBlur: ViewModifier {
    let overview: OverviewTransition
    func body(content: Content) -> some View { content.blur(radius: overview.gridBlur) }
}

private struct OverviewGridOpacity: ViewModifier {
    let overview: OverviewTransition
    func body(content: Content) -> some View {
        content.modifier(Animated(of: overview, \.gridOpacity) { OverviewGridFade(shown: $0) })
    }
}

private struct OverviewGridFade: ViewModifier {
    let shown: CGFloat
    func body(content: Content) -> some View { content.opacity(shown) }
}

private nonisolated struct ScaleAround: GeometryEffect {
    let center: CGPoint
    var scale: CGFloat
    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale, tx: center.x * (1 - scale), ty: center.y * (1 - scale)
        ))
    }
}
