// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import GameController
import ImageIO
import MarkdownCore
import UIKit
import UniformTypeIdentifiers
import WebKit
import XCTest
@testable import MDMdE

@MainActor
final class EditorInteractionTests: XCTestCase {
    /// 等粘贴完成，再让一轮运行循环跑完：UIKit 粘贴收尾会把光标改回末尾。
    private func waitForPaste(_ condition: () -> Bool) async throws {
        try await waitUntil("粘贴完成", condition)
        try await Task.sleep(for: .milliseconds(80))
    }

    /// 组着字，颜色和选好字以后一样：标题、引用、行内代码、围栏的语言名、链接，第一个字母起就对。和正文一样的（代码块、公式也是）照系统的来。
    func testMarkedTextHasTheColorItWillEndUpWith() throws {
        let editor = EditorViewController(preferences: EditorPreferences())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = editor
        window.makeKeyAndVisible()
        defer {
            editor.teardown()
            window.isHidden = true
        }
        let view = editor.textView
        view.becomeFirstResponder()
        let layout = try XCTUnwrap(view.textLayoutManager)

        // 段落副本的颜色在修复前也是对的，只有实际绘制时能看出组字串被系统画成了黑色。
        func renderedLine() throws -> Data {
            view.layoutIfNeeded()
            layout.ensureLayout(for: layout.documentRange)
            let caret = try XCTUnwrap(layout.textContentManager?.location(layout.documentRange.location, offsetBy: view.primarySelectedRange.location - 1))
            let line = try XCTUnwrap(layout.textLayoutFragment(for: caret)?.textLineFragments.first)
            return UIGraphicsImageRenderer(size: CGSize(width: 240, height: 60)).pngData { context in
                line.draw(at: CGPoint(x: 4, y: 32), in: context.cgContext)
            }
        }

        // `|` 是光标
        for before in [
            "# 标题|", "标题|\n===", "# 标题$x|$", "> 引用|", "前`代码|`后", "前`|`后", "> 引用`|代码`", "字<kbd>键|</kbd>",
            "```|", "~~~|\n代码\n~~~", "[链接|](https://a.b)", "~~删掉|~~", "- [x] 完成|", "> 引用\n|", "> # 标题|", "- # 标题|",
        ] {
            let parts = before.components(separatedBy: "|"), caret = parts[0].utf16.count
            editor.loadDocumentText(parts.joined(), restoreCaret: caret)
            view.selectedRanges = [NSRange(location: caret, length: 0)]
            view.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0))
            XCTAssertNotNil(view.markedTextRange, before)
            XCTAssertNotNil(view.markedTextColor?("pin"), before)
            let composing = try renderedLine()
            view.unmarkText()
            XCTAssertEqual(try renderedLine(), composing, before)
            view.setAttributedMarkedText(NSAttributedString(string: "音"), selectedRange: NSRange(location: 1, length: 0))
            XCTAssertNotNil(view.markedTextRange, before)
            let choosing = try renderedLine()
            view.unmarkText()
            XCTAssertEqual(try renderedLine(), choosing, before)
            XCTAssertEqual(view.text, parts.joined(separator: "pin音"))
            XCTAssertEqual(view.textStorage.attribute(.foregroundColor, at: caret, effectiveRange: nil) as? UIColor,
                           view.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, "\(before)，颜色写进了文本存储")
        }

        // 自己带着颜色来的（英文键盘的行内预测，还没打的字是灰的）原样画，不跟着变成代码的颜色
        editor.loadDocumentText("`let`", restoreCaret: 4)
        view.selectedRanges = [NSRange(location: 4, length: 0)]
        let predicted = NSMutableAttributedString(string: "ter")
        predicted.addAttribute(.foregroundColor, value: UIColor.systemGray, range: NSRange(location: 1, length: 2))
        view.setAttributedMarkedText(predicted, selectedRange: NSRange(location: 1, length: 0))
        let predicting = try renderedLine()
        view.setAttributedMarkedText(NSAttributedString(string: "ter"), selectedRange: NSRange(location: 1, length: 0))
        XCTAssertNotEqual(try renderedLine(), predicting)
        view.unmarkText()

        for before in ["> 引用\n\n|", "前`代码`后|", "|前`代码`", "# 标题\n|", "- 列表|", "```\n代码|\n```", "```\n|", "---\nt: |\n---", "    代码|", "前$x|$", "> ```\n> 代码|", "- 列表\n  接着|"] {
            let parts = before.components(separatedBy: "|"), caret = parts[0].utf16.count
            editor.loadDocumentText(parts.joined(), restoreCaret: caret)
            view.selectedRanges = [NSRange(location: caret, length: 0)]
            XCTAssertNil(view.markedTextColor?("pin"), before)
        }
    }

    /// 顶部留白变大（横幅出来）、变回去：没在打字时，停在最顶的跟着让位，滚到中间的不动；
    /// 正在打字时正文不动，写着的那一行不会被推到键盘后面，要被横幅盖住了才让出来。
    func testBannersOnlyMoveTheTextWhenTheyHaveTo() throws {
        let editor = EditorViewController(preferences: EditorPreferences())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = editor
        window.makeKeyAndVisible()
        defer {
            editor.teardown()
            window.isHidden = true
        }
        let view = editor.textView, line = "一行字\n"
        func inset(_ top: CGFloat) {
            editor.updateChromeInsets(top: top, bottom: 80)
            editor.view.layoutIfNeeded()
        }
        func caretTop() throws -> CGFloat { view.caretRect(for: try XCTUnwrap(view.selectedTextRange).end).minY - view.contentOffset.y }

        for lines in [9, 200] {
            editor.loadDocumentText(String(repeating: line, count: lines), restoreCaret: 0)
            inset(100)
            view.setContentOffset(CGPoint(x: 0, y: -100), animated: false)
            inset(230)
            XCTAssertEqual(view.contentOffset.y, -230, accuracy: 1)
            inset(100)
            XCTAssertEqual(view.contentOffset.y, -100, accuracy: 1)
        }
        view.setContentOffset(CGPoint(x: 0, y: 700), animated: false)
        inset(230)
        XCTAssertEqual(view.contentOffset.y, 700, accuracy: 1)
        inset(100)
        XCTAssertEqual(view.contentOffset.y, 700, accuracy: 1)

        view.becomeFirstResponder()
        for (row, start) in [(8, -100), (40, 700)] as [(Int, CGFloat)] {
            view.selectedRanges = [NSRange(location: row * line.utf16.count, length: 0)]
            view.setContentOffset(CGPoint(x: 0, y: start), animated: false)
            let before = try caretTop()
            XCTAssertGreaterThan(before, 230)
            inset(230)
            XCTAssertEqual(try caretTop(), before, accuracy: 1, "写着第\(row + 1)行，正文没动")
            inset(100)
            XCTAssertEqual(try caretTop(), before, accuracy: 1)
        }
        view.selectedRanges = [NSRange(location: 0, length: 0)]
        view.setContentOffset(CGPoint(x: 0, y: -100), animated: false)
        inset(230)
        XCTAssertGreaterThanOrEqual(try caretTop(), 230, "第一行会被盖住，要让出来")
        inset(100)
        XCTAssertEqual(view.contentOffset.y, -100, accuracy: 1, "横幅收起，回到最顶")
    }

    /// 光标在第一行打着字，顶部留白变小又变回去（转成横屏再转回来）：正文仍旧停在最顶。
    /// 行比光标高，按光标算会差几点，字号越大差得越多；光标在后面几行时照旧不动。
    func testTypingOnTheFirstLineStaysAtTheVeryTop() throws {
        let editor = EditorViewController(preferences: EditorPreferences())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = editor
        window.makeKeyAndVisible()
        defer {
            editor.teardown()
            window.isHidden = true
        }
        let view = editor.textView, line = "一行字\n"
        func inset(_ top: CGFloat) {
            editor.updateChromeInsets(top: top, bottom: 80)
            editor.view.layoutIfNeeded()
        }
        for size in [-4, 0, 8] as [Double] {
            editor.updatePreferences(EditorPreferences(fontSizeOffset: size))
            editor.loadDocumentText(String(repeating: line, count: 200), restoreCaret: 0)
            inset(115)
            view.becomeFirstResponder()
            view.setContentOffset(CGPoint(x: 0, y: -115), animated: false)
            inset(58)
            XCTAssertEqual(view.contentOffset.y, -58, accuracy: 0.5)
            inset(115)
            XCTAssertEqual(view.contentOffset.y, -115, accuracy: 0.5, "字号加\(size)")
        }
        view.selectedRanges = [NSRange(location: 3 * line.utf16.count, length: 0)]
        view.setContentOffset(CGPoint(x: 0, y: -58), animated: false)
        inset(58)
        inset(100)
        XCTAssertEqual(view.contentOffset.y, -58, accuracy: 0.5, "光标在第4行，没有被盖住")
    }

    /// 第一段是折成几行的大标题，正在第二行打字，顶上出来横幅：第二行没被盖住，正文不动；在第一行打字的贴着最顶。
    func testBannerDoesNotPushDownAWrappedHeading() throws {
        let (editor, close) = try showEditor(EditorPreferences())
        defer { close() }
        let view = editor.textView, title = "# " + String(repeating: "很长的标题", count: 20)
        editor.loadDocumentText(title + "\n\n" + String(repeating: "正文\n", count: 200), restoreCaret: 0)
        func inset(_ top: CGFloat) {
            editor.updateChromeInsets(top: top, bottom: 80)
            editor.view.layoutIfNeeded()
        }
        inset(60)
        let layout = try XCTUnwrap(view.textLayoutManager)
        let lines = try XCTUnwrap(layout.textLayoutFragment(for: layout.documentRange.location)).textLineFragments
        XCTAssertGreaterThan(lines.count, 1, "前提：标题折行")
        view.becomeFirstResponder()
        for (line, moves) in [(0, true), (1, false)] {
            view.selectedRanges = [NSRange(location: lines[line].characterRange.location + 3, length: 0)]
            view.setContentOffset(CGPoint(x: 0, y: -60), animated: false)
            inset(75)
            XCTAssertEqual(view.contentOffset.y, moves ? -75 : -60, accuracy: 0.5, "光标在第\(line + 1)行")
            inset(60)
        }
    }

    /// 查找时顶上出来一条横幅：正看着的那一处不能被它盖住。
    func testFindResultMovesOutFromUnderABanner() throws {
        let view = EditorTextView(usingTextLayoutManager: true)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 100
        view.text = String(repeating: "第一行\n", count: 90)
        view.layoutIfNeeded()
        let module = FindModule(textView: view) { _ in }
        module.install()
        defer { module.teardown() }
        let start = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: 160))
        let range = try XCTUnwrap(view.textRange(from: start, to: XCTUnwrap(view.position(from: start, offset: 2))))
        module.viewportChanged(keyboardOverlap: 300)
        view.contentOffset.y = view.contentSize.height - 800
        XCTAssertTrue(module.reveal(range))
        view.contentInset.top = 230
        module.viewportChanged(keyboardOverlap: 300)
        XCTAssertGreaterThanOrEqual(view.firstRect(for: range).minY - view.contentOffset.y, 230)
    }

    func testFindResultStaysAboveKeyboardWhenItGrows() throws {
        let view = EditorTextView(usingTextLayoutManager: true)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 100
        view.textContainerInset.bottom = 500
        view.text = String(repeating: "第一行\n", count: 90) + "文末"
        view.layoutIfNeeded()
        let module = FindModule(textView: view) { _ in }
        module.install()
        defer { module.teardown() }

        let start = try XCTUnwrap(view.position(from: view.endOfDocument, offset: -2))
        let range = try XCTUnwrap(view.textRange(from: start, to: view.endOfDocument))
        module.viewportChanged(keyboardOverlap: 120)
        XCTAssertTrue(module.reveal(range))
        XCTAssertLessThanOrEqual(view.firstRect(for: range).maxY, view.bounds.maxY - 120)
        module.viewportChanged(keyboardOverlap: 440)
        XCTAssertLessThanOrEqual(view.firstRect(for: range).maxY, view.bounds.maxY - 440)
        XCTAssertGreaterThanOrEqual(view.firstRect(for: range).minY, view.bounds.minY + 100)
        module.forgetResult()
        view.setContentOffset(.zero, animated: false)
        module.viewportChanged(keyboardOverlap: 300)
        XCTAssertEqual(view.contentOffset.y, 0)
    }

    /// 手机横屏开着软键盘，顶栏和两行的查找栏之间只剩两点高：匹配处贴着查找栏的上沿露出来，再补几次也停在原处，不上下来回跳。
    func testFindResultSitsOnTheFindBarWhenThereIsNoRoom() throws {
        let view = EditorTextView(usingTextLayoutManager: true)
        view.frame = CGRect(x: 0, y: 0, width: 844, height: 370)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 58
        view.textContainerInset.bottom = 400
        view.text = String(repeating: "第一行\n", count: 90)
        view.layoutIfNeeded()
        let module = FindModule(textView: view) { _ in }
        module.install()
        defer { module.teardown() }
        module.viewportChanged(keyboardOverlap: 310)
        for offset in [0, 40, 160, 356, 4] {
            let start = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: offset))
            let range = try XCTUnwrap(view.textRange(from: start, to: XCTUnwrap(view.position(from: start, offset: 2))))
            XCTAssertTrue(module.reveal(range))
            let y = view.contentOffset.y, rect = view.firstRect(for: range).offsetBy(dx: 0, dy: -y)
            XCTAssertLessThanOrEqual(rect.maxY, 60.5, "第\(offset)个字")
            XCTAssertGreaterThanOrEqual(rect.minY, 0, "第\(offset)个字")
            for _ in 0..<3 { XCTAssertTrue(module.reveal(range)) }
            XCTAssertEqual(view.contentOffset.y, y, accuracy: 0.5, "第\(offset)个字")
        }
    }

    /// 带着上次的词重新打开查找：系统先滚到匹配处，再报会话开始，键盘和查找栏最后才出来，那时还要给它们让位。
    /// 布局指南有时少算几十点，键盘通知报的才对，取盖得多的；会话结束以后不再追着它。
    func testFindResultFoundBeforeTheSessionBeginsStillMakesWay() throws {
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.makeKeyAndVisible()
        let view = EditorTextView(usingTextLayoutManager: true), size = window.bounds.size
        view.frame = window.bounds
        view.contentInsetAdjustmentBehavior = .never
        view.textContainerInset.bottom = 500
        view.text = String(repeating: "第一行\n", count: 90)
        window.addSubview(view)
        view.layoutIfNeeded()
        let module = FindModule(textView: view) { _ in }
        module.install()
        defer {
            module.teardown()
            window.isHidden = true
        }
        module.viewportChanged(keyboardOverlap: 0)
        let start = try XCTUnwrap(view.closestPosition(to: CGPoint(x: 10, y: size.height - 120)))
        let range = try XCTUnwrap(view.textRange(from: start, to: XCTUnwrap(view.position(from: start, offset: 2))))
        func bottom() -> CGFloat { view.firstRect(for: range).maxY - view.contentOffset.y }

        XCTAssertTrue(module.reveal(range))
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 0.5, "键盘还没出来，本来就看得见")
        module.sessionChanged(active: true)
        module.viewportChanged(keyboardOverlap: 266)
        XCTAssertLessThanOrEqual(bottom(), size.height - 266, "会话开始以后键盘才出来")
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: size.height - 300, width: size.width, height: 300),
        ])
        XCTAssertLessThanOrEqual(bottom(), size.height - 300, "指南少算了34点")

        module.sessionChanged(active: false)
        view.setContentOffset(.zero, animated: false)
        module.viewportChanged(keyboardOverlap: 0)
        module.viewportChanged(keyboardOverlap: 300)
        XCTAssertEqual(view.contentOffset.y, 0)
    }

    /// 手机横屏开着软键盘，顶栏和格式条之间放不下“最后一段加底下的留白”：在文末打字、换行，光标一直露着，打一个字不跳一下。
    /// 连一行都放不下时贴着格式条，下沿不被压住。
    func testTypingAtTheEndStaysInViewWhenThereIsNoRoom() async throws {
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.makeKeyAndVisible()
        let view = EditorTextView(usingTextLayoutManager: true)
        view.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
        view.contentInsetAdjustmentBehavior = .never
        view.textContainerInset.bottom = 56
        view.font = .systemFont(ofSize: 24)
        window.addSubview(view)
        let module = CaretModule(textView: view, drawn: { [] }, place: { _, _ in }, bringIntoLayout: { _ in }, scroll: { $0() })
        module.install()
        let edge: CGFloat = 390 - 284
        for (top, ending) in [(58, ""), (58, "\n"), (92, ""), (92, "\n")] as [(CGFloat, String)] {
            view.contentInset = UIEdgeInsets(top: top, left: 0, bottom: 284, right: 0)
            view.text = String(repeating: "第一行\n", count: 60) + "文末" + ending
            view.layoutIfNeeded()
            let round = "顶上\(top)，末尾\(ending.debugDescription)"
            func caret() throws -> CGRect { view.caretRect(for: try XCTUnwrap(view.selectedTextRange).end) }
            let end = try XCTUnwrap(view.position(from: view.endOfDocument, offset: -ending.utf16.count))
            view.selectedTextRange = view.textRange(from: end, to: end)
            XCTAssertTrue(view.becomeFirstResponder())
            try await Task.sleep(for: .milliseconds(800))
            for key in ["字", "字", "\n", "字", "字"] {
                let before = view.contentOffset.y
                view.insertText(key)
                try await Task.sleep(for: .milliseconds(500))
                let shown = try caret().offsetBy(dx: 0, dy: -view.contentOffset.y)
                XCTAssertGreaterThanOrEqual(shown.minY, min(top, edge - shown.height) - 1, "\(round)，打\(key.debugDescription)")
                XCTAssertLessThanOrEqual(shown.maxY, edge + 1, "\(round)，打\(key.debugDescription)")
                if key == "字" { XCTAssertEqual(view.contentOffset.y, before, accuracy: 1, "\(round)，在同一行里打字") }
            }
            // 换键盘、点同一行时，系统也会来露一次
            let settled = view.contentOffset.y
            for _ in 1...3 {
                view.scrollRectToVisible(try caret(), animated: false)
                XCTAssertEqual(view.contentOffset.y, settled, accuracy: 1, "\(round)，已经露着")
            }
        }
        // 键盘收完才关窗口（docs/pitfalls/keyboard.md）
        let hidden = expectation(forNotification: UIResponder.keyboardDidHideNotification, object: nil)
        view.resignFirstResponder()
        await fulfillment(of: [hidden], timeout: 10)
        module.teardown()
        window.isHidden = true
    }

    /// 拖着选择柄往下选好几屏，松手时系统要把整块选区露出来（键盘通知一来就这样）：放不下，不跳回选区开头。放得下的照样露出来。
    func testALongSelectionDoesNotPullTheTextBack() throws {
        let view = EditorTextView(usingTextLayoutManager: true)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset = UIEdgeInsets(top: 103, left: 0, bottom: 389, right: 0)
        view.text = (1...200).map { "第\($0)行" }.joined(separator: "\n")
        view.layoutIfNeeded()
        let module = CaretModule(textView: view, drawn: { [] }, place: { _, _ in }, bringIntoLayout: { _ in }, scroll: { $0() })
        module.install()
        defer { module.teardown() }
        /// 选中从第几行到第几行，返回这一块有多大
        func select(_ lines: ClosedRange<Int>) throws -> CGRect {
            let text = view.text as NSString
            let start = text.range(of: "第\(lines.lowerBound)行").location, end = NSMaxRange(text.range(of: "第\(lines.upperBound)行"))
            view.primarySelectedRange = NSRange(location: start, length: end - start)
            let range = try XCTUnwrap(view.selectedTextRange)
            return view.caretRect(for: range.start).union(view.caretRect(for: range.end))
        }

        let long = try select(5...60)
        let y = long.maxY - 300
        view.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        view.scrollRectToVisible(long, animated: false)
        XCTAssertEqual(view.contentOffset.y, y, accuracy: 0.5, "选了好几屏")

        let short = try select(62...64)
        view.setContentOffset(CGPoint(x: 0, y: short.minY - 600), animated: false)
        view.scrollRectToVisible(short, animated: false)
        XCTAssertLessThanOrEqual(short.maxY - view.contentOffset.y, 844 - 389 + 1, "选了几行，躲在键盘后面")
    }

    /// 修复重构计划 2B：格式条还在键盘窗口里时模块就被拆掉、释放（关页、切文稿），格式条随后离开窗口时已经没人发「收起」，
    /// 窄屏常驻面板一直以为格式条还在、不再出来。拆除时自己补发一次。
    func testFormatBarTeardownReportsBarGoneEvenIfModuleIsReleasedFirst() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let textView = EditorTextView(usingTextLayoutManager: true)
        window.addSubview(textView)
        let structure = DocumentStructureModule(textView: textView)
        var module: FormatBarModule? = FormatBarModule(
            textView: textView,
            structure: structure,
            preferences: EditorPreferences(),
            shownPath: { "" },
            onDidProgrammaticEdit: {}
        )
        module?.install()
        let bar = try XCTUnwrap(textView.inputAccessoryView)

        let shown = expectation(forNotification: .editorFormatBarDidChangeVisibility, object: textView) { note in
            note.userInfo?["onScreen"] as? Bool == true
        }
        window.addSubview(bar)   // 格式条随键盘进了窗口
        wait(for: [shown], timeout: 1)

        let gone = expectation(forNotification: .editorFormatBarDidChangeVisibility, object: textView) { note in
            note.userInfo?["onScreen"] as? Bool == false
        }
        module?.teardown()
        module = nil
        bar.removeFromSuperview()   // 键盘收完、格式条离开窗口：这时模块早没了
        wait(for: [gone], timeout: 1)
    }

    /// 修复重构计划 2B：查找开着时模块被拆掉，系统随后异步发来的「查找结束」因为 `findModule` 已经置空被吞掉，
    /// 窄屏常驻面板一直以为还在查找。拆除时会话还开着就自己补发一次结束；没开过查找不发。
    func testFindTeardownReportsSessionEnded() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let textView = EditorTextView(usingTextLayoutManager: true)
        textView.text = "查找的内容"
        window.addSubview(textView)
        let module = FindModule(textView: textView) { _ in }
        module.install()
        let interaction = try XCTUnwrap(textView.findInteraction)

        let began = expectation(forNotification: FindModule.sessionDidChange, object: textView) { note in
            note.userInfo?["active"] as? Bool == true
        }
        textView.findInteraction(interaction, didBegin: UITextSearchingFindSession(searchableObject: textView))
        wait(for: [began], timeout: 1)

        let ended = expectation(forNotification: FindModule.sessionDidChange, object: textView) { note in
            note.userInfo?["active"] as? Bool == false
        }
        module.teardown()
        wait(for: [ended], timeout: 1)
    }

    func testContentSizeSurvivesRotationWithReparentAndPendingChromeInsets() throws {
        let longText = "# 横竖屏切换回归测试\n\n"
            + String(repeating: "这是一段用来验证 TextKit 2 在横竖屏切换与换容器后仍能维持完整滚动高度的示例正文。\n\n", count: 80)
            + "文档结束。\n"
        let host = try FixedSizeHost()
        var container = EditorContainerController()
        host.place(container, width: 812, height: 375)

        let editor = EditorViewController(preferences: EditorPreferences())
        defer {
            container.releaseClaim()
            editor.teardown()
            host.window.isHidden = true
        }

        editor.loadDocumentText(longText, restoreCaret: 0)
        container.claim(editor)
        editor.updateChromeInsets(top: 58, bottom: 41, leading: 44, trailing: 44)
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        func assertHealthyHeight(_ label: String, width: CGFloat) throws {
            let tv = editor.textView
            XCTAssertEqual(tv.bounds.width, width, accuracy: 0.5, "\(label): 正文没有按这个宽度排版，后面的断言都是空过")
            let tlm = try XCTUnwrap(tv.textLayoutManager)
            let cm = try XCTUnwrap(tlm.textContentManager)
            let prevLoc = try XCTUnwrap(cm.location(cm.documentRange.endLocation, offsetBy: -1))
            let lastFragment = try XCTUnwrap(tlm.textLayoutFragment(for: prevLoc))
            XCTAssertGreaterThan(tv.contentSize.height, 2000, "\(label): contentSize 被卡在极小高度 \(tv.contentSize)")
            XCTAssertGreaterThan(lastFragment.layoutFragmentFrame.minY, 1500, "\(label): 末段排版坐标归零 \(lastFragment.layoutFragmentFrame)")
        }

        /// 转屏的同时换了容器（系统把分栏整棵重建时会这样），照 SwiftUI 的次序：新容器先认领、先传新边距，再切到新尺寸，最后拆掉旧容器。
        /// 旧容器不能留着再认领一次：它排在新容器后面，编辑器不会回来。
        func rotate(toWidth width: CGFloat, height: CGFloat, top: CGFloat, bottom: CGFloat, sides: CGFloat) {
            let old = container
            let new = EditorContainerController()
            container = new
            UIView.animate(withDuration: 0.1) {
                new.claim(editor)
                editor.updateChromeInsets(top: top, bottom: bottom, leading: sides, trailing: sides)
                host.place(new, width: width, height: height)
                new.view.setNeedsLayout()
                new.view.layoutIfNeeded()
            }
            host.dismantle(old)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }

        try assertHealthyHeight("横屏初始", width: 812)

        // 稍微滚离顶部再转屏
        editor.textView.setContentOffset(CGPoint(x: 0, y: 7), animated: false)
        editor.textView.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        rotate(toWidth: 375, height: 812, top: 106, bottom: 114, sides: 0)
        try assertHealthyHeight("横屏转竖屏", width: 375)
        XCTAssertEqual(editor.textView.contentInset.top, 106, accuracy: 0.5)
        assertMargins(editor.textView, atLeast: 11)
        XCTAssertEqual(editor.textView.textContainerInset.bottom, 142, accuracy: 0.5)

        rotate(toWidth: 812, height: 375, top: 58, bottom: 41, sides: 44)
        try assertHealthyHeight("竖屏转回横屏", width: 812)
        XCTAssertEqual(editor.textView.contentInset.top, 58, accuracy: 0.5)
        assertMargins(editor.textView, atLeast: 11, leading: 44, trailing: 44)
        XCTAssertEqual(editor.textView.textContainerInset.bottom, 140, accuracy: 0.5)
    }

    /// 同一个编辑器有新旧两个容器的时候（离开一篇文稿又马上回来，旧的那一页还在淡出），旧的还会再更新一次。
    /// 编辑器已经挂到新的这边了，留白、外观只听新的；新的先拆掉，编辑器回到原来那边，照那边最后要的样子摆。
    func testEditorListensOnlyToTheContainerItIsIn() {
        let editor = EditorViewController(preferences: EditorPreferences())
        let old = EditorContainerController(), new = EditorContainerController()
        defer {
            old.releaseClaim()
            editor.teardown()
        }
        var applied: [String] = []
        func update(_ container: EditorContainerController, _ name: String) {
            container.configure = { _ in applied.append(name) }
            container.claim(editor)
        }
        update(old, "旧")
        update(new, "新")
        update(old, "旧的又更新一次")
        XCTAssertEqual(applied, ["旧", "新"])
        update(new, "新的又更新一次")
        XCTAssertEqual(applied.last, "新的又更新一次")
        new.releaseClaim()
        XCTAssertEqual(applied.last, "旧的又更新一次")
    }

    /// 正文左右两边到安全区的空差不多宽，不少于 `margin`，多出来的不到半个字（那一栏取整数个字）。右边少的那一点留给标点，
    /// 字齐不齐在 `testAParagraphSitsInTheMiddle` 里量。
    private func assertMargins(
        _ view: UITextView, atLeast margin: CGFloat, leading: CGFloat = 0, trailing: CGFloat = 0,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let left = view.textContainerInset.left - leading, right = view.textContainerInset.right - trailing
        XCTAssertTrue(0...4 ~= left - right, "左边空了\(left)，右边\(right)", file: file, line: line)
        XCTAssertTrue(margin - 0.5...margin + 9 ~= left, "左边空了\(left)", file: file, line: line)
    }

    /// 左对齐的中文排成网格，左边、右边空得一样宽，夹着标点的行也排满：各种宽度、字号，开没开行号都一样，也都不超过「正文宽度」。
    /// 开着行号又窄得放不下时，左边从行号栏的细线算起。量的是排出来的字，不是设置的边距：汉字不是正好一个字号那么宽，标点又比汉字宽一点，差在哪边都看得出来。
    func testAParagraphSitsInTheMiddle() throws {
        let host = try FixedSizeHost(), container = EditorContainerController(), editor = EditorViewController(preferences: EditorPreferences())
        defer {
            container.releaseClaim()
            editor.teardown()
            host.window.isHidden = true
        }
        host.place(container, width: 390, height: 844)
        container.claim(editor)
        let view = editor.textView, layout = try XCTUnwrap(view.textLayoutManager)
        let plain = String(repeating: "斟酌是一款原生的写作编辑器", count: 20)
        let prose = String(repeating: "写作时先把想到的记下来，长短不必计较；写完再回头看，哪里啰唆就删掉，哪里含糊就补上一句。改到自己读着顺了，再给别人看，别人停下来的地方，多半没写清楚。", count: 4)
        editor.loadDocumentText("\(plain)\n\(prose)", restoreCaret: 0)
        for (width, side) in [(375, 0), (390, 0), (402, 0), (440, 0), (812, 50), (834, 0), (1194, 0)] as [(CGFloat, CGFloat)] {
            host.place(container, width: width, height: 844)
            editor.updateChromeInsets(top: 100, bottom: 80, leading: side, trailing: side)
            for (size, showsNumbers) in [(0.0, false), (0, true), (-4, false), (-4, true), (4, false), (4, true)] {
                editor.updatePreferences(EditorPreferences(showsLineNumbers: showsNumbers, fontSizeOffset: size))
                container.view.layoutIfNeeded()
                view.layoutIfNeeded()
                let what = "宽\(width)，字号\(size)，行号\(showsNumbers)"
                let gutter = try XCTUnwrap(view.subviews.compactMap { $0 as? GutterCanvasView }.first).frame
                let isGutterAtEdge = showsNumbers && gutter.minX < side + 1, edge = isGutterAtEdge ? gutter.maxX : side
                var paragraphs: [NSTextLayoutFragment] = []
                layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { paragraphs.append($0); return true }
                XCTAssertEqual(paragraphs.count, 2, what)
                let lines = paragraphs[0].textLineFragments.dropLast()
                let characters = try XCTUnwrap(lines.first).characterRange.length
                XCTAssertGreaterThan(lines.count, 3, what)
                for line in lines {
                    let start = view.textContainerInset.left + paragraphs[0].layoutFragmentFrame.minX + line.typographicBounds.minX
                    let end = start + line.typographicBounds.width
                    XCTAssertEqual(start - edge, width - side - end, accuracy: 1, what)
                    XCTAssertGreaterThan(start - edge, isGutterAtEdge ? 12 : 15.5, what)
                    XCTAssertLessThanOrEqual(end - start, 700, "\(what)，超过「正文宽度」")
                }
                // 只有下一个字是标点时才少一个：标点不能放在行首，前一个字跟着它换行
                for line in paragraphs[1].textLineFragments.dropLast() {
                    let start = line.characterRange.location, count = line.characterRange.length
                    let next = (prose as NSString).substring(with: NSRange(location: start + characters, length: 1))
                    XCTAssertEqual(count, "，。；".contains(next) ? characters - 1 : characters, "\(what)，第\(start)个字起的那一行")
                }
                if showsNumbers { XCTAssertGreaterThanOrEqual(gutter.minX, side, "\(what)，行号让开刘海") }
            }
        }
    }

    /// 开行号、边栏拉出来，当场只记着，等布局时行号和正文一起到位。行号画在文本视图里面、文字底下：
    /// 顶栏后面的边缘虚化也在文本视图里，画在外面就虚化不到它。
    func testGutterAndTextAlignOnFirstLayoutAfterSidebarAndPreferenceChanges() throws {
        let editor = EditorViewController(preferences: EditorPreferences())
        defer { editor.teardown() }
        editor.view.frame = CGRect(x: 0, y: 0, width: 956, height: 440)
        editor.loadDocumentText("第一行\n第二行", restoreCaret: 0)
        editor.view.layoutIfNeeded()
        let textView = editor.textView
        let gutter = try XCTUnwrap(textView.subviews.first { $0 is GutterCanvasView })
        XCTAssertLessThan(try XCTUnwrap(textView.subviews.firstIndex(of: gutter)), 3, "垫在文字底下")
        XCTAssertTrue(gutter.isHidden)

        editor.updatePreferences(EditorPreferences(showsLineNumbers: true))
        editor.view.layoutIfNeeded()
        XCTAssertFalse(gutter.isHidden)
        XCTAssertGreaterThan(gutter.frame.width, 0)
        XCTAssertEqual(textView.textContainerInset.left, gutter.frame.maxX + 8, accuracy: 0.5)
        XCTAssertGreaterThan(gutter.frame.minX, 60, "两侧空得多，行号挂在正文旁边")

        let oldInset = textView.textContainerInset, oldFrame = gutter.frame
        editor.updateChromeInsets(top: 58, bottom: 41, leading: 320, trailing: 62)
        XCTAssertEqual(textView.textContainerInset, oldInset)
        XCTAssertEqual(gutter.frame, oldFrame)
        editor.view.layoutIfNeeded()
        XCTAssertEqual(gutter.frame.minX, 320, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(textView.textContainerInset.left, gutter.frame.maxX + 8)
        XCTAssertLessThan(textView.textContainerInset.left, gutter.frame.maxX + 17)
    }

    /// 文末的空行、空文稿和别的行一样高：打第一个字之前、之后，光标和行号都在原处；一行行往下，行号隔得一样远。
    /// 以前文末的空行矮一截，最后两个行号叠在一起（作者报的，2026-12-25）。
    func testTheEmptyLastLineIsAsTallAsTheOthers() throws {
        for (showsNumbers, size) in [(true, 0), (true, -4), (true, 8), (false, 0), (false, 8)] as [(Bool, Double)] {
            let (editor, close) = try showEditor(EditorPreferences(showsLineNumbers: showsNumbers, fontSizeOffset: size))
            defer { close() }
            let view = editor.textView, gutter = try XCTUnwrap(view.subviews.compactMap { $0 as? GutterCanvasView }.first)
            view.becomeFirstResponder()
            func place() -> (caret: CGRect, numbers: [CGFloat]) {
                view.layoutIfNeeded()
                return (view.caretRect(for: view.endOfDocument), showsNumbers ? gutter.entries.map(\.firstLineBaselineY) : [])
            }
            for text in ["", "\n", "甲\n", "甲\n\n", "甲\r\n\r\n", "# 甲\n", "- 甲\n\n\n"] {
                let what = "行号\(showsNumbers)，字号\(size)，\(text.debugDescription)"
                editor.loadDocumentText(text, restoreCaret: (text as NSString).length)
                for step in ["载入", "再打一个回车"] {
                    if step != "载入" { view.insertText("\n") }
                    let before = place()
                    view.insertText("a")
                    let after = place()
                    XCTAssertEqual(before.caret.minY, after.caret.minY, accuracy: 0.5, "\(what)，\(step)，光标")
                    XCTAssertEqual(before.caret.height, after.caret.height, accuracy: 1, "\(what)，\(step)，光标")
                    XCTAssertEqual(before.numbers.count, after.numbers.count, "\(what)，\(step)")
                    for (old, new) in zip(before.numbers, after.numbers) { XCTAssertEqual(old, new, accuracy: 0.5, "\(what)，\(step)，行号") }
                    let gaps = zip(before.numbers.dropFirst(), before.numbers).map { $0 - $1 }
                    for gap in gaps { XCTAssertEqual(gap, gaps[0], accuracy: 0.5, "\(what)，\(step)，隔得不一样远：\(gaps)") }
                    view.deleteBackward()
                }
            }
        }
    }

    /// 打着字行号多了一位、又删回去，栏宽都不变，正文一点不动，数字也放得下；一下粘贴一大段才变宽；重新载入照行数来。
    /// 以前当场变宽，每行可能少放一个字，整篇在手底下重新折行（作者报的，2026-12-25）。
    func testTypingPastARoundNumberKeepsTheColumn() throws {
        let line = "海面上没有风，船身却一直在轻轻地晃，写到这里会折行，再写长一点也还是这样，远处的灯一明一灭。"
        for size in [-4, 0, 8] as [Double] {
            for count in [99, 999] {
                let (editor, close) = try showEditor(EditorPreferences(showsLineNumbers: true, fontSizeOffset: size))
                defer { close() }
                let view = editor.textView, gutter = try XCTUnwrap(view.subviews.compactMap { $0 as? GutterCanvasView }.first)
                /// 栏宽放得下最大的那个行号
                func assertNumbersFit(_ what: String) {
                    let widest = (String(LineIndex(text: view.text).lineCount) as NSString).size(withAttributes: [.font: gutter.gutterFont]).width
                    XCTAssertLessThanOrEqual(widest, gutter.bounds.width, "字号\(size)，\(count)行，\(what)")
                }
                let text = Array(repeating: line, count: count).joined(separator: "\n")
                editor.loadDocumentText(text, restoreCaret: (text as NSString).length)
                editor.view.layoutIfNeeded()
                editor.scrollToZeroBasedLine(count - 1)
                view.becomeFirstResponder()
                view.primarySelectedRange = NSRange(location: (view.text as NSString).length, length: 0)
                editor.view.layoutIfNeeded()
                let inset = view.textContainerInset, top = editor.currentTopLine, offset = view.contentOffset.y
                for step in 1...3 {
                    view.insertText("\n")
                    editor.view.layoutIfNeeded()
                    XCTAssertEqual(view.textContainerInset.left, inset.left, "字号\(size)，\(count)行，打第\(step)个回车")
                    XCTAssertEqual(view.textContainerInset.right, inset.right)
                    XCTAssertGreaterThanOrEqual(view.contentOffset.y, offset - 1)
                    XCTAssertGreaterThanOrEqual(editor.currentTopLine, top - 0.1)
                    assertNumbersFit("打第\(step)个回车")
                }
                for _ in 1...3 { view.deleteBackward() }
                editor.view.layoutIfNeeded()
                XCTAssertEqual(view.textContainerInset.left, inset.left, "删回去")

                view.insertText(String(repeating: "\n字", count: count * 11))
                editor.view.layoutIfNeeded()
                XCTAssertGreaterThan(view.textContainerInset.left, inset.left, "多了两位，放不下，要变宽")
                assertNumbersFit("粘贴一大段")
                editor.loadDocumentText("甲", restoreCaret: 0)
                editor.view.layoutIfNeeded()
                XCTAssertLessThanOrEqual(view.textContainerInset.left, inset.left, "重新载入，照行数来")
            }
        }
    }

    /// 行号只收看得见的那几段：下面的段落没排过版，多收一段就要多生成一段的显示副本，长文里打开、打每个字都会卡。
    /// 排好以后屏幕上每一行都有号，对着那一行的字；回车、删行当场就改，组着字也一样；文末的空行、空文稿也有。
    func testLineNumbersCoverTheScreenAndNothingMore() throws {
        let (editor, close) = try showEditor(EditorPreferences(showsLineNumbers: true))
        defer { close() }
        let view = editor.textView, gutter = try XCTUnwrap(view.subviews.compactMap { $0 as? GutterCanvasView }.first)
        func check(_ step: String) throws {
            XCTAssertLessThan(gutter.entries.count, 60, "\(step)，还没排版")
            view.layoutIfNeeded()
            XCTAssertLessThan(gutter.entries.count, 60, step)
            let lines = LineIndex(text: view.text), numbers = gutter.entries.map(\.lineNumber)
            func line(at y: CGFloat) throws -> Int {
                let point = CGPoint(x: view.textContainerInset.left + 1, y: view.contentOffset.y + y)
                return lines.oneBasedLine(atUTF16Offset: view.offset(from: view.beginningOfDocument, to: try XCTUnwrap(view.closestPosition(to: point))))
            }
            let shown = try line(at: view.adjustedContentInset.top + 1)...line(at: view.bounds.height - 1)
            XCTAssertEqual(numbers.filter(shown.contains), Array(shown), step)
            XCTAssertEqual(gutter.frame.minY - gutter.originY, view.textContainerInset.top, accuracy: 0.5, "\(step)，画布和正文错开了")
            for entry in gutter.entries where shown.contains(entry.lineNumber) {
                let start = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: lines.lineStarts[entry.lineNumber - 1]))
                let caret = view.caretRect(for: start), baseline = entry.firstLineBaselineY + view.textContainerInset.top
                XCTAssertTrue(caret.minY...caret.maxY ~= baseline, "\(step)，第\(entry.lineNumber)行的号画在\(baseline)，字在\(caret)")
            }
        }
        editor.loadDocumentText(try longSample(), restoreCaret: 0)
        try check("载入长文")
        view.becomeFirstResponder()
        for line in [800, LineIndex(text: view.text).lineCount - 1] {
            editor.scrollToZeroBasedLine(line)
            try check("跳到第\(line)行")
            for text in ["字", "\n", "\n一\n二\n", "", ""] {
                if text.isEmpty { view.deleteBackward() } else { view.insertText(text) }
                try check("第\(line)行\(text.isEmpty ? "删一个字" : "输入\(text.debugDescription)")")
            }
            view.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0))
            try check("第\(line)行组着字")
            view.insertText("中")
            try check("第\(line)行选了词")
        }
        for text in ["", "一行", "一行\n", "\n"] {
            editor.loadDocumentText(text, restoreCaret: 0)
            try check("只有\(text.debugDescription)")
        }
    }

    /// 一下滚出去很远（拖滚动条）：报给预览的就是停下的那一行。当场还没排版，只估得出个大概，差着几十行，得等排好再报；
    /// 松手以后不会再有别的滚动来补报，报错了预览就一直停在别处。
    func testJumpingFarReportsTheLineItLandsOn() throws {
        let (editor, close) = try showEditor(EditorPreferences())
        defer { close() }
        let view = editor.textView
        editor.loadDocumentText(try longSample(), restoreCaret: 0)
        view.layoutIfNeeded()
        var reported: [Double] = []
        editor.onTopLineChanged = { reported.append($0) }
        for distance in [2_000, 60_000, 20_000, 9_000, 45_000] as [CGFloat] {
            reported = []
            view.setContentOffset(CGPoint(x: 0, y: distance), animated: false)
            view.layoutIfNeeded()
            XCTAssertGreaterThan(editor.currentTopLine, 20)
            for line in reported { XCTAssertEqual(line, editor.currentTopLine, accuracy: 0.5, "跳到\(distance)点") }
            XCTAssertFalse(reported.isEmpty, "跳到\(distance)点")
        }
    }

    /// 长文拖滚动条跳到远处，点哪一段就选中哪一段；按住空格把光标拖出屏幕、选了好几屏再拖选择柄，也都接着眼前的字走。
    ///
    /// 这几种操作里，系统都会去碰屏幕外的段落，TextKit 的坐标就和画面错开（`HitTestingModule`）。照错开的坐标找，选中的是几段到上千段以外的字，
    /// 接着打的字也写到那里。这里按系统实际的问法各问一遍，每次都把屏幕上的段落挨个点一下。
    func testPointsMapToWhatIsOnScreenAfterJumpingFar() throws {
        // 段落有长有短，没排过的才估不准；整齐的样例里碰不到
        var random = SplitMix(state: 3)
        let text = (1...2400).map { "【\($0)】" + String(repeating: "这一段有长有短，占的行数各不相同。", count: .random(in: 0...6, using: &random)) }
            .joined(separator: "\n\n") as NSString
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
        defer { close() }
        editor.loadDocumentText(text as String, restoreCaret: 0)
        view.layoutIfNeeded()
        let layout = try XCTUnwrap(view.textLayoutManager)
        func scroll(by distance: CGFloat, steps: Int) {
            let start = view.contentOffset.y
            for step in 1...steps {
                view.contentOffset.y = start + distance * CGFloat(step) / CGFloat(steps)
                view.layoutIfNeeded()
            }
        }
        func offset(at point: CGPoint) throws -> Int { view.offset(from: view.beginningOfDocument, to: try XCTUnwrap(view.closestPosition(to: point))) }
        /// 屏幕上从头到尾露出来的各段
        func shown() throws -> [ScrollAnchor.Paragraph] {
            try XCTUnwrap(view.scrollAnchor).drawn.filter { $0.minY >= view.bounds.minY && $0.minY + $0.height <= view.bounds.maxY }
        }
        func assertEveryParagraphIsUnderTheFinger(_ what: String) throws {
            let shown = try shown()
            XCTAssertGreaterThan(shown.count, 5, what)
            for paragraph in shown {
                let found = try offset(at: CGPoint(x: 120, y: paragraph.minY + paragraph.height / 2))
                XCTAssertEqual(text.paragraphRange(for: NSRange(location: found, length: 0)).location, paragraph.start, what)
            }
        }
        /// 手指出了上沿、下沿：停在屏幕边上，由系统接着滚
        func assertStopsAtTheEdges(_ what: String) throws {
            let shown = try shown()
            for beyond in [40, 150] as [CGFloat] {
                XCTAssertEqual(try offset(at: CGPoint(x: 120, y: view.bounds.minY - beyond)), try XCTUnwrap(shown.first).start, accuracy: 300, "\(what)，上沿外")
                XCTAssertEqual(try offset(at: CGPoint(x: 120, y: view.bounds.maxY + beyond)), try XCTUnwrap(shown.last).start, accuracy: 300, "\(what)，下沿外")
            }
        }
        var strayed = 0
        for stop in 1...8 {
            // 拖过去，松手以后还滑一小段
            scroll(by: view.contentSize.height * .random(in: 0.1...0.7, using: &random) - view.contentOffset.y, steps: 8)
            scroll(by: 600, steps: 10)
            // 点一下：系统先问 (0,0)
            _ = view.closestPosition(to: .zero)
            try assertEveryParagraphIsUnderTheFinger("第\(stop)处，点一下")
            // 按住空格移光标
            try assertStopsAtTheEdges("第\(stop)处，移光标")
            try assertEveryParagraphIsUnderTheFinger("第\(stop)处，移完光标")

            // 从眼前往下选五屏，先抓末尾的选择柄，再滚回来抓开头的
            let from = try XCTUnwrap(shown().first).start
            scroll(by: 5 * view.bounds.height, steps: 40)
            let to = try XCTUnwrap(shown().dropFirst(3).first).start + 2
            view.selectedRanges = [NSRange(location: from, length: to - from)]
            view.layoutIfNeeded()
            for handle in ["末尾", "开头"] {
                let what = "第\(stop)处，拖\(handle)的选择柄"
                if handle == "开头" { scroll(by: -5 * view.bounds.height, steps: 40) }
                // 抓起来时，系统按两头画在哪儿反查选区的起止
                let rects = view.selectionRects(for: try XCTUnwrap(view.selectedTextRange))
                let first = try XCTUnwrap(rects.first { $0.containsStart }).rect, last = try XCTUnwrap(rects.first { $0.containsEnd }).rect
                XCTAssertEqual(try offset(at: CGPoint(x: first.minX, y: first.midY)), from, "\(what)，开头变了")
                XCTAssertEqual(try offset(at: CGPoint(x: last.maxX, y: last.midY)), to, "\(what)，末尾变了")
                // 拖着的时候，它拿手指的位置直接问 TextKit，出了屏幕也照问
                for y in [view.bounds.minY - 40, view.bounds.maxY + 40] {
                    _ = layout.textSelectionNavigation.textSelections(
                        interactingAt: CGPoint(x: 120, y: y - view.textContainerInset.top), inContainerAt: layout.documentRange.location,
                        anchors: [], modifiers: [], selecting: true, bounds: .infinite
                    )
                }
                try assertEveryParagraphIsUnderTheFinger(what)
                // 在键盘上拖着选也一样停在边上，不跳到选区的另一头去
                try assertStopsAtTheEdges(what)
            }
            view.selectedRanges = [NSRange(location: from, length: 0)]

            // 别处照系统原来的问法碰了屏幕外的段落，坐标已经错开了，手指底下照样找得对
            let middle = try XCTUnwrap(shown().dropFirst(3).first)
            for y in [view.bounds.minY - 1500, view.bounds.minY - 500, view.bounds.minY - 60, view.bounds.maxY + 60, view.bounds.maxY + 500, view.bounds.maxY + 1500] {
                _ = NSTextSelectionNavigation(dataSource: layout).textSelections(
                    interactingAt: CGPoint(x: 120, y: y), inContainerAt: layout.documentRange.location,
                    anchors: [], modifiers: [], selecting: false, bounds: .infinite
                )
            }
            let location = try XCTUnwrap(layout.location(layout.documentRange.location, offsetBy: middle.start))
            let now = try XCTUnwrap(layout.textLayoutFragment(for: location)).layoutFragmentFrame.minY + view.textContainerInset.top
            if abs(now - middle.minY) > 1 { strayed += 1 }
            try assertEveryParagraphIsUnderTheFinger("第\(stop)处，坐标错开\(now - middle.minY)点")
        }
        XCTAssertGreaterThan(strayed, 0, "一次都没错开，最后那几句等于没测")
    }

    /// 短文全排过、没有估算，按坐标找字处处和系统原来的答案一样：屏幕上哪一处都是，抓选择柄时反查选区的两头也是。
    func testShortDocumentsHitTestLikeTheSystem() throws {
        let text = "# 标题\n\n第一段有`几个`字。\n\n第二段长一些，要折行才放得下，所以多写几个字，再多写几个字，凑够两三行👨‍👩‍👧‍👦才行。\n"
            + "第三段紧挨着 with English words，行尾有空格  \n\n\n\n- 一项\n- 两项\n\n末尾\n" as NSString
        func answers(ofSystem: Bool) throws -> [(point: CGPoint, found: Int)] {
            let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
            defer { close() }
            editor.loadDocumentText(text as String, restoreCaret: 0)
            view.layoutIfNeeded()
            if ofSystem {
                let layout = try XCTUnwrap(view.textLayoutManager)
                view.hitTesting = nil
                layout.textSelectionNavigation = NSTextSelectionNavigation(dataSource: layout)
            }
            var found: [(point: CGPoint, found: Int)] = []
            func ask(_ x: CGFloat, _ y: CGFloat) throws {
                let point = CGPoint(x: x, y: y)
                found.append((point, view.offset(from: view.beginningOfDocument, to: try XCTUnwrap(view.closestPosition(to: point)))))
            }
            for y in stride(from: view.bounds.minY, to: view.bounds.maxY, by: 11) {
                for x in stride(from: 0, to: view.bounds.width, by: 23) { try ask(x, y) }
            }
            let stops = (0...text.length).filter { $0 == text.length || text.rangeOfComposedCharacterSequence(at: $0).location == $0 }
            for (index, start) in stops.enumerated() {
                for end in stops[(index + 1)...] where (start + end).isMultiple(of: 7) || end - start < 3 {
                    view.selectedRanges = [NSRange(location: start, length: end - start)]
                    let rects = view.selectionRects(for: try XCTUnwrap(view.selectedTextRange))
                    let first = try XCTUnwrap(rects.first { $0.containsStart }).rect, last = try XCTUnwrap(rects.first { $0.containsEnd }).rect
                    // 开头在行尾空格后面的换行上时，系统会报成文首扁扁的一块，照着反查就跑到文首去了，不能拿它当标准
                    if first.height > 5 { try ask(first.minX, first.midY) }
                    if last.height > 5 { try ask(last.maxX, last.midY) }
                    if !ofSystem {
                        let begins = try XCTUnwrap(view.closestPosition(to: CGPoint(x: first.minX, y: first.midY)))
                        XCTAssertEqual(view.offset(from: view.beginningOfDocument, to: begins), start, "选\(start)到\(end)，开头变了")
                    }
                }
            }
            // 没选中东西，光标在文首、文末
            for caret in [0, text.length] {
                view.selectedRanges = [NSRange(location: caret, length: 0)]
                for rect in view.selectionRects(for: try XCTUnwrap(view.selectedTextRange)).map(\.rect) {
                    try ask(rect.minX, rect.midY)
                    try ask(rect.maxX, rect.midY)
                }
            }
            return found
        }
        let system = try answers(ofSystem: true), ours = try answers(ofSystem: false)
        XCTAssertGreaterThan(Set(system.map(\.found)).count, text.length / 2)
        XCTAssertEqual(ours.count, system.count)
        let differences = zip(ours, system).filter { $0.found != $1.found }.map { "\($0.point)处答\($0.found)，系统答\($1.found)" }
        XCTAssertTrue(differences.isEmpty, "问了\(system.count)处，\(differences.count)处不一样：\(differences.prefix(5))")
    }

    /// 代码、公式：内容是等宽字体，大小、粗细、斜不斜跟着所在的文字；反引号、$、围栏、标签和别的标记一样灰（作者定）。
    /// 显示行号时文字本来就是等宽字体，一点不变。
    func testCodeKeepsTheSizeAndWeightAroundIt() throws {
        let (editor, close) = try showEditor(EditorPreferences())
        defer { close() }
        // 一篇里：旁边的字（没有就和正文比）、是代码的、是标记的
        let samples: [(text: String, beside: String?, code: [String], markers: [String])] = [
            ("字`甲`", "字", ["甲"], ["`"]), ("字$x$", "字", ["x"], ["$"]),
            ("字<code>甲</code><kbd>乙</kbd>", "字", ["甲", "乙"], ["<code>", "</code>", "<kbd>", "</kbd>"]),
            ("**粗`甲`$x$**", "粗", ["甲", "x"], ["`", "$", "**"]), ("*斜`甲`*", "斜", ["甲"], ["`"]), ("***粗斜`甲`***", "粗斜", ["甲"], ["`"]),
            ("# 题`甲`<kbd>乙</kbd>$x$", "题", ["甲", "乙", "x"], ["#", "`", "<kbd>", "$"]), ("##### 题`甲`", "题", ["甲"], ["`"]), ("## *斜`甲`*", "斜", ["甲"], ["`"]),
            ("[链`甲`](https://a.b)", "链", ["甲"], ["[", "`", "](https://a.b)"]), ("~~删`甲`~~", "删", ["甲"], ["`"]),
            ("> 引`甲`", "引", ["甲"], [">", "`"]), ("- [x] 完`甲`", "完", ["甲"], ["`"]), ("前`甲\n乙`后", "前", ["甲", "乙"], ["`"]),
            ("```swift\n甲\n```", nil, ["甲"], ["```swift", "```"]), ("~~~\n甲", nil, ["甲"], ["~~~"]), ("    甲", nil, ["甲"], []),
            ("---\n甲: 乙\n---", nil, ["甲: 乙"], ["---"]), ("$$\nx\n$$", nil, ["x"], ["$$"]), ("$$ x $$", nil, ["x"], ["$$"]),
        ]
        for (showsNumbers, theme, isBlack) in [(false, AppTheme.light, false), (true, .dark, false), (false, .dark, true)] {
            editor.updatePreferences(EditorPreferences(showsLineNumbers: showsNumbers, usesOLEDBlack: isBlack, theme: theme))
            let traits = editor.textView.traitCollection
            editor.loadDocumentText("正文", restoreCaret: 0)
            let body = try XCTUnwrap(try displayedParagraphs(in: editor).first?.text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            for sample in samples {
                editor.loadDocumentText(sample.text, restoreCaret: 0)
                let shown = try shownText(in: editor), what = "行号\(showsNumbers)，\(theme)，\(sample.text.debugDescription)"
                let beside = try sample.beside.map { try XCTUnwrap(values(.font, as: UIFont.self, of: $0, in: shown).first) } ?? body
                for word in sample.code {
                    let fonts = values(.font, as: UIFont.self, of: word, in: shown), font = try XCTUnwrap(fonts.first, "\(what)，\(word)")
                    XCTAssertEqual(fonts.count, 1, "\(what)，\(word)的字体")
                    if showsNumbers {
                        XCTAssertEqual(font, beside, "\(what)，\(word)的字体")
                    } else {
                        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace), "\(what)，\(word)不是等宽字体")
                        XCTAssertEqual(font.pointSize, beside.pointSize, accuracy: 0.01, "\(what)，\(word)的字号")
                        XCTAssertEqual(weight(of: font), weight(of: beside), accuracy: 0.01, "\(what)，\(word)的字重")
                        XCTAssertEqual(
                            font.fontDescriptor.symbolicTraits.contains(.traitItalic), beside.fontDescriptor.symbolicTraits.contains(.traitItalic),
                            "\(what)，\(word)斜不斜"
                        )
                    }
                }
                for marker in sample.markers {
                    let colors = Set(values(.foregroundColor, as: UIColor.self, of: marker, in: shown).map { $0.resolvedColor(with: traits) })
                    XCTAssertEqual(colors, [UIColor.tertiaryLabel.resolvedColor(with: traits)], "\(what)，\(marker)的颜色")
                }
            }
        }
    }

    /// 各种文字的颜色照 VS Code 的 Light 2026、Dark 2026（作者定），数值是用它自己的语法和主题给 Markdown 上色量出来的。
    /// 做完的待办、删掉的字是灰的；代码块、公式、YAML 头不另上色。显示行号也是这一套。
    func testColorsFollowTheVSCodeTheme() throws {
        let (editor, close) = try showEditor(EditorPreferences())
        defer { close() }
        // 每种都是浅色、深色各一个
        func theme(_ light: Int, _ dark: Int) -> [UIColor] {
            [light, dark].map { UIColor(red: CGFloat($0 >> 16) / 255, green: CGFloat($0 >> 8 & 0xFF) / 255, blue: CGFloat($0 & 0xFF) / 255, alpha: 1) }
        }
        func system(_ color: UIColor) -> [UIColor] { [.light, .dark].map { color.resolvedColor(with: UITraitCollection(userInterfaceStyle: $0)) } }
        let blue = theme(0x0550AE, 0x79C0FF), navy = theme(0x0A3069, 0xA5D6FF), green = theme(0x116329, 0x7EE787), orange = theme(0x953800, 0xFFA657)
        let purple = theme(0x8250DF, 0xD2A8FF), red = theme(0xCF222E, 0xFF7B72), body = system(.label), dimmed = system(.secondaryLabel)
        let samples: [(text: String, word: String, colors: [UIColor])] = [
            ("# 题", "题", blue), ("###### 题", "题", blue), ("题\n===", "题", blue), ("## **粗**", "粗", blue), ("# 题$x$", "x", blue),
            ("字`甲`", "甲", blue), ("字<code>甲</code><kbd>乙</kbd>", "乙", blue), ("[`甲`](b)", "甲", blue), ("> 引`甲`", "甲", blue), ("~~删`甲`~~", "甲", blue),
            ("[链](https://a.b)", "链", navy), ("![图](a.png)", "图", navy), ("<https://a.b>", "https://a.b", navy), ("> [链](b)", "链", navy),
            ("> 引**粗**", "引", green), ("> 引**粗**", "粗", green), ("> 引$x$", "x", green),
            ("- 项", "-", orange), ("1. 项", "1.", orange), ("- [x] 完", "-", orange),
            ("> [!NOTE]\n> 提", "[!NOTE]", blue), ("> [!TIP]\n> 提", "[!TIP]", green), ("> [!IMPORTANT]\n> 提", "[!IMPORTANT]", purple),
            ("> [!WARNING]\n> 提", "[!WARNING]", orange), ("> [!CAUTION]\n> 提", "[!CAUTION]", red), ("> [!NOTE]\n> 提", "提", green),
            ("字**粗***斜*", "粗", body), ("字**粗***斜*", "斜", body), ("- 项", "项", body), ("- [ ] 没", "[ ] 没", body), ("字$x$", "x", body),
            ("```\n甲\n```", "甲", body), ("    甲", "甲", body), ("---\n甲: 乙\n---", "甲: 乙", body), ("$$\nx\n$$", "x", body),
            ("- [x] 完", "[x] 完", dimmed), ("~~删~~", "删", dimmed),
        ]
        for (index, theme) in [AppTheme.light, .dark].enumerated() {
            for showsNumbers in [false, true] {
                editor.updatePreferences(EditorPreferences(showsLineNumbers: showsNumbers, theme: theme))
                for sample in samples {
                    editor.loadDocumentText(sample.text, restoreCaret: 0)
                    let found = values(.foregroundColor, as: UIColor.self, of: sample.word, in: try shownText(in: editor))
                    XCTAssertEqual(
                        Set(found.map { $0.resolvedColor(with: editor.textView.traitCollection) }), [sample.colors[index]],
                        "\(theme)，行号\(showsNumbers)，\(sample.text.debugDescription)里的\(sample.word)"
                    )
                }
            }
        }
    }

    /// 全文显示出来的样子。
    private func shownText(in editor: EditorViewController) throws -> NSAttributedString {
        let shown = NSMutableAttributedString()
        for paragraph in try displayedParagraphs(in: editor) { shown.append(paragraph.text) }
        return shown
    }

    /// `word` 出现的每一处、从头到尾，这一项属性都有哪几种值。
    private func values<Value: Hashable>(_ key: NSAttributedString.Key, as type: Value.Type, of word: String, in shown: NSAttributedString) -> Set<Value> {
        var found: Set<Value> = []
        for range in shown.string.ranges(of: word) {
            shown.enumerateAttribute(key, in: NSRange(range, in: shown.string)) { value, _, _ in if let value = value as? Value { found.insert(value) } }
        }
        return found
    }

    /// 显示行号时一个字符占一格，用空格补齐的表格，带代码的那几行也对得上。
    func testTablesWithCodeStayAlignedWhenLineNumbersAreShown() throws {
        let (editor, close) = try showEditor(EditorPreferences(showsLineNumbers: true)), layout = try XCTUnwrap(editor.textView.textLayoutManager)
        defer { close() }
        editor.loadDocumentText("| name   | note |\n| ------ | ---- |\n| `code` | $x$  |\n| plain  | word |", restoreCaret: 0)
        editor.textView.layoutIfNeeded()
        var rows: [[CGFloat]] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            guard let line = fragment.textLineFragments.first else { return true }
            rows.append(line.attributedString.string.enumerated().filter { $0.element == "|" }.map { line.locationForCharacter(at: $0.offset).x })
            return true
        }
        XCTAssertEqual(rows.count, 4)
        for row in rows {
            XCTAssertEqual(row.count, 3)
            for (found, expected) in zip(row, rows[0]) { XCTAssertEqual(found, expected, accuracy: 0.1) }
        }
    }

    /// 编号列表：同一个列表里各项的正文从同一条竖线开始，折行以后的字也对着它，照最宽的编号留位置（ADR-002「编号列表」）。
    /// 哪一项挪、挪哪几行在包里测（`NumberedListTests`、`RestyleTests`），这里看真的排出来是不是一条线。字号怎么设，开没开行号都一样。
    func testNumberedItemsLineUp() throws {
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView, layout = try XCTUnwrap(view.textLayoutManager)
        defer { close() }
        /// `lines` 里 `|` 后面那个字的横坐标，后面跟着这一段折行以后各行的开头。没有 `|` 的行不看
        func places(_ lines: [String]) -> [[CGFloat]] {
            view.layoutIfNeeded()
            var found: [[CGFloat]] = [], index = 0
            layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
                defer { index += 1 }
                guard index < lines.count, let mark = lines[index].firstIndex(of: "|") else { return true }
                let word = lines[index][..<mark].utf16.count
                found.append(fragment.textLineFragments.enumerated().map { row, line in
                    fragment.layoutFragmentFrame.minX + line.typographicBounds.minX + line.locationForCharacter(at: row == 0 ? word : line.characterRange.location).x
                })
                return true
            }
            return found
        }
        func load(_ lines: [String]) -> [[CGFloat]] {
            editor.loadDocumentText(lines.joined(separator: "\n").replacingOccurrences(of: "|", with: ""), restoreCaret: 0)
            return places(lines)
        }
        let long = String(repeating: "写长一点，让它折行。", count: 6)
        for (size, showsNumbers) in [(0.0, false), (0, true), (-4, false), (8, false), (8, true)] {
            editor.updatePreferences(EditorPreferences(showsLineNumbers: showsNumbers, fontSizeOffset: size))
            let what = "字号加\(size)，行号\(showsNumbers)"
            for lines in [
                ["1. |甲", "8. |乙\(long)", "10. |丙", "11. |丁\(long)"], ["9)  |甲\(long)", " 10) |乙", "100) |丙\(long)", "1)\t|丁"],
                ["9. |# 题\(long)", "10. |```", "    码", "    ```", "8. |[ ] 办", "7. |> 引"],
                ["9. 外", "   1. |甲\(long)", "   10. |乙", "10. 外"], ["> 9. |甲\(long)", "> 10. |乙"], [">\t9. |甲\(long)", ">\t10. |乙"],
                ["> > 9. |甲\(long)", "> > 10. |乙"],
            ] {
                let found = load(lines), line = try XCTUnwrap(found.first?.first)
                XCTAssertGreaterThan(found.map(\.count).max() ?? 0, 1, "\(what)，没有折行 \(lines)")
                for place in found.flatMap({ $0 }) { XCTAssertEqual(place, line, accuracy: 0.5, "\(what)，\(found) \(lines)") }
            }
            // 子项用 Tab 缩进的，也跟着自己那一项挪：离编号一样远
            let nested = load(["|9. 外", "\t- |子", "|10. 外", "\t- |子"]).compactMap(\.first)
            XCTAssertGreaterThan(nested[0], nested[2] + 4, "\(what)，9 要让出一位")
            XCTAssertEqual(nested[1] - nested[0], nested[3] - nested[2], accuracy: 0.5, what)
            // 引用里的列表，`>` 留在原处，竖着一条线
            let quotes = load(["|> 9. 甲", "|> 接着", "|>", "|>    > 引", "|> 10. 乙", "|> 字"]).compactMap(\.first)
            for place in quotes { XCTAssertEqual(place, quotes[0], accuracy: 0.5, "\(what)，\(quotes)") }
            let inner = load(["> 9. 外", ">    > 1. |甲", ">    > 10. |乙", "> 10. 外"]).compactMap(\.first)
            XCTAssertEqual(inner[0], inner[1], accuracy: 0.5, "\(what)，引用里的列表里再套一层")

            // 打出第 10 项，前面九项当场跟着让；删掉又回到原处
            let nine = (1...9).map { "\($0). |\($0 == 5 ? long : "甲")" }, before = load(nine), end = view.endOfDocument
            view.replace(try XCTUnwrap(view.textRange(from: end, to: end)), withText: "\n10. 乙")
            editor.flushPendingTextChange()
            let after = places(nine + ["10. |乙"]), line = try XCTUnwrap(after.last?.first)
            XCTAssertEqual(after.count, 10, what)
            for place in after.flatMap({ $0 }) { XCTAssertEqual(place, line, accuracy: 0.5, "\(what)，加了第 10 项 \(after)") }
            XCTAssertGreaterThan(line, try XCTUnwrap(before.first?.first) + 4, "\(what)，两位数要多留一点")
            view.replace(try XCTUnwrap(view.textRange(from: try XCTUnwrap(view.position(from: view.endOfDocument, offset: -6)), to: view.endOfDocument)), withText: "")
            editor.flushPendingTextChange()
            XCTAssertEqual(places(nine), before, "\(what)，删掉第 10 项")
        }
    }

    /// 各级字重、标题的字号和行高照预览（作者定）：打开包里那份预览页，读网页算出来的样式，和编辑区显示的逐项比。
    /// 代码的字号（预览里是85%）、小标题的行高（编辑区里不比正文矮）两边本来就不一样，不比。
    func testLooksLikeThePreview() async throws {
        let (editor, close) = try showEditor(EditorPreferences()), web = WKWebView(frame: editor.textView.bounds)
        defer {
            web.removeFromSuperview()
            close()
        }
        try XCTUnwrap(editor.textView.window).insertSubview(web, at: 0)
        let page = try XCTUnwrap(Bundle.main.url(forResource: "dist", withExtension: nil))
        web.loadFileURL(page.appending(path: "index.html"), allowingReadAccessTo: page)
        let text = "正文**加粗`戊`**、***叠用***、*斜体`辛`*\n\n代码`甲`\n\n# 一级`丙`*侧*\n\n## 二级\n\n### 三级\n\n#### 四级\n\n##### 五级\n\n###### 六级\n\n"
            + "> [!NOTE]\n> 提示\n\n```\n丁\n```"
        // 网页里的哪一处，对着编辑区里的哪几个字
        let places = [
            "p": "正文", "p > strong": "加粗", "p strong code": "戊", "p em strong": "叠用", "p > em": "斜体", "p > em code": "辛", "p > code": "甲",
            "h1": "一级", "h1 code": "丙", "h1 em": "侧", "h2": "二级", "h3": "三级", "h4": "四级", "h5": "五级", "h6": "六级",
            ".markdown-alert-title": "[!NOTE]", "pre code": "丁",
        ]
        let weights: [String: UIFont.Weight] = ["400": .regular, "500": .medium, "600": .semibold]
        editor.loadDocumentText(text, restoreCaret: 0)
        let paragraphs = try displayedParagraphs(in: editor).map(\.text)
        func font(of word: String) throws -> UIFont {
            let paragraph = try XCTUnwrap(paragraphs.first { $0.string.contains(word) }, word)
            return try XCTUnwrap(paragraph.attribute(.font, at: (paragraph.string as NSString).range(of: word).location, effectiveRange: nil) as? UIFont)
        }
        let bodySize = EditorPreferences().resolvedBodyPointSize
        let styles = try await previewStyles(of: Array(places.keys), rendering: text, fontSize: bodySize, in: web)
        func number(_ name: String, of place: String) throws -> Double { try XCTUnwrap(Double(try XCTUnwrap(styles[place]?[name]).dropLast(2)), place) }
        for (place, word) in places {
            let font = try font(of: word), style = try XCTUnwrap(styles[place], place)
            let expected = try XCTUnwrap(weights[try XCTUnwrap(style["fontWeight"])], place)
            XCTAssertEqual(weight(of: font), Double(expected.rawValue), accuracy: 0.01, "\(word)的字重")
            XCTAssertEqual(font.fontDescriptor.symbolicTraits.contains(.traitItalic), style["fontStyle"] == "italic", "\(word)斜不斜")
            if !place.contains("code") { XCTAssertEqual(font.pointSize, try number("fontSize", of: place), accuracy: 0.01, "\(word)的字号") }
        }
        // 编辑区的行高取整
        let bodyHeight = try number("lineHeight", of: "p")
        for (place, word) in places where place == "p" || place.count == 2 {
            let paragraph = try XCTUnwrap(paragraphs.first { $0.string.contains(word) }, word)
            let style = try XCTUnwrap(paragraph.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(style.minimumLineHeight, max(bodyHeight, try number("lineHeight", of: place)), accuracy: 0.51, "\(word)的行高")
            XCTAssertEqual(style.maximumLineHeight, style.minimumLineHeight, "\(word)的行高")
        }
    }

    /// 常规体的斜体字体里查不到字重这一项，就是 0。
    private func weight(of font: UIFont) -> Double {
        (font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? Double ?? 0
    }

    /// 预览页画好 `text` 以后，这几处算出来的样式。
    private func previewStyles(
        of selectors: [String], rendering text: String, fontSize: CGFloat, in web: WKWebView
    ) async throws -> [String: [String: String]] {
        let deadline = Date(timeIntervalSinceNow: 15)
        while await (try? web.callAsyncJavaScript("return !!window.MDPreview", arguments: [:], in: nil, contentWorld: .page)) as? Bool != true {
            guard Date() < deadline else {
                XCTFail("预览页没有载入")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let script = """
            MDPreview.setFontSize(fontSize);
            await MDPreview.render(text);
            return Object.fromEntries(selectors.map((selector) => {
              const { fontWeight, fontStyle, fontSize, lineHeight } = getComputedStyle(document.querySelector('#content ' + selector));
              return [selector, { fontWeight, fontStyle, fontSize, lineHeight }];
            }));
            """
        let found = try await web.callAsyncJavaScript(
            script, arguments: ["selectors": selectors, "text": text, "fontSize": Double(fontSize)], in: nil, contentWorld: .page
        )
        return try XCTUnwrap(found as? [String: [String: String]])
    }

    /// 代码和正文每行一样高：段落变成代码、变回正文，只要占的行数没变，下面的内容就不挪。字号怎么设，开没开行号都一样。
    func testCodeLinesAreAsTallAsBodyLines() throws {
        let (editor, close) = try showEditor(EditorPreferences())
        defer { close() }
        for (size, showsNumbers) in [(0.0, false), (0, true), (-4, false), (8, false), (8, true)] {
            editor.updatePreferences(EditorPreferences(showsLineNumbers: showsNumbers, fontSizeOffset: size))
            editor.loadDocumentText("正文\n正文`代码`$x$\n# 标题\n# 标题`代码`\n```\n代码 code\n```", restoreCaret: 0)
            let heights = try displayedParagraphs(in: editor).map(\.height), what = "字号加\(size)，行号\(showsNumbers)"
            XCTAssertEqual(heights.count, 7, what)
            for index in [1, 4, 5, 6] { XCTAssertEqual(heights[index], heights[0], accuracy: 0.01, "\(what)，第\(index + 1)行") }
            XCTAssertEqual(heights[3], heights[2], accuracy: 0.01, "\(what)，标题里有没有代码")
        }
    }

    /// 光标和那一行的字差不多高：正文的行比字高出一截，光标不跟着变长；标题的行没有高出来的，光标不缩短，盖得住整个字。
    /// 字号、开没开行号都一样，文末的空行和正文一样。
    func testCaretIsAsTallAsTheTextOnItsLine() throws {
        let (editor, close) = try showEditor(EditorPreferences())
        defer { close() }
        let view = editor.textView, lines = ["正文", "# 一级", "## 二级", "### 三级", "#### 四级", "##### 五级", "###### 六级", ""]
        for (size, showsNumbers) in (-4...8).map({ (Double($0), false) }) + [(0, true), (8, true)] {
            editor.updatePreferences(EditorPreferences(showsLineNumbers: showsNumbers, fontSizeOffset: size))
            editor.loadDocumentText(lines.joined(separator: "\n"), restoreCaret: 0)
            let paragraphs = try displayedParagraphs(in: editor).map(\.text)
            var offset = 0, body: CGFloat = 0
            for (index, line) in lines.enumerated() {
                let position = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: offset + line.utf16.count))
                let caret = view.caretRect(for: position).height, what = "字号加\(size)，行号\(showsNumbers)，\(line)"
                offset += line.utf16.count + 1
                if line.isEmpty {
                    XCTAssertEqual(caret, body, accuracy: 0.5, "\(what)文末的空行")
                    continue
                }
                let font = try XCTUnwrap(paragraphs[index].attribute(.font, at: line.utf16.count - 1, effectiveRange: nil) as? UIFont).pointSize
                if index == 0 { body = caret }
                XCTAssertGreaterThan(caret, 1.2 * font, what)
                XCTAssertLessThan(caret, max(body + 1, 1.45 * font), what)
            }
        }
    }

    /// 排好版的各段：显示出来的文字（带样式）和高度。
    private func displayedParagraphs(in editor: EditorViewController) throws -> [(text: NSAttributedString, height: CGFloat)] {
        editor.textView.layoutIfNeeded()
        let layout = try XCTUnwrap(editor.textView.textLayoutManager)
        var paragraphs: [(NSAttributedString, CGFloat)] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let paragraph = fragment.textElement as? NSTextParagraph { paragraphs.append((paragraph.attributedString, fragment.layoutFragmentFrame.height)) }
            return true
        }
        return paragraphs
    }

    /// 列表里的回车、退格、Tab、Shift+Tab 从键盘进来，都交给列表的规则，一次撤销就回去；代码块里的 `- `、普通段落照系统的来。
    /// 规则本身在包里测（`ListEditingTests`）。
    func testListKeysFollowTheListRules() throws {
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
        defer { close() }
        view.becomeFirstResponder()
        let stepOut = try XCTUnwrap(view.keyCommands?.first { $0.input == "\t" && $0.modifierFlags == .shift })
        /// 和键盘按下去一样：先问代理，放行了系统才改字。`|` 是光标
        func press(_ key: String, _ before: String) throws -> String {
            let parts = before.components(separatedBy: "|"), caret = parts[0].utf16.count, text = parts.joined()
            editor.loadDocumentText(text, restoreCaret: caret)
            view.selectedRanges = [NSRange(location: caret, length: 0)]
            switch key {
            case "Shift+Tab":
                guard view.canPerformAction(try XCTUnwrap(stepOut.action), withSender: stepOut) else { return "系统" }
                view.perform(stepOut.action, with: stepOut)
            case "退格":
                let range = NSRange(location: caret - 1, length: 1)
                guard editor.textView(view, shouldChangeTextInRanges: [NSValue(range: range)], replacementText: "") == false else { return "系统" }
            default:
                let range = NSValue(range: NSRange(location: caret, length: 0))
                guard editor.textView(view, shouldChangeTextInRanges: [range], replacementText: key) == false else { return "系统" }
            }
            let after = NSMutableString(string: view.text)
            after.insert("|", at: view.primarySelectedRange.location)
            if view.text != text {
                XCTAssertTrue(view.undoManager?.canUndo == true, before)
                view.undoManager?.undo()
                XCTAssertEqual(view.text, text, "撤销\(key)")
            }
            return after as String
        }
        for (key, before, after) in [
            ("\n", "- 甲|乙", "- 甲\n- |乙"), ("\n", "- 甲\n  - |", "- 甲\n- |"), ("\n", "- 甲\n- |", "- 甲\n\n|"),
            ("退格", "- 甲\n- |乙", "- 甲\n|乙"), ("\t", "- 甲\n- 乙|", "- 甲\n  - 乙|"), ("Shift+Tab", "- 甲\n  - 乙|", "- 甲\n- 乙|"),
            ("Shift+Tab", "- 甲|", "- 甲|"),
            // 引用里的代码：里面的 `- ` 不是列表，外面的 `>` 照样接下去
            ("\n", "> ```\n> - 甲|\n> ```", "> ```\n> - 甲\n> |\n> ```"),
        ] { XCTAssertEqual(try press(key, before), after, "\(before) 按\(key.debugDescription)") }
        for (key, before) in [("\n", "一段字|"), ("退格", "- 甲|"), ("\t", "一段字|"), ("Shift+Tab", "一段字|"), ("\n", "1. ```sh|")] {
            XCTAssertEqual(try press(key, before), "系统", before)
        }
        for code in ["```\n- a\n- |\n```\n", "- 甲\n  - 乙\n\n    ```\n    - a\n    - |\n    ```\n"] {
            for key in ["\n", "退格", "\t", "Shift+Tab"] { XCTAssertEqual(try press(key, code), "系统", "代码块里按\(key.debugDescription)") }
        }
    }

    /// 刚开出来、还没写字的一项就按列表显示：上一行不变成标题的样子，底下的几行也不动（规则在包里测，`ListEditingTests`）。
    func testAnUnwrittenItemLeavesItsNeighboursAlone() throws {
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
        defer { close() }
        editor.loadDocumentText("- 甲乙\n    - 丙丁\n", restoreCaret: 4)
        let before = try displayedParagraphs(in: editor).map(\.text)
        for (key, expected) in [("\n", "- 甲乙\n- \n    - 丙丁\n"), ("\t", "- 甲乙\n    - \n    - 丙丁\n")] {
            XCTAssertFalse(editor.textView(view, shouldChangeTextInRanges: [NSValue(range: view.primarySelectedRange)], replacementText: key))
            XCTAssertEqual(view.text, expected)
        }
        let after = try displayedParagraphs(in: editor).map(\.text)
        XCTAssertEqual(after[0], before[0], "上一行")
        XCTAssertEqual(after[2], before[1], "底下的一行")
    }

    /// 选中几段点格式栏，每一段都变，撤销一次全部还原（规则在包里测，`FormatBarLinesTests`）。设置换了，循环到第几级、缩进多少跟着变。
    func testFormatBarCoversEverySelectedParagraph() throws {
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
        defer { close() }
        func press(_ label: String) throws { try XCTUnwrap(view.inputAccessoryView?.button(label), label).performPrimaryAction() }
        let text = "第一段\n\n第二段\n第三段\n"
        for (label, expected) in [
            ("粗体", "**第一段**\n\n**第二段**\n**第三段**\n"), ("行内代码", "`第一段`\n\n`第二段`\n`第三段`\n"), ("标题", "# 第一段\n\n# 第二段\n# 第三段\n"),
            ("项目符号列表", "- 第一段\n\n- 第二段\n- 第三段\n"), ("核对清单", "- [ ] 第一段\n\n- [ ] 第二段\n- [ ] 第三段\n"), ("引用", "> 第一段\n>\n> 第二段\n> 第三段\n"),
        ] {
            editor.loadDocumentText(text, restoreCaret: 0)
            view.primarySelectedRange = NSRange(location: 0, length: text.utf16.count)
            try press(label)
            XCTAssertEqual(view.text, expected, label)
            view.undoManager?.undo()
            XCTAssertEqual(view.text, text, "撤销\(label)")
        }

        var preferences = EditorPreferences()
        (preferences.headingDepth, preferences.bulletDepth, preferences.listFormat) = (2, 3, ListFormat(bullet: .asterisk, indentation: .fourSpaces))
        editor.updatePreferences(preferences)
        editor.loadDocumentText("甲", restoreCaret: 1)
        for expected in ["# 甲", "## 甲", "甲", "* 甲"] {
            try press(expected.hasPrefix("*") ? "项目符号列表" : "标题")
            XCTAssertEqual(view.text, expected)
        }
        let above = "* 甲\n    * 乙\n        * 丙\n"
        editor.loadDocumentText(above + "丁", restoreCaret: above.utf16.count + 1)
        for expected in ["* 丁", "    * 丁", "        * 丁", "丁"] {
            try press("项目符号列表")
            XCTAssertEqual(view.text, above + expected)
        }
    }

    /// 格式条上的「项目符号列表」：按一下加上，再按缩进到第二级，再按恢复成正文（作者定），插入点跟着字走。代码块里不动。
    func testBulletButtonGoesTwoLevelsDeepThenBack() throws {
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
        defer { close() }
        let bullet = try XCTUnwrap(view.inputAccessoryView?.button("项目符号列表"))
        editor.loadDocumentText("甲\n乙丙", restoreCaret: 3)
        for expected in ["甲\n- 乙|丙", "甲\n  - 乙|丙", "甲\n乙|丙", "甲\n- 乙|丙"] {
            bullet.performPrimaryAction()
            let shown = NSMutableString(string: view.text)
            shown.insert("|", at: view.primarySelectedRange.location)
            XCTAssertEqual(shown as String, expected)
        }
        let code = "```\n甲\n```\n"
        editor.loadDocumentText(code, restoreCaret: 4)
        bullet.performPrimaryAction()
        XCTAssertEqual(view.text, code)
    }

    /// 英文键盘冒出灰字预测时，格式条照样能用，灰字不留在正文里。拼音还没上屏时不能用。
    func testGreyPredictionDoesNotTurnOffTheFormatBar() throws {
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
        defer { close() }
        let bar = try XCTUnwrap(view.inputAccessoryView)
        for (label, before, after, caret) in [("添加链接", "[very mu]()", "[very mu]()", 10), ("粗体", "very mu", "very mu****", 9), ("项目符号列表", "very mu", "- very mu", 9)] {
            let button = try XCTUnwrap(bar.button(label)), typed = (before as NSString).range(of: "mu").upperBound
            editor.loadDocumentText(before, restoreCaret: typed)
            view.setMarkedText("ch", selectedRange: NSRange(location: 0, length: 0))
            XCTAssertNotNil(view.markedTextRange, "前提：灰字在")
            XCTAssertTrue(button.isEnabled, label)
            button.performPrimaryAction()
            XCTAssertEqual(view.text, after, label)
            XCTAssertEqual(view.primarySelectedRange, NSRange(location: caret, length: 0), label)
            XCTAssertNil(view.markedTextRange, label)
        }
        let undo = try XCTUnwrap(bar.button("撤销"))
        editor.loadDocumentText("甲", restoreCaret: 1)
        view.insertText("very mu")
        view.setMarkedText("ch", selectedRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(undo.isEnabled)
        undo.performPrimaryAction()
        XCTAssertEqual(view.text, "甲")
        // 列表里回车、⇧Tab 照样管用
        for (key, after) in [("\n", "- 甲\n  - very mu\n  - "), ("\t", "- 甲\n- very mu")] {
            editor.loadDocumentText("- 甲\n  - very mu", restoreCaret: 15)
            view.setMarkedText("ch", selectedRange: NSRange(location: 0, length: 0))
            if key == "\t" {
                let command = try XCTUnwrap(view.keyCommands?.first { $0.input == key && $0.modifierFlags == .shift }), action = try XCTUnwrap(command.action)
                XCTAssertTrue(view.canPerformAction(action, withSender: command))
                view.perform(action, with: command)
            } else {
                XCTAssertFalse(editor.textView(view, shouldChangeTextInRanges: [NSValue(range: view.primarySelectedRange)], replacementText: key))
            }
            XCTAssertEqual(view.text, after, key.debugDescription)
            XCTAssertNil(view.markedTextRange)
        }
        // 正在组的字不算灰字：拼音插入点在末尾，日文变换时选中的是开头一段
        editor.loadDocumentText("甲", restoreCaret: 1)
        for (letters, selected) in [("pin", NSRange(location: 3, length: 0)), ("今日は", NSRange(location: 0, length: 2))] {
            view.setMarkedText(letters, selectedRange: selected)
            XCTAssertFalse(try XCTUnwrap(bar.button("粗体")).isEnabled, letters)
            view.toggleBoldface(nil)
            XCTAssertEqual(view.text, "甲" + letters, "⌘B也不动它")
            view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        }
    }

    /// iPad 接着实体键盘时，系统的快捷栏（B、I、U、听写……）收走，只留格式条这一条，撤销、重做、「完成」由它给；
    /// 拔掉键盘、关掉文稿，都原样放回去。
    func testHardwareKeyboardLeavesOnlyOurBar() throws {
        let view = EditorTextView(usingTextLayoutManager: true), shortcuts = view.inputAssistantItem
        func group(_ item: UIBarButtonItem.SystemItem) -> UIBarButtonItemGroup {
            UIBarButtonItemGroup(barButtonItems: [UIBarButtonItem(systemItem: item)], representativeItem: nil)
        }
        let leading = [group(.undo), group(.redo)], trailing = [group(.bookmarks)]
        (shortcuts.leadingBarButtonGroups, shortcuts.trailingBarButtonGroups) = (leading, trailing)
        var isConnected = false
        let bar = FormatBarModule(
            textView: view, structure: DocumentStructureModule(textView: view), preferences: EditorPreferences(), shownPath: { "" },
            isHardwareKeyboardConnected: { isConnected }, onDidProgrammaticEdit: {}
        )
        bar.install()
        let accessory = try XCTUnwrap(view.inputAccessoryView)
        accessory.traitOverrides.horizontalSizeClass = .regular
        accessory.traitOverrides.verticalSizeClass = .regular
        func shownButtons(in view: UIView) -> [String] {
            guard !view.isHidden else { return [] }
            return (view as? UIButton).flatMap(\.accessibilityLabel).map { [$0] } ?? view.subviews.flatMap(shownButtons)
        }
        func check(connected: Bool, _ step: String) {
            isConnected = connected
            NotificationCenter.default.post(name: connected ? .GCKeyboardDidConnect : .GCKeyboardDidDisconnect, object: nil)
            accessory.updateTraitsIfNeeded()
            XCTAssertEqual(shortcuts.leadingBarButtonGroups, connected ? [] : leading, step)
            XCTAssertEqual(shortcuts.trailingBarButtonGroups, connected ? [] : trailing, step)
            let buttons = shownButtons(in: accessory)
            XCTAssertTrue(buttons.contains("粗体"), "\(step)：\(buttons)")
            for name in ["撤销", "重做", "完成"] { XCTAssertEqual(buttons.contains(name), connected, "\(step)：\(name)") }
        }
        check(connected: false, "没接键盘")
        check(connected: true, "接上")
        check(connected: false, "拔掉")
        check(connected: true, "又接上")
        bar.teardown()
        XCTAssertEqual(shortcuts.leadingBarButtonGroups, leading, "关掉文稿")
        XCTAssertEqual(shortcuts.trailingBarButtonGroups, trailing, "关掉文稿")
    }

    /// 系统字号再大，格式条的符号也都在按钮里，不被切掉。开着的时候改字号，符号当场变成新打开时那么大。
    func testFormatBarSymbolsFollowTheTextSizeAndStayInside() throws {
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)), page = UIViewController()
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        var modules: [FormatBarModule] = []
        defer { modules.forEach { $0.teardown() } }
        func openBar(hasKeyboard: Bool = false) throws -> UIView {
            let view = EditorTextView(usingTextLayoutManager: true)
            let module = FormatBarModule(
                textView: view, structure: DocumentStructureModule(textView: view), preferences: EditorPreferences(), shownPath: { "" },
                isHardwareKeyboardConnected: { hasKeyboard }, onDidProgrammaticEdit: {}
            )
            module.install()
            modules.append(module)
            let bar = try XCTUnwrap(view.inputAccessoryView)
            view.inputAccessoryView = nil
            bar.frame = CGRect(x: 0, y: 400, width: 375, height: 60)
            page.view.addSubview(bar)
            return bar
        }
        func symbolHeights(_ bar: UIView, _ step: String) throws -> [String: CGFloat] {
            page.view.layoutIfNeeded()
            let buttons = bar.allInTree { $0 as? UIButton }
            XCTAssertEqual(buttons.count, 14, step)
            return try Dictionary(uniqueKeysWithValues: buttons.map { button in
                let name = button.accessibilityLabel ?? "", image = try XCTUnwrap(button.imageView, "\(step)，\(name)"), frame = image.convert(image.bounds, to: button)
                XCTAssertGreaterThan(frame.height, 0, "\(step)，\(name)")
                XCTAssertTrue(button.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(step)，\(name)：\(frame)，按钮\(button.bounds.size)")
                // 右端是直径48pt的圆钮，四个角也不能伸出去
                if ["隐藏键盘", "完成"].contains(name) { XCTAssertLessThanOrEqual(hypot(frame.width, frame.height), 48, "\(step)，\(name)：\(frame.size)") }
                return (name, frame.height)
            })
        }
        let kept = try openBar()
        var bold: [UIContentSizeCategory: CGFloat] = [:]
        for size in [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityMedium, .accessibilityExtraExtraExtraLarge, .extraSmall, .large] {
            page.traitOverrides.preferredContentSizeCategory = size
            page.view.updateTraitsIfNeeded()
            let fresh = try openBar()
            let expected = try symbolHeights(fresh, "\(size.rawValue)，新打开"), actual = try symbolHeights(kept, "\(size.rawValue)，一直开着")
            for (name, height) in expected { XCTAssertEqual(try XCTUnwrap(actual[name]), height, accuracy: 0.5, "\(size.rawValue)，\(name)") }
            bold[size] = expected["粗体"]
            fresh.removeFromSuperview()
            let withKeyboard = try openBar(hasKeyboard: true)
            XCTAssertNotNil(try symbolHeights(withKeyboard, "\(size.rawValue)，接着实体键盘")["完成"])
            withKeyboard.removeFromSuperview()
        }
        XCTAssertGreaterThan(try XCTUnwrap(bold[.extraExtraExtraLarge]), try XCTUnwrap(bold[.large]) + 3, "放得下的几档跟着放大")
    }

    /// 系统字号再大，表格弹窗里的步进器都露在弹窗里，字不被截断；开着的时候改字号也一样。
    func testTablePickerFitsLargeText() async throws {
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
        defer { close() }
        editor.loadDocumentText("| 甲 | 乙 |\n| --- | --- |\n| 1 | 2 |\n", restoreCaret: 3)
        try XCTUnwrap(view.inputAccessoryView?.button("表格")).performPrimaryAction()
        try await waitUntil("弹窗出来") { editor.presentedViewController?.view.window != nil }
        let picker = try XCTUnwrap(editor.presentedViewController)
        for size in [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityMedium, .accessibilityExtraExtraExtraLarge, .large] {
            picker.traitOverrides.preferredContentSizeCategory = size
            picker.view.updateTraitsIfNeeded()
            picker.view.setNeedsLayout()
            picker.view.layoutIfNeeded()
            let steppers = picker.view.allInTree { $0 as? UIStepper }, labels = picker.view.allInTree { $0 as? UILabel }
            XCTAssertEqual(steppers.count, 2)
            for rows in [2.0, 30] {
                let stepper = try XCTUnwrap(steppers.first { $0.accessibilityLabel == "行数（含表头）" })
                stepper.value = rows
                stepper.sendActions(for: .valueChanged)
                picker.view.layoutIfNeeded()
                for stepper in steppers {
                    let frame = stepper.convert(stepper.bounds, to: picker.view)
                    XCTAssertTrue(frame.minX >= 0 && frame.maxX <= picker.preferredContentSize.width && frame.width >= stepper.intrinsicContentSize.width - 0.5, "\(size.rawValue)，\(Int(rows))行，\(stepper.accessibilityLabel ?? "")：\(frame)")
                }
                for label in labels {
                    let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                    XCTAssertTrue(needed.width <= label.bounds.width + 0.5 && needed.height <= label.bounds.height + 0.5,
                                  "\(size.rawValue)，\(Int(rows))行，「\(label.text ?? "")」要\(needed)，只有\(label.bounds.size)")
                }
            }
            // 按钮的高度要再排一轮才跟上新字号
            for button in picker.view.allInTree({ $0 as? UIButton }) {
                let title = try XCTUnwrap(button.titleLabel)
                try await waitUntil("\(size.rawValue)，「\(title.text ?? "")」在按钮里") {
                    button.bounds.insetBy(dx: -0.5, dy: -0.5).contains(title.convert(title.bounds, to: button))
                }
            }
        }
        await withCheckedContinuation { done in picker.dismiss(animated: false) { done.resume() } }
    }

    private func longSample() throws -> String {
        let samples = try XCTUnwrap(Bundle.main.url(forResource: "samples", withExtension: nil))
        return try String(contentsOf: samples.appending(path: "long-100k.md"), encoding: .utf8)
    }

    /// 从大纲跳到的标题弹一下，过后自己收掉，再滚、再改字也不冒出来。正在查找时、标题没露出来时不弹。
    func testHeadingFromTheOutlinePops() async throws {
        let text = try longSample(), headings = OutlineScanner.headings(in: text)
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
        defer { close() }
        editor.loadDocumentText(text, restoreCaret: 0)
        view.layoutIfNeeded()
        for heading in [headings[30], headings[60], headings[4]] {
            XCTAssertEqual(view.highlightedPoints, 0, "\(heading.title)：还没弹")
            editor.scrollToZeroBasedLine(heading.line)
            let offset = view.contentOffset.y, selection = view.selectedRanges
            XCTAssertEqual(selection.first?.length, 0)
            editor.flashHeading(heading)
            XCTAssertEqual(view.selectedRanges, selection, "插入点不动，接着打字不会覆盖标题")
            try await waitUntil("\(heading.title)弹出来") { view.highlightedPoints > 1000 }
            try await waitUntil("\(heading.title)收掉", timeout: 5) { view.highlightedPoints == 0 }
            XCTAssertEqual(view.contentOffset.y, offset, accuracy: 1, "弹的时候不滚")
            XCTAssertEqual(view.selectedRanges, selection)
        }
        view.setContentOffset(CGPoint(x: 0, y: view.contentOffset.y + 30), animated: false)
        view.insertText("字")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(view.highlightedPoints, 0, "收掉以后不再冒出来")

        func staysQuiet(_ heading: Heading, _ what: String) async throws {
            editor.flashHeading(heading)
            for _ in 0..<4 {
                try await Task.sleep(for: .milliseconds(80))
                XCTAssertEqual(view.highlightedPoints, 0, what)
            }
        }
        try await staysQuiet(headings[60], "标题没露出来")
        let interaction = try XCTUnwrap(view.findInteraction)
        view.findInteraction(interaction, didBegin: UITextSearchingFindSession(searchableObject: view))
        try await staysQuiet(headings[4], "正在查找")
        view.findInteraction(interaction, didEnd: UITextSearchingFindSession(searchableObject: view))
        editor.flashHeading(headings[4])
        try await waitUntil("查找完又能弹") { view.highlightedPoints > 1000 }
    }

    /// 大纲的「当前位置」（编辑区）只看此刻的画面：插入点在屏幕上按插入点，不在就按屏幕上最先看到的那一行。
    /// 所以从大纲跳到哪一节，读到的就是哪一节，文末滚不到顶的短章节也一样。
    func testReadingLineLooksOnlyAtTheScreen() throws {
        let host = try FixedSizeHost()
        let container = EditorContainerController()
        host.place(container, width: 390, height: 800)
        let editor = EditorViewController(preferences: EditorPreferences())
        defer {
            container.releaseClaim()
            editor.teardown()
            host.window.isHidden = true
        }
        // 前四节各 60 行，长3前面没有空行；后三节各一行字，都挤在最后一屏
        let long = (1...4).map { "# 长\($0)\n" + String(repeating: "一行字\n", count: 58) + ($0 == 2 ? "一行字\n" : "\n") }
        let text = long.joined() + (1...3).map { "# 短\($0)\n一行字\n\n" }.joined() + "最后一行"
        let headings = OutlineScanner.headings(in: text), lines = LineIndex(text: text)
        XCTAssertEqual(headings.map(\.line), [0, 60, 120, 180, 240, 243, 246])
        editor.loadDocumentText(text, restoreCaret: 0)
        container.claim(editor)
        editor.updateChromeInsets(top: 100, bottom: 80)
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let view = editor.textView
        XCTAssertEqual(view.bounds.height, 800)

        func current() -> String? {
            OutlineScanner.headingIndex(atLine: editor.readingLine, in: headings).map { headings[$0].title }
        }
        func placeCaret(atLine line: Int) {
            view.selectedRanges = [NSRange(location: lines.utf16Offset(forZeroBasedLine: line), length: 0)]
        }
        /// 滚到第 line 行离可见区顶端还差 gap 点的地方，插入点不动
        func scroll(toLine line: Int, gap: CGFloat = 0) {
            editor.syncScroll(toTopLine: Double(line))
            view.setContentOffset(CGPoint(x: 0, y: view.contentOffset.y - gap), animated: false)
            view.layoutIfNeeded()
        }

        XCTAssertEqual(current(), "长1", "刚打开")
        for heading in headings + headings.reversed() {
            editor.scrollToZeroBasedLine(heading.line)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(current(), heading.title, "从大纲跳过去")
        }

        // 插入点留在第 1 行，正文滚到别处
        placeCaret(atLine: 0)
        scroll(toLine: 60)
        XCTAssertEqual(current(), "长2", "标题正好在顶端")
        scroll(toLine: 120)
        XCTAssertEqual(current(), "长3", "标题正好在顶端，前面没有空行")
        scroll(toLine: 60, gap: 12)
        XCTAssertEqual(current(), "长2", "标题上面露出来的只有空行")
        scroll(toLine: 120, gap: 12)
        XCTAssertEqual(current(), "长2", "标题上面还露着前一节的字")
        scroll(toLine: 60, gap: 200)
        XCTAssertEqual(current(), "长1", "标题还在屏幕中间")

        // 插入点在屏幕中间：按正在写的那一节。顶栏、底栏后面的不算在屏幕上
        placeCaret(atLine: 62)
        XCTAssertEqual(current(), "长2")
        placeCaret(atLine: 58)
        scroll(toLine: 60)
        XCTAssertEqual(current(), "长2", "插入点在顶栏后面")
        placeCaret(atLine: 60)
        scroll(toLine: 60, gap: 800 - 100 - 40)
        XCTAssertEqual(current(), "长1", "插入点在底栏后面")

        // 在文末接着写：屏幕顶端还是前面的章节，标的是正在写的最后一节
        editor.scrollToZeroBasedLine(246)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        view.selectedRanges = [NSRange(location: view.textStorage.length, length: 0)]
        XCTAssertEqual(current(), "短3", "插入点在文末")

        // 把任意一行滚到顶端，读出来就是那一行（空行算下面有字的那一行）。
        // 顶栏高度不是整像素时，滚动位置取整会差一丁点：88.4 在 2 倍屏上往回差，120.2 在 3 倍屏上往回差
        placeCaret(atLine: 0)
        for top in [100, 88.4, 120.2] as [CGFloat] {
            editor.updateChromeInsets(top: top, bottom: 80)
            container.view.layoutIfNeeded()
            let wrong = (1...200).filter { line in
                scroll(toLine: line)
                return editor.readingLine != lines.firstLineWithText(from: line, in: text as NSString)
            }
            XCTAssertEqual(wrong, [], "顶栏高\(top)")
        }

        // 读的时候不动画面，插入点在很远的地方也一样
        placeCaret(atLine: 0)
        scroll(toLine: 180)
        let offset = view.contentOffset, size = view.contentSize
        XCTAssertEqual(current(), "长4")
        view.layoutIfNeeded()
        XCTAssertEqual(view.contentOffset, offset)
        XCTAssertEqual(view.contentSize, size)
    }

    /// 长文先在零宽度下写入、接上窗口后才排版（performRealWidthLayoutSync 那条路），修复前内容高度卡在 180pt，换宽也救不回来。
    func testLongDocumentLoadedBeforeAttachKeepsContentHeight() throws {
        try checkPreloadedLongDocument(restoreTopLine: nil)
    }

    func testPreloadedLongDocumentRestoresItsLineAfterLayoutRepair() throws {
        try checkPreloadedLongDocument(restoreTopLine: 100.5)
    }

    private func checkPreloadedLongDocument(restoreTopLine: Double?) throws {
        let text = try longSample()
        let host = try FixedSizeHost()
        let container = EditorContainerController()
        host.place(container, width: 956, height: 440)

        let editor = EditorViewController(preferences: EditorPreferences())
        defer {
            container.releaseClaim()
            editor.teardown()
            host.window.isHidden = true
        }
        editor.loadDocumentText(text, restoreCaret: 0, restoreTopLine: restoreTopLine)
        container.claim(editor)
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        let tv = editor.textView
        let tlm = try XCTUnwrap(tv.textLayoutManager)
        let cm = try XCTUnwrap(tlm.textContentManager)
        func assertNotCollapsed(_ stage: String, width: CGFloat) throws {
            XCTAssertEqual(tv.bounds.width, width, accuracy: 0.5, "\(stage)：正文没有按这个宽度排版，后面的断言都是空过")
            let last = try XCTUnwrap(cm.location(cm.documentRange.endLocation, offsetBy: -1))
            let fragment = try XCTUnwrap(tlm.textLayoutFragment(for: last))
            XCTAssertGreaterThan(tv.contentSize.height, 20000, stage)
            XCTAssertGreaterThan(fragment.layoutFragmentFrame.minY, 10000, stage)
        }
        try assertNotCollapsed("载入后", width: 956)
        if let restoreTopLine {
            XCTAssertEqual(editor.currentTopLine, restoreTopLine, accuracy: 0.1)
        }

        host.place(container, width: 440, height: 956)
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try assertNotCollapsed("转竖屏后", width: 440)
    }

    func testContentSizeSurvivesSidebarLeadingAndResizeUpdates() throws {
        let longText = "# 边栏与宽度连续变化回归测试\n\n"
            + String(repeating: "在横屏打开边栏、收起边栏并切换到竖屏的连续布局变化中，内容高度不应崩塌。\n\n", count: 80)
            + "文档结束。\n"
        let host = try FixedSizeHost()
        let container = EditorContainerController()
        host.place(container, width: 956, height: 440)

        let editor = EditorViewController(preferences: EditorPreferences())
        defer {
            container.releaseClaim()
            editor.teardown()
            host.window.isHidden = true
        }

        // 横屏先打开边栏。两侧都是 62pt 时正文会居中，收起边栏再转屏就测不到左右边距的变化。
        editor.loadDocumentText(longText, restoreCaret: 0)
        container.claim(editor)
        editor.updateChromeInsets(top: 58, bottom: 41, leading: 62, trailing: 62)
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let tv = editor.textView
        XCTAssertEqual(tv.bounds.width, 956, accuracy: 0.5, "正文没有按横屏宽度排版，后面的断言都是空过")
        assertMargins(tv, atLeast: 66, leading: 62, trailing: 62)
        editor.updateChromeInsets(top: 58, bottom: 41, leading: 320, trailing: 62)
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        assertMargins(tv, atLeast: 11, leading: 320, trailing: 62)
        XCTAssertEqual(tv.textContainerInset.bottom, 140, accuracy: 0.5)

        // 边栏随转屏一起收起，底部 114 + 28 超过最小留白
        let beforeResize = tv.textContainerInset
        editor.updateChromeInsets(top: 106, bottom: 114, leading: 0, trailing: 0)
        XCTAssertEqual(tv.textContainerInset, beforeResize, "正文边距等布局时和宽度一起换，不提前改")
        host.place(container, width: 440, height: 956)
        container.view.setNeedsLayout()
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        XCTAssertEqual(tv.bounds.width, 440, accuracy: 0.5, "正文没有按竖屏宽度排版，后面的断言都是空过")

        let tlm = try XCTUnwrap(tv.textLayoutManager)
        let cm = try XCTUnwrap(tlm.textContentManager)
        let prevLoc = try XCTUnwrap(cm.location(cm.documentRange.endLocation, offsetBy: -1))
        let lastFragment = try XCTUnwrap(tlm.textLayoutFragment(for: prevLoc))
        XCTAssertGreaterThan(tv.contentSize.height, 2000)
        XCTAssertGreaterThan(lastFragment.layoutFragmentFrame.minY, 1500)
        assertMargins(tv, atLeast: 11)
        XCTAssertEqual(tv.textContainerInset.bottom, 142, accuracy: 0.5)
    }

    func testImageTranscodingRespectsSettingAndPreservesAnimatedAndVectorImages() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngURL = dir.appending(path: "shot.png")
        try makeRasterImageData(type: .png, withAlpha: true).write(to: pngURL)
        let jpegURL = dir.appending(path: "photo.jpg")
        try makeRasterImageData(type: .jpeg, withAlpha: false).write(to: jpegURL)
        let gifURL = dir.appending(path: "anim.gif")
        try makeAnimatedImageData(type: .gif).write(to: gifURL)
        let apngURL = dir.appending(path: "anim.png")
        try makeAnimatedImageData(type: .png).write(to: apngURL)
        let svgURL = dir.appending(path: "icon.svg")
        try Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"></svg>".utf8).write(to: svgURL)

        // 原图：不转码
        let orig = await ClipboardModule.transcodeImageIfNeeded(at: jpegURL, sourceType: .jpeg, format: .original)
        XCTAssertEqual(orig.url, jpegURL)
        XCTAssertEqual(orig.type, .jpeg)

        // PNG -> HEIF：转为 HEIC 且保留透明通道
        let pngToHeif = await ClipboardModule.transcodeImageIfNeeded(at: pngURL, sourceType: .png, format: .heif)
        XCTAssertNotEqual(pngToHeif.url, pngURL)
        XCTAssertEqual(pngToHeif.type, .heic)
        XCTAssertEqual(pngToHeif.url.pathExtension.lowercased(), "heic")
        let heicSource = try XCTUnwrap(CGImageSourceCreateWithURL(pngToHeif.url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(heicSource) as String?, UTType.heic.identifier)
        let heicProps = CGImageSourceCopyPropertiesAtIndex(heicSource, 0, nil) as? [CFString: Any]
        XCTAssertEqual(heicProps?[kCGImagePropertyHasAlpha] as? Bool, true)

        // HEIC -> PNG：转为 PNG
        let heicToPng = await ClipboardModule.transcodeImageIfNeeded(at: pngToHeif.url, sourceType: .heic, format: .png)
        XCTAssertNotEqual(heicToPng.url, pngToHeif.url)
        XCTAssertEqual(heicToPng.type, .png)
        let pngSource = try XCTUnwrap(CGImageSourceCreateWithURL(heicToPng.url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(pngSource) as String?, UTType.png.identifier)

        // JPEG -> PNG 与 HEIF
        let jpegToPng = await ClipboardModule.transcodeImageIfNeeded(at: jpegURL, sourceType: .jpeg, format: .png)
        XCTAssertEqual(jpegToPng.type, .png)
        let jpegToHeif = await ClipboardModule.transcodeImageIfNeeded(at: jpegURL, sourceType: .jpeg, format: .heif)
        XCTAssertEqual(jpegToHeif.type, .heic)

        // 已是目标格式：不重编码（返回同一个文件）
        let pngStay = await ClipboardModule.transcodeImageIfNeeded(at: pngURL, sourceType: .png, format: .png)
        XCTAssertEqual(pngStay.url, pngURL)
        let heicStay = await ClipboardModule.transcodeImageIfNeeded(at: pngToHeif.url, sourceType: .heic, format: .heif)
        XCTAssertEqual(heicStay.url, pngToHeif.url)

        // 动图 GIF、多帧 APNG、矢量图 SVG：保留原图
        let gifToPng = await ClipboardModule.transcodeImageIfNeeded(at: gifURL, sourceType: .gif, format: .png)
        XCTAssertEqual(gifToPng.url, gifURL)
        let gifToHeif = await ClipboardModule.transcodeImageIfNeeded(at: gifURL, sourceType: .gif, format: .heif)
        XCTAssertEqual(gifToHeif.url, gifURL)
        let apngToHeif = await ClipboardModule.transcodeImageIfNeeded(at: apngURL, sourceType: .png, format: .heif)
        XCTAssertEqual(apngToHeif.url, apngURL)
        let svgToPng = await ClipboardModule.transcodeImageIfNeeded(at: svgURL, sourceType: .svg, format: .png)
        XCTAssertEqual(svgToPng.url, svgURL)
        let svgToHeif = await ClipboardModule.transcodeImageIfNeeded(at: svgURL, sourceType: .svg, format: .heif)
        XCTAssertEqual(svgToHeif.url, svgURL)
    }

    func testImageTranscodingPreservesAllMetadataAndLosslessPNG() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 构造带 GPS 坐标与 EXIF Orientation=6（顺时针 90°）的 20×10 源图
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.setFillColor(red: 0.9, green: 0.2, blue: 0.3, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        let cg = try XCTUnwrap(ctx.makeImage())

        let sourceURL = dir.appending(path: "gps-rotated.jpg")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(sourceURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 31.2304,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.4737,
                kCGImagePropertyGPSLongitudeRef: "E",
            ],
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let origSrc = try XCTUnwrap(CGImageSourceCreateWithURL(sourceURL as CFURL, nil))
        let origProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(origSrc, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(origProps[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(origProps[kCGImagePropertyOrientation] as? Int, 6)

        // 转码为 HEIF：完整保留 GPS 等全部原始元数据
        let heifOut = await ClipboardModule.transcodeImageIfNeeded(at: sourceURL, sourceType: .jpeg, format: .heif)
        XCTAssertEqual(heifOut.type, .heic)
        let heifSrc = try XCTUnwrap(CGImageSourceCreateWithURL(heifOut.url as CFURL, nil))
        let heifProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(heifSrc, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(heifProps[kCGImagePropertyGPSDictionary], "转码 HEIF 时应保留 GPS 等全部元数据")

        // 转码为 PNG：无损转正方向 6（20×10 变为 10×20，EXIF Orientation 归一为 1），完整保留 GPS 等元数据
        let pngOut = await ClipboardModule.transcodeImageIfNeeded(at: sourceURL, sourceType: .jpeg, format: .png)
        XCTAssertEqual(pngOut.type, .png)
        let pngSrc = try XCTUnwrap(CGImageSourceCreateWithURL(pngOut.url as CFURL, nil))
        let pngProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(pngSrc, 0, nil) as? [CFString: Any])
        let pngImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(pngSrc, 0, nil))
        XCTAssertEqual(pngImage.width, 10)
        XCTAssertEqual(pngImage.height, 20)
        XCTAssertNotNil(pngProps[kCGImagePropertyGPSDictionary], "转码 PNG 时应保留 GPS 等全部元数据")
        XCTAssertEqual(pngProps[kCGImagePropertyOrientation] as? Int ?? 1, 1)
    }

    func testPNGTranscodePreserves16BitDisplayP3AndKeepsMultiPageTIFFUntouched() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. 16-bit Display P3 TIFF（带 Orientation=6 与 GPS）转 PNG：保留 16-bit、Display P3、GPS 且像素转正为 10×20
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let ctx16 = try XCTUnwrap(CGContext(
            data: nil, width: 20, height: 10, bitsPerComponent: 16, bytesPerRow: 0,
            space: p3,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        ))
        ctx16.setFillColor(red: 1, green: 0.1, blue: 0.2, alpha: 1)
        ctx16.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        let raw16 = try XCTUnwrap(ctx16.makeImage())

        let tiff16URL = dir.appending(path: "wide16.tiff")
        let tiffDest = try XCTUnwrap(CGImageDestinationCreateWithURL(tiff16URL as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(tiffDest, raw16, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 39.9042,
                kCGImagePropertyGPSLatitudeRef: "N",
            ],
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(tiffDest))

        let png16Out = await ClipboardModule.transcodeImageIfNeeded(at: tiff16URL, sourceType: .tiff, format: .png)
        XCTAssertEqual(png16Out.type, .png)
        let png16Src = try XCTUnwrap(CGImageSourceCreateWithURL(png16Out.url as CFURL, nil))
        let png16Img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(png16Src, 0, nil))
        let png16Props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(png16Src, 0, nil) as? [CFString: Any])
        XCTAssertEqual(png16Img.width, 10)
        XCTAssertEqual(png16Img.height, 20)
        XCTAssertEqual(png16Img.bitsPerComponent, 16)
        XCTAssertEqual(png16Img.colorSpace?.name, CGColorSpace.displayP3)
        XCTAssertEqual(png16Props[kCGImagePropertyOrientation] as? Int ?? 1, 1)
        XCTAssertNotNil(png16Props[kCGImagePropertyGPSDictionary])

        // 2. 多页 TIFF（2 页）在 PNG 与 HEIF 模式下都必须原样保留，绝不静默丢弃第二页
        let multiTiffURL = dir.appending(path: "scan-2pages.tiff")
        try makeAnimatedImageData(type: .tiff).write(to: multiTiffURL)
        let tiffToPng = await ClipboardModule.transcodeImageIfNeeded(at: multiTiffURL, sourceType: .tiff, format: .png)
        XCTAssertEqual(tiffToPng.url, multiTiffURL)
        let tiffToHeif = await ClipboardModule.transcodeImageIfNeeded(at: multiTiffURL, sourceType: .tiff, format: .heif)
        XCTAssertEqual(tiffToHeif.url, multiTiffURL)
    }

    func testFormatBarDoesNotHijackWebImagePasteWhenTextIsSelected() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let editor = EditorViewController(preferences: EditorPreferences())
        window.rootViewController = editor
        window.makeKeyAndVisible()
        defer {
            editor.teardown()
            window.isHidden = true
        }
        editor.imagePasteFormat = { .original }
        editor.onSaveAttachment = { _, _, _ in
            SavedAttachment(linkPath: "assets/web.png", fileName: "web.png")
        }

        let tv = editor.textView
        let pngBytes = try makeRasterImageData(type: .png, withAlpha: false)
        editor.loadDocumentText("甲[选中文字]乙", restoreCaret: 0)
        tv.primarySelectedRange = NSRange(location: 1, length: 6)
        tv.becomeFirstResponder()

        // 模拟网页拷贝图片：剪贴板同时带图片和图片地址字符串
        UIPasteboard.general.setItems([[
            UTType.png.identifier: pngBytes,
            UTType.utf8PlainText.identifier: "https://example.com/pic.png",
        ]], options: [:])
        tv.paste(nil)
        try await waitForPaste { tv.text.contains("![](assets/web.png)") }
        XCTAssertEqual(tv.text, "甲![](assets/web.png)乙")
    }

    func testEditorDisablesSmartInsertDeleteAndPreviewAllowsTIFF() throws {
        let editor = EditorViewController(preferences: EditorPreferences())
        editor.loadViewIfNeeded()
        defer { editor.teardown() }
        XCTAssertEqual(editor.textView.smartQuotesType, .no)
        XCTAssertEqual(editor.textView.smartDashesType, .no)
        XCTAssertEqual(editor.textView.smartInsertDeleteType, .no)

        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("tiff-bytes".utf8).write(to: dir.appending(path: "scan.tiff"))

        let handler = WorkspaceAssetSchemeHandler()
        handler.workspaceRootURL = dir
        let tiffURL = try XCTUnwrap(URL(string: "mdmde-asset://ws/scan.tiff"))
        XCTAssertEqual(handler.resolveAssetLocation(tiffURL)?.fileURL.lastPathComponent, "scan.tiff")
    }

    func testPastingImagesPlacesCaretInsideFirstImageBracketsAndTranscodes() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let editor = EditorViewController(preferences: EditorPreferences())
        window.rootViewController = editor
        window.makeKeyAndVisible()
        defer {
            editor.teardown()
            window.isHidden = true
        }

        var currentFormat: ImagePasteFormat = .heif
        var savedExts: [String] = []
        var counter = 0
        editor.imagePasteFormat = { currentFormat }
        editor.onSaveAttachment = { url, _, kind in
            counter += 1
            let ext = url.pathExtension.isEmpty ? "bin" : url.pathExtension
            savedExts.append(ext)
            let name = kind == .image ? "img-\(counter).\(ext)" : "doc-\(counter).\(ext)"
            return SavedAttachment(linkPath: "assets/\(name)", fileName: name)
        }

        let tv = editor.textView
        let pngBytes = try makeRasterImageData(type: .png, withAlpha: false)

        // 1. 粘贴单张 PNG，设置为 HEIF：转成 .heic，光标落在 [] 内，且支持一步撤销
        editor.loadDocumentText("前文后文", restoreCaret: 2)
        tv.becomeFirstResponder()
        UIPasteboard.general.setItems([[UTType.png.identifier: pngBytes]], options: [:])
        tv.paste(nil)
        try await waitForPaste { tv.text.contains("![](assets/img-1.heic)") }
        XCTAssertEqual(tv.text, "前文![](assets/img-1.heic)后文")
        XCTAssertEqual(tv.primarySelectedRange, NSRange(location: 4, length: 0), "粘贴单张图片后光标应停在 [] 内")
        XCTAssertEqual(savedExts, ["heic"])
        // 在 [] 内直接输入替代文字，再测试撤销
        tv.insertText("截图")
        XCTAssertEqual(tv.text, "前文![截图](assets/img-1.heic)后文")
        tv.undoManager?.undo()
        tv.undoManager?.undo()
        XCTAssertEqual(tv.text, "前文后文")

        // 2. 粘贴两张图片（设置为 PNG，源为 JPEG）：都转为 .png，光标停在第一张图的 [] 内
        currentFormat = .png
        let jpgBytes = try makeRasterImageData(type: .jpeg, withAlpha: false)
        editor.loadDocumentText("", restoreCaret: 0)
        tv.becomeFirstResponder()
        UIPasteboard.general.setItems([
            [UTType.jpeg.identifier: jpgBytes],
            [UTType.jpeg.identifier: jpgBytes],
        ], options: [:])
        tv.paste(nil)
        try await waitForPaste { tv.text.contains("img-2.png") && tv.text.contains("img-3.png") }
        let twoImageParts = tv.text.components(separatedBy: "\n\n")
        XCTAssertEqual(twoImageParts.count, 2)
        XCTAssertEqual(Set(twoImageParts), ["![](assets/img-2.png)", "![](assets/img-3.png)"])
        XCTAssertEqual(tv.primarySelectedRange, NSRange(location: 2, length: 0), "粘贴多张图片后光标应停在第一张图的 [] 内")

        // 3. 粘贴纯文本（即使长得像图片语法）：光标保持在粘贴内容末尾，不挪进 []
        editor.loadDocumentText("前缀：", restoreCaret: 3)
        tv.becomeFirstResponder()
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: "![](assets/plain.png)"]], options: [:])
        tv.paste(nil)
        try await waitForPaste { tv.text.contains("![](assets/plain.png)") }
        XCTAssertEqual(tv.text, "前缀：![](assets/plain.png)")
        XCTAssertEqual(
            tv.primarySelectedRange,
            NSRange(location: (tv.text as NSString).length, length: 0),
            "粘贴纯文本不应把光标挪进 []"
        )

        // 4. 在英文单词后粘贴图片（即使系统智能插空格，光标仍准确落在 [] 内）
        currentFormat = .original
        editor.loadDocumentText("hello", restoreCaret: 5)
        tv.becomeFirstResponder()
        UIPasteboard.general.setItems([[UTType.jpeg.identifier: jpgBytes]], options: [:])
        tv.paste(nil)
        try await waitForPaste { tv.text.contains("![](assets/img-4.jpeg)") }
        let expectedBracketCaret = (tv.text as NSString).range(of: "![](").location + 2
        XCTAssertEqual(tv.primarySelectedRange, NSRange(location: expectedBracketCaret, length: 0))

        // 5. 选中文字后粘贴图片：替换选区并把光标放进 [] 内
        editor.loadDocumentText("甲[占位]乙", restoreCaret: 0)
        tv.primarySelectedRange = NSRange(location: 1, length: 4)
        tv.becomeFirstResponder()
        UIPasteboard.general.setItems([[UTType.jpeg.identifier: jpgBytes]], options: [:])
        tv.paste(nil)
        try await waitForPaste { tv.text.contains("img-5.jpeg") }
        XCTAssertEqual(tv.text, "甲![](assets/img-5.jpeg)乙")
        XCTAssertEqual(tv.primarySelectedRange, NSRange(location: 3, length: 0))

        // 6. 同时粘贴 PDF 和图片：光标落在第一张图片的 [] 内，不落在 PDF 的 [] 内
        editor.loadDocumentText("", restoreCaret: 0)
        tv.becomeFirstResponder()
        UIPasteboard.general.setItems([
            [UTType.pdf.identifier: Data("%PDF-1.7\n".utf8)],
            [UTType.jpeg.identifier: jpgBytes],
        ], options: [:])
        tv.paste(nil)
        try await waitForPaste { tv.text.contains(".pdf)") && tv.text.contains("![](assets/img-") }
        let mixedParts = tv.text.components(separatedBy: "\n\n")
        XCTAssertEqual(mixedParts.count, 2)
        XCTAssertTrue(mixedParts[0].hasPrefix("[doc-") && mixedParts[0].hasSuffix(".pdf)"), mixedParts[0])
        XCTAssertTrue(mixedParts[1].hasPrefix("![](assets/img-") && mixedParts[1].hasSuffix(".jpeg)"), mixedParts[1])
        let imageCaret = (tv.text as NSString).range(of: "![](").location + 2
        XCTAssertEqual(tv.primarySelectedRange, NSRange(location: imageCaret, length: 0))
    }

    func testFormatBarAtEndOfDocumentWithoutTrailingNewlineAndAfterClosedBlocks() throws {
        let editor = EditorViewController(preferences: EditorPreferences())
        editor.loadViewIfNeeded()
        defer { editor.teardown() }
        let tv = editor.textView

        // 1. P1-1: 文末无尾换行且光标在末行末尾时，⌘B 必须插在文末而非行首
        let noTrailing = "Line1\nHello"
        editor.loadDocumentText(noTrailing, restoreCaret: (noTrailing as NSString).length)
        editor.toggleBoldfaceFromKeyboard()
        XCTAssertEqual(tv.text, "Line1\nHello****")
        XCTAssertEqual(tv.primarySelectedRange, NSRange(location: 13, length: 0))

        // 2. P1-2: 已闭合 YAML 头后的文末新空行，格式栏与 ⌘B 必须可用
        let closedFrontmatter = "---\ntitle: Note\n---\n"
        editor.loadDocumentText(closedFrontmatter, restoreCaret: (closedFrontmatter as NSString).length)
        editor.toggleBoldfaceFromKeyboard()
        XCTAssertEqual(tv.text, "---\ntitle: Note\n---\n****")

        // 3. 未闭合的围栏代码块末尾空行仍处于代码块内，格式栏与 ⌘B 必须保持禁用
        let unclosedFence = "```\ncode\n"
        editor.loadDocumentText(unclosedFence, restoreCaret: (unclosedFence as NSString).length)
        editor.toggleBoldfaceFromKeyboard()
        XCTAssertEqual(tv.text, unclosedFence)
    }

    /// ⌘B 插之前整段试过：同一段的上一行有失效的 `**`，改插标签；跨两行的粗体一次去掉；代码里加不上，不动，也不留一步撤销。
    func testBoldLooksAtTheWholeParagraph() throws {
        let (editor, close) = try showEditor(EditorPreferences()), view = editor.textView
        defer { close() }
        view.becomeFirstResponder()
        for (text, words, expected) in [
            ("> 这是**“重点”**后文，\n> 还有别的", "别的", "> 这是**“重点”**后文，\n> 还有<strong>别的</strong>"),
            ("前面\n\n**甲\n乙** 丙", "乙", "前面\n\n甲\n乙 丙"), ("装`npm install`就行", "npm", "装`npm install`就行"),
        ] {
            editor.loadDocumentText(text, restoreCaret: 0)
            view.primarySelectedRange = (text as NSString).range(of: words)
            editor.toggleBoldfaceFromKeyboard()
            XCTAssertEqual(view.text, expected)
            XCTAssertEqual((view.text as NSString).substring(with: view.primarySelectedRange), words)
            XCTAssertEqual(view.undoManager?.canUndo, text != expected, text)
            if text != expected { view.undoManager?.undo() }
            XCTAssertEqual(view.text, text)
        }
    }

    func testClipboardTreatsTextConformingFileReferenceAsAttachment() {
        let jsonFromFiles = ClipboardModule.candidateTypes(
            for: [.json, .fileURL, .url],
            wantsImage: false,
            imageFormat: .original,
            isFileReference: true
        )
        XCTAssertEqual(jsonFromFiles, [.json])

        let plainTextNotFile = ClipboardModule.candidateTypes(
            for: [.json, .utf8PlainText],
            wantsImage: false,
            imageFormat: .original,
            isFileReference: false
        )
        XCTAssertTrue(plainTextNotFile.isEmpty)
    }

    /// 粘贴、拖入的一项按登记的类型分流（P1-4）：「文件」里拷来的文件带 public.file-url 和 public.url，
    /// 文本类的（.json、.csv、.md、.html、.swift）也当附件，不当文字或网址交给系统。上面那条测的是分流以后挑哪个类型存。
    func testPasteTypesTreatFileReferencesAsAttachments() {
        let file = ClipboardModule.PasteTypes(isFileReference: true, hasTextType: false, hasWebAddress: false)
        for fileType in [UTType.json, .commaSeparatedText, .plainText, .html, .swiftSource, .png, .pdf] {
            XCTAssertEqual(ClipboardModule.pasteTypes(of: [fileType, .fileURL, .url]), file, fileType.identifier)
        }
        XCTAssertEqual(ClipboardModule.pasteTypes(of: [.fileURL]), file)

        // 纯文字、HTML、富文本交给系统按文字粘贴；网页上拷的链接是网址加文字
        let text = ClipboardModule.PasteTypes(isFileReference: false, hasTextType: true, hasWebAddress: false)
        XCTAssertEqual(ClipboardModule.pasteTypes(of: [.utf8PlainText]), text)
        XCTAssertEqual(ClipboardModule.pasteTypes(of: [.html, .utf8PlainText]), text)
        XCTAssertEqual(ClipboardModule.pasteTypes(of: [.rtfd]), text)
        XCTAssertEqual(ClipboardModule.pasteTypes(of: [.flatRTFD]), text)
        XCTAssertEqual(ClipboardModule.pasteTypes(of: [.url, .utf8PlainText]),
                       .init(isFileReference: false, hasTextType: true, hasWebAddress: true))
        XCTAssertEqual(ClipboardModule.pasteTypes(of: [.url]),
                       .init(isFileReference: false, hasTextType: false, hasWebAddress: true))

        // 视频、PDF 这类内容（不是本机文件地址）既不是文字也不是网址，也当附件
        let content = ClipboardModule.PasteTypes(isFileReference: false, hasTextType: false, hasWebAddress: false)
        XCTAssertEqual(ClipboardModule.pasteTypes(of: [.mpeg4Movie]), content)
        XCTAssertEqual(ClipboardModule.pasteTypes(of: [.pdf]), content)
    }

    /// 粘贴代理本身照这个分流走：纯文字当场交给系统；「文件」里拷来的 .json 走附件那条路，
    /// 保存原始字节并返回链接，不当文字交给系统
    func testPasteDelegateSendsTextFileFromFilesToAttachmentPath() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let editor = EditorViewController(preferences: EditorPreferences())
        window.rootViewController = editor
        window.makeKeyAndVisible()
        defer {
            editor.teardown()
            window.isHidden = true
        }
        var savedData: Data?
        editor.onSaveAttachment = { url, name, _ in
            savedData = try? Data(contentsOf: url)
            XCTAssertEqual(name, "例子.json")
            return SavedAttachment(linkPath: "assets/例子.json", fileName: "例子.json")
        }
        let tv = editor.textView
        XCTAssertTrue(tv.isEditable)
        let clipboard = try XCTUnwrap(tv.pasteDelegate as? ClipboardModule)

        let text = StubPasteItem(types: [.utf8PlainText])
        clipboard.textPasteConfigurationSupporting(tv, transform: text)
        XCTAssertEqual(text.results, [.default])

        let payload = Data("{}".utf8)
        let json = StubPasteItem(types: [.json, .fileURL, .url], data: payload)
        json.itemProvider.suggestedName = "例子.json"
        clipboard.textPasteConfigurationSupporting(tv, transform: json)
        XCTAssertEqual(json.results, [], "附件要先读内容，不会当场给结果")
        try await waitUntil { !json.results.isEmpty }
        XCTAssertEqual(json.results, [.attributedString])
        XCTAssertEqual(savedData, payload)
    }

    private func makeRasterImageData(type: UTType, withAlpha: Bool) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = withAlpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 24, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: bitmapInfo
        ))
        ctx.clear(CGRect(x: 0, y: 0, width: 24, height: 16))
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: withAlpha ? 0.5 : 1)
        ctx.fill(CGRect(x: 4, y: 2, width: 16, height: 12))
        let cg = try XCTUnwrap(ctx.makeImage())
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func makeAnimatedImageData(type: UTType) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 2, nil))
        for frame in 0..<2 {
            let ctx = try XCTUnwrap(CGContext(
                data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.setFillColor(red: frame == 0 ? 1 : 0, green: 0, blue: frame == 0 ? 0 : 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            let cg = try XCTUnwrap(ctx.makeImage())
            CGImageDestinationAddImage(dest, cg, nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }
}

/// 测试用的粘贴项：按给定的类型登记空内容，记下粘贴代理给出的结果
@MainActor
private final class StubPasteItem: NSObject, UITextPasteItem {
    enum Result: Equatable { case `default`, none, string, attributedString, attachment }

    let itemProvider: NSItemProvider
    let localObject: Any? = nil
    let defaultAttributes: [NSAttributedString.Key: Any] = [:]
    private(set) var results: [Result] = []

    init(types: [UTType], data: Data = Data()) {
        let provider = NSItemProvider()
        for type in types {
            provider.registerDataRepresentation(for: type, visibility: .all) { completion in
                completion(data, nil)
                return nil
            }
        }
        itemProvider = provider
        super.init()
    }

    func setResult(string: String) { results.append(.string) }
    func setResult(attributedString: NSAttributedString) { results.append(.attributedString) }
    func setResult(attachment: NSTextAttachment) { results.append(.attachment) }
    func setNoResult() { results.append(.none) }
    func setDefaultResult() { results.append(.default) }
}
