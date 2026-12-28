// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 写链接时的补全接上真的文本视图、窗口、索引和会话以后。什么时候开、怎么筛、写成什么在包里测（`MarkdownCoreTests/LinkCompletion…`），
/// 这里看的是：字怎么进来都认，触屏、屏幕键盘、实体键盘都选得了，气泡摆得对、该收的时候收，列的是真的文件和标题。
@MainActor
final class LinkCompletionTests: XCTestCase {
    private static let children: [WorkspacePath] = ["库/docs", "库/README.md", "库/release-notes.md", "库/读书笔记.md", "库/会议-笔记.md"]
    private static let all = ["docs", "README.md", "release-notes.md", "读书笔记.md", "会议-笔记.md"]
    private static let noExternal = ExternalFolderNames([:])

    /// 屏幕上的编辑器。候选写死：文稿在「库」里，`docs` 里只有 guide.md；标题由用例一批批给。
    @MainActor
    private struct Shown {
        let editor: EditorViewController
        let headings: AsyncStream<[LinkCompletion.Item]>.Continuation
        let close: () -> Void
        var view: EditorTextView { editor.textView }
        var module: LinkCompletionModule { view.linkCompletion! }
        var titles: [String] { module.bubble.isShown ? module.bubble.content.rows.map(\.item.title) : [] }
        var selected: String? { module.bubble.content.selectedRow?.item.title }
        /// 正文，`|` 是光标，一对 `|` 之间是选中的字。
        var text: String {
            let text = NSMutableString(string: view.text), range = view.primarySelectedRange
            if range.length > 0 { text.insert("|", at: NSMaxRange(range)) }
            text.insert("|", at: range.location)
            return text as String
        }
    }

    private func show(_ marked: String) async throws -> Shown {
        let (editor, close) = try showEditor(fitsWindow: true)
        let (stream, continuation) = AsyncStream<[LinkCompletion.Item]>.makeStream()
        editor.linkCompletionItems = { place in
            switch place.request {
            case .folder:
                let folder = LinkCompletion.folder(at: place, in: "库/稿.md", names: Self.noExternal)
                guard let children = folder == "库" ? Self.children : folder == "库/docs" ? ["库/docs/guide.md"] : nil else { return .ready([]) }
                return .ready(LinkCompletion.items(for: children, folders: ["库/docs"], names: Self.noExternal, at: place, in: "库/稿.md"))
            case .headings, .allHeadings: return .arriving(stream)
            }
        }
        let parts = marked.components(separatedBy: "|"), caret = parts[0].utf16.count
        editor.loadDocumentText(parts.joined(), restoreCaret: caret)
        editor.textView.becomeFirstResponder()
        editor.textView.primarySelectedRange = NSRange(location: caret, length: 0)
        // 键盘出来要一会儿，摆气泡得先知道它盖住多高
        try await Task.sleep(for: .milliseconds(300))
        return Shown(editor: editor, headings: continuation, close: close)
    }

    /// 实体键盘按下一个键：先看命令归不归它管。不归的返回 false，系统照自己的来。
    @discardableResult
    private func press(_ input: String, _ modifiers: UIKeyModifierFlags = [], in shown: Shown) throws -> Bool {
        let command = try XCTUnwrap(shown.view.keyCommands?.first { $0.input == input && $0.modifierFlags == modifiers }, input), action = try XCTUnwrap(command.action)
        guard shown.view.canPerformAction(action, withSender: command) else { return false }
        shown.view.perform(action, with: command)
        return true
    }

    /// 回车、Tab 是带着字来的，屏幕键盘、实体键盘一样。交给系统改字的返回 true。
    private func enter(_ key: String, in shown: Shown) -> Bool {
        shown.editor.textView(shown.view, shouldChangeTextInRanges: [NSValue(range: shown.view.primarySelectedRange)], replacementText: key)
    }

    // MARK: - 触屏、屏幕键盘、实体键盘

    func testTypingOpensTheListAndATapChooses() async throws {
        let shown = try await show("见[甲](|old.md)。")
        defer { shown.close() }
        shown.view.insertText("r")
        XCTAssertEqual(shown.titles, [])
        shown.view.deleteBackward()
        for letter in "./" { shown.view.insertText(String(letter)) }
        try await waitUntil { shown.titles == Self.all }
        XCTAssertEqual(shown.selected, "docs")
        shown.view.insertText("re")
        try await waitUntil { shown.titles == ["release-notes.md", "README.md"] }
        // 点第二行，后面剩下的旧地址一起换掉：触屏上没有 ⇧回车
        shown.module.bubble.content.onChoose(shown.module.bubble.content.rows[1])
        XCTAssertEqual(shown.text, "见[甲](./README.md|)。")
        XCTAssertEqual(shown.titles, [])
        XCTAssertTrue(shown.view.isFirstResponder, "键盘不收")
        // 一步撤销，撤销了也不再出来
        shown.view.undoManager?.undo()
        XCTAssertEqual(shown.view.text, "见[甲](./reold.md)。")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(shown.titles, [])
    }

    func testKeysChooseWhileTheListIsOpen() async throws {
        let shown = try await show("上一行\n[甲](|old.md)\n下一行")
        defer { shown.close() }
        // 没开的时候一个键都不拦
        for key in [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputEscape] { XCTAssertFalse(try press(key, in: shown), key) }
        for key in ["\r", "\t"] { XCTAssertFalse(try press(key, .shift, in: shown), key.debugDescription) }
        XCTAssertTrue(enter("\n", in: shown))
        shown.view.insertText("/")
        // 刚打完、气泡还没画出来就按，也认
        try press(UIKeyCommand.inputUpArrow, in: shown)
        try await waitUntil { shown.titles == Self.all }
        XCTAssertEqual(shown.selected, "会议-笔记.md", "到头绕回")
        try press(UIKeyCommand.inputDownArrow, in: shown)
        XCTAssertEqual(shown.selected, "docs")
        try press("n", .control, in: shown)
        XCTAssertEqual(shown.selected, "README.md")
        // 一页是露出来的那几行，横着的 iPad 开着键盘只露一两行
        for _ in Self.all { try press(UIKeyCommand.inputPageDown, in: shown) }
        XCTAssertEqual(shown.selected, "会议-笔记.md", "翻页到头停住")
        for _ in Self.all { try press(UIKeyCommand.inputPageUp, in: shown) }
        XCTAssertEqual(shown.selected, "docs")
        // 选文件夹接着列它里面的，中间不收起：连按两次回车不会换行
        XCTAssertFalse(enter("\n", in: shown))
        XCTAssertEqual(shown.titles, ["..", "guide.md"])
        XCTAssertEqual(shown.selected, "guide.md", "默认不选「..」")
        XCTAssertFalse(enter("\t", in: shown))
        XCTAssertEqual(shown.text, "上一行\n[甲](/docs/guide.md|old.md)\n下一行", "光标后面的字留着")
        XCTAssertTrue(enter("\n", in: shown), "收起以后回车照样换行")

        // ⇧回车连后面剩下的一起换掉
        shown.editor.loadDocumentText("[甲](docs|old.md)", restoreCaret: 0)
        shown.view.primarySelectedRange = NSRange(location: 8, length: 1)
        shown.view.insertText("/")
        try await waitUntil { shown.titles == ["..", "guide.md"] }
        try press("\r", .shift, in: shown)
        XCTAssertEqual(shown.text, "[甲](docs/guide.md|)")
        // Esc、⌘. 关掉
        for (key, isCommand) in [(UIKeyCommand.inputEscape, false), (".", true)] {
            shown.editor.loadDocumentText("[甲](", restoreCaret: 4)
            shown.view.insertText("/")
            try await waitUntil { shown.titles == Self.all }
            try press(key, isCommand ? .command : [], in: shown)
            XCTAssertEqual(shown.titles, [])
            shown.view.insertText("r")
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(shown.titles, [], "关掉以后接着打字不再出来")
        }
    }

    /// 格式栏「添加链接」从头写一个链接，插入点不用自己挪：写完文字点一下到圆括号里，选好文件再点一下到链接后面。只挪插入点的不算改过。
    func testTheLinkButtonWalksThroughTheLink() async throws {
        let shown = try await show("见|。")
        defer { shown.close() }
        let link = try XCTUnwrap(shown.view.inputAccessoryView?.button("添加链接"))
        func tap() { link.performPrimaryAction() }
        tap()
        XCTAssertEqual(shown.text, "见[|]()。")
        shown.view.insertText("读书")
        var edits = 0
        shown.editor.onUserTextEdit = { edits += 1 }
        tap()
        XCTAssertEqual(shown.text, "见[读书](|)。")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(shown.titles, [], "到了圆括号里也要打了字才出来")
        XCTAssertEqual(edits, 0)
        for letter in "./" { shown.view.insertText(String(letter)) }
        try await waitUntil { shown.titles == Self.all }
        shown.module.bubble.content.onChoose(shown.module.bubble.content.rows[3])
        XCTAssertEqual(shown.text, "见[读书](./读书笔记.md|)。")
        edits = 0
        tap()
        XCTAssertEqual(shown.text, "见[读书](./读书笔记.md)|。")
        XCTAssertEqual(edits, 0)
        // 列着候选时点它，收起，到链接后面
        shown.editor.loadDocumentText("[甲](.)乙", restoreCaret: 5)
        shown.view.insertText("/")
        try await waitUntil { shown.titles == Self.all }
        tap()
        XCTAssertEqual(shown.text, "[甲](./)|乙")
        XCTAssertEqual(shown.titles, [])
    }

    /// 「..」在最前面，默认不选，往上按才选得到；选了回上一级接着列。只剩它时没有选中的，回车照样换行。
    func testGoingUpAFolder() async throws {
        let shown = try await show("[甲](docs|)")
        defer { shown.close() }
        shown.view.insertText("/")
        try await waitUntil { shown.titles == ["..", "guide.md"] }
        try press(UIKeyCommand.inputUpArrow, in: shown)
        XCTAssertEqual(shown.selected, "..")
        XCTAssertFalse(enter("\n", in: shown))
        XCTAssertEqual(shown.text, "[甲](./|)")
        XCTAssertEqual(shown.titles, Self.all)
        XCTAssertEqual(shown.selected, "docs")
        // 打了字就不列它了
        shown.view.insertText("docs/g")
        try await waitUntil { shown.titles == ["guide.md"] }

        shown.editor.linkCompletionItems = { .ready(LinkCompletion.items(for: [], folders: [], names: Self.noExternal, at: $0, in: "库/深/稿.md")) }
        shown.editor.loadDocumentText("[甲](.)", restoreCaret: 5)
        shown.view.insertText("/")
        try await waitUntil { shown.titles == [".."] }
        XCTAssertNil(shown.selected)
        XCTAssertTrue(enter("\n", in: shown))
        XCTAssertFalse(try press("\r", .shift, in: shown))
        try press(UIKeyCommand.inputDownArrow, in: shown)
        XCTAssertEqual(shown.selected, "..")
    }

    /// Shift+Tab 列表和补全都要，系统同一个键只认头一条命令：没列着候选、只列着「..」时照样减少缩进。
    func testShiftTabStillStepsOutOfAList() async throws {
        let shown = try await show("- 甲\n  - 见[乙](|)")
        defer { shown.close() }
        XCTAssertEqual(shown.view.keyCommands?.filter { $0.input == "\t" && $0.modifierFlags == .shift }.count, 1)
        try press("\t", .shift, in: shown)
        XCTAssertEqual(shown.text, "- 甲\n- 见[乙](|)")
        shown.editor.linkCompletionItems = { .ready(LinkCompletion.items(for: [], folders: [], names: Self.noExternal, at: $0, in: "库/深/稿.md")) }
        shown.editor.loadDocumentText("- 甲\n  - 见[乙](.)", restoreCaret: 14)
        shown.view.insertText("/")
        try await waitUntil { shown.titles == [".."] }
        try press("\t", .shift, in: shown)
        XCTAssertEqual(shown.text, "- 甲\n- 见[乙](./|)")
        XCTAssertEqual(shown.titles, [])
    }

    /// 不是一个字一个字打进来的，光标前面碰巧是 `/`，也不出来；开着的收起。
    func testEditsMadeForTheUserDoNotOpenTheList() async throws {
        let shown = try await show("- 甲\n- 见[乙](docs/|")
        defer { shown.close() }
        XCTAssertFalse(enter("\t", in: shown), "列表项缩进")
        XCTAssertEqual(shown.text, "- 甲\n  - 见[乙](docs/|")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(shown.titles, [])
        // 真的粘贴：字要到后面的主循环才插进来
        for (marked, pasted, opened) in [("[甲](|)", "docs/", false), ("[甲](./|)", "README.md", true)] {
            let parts = marked.components(separatedBy: "|")
            shown.editor.loadDocumentText(parts.joined(), restoreCaret: parts[0].utf16.count)
            if opened {
                shown.view.deleteBackward()
                shown.view.insertText("/")
                try await waitUntil { shown.titles.count == 5 }
            }
            UIPasteboard.general.string = pasted
            shown.view.paste(nil)
            try await waitUntil("粘贴 \(pasted)") { shown.view.text == parts[0] + pasted + parts[1] }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(shown.titles, [], "粘贴了 \(pasted)")
        }
        // 另一个窗口改了字，接着在这边删一个：删字本来就不会让它出来
        shown.editor.syncTextFromPeerWindow("改过。[甲](docs/x)")
        shown.view.primarySelectedRange = NSRange(location: 13, length: 0)
        shown.view.deleteBackward()
        XCTAssertEqual(shown.view.text, "改过。[甲](docs/)")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(shown.titles, [])
    }

    /// 英文键盘的灰字预测晚一步才出来，也是往正文里插字：刚用键选好的那一行不能跳回第一行。
    func testLatePredictionKeepsTheChoice() async throws {
        let shown = try await show("见[甲](.|")
        defer { shown.close() }
        shown.view.insertText("/")
        shown.view.insertText("re")
        try await waitUntil { shown.titles == ["release-notes.md", "README.md"] }
        try press(UIKeyCommand.inputDownArrow, in: shown)
        shown.view.setMarkedText("ad", selectedRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(shown.selected, "README.md")
        XCTAssertFalse(enter("\n", in: shown))
        XCTAssertEqual(shown.text, "见[甲](./README.md|", "预测的字不留下")
    }

    /// 按回车时英文键盘先自动改正前面的词，再把换行交过来：列着候选时不让它改，选中的是按下去那一刻看到的那一行。
    func testAutocorrectionLeavesTheTypedNameAlone() async throws {
        let shown = try await show("见[甲](.|)")
        defer { shown.close() }
        func correct(_ range: NSRange, to word: String) -> Bool {
            shown.editor.textView(shown.view, shouldChangeTextInRanges: [NSValue(range: range)], replacementText: word)
        }
        shown.view.insertText("/")
        for letter in "reda" { shown.view.insertText(String(letter)) }
        try await waitUntil { shown.titles.first == "README.md" }
        XCTAssertFalse(correct(NSRange(location: 7, length: 4), to: "red"))
        XCTAssertFalse(correct(NSRange(location: 9, length: 2), to: "ad"), "只改后面一截的也一样")
        XCTAssertTrue(correct(NSRange(location: 10, length: 1), to: "á"), "边打边换最后一个字的放行")
        XCTAssertTrue(correct(NSRange(location: 7, length: 4), to: ""), "删字不拦")
        XCTAssertTrue(correct(NSRange(location: 11, length: 0), to: "m"), "打字不拦")
        XCTAssertFalse(enter("\n", in: shown))
        XCTAssertEqual(shown.text, "见[甲](./README.md|)")
        XCTAssertTrue(correct(NSRange(location: 7, length: 6), to: "red"), "收起以后照常")
    }

    /// 拼音还没上屏：边打边筛，按键归输入法，点一行就选中，拼音不留在正文里。
    func testPinyinThatIsNotCommitted() async throws {
        let shown = try await show("[甲](./|)")
        defer { shown.close() }
        func compose(_ letters: String) { shown.view.setMarkedText(letters, selectedRange: NSRange(location: letters.utf16.count, length: 0)) }
        compose("du")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(shown.titles, [], "拼音打到一半不会开")
        compose("")
        shown.view.deleteBackward()
        shown.view.insertText("/")
        try await waitUntil { shown.titles.count == 5 }
        compose("bi")
        try await waitUntil { shown.titles == ["读书笔记.md", "会议-笔记.md"] || shown.titles == ["会议-笔记.md", "读书笔记.md"] }
        XCTAssertFalse(try press(UIKeyCommand.inputDownArrow, in: shown), "上下键归输入法挑字")
        XCTAssertTrue(enter("\n", in: shown), "回车也归输入法")
        // 对不上的先不管，接着列着
        compose("bix")
        try await waitUntil { shown.titles.count == 5 }
        compose("dush")
        try await waitUntil { shown.titles == ["读书笔记.md"] }
        shown.module.bubble.content.onChoose(shown.module.bubble.content.rows[0])
        XCTAssertEqual(shown.text, "[甲](./读书笔记.md|)")
        XCTAssertNil(shown.view.markedTextRange)
        shown.view.undoManager?.undo()
        XCTAssertEqual(shown.view.text, "[甲](./)", "撤销一次就回到选之前，不留拼音")

        // 实体键盘开着拼音打路径，整串都不上屏，音节之间还垫着细空格：照样进那个文件夹里筛，点了整条都对
        shown.view.primarySelectedRange = NSRange(location: 6, length: 0)
        compose("do\u{2006}c\u{2006}s")
        compose("do\u{2006}c\u{2006}s/")
        try await waitUntil { shown.titles == ["..", "guide.md"] }
        shown.module.bubble.content.onChoose(shown.module.bubble.content.rows[1])
        XCTAssertEqual(shown.text, "[甲](./docs/guide.md|)")
        XCTAssertNil(shown.view.markedTextRange)
        shown.editor.loadDocumentText("[甲](.)", restoreCaret: 5)
        shown.view.insertText("/")
        try await waitUntil { shown.titles.count == 5 }
        compose("docs/\u{2006}g")
        try await waitUntil { shown.titles == ["guide.md"] }
        shown.module.bubble.content.onChoose(shown.module.bubble.content.rows[0])
        XCTAssertEqual(shown.text, "[甲](./docs/guide.md|)")
        XCTAssertNil(shown.view.markedTextRange)
        // 整串一起上屏的也接着列
        shown.editor.loadDocumentText("[甲](.)", restoreCaret: 5)
        shown.view.insertText("/")
        try await waitUntil { shown.titles.count == 5 }
        compose("docs/gu")
        shown.view.unmarkText()
        try await waitUntil { shown.titles == ["guide.md"] }
        XCTAssertFalse(enter("\n", in: shown))
        XCTAssertEqual(shown.text, "[甲](./docs/guide.md|)")
    }

    // MARK: - 气泡

    /// 等气泡弹出来，返回它的窗口。上一条用例里正在收的那个还没拿掉，它已经不接点按。
    private func bubbleWindow(_ shown: Shown) async throws -> UIWindow {
        var found: UIWindow?
        try await waitUntil("气泡弹出来") {
            let frame = shown.module.bubble.frame
            found = shown.view.window?.windowScene?.windows.first { !$0.canBecomeKey && $0.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil) != nil }
            return found?.rootViewController?.presentedViewController?.isBeingPresented == false
        }
        return try XCTUnwrap(found)
    }

    /// 屏幕上只剩格式条时，也不压住正在写的那一行。iPad 上格式条下面还叠着系统的快捷栏，系统的弹出框这时躲得比我们算的远，会往上推。
    func testBubbleGivesWayWhenOnlyTheFormatBarIsShown() async throws {
        for paragraphs in 2...5 {
            let shown = try await show(String(repeating: "一段字。\n\n", count: paragraphs) + "[甲](|)\n\n" + String(repeating: "一段字。\n\n", count: 40))
            defer { shown.close() }
            let view = shown.view
            view.inputView = UIView()
            view.reloadInputViews()
            try await waitUntil("只剩格式条") { (1..<200).contains(shown.editor.coveredHeight) }
            view.insertText("/")
            let list = try await bubbleWindow(shown).rootViewController?.presentedViewController?.view, real = try XCTUnwrap(list.map { $0.convert($0.bounds, to: nil) })
            let end = try XCTUnwrap(view.selectedTextRange?.end), line = view.convert(view.caretRect(for: end), to: nil)
            XCTAssertFalse(real.minY < line.maxY && line.minY < real.maxY, "前面 \(paragraphs) 段：盖住了正在写的那一行，\(real) \(line)")
        }
    }

    /// 贴着正在写的那一行，左右跟着光标，不盖住它，也不到键盘后面去。窗口不抢键盘，气泡以外点得到下面。
    func testBubbleStaysOutOfTheWay() async throws {
        let shown = try await show(String(repeating: "一段字。\n\n", count: 6) + "[甲](|)\n\n" + String(repeating: "一段字。\n\n", count: 40))
        defer { shown.close() }
        let view = shown.view, main = try XCTUnwrap(view.window)
        shown.view.insertText("/")
        let bubble = try await bubbleWindow(shown), area = main.bounds.inset(by: main.safeAreaInsets).insetBy(dx: 16, dy: 0)
        func check(_ step: String, rows: CGFloat? = nil) async throws {
            // 系统真的照算好的摆上去了
            try await waitUntil("\(step)：弹出框的位置") {
                // 键盘来得晚（横着的 iPad），把正在写的那一行盖住了，气泡先藏着：滚出来
                if bubble.isHidden { view.scrollRangeToVisible(view.primarySelectedRange) }
                guard !bubble.isHidden, let list = bubble.rootViewController?.presentedViewController?.view else { return false }
                let real = list.convert(list.bounds, to: nil), frame = shown.module.bubble.frame
                return abs(real.minX - frame.minX) < 1 && abs(real.minY - frame.minY) < 1 && abs(real.width - frame.width) < 1 && abs(real.height - frame.height) < 1
                    && rows.map { frame.height == $0 * 44 + 24 } != false
            }
            let end = try XCTUnwrap(view.selectedTextRange?.end), line = view.convert(view.caretRect(for: end), to: nil), frame = shown.module.bubble.frame
            let wanted = line.minX - LinkCompletionContent.titleInset - shown.module.bubble.content.padding
            XCTAssertEqual(frame.minX, max(area.minX, min(wanted, area.maxX - frame.width)), accuracy: 1, "\(step)：没跟着光标")
            XCTAssertFalse(frame.minY < line.maxY && line.minY < frame.maxY, "\(step)：盖住了正在写的那一行，\(frame) \(line)")
            XCTAssertLessThanOrEqual(min(abs(frame.minY - line.maxY), abs(frame.maxY - line.minY)), 10, "\(step)：没贴着那一行")
            let own = shown.editor.view.convert(shown.editor.view.bounds, to: nil)
            XCTAssertLessThanOrEqual(frame.maxY, own.maxY - shown.editor.coveredHeight, "\(step)：到键盘后面去了")
        }
        try await check("刚弹出")
        view.setContentOffset(CGPoint(x: 0, y: view.contentOffset.y + 40), animated: false)
        try await check("滚了一点")
        shown.view.insertText("读")
        try await waitUntil { shown.titles == ["读书笔记.md"] }
        try await check("只剩一行", rows: 1)

        shown.view.insertText("书笔记")
        try await waitUntil { shown.module.bubble.frame.minX > area.minX }
        try await check("接着打")

        XCTAssertTrue(main.isKeyWindow)
        let frame = shown.module.bubble.frame
        XCTAssertNotNil(bubble.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil))
        XCTAssertNil(bubble.hitTest(CGPoint(x: frame.midX, y: frame.maxY + 20), with: nil))

        // 那一行滚出去了先藏着，按键也不归它；滚回来还在
        let offset = view.contentOffset
        view.setContentOffset(CGPoint(x: 0, y: offset.y + 1_500), animated: false)
        XCTAssertTrue(bubble.isHidden)
        XCTAssertFalse(try press(UIKeyCommand.inputDownArrow, in: shown))
        view.setContentOffset(offset, animated: false)
        XCTAssertFalse(bubble.isHidden)
        try await check("滚回来")
    }

    /// 要去做别的事、正文被别处换掉了，就收起。
    func testWhatClosesTheList() async throws {
        let shown = try await show("[甲](|)")
        defer { shown.close() }
        for (step, act) in [
            ("撤销", { shown.view.undoManager?.undo() }), ("另一个窗口改了字", { shown.editor.syncTextFromPeerWindow("改过。[甲](/)") }),
            ("重新载入", { shown.editor.reloadExternalText("[甲](/)后来") }), ("滑动返回", { shown.editor.dismissLinkCompletion() }),
            ("选中了一段", { shown.view.primarySelectedRange = NSRange(location: 0, length: 2) }), ("光标去了别处", { shown.view.primarySelectedRange = NSRange(location: 0, length: 0) }),
            ("收键盘", { shown.view.resignFirstResponder() }),
        ] as [(String, () -> Void)] {
            shown.editor.loadDocumentText("[甲]()", restoreCaret: 4)
            shown.view.becomeFirstResponder()
            shown.view.primarySelectedRange = NSRange(location: 4, length: 0)
            shown.view.insertText("/")
            try await waitUntil(step) { shown.titles.count == 5 }
            act()
            try await waitUntil(step) { shown.titles.isEmpty }
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertEqual(shown.titles, [], "\(step)以后又冒出来了")
        }
    }

    /// 代码块、行内代码、公式里写的不是链接。
    func testCodeIsLeftAlone() async throws {
        let shown = try await show("")
        defer { shown.close() }
        for marked in ["```\n[甲](|)\n```\n", "`[甲](|)`", "$$\n[甲](|)\n$$\n", "    [甲](|)\n"] {
            let parts = marked.components(separatedBy: "|")
            shown.editor.loadDocumentText(parts.joined(), restoreCaret: parts[0].utf16.count)
            shown.view.insertText("/")
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertEqual(shown.titles, [], marked)
        }
    }

    // MARK: - 标题

    /// 标题算好一批列一批：已经列出来的不挪，选中的那一行不变。原来开着的留到新的来，这中间不能选。
    func testHeadingsArriveInBatches() async throws {
        let shown = try await show("[甲](|)")
        defer { shown.close() }
        // 是文件还是标题，对这里都一样
        func batch(_ titles: [WorkspacePath]) throws -> [LinkCompletion.Item] {
            LinkCompletion.items(for: titles, folders: [], names: Self.noExternal, at: try XCTUnwrap(LinkCompletion.place(in: "[甲](#)", caret: 5)), in: "库/稿.md")
        }
        shown.view.insertText("/")
        try await waitUntil { shown.titles.count == 5 }
        shown.view.deleteBackward()
        shown.view.insertText("#")
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(try press(UIKeyCommand.inputDownArrow, in: shown), "还没到，没有可选的")
        shown.headings.yield(try batch(["第一章", "第二章"]))
        try await waitUntil { shown.titles == ["第一章", "第二章"] }
        try press(UIKeyCommand.inputDownArrow, in: shown)
        shown.headings.yield(try batch(["第三章"]))
        try await waitUntil { shown.titles == ["第一章", "第二章", "第三章"] }
        XCTAssertEqual(shown.selected, "第二章")
        // 打的字还没有对得上的，等后面的
        shown.view.insertText("附录")
        try await waitUntil { shown.titles.isEmpty }
        shown.headings.yield(try batch(["附录一"]))
        try await waitUntil { shown.titles == ["附录一"] }
        shown.headings.finish()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(shown.titles, ["附录一"])
        XCTAssertFalse(enter("\n", in: shown))
        XCTAssertEqual(shown.text, "[甲](#附录一|)")
    }

    // MARK: - 真的索引和会话

    private func makeApp(_ env: FolderEnvironment, cloud: URL? = nil, gate: DownloadGate? = nil) -> (shared: SharedAppStore, window: WindowModel) {
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: cloud, localDeviceName: "iPhone",
            trashItem: { try FileManager.default.removeItem(at: $0) },
            downloadUbiquitousItem: { url, placeholder in
                guard let gate else { throw CancellationError() }
                return try await gate.download(logicalURL: url, placeholderURL: placeholder)
            },
            securityScope: env.ledger.system, newFolderID: TestFolderID.maker(env.defaults)
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, backupDirectory: env.root.appending(path: "Backups", directoryHint: .isDirectory))
        return (shared, WindowModel(shared: shared, isPrimaryWindow: false))
    }

    /// 在这一篇里写到这里，列出来的是哪些（来源不空的写在括号里），选了会写成什么。
    private func listed(_ address: String, in session: DocumentSession, _ shared: SharedAppStore) async throws -> [String] {
        let text = "[甲](" + address, place = try XCTUnwrap(LinkCompletion.place(in: text as NSString, caret: text.utf16.count), address)
        var items: [LinkCompletion.Item] = []
        switch shared.linkCompletionItems(at: place, in: session) {
        case .ready(let ready): items = ready
        case .arriving(let batches): for await batch in batches { items += batch }
        }
        return items.map { "\($0.title)\($0.source.map { "（\($0)）" } ?? "") \($0.insertion)" }
    }

    func testListsWhatIsReallyThere() async throws {
        let env = try makeFolderEnvironment()
        try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "# 稿\n", "第10章.md": "# 十\n", "第2章.md": "# 二\n## 节 一\n", "b.txt": "", ".隐藏.md": "# 藏\n"])
        try makeFolder(env, "Documents/斟酌笔记/图 片", ["封面.png": ""])
        try makeFolder(env, "Documents/斟酌笔记/空", [:])
        try makeFolder(env, "Documents/别的", ["外.md": "# 外\n"])
        try Data("# 散\n".utf8).write(to: env.documents.appending(path: "散.md"))
        let app = makeApp(env)
        let session = try await loadedSession("斟酌笔记/稿.md", in: app.window), other = try await loadedSession("斟酌笔记/第2章.md", in: app.window)
        // 和文件列表一样的先后
        let own = app.shared.store.children(of: "斟酌笔记").map(\.name)
        let withParent = try await listed("./", in: session, app.shared), inFolder = Array(withParent.dropFirst())
        XCTAssertEqual(withParent.first, "..（本地工作区） ../", "旁边还有一个根文件夹")
        XCTAssertEqual(inFolder.map { String($0.split(separator: " ").dropLast().joined(separator: " ")) }, own)
        XCTAssertEqual(Set(inFolder), ["空 空/", "图 片 图%20片/", "稿.md 稿.md", "第2章.md 第2章.md", "第10章.md 第10章.md", "b.txt b.txt"])
        let inPictures = try await listed("图%20片/", in: session, app.shared), outside = try await listed("../", in: session, app.shared)
        XCTAssertEqual(inPictures, "..（斟酌笔记） ./|封面.png 封面.png".components(separatedBy: "|"))
        XCTAssertEqual(Set(outside), ["斟酌笔记 斟酌笔记/", "别的 别的/", "散.md 散.md"], "放着根文件夹的那一层")
        // 写全的，从哪一篇里都一样
        let local = try await listed("Local://", in: session, app.shared), inOther = try await listed("Local://别的/", in: session, app.shared)
        XCTAssertEqual(local, outside)
        XCTAssertEqual(inOther, ["..（本地工作区） Local://", "外.md 外.md"])
        // 没存盘的标题也在；没打开的读盘
        appendTextWithoutKeyboard("\n## 新写的\n", to: other, in: app.window)
        appendTextWithoutKeyboard("\n## 本篇新写的\n", to: session, in: app.window)
        let headings = try await listed("第2章#", in: session, app.shared), closed = try await listed("第10章.md#", in: session, app.shared)
        XCTAssertEqual(headings, ["二 二", "节 一 节-一", "新写的 新写的"])
        XCTAssertEqual(closed, ["十 十"])
        let mine = try await listed("#", in: session, app.shared), pictures = try await listed("图%20片/封面.png#", in: session, app.shared)
        XCTAssertEqual(mine, ["稿 稿", "本篇新写的 本篇新写的"])
        XCTAssertEqual(pictures, [])
        let everywhere = try await listed("##", in: session, app.shared)
        XCTAssertEqual(Array(everywhere.prefix(2)), ["稿 #稿", "本篇新写的 #本篇新写的"], "本篇的在前")
        XCTAssertEqual(Set(everywhere.dropFirst(2)), [
            "二（第2章.md） 第2章.md#二", "节 一（第2章.md） 第2章.md#节-一", "新写的（第2章.md） 第2章.md#新写的", "十（第10章.md） 第10章.md#十",
        ], "别的根文件夹里的不列")
        // 散文件：同一层是各个根文件夹和散文件
        let loose = try await loadedSession("散.md", in: app.window)
        let atRoot = try await listed("./", in: loose, app.shared), below = try await listed("别的/", in: loose, app.shared), missing = try await listed("没有/", in: loose, app.shared)
        XCTAssertEqual(Set(atRoot), ["斟酌笔记 斟酌笔记/", "别的 别的/", "散.md 散.md"])
        XCTAssertEqual(below, ["..（本地工作区） ./", "外.md 外.md"])
        XCTAssertEqual(missing, [])
        // 不是 Markdown 的不列
        let plain = try await loadedSession("斟酌笔记/b.txt", in: app.window)
        let inPlain = try await listed("./", in: plain, app.shared)
        XCTAssertEqual(inPlain, [])
    }

    /// 写全的路径从本机的文稿里列得出 iCloud 和外部文件夹里的，连标题一起。
    func testListsOtherPlaces() async throws {
        let env = try makeFolderEnvironment()
        try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "# 稿\n"])
        try makeFolder(env, "Cloud/日记", ["甲 1.md": "# 甲\n"])
        let folder = try makeFolder(env, "外面/资料", ["手册.md": "# 手册\n"])
        let app = makeApp(env, cloud: env.root.appending(path: "Cloud", directoryHint: .isDirectory))
        try await pick(folder, in: app.window)
        let session = try await loadedSession("斟酌笔记/稿.md", in: app.window)
        for (written, expected) in [
            ("iCloud://", ["日记 日记/"]), ("iCloud://日记/", ["甲 1.md 甲%201.md"]), ("iCloud://日记/甲%201.md#", ["甲 甲"]),
            ("External://", ["资料 资料/"]), ("External://资料/", ["手册.md 手册.md"]), ("Local://", ["斟酌笔记 斟酌笔记/"]),
            ("iCloud://没有/", []), ("./", ["稿.md 稿.md"]),
        ] {
            let items = try await listed(written, in: session, app.shared)
            XCTAssertEqual(items, expected, written)
        }
    }

    /// 只在云端的列得出文件名，不为了它的标题去下载。
    func testCloudOnlyDocumentsAreNotOpened() async throws {
        let env = try makeFolderEnvironment(), gate = DownloadGate()
        let folder = try makeFolder(env, "Cloud/斟酌笔记", ["稿.md": "# 稿\n"])
        try Data().write(to: folder.appending(path: ".乙.md.icloud"))
        let app = makeApp(env, cloud: env.root.appending(path: "Cloud", directoryHint: .isDirectory), gate: gate)
        let session = try await loadedSession("iCloud://斟酌笔记/稿.md", in: app.window)
        let files = try await listed("./", in: session, app.shared), headings = try await listed("乙.md#", in: session, app.shared)
        let everywhere = try await listed("##", in: session, app.shared)
        XCTAssertEqual(Set(files), ["稿.md 稿.md", "乙.md 乙.md"])
        XCTAssertEqual(headings, [])
        XCTAssertEqual(everywhere, ["稿 #稿"])
        XCTAssertEqual(gate.callCount, 0)
    }
}
