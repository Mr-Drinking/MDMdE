// SPDX-License-Identifier: GPL-3.0-only AND BSD-3-Clause
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
//
// 滚动时顶栏跟着手指收起、展开的进度（Chrome 式）。作者要求照抄 Chrome（2026-12-10），
// 这里把 Chromium iOS 的全屏模型逐段移植成 Swift，取自 chromium/chromium 主干（2026-12-10）：
//   · ios/chrome/browser/fullscreen/ui_bundled/fullscreen_model.mm（FullscreenModel：基准位移、进度、方向反转、忽略回弹）；
//   · ios/chrome/browser/fullscreen/ui_bundled/legacy_fullscreen_mediator.mm（FullscreenModelScrollEventEnded：
//     松手后过半就展开，否则收起）。
// 斟酌的顶栏叠在内容上面，滚动视图不改大小，对应 Chromium 的「平滑滚动」分支（IsFullscreenSmoothScrollingSupported）。
// 没搬的：统计、功能开关（滚动阈值、变速）、缩放、强制全屏、「滚动时改滚动视图大小」那一路。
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

/// 顶栏收起进度：1 = 完全展开，0 = 完全收起。界面层把滚动视图的状态喂进来，按 `progress` 画顶栏，
/// 滚动结束时按 `setScrolling(false)` 返回的目标值做吸附动画，动画放完调 `animationEnded(withProgress:)`。
public struct ScrollChromeModel: Sendable {
    public enum ScrollDirection: Sendable, Equatable {
        case none, up, down
    }

    /// 1 = 顶栏完全展开，0 = 完全收起（Chromium 的 progress_）。
    public private(set) var progress: Double = 1
    /// 顶栏完全展开与收起的高度差（Chromium 的 get_toolbar_height_delta）：内容滚过这么多，顶栏从展开变成收起。
    public var toolbarHeightDelta: Double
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
    private var yContentOffset: Double = 0
    /// 算进度的基准位移；nan 表示还没有（Chromium 的 base_offset_ = NAN）。
    private var baseOffset: Double = .nan

    public init(toolbarHeightDelta: Double) {
        self.toolbarHeightDelta = toolbarHeightDelta
    }

    /// 内容放得下、不用收顶栏（Chromium 的 can_collapse_toolbar 取反）。
    public var canCollapseToolbar: Bool {
        contentHeight > scrollViewHeight + toolbarHeightDelta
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
        if yContentOffset == fromOffset {
            // 偏移没变（比如已经到底）
            setLastScrollDirection(.none)
        }
        switch actionForScroll(from: fromOffset) {
        case .updateBaseOffset:
            updateBaseOffset()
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
        guard delta != toolbarHeightDelta else { return }
        toolbarHeightDelta = delta
        baseOffset = .nan
    }

    /// 换了文稿、换了标签页：顶栏回到展开，基准位移作废（下次滚动重算）。
    public mutating func resetForNavigation() {
        progress = 1
        isScrolling = false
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
        // 忽略：顶上回弹、内容放得下还往上推、到底以后的回弹
        let scrollingContentDown = yContentOffset - fromOffset < 0
        let scrollingPastTop = yContentOffset <= -topInset
        let contentFits = contentHeight <= scrollViewHeight - topInset
        let wasScrolledToBottom = fromOffset + scrollViewHeight >= contentHeight
        if (scrollingPastTop && !scrollingContentDown)
            || (contentFits && !scrollingContentDown)
            || (wasScrolledToBottom && isScrolledToBottom) {
            return .ignore
        }
        return baseOffset.isNaN ? .updateBaseOffsetAndProgress : .updateProgress
    }

    /// FullscreenModel::SetLastScrollDirection：滚动方向一反转就从当前进度重新起算，往回滚顶栏立刻跟着出来。
    private mutating func setLastScrollDirection(_ direction: ScrollDirection) {
        guard direction != lastScrollDirection else { return }
        if lastScrollDirection != .none {
            updateBaseOffset()
        }
        lastScrollDirection = direction
    }

    /// FullscreenModel::UpdateBaseOffset（变速取 1）。
    private mutating func updateBaseOffset() {
        baseOffset = yContentOffset - (1 - progress) * toolbarHeightDelta
    }

    /// FullscreenModel::UpdateProgress。
    private mutating func updateProgress() {
        guard toolbarHeightDelta > 0 else { return }
        let delta = baseOffset - yContentOffset
        progress = min(1, max(0, 1 + delta / toolbarHeightDelta))
    }
}
