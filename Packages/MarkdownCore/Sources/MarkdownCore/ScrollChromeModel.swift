// SPDX-License-Identifier: GPL-3.0-only AND BSD-3-Clause
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
//
// 滚动时顶栏跟着手指收起、展开的进度（Chrome 式）。作者要求照抄 Chrome（2026-12-10），
// 这里把 Chromium iOS 的全屏模型逐段移植成 Swift，取自 chromium/chromium 主干（2026-12-10）：
//   · ios/chrome/browser/fullscreen/ui_bundled/fullscreen_model.mm（FullscreenModel：基准位移、进度、方向反转、忽略回弹）；
//   · ios/chrome/browser/fullscreen/ui_bundled/legacy_fullscreen_mediator.mm（停止滚动时吸附、在文末重新拖动时展开）；
//   · ios/chrome/browser/fullscreen/coordinator/fullscreen_mediator.mm（短内容只允许展开）。
// 斟酌的顶栏叠在内容上面，滚动视图不改大小，对应 Chromium 的「平滑滚动」分支（IsFullscreenSmoothScrollingSupported）。
// 没搬的：统计、变速、缩放、强制全屏、「滚动时改滚动视图大小」那一路。
// 起始死区（collapseThreshold）按本项目的收起节奏启用：顶栏完全展开时，往下滚先吃掉死区再开始缩，往回滚展开不设死区。
//
// 以下是 Chromium 的版权声明与许可证（BSD-3-Clause），移植的部分照它分发；全文另见 THIRD-PARTY-NOTICES.md：
//
// Copyright 2015 The Chromium Authors
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
//    * Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//    * Redistributions in binary form must reproduce the above
// copyright notice, this list of conditions and the following disclaimer
// in the documentation and/or other materials provided with the
// distribution.
//    * Neither the name of Google LLC nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

/// 一次滚动回调。内容高度含底部留白，顶部留白单独给出。
public struct ScrollChromeSample: Sendable {
    public enum Phase: Sendable {
        case dragBegan, scrolled, dragEnded, scrollEnded
    }

    public let phase: Phase
    public let source: ObjectIdentifier
    public let offsetY: Double
    public let topInset: Double
    public let contentHeight: Double
    public let viewportHeight: Double

    public init(
        _ phase: Phase, source: ObjectIdentifier, offsetY: Double,
        topInset: Double, contentHeight: Double, viewportHeight: Double
    ) {
        self.phase = phase
        self.source = source
        self.offsetY = offsetY
        self.topInset = topInset
        self.contentHeight = contentHeight
        self.viewportHeight = viewportHeight
    }
}

/// 顶栏收起进度：1 = 完全展开，0 = 完全收起。界面层用 `handle` 喂入滚动状态，按 `progress` 画顶栏。
public struct ScrollChromeModel: Sendable {
    public enum ScrollDirection: Sendable, Equatable {
        case none, up, down
    }

    /// 顶栏收完至少要滚这么远（不含起始死区）。
    /// 搭配默认 16pt 起始死区后，向下过半约 56pt、收完约 96pt，贴近 Safari 慢拖 30pt 仍展开、约 50pt 以上才收起的节奏；
    /// 往回滚展开不设死区，80pt 完全展开。
    public static let minimumCollapseDistance = 80.0
    /// 顶栏完全展开时往下滚的默认起始死区（pt）：Safari 慢拖 16pt 时顶栏完全不动（iOS 27.2 模拟器实测）。
    public static let defaultCollapseThreshold = 16.0

    /// 1 = 顶栏完全展开，0 = 完全收起（Chromium 的 progress_）。
    public private(set) var progress: Double = 1
    /// 顶栏从展开到完全收起所需的滚动距离（Chromium 的 get_toolbar_height_delta）。
    public var toolbarHeightDelta: Double
    /// 顶栏完全展开时，往下滚先吃掉的起始死区（pt）；往回滚展开不设死区。
    public var collapseThreshold: Double
    /// 内容顶部留白：滚到最顶时内容偏移是 -topInset（Chromium 的 top_inset_）。
    public var topInset: Double = 0
    /// 内容总高（Chromium 的 content_height_）。
    public var contentHeight: Double = 0
    /// 滚动视图可见高度（Chromium 的 scroll_view_height_）。
    public var scrollViewHeight: Double = 0
    /// 关掉时滚动只更新基准位移、不改进度（Chromium 的 enabled()，如编辑地址栏、弹出键盘时）。
    public var isEnabled = true

    public private(set) var lastScrollDirection: ScrollDirection = .none
    public private(set) var isScrolling = false
    public private(set) var isDragging = false
    private var scrollSource: ObjectIdentifier?
    private var yContentOffset: Double = 0
    /// 算进度的基准位移；nan 表示还没有（Chromium 的 base_offset_ = NAN）。
    private var baseOffset: Double = .nan

    public init(
        toolbarHeightDelta: Double = minimumCollapseDistance,
        collapseThreshold: Double = defaultCollapseThreshold
    ) {
        self.toolbarHeightDelta = toolbarHeightDelta
        self.collapseThreshold = max(0, collapseThreshold)
    }

    /// 返回这次进度变化是否要播动画。并排时，从开始拖动到惯性停下，只用发起滚动的那侧坐标。
    @discardableResult
    public mutating func handle(_ sample: ScrollChromeSample, presentedProgress: Double? = nil) -> Bool {
        if sample.phase != .dragBegan {
            if let scrollSource {
                guard sample.source == scrollSource else { return false }
            } else {
                guard sample.phase == .scrolled else { return false }
            }
        }

        topInset = sample.topInset
        contentHeight = sample.contentHeight
        scrollViewHeight = sample.viewportHeight
        switch sample.phase {
        case .dragBegan:
            scrollSource = sample.source
            // 接续另一侧惯性或吸附时，从手指碰到的偏移和屏幕上的进度重新起算。
            isDragging = false
            isScrolling = false
            if let presentedProgress { progress = min(1, max(0, presentedProgress)) }
            setYContentOffset(sample.offsetY)
            let opensAtBottom = isEnabled && progress == 0 && canCollapseToolbar && isScrolledToBottom
            if opensAtBottom { progress = 1 }
            setDragging(true)
            setScrolling(true)
            return opensAtBottom
        case .scrolled:
            if let presentedProgress,
               shouldAdoptPresentedProgress(presentedProgress, movingTo: sample.offsetY) {
                progress = min(1, max(0, presentedProgress))
                updateBaseOffset()
            }
            setYContentOffset(sample.offsetY)
            if !isScrolling, sample.offsetY <= -sample.topInset + 1, progress < 1 {
                resetForNavigation()
                return true
            }
        case .dragEnded:
            setDragging(false)
        case .scrollEnded:
            scrollSource = nil
            setDragging(false)
            if let target = setScrolling(false) {
                animationEnded(withProgress: target)
                return true
            }
        }
        return false
    }

    /// 可滚的距离足以跨过起始死区并收起顶栏。内容总高含底部留白，顶部留白另算。
    public var canCollapseToolbar: Bool {
        contentHeight + topInset - scrollViewHeight > toolbarHeightDelta + effectiveCollapseThreshold
    }

    /// 是否滚到了底（Chromium 平滑滚动分支的 is_scrolled_to_bottom，容差 1pt）。
    public var isScrolledToBottom: Bool {
        yContentOffset + scrollViewHeight >= contentHeight - 1
    }

    // MARK: - FullscreenModel::SetYContentOffset

    /// 内容偏移变了。
    public mutating func setYContentOffset(_ offset: Double) {
        let fromOffset = yContentOffset
        yContentOffset = offset
        let unchanged = yContentOffset == fromOffset
        if unchanged {
            // 偏移没变（比如已经到底或重复回调）：清掉方向，但不重置已消耗的起始死区
            lastScrollDirection = .none
        }
        switch actionForScroll(from: fromOffset) {
        case .updateBaseOffset:
            let preserveDeadzone = unchanged && isEnabled && isScrolling
                && toolbarHeightDelta > 0 && canCollapseToolbar
            updateBaseOffset(preservingDeadzone: preserveDeadzone)
        case .updateProgress:
            if yContentOffset > fromOffset {
                setLastScrollDirection(.down)
            } else if yContentOffset < fromOffset {
                setLastScrollDirection(.up)
            }
            updateProgress()
        case .updateBaseOffsetAndProgress:
            updateBaseOffset()
            updateProgress()
        case .ignore:
            break
        }
    }

    // MARK: - FullscreenModel::SetScrollViewIsScrolling + FullscreenModelScrollEventEnded

    /// 开始、结束滚动（含松手后的惯性）。结束时返回该吸附到的进度：过半展开（1），否则收起（0）。
    @discardableResult
    public mutating func setScrolling(_ scrolling: Bool) -> Double? {
        guard isScrolling != scrolling else { return nil }
        isScrolling = scrolling
        guard !scrolling else { return nil }
        return progress >= 0.5 ? 1 : 0
    }

    // MARK: - FullscreenModel::SetScrollViewIsDragging

    /// 手指按下、抬起。每次按下重算基准位移，从当前进度接着算。
    public mutating func setDragging(_ dragging: Bool) {
        guard isDragging != dragging else { return }
        isDragging = dragging
        if dragging {
            setLastScrollDirection(.none)
            updateBaseOffset()
        }
    }

    // MARK: - FullscreenModel::AnimationEndedWithProgress / ForceEnterFullscreen / ResetForNavigation

    /// 吸附动画放完。
    public mutating func animationEnded(withProgress value: Double) {
        progress = min(1, max(0, value))
    }

    /// 顶栏的高度变了（转屏、显示或隐藏标签条）：基准位移作废，下次滚动重算（FullscreenModel::ToolbarsHeightDidChange）。
    public mutating func toolbarHeightsDidChange(delta: Double) {
        let distance = max(Self.minimumCollapseDistance, delta)
        guard distance != toolbarHeightDelta else { return }
        toolbarHeightDelta = distance
        baseOffset = .nan
    }

    /// 换了文稿、换了标签页：顶栏回到展开，基准位移作废（下次滚动重算）。
    public mutating func resetForNavigation() {
        progress = 1
        isScrolling = false
        isDragging = false
        scrollSource = nil
        baseOffset = .nan
    }

    // MARK: - 内部（FullscreenModel 私有部分）

    private enum ScrollAction {
        case updateBaseOffset, updateProgress, updateBaseOffsetAndProgress, ignore
    }

    /// FullscreenModel::ActionForScrollFromOffset（平滑滚动分支）。
    private func actionForScroll(from fromOffset: Double) -> ScrollAction {
        // 只更新基准位移、不算进度：关着、不是用户滚动、没有可收的顶栏、偏移没变
        if !isEnabled || !isScrolling || toolbarHeightDelta == 0 || yContentOffset == fromOffset {
            return .updateBaseOffset
        }
        // 忽略：顶上回弹、短内容继续往下滚、到底以后的回弹
        let scrollingContentDown = yContentOffset - fromOffset < 0
        let scrollingPastTop = yContentOffset <= -topInset
        let wasScrolledToBottom = fromOffset + scrollViewHeight >= contentHeight
        if wasScrolledToBottom && isScrolledToBottom {
            return .ignore
        }
        if !scrollingContentDown {
            if scrollingPastTop { return .ignore }
            if !canCollapseToolbar { return .updateBaseOffset }
        }
        return baseOffset.isNaN ? .updateBaseOffsetAndProgress : .updateProgress
    }

    private var effectiveCollapseThreshold: Double {
        max(0, collapseThreshold)
    }

    /// 手指仍在屏幕上时，若追赶动画与当前滚动方向相反，从屏幕上的实际进度接手，避免顶栏逆着手指走。
    /// 惯性阶段（!isDragging）、顶底回弹区间与短页不接手，防止回弹打断收起或展开过渡。
    private func shouldAdoptPresentedProgress(_ presented: Double, movingTo offset: Double) -> Bool {
        guard isEnabled, isScrolling, isDragging, toolbarHeightDelta > 0 else { return false }
        guard offset != yContentOffset else { return false }
        let clamped = min(1, max(0, presented))
        let scrollingDown = offset > yContentOffset
        let reversesLag = (scrollingDown && clamped < progress) || (!scrollingDown && clamped > progress)
        guard reversesLag else { return false }
        let wasScrolledToBottom = yContentOffset + scrollViewHeight >= contentHeight
        let willBeAtBottom = offset + scrollViewHeight >= contentHeight - 1
        if wasScrolledToBottom && willBeAtBottom { return false }
        if scrollingDown, offset <= -topInset || !canCollapseToolbar { return false }
        return true
    }

    /// FullscreenModel::SetLastScrollDirection：滚动方向一反转就从当前进度重新起算，往回滚顶栏立刻跟着出来。
    private mutating func setLastScrollDirection(_ direction: ScrollDirection) {
        guard direction != lastScrollDirection else { return }
        let hadDirection = lastScrollDirection != .none
        lastScrollDirection = direction
        if hadDirection {
            updateBaseOffset()
        }
    }

    /// FullscreenModel::UpdateBaseOffset（变速取 1；展开态往下滚前加上起始死区）。
    private mutating func updateBaseOffset(preservingDeadzone: Bool = false) {
        if progress >= 1 && lastScrollDirection != .up {
            let threshold = effectiveCollapseThreshold
            if preservingDeadzone, !baseOffset.isNaN {
                baseOffset = min(max(baseOffset, yContentOffset), yContentOffset + threshold)
            } else {
                baseOffset = yContentOffset + threshold
            }
        } else {
            baseOffset = yContentOffset - (1 - progress) * toolbarHeightDelta
        }
    }

    /// FullscreenModel::UpdateProgress。
    private mutating func updateProgress() {
        guard toolbarHeightDelta > 0 else { return }
        let delta = baseOffset - yContentOffset
        progress = min(1, max(0, 1 + delta / toolbarHeightDelta))
    }
}
