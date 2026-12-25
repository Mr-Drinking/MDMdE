// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 写链接时的补全（ADR-004「补全」）：光标在链接的地址里，打了 `.`、`/`、`#`，就在旁边列出文件和标题，选中以后写进去。
// 什么时候开、列什么、怎么筛、写成什么，都在 MarkdownCore.LinkCompletion，这里只接事件、摆气泡、管按键：
//   · 看的是文字的变化，不是按键（AGENTS.md 规则 15）：听写、上屏的字一样算；撤销、粘贴的不算；
//   · 屏幕键盘的换行、实体键盘的回车和 Tab 都经 textView(_:shouldChangeTextInRanges:replacementText:) 进来，先问这里，再问列表模块；
//     上下键、Esc 这些没有对应的文字，接键盘命令。拼音还没上屏时这些键都归输入法；
//   · 点一行就选中，拼音没上屏也能点，后面剩下的旧地址一起换掉。

import MarkdownCore
import UIKit

final class LinkCompletionModule: EditorModule {
    /// 气泡能摆在哪，窗口的坐标。
    struct Surroundings {
        /// 安全区以内，键盘、格式条上面。
        var area: CGRect
        /// 顶栏的下沿。
        var chromeBottom: CGFloat
    }

    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule
    private let items: (LinkCompletion.Place) -> LinkCompletionItems
    private let surroundings: () -> Surroundings?
    private let onDidProgrammaticEdit: () -> Void

    private var session = LinkCompletion.Session()
    private var list = LinkCompletion.List()
    let bubble = LinkCompletionBubble()
    private var loading: Task<Void, Never>?
    /// 换了一份，新的还没到，气泡里还是旧的：不能选。
    private var isStale = false
    /// 正在写的那一行：打的那几个字从哪儿开始，光标在哪儿。
    private var written = NSRange(location: 0, length: 0)
    /// 上一次照着什么筛的。字没变的不重新挑：灰字预测晚一步出来，也算正文变了一次，刚用键选好的不能跳回第一行。
    private var filtered: (typed: String, composing: String)?
    private var isAbove: Bool?
    private var isArranging = false

    /// 这一次改动里插进过字没有、删过没有。
    private var hasInserted = false, hasDeleted = false
    /// 撤销、重做。
    private var isIgnoringChange = false
    private var isChoosing = false

    init(
        textView: EditorTextView, structure: DocumentStructureModule, items: @escaping (LinkCompletion.Place) -> LinkCompletionItems,
        surroundings: @escaping () -> Surroundings?, onDidProgrammaticEdit: @escaping () -> Void
    ) {
        self.textView = textView
        self.structure = structure
        self.items = items
        self.surroundings = surroundings
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
    }

    func install() {
        textView.linkCompletion = self
        // 触屏上没有 ⇧回车，点一行就连后面剩下的旧地址一起换：改一个写好的链接时，留着的话要自己再删
        bubble.onChoose = { [weak self] in self?.choose($0, replacingRest: true) }
        bubble.onPresent = { [weak self] in self?.arrange(isOpening: false) }
    }

    func teardown() {
        close(animated: false)
        textView.linkCompletion = nil
    }

    func documentDidReload() { close(animated: false) }

    // MARK: - 文字和光标变了

    func textStorageDidProcessEditing(range: NSRange, changeInLength delta: Int) {
        if range.length > 0 { hasInserted = true } else if delta < 0 { hasDeleted = true }
        if textView.undoManager?.isUndoing == true || textView.undoManager?.isRedoing == true { isIgnoringChange = true }
    }

    /// 一次改动处理完了。
    func textDidChange() {
        guard !isChoosing else { return }
        let change: LinkCompletion.Session.Change? = hasInserted ? .inserted(characterBeforeCaret) : hasDeleted ? .deleted : nil
        let isIgnored = isIgnoringChange
        (hasInserted, hasDeleted, isIgnoringChange) = (false, false, false)
        guard let change else { return }
        if isIgnored { close() } else { update(after: change) }
    }

    /// 光标动了，字没变。
    func selectionDidChange() {
        guard !isChoosing, !hasInserted, !hasDeleted, composing == nil else { return }
        update(after: .moved)
    }

    private var characterBeforeCaret: Character? {
        let caret = textView.primarySelectedRange.location, text = textView.textStorage.mutableString
        guard caret > 0, caret <= text.length else { return nil }
        return text.substring(with: text.rangeOfComposedCharacterSequence(at: caret - 1)).first
    }

    /// 还没上屏的字。英文键盘的行内预测也走组字，但它在光标后面，不算。
    private var composing: NSRange? {
        guard let marked = textView.markedTextRange else { return nil }
        let start = textView.offset(from: textView.beginningOfDocument, to: marked.start), caret = textView.primarySelectedRange.location
        return start < caret ? NSRange(location: start, length: caret - start) : nil
    }

    /// 光标停在哪个链接的哪儿。代码里的不是链接。
    private var place: LinkCompletion.Place? {
        let caret = textView.primarySelectedRange
        guard textView.isFirstResponder, textView.isEditable, textView.selectedRanges.count == 1, caret.length == 0,
              let place = LinkCompletion.place(in: textView.textStorage.mutableString, composing: composing ?? caret, allowsSpaces: session.hasList),
              !isCode(at: place.start) else { return nil }
        return place
    }

    private func isCode(at location: Int) -> Bool {
        let text = textView.textStorage.mutableString, paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
        if structure.index.codeBlocks.isCode(at: paragraph.location) { return true }
        return structure.parsedParagraph(text: text.substring(with: paragraph), at: paragraph.location).spans.contains { span in
            switch span.kind {
            case .codeSpan, .mathSpan, .htmlCode: NSLocationInRange(location - paragraph.location, span.wholeRange)
            default: false
            }
        }
    }

    private func update(after change: LinkCompletion.Session.Change) {
        // 平常打字不用去认是不是链接
        guard session.isAffected(by: change) else { return }
        let place = place
        switch session.step(after: change, at: place) {
        case .ignore: break
        case .close: hide()
        case .load: load(place!)
        case .filter: refresh(place!)
        }
    }

    // MARK: - 列出来

    private func load(_ place: LinkCompletion.Place) {
        loading?.cancel()
        loading = nil
        filtered = nil
        switch items(place) {
        case .ready(let items):
            list = LinkCompletion.List(items)
            isStale = false
            refresh(place)
        case .arriving(let batches):
            isStale = true
            loading = Task { [weak self] in
                // 原来就开着的先留一会儿，马上就换上了；等得久才收起，免得闪一下
                let patience = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    if !Task.isCancelled, self?.isStale == true { self?.hideBubble() }
                }
                defer { patience.cancel() }
                for await items in batches {
                    // 取消以前交出来的，取消以后还会收到
                    guard !Task.isCancelled else { return }
                    self?.didLoad(items)
                }
                if !Task.isCancelled { self?.didFinishLoading() }
            }
        }
    }

    private func didLoad(_ items: [LinkCompletion.Item]) {
        if isStale {
            list = LinkCompletion.List(items)
            isStale = false
            isContinuing = false
        } else {
            list.append(items)
            isContinuing = true
        }
        refreshAfterLoading()
    }

    private func didFinishLoading() {
        loading = nil
        if isStale {
            list = LinkCompletion.List()
            isStale = false
        }
        isContinuing = true
        refreshAfterLoading()
    }

    /// 后面读到的接上去，选中的那一行不变。
    private var isContinuing = false

    private func refreshAfterLoading() {
        guard let place, session.isShowing(place) else { return }
        refresh(place, keepingSelection: isContinuing)
    }

    private func refresh(_ place: LinkCompletion.Place, keepingSelection: Bool = false) {
        written = NSRange(location: place.replaceStart, length: textView.primarySelectedRange.location - place.replaceStart)
        // 新的还没到，到了再筛
        guard !isStale else { return }
        let rows = list.rows(matching: place.typed, composing: place.composing)
        guard !rows.isEmpty else {
            // 还有没读到的，也许就在里面
            if loading == nil { session.foundNothing() }
            return hideBubble()
        }
        session.didShow()
        let isSame = filtered.map { $0 == (place.typed, place.composing) } == true
        filtered = (place.typed, place.composing)
        bubble.content.update(rows, keepingSelection: keepingSelection || isSame, rowHeight: rowHeight)
        arrangeSoon()
    }

    // MARK: - 气泡

    private var rowHeight: CGFloat { max(44, UIFontMetrics(forTextStyle: .body).scaledValue(for: 44, compatibleWith: textView.traitCollection).rounded()) }

    /// 改字的同一刻量到的坐标可能是估的，等这次改动排完、滚完再量（docs/pitfalls/editor-layout.md）。
    private func arrangeSoon() {
        guard !isArranging else { return }
        isArranging = true
        DispatchQueue.main.async { [weak self] in
            self?.isArranging = false
            self?.arrange(isOpening: true)
        }
    }

    /// 滚动了，键盘、窗口的大小变了。
    func layoutDidChange() {
        if bubble.isShown { arrange(isOpening: false) }
    }

    private func arrange(isOpening: Bool) {
        guard session.isOpen, !bubble.content.rows.isEmpty, isOpening || bubble.isShown, let window = textView.window, let scene = window.windowScene,
              let surroundings = surroundings(), let start = textView.position(from: textView.beginningOfDocument, offset: written.location),
              let end = textView.position(from: start, offset: written.length) else { return }
        let first = textView.convert(textView.caretRect(for: start), to: nil), last = textView.convert(textView.caretRect(for: end), to: nil)
        // 那一行滚到顶栏上面、键盘后面去了
        let isCovered = last.maxY <= surroundings.area.minY || last.minY >= surroundings.area.maxY
        if isCovered, bubble.isShown { return bubble.cover() }
        // 跟着光标走。打的字折到了下一行的，两行都不盖
        let line = CGRect(x: last.minX, y: first.minY, width: 0, height: max(first.maxY, last.maxY) - first.minY)
        let style = window.overrideUserInterfaceStyle == .unspecified ? textView.overrideUserInterfaceStyle : window.overrideUserInterfaceStyle
        var area = surroundings.area
        for _ in 0..<2 {
            let place = LinkCompletionBubblePlace(
                rows: bubble.content.rows.count, rowHeight: rowHeight, beside: line, titleInset: LinkCompletionContent.titleInset,
                in: area, chromeBottom: surroundings.chromeBottom, wasAbove: isAbove
            )
            isAbove = place.isAbove
            bubble.show(in: scene, at: place, style: style)
            // 系统躲键盘时留得比我们算的多，把它往上挪，压住了正在写的那一行：照系统留的再摆一次（docs/pitfalls/keyboard.md）
            guard let real = bubble.realFrame, real.minY < line.maxY, line.minY < real.maxY else { return }
            area.size.height = real.maxY - area.minY
        }
    }

    private func hideBubble(animated: Bool = true) {
        bubble.hide(animated: animated)
        isAbove = nil
    }

    private func hide(animated: Bool = true) {
        loading?.cancel()
        loading = nil
        isStale = false
        hideBubble(animated: animated)
    }

    /// 选好了、按了 Esc、不在编辑了、要去做别的事：收起，也不再自己出来。
    func close(animated: Bool = true) {
        (hasInserted, hasDeleted, isIgnoringChange) = (false, false, false)
        session.close()
        hide(animated: animated)
    }

    // MARK: - 按键

    /// 列表开着、能用键选。拼音还没上屏时按键归输入法。
    private var takesKeys: Bool { session.isOpen && !isStale && !bubble.content.rows.isEmpty && !bubble.isCovered && composing == nil }

    /// 按下的这个键归不归这里管。没有选中的（只剩「..」）时，回车、Tab 照常。
    func takes(_ command: Any?) -> Bool {
        guard takesKeys else { return false }
        guard let input = (command as? UIKeyCommand)?.input, input == "\r" || input == "\t" else { return true }
        return bubble.content.selectedRow != nil
    }

    /// 返回 false 是这里已经处理了，系统不用再改字。
    func shouldChangeText(in ranges: [NSValue], replacementText text: String) -> Bool {
        guard takesKeys, let row = bubble.content.selectedRow else { return true }
        if text == "\n" || text == "\t" {
            choose(row)
            return false
        }
        // 按回车时，英文键盘先把前面的词自动改正、再把换行交过来：字一改，看着的那一行就不在了。列着候选时不让它改。
        // 只换最后一个字的放行：韩文、重音符就是这样边打边换的
        guard let range = ranges.first?.rangeValue, range.location >= written.location, range.length > 1, !text.isEmpty else { return true }
        return range == textView.primarySelectedRange
    }

    /// 接实体键盘时的键。一直都给，归不归这里管到按下的时候再问 `takes`：系统记着上一次问到的，列表刚出来就按上下键，
    /// 临时才给的还没生效，插入点就跑到别的行去了（iOS 27.3 模拟器）。Shift+Tab 和列表模块共用一条，在 `EditorTextView`。
    static let keyCommands: [UIKeyCommand] = {
        let keys: [(String, UIKeyModifierFlags)] = [
            (UIKeyCommand.inputUpArrow, []), (UIKeyCommand.inputDownArrow, []), ("p", .control), ("n", .control),
            (UIKeyCommand.inputPageUp, []), (UIKeyCommand.inputPageDown, []), ("\r", .shift),
            // 没有 Esc 键的键盘用 ⌘.
            (UIKeyCommand.inputEscape, []), (".", .command),
        ]
        return keys.map { input, modifiers in
            let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: #selector(EditorTextView.pressCompletionKey(_:)))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }()

    func press(_ command: UIKeyCommand) {
        guard takes(command), let input = command.input else { return }
        let count = bubble.content.rows.count, selected = bubble.content.selected
        /// 一页是露出来的那几行。
        let page = max(1, Int((bubble.frame.height - 2 * bubble.content.padding) / rowHeight))
        switch input {
        case UIKeyCommand.inputUpArrow, "p": bubble.content.select(((selected ?? 0) + count - 1) % count)
        case UIKeyCommand.inputDownArrow, "n": bubble.content.select(((selected ?? -1) + 1) % count)
        case UIKeyCommand.inputPageUp: bubble.content.select(max(0, (selected ?? 0) - page))
        case UIKeyCommand.inputPageDown: bubble.content.select(min(count - 1, (selected ?? 0) + page))
        case "\r", "\t": if let row = bubble.content.selectedRow { choose(row, replacingRest: true) }
        default: close()
        }
    }

    // MARK: - 选中

    private func choose(_ row: LinkCompletion.Row, replacingRest: Bool = false) {
        guard !isStale, session.isOpen else { return }
        isChoosing = true
        // 没上屏的拼音、英文键盘的行内预测先清掉，再换已经打的字：不清的话会留在正文里（docs/pitfalls/clipboard-drag-and-files.md）。
        // 不用 `unmarkText`：那是把拼音写进正文，撤销时会先退回到拼音。已经写成路径的那一截要留下，只能这样
        if textView.markedTextRange != nil {
            let settled = place?.settled ?? ""
            textView.setMarkedText(settled, selectedRange: NSRange(location: settled.utf16.count, length: 0))
            if !settled.isEmpty { textView.unmarkText() }
        }
        let place = place
        if let place, session.isShowing(place) {
            let edit = LinkCompletion.edit(choosing: row.item, at: place, typedAfter: session.typedAfter(place), replacingRest: replacingRest)
            if let start = textView.position(from: textView.beginningOfDocument, offset: edit.replaceRange.location),
               let end = textView.position(from: start, offset: edit.replaceRange.length), let range = textView.textRange(from: start, to: end) {
                textView.replace(range, withText: edit.replacement)
                textView.primarySelectedRange = edit.newSelection
                onDidProgrammaticEdit()
            }
        }
        isChoosing = false
        (hasInserted, hasDeleted, isIgnoringChange) = (false, false, false)
        session.close()
        // 文件夹、「..」接着列那里面的。气泡不收：收起再等的话，连按两次回车，第二次会换行
        if place != nil, row.item.kind == .folder || row.item.kind == .parent { update(after: .inserted("/")) }
        if !session.isOpen { hide() }
    }
}
