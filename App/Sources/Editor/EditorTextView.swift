// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 薄文本视图子类（ADR-012）：
// 只做必须由 UITextView 子类覆写的事：
//   1. 正文的行比字高出一截，把系统光标缩回字本身的高度（实验 01 经验）；
//   2. 转发 iOS 27 原生 NSTextViewportLayoutControllerDelegate 回调给行号、滚动锚定模块（一律调用 super）；
//   3. 转发 paste(_:) 给粘贴辅助模块（选中文字粘贴网址自动变 Markdown 链接，粘贴图片和文件存附件文件夹），
//      剪贴板里只有图片或文件时也放行「粘贴」；
//   4. 转发系统查找会话的开始与结束，系统要滚到光标、匹配处时先问光标、查找模块；
//   5. 外接键盘的 Shift+Tab 转给列表模块，光标不在列表项上时不拦；写链接时的候选开着，上下键、Esc 这些转给补全模块；
//   6. 报出去的选区矩形、按坐标找字先问按坐标找字模块。

import MarkdownCore
import UIKit
import UniformTypeIdentifiers

/// 供行号等模块接收 iOS 27 TextKit 2 视口布局事件。
@MainActor
protocol EditorViewportObserver: AnyObject {
    func viewportWillLayout(_ controller: NSTextViewportLayoutController)
    func viewport(_ controller: NSTextViewportLayoutController, didConfigure fragment: NSTextLayoutFragment)
    func viewportDidLayout(_ controller: NSTextViewportLayoutController)
}

final class EditorTextView: UITextView {
    /// 正文一行多高，由样式模块给。光标多长、文末的空行多高都照它算。
    var bodyLineHeight: CGFloat = 0

    /// 视口布局观察者（通常为 LineNumberModule），弱引用避免循环持有。
    weak var viewportObserver: EditorViewportObserver?

    /// 拦截自定义粘贴（返回 true 表示已消费；返回 false 走系统默认粘贴）。
    var onCustomPaste: (() -> Bool)?

    /// 剪贴板里只有图片或文件（视频、PDF……）时也给「粘贴」（由粘贴辅助模块打开，交给它的粘贴代理存进附件文件夹）。
    var acceptsFilePaste = false

    /// 最近一次从键盘快捷栏（iPad 键盘上方那一排）的「粘贴」按钮粘贴的时间。这个按钮不让 App 读剪贴板里的图片
    /// （读取报未授权；长按菜单里的「粘贴」和 ⌘V 可以，iOS 27.2 iPad 模拟器），读不出来时据此给出改用的办法。
    private(set) var lastShortcutsBarPasteDate: Date?

    /// 正在执行「粘贴」命令。系统在这里面逐项交给粘贴代理；代理自己分不出内容是粘贴的，还是拖进来的。
    private(set) var isPerformingPaste = false

    /// 拦截自定义拷贝（默认写作模式拷贝富文本，行号源码模式拷贝原文本）。
    var onCustomCopy: (() -> Bool)?

    /// 拦截自定义剪切（与拷贝遵循相同模式，删除选区自然进入撤销栈）。
    var onCustomCut: (() -> Bool)?

    /// 外接键盘 ⌘B、⌘I：系统「格式」菜单发来的 toggleBoldface: / toggleItalics:，改为插入 Markdown 标记。
    var onToggleBoldface: (() -> Void)?
    var onToggleItalics: (() -> Void)?

    /// 外接键盘 ⌘W（系统「关闭」命令 performClose:）：照 Safari 的习惯先关标签页，最后一个才关窗口。
    var onPerformClose: (() -> Void)?

    /// 读取首个主选区（使用 iOS 26+ selectedRanges，避开将来弃用的 selectedRange）。
    var primarySelectedRange: NSRange {
        get {
            selectedRanges.first ?? NSRange(location: 0, length: 0)
        }
        set {
            let maxLen = textStorage.length
            let loc = min(max(0, newValue.location), maxLen)
            let len = min(max(0, newValue.length), maxLen - loc)
            selectedRanges = [NSRange(location: loc, length: len)]
        }
    }

    /// 还没上屏的字，到插入点为止（日文变换时选中了一段的，到那一段末尾）。英文键盘的灰字预测也是系统标记着的文字（`markedTextRange`），
    /// 但它在插入点后面，不算正在组字。
    var composedRange: NSRange? {
        guard let marked = markedTextRange else { return nil }
        let start = offset(from: beginningOfDocument, to: marked.start), caret = NSMaxRange(primarySelectedRange)
        return start < caret ? NSRange(location: start, length: caret - start) : nil
    }

    /// 替用户改字以前先把灰字预测拿掉，不然它会留在正文里。正在组的字不动。
    func discardPrediction() {
        if markedTextRange != nil, composedRange == nil { setMarkedText("", selectedRange: NSRange(location: 0, length: 0)) }
    }

    /// 组字中的文字由输入法单独绘制，颜色交给样式模块决定；和正文一样时是 nil。
    var markedTextColor: ((String) -> UIColor?)?

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        guard let markedText, !markedText.isEmpty, let color = markedTextColor?(markedText) else {
            super.setMarkedText(markedText, selectedRange: selectedRange)
            return
        }
        super.setAttributedMarkedText(
            NSAttributedString(string: markedText, attributes: [.foregroundColor: color]),
            selectedRange: selectedRange
        )
    }

    override func setAttributedMarkedText(_ markedText: NSAttributedString?, selectedRange: NSRange) {
        guard let markedText, markedText.length > 0, let color = markedTextColor?(markedText.string) else {
            super.setAttributedMarkedText(markedText, selectedRange: selectedRange)
            return
        }
        let display = NSMutableAttributedString(attributedString: markedText)
        // 自己带着颜色来的不盖：英文键盘的行内预测也走这里，还没打的那几个字是灰的
        markedText.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: markedText.length)) { given, range, _ in
            if given == nil { display.addAttribute(.foregroundColor, value: color, range: range) }
        }
        super.setAttributedMarkedText(display, selectedRange: selectedRange)
    }

    /// 视口排完一轮，各模块都处理过了。
    var onViewportLayout: (() -> Void)?

    weak var findModule: FindModule?
    weak var scrollAnchor: ScrollAnchorModule?
    weak var caretModule: CaretModule?
    weak var listModule: ListEditingModule?
    weak var linkCompletion: LinkCompletionModule?
    weak var hitTesting: HitTestingModule?

    override func findInteraction(_ interaction: UIFindInteraction, didBegin session: UIFindSession) {
        super.findInteraction(interaction, didBegin: session)
        findModule?.sessionChanged(active: true)
    }

    override func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) {
        super.findInteraction(interaction, didEnd: session)
        findModule?.sessionChanged(active: false)
    }

    override func scrollRangeToVisible(_ range: UITextRange, inDocument document: (NSCopying & NSObjectProtocol)?) {
        if findModule?.reveal(range) != true {
            super.scrollRangeToVisible(range, inDocument: document)
        }
    }

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        if caretModule?.handlesScroll(to: rect, animated: animated) != true { super.scrollRectToVisible(rect, animated: animated) }
    }

    override func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        let rects = super.selectionRects(for: range)
        hitTesting?.didReport(rects, of: range)
        return rects
    }

    override func closestPosition(to point: CGPoint) -> UITextPosition? {
        hitTesting?.reportedEnd(at: point) ?? super.closestPosition(to: point)
    }

    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        if let top = trailingEmptyLineTop(at: position) {
            // 和系统在别的行上给的一样：上面多出 1 点，下面多出三分之二点，按像素往下取（iPad 上是半点）
            let scale = max(1, traitCollection.displayScale)
            rect.origin.y = textContainerInset.top + top - 1
            rect.size.height = bodyLineHeight + 1 + (scale * 2 / 3).rounded(.down) / scale
        }
        // 标题的行只有字号的1.25倍，系统给的光标正合适；正文的行是1.5倍，缩到一样的比例。
        // 系统的光标比行高多出不到2点，再高的就是一到三级标题：它们的行至少比正文高1点（`SemanticStyle.headingLineHeight`）
        guard rect.height > 0, rect.height < bodyLineHeight + 2.25 else { return rect }
        let height = (rect.height * SemanticStyle.headingLineHeightScale / SemanticStyle.lineHeightScale).rounded()
        rect.origin.y += rect.height - height
        rect.size.height = height
        return rect
    }

    /// 文末是空行（正文以换行结尾，或者整篇是空的）时，那一行从多高开始（文字容器的坐标）：紧接着上一行。末尾不是空行时为 nil。
    ///
    /// TextKit 自己排的不能用：它照接着打字的属性排，里面没有固定行高（样式只在段落副本里，AGENTS.md 规则 8），这一行矮一截，
    /// 还会和上一行叠着，打了第一个字才归位（docs/pitfalls/editor-layout.md）。行号和光标都从这里问。
    static func trailingEmptyLineTop(in fragment: NSTextLayoutFragment) -> CGFloat? {
        let lines = fragment.textLineFragments
        guard let last = lines.last, last.characterRange.length == 0 else { return nil }
        return fragment.layoutFragmentFrame.minY + (lines.count > 1 ? lines[lines.count - 2].typographicBounds.maxY : 0)
    }

    private func trailingEmptyLineTop(at position: UITextPosition) -> CGFloat? {
        let length = textStorage.length
        guard bodyLineHeight > 0, compare(position, to: endOfDocument) == .orderedSame,
              length == 0 || Unicode.Scalar(textStorage.mutableString.character(at: length - 1)).map(CharacterSet.newlines.contains) == true,
              let layout = textLayoutManager
        else { return nil }
        var top: CGFloat?
        layout.enumerateTextLayoutFragments(from: layout.documentRange.endLocation, options: [.reverse, .ensuresExtraLineFragment]) {
            top = Self.trailingEmptyLineTop(in: $0)
            return false
        }
        return top
    }

    override func paste(_ sender: Any?) {
        if sender is UITextInputAssistantItem { lastShortcutsBarPasteDate = Date() }
        if onCustomPaste?() == true {
            return
        }
        isPerformingPaste = true
        defer { isPerformingPaste = false }
        super.paste(sender)
    }

    override func copy(_ sender: Any?) {
        if onCustomCopy?() == true {
            return
        }
        super.copy(sender)
    }

    override func cut(_ sender: Any?) {
        if onCustomCut?() == true {
            return
        }
        super.cut(sender)
    }

    // 文本存储里只放纯文本（AGENTS.md 规则 8），不打开 allowsEditingTextAttributes；粗体、斜体改由格式栏插入标记
    override func toggleBoldface(_ sender: Any?) {
        onToggleBoldface?()
    }

    override func toggleItalics(_ sender: Any?) {
        onToggleItalics?()
    }

    override func performClose(_ sender: Any?) {
        if let onPerformClose {
            onPerformClose()
        } else {
            super.performClose(sender)
        }
    }

    /// Tab 有对应的文字，走改字的代理；Shift+Tab 没有，只能接键盘命令。
    private static let stepOutCommand: UIKeyCommand = {
        let command = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(stepOutOfList(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
    }()

    override var keyCommands: [UIKeyCommand]? { (super.keyCommands ?? []) + LinkCompletionModule.keyCommands + [Self.stepOutCommand] }

    /// Shift+Tab 补全也要。同一个键系统只认头一条命令，头一条说不归它，后面的也轮不到，所以只登记这一条，按下时先问补全。
    @objc private func stepOutOfList(_ command: UIKeyCommand) {
        if linkCompletion?.takes(command) == true { linkCompletion?.press(command) } else { listModule?.stepOut() }
    }

    @objc func pressCompletionKey(_ command: UIKeyCommand) { linkCompletion?.press(command) }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(pressCompletionKey(_:)) { return linkCompletion?.takes(sender) == true }
        if action == #selector(stepOutOfList(_:)) { return linkCompletion?.takes(sender) == true || listModule?.canStepOut == true }
        if action == #selector(toggleBoldface(_:)) || action == #selector(toggleItalics(_:)) {
            return isEditable
        }
        if action == #selector(performClose(_:)), onPerformClose != nil {
            return true
        }
        if action == #selector(toggleUnderline(_:)) {
            return false
        }
        if action == #selector(paste(_:)) {
            // 不打开 allowsEditingTextAttributes 的文本视图只在剪贴板有文字或网址时给「粘贴」：
            // 从「照片」拷贝、截屏后「拷贝并删除」的剪贴板只有图片，编辑菜单、⌘V 和键盘上的粘贴按钮都不可用。
            // 只看剪贴板里有哪些类型，不读内容，不会弹出粘贴提示。
            return super.canPerformAction(action, withSender: sender)
                || (acceptsFilePaste && isEditable && Self.pasteboardHasFileContent())
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// 剪贴板里有没有图片、视频、PDF 或来自「文件」App 的文件引用（纯文字、网址不算）。
    private static func pasteboardHasFileContent() -> Bool {
        let board = UIPasteboard.general
        if board.hasImages { return true }
        let isFileReference = board.types.contains { UTType($0)?.conforms(to: .fileURL) == true }
        return board.types.contains { identifier in
            guard let type = UTType(identifier), !type.isDynamic else { return false }
            guard (type.conforms(to: .data) || type.conforms(to: .package)), !type.conforms(to: .url) else {
                return false
            }
            return isFileReference || !type.conforms(to: .text)
        }
    }

    // MARK: - iOS 27 原生视口排版代理（ADR-008：一律调用 super，不直接调用 layoutViewport()）

    override func textViewportLayoutControllerWillLayout(_ textViewportLayoutController: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerWillLayout(textViewportLayoutController)
        viewportObserver?.viewportWillLayout(textViewportLayoutController)
    }

    override func textViewportLayoutController(
        _ textViewportLayoutController: NSTextViewportLayoutController,
        configureRenderingSurfaceFor textLayoutFragment: NSTextLayoutFragment
    ) {
        super.textViewportLayoutController(textViewportLayoutController, configureRenderingSurfaceFor: textLayoutFragment)
        viewportObserver?.viewport(textViewportLayoutController, didConfigure: textLayoutFragment)
    }

    override func textViewportLayoutControllerDidLayout(_ textViewportLayoutController: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerDidLayout(textViewportLayoutController)
        scrollAnchor?.viewportDidLayout()
        viewportObserver?.viewportDidLayout(textViewportLayoutController)
        onViewportLayout?()
    }
}
