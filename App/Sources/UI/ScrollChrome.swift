// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 滚动时顶栏跟着手指收起（Chrome 式，作者要求照抄 Chrome，2026-12-10）：
//   · 编辑器、预览把滚动视图的状态（按下、滚动、松手、停稳）报上来（ScrollChromeSample）；
//   · 进度由 MarkdownCore.ScrollChromeModel 算（移植自 Chromium 的 FullscreenModel，带向下起始死区），
//     再经 MarkdownCore.ScrollChromeDamper 限速平滑（慢拖 1:1 跟手，快拨封顶收起速率，停稳后过半展开、否则收起）；
//   · 进度每帧都变，放在单独的可观察对象里，只让顶栏读它，整页不跟着重算；
//   · 画面照 Safari「底部」模式（作者定，2026-12-13）：地址胶囊连续缩成顶上的小胶囊，不是两颗胶囊交替淡入淡出；
//   · 窄屏的常驻底栏不跟着收（作者定，2026-12-10，WorkspaceShell.persistentSheetVisible）。

import MarkdownCore
import SwiftUI
import UIKit

extension ScrollChromeSample {
    init(_ phase: Phase, scrollView: UIScrollView) {
        self.init(
            phase,
            source: ObjectIdentifier(scrollView),
            offsetY: Double(scrollView.contentOffset.y),
            topInset: Double(scrollView.adjustedContentInset.top),
            contentHeight: Double(scrollView.contentSize.height + scrollView.adjustedContentInset.bottom),
            viewportHeight: Double(scrollView.bounds.height)
        )
    }
}

extension UIScrollView {
    /// 竖着的滚动条两头离上下边多远。左右贴着边，横屏时刘海、灵动岛在右边就由系统整条挪到它左侧（同「文件」）。
    /// 系统肯挪，要开着自动调整，那样上下也会各加一份安全区，所以先减掉。两侧没有安全区时不用它（docs/pitfalls/layout-and-sizing.md）。
    func setVerticalIndicatorEnds(top: CGFloat, bottom: CGFloat) {
        let isAdjusted = safeAreaInsets.left > 0 || safeAreaInsets.right > 0, added = isAdjusted ? safeAreaInsets : .zero
        if automaticallyAdjustsScrollIndicatorInsets != isAdjusted { automaticallyAdjustsScrollIndicatorInsets = isAdjusted }
        let insets = UIEdgeInsets(top: max(0, top - added.top), left: 0, bottom: max(0, bottom - added.bottom), right: 0)
        let old = verticalScrollIndicatorInsets
        if abs(old.top - insets.top) > 0.5 || abs(old.bottom - insets.bottom) > 0.5 { verticalScrollIndicatorInsets = insets }
    }
}

/// 顶栏收起进度。慢拖时 `progress` 每帧直跟手指，快速拨动和松手吸附时由顶栏内的 `TimelineView` 按帧读 `presentedProgress(at:)`；
/// `isCollapsed` 过半才变，给其余界面读。
@MainActor
@Observable
final class ScrollChromeState {
    /// 1 = 顶栏完全展开，0 = 完全收起（静止或 1:1 慢拖时的进度）
    private(set) var progress: CGFloat = 1
    /// 进度不到一半：顶栏算收起（横屏手机打字时顶栏固定收起，按这个判断）
    private(set) var isCollapsed = false
    /// 正在播放限速追赶或松手吸附过渡：只有为 true 时顶栏内的 `TimelineView` 才按帧刷新
    private(set) var isAnimating = false

    @ObservationIgnored private var model = ScrollChromeModel()
    @ObservationIgnored private var damper = ScrollChromeDamper()
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var scheduledEndTime: Double?

    /// 顶栏展开与收起的高度差变了（转屏、显示或隐藏标签条）。
    func setToolbarHeightDelta(_ delta: CGFloat) {
        model.toolbarHeightsDidChange(delta: Double(delta))
    }

    /// 渲染帧要画的进度。动画中按 `date` 现算；静止或慢拖时读 `progress` 建立 SwiftUI 观察依赖。
    func presentedProgress(at date: Date) -> CGFloat {
        if isAnimating {
            return CGFloat(damper.presentedProgress(at: date.timeIntervalSinceReferenceDate))
        }
        return progress
    }

    func handle(_ sample: ScrollChromeSample) {
        let now = Date.now.timeIntervalSinceReferenceDate
        let presentedProgress: Double?
        if sample.phase == .dragBegan {
            presentedProgress = damper.takeOverIfAnimating(at: now)
        } else if sample.phase == .scrolled, damper.isAnimating(at: now) {
            presentedProgress = damper.presentedProgress(at: now)
        } else {
            presentedProgress = nil
        }
        let animated = model.handle(sample, presentedProgress: presentedProgress)
        damper.track(target: model.progress, animated: animated, at: now)
        syncState(at: now)
    }

    /// 顶栏回到展开（点收起后的小胶囊、换文稿、换标签页）。
    func restore(animated: Bool = true) {
        model.resetForNavigation()
        let now = Date.now.timeIntervalSinceReferenceDate
        if animated {
            damper.track(target: model.progress, animated: true, at: now)
        } else {
            damper.reset(to: model.progress)
        }
        syncState(at: now)
    }

    /// 顶栏停在展开或收起，滚动从这里重新起算：同一篇在编辑和预览之间切换，打字时固定收着的放开以后。
    func hold(collapsed: Bool) {
        model.hold(collapsed: collapsed)
        damper.reset(to: model.progress)
        syncState(at: Date.now.timeIntervalSinceReferenceDate)
    }

    /// 页面停稳了，从它此刻的位置接着听它滚。收不住的（停在最顶上、短得滚不动）展开。
    func settle(on sample: ScrollChromeSample) {
        let expands = model.settle(on: sample), now = Date.now.timeIntervalSinceReferenceDate
        if expands { damper.track(target: model.progress, animated: true, at: now) }
        syncState(at: now)
    }

    private func syncState(at now: Double) {
        let animating = damper.isAnimating(at: now)
        let targetProgress = CGFloat(damper.target)
        let targetCollapsed = targetProgress < 0.5
        if isCollapsed != targetCollapsed { isCollapsed = targetCollapsed }

        if animating {
            if !isAnimating { isAnimating = true }
            scheduleSettle(at: now)
        } else {
            cancelSettle()
            if progress != targetProgress { progress = targetProgress }
            if isAnimating { isAnimating = false }
        }
    }

    private func scheduleSettle(at now: Double) {
        let endTime = damper.estimatedEndTime
        if settleTask != nil, scheduledEndTime == endTime { return }
        cancelSettle()
        scheduledEndTime = endTime
        let delay = damper.remainingDuration(at: now) + 0.02
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.finishIfSettled()
        }
    }

    private func cancelSettle() {
        settleTask?.cancel()
        settleTask = nil
        scheduledEndTime = nil
    }

    private func finishIfSettled() {
        let now = Date.now.timeIntervalSinceReferenceDate
        let settleTime = max(now, damper.estimatedEndTime ?? now)
        damper.settle(at: settleTime)
        cancelSettle()
        let finalProgress = CGFloat(damper.target)
        let finalCollapsed = finalProgress < 0.5
        if progress != finalProgress { progress = finalProgress }
        if isCollapsed != finalCollapsed { isCollapsed = finalCollapsed }
        if isAnimating { isAnimating = false }
    }
}

/// 顶栏按收起进度连续变化（照 Safari「底部」模式）：地址胶囊就是同一颗玻璃，随进度连续缩小、挪到顶上正中，
/// 文件名一直看得见，前面的路径先淡出、收窄；两侧按钮和标签条跟着缩小、淡出（`topChromeAccessory()`）。
/// 整块的高度也在两种形态之间跟着变，顶栏后面的边缘虚化跟着变矮。
/// 只有这里读每帧都变的 `progress`，再经环境值交给顶栏里的控件，外面整页不跟着重算。
struct ProgressiveTopChrome<Expanded: View>: View {
    let state: ScrollChromeState
    /// 不跟着滚动走时固定的进度（编辑地址栏、起始页、打字时），nil 时跟着滚动
    let forcedProgress: CGFloat?
    let isCompactHeight: Bool
    let onRestore: () -> Void
    @ViewBuilder let expanded: () -> Expanded

    var body: some View {
        TimelineView(.animation(paused: forcedProgress != nil || !state.isAnimating)) { context in
            TopChromeLayout(
                progress: forcedProgress ?? state.presentedProgress(at: context.date),
                isCompactHeight: isCompactHeight,
                onRestore: onRestore,
                onHeightDelta: state.setToolbarHeightDelta,
                expanded: expanded
            )
            .animation(.snappy(duration: 0.24), value: forcedProgress)
        }
    }
}

/// 顶栏此刻收到哪一步，由 `TopChromeLayout` 每帧放进环境，地址胶囊和两侧按钮据此变形。
struct TopChromeMorph {
    /// 顶栏的坐标空间：地址胶囊在这里量自己的位置，再算往哪儿挪
    nonisolated static let space = "TopChromeMorph"

    /// 1 = 展开，0 = 收起（滚动模型给的进度，与滚动距离成正比）
    var progress: CGFloat
    /// 画面上收到哪一步：0 = 展开，1 = 收起。Safari 刚开始收得慢、后半程快，这里用先慢后快再慢的曲线
    var collapse: CGFloat
    /// 收起后小胶囊的顶边、高度（顶栏坐标）
    var collapsedTop: CGFloat
    var collapsedHeight: CGFloat
    /// 顶栏此刻的高度：展开时是展开高度，收起后是 `max(44, 留白 + 小胶囊 + 4)`，过渡帧在两者之间。
    /// 顶栏外面点不到（底下是正文），小胶囊的点按区要整个落在 [0, barHeight] 里（`TopChromeHitArea`）
    var barHeight: CGFloat
    /// 顶栏的宽度：小胶囊放在正中
    var chromeWidth: CGFloat
    /// 小胶囊能占的那一段（顶栏坐标的左右边界）：顶栏第一行让开窗口按钮（红绿灯）后剩下的部分。
    /// 居中会碰到红绿灯时，小胶囊往旁边让到刚好不碰
    var collapsedLane: ClosedRange<CGFloat>
    /// 点收起后的小胶囊：顶栏展开
    var restore: () -> Void

    /// 过半算收起：点胶囊展开顶栏，两侧按钮不再接收点按
    var isCollapsed: Bool { progress < 0.5 }

    static func collapse(forProgress progress: CGFloat) -> CGFloat {
        CGFloat(UnitCurve.easeInOut.value(at: Double(1 - min(1, max(0, progress)))))
    }
}

/// 顶栏第一行的中线（顶栏坐标），由地址胶囊报给 `TopChromeLayout`
nonisolated struct TopChromeFirstRowMidY: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension EnvironmentValues {
    /// 只有顶栏里有值；别处用到地址胶囊时保持展开的样子
    @Entry var topChromeMorph: TopChromeMorph?
}

extension View {
    /// 顶栏里地址胶囊以外的控件（两侧按钮、标签条）：顶栏收起时朝 `anchor` 缩小、淡出，
    /// 像 Safari「底部」模式里两侧按钮和工具行跟着主胶囊收走。
    func topChromeAccessory(anchor: UnitPoint = .center) -> some View {
        modifier(TopChromeAccessory(anchor: anchor))
    }
}

private struct TopChromeAccessory: ViewModifier {
    let anchor: UnitPoint
    @Environment(\.topChromeMorph) private var morph

    func body(content: Content) -> some View {
        let collapse = morph?.collapse ?? 0
        // 收到六成时已看不见，主胶囊后半程只剩自己在变
        let fade = max(0, 1 - collapse / 0.6)
        content
            .scaleEffect(1 - 0.3 * collapse, anchor: anchor)
            .opacity(Double(fade))
            .allowsHitTesting(!(morph?.isCollapsed ?? false))
            .accessibilityHidden(morph?.isCollapsed ?? false)
    }
}

private struct TopChromeLayout<Expanded: View>: View, Animatable {
    var progress: CGFloat
    let isCompactHeight: Bool
    let onRestore: () -> Void
    let onHeightDelta: (CGFloat) -> Void
    @ViewBuilder let expanded: () -> Expanded

    @State private var expandedSize: CGSize = .zero
    /// 顶栏第一行让开窗口按钮后剩下的那一段
    @State private var lane: ClosedRange<CGFloat> = 0...0
    /// 顶栏第一行的中线（地址胶囊报上来的），窗口按钮也在这条线上
    @State private var firstRowMidY: CGFloat = 0
    /// 收起后小胶囊的高度，随动态字体变，并设上限确保超大无障碍字号下收起高度始终小于展开高度。
    @ScaledMetric(relativeTo: .caption) private var scaledPillHeight: CGFloat = 30
    private var pillHeight: CGFloat { min(scaledPillHeight, 34) }

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private static var laneMargin: CGFloat { 14 }

    /// 小胶囊上方的留白：小胶囊和顶栏第一行同一条中线，所有设备一个规则（作者定，2026-12-13）。
    /// 窗口按钮（红绿灯）也在这条线上，Safari 收起后的小地址栏和它对齐。
    /// 原来按 iPhone 贴着安全区顶 2pt（横屏 8pt），比第一行中线高约 6pt；还没量到第一行时先用这个值
    private var collapsedTop: CGFloat {
        guard firstRowMidY > pillHeight / 2 else { return isCompactHeight ? 8 : 2 }
        return firstRowMidY - pillHeight / 2
    }

    /// 收起后顶栏的高度：留白 + 小胶囊 + 4pt，至少 44pt（小胶囊的点按区，见 `AddressCapsule`）
    private var collapsedHeight: CGFloat { max(44, collapsedTop + pillHeight + 4) }

    var body: some View {
        let progress = min(1, max(0, progress))
        let collapse = TopChromeMorph.collapse(forProgress: progress)
        let barHeight: CGFloat? = expandedSize.height > 0
            ? expandedSize.height - (expandedSize.height - collapsedHeight) * collapse
            : nil
        expanded()
            .environment(\.topChromeMorph, TopChromeMorph(
                progress: progress,
                collapse: collapse,
                collapsedTop: collapsedTop,
                collapsedHeight: pillHeight,
                barHeight: barHeight ?? collapsedHeight,
                chromeWidth: expandedSize.width,
                collapsedLane: lane,
                restore: onRestore
            ))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                expandedSize = size
                updateDelta()
            }
            .onChange(of: collapsedHeight) { _, _ in updateDelta() }
            .frame(height: barHeight, alignment: .top)
            .background(alignment: .top) {
                // 量小胶囊那一行能用多宽：和顶栏第一行（`topBarMargins`）一样让开窗口按钮。
                // 按整个顶栏居中时，窄窗口里或文件名长时小胶囊会压到红绿灯上
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                        let frame = proxy.frame(in: .named(TopChromeMorph.space))
                        return frame.minX...max(frame.minX, frame.maxX)
                    } action: { lane = $0 }
                    .padding(.horizontal, Self.laneMargin)
                    .containerCornerOffset(.horizontal, sizeToFit: true)
                    .accessibilityHidden(true)
            }
            .onPreferenceChange(TopChromeFirstRowMidY.self) { firstRowMidY = $0 }
            .coordinateSpace(.named(TopChromeMorph.space))
    }

    private func updateDelta() {
        guard expandedSize.height > 0 else { return }
        onHeightDelta(expandedSize.height - collapsedHeight)
    }
}
