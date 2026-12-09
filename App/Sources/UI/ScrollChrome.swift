// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 滚动时顶栏跟着手指收起（Chrome 式，作者要求照抄 Chrome，2026-12-10）：
//   · 编辑器、预览把滚动视图的状态（按下、滚动、松手、停稳）报上来（ScrollChromeSample）；
//   · 进度由 MarkdownCore.ScrollChromeModel 算（移植自 Chromium 的 FullscreenModel），停稳后过半展开、否则收起；
//   · 进度每帧都变，放在单独的可观察对象里，只让顶栏读它，整页不跟着重算；
//   · 进度过了一半，窄屏的常驻底栏整块滑走（底栏是系统 sheet，不能跟手挪，作者定）。

import MarkdownCore
import SwiftUI
import UIKit

/// 编辑器、预览报上来的一次滚动状态。
struct ScrollChromeSample {
    enum Phase {
        /// 手指按下开始拖
        case dragBegan
        /// 内容偏移变了（拖动中、惯性中，或程序滚动）
        case scrolled
        /// 手指抬起（之后可能还有惯性）
        case dragEnded
        /// 停稳了（抬手时没有惯性，或惯性放完）
        case scrollEnded
    }

    let phase: Phase
    /// 内容偏移（UIScrollView.contentOffset.y），滚到最顶是 -topInset
    let offsetY: CGFloat
    let topInset: CGFloat
    /// 内容总高，含底部留白：滚到底时 offsetY + viewportHeight == contentHeight
    let contentHeight: CGFloat
    let viewportHeight: CGFloat

    init(_ phase: Phase, scrollView: UIScrollView) {
        self.phase = phase
        offsetY = scrollView.contentOffset.y
        topInset = scrollView.adjustedContentInset.top
        contentHeight = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom
        viewportHeight = scrollView.bounds.height
    }
}

/// 顶栏收起进度。`progress` 每帧都变，只给顶栏读；`isCollapsed` 过半才变，给底栏和其余界面读。
@MainActor
@Observable
final class ScrollChromeState {
    /// 1 = 顶栏完全展开，0 = 完全收起
    private(set) var progress: CGFloat = 1
    /// 进度不到一半：顶栏算收起，窄屏底栏滑走
    private(set) var isCollapsed = false

    @ObservationIgnored private var model = ScrollChromeModel(toolbarHeightDelta: 40)

    /// 顶栏展开与收起的高度差变了（转屏、显示或隐藏标签条）。
    func setToolbarHeightDelta(_ delta: CGFloat) {
        guard delta > 1 else { return }
        model.toolbarHeightsDidChange(delta: Double(delta))
    }

    /// 处理一次滚动。`isEnabled` 为 false 时（编辑地址栏、弹出键盘、起始页）只跟着记位置，不收顶栏。
    func handle(_ sample: ScrollChromeSample, isEnabled: Bool) {
        model.topInset = Double(sample.topInset)
        model.contentHeight = Double(sample.contentHeight)
        model.scrollViewHeight = Double(sample.viewportHeight)
        model.isEnabled = isEnabled
        switch sample.phase {
        case .dragBegan:
            model.setYContentOffset(Double(sample.offsetY))
            model.setDragging(true)
            model.setScrolling(true)
        case .scrolled:
            model.setYContentOffset(Double(sample.offsetY))
            // 程序滚到了最顶（点状态栏回到顶部、跳到开头）：顶栏跟着展开
            if !model.isScrolling, sample.offsetY <= -sample.topInset + 1, model.progress < 1 {
                restore()
                return
            }
        case .dragEnded:
            model.setDragging(false)
        case .scrollEnded:
            model.setDragging(false)
            if let target = model.setScrolling(false) {
                model.animationEnded(withProgress: target)
                publish(animated: true)
                return
            }
        }
        publish(animated: false)
    }

    /// 顶栏回到展开（点收起后的小胶囊、换文稿、换标签页）。
    func restore(animated: Bool = true) {
        model.resetForNavigation()
        publish(animated: animated)
    }

    private func publish(animated: Bool) {
        let newProgress = CGFloat(model.progress)
        let newCollapsed = newProgress < 0.5
        guard newProgress != progress || newCollapsed != isCollapsed else { return }
        if animated {
            withAnimation(.snappy(duration: 0.28)) {
                progress = newProgress
                isCollapsed = newCollapsed
            }
        } else {
            progress = newProgress
            if newCollapsed != isCollapsed { isCollapsed = newCollapsed }
        }
    }
}

/// 顶栏按收起进度连续变化（Chrome 式）：展开的那一套（地址栏、标签条）随进度缩小、上移、淡出，
/// 收起后的小胶囊随进度淡入；整块的高度也在两者之间跟着变，顶栏后面的边缘虚化跟着变矮。
/// 只有这里读每帧都变的 `progress`，外面整页不跟着重算。
struct ProgressiveTopChrome<Expanded: View>: View {
    let state: ScrollChromeState
    /// 不跟着滚动走时固定的进度（编辑地址栏、起始页、打字时），nil 时跟着滚动
    let forcedProgress: CGFloat?
    let isCompactHeight: Bool
    let onRestore: () -> Void
    @ViewBuilder let expanded: () -> Expanded

    @State private var expandedHeight: CGFloat = 0
    @State private var collapsedHeight: CGFloat = 0

    var body: some View {
        let progress = min(1, max(0, forcedProgress ?? state.progress))
        ZStack(alignment: .top) {
            expanded()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    expandedHeight = height
                    updateDelta()
                }
                // 收的时候往上缩一点、往上挪一点，收到四分之一时已经看不见（同 Chrome 顶栏收起时地址栏变小上移）
                .scaleEffect(0.9 + 0.1 * progress, anchor: .top)
                .offset(y: -(1 - progress) * 10)
                .opacity(Double(max(0, (progress - 0.25) / 0.75)))
                .allowsHitTesting(progress > 0.5)
                .accessibilityHidden(progress <= 0.5)

            MinimizedAddressPill(onRestore: onRestore)
                .padding(.top, isCompactHeight ? 8 : 2)
                .padding(.bottom, 4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    collapsedHeight = height
                    updateDelta()
                }
                // 收过一半才开始出现
                .scaleEffect(0.92 + 0.08 * (1 - progress), anchor: .top)
                .opacity(Double(max(0, (0.5 - progress) / 0.5)))
                .allowsHitTesting(progress <= 0.5)
                .accessibilityHidden(progress > 0.5)
        }
        .frame(height: expandedHeight > 0 ? collapsedHeight + (expandedHeight - collapsedHeight) * progress : nil, alignment: .top)
        .animation(.snappy(duration: 0.24), value: forcedProgress)
    }

    /// 滚过多少顶栏收完：取两种形态的高度差，至少 32pt（约等于 Chrome 在 iPhone 竖屏上顶栏展开与收起之差）。
    /// 斟酌的顶栏只差约 22pt，照实算的话手指一动就收完了
    private func updateDelta() {
        guard expandedHeight > 0, collapsedHeight > 0 else { return }
        state.setToolbarHeightDelta(max(32, expandedHeight - collapsedHeight))
    }
}
