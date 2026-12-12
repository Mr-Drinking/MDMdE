// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import UIKit
import XCTest
@testable import MDMdE

@MainActor
final class EditorInteractionTests: XCTestCase {
    func testMarkedTextUsesQuoteColorOnlyWhileInsideQuote() throws {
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
        editor.loadDocumentText("> 引用", restoreCaret: 4, restoreScrollY: nil)
        view.becomeFirstResponder()
        let layout = try XCTUnwrap(view.textLayoutManager)

        // 段落副本的颜色在修复前也是灰色，只有实际绘制时能看出组字串被系统画成了黑色。
        func renderedLine() throws -> Data {
            view.layoutIfNeeded()
            layout.ensureLayout(for: layout.documentRange)
            let fragment = try XCTUnwrap(layout.textLayoutFragment(for: layout.documentRange.location))
            let line = try XCTUnwrap(fragment.textLineFragments.first)
            return UIGraphicsImageRenderer(size: CGSize(width: 240, height: 60)).pngData { context in
                line.draw(at: CGPoint(x: 4, y: 32), in: context.cgContext)
            }
        }

        view.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertNotNil(view.markedTextRange)
        let composing = try renderedLine()
        view.unmarkText()
        XCTAssertEqual(try renderedLine(), composing)
        view.setAttributedMarkedText(NSAttributedString(string: "音"), selectedRange: NSRange(location: 1, length: 0))
        XCTAssertNotNil(view.markedTextRange)
        let choosing = try renderedLine()
        view.unmarkText()
        XCTAssertEqual(try renderedLine(), choosing)
        XCTAssertEqual(view.text, "> 引用pin音")
        XCTAssertEqual(view.textStorage.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? UIColor,
                       view.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)

        editor.loadDocumentText("> 引用\n", restoreCaret: 5, restoreScrollY: nil)
        XCTAssertNil(view.markedTextColor?())
        editor.loadDocumentText("```\n> code\n```", restoreCaret: 10, restoreScrollY: nil)
        XCTAssertNil(view.markedTextColor?())
    }

    func testFindResultStaysAboveKeyboardWhenItGrows() throws {
        let view = EditorTextView(usingTextLayoutManager: true)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 100
        view.textContainerInset.bottom = 500
        view.text = String(repeating: "第一行\n", count: 90) + "文末"
        view.layoutIfNeeded()
        let module = FindModule(textView: view)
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
}
