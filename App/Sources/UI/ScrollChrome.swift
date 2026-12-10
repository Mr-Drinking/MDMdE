// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 滚动时顶栏跟着手指收起（Chrome 式，作者要求照抄 Chrome，2026-12-10）：
//   · 编辑器、预览把滚动视图的状态（按下、滚动、松手、停稳）报上来（ScrollChromeSample）；
//   · 进度由 MarkdownCore.ScrollChromeModel 算（移植自 Chromium 的 FullscreenModel），停稳后过半展开、否则收起；
//   · 进度每帧都变，放在单独的可观察对象里，只让顶栏读它，整页不跟着重算；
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

/// 顶栏收起进度。`progress` 每帧都变，只给顶栏读；`isCollapsed` 过半才变，给其余界面读。
@MainActor
@Observable
final class ScrollChromeState {
    /// 1 = 顶栏完全展开，0 = 完全收起
    private(set) var progress: CGFloat = 1
    /// 进度不到一半：顶栏算收起（横屏手机打字时顶栏固定收起，按这个判断）
    private(set) var isCollapsed = false

    @ObservationIgnored private var model = ScrollChromeModel(toolbarHeightDelta: 40)
    @ObservationIgnored private var snap: Snap?

    private struct Snap {
        static let duration = 0.28
        static let curve = UnitCurve.easeOut

        let from: CGFloat
        let to: CGFloat
        let start: CFTimeInterval

        func progress(at time: CFTimeInterval) -> CGFloat {
            let fraction = Self.curve.value(at: (time - start) / Self.duration)
            return from + (to - from) * CGFloat(fraction)
        }
    }

    /// 顶栏展开与收起的高度差变了（转屏、显示或隐藏标签条）。
    func setToolbarHeightDelta(_ delta: CGFloat) {
        guard delta > 1 else { return }
        model.toolbarHeightsDidChange(delta: Double(delta))
    }

    func handle(_ sample: ScrollChromeSample) {
        var presentedProgress: Double?
        if sample.phase == .dragBegan, let snap {
            presentedProgress = Double(snap.progress(at: CACurrentMediaTime()))
            self.snap = nil
        }
        let animated = model.handle(sample, presentedProgress: presentedProgress)
        publish(animated: animated)
    }

    /// 顶栏回到展开（点收起后的小胶囊、换文稿、换标签页）。
    func restore(animated: Bool = true) {
        model.resetForNavigation()
        if !animated { snap = nil }
        publish(animated: animated)
    }

    private func publish(animated: Bool) {
        let newProgress = CGFloat(model.progress)
        let newCollapsed = newProgress < 0.5
        guard newProgress != progress || newCollapsed != isCollapsed else { return }
        if animated {
            let now = CACurrentMediaTime()
            snap = Snap(from: snap?.progress(at: now) ?? progress, to: newProgress, start: now)
            withAnimation(.timingCurve(Snap.curve, duration: Snap.duration)) {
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

    var body: some View {
        TopChromeLayout(
            progress: forcedProgress ?? state.progress,
            isCompactHeight: isCompactHeight,
            onRestore: onRestore,
            onHeightDelta: state.setToolbarHeightDelta,
            expanded: expanded
        )
        .animation(.snappy(duration: 0.24), value: forcedProgress)
    }
}

private struct TopChromeLayout<Expanded: View>: View, Animatable {
    var progress: CGFloat
    let isCompactHeight: Bool
    let onRestore: () -> Void
    let onHeightDelta: (CGFloat) -> Void
    @ViewBuilder let expanded: () -> Expanded

    @State private var expandedHeight: CGFloat = 0
    @State private var collapsedHeight: CGFloat = 0

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let progress = min(1, max(0, progress))
        ZStack(alignment: .top) {
            expanded()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    expandedHeight = height
                    updateDelta()
                }
                // 收的时候往上缩一点、往上挪一点，收到一半时正好看不见（同 Chrome 顶栏收起时地址栏变小上移）。
                // 小胶囊从一半才开始出现：两个胶囊不同时露出来，原来收到四分之一才淡完，中间一段两个叠在一起（作者指出）
                .scaleEffect(0.9 + 0.1 * progress, anchor: .top)
                .offset(y: -(1 - progress) * 10)
                .opacity(Double(max(0, (progress - 0.5) / 0.5)))
                .allowsHitTesting(progress > 0.5)
                .accessibilityHidden(progress <= 0.5)

            MinimizedAddressPill(topPadding: isCompactHeight ? 8 : 2, onRestore: onRestore)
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
    }

    /// 滚过多少顶栏收完：取两种形态的高度差，至少 32pt（约等于 Chrome 在 iPhone 竖屏上顶栏展开与收起之差）。
    /// 窄屏两种顶栏的高度差较小，设下限以免手指一动就收完。
    private func updateDelta() {
        guard expandedHeight > 0, collapsedHeight > 0 else { return }
        onHeightDelta(max(32, expandedHeight - collapsedHeight))
    }
}
