// 编辑器内核原型：UITextView + TextKit 2。
// 2026-12-05 在 Xcode 27.2 上编译通过，在 iOS 27.2 模拟器上运行过；真机未验证。
//
// 要回答的问题（记录到 docs/decisions.md 的 ADR-001、ADR-002）：
//   1. 10 万字中文长文下，输入、滚动、拼音组字是否流畅？有没有光标跳动？
//   2. 用「内容存储代理」做只影响显示的样式（不改动文本存储），是否足够快、足够稳？
//   3. 文本视图有没有悄悄退回 TextKit 1？（状态栏会显示）
//   4. 行号栏、查找替换、写作工具、格式栏在这套方案上是否都能工作？

import UIKit
import CoreText
import MarkdownCore

final class MarkdownTextViewController: UIViewController, UITextViewDelegate, NSTextContentStorageDelegate,
                                        NSTextStorageDelegate {

    let textView = EditorTextView(usingTextLayoutManager: true)
    private let gutter = LineNumberGutterView()
    private let statusLabel = UILabel()
    private var gutterWidth: NSLayoutConstraint!

    /// 当前文本的代码块区间。内容存储代理生成段落时用它，所以每次文字改动后立刻更新（见 didProcessEditing）。
    private var blocks = CodeBlockMap(text: "")
    /// 已经生成的段落是按哪一份区间套的样式。与 blocks 比较，才知道哪些段落的样式过时了。
    private var styledBlocks = CodeBlockMap(text: "")
    /// 上次判断之后累积的文字改动。输入法组字期间会攒好几次，组字结束再一起判断。
    private var pendingEdit: TextEdit?
    private var styler = MarkdownStyler(style: SemanticStyle(showsLineNumbers: false))
    private var styledParagraphs = 0
    private var stylingSeconds: CFTimeInterval = 0
    private var restyledCharacters = 0
    private var statusWork: DispatchWorkItem?
    /// 排版管理器只弱引用它的代理，转发对象要由这里持有
    private var fragmentProvider: LayoutFragmentProvider?

    /// 开启行号时：等宽字体，标题不放大；关闭时：正文用比例字体，标题按级别放大。
    var showsLineNumbers = false {
        didSet { if oldValue != showsLineNumbers, isViewLoaded { applyMode() } }
    }

    /// 行高倍数。实验里可以在工具栏切换，用来对照「备忘录」挑一个。
    var lineHeightMultiple = SemanticStyle().lineHeightMultiple {
        didSet { if oldValue != lineHeightMultiple, isViewLoaded { applyMode() } }
    }

    /// 实验用的开关（第 11、14 题），见 SpikeExperiments.swift。
    var options = SpikeOptions() {
        didSet {
            guard oldValue != options, isViewLoaded else { return }
            SpikeLog.write("实验设置：链接属性=\(options.linkMode.rawValue) 汉字回退=\(options.cjkFallback.rawValue)")
            applyMode()
            applyStorageLinks()
        }
    }

    /// 第 14 题的对照组：文本视图不可编辑（仍可选中）。
    var isReadOnly = false {
        didSet {
            guard oldValue != isReadOnly, isViewLoaded else { return }
            textView.isEditable = !isReadOnly
            SpikeLog.write("第 14 题：可编辑=\(textView.isEditable) 可选中=\(textView.isSelectable)")
        }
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
        // 文字改动一律从文本存储这里知道：键盘、输入法、粘贴、听写、写作工具都会经过它（AGENTS.md 第 15 条）。
        assert(textView.textStorage.delegate == nil, "文本存储已经有代理，不能直接覆盖")
        textView.textStorage.delegate = self
        // 代码的圆角底色要自己画：给代码段落换成 CodeBackgroundLayoutFragment。
        // UIKit 自己就是排版管理器的代理，不能覆盖，所以插一层转发（见 LayoutFragmentProvider）。
        if let layoutManager = textView.textLayoutManager {
            fragmentProvider = LayoutFragmentProvider(original: layoutManager.delegate)
            layoutManager.delegate = fragmentProvider
        }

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
        // 第 16 题的试验代码：剪贴板一变就记下里面有哪些类型
        NotificationCenter.default.addObserver(self, selector: #selector(pasteboardDidChange(_:)),
                                               name: UIPasteboard.changedNotification, object: nil)
        textView.isEditable = !isReadOnly
        SpikeLog.write("—— 启动：首选语言=\(Locale.preferredLanguages) 可编辑=\(textView.isEditable) "
                       + "允许编辑文字属性=\(textView.allowsEditingTextAttributes) 链接属性=\(options.linkMode.rawValue) "
                       + "汉字回退=\(options.cjkFallback.rawValue) 语言属性的原始值=\(NSAttributedString.Key.languageIdentifier.rawValue)")
    }

    func load(text: String) {
        loadViewIfNeeded()
        // 换文本时 didProcessEditing 先按新文本算好区间，内容存储随后生成的段落都是按新区间套的，不必再重套。
        textView.text = text
        pendingEdit = nil
        styledBlocks = blocks
        textView.selectedRange = NSRange(location: 0, length: 0)
        textView.setContentOffset(.zero, animated: false)
        applyStorageLinks()
        documentDidChange()
    }

    private func applyMode() {
        // 正文用「正文文字样式」的字号，但不用带文字样式的字体本身：它自带的行距会叠在固定行高上（见 MarkdownStyler）
        let base: UIFont = showsLineNumbers
            ? .monospacedSystemFont(ofSize: 16, weight: .regular)
            : .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize)
        let style = SemanticStyle(showsLineNumbers: showsLineNumbers, lineHeightMultiple: lineHeightMultiple)
        styler = MarkdownStyler(style: style, baseFont: base, options: options)
        textView.font = base
        textView.lineHeightMultiple = CGFloat(lineHeightMultiple)
        gutterWidth.constant = showsLineNumbers ? 44 : 0
        gutter.isHidden = !showsLineNumbers
        // 样式规则本身变了，整篇都要重套。只有切换模式时这样做；打字时只重套变了的那一段。
        restyle(NSRange(location: 0, length: textView.textStorage.length))
        documentDidChange()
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

    /// 文本存储处理完一次改动、内容存储重新生成段落之前调用。先让代码区间跟上新文本，并记下这次改动。
    /// 只管文字改动；restyle(_:) 自己发出的「属性改动」不算。
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        blocks = CodeBlockMap(text: textStorage.string)
        let edit = TextEdit(range: editedRange, changeInLength: delta)
        pendingEdit = pendingEdit.map { $0.followed(by: edit) } ?? edit
    }

    func textViewDidChange(_ textView: UITextView) {
        documentDidChange()
    }

    private func documentDidChange() {
        // 改动所在的段落系统会自己重新生成；别的段落只在「是不是代码」真的变了时才重套，
        // 范围由 MarkdownCore.CodeBlockMap 算（在代码块前面打字只是平移，不算变化）。
        // 输入法组字期间不动文本存储，改动先攒着，等组字结束（下一次文本变化）再判断。
        if textView.markedTextRange == nil, let edit = pendingEdit {
            pendingEdit = nil
            if let range = blocks.restyleRange(comparedTo: styledBlocks, edit: edit) { restyle(range) }
            styledBlocks = blocks
        }
        gutter.lineIndex = LineIndex(text: textView.text ?? "")
        gutter.setNeedsDisplay()
        scheduleStatusUpdate()
    }

    /// 让内容存储丢掉这段文字已经生成的段落，重新向代理要。
    /// 只调用 textLayoutManager.invalidateLayout(for:) 不够：它只重新排版，不会再调用
    /// textContentStorage(_:textParagraphWith:)，段落会一直停在旧样式（2026-12-05 在模拟器上确认）。
    /// 做法是在编辑事务里给文本存储标记一次「属性改动」，文字本身不变。
    /// 范围要尽量小：让整篇失效，TextKit 2 会重新估算视口外的高度，滚动位置随之乱跳（2026-12-06 真机上确认）。
    private func restyle(_ range: NSRange) {
        guard let storage = contentStorage, let textStorage = storage.textStorage else { return }
        let clipped = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
        guard clipped.length > 0 else { return }
        restyledCharacters += clipped.length
        storage.performEditingTransaction {
            textStorage.edited(.editedAttributes, range: clipped, changeInLength: 0)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if showsLineNumbers { gutter.setNeedsDisplay() }
    }

    // MARK: 实验：第 14 题（链接的点按与长按）

    /// 对照组：把链接属性加在文本存储上（违反 ADR-002，只为看系统的链接交互是不是只认文本存储）。
    /// 只在换文本和切换设置时加一次，打字时不跟着更新（实验够用）。
    private func applyStorageLinks() {
        guard let storage = contentStorage, let textStorage = storage.textStorage else { return }
        let full = NSRange(location: 0, length: textStorage.length)
        storage.performEditingTransaction {
            textStorage.removeAttribute(.link, range: full)
            guard options.linkMode == .storage else { return }
            for link in MarkdownStyler.links(in: textStorage.string) {
                textStorage.addAttribute(.link, value: link.url, range: link.text)
            }
        }
    }

    private func describe(_ textItem: UITextItem) -> String {
        let content = switch textItem.content {
        case .link(let url): "链接 \(url.absoluteString)"
        case .textAttachment: "附件"
        case .tag(let tag): "标签 \(tag)"
        @unknown default: "未知"
        }
        return "range=\(NSStringFromRange(textItem.range)) \(content) 可编辑=\(textView.isEditable) "
            + "第一响应者=\(textView.isFirstResponder)"
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        SpikeLog.write("第 14 题：primaryActionFor 被调用 \(describe(textItem)) 默认动作=\(defaultAction.title)")
        // 「实验」菜单的「点按链接不执行默认动作」或启动参数 -spikeLinkPrimaryNil YES：返回 nil，看点按会不会改成放光标（文档说改为弹出菜单）
        if UserDefaults.standard.bool(forKey: "spikeLinkPrimaryNil") { return nil }
        // 实验里不真的打开 Safari，只记下默认动作被执行了，App 留在前台
        return UIAction(title: defaultAction.title, image: defaultAction.image) { _ in
            SpikeLog.write("第 14 题：点按的动作被执行了（默认动作是「\(defaultAction.title)」，实验里拦下）")
        }
    }

    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
        let titles = defaultMenu.children.map { ($0 as? UIAction)?.title ?? ($0 as? UIMenu)?.title ?? "\(type(of: $0))" }
        SpikeLog.write("第 14 题：menuConfigurationFor 被调用 \(describe(textItem)) 系统菜单=\(titles)")
        // 用系统默认的预览，看预览会不会出现
        return UITextItem.MenuConfiguration(menu: defaultMenu)
    }

    func textView(_ textView: UITextView, textItemMenuWillDisplayFor textItem: UITextItem, animator: UIContextMenuInteractionAnimating) {
        SpikeLog.write("第 14 题：文本项菜单将要出现 \(describe(textItem))")
    }

    func textView(_ textView: UITextView, textItemMenuWillEndFor textItem: UITextItem, animator: UIContextMenuInteractionAnimating) {
        SpikeLog.write("第 14 题：文本项菜单将要消失 \(describe(textItem))")
    }

    /// 「长按链接」的另一种做法：系统的编辑菜单出现时（选中文字、点按光标、长按后松手），
    /// 光标或选区落在 Markdown 链接上就在菜单最前面加「打开链接」。直接从源码找链接，不依赖链接属性。
    func textView(_ textView: UITextView, editMenuForTextInRanges ranges: [NSValue], suggestedActions: [UIMenuElement]) -> UIMenu? {
        let ranges = ranges.map(\.rangeValue)
        let text = (textView.text ?? "") as NSString
        let hit = ranges.first.flatMap { selection -> (text: NSRange, whole: NSRange, url: URL)? in
            let paragraph = text.paragraphRange(for: NSRange(location: min(selection.location, text.length), length: 0))
            return MarkdownStyler.links(in: text as String, range: paragraph).first { link in
                selection.location >= link.whole.location && selection.location <= NSMaxRange(link.whole)
            }
        }
        SpikeLog.write("第 14 题：编辑菜单 ranges=\(ranges.map(NSStringFromRange)) 可编辑=\(textView.isEditable) "
                       + "落在链接上=\(hit?.url.absoluteString ?? "否") 系统建议 \(suggestedActions.count) 项")
        guard let hit else { return nil }
        let open = UIAction(title: "打开链接", subtitle: hit.url.host(), image: UIImage(systemName: "safari")) { _ in
            SpikeLog.write("第 14 题：编辑菜单里点了「打开链接」\(hit.url.absoluteString)")
            UIApplication.shared.open(hit.url)
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: [open])] + suggestedActions)
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        SpikeLog.write("第 14 题：开始编辑，选区=\(NSStringFromRange(textView.selectedRange))")
    }

    // MARK: 实验：第 16 题（复制到剪贴板的内容）

    @objc private func pasteboardDidChange(_ notification: Notification) {
        let added = notification.userInfo?[UIPasteboard.changedTypesAddedUserInfoKey] ?? "无"
        SpikeLog.write("第 16 题：剪贴板变了，新增类型=\(added)")
        PasteboardProbe.dump(reason: "复制之后自动记录")
    }

    // MARK: 实验：第 11、15、10 题（字形、斜体、间距）

    /// 记下本进程的首选语言、正文字体的默认回退列表、测试字落到了哪个字体上，以及排版后的实际位置。
    func logGlyphProbe(reason: String) {
        SpikeLog.write("第 11 题：字形记录（\(reason)）首选语言=\(Locale.preferredLanguages) "
                       + "汉字回退=\(options.cjkFallback.rawValue) 行号=\(showsLineNumbers)")
        SpikeLog.write("  正文字体 \(styler.baseFont.fontName) 的默认回退列表：\(GlyphProbe.defaultCascade(of: styler.baseFont))")
        var extra: [NSAttributedString.Key: Any] = [:]
        if options.cjkFallback == .language { extra[.languageIdentifier] = "zh-Hans" }
        for (name, font) in styler.probeFonts {
            let attributes = extra.merging([.font: font]) { $1 }
            SpikeLog.write("  \(name)：\(GlyphProbe.describeRuns(GlyphProbe.regionalSample, attributes: attributes))")
        }
        // 弯引号（U+201C、U+201D）中西文共用，看它落在哪个字体上、两边有没有自动间距
        SpikeLog.write("  引号：\(GlyphProbe.describeRuns("选中“重点”点", attributes: extra.merging([.font: styler.baseFont]) { $1 }))")
        // 第 15 题：斜体字体排中西混排
        if let italic = styler.probeFonts.first(where: { $0.name == "斜体" })?.font {
            let attributes = extra.merging([.font: italic]) { $1 }
            SpikeLog.write("第 15 题：斜体 \(italic.fontName)：\(GlyphProbe.describeRuns("中文 English 混排", attributes: attributes))")
        }
        logLayoutProbe()
    }

    /// 第 10、11、15 题：在文本视图实际的排版结果里量字的位置（TextKit 2 的行片段），与 CoreText 单独排版的宽度对照。
    private func logLayoutProbe() {
        guard let layoutManager = textView.textLayoutManager, let storage = contentStorage else { return }
        let text = (textView.text ?? "") as NSString
        // 表格行（以竖线开头的行）不写死：格式栏对齐之后行的内容会变
        let tableLines = text.components(separatedBy: "\n").filter { $0.hasPrefix("|") }
        let lines = ["中文English混排123数字", "*中文 English 混排*", GlyphProbe.regionalSample, "选中“重点”点"] + tableLines
        for line in lines {
            let found = text.range(of: line)
            guard found.location != NSNotFound,
                  let start = storage.location(storage.documentRange.location, offsetBy: found.location),
                  let fragment = layoutManager.textLayoutFragment(for: start) else {
                SpikeLog.write("  排版：没有找到「\(line)」"); continue
            }
            layoutManager.ensureLayout(for: fragment.rangeInElement)
            guard let lineFragment = fragment.textLineFragments.first else { continue }
            let paragraphStart = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            let local = found.location - paragraphStart
            let xs = (0...(line as NSString).length).map { lineFragment.locationForCharacter(at: local + $0).x }
            let positions = xs.map { String(format: "%.1f", $0) }.joined(separator: " ")
            SpikeLog.write("  排版「\(line)」各字左边的 x：\(positions)")
            // 第 10 题：同一段显示副本单独交给 CoreText 排，看中西文之间多出来的间距是 TextKit 2 加的还是 CoreText 本来就有
            if let paragraph = (fragment.textElement as? NSTextParagraph)?.attributedString {
                let range = NSRange(location: local, length: (line as NSString).length)
                let ctLine = CTLineCreateWithAttributedString(paragraph.attributedSubstring(from: range))
                let ctXs = (0...range.length).map { CTLineGetOffsetForStringIndex(ctLine, $0, nil) }
                SpikeLog.write("    CoreText 单独排同一段：\(ctXs.map { String(format: "%.1f", $0) }.joined(separator: " "))")
            }
            if line.hasPrefix("|") {
                let bars = line.utf16.enumerated().filter { $0.element == 0x7C }.map { String(format: "%.1f", xs[$0.offset]) }
                SpikeLog.write("    竖线的 x：\(bars.joined(separator: " "))")
            }
        }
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
        blocks.ranges.compactMap { range in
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
        // 第 6 题的试验记录：格式栏改完之后这一段是什么样
        let content = (textView.text ?? "") as NSString
        let paragraph = content.paragraphRange(for: NSRange(location: min(textView.selectedRange.location, content.length), length: 0))
        SpikeLog.write("第 6 题：格式栏（\(marker.rawValue)）选中「\(inner)」→ \(content.substring(with: paragraph).debugDescription)")
    }

    /// 第 6 题的试验代码：选中第一处 needle（启动参数 -spikeSelect 给的），省得在模拟器上拖选区把手。
    func selectFirst(_ needle: String) {
        let range = ((textView.text ?? "") as NSString).range(of: needle)
        guard range.location != NSNotFound else { return }
        textView.becomeFirstResponder()
        textView.selectedRange = range
        textView.scrollRangeToVisible(range)
        SpikeLog.write("第 6 题：已选中「\(needle)」\(NSStringFromRange(range))")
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
        let lineHeight = String(format: "%.1f", lineHeightMultiple)
        statusLabel.text = "\(stats.words) 字 · \(engine) · 段落样式均值 \(Int(average)) 微秒 × \(styledParagraphs) 次"
            + " · 重套 \(restyledCharacters) 字 · 行高 \(lineHeight) 倍"
    }
}
