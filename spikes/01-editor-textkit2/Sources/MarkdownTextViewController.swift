// 编辑器内核原型：UITextView + TextKit 2。
// 2026-12-05 在 Xcode 27.2 上编译通过，在 iOS 27.2 模拟器上运行过；真机未验证。
//
// 要回答的问题（记录到 docs/decisions.md 的 ADR-001、ADR-002）：
//   1. 10 万字中文长文下，输入、滚动、拼音组字是否流畅？有没有光标跳动？
//   2. 用「内容存储代理」做只影响显示的样式（不改动文本存储），是否足够快、足够稳？
//   3. 文本视图有没有悄悄退回 TextKit 1？（状态栏会显示）
//   4. 行号栏、查找替换、写作工具、格式栏在这套方案上是否都能工作？

import UIKit
import MarkdownCore

final class MarkdownTextViewController: UIViewController, UITextViewDelegate, NSTextContentStorageDelegate {

    let textView = UITextView(usingTextLayoutManager: true)
    private let gutter = LineNumberGutterView()
    private let statusLabel = UILabel()
    private var gutterWidth: NSLayoutConstraint!

    private var blocks = BlockMap(text: "")
    private var styler = MarkdownStyler(style: SemanticStyle(showsLineNumbers: false))
    private var styledParagraphs = 0
    private var stylingSeconds: CFTimeInterval = 0
    private var statusWork: DispatchWorkItem?
    private var needsRestyle = false

    /// 开启行号时：等宽字体，标题不放大；关闭时：正文用比例字体，标题按级别放大。
    var showsLineNumbers = false {
        didSet { if oldValue != showsLineNumbers, isViewLoaded { applyMode() } }
    }

    private var contentStorage: NSTextContentStorage? {
        textView.textLayoutManager?.textContentManager as? NSTextContentStorage
    }

    // MARK: 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        textView.delegate = self
        textView.backgroundColor = .systemBackground
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.spellCheckingType = .yes
        textView.autocorrectionType = .default
        textView.smartQuotesType = .no          // Markdown 源码里不要自动换成弯引号、破折号
        textView.smartDashesType = .no
        textView.isFindInteractionEnabled = true // 系统的查找与替换
        textView.writingToolsBehavior = .complete
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 240, right: 16)
        textView.inputAccessoryView = makeFormatBar()
        contentStorage?.delegate = self

        gutter.textView = textView
        gutter.backgroundColor = .secondarySystemBackground
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.backgroundColor = .secondarySystemBackground

        for v in [gutter, textView, statusLabel] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        gutterWidth = gutter.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            gutterWidth,
            gutter.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gutter.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: statusLabel.topAnchor),
            textView.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.bottomAnchor.constraint(equalTo: statusLabel.topAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusLabel.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            statusLabel.heightAnchor.constraint(equalToConstant: 22),
        ])
        applyMode()
    }

    func load(text: String) {
        loadViewIfNeeded()
        // 先按新文本算好代码块区间再换文本：换文本时内容存储马上就会向代理要段落，
        // 这时用的若还是上一篇的区间，新文档里落在旧区间位置上的段落会被误判成代码。
        blocks = BlockMap(text: text)
        textView.text = text
        textView.selectedRange = NSRange(location: 0, length: 0)
        textView.setContentOffset(.zero, animated: false)
        documentDidChange(invalidateAll: true)
    }

    private func applyMode() {
        let base: UIFont = showsLineNumbers
            ? .monospacedSystemFont(ofSize: 16, weight: .regular)
            : .preferredFont(forTextStyle: .body)
        styler = MarkdownStyler(style: SemanticStyle(showsLineNumbers: showsLineNumbers), baseFont: base)
        textView.font = base
        gutterWidth.constant = showsLineNumbers ? 44 : 0
        gutter.isHidden = !showsLineNumbers
        documentDidChange(invalidateAll: true)
    }

    // MARK: 只影响显示的样式（TextKit 2 的内容存储代理）

    func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard let storage = textContentStorage.textStorage, range.length > 0 else { return nil }
        let start = CACurrentMediaTime()
        let paragraph = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        styler.apply(to: paragraph, at: range.location, blocks: blocks)
        stylingSeconds += CACurrentMediaTime() - start
        styledParagraphs += 1
        return NSTextParagraph(attributedString: paragraph)
    }

    // MARK: 文本变化

    func textViewDidChange(_ textView: UITextView) {
        documentDidChange(invalidateAll: false)
    }

    private func documentDidChange(invalidateAll: Bool) {
        let old = blocks
        blocks = BlockMap(text: textView.text ?? "")
        // 围栏代码块的范围变了（例如刚敲出 ```），后面的段落都要重新套样式。
        // 原型里直接让整篇重新套样式；正式实现只让受影响的区间失效。
        if invalidateAll || old.codeRanges != blocks.codeRanges { needsRestyle = true }
        // 输入法组字期间不动文本存储，等组字结束（下一次文本变化）再做。
        if needsRestyle, textView.markedTextRange == nil {
            needsRestyle = false
            restyleDocument()
        }
        gutter.lineIndex = LineIndex(text: textView.text ?? "")
        gutter.setNeedsDisplay()
        scheduleStatusUpdate()
    }

    /// 让内容存储丢掉已经生成的段落，重新向代理要。
    /// 只调用 textLayoutManager.invalidateLayout(for:) 不够：它只重新排版，不会再调用
    /// textContentStorage(_:textParagraphWith:)，段落会一直停在旧样式（2026-12-05 在模拟器上确认）。
    /// 做法是在编辑事务里给文本存储标记一次「属性改动」，文字本身不变。
    private func restyleDocument() {
        guard let storage = contentStorage, let textStorage = storage.textStorage, textStorage.length > 0 else { return }
        let whole = NSRange(location: 0, length: textStorage.length)
        storage.performEditingTransaction {
            textStorage.edited(.editedAttributes, range: whole, changeInLength: 0)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if showsLineNumbers { gutter.setNeedsDisplay() }
    }

    // MARK: 回车时的列表续行

    // 用的是 iOS 26 引入的多段选区版本；只传一个范围的旧方法在 iOS 27 已标为弃用（2026-12-05 查过文档）。
    func textView(_ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue], replacementText text: String) -> Bool {
        // 选区有多段时（例如双向文字里的选区）不做列表续行
        guard ranges.count == 1, let range = ranges.first?.rangeValue else { return true }
        guard text == "\n", range.length == 0, textView.markedTextRange == nil else { return true }
        let content = (textView.text ?? "") as NSString
        let lineRange = content.lineRange(for: NSRange(location: range.location, length: 0))
        var line = content.substring(with: lineRange)
        if line.hasSuffix("\n") { line.removeLast() }
        // 只处理光标在行尾的情况
        guard range.location == lineRange.location + (line as NSString).length else { return true }

        switch ListContinuation.action(forLine: line) {
        case .none:
            return true
        case .insert(let insertion):
            textView.insertText(insertion)
            return false
        case .endList:
            let lineOnly = NSRange(location: lineRange.location, length: (line as NSString).length)
            replace(lineOnly, with: "")
            return false
        }
    }

    // MARK: 写作工具：把代码块和 YAML 头排除在外

    func textView(_ textView: UITextView, writingToolsIgnoredRangesInEnclosingRange enclosingRange: NSRange) -> [NSValue] {
        blocks.codeRanges.compactMap { range in
            let overlap = NSIntersectionRange(range, enclosingRange)
            return overlap.length > 0 ? NSValue(range: overlap) : nil
        }
    }

    // MARK: 格式栏

    private func makeFormatBar() -> UIView {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        func item(_ symbol: String, _ action: Selector) -> UIBarButtonItem {
            UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain, target: self, action: action)
        }
        bar.items = [
            item("bold", #selector(toggleStrong)),
            item("italic", #selector(toggleEmphasis)),
            item("strikethrough", #selector(toggleStrikethrough)),
            item("tablecells", #selector(alignTable)),
            item("magnifyingglass", #selector(showFind)),
            UIBarButtonItem(systemItem: .flexibleSpace),
            item("keyboard.chevron.compact.down", #selector(dismissKeyboard)),
        ]
        return bar
    }

    @objc private func toggleStrong() { wrapSelection(with: .strong) }
    @objc private func toggleEmphasis() { wrapSelection(with: .emphasis) }
    @objc private func toggleStrikethrough() { wrapSelection(with: .strikethrough) }
    @objc private func dismissKeyboard() { textView.resignFirstResponder() }
    @objc private func showFind() { textView.findInteraction?.presentFindNavigator(showingReplace: true) }

    /// 加粗、斜体、删除线：定界符紧邻中文标点会失效时，自动改用 HTML 标签。
    private func wrapSelection(with marker: InlineMarker) {
        let text = textView.text ?? ""
        guard textView.selectedRange.length > 0,
              let selection = Range(textView.selectedRange, in: text) else {
            textView.insertText(marker.rawValue + marker.rawValue)
            if let position = textView.selectedTextRange?.start,
               let middle = textView.position(from: position, offset: -(marker.rawValue as NSString).length) {
                textView.selectedTextRange = textView.textRange(from: middle, to: middle)
            }
            return
        }
        let trimmed = EmphasisRules.trimmed(selection, in: text)
        let inner = String(text[trimmed])
        let replacement: String
        switch EmphasisRules.decision(for: marker, in: text, selection: trimmed) {
        case .markdown(let delimiter): replacement = delimiter + inner + delimiter
        case .html(let tag): replacement = "<\(tag)>\(inner)</\(tag)>"
        }
        replace(NSRange(trimmed, in: text), with: replacement)
    }

    /// 把光标所在的表格按显示宽度对齐。
    @objc private func alignTable() {
        let content = (textView.text ?? "") as NSString
        guard content.length > 0 else { return }
        var range = content.lineRange(for: NSRange(location: min(textView.selectedRange.location, content.length - 1), length: 0))
        func isTableLine(_ r: NSRange) -> Bool { content.substring(with: r).contains("|") }
        guard isTableLine(range) else { return }
        while range.location > 0 {
            let previous = content.lineRange(for: NSRange(location: range.location - 1, length: 0))
            guard isTableLine(previous) else { break }
            range = NSUnionRange(previous, range)
        }
        while NSMaxRange(range) < content.length {
            let next = content.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
            guard isTableLine(next) else { break }
            range = NSUnionRange(range, next)
        }
        let original = content.substring(with: range)
        guard let formatted = TableFormatter.format(original) else { return }
        replace(range, with: formatted + (original.hasSuffix("\n") ? "\n" : ""))
    }

    /// 经由文本输入协议替换，这样会进入撤销栈。
    private func replace(_ range: NSRange, with string: String) {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let textRange = textView.textRange(from: start, to: end) else { return }
        textView.replace(textRange, withText: string)
        textViewDidChange(textView)
    }

    // MARK: 状态栏：字数、样式耗时、当前用的是哪一代 TextKit

    private func scheduleStatusUpdate() {
        statusWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.updateStatus() }
        statusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func updateStatus() {
        let stats = WordCounter.count(textView.text ?? "")
        let engine = textView.textLayoutManager != nil ? "TextKit 2" : "已退回 TextKit 1 ⚠️"
        let average = styledParagraphs > 0 ? stylingSeconds / Double(styledParagraphs) * 1_000_000 : 0
        statusLabel.text = "\(stats.words) 字 · \(engine) · 段落样式均值 \(Int(average)) 微秒 × \(styledParagraphs) 次"
    }
}
