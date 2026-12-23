// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 进出标签页总览的过渡（照 Safari，docs/safari-tabs.md「标签页总览」）：
//   · 总览垫在页面下面，从第一帧起就不透明；动的是活着的页面本身，不是截图：
//     打开时它缩进自己的卡片，返回时先无动画切好标签页，再从那张卡片里放大出来。iPad 的边栏全程不动；
//   · 横屏、iPad：页面连同顶栏一起当一张卡片缩；竖屏手机：只缩页面，顶栏和底栏留在原地，和总览的底栏互相模糊着换；
//   · 一样东西一条弹簧（`OverviewTransition.animate`）。半路点「完成」或又打开，各条弹簧接着现在的位置和速度走，不设阶段、不上锁；
//   · 只用不参与排版的变换（`ignoredByLayout`）：编辑器、预览的尺寸和安全区在过渡中不变，不会重排；
//   · 看得清、到位了才接触摸（`takesTouches`）：连点两下时，第二下不能落到刚换上来的东西上。
// 页面缩到某一步在哪儿、多大，由 MarkdownCore 的 OverviewGeometry.swift 算。

import MarkdownCore
import SwiftUI
import UIKit

// MARK: - 状态

/// 总览开合走到哪一步。每个窗口一份，转屏换布局时留着。
@MainActor
@Observable
final class OverviewTransition {
    // 正在动的值，各有各的弹簧。用它们的修饰符一个只读一个，几条弹簧才不会混在一起
    /// 页面缩到哪儿：0 = 铺满，1 = 落在自己的卡片上
    private(set) var progress: CGFloat = 0
    /// 页面往哪儿落：打开时网格从小变大，落点的中心跟着它走；返回时不跟
    private(set) var landingScale: CGFloat = 1
    /// 总览那一层（卡片、标题、按钮）的大小、模糊、不透明度
    private(set) var gridScale: CGFloat = 1
    private(set) var gridBlur: CGFloat = 0
    private(set) var gridOpacity: CGFloat = 0
    /// 页面自己的顶栏、底栏按钮：1 = 在，0 = 走了
    private(set) var chrome: CGFloat = 1
    /// 盖在页面上的缩略图有多实
    private(set) var cover: CGFloat = 0

    /// 总览那一层在不在视图树里。返回的动画走完才拿掉
    private(set) var isMounted = false
    /// 正往总览走（或已经到了）
    private(set) var isOpen = false
    /// 总览开好了，页面已经落进卡片，换成网格里真正的那一张
    private(set) var isLanded = false
    /// 不缩放，原地淡入淡出：开了「减弱动态效果」，或者排不出当前卡片在哪里
    private(set) var isFading = false
    /// 总览挂在哪儿：常规宽高（iPad）挂在详情列里，边栏在旁边照样能用；其余由外壳挂一份，手机横竖屏两套布局共用，
    /// 转屏时还是同一个网格，卡片自己走到新的位置（照 Safari）
    var isInDetailColumn = false
    /// 卡片在哪儿，两处各记各的：iPad 的窗口拉窄、拉宽时换地方挂，退场的那一个还会再报一次
    @ObservationIgnored private let hosts = (detailColumn: OverviewCards(), shell: OverviewCards())
    func cards(inDetailColumn: Bool) -> OverviewCards { inDetailColumn ? hosts.detailColumn : hosts.shell }
    /// 此刻挂着的那个总览的
    var cards: OverviewCards { cards(inDetailColumn: isInDetailColumn) }
    /// 当前标签页：打开时它缩进去，返回时它放大出来
    var heroID: UUID?
    /// 它的卡片在窗口里的位置，滚动、重排、转屏都跟着变。还没排出来时为 nil
    var cardFrame: CGRect? { cards.frame(of: heroID) }
    /// 窗口的圆角
    var pageRadius: CGFloat = 0

    /// 顶栏跟着页面一起缩（横屏、iPad），还是留在原地（竖屏手机）。每次开合前由窗口按此刻的布局定
    @ObservationIgnored var scalesChrome = false
    /// 页面画好了没有。没画好时缩略图一直盖着，不露出上一页的内容
    @ObservationIgnored var isPageDrawn = true {
        didSet {
            guard isPageDrawn != oldValue, isMounted, !isOpen else { return }
            if isPageDrawn { uncover() } else { cover = 1; isCovered = true }
        }
    }
    /// 缩略图还没有完全撤掉
    @ObservationIgnored private var isCovered = false
    /// 屏幕上的页面停在哪一头：0 = 铺满，1 = 在卡片里，还在路上为 nil。页面自己逐帧报（`OverviewPageCard`）。
    /// 收尾只看它：`progress` 一开始动就已经是终点的值，别的动画的完成通知又可能先到，看那两样会提前收，页面最后一截就跳过去了。
    @ObservationIgnored var restsAt: Int? = 0 {
        didSet { if restsAt != oldValue { settle() } }
    }

    /// 页面一直没画好，缩略图最多盖多久
    @ObservationIgnored var longestCover: Duration = .seconds(3)
    @ObservationIgnored private var starting: Task<Void, Never>?

    /// 跟上 `WindowModel.showsOverview`。
    func follow(isOpen: Bool, isPageDrawn: Bool) {
        starting?.cancel()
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
            if self.restsAt != nil {
                self.isFading = self.cardFrame == nil || UIAccessibility.isReduceMotionEnabled
            }
            self.animate(isOpen: isOpen)
            AccessibilityNotification.ScreenChanged().post()
            // 网页一直没画出来（出错、崩溃）：缩略图不能老盖着
            try? await Task.sleep(for: self.longestCover)
            if !Task.isCancelled, !isOpen, self.cover > 0 { self.uncover() }
        }
    }

    /// 总览从这个样子开始出来。
    private func mount() {
        let isReduced = UIAccessibility.isReduceMotionEnabled
        gridScale = isReduced ? 1 : 0.9
        landingScale = gridScale
        gridBlur = isReduced ? 0 : 16
        gridOpacity = 0
        isMounted = true
    }

    /// 弹簧的数值照 Safari：iOS 27.3 模拟器放慢 10 倍录下来，逐帧量四条边、模糊和不透明度再拟合，误差在 0.5pt 以内。
    private func animate(isOpen: Bool) {
        func spring(_ response: Double, _ damping: Double = 1) -> Animation {
            isFading ? .easeInOut(duration: 0.25) : .spring(response: response, dampingFraction: damping)
        }
        withAnimation(isOpen ? spring(0.37, 0.87) : spring(0.337, 1.04)) { progress = isOpen ? 1 : 0 }
        withAnimation(isOpen ? spring(0.65, 0.9) : spring(0.337, 1.04)) { landingScale = 1 }
        withAnimation(spring(0.65, 0.9)) { gridScale = isOpen || isFading ? 1 : 0.9 }
        withAnimation(spring(isOpen ? 0.4 : 0.46)) { gridBlur = isOpen || isFading ? 0 : 16 }
        // 返回时淡得很慢：主要靠页面盖住它
        withAnimation(spring(isOpen ? 0.4 : 1.06)) { gridOpacity = isOpen ? 1 : 0 }

        // 卡片里的顶栏和页面一起让给缩略图。留在原地的两条栏，返回时晚一点再出来，先让页面长大
        let chromeSpring = scalesChrome ? spring(0.175) : isOpen ? spring(0.36) : spring(0.337, 1.04).delay(isFading ? 0 : 0.1)
        withAnimation(chromeSpring) { chrome = isOpen ? 0 : 1 }

        if isOpen {
            isCovered = true
            withAnimation(spring(0.175)) { cover = 1 }
        } else if isPageDrawn {
            uncover()
        }
    }

    private func uncover() {
        withAnimation(.spring(response: 0.175, dampingFraction: 1), completionCriteria: .removed) {
            cover = 0
        } completion: { [weak self] in
            guard let self else { return }
            self.isCovered = self.cover > 0
            self.settle()
        }
    }

    /// 到了要去的那一头才收尾：落进卡片，或者回到页面、把总览拿掉。
    private func settle() {
        if restsAt == 1, isOpen { isLanded = true }
        if restsAt == 0, !isOpen, !isCovered {
            isMounted = false
            // 下次打开重新等卡片排出来：那时总览已经照起始的样子画过一帧，弹簧才有起点
            hosts.detailColumn.forget()
            hosts.shell.forget()
        }
    }
}

private extension View {
    /// 正在进出的东西，出来了九成以上才接触摸，约 0.2 到 0.3 秒。卡片、「＋」「✓」和换上来的页面、按钮在同一个地方，
    /// 连点两下不拦的话：点卡片会点进页面，点「标签页」会马上又点「完成」。
    func takesTouches(whenShown shown: CGFloat) -> some View { allowsHitTesting(shown > 0.9) }
}

private extension CGFloat {
    /// 从 `a` 走到 `b` 的那一段映射到 0...1，两头平缓
    func ramp(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let t = Swift.min(1, Swift.max(0, (self - a) / (b - a)))
        return t * t * (3 - 2 * t)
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
            .modifier(Animated(overview: overview, value: \.landingScale) { landingScale in
                Animated(overview: overview, value: \.progress) { progress in
                    OverviewPageEffect(
                        progress: progress,
                        stage: stage,
                        origin: origin,
                        card: card.map { stage.landing(on: $0, gridScale: landingScale) },
                        pageRadius: overview.pageRadius,
                        cardRadius: cardRadius,
                        isClosable: isClosable,
                        isLanded: overview.isLanded,
                        onRest: { overview.restsAt = $0 }
                    )
                }
            })
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { originInWindow = $0 }
            .onChange(of: isPageDrawn) { _, isDrawn in overview.isPageDrawn = isDrawn }
            // 缩略图还盖着时，底下是还没换掉的上一页
            .allowsHitTesting(overview.cover == 0)
    }
}

/// 把一个正在动的值逐帧交给 `inner`。几条弹簧一层套一层：放进同一个 `animatableData` 的话，后来的弹簧会把先来的也换掉。
private struct Animated<Inner: ViewModifier>: ViewModifier {
    let overview: OverviewTransition
    let value: KeyPath<OverviewTransition, CGFloat>
    let inner: (CGFloat) -> Inner

    func body(content: Content) -> some View {
        content.modifier(PerFrame(value: overview[keyPath: value], inner: inner))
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
    let isLanded: Bool
    let onRest: (Int?) -> Void

    func body(content: Content) -> some View {
        let isAtRest = progress <= 0
        let place = OverviewCardPlacement(
            progress: progress, stage: stage, card: card, pageRadius: pageRadius, cardRadius: cardRadius
        )
        let clip = place.clip.offsetBy(dx: -origin.x, dy: -origin.y)
        content
            .modifier(CardTransform(scale: place.scale, offset: place.offset, origin: origin).ignoredByLayout())
            // 只返回一个矩形或圆角矩形，落到图层上是圆角加裁切，不是遮罩层；平时只剩一个比屏幕大的矩形
            .clipShape(CardClip(
                rect: isAtRest || card == nil ? CGRect(x: -5000, y: -5000, width: 10000, height: 10000) : clip,
                radius: isAtRest || card == nil ? 0 : place.radius
            ))
            .background(alignment: .topLeading) {
                if !isAtRest, !isLanded, card != nil {
                    RoundedRectangle(cornerRadius: place.radius, style: .continuous)
                        .fill(Color(.systemBackground))
                        .overviewCardShadow(isSelected: true)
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
                        OverviewCardBorder(isSelected: true, cornerRadius: place.radius)
                            .opacity(progress.ramp(0.7, 0.98))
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
            .onChange(of: progress == 0 ? 0 : progress == 1 ? 1 : nil as Int?, initial: true) { onRest($1) }
    }
}

private struct OverviewCoverOpacity: ViewModifier {
    let overview: OverviewTransition
    /// 先合成一整块再淡：不然底色和截图各自半透明，叠出一块偏白的矩形
    func body(content: Content) -> some View { content.compositingGroup().opacity(overview.cover) }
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

private nonisolated struct CardClip: Shape {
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

    /// 页面的顶栏、底栏按钮：打开总览时让开。
    func overviewChrome(_ overview: OverviewTransition, _ style: OverviewChromeStyle) -> some View {
        modifier(Animated(overview: overview, value: \.chrome) { shown in
            OverviewChromeEffect(shown: shown, style: overview.isFading ? .fades : style)
        })
    }

    /// 总览的底栏（竖屏手机，在面板的胶囊里）：和页面的底栏按钮此消彼长。它不会被页面盖住，不能跟着总览那一层慢慢淡。
    func overviewControls(_ overview: OverviewTransition) -> some View {
        modifier(Animated(overview: overview, value: \.chrome) { shown in
            OverviewChromeEffect(shown: 1 - shown, style: overview.isFading ? .fades : .blurs)
        })
    }

    /// 当前标签页的缩略图：页面落进来以前先空着，由页面顶替。
    /// 不缩放时没有页面落进来，跟着别的卡片一起淡。
    func overviewHero(_ overview: OverviewTransition, isHero: Bool) -> some View {
        opacity(isHero && !overview.isLanded && !overview.isFading ? 0 : 1)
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

    func body(content: Content) -> some View {
        let gone = 1 - shown
        content
            .modifier(CardTransform(
                scale: style == .drifts ? 1 + 0.05 * gone : 1,
                offset: CGSize(width: 0, height: style == .drifts ? -22 * gone : 0), origin: .zero
            ).ignoredByLayout())
            .blur(radius: style == .fades ? 0 : 4.5 * gone)
            .opacity(shown)
            .takesTouches(whenShown: shown)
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
        content.modifier(Animated(overview: overview, value: \.gridOpacity) { OverviewGridFade(shown: $0) })
    }
}

private struct OverviewGridFade: ViewModifier {
    let shown: CGFloat
    func body(content: Content) -> some View { content.opacity(shown).takesTouches(whenShown: shown) }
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
