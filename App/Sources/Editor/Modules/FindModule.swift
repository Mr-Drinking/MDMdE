// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 系统查找负责匹配、着色和替换。编辑器铺满窗口，滚动到匹配处时要扣除键盘和查找栏。
import UIKit

final class FindModule: NSObject, EditorModule {
    static let sessionDidChange = Notification.Name("MDMdE.findSessionDidChange")
    /// 匹配处离顶栏、离键盘和查找栏至少空这么多。
    static let gap: CGFloat = 16

    private unowned let textView: EditorTextView
    /// 边排边挪的包在这里面，停稳了才往外报一次。
    private let scroll: (() -> Void) -> Void
    /// 把正文里的这个位置挪进视口、当场排好。已经排过的不动。
    private let bringIntoLayout: (Int) -> Void
    private var result: UITextRange?
    private var keyboardOverlap: CGFloat = 0
    /// 这次查找里最近一条键盘位置通知。
    private var keyboardNote: Notification?
    private var topInset: CGFloat = 0
    private var viewportSize: CGSize = .zero
    /// 最近一次报告的查找会话状态（`sessionChanged(active:)`）。
    private var isSessionActive = false

    init(textView: EditorTextView, scroll: @escaping (() -> Void) -> Void = { $0() }, bringIntoLayout: @escaping (Int) -> Void) {
        self.textView = textView
        self.scroll = scroll
        self.bringIntoLayout = bringIntoLayout
        super.init()
    }

    func install() {
        textView.findModule = self
        textView.isFindInteractionEnabled = true
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardDidChangeFrameNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved), name: name, object: nil)
        }
    }

    func teardown() {
        NotificationCenter.default.removeObserver(self)
        textView.findInteraction?.dismissFindNavigator()
        // 收起查找栏后系统异步回调 findInteraction(_:didEnd:)，那时 findModule 已经置空，「结束」就被吞了，
        // WorkspaceShell 的 findingEditor 一直以为还在查找（修复重构计划 2B）。会话还开着就在这里先补发
        if isSessionActive { sessionChanged(active: false) }
        textView.findModule = nil
        result = nil
    }

    /// 打开系统的查找栏。手机横屏只开「查找」一行：两行加上软键盘，顶栏下面就没有正文了。要替换，从查找栏的放大镜菜单里切。
    func present() {
        textView.findInteraction?.presentFindNavigator(showingReplace: textView.traitCollection.verticalSizeClass != .compact)
    }

    func sessionChanged(active: Bool) {
        isSessionActive = active
        // 带着上次的词重新打开，系统先滚到匹配处、后报开始：开始时不能清，不然接着出来的键盘和查找栏就盖在它上面
        if !active {
            result = nil
            keyboardNote = nil
        }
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

    @objc private func keyboardMoved(_ note: Notification) {
        guard isSessionActive else { return }
        keyboardNote = note
        if let result { _ = reveal(result) }
    }

    /// 键盘和查找栏盖住正文多高。查找栏落到底部以后再叫出软键盘、换成一行，布局指南会少算几十点，键盘通知报的是对的；
    /// 接着实体键盘时又可能一条通知都没有（docs/pitfalls/keyboard.md）。两个都看，取盖得多的。
    private var coveredHeight: CGFloat {
        guard let keyboardNote, let window = textView.window,
              let height = SoftwareKeyboard.coveredHeight(keyboardNote, in: window) else { return keyboardOverlap }
        return max(keyboardOverlap, height - (window.bounds.maxY - textView.convert(textView.bounds, to: nil).maxY))
    }

    /// 从大纲、「链接与引用」面板跳到的那几个字弹一下，用的就是「下一个结果」的黄色气泡。没在查找时系统过半秒自己收掉，不用管。
    /// 正在查找时不弹：气泡会一直留着，像是又找到了一处。
    func flash(_ range: NSRange) {
        guard !isSessionActive, let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length), let range = textView.textRange(from: start, to: end)
        else { return }
        // 系统会顺手把这几个字选中，接着打字就把标题覆盖了：插入点放回去
        let selection = textView.selectedRanges
        textView.decorate(foundTextRange: range, document: nil, usingStyle: .highlighted)
        textView.selectedRanges = selection
    }

    func reveal(_ range: UITextRange) -> Bool {
        result = range
        // 没排过版的段落坐标是估的，照着滚会停错地方：先挪过去排好再量
        bringIntoLayout(textView.offset(from: textView.beginningOfDocument, to: range.start))
        guard var target = offset(showing: range) else { return false }
        // 滚一点也会排到上面没排过的段落，高度从估的变成真的，匹配处跟着挪走（10万字长文差过八千多点）：当场排好再量，对到不再动为止
        if abs(target - textView.contentOffset.y) > 0.5 {
            scroll {
                for _ in 0..<6 {
                    textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: target), animated: false)
                    textView.layoutIfNeeded()
                    guard let next = offset(showing: range), abs(next - textView.contentOffset.y) > 0.5 else { break }
                    target = next
                }
            }
        }
        return true
    }

    /// 滚到哪儿，匹配处才不被顶栏、键盘和查找栏盖住；本来就露着的，就是现在这儿。量不出匹配处在哪时为 nil。
    private func offset(showing range: UITextRange) -> CGFloat? {
        let rect = textView.firstRect(for: range)
        guard !rect.isEmpty, !rect.isInfinite else { return nil }
        let inset = textView.adjustedContentInset, height = textView.bounds.height, y = textView.contentOffset.y
        let covered = max(coveredHeight, inset.bottom)
        // 横屏开着软键盘、又连「替换」一起显示时，顶栏和查找栏之间只剩一两点高：不留空了，先让开查找栏，匹配处贴着它的上沿
        let gap = min(Self.gap, max(0, (height - inset.top - covered - rect.height) / 2))
        let clearsBottom = rect.maxY + covered + gap - height, clearsTop = rect.minY - inset.top - gap
        let maxY = max(-inset.top, textView.contentSize.height - height + inset.bottom)
        return min(maxY, max(-inset.top, clearsBottom, min(clearsTop, y)))
    }
}
