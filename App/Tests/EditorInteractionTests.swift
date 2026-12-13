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

    func testContentSizeSurvivesRotationWithReparentAndPendingChromeInsets() throws {
        let longText = "# 横竖屏切换回归测试\n\n"
            + String(repeating: "这是一段用来验证 TextKit 2 在横竖屏切换与换容器后仍能维持完整滚动高度的示例正文。\n\n", count: 80)
            + "文档结束。\n"
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 812, height: 375)
        let c1 = EditorContainerController()
        window.rootViewController = c1
        window.makeKeyAndVisible()

        let editor = EditorViewController(preferences: EditorPreferences())
        let c2 = EditorContainerController()
        defer {
            c2.releaseClaim()
            c1.releaseClaim()
            editor.teardown()
            window.isHidden = true
        }

        editor.loadDocumentText(longText, restoreCaret: 0, restoreScrollY: nil)
        c1.claim(editor)
        editor.updateChromeInsets(top: 58, bottom: 41, leading: 44, trailing: 44)
        c1.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        func assertHealthyHeight(_ label: String) throws {
            let tv = editor.textView
            let tlm = try XCTUnwrap(tv.textLayoutManager)
            let cm = try XCTUnwrap(tlm.textContentManager)
            let prevLoc = try XCTUnwrap(cm.location(cm.documentRange.endLocation, offsetBy: -1))
            let lastFragment = try XCTUnwrap(tlm.textLayoutFragment(for: prevLoc))
            XCTAssertGreaterThan(tv.contentSize.height, 2000, "\(label): contentSize 被卡在极小高度 \(tv.contentSize)")
            XCTAssertGreaterThan(lastFragment.layoutFragmentFrame.minY, 1500, "\(label): 末段排版坐标归零 \(lastFragment.layoutFragmentFrame)")
        }

        try assertHealthyHeight("横屏初始")

        // 稍微滚离顶部，再模拟 SwiftUI 转屏换容器：先传竖屏新边距，再把容器切到竖屏尺寸
        editor.textView.setContentOffset(CGPoint(x: 0, y: 7), animated: false)
        editor.textView.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        UIView.animate(withDuration: 0.1) {
            c2.claim(editor)
            editor.updateChromeInsets(top: 106, bottom: 114, leading: 0, trailing: 0)
            window.rootViewController = c2
            window.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
            c2.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
            c2.view.setNeedsLayout()
            c2.view.layoutIfNeeded()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        try assertHealthyHeight("横屏转竖屏")
        XCTAssertEqual(editor.textView.contentInset.top, 106, accuracy: 0.5)
        XCTAssertEqual(editor.textView.textContainerInset.left, 16, accuracy: 0.5)
        XCTAssertEqual(editor.textView.textContainerInset.bottom, 142, accuracy: 0.5)

        // 再从竖屏转回横屏（同样在 bounds 改前先传入新边距）
        UIView.animate(withDuration: 0.1) {
            c1.claim(editor)
            editor.updateChromeInsets(top: 58, bottom: 41, leading: 44, trailing: 44)
            window.rootViewController = c1
            window.frame = CGRect(x: 0, y: 0, width: 812, height: 375)
            c1.view.frame = CGRect(x: 0, y: 0, width: 812, height: 375)
            c1.view.setNeedsLayout()
            c1.view.layoutIfNeeded()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        try assertHealthyHeight("竖屏转回横屏")
        XCTAssertEqual(editor.textView.contentInset.top, 58, accuracy: 0.5)
    }

    func testGutterAndTextAlignOnFirstLayoutAfterSidebarAndPreferenceChanges() throws {
        let editor = EditorViewController(preferences: EditorPreferences())
        defer { editor.teardown() }
        editor.view.frame = CGRect(x: 0, y: 0, width: 956, height: 440)
        editor.loadDocumentText("第一行\n第二行", restoreCaret: 0, restoreScrollY: nil)
        editor.view.layoutIfNeeded()
        let gutter = try XCTUnwrap(editor.view.subviews.first { $0 is GutterCanvasView })
        let textView = editor.textView
        // layoutIfNeeded() 可能连做两轮布局，单看返回时的 frame 测不出约束晚一轮更新。
        let width = try XCTUnwrap(gutter.constraints.first { $0.firstAttribute == .width })
        let leading = try XCTUnwrap(editor.view.constraints.first {
            $0.firstItem === gutter && $0.firstAttribute == .leading
        })

        editor.updatePreferences(EditorPreferences(showsLineNumbers: true))
        XCTAssertGreaterThan(width.constant, 0)
        editor.view.layoutIfNeeded()
        XCTAssertEqual(textView.textContainerInset.left, gutter.frame.maxX + 8, accuracy: 0.5)

        let oldInset = textView.textContainerInset
        editor.updateChromeInsets(top: 58, bottom: 41, leading: 320, trailing: 62)
        XCTAssertEqual(leading.constant, 320, accuracy: 0.5)
        XCTAssertEqual(textView.textContainerInset, oldInset)
        editor.view.layoutIfNeeded()
        XCTAssertEqual(gutter.frame.minX, 320, accuracy: 0.5)
        XCTAssertEqual(textView.textContainerInset.left, gutter.frame.maxX + 8, accuracy: 0.5)
    }

    /// 长文先在零宽度下写入、接上窗口后才排版（performRealWidthLayoutSync 那条路），修复前内容高度卡在 180pt，换宽也救不回来。
    func testLongDocumentLoadedBeforeAttachKeepsContentHeight() throws {
        try checkPreloadedLongDocument(restoreScrollY: nil)
    }

    func testPreloadedLongDocumentRestoresScrollAfterLayoutRepair() throws {
        try checkPreloadedLongDocument(restoreScrollY: 4000)
    }

    private func checkPreloadedLongDocument(restoreScrollY: CGFloat?) throws {
        let samples = try XCTUnwrap(Bundle.main.url(forResource: "samples", withExtension: nil))
        let text = try String(contentsOf: samples.appending(path: "long-100k.md"), encoding: .utf8)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 956, height: 440)
        let container = EditorContainerController()
        window.rootViewController = container
        window.makeKeyAndVisible()

        let editor = EditorViewController(preferences: EditorPreferences())
        defer {
            container.releaseClaim()
            editor.teardown()
            window.isHidden = true
        }
        editor.loadDocumentText(text, restoreCaret: 0, restoreScrollY: restoreScrollY)
        container.claim(editor)
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        let tv = editor.textView
        let tlm = try XCTUnwrap(tv.textLayoutManager)
        let cm = try XCTUnwrap(tlm.textContentManager)
        func assertNotCollapsed(_ stage: String) throws {
            let last = try XCTUnwrap(cm.location(cm.documentRange.endLocation, offsetBy: -1))
            let fragment = try XCTUnwrap(tlm.textLayoutFragment(for: last))
            XCTAssertGreaterThan(tv.contentSize.height, 20000, stage)
            XCTAssertGreaterThan(fragment.layoutFragmentFrame.minY, 10000, stage)
        }
        try assertNotCollapsed("载入后")
        if let restoreScrollY {
            XCTAssertEqual(editor.currentScrollDistanceFromTop, restoreScrollY, accuracy: 1)
        }

        window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
        container.view.frame = window.bounds
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try assertNotCollapsed("转竖屏后")
    }

    func testContentSizeSurvivesSidebarLeadingAndResizeUpdates() throws {
        let longText = "# 边栏与宽度连续变化回归测试\n\n"
            + String(repeating: "在横屏打开边栏、收起边栏并切换到竖屏的连续布局变化中，内容高度不应崩塌。\n\n", count: 80)
            + "文档结束。\n"
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 956, height: 440)
        let container = EditorContainerController()
        window.rootViewController = container
        window.makeKeyAndVisible()

        let editor = EditorViewController(preferences: EditorPreferences())
        defer {
            container.releaseClaim()
            editor.teardown()
            window.isHidden = true
        }

        // 横屏先打开边栏。两侧都是 62pt 时正文会居中，收起边栏再转屏就测不到左右边距的变化。
        editor.loadDocumentText(longText, restoreCaret: 0, restoreScrollY: nil)
        container.claim(editor)
        editor.updateChromeInsets(top: 58, bottom: 41, leading: 62, trailing: 62)
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let tv = editor.textView
        XCTAssertEqual(tv.textContainerInset.left, 128, accuracy: 0.5)
        editor.updateChromeInsets(top: 58, bottom: 41, leading: 320, trailing: 62)
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(tv.textContainerInset.left, 336, accuracy: 0.5)
        XCTAssertEqual(tv.textContainerInset.bottom, 140, accuracy: 0.5)

        // 边栏随转屏一起收起，底部 114 + 28 超过最小留白。旧实现会在旧宽度下先改左右、再单改底边距。
        let beforeResize = tv.textContainerInset
        editor.updateChromeInsets(top: 106, bottom: 114, leading: 0, trailing: 0)
        XCTAssertEqual(tv.textContainerInset, beforeResize, "换宽前不能提前改正文边距")
        window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
        container.view.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
        container.view.setNeedsLayout()
        container.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        let tlm = try XCTUnwrap(tv.textLayoutManager)
        let cm = try XCTUnwrap(tlm.textContentManager)
        let prevLoc = try XCTUnwrap(cm.location(cm.documentRange.endLocation, offsetBy: -1))
        let lastFragment = try XCTUnwrap(tlm.textLayoutFragment(for: prevLoc))
        XCTAssertGreaterThan(tv.contentSize.height, 2000)
        XCTAssertGreaterThan(lastFragment.layoutFragmentFrame.minY, 1500)
        XCTAssertEqual(tv.textContainerInset.left, 16, accuracy: 0.5)
        XCTAssertEqual(tv.textContainerInset.bottom, 142, accuracy: 0.5)
    }
}
