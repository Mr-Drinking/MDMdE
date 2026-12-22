// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 系统查找负责匹配、着色和替换。编辑器铺满窗口，滚动到匹配处时要扣除键盘和查找栏。
import UIKit

final class FindModule: EditorModule {
    static let sessionDidChange = Notification.Name("MDMdE.findSessionDidChange")

    private unowned let textView: EditorTextView
    private var result: UITextRange?
    private var keyboardOverlap: CGFloat = 0
    private var topInset: CGFloat = 0
    private var viewportSize: CGSize = .zero
    /// 最近一次报告的查找会话状态（`sessionChanged(active:)`）。
    private var isSessionActive = false

    init(textView: EditorTextView) {
        self.textView = textView
    }

    func install() {
        textView.findModule = self
        textView.isFindInteractionEnabled = true
    }

    func teardown() {
        textView.findInteraction?.dismissFindNavigator()
        // 收起查找栏后系统异步回调 findInteraction(_:didEnd:)，那时 findModule 已经置空，「结束」就被吞了，
        // WorkspaceShell 的 findingEditor 一直以为还在查找（修复重构计划 2B）。会话还开着就在这里先补发
        if isSessionActive { sessionChanged(active: false) }
        textView.findModule = nil
        result = nil
    }

    func sessionChanged(active: Bool) {
        isSessionActive = active
        result = nil
        NotificationCenter.default.post(name: Self.sessionDidChange, object: textView, userInfo: ["active": active])
    }

    func forgetResult() {
        result = nil
    }

    func documentDidReload() {
        forgetResult()
    }

    /// 切换输入法、展开替换栏、顶上出来一条横幅时，系统不会再要求滚到同一个结果。只在可见区域改变时补一次。
    func viewportChanged(keyboardOverlap: CGFloat) {
        let topInset = textView.adjustedContentInset.top
        guard self.keyboardOverlap != keyboardOverlap || self.topInset != topInset || viewportSize != textView.bounds.size else { return }
        self.keyboardOverlap = keyboardOverlap
        self.topInset = topInset
        viewportSize = textView.bounds.size
        if let result { _ = reveal(result) }
    }

    func reveal(_ range: UITextRange) -> Bool {
        result = range
        let rect = textView.firstRect(for: range)
        guard !rect.isEmpty, !rect.isInfinite else { return false }
        // 键盘通知包含输入附件（查找栏），接实体键盘只剩附件时也看布局指南；同时扣除顶部悬浮玻璃栏安全距。
        let guide = textView.keyboardLayoutGuide.layoutFrame
        let covered = max(keyboardOverlap, textView.bounds.intersection(guide).height)
        let topInset = max(0, textView.adjustedContentInset.top)
        let bottomInset = max(covered, textView.adjustedContentInset.bottom)
        let minY = -textView.adjustedContentInset.top
        let maxY = max(minY, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
        let visibleTop = textView.contentOffset.y + topInset + 12
        let visibleBottom = textView.contentOffset.y + textView.bounds.height - bottomInset - 12
        if rect.minY < visibleTop {
            let targetY = min(maxY, max(minY, rect.minY - topInset - 16))
            textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: targetY), animated: false)
        } else if rect.maxY > visibleBottom {
            let targetY = min(maxY, max(minY, rect.maxY - (textView.bounds.height - bottomInset) + 16))
            textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: targetY), animated: false)
        }
        return true
    }
}
