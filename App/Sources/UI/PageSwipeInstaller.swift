// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
import UIKit
import WebKit

/// 在页面上左右滑动，跟手返回、前进：左右屏幕边缘，和整个内容区（只能往右滑返回）。
/// 什么样的滑动算数在 `MarkdownCore.PageSwipeRules`，这里只管装手势、和别的手势分先后。
struct PageSwipeInstaller: UIViewRepresentable {
    let canSwipeBack: Bool
    let canSwipeForward: Bool
    /// 内容区能不能右滑返回。编辑地址栏时不能：那时左缘滑是结束编辑，在搜索结果上横着划一下不该算。
    let allowsContentSwipe: Bool
    /// 顶栏此刻占到哪儿（离屏幕顶边）。内容区从它下面算起，在地址栏、标签条上横着划不返回。
    let contentTop: CGFloat
    /// 挡住系统分栏自己拉出边栏的手势，见 `SidebarBlocker`。外面套着分栏、又不该拉出边栏的布局用。
    var blocksSidebar = false
    let isBusy: Bool
    let onBegan: (PageSwipeRules.Start) -> Void
    /// 挪开了多少，往右为正
    let onChanged: (CGFloat) -> Void
    /// 放手了：手指多快，快慢的变化，往右为正
    let onEnded: (CGFloat, CGFloat) -> Void
    /// 没放手就被打断了：转屏、系统接走了触摸
    let onCancelled: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> HostProbeView {
        let view = HostProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onAttachHost = { [weak coordinator = context.coordinator] host in
            coordinator?.installRecognizers(on: host)
        }
        view.onWidthChange = { [weak coordinator = context.coordinator] in coordinator?.interrupt() }
        return view
    }

    func updateUIView(_ uiView: HostProbeView, context: Context) {
        context.coordinator.parent = self
        uiView.tryAttachNow()
        context.coordinator.updateEnabledState()
    }

    static func dismantleUIView(_ uiView: HostProbeView, coordinator: Coordinator) {
        coordinator.uninstallRecognizers()
    }

    final class HostProbeView: UIView {
        var onAttachHost: ((UIView) -> Void)?
        var onWidthChange: (() -> Void)?
        private var width: CGFloat = 0

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            tryAttachNow()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tryAttachNow()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            tryAttachNow()
            if bounds.width != width {
                width = bounds.width
                onWidthChange?()
            }
        }

        func tryAttachNow() {
            guard window != nil, let host = nearestHostingContainer() else { return }
            onAttachHost?(host)
        }

        /// 沿响应链找最近的视图控制器，手势挂在它的根视图上（规则 4：不按类名识别系统私有视图）。
        private func nearestHostingContainer() -> UIView? {
            var responder: UIResponder? = next
            while let current = responder {
                if let controller = current as? UIViewController {
                    return controller.view
                }
                responder = current.next
            }
            return window?.rootViewController?.view
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PageSwipeInstaller
        private weak var attachedView: UIView?
        private var recognizers: [(start: PageSwipeRules.Start, pan: UIPanGestureRecognizer)] = []
        private let blocker = SidebarBlocker()
        /// 手指真的动了、已经告诉页面开始了。横屏时一碰到边缘手势就开始，手指没动不能收键盘、露出上一页。
        private var isDragging = false
        private var pace = PageSwipeRules.Pace()

        init(_ parent: PageSwipeInstaller) {
            self.parent = parent
        }

        func installRecognizers(on host: UIView) {
            if attachedView === host { updateEnabledState(); return }
            uninstallRecognizers()

            let left = UIScreenEdgePanGestureRecognizer()
            left.edges = .left
            let right = UIScreenEdgePanGestureRecognizer()
            right.edges = .right
            // 单指、触控板连续滚动也算，照系统的整页返回
            let content = UIPanGestureRecognizer()
            content.maximumNumberOfTouches = 1
            content.allowedScrollTypesMask = .continuous

            recognizers = [(.leftEdge, left), (.rightEdge, right), (.content, content)]
            for (_, pan) in recognizers {
                // 不接 Apple Pencil，照系统的返回手势：随手写时从左往右的一笔不能当成返回
                pan.allowedTouchTypes = [UITouch.TouchType.direct, .indirect, .indirectPointer].map { NSNumber(value: $0.rawValue) }
                pan.addTarget(self, action: #selector(handlePan(_:)))
                pan.delegate = self
                host.addGestureRecognizer(pan)
            }
            blocker.delegate = self
            host.addGestureRecognizer(blocker)
            attachedView = host
            updateEnabledState()
        }

        func uninstallRecognizers() {
            for (_, pan) in recognizers { attachedView?.removeGestureRecognizer(pan) }
            attachedView?.removeGestureRecognizer(blocker)
            recognizers = []
            attachedView = nil
            // 滑到一半，页面被拆掉了。也算打断，不然那一次收不了尾，以后再也滑不动
            cancelDragging()
        }

        /// 滑到一半，页面的宽度变了（转屏、拉窄拉宽、开关边栏）：挪开的那段路不作数了，当成打断。
        /// 手势关一下再打开，系统就不再把还按着的这根手指算进来，抬起来重新按才是下一次。
        func interrupt() {
            guard isDragging else { return }
            for (_, pan) in recognizers { pan.isEnabled = false }
            updateEnabledState()
            cancelDragging()
        }

        private func cancelDragging() {
            guard isDragging else { return }
            isDragging = false
            parent.onCancelled()
        }

        func updateEnabledState() {
            for (start, pan) in recognizers { pan.isEnabled = isEnabled(start) }
            blocker.isEnabled = parent.blocksSidebar
        }

        private func isEnabled(_ start: PageSwipeRules.Start) -> Bool {
            switch start {
            case .leftEdge: parent.canSwipeBack
            case .rightEdge: parent.canSwipeForward
            case .content: parent.canSwipeBack && parent.allowsContentSwipe
            }
        }

        private func start(of recognizer: UIGestureRecognizer) -> PageSwipeRules.Start? {
            recognizers.first { $0.pan === recognizer }?.start
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === blocker { return true }
            guard !parent.isBusy, let start = start(of: gestureRecognizer), isEnabled(start),
                  let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            if start == .content, pan.location(in: view).y < parent.contentTop { return false }
            let velocity = pan.velocity(in: view), translation = pan.translation(in: view)
            return PageSwipeRules.begins(from: start, .init(
                velocityX: velocity.x, velocityY: velocity.y, translationX: translation.x, translationY: translation.y
            ))
        }

        /// 预览里的音视频整块让给它。在进度条上横着拖，WebKit 不会替它挡住别的手势，页面会跟着一起滑走
        /// （WebKit 关掉自己的整页右滑也是因为这个，bug 295448），所以手指落在上面就不接。
        /// 设置里的开关、输入框也一样：往右拨是打开开关，在字上横着拖是挪光标。
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard start(of: gestureRecognizer) == .content else { return true }
            var view = touch.view
            while let current = view, !(current is WKWebView) {
                if current is UISwitch || current is UITextField { return false }
                view = current.superview
            }
            guard let webView = view as? WKWebView, let preview = webView.navigationDelegate as? GFMPreviewWebView.Coordinator else { return true }
            return !preview.hasMedia(at: touch.location(in: webView.scrollView))
        }

        /// 起手的地方能横着滚（宽表格、长代码、标签条）：等它的滚动失败了才轮到返回，它一滚就不返回。
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard start(of: gestureRecognizer) == .content,
                  let scroll = otherGestureRecognizer.view as? UIScrollView,
                  otherGestureRecognizer === scroll.panGestureRecognizer, scroll.isScrollEnabled else { return false }
            let insets = scroll.adjustedContentInset
            return PageSwipeRules.scrollsHorizontally(
                contentWidth: scroll.contentSize.width,
                visibleWidth: scroll.bounds.width - insets.left - insets.right,
                alwaysBounces: scroll.alwaysBounceHorizontal
            )
        }

        /// 边缘起手时别的拖动都等它失败。内容区不用：竖着滚的视图不接横着的拖动，两边不抢，
        /// 让滚动去等的话，每次上下滚都要晚一点才开始。
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer === blocker { return belongsToSplitView(otherGestureRecognizer) }
            guard let start = start(of: gestureRecognizer), start != .content, isEnabled(start),
                  self.start(of: otherGestureRecognizer) == nil else { return false }
            return otherGestureRecognizer is UIPanGestureRecognizer || otherGestureRecognizer is UISwipeGestureRecognizer
        }

        /// 系统分栏的手势都挂在分栏里、包着这一页的那几层上。
        private func belongsToSplitView(_ other: UIGestureRecognizer) -> Bool {
            guard let host = attachedView, let view = other.view, view !== host, host.isDescendant(of: view) else { return false }
            let split = sequence(first: host as UIResponder, next: \.next).lazy.compactMap { $0 as? UISplitViewController }.first
            return split.map { view.isDescendant(of: $0.view) } ?? false
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view, let start = start(of: pan) else { return }
            let x = pan.translation(in: view).x, velocity = pan.velocity(in: view).x
            let offset = start == .rightEdge ? min(0, x) : max(0, x)

            switch pan.state {
            case .began, .changed:
                if pan.state == .began { pace = .init() }
                pace.moved(at: CACurrentMediaTime(), velocity: velocity)
                if !isDragging {
                    guard offset != 0 || start == .content else { return }
                    isDragging = true
                    parent.onBegan(start)
                }
                parent.onChanged(offset)
            case .ended where isDragging:
                isDragging = false
                parent.onChanged(offset)
                parent.onEnded(velocity, pace.acceleration)
            case .cancelled, .failed:
                cancelDragging()
            default:
                break
            }
        }
    }
}

/// 挡住系统分栏拉出边栏的手势。竖屏手机、窄窗口也套着分栏，边栏是空的，拉出来是一块盖住页面的白板。
/// 手指一落下它就开始，什么也不做，也不妨碍别的手势；分栏的手势要等它失败，等不到，这一次就作罢。
///
/// 不能只靠抢在前面：自己的手势有不接的时候（斜着滑、上一次还没滑完），一放过去就轮到分栏。
/// `UISplitViewController.presentsWithGesture` 设成 false 也拦不住，翻几页以后会变回 true（iOS 27.3 模拟器）。
private final class SidebarBlocker: UIGestureRecognizer {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible { state = .began }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(event, as: .ended) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(event, as: .cancelled) }

    /// 几根手指都抬起来才算完
    private func finish(_ event: UIEvent, as end: State) {
        let remaining = event.touches(for: self)?.contains { $0.phase != .ended && $0.phase != .cancelled } ?? false
        if !remaining { state = end }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
