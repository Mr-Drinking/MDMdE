// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Network
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import MDMdE

/// 修复重构计划 2B：文稿页的预览按会话认文稿，不按逻辑路径。
///   · 同一个标签页换到另一篇已经载入的文稿（它在别的窗口开着）：预览第一帧就按新文稿的行号排，不沿用上一篇的；
///   · 外部移动后旧页保留原文和相对链接的基地址，打开新位置时另取会话。
@MainActor
final class PreviewTabTests: XCTestCase {
    private struct Environment {
        let store: WorkspaceStore
        let shared: SharedAppStore
        let first: WindowModel
        let second: WindowModel
        let docA: WorkspacePath
        let docB: WorkspacePath
    }

    func testSwitchingToALoadedDocumentStartsPreviewAtItsOwnLine() async throws {
        let env = try await makeEnvironment()
        // 乙文在第二个窗口里开着：会话已经载入，第一个窗口换过去时预览当场就排
        env.second.openFile(env.docB)
        let sessionB = try XCTUnwrap(env.second.documentSession(for: env.docB))
        try await waitUntil { sessionB.isLoaded }

        env.first.openFile(env.docA, display: .preview)
        let sessionA = try XCTUnwrap(env.first.documentSession(for: env.docA))
        try await waitUntil { sessionA.isLoaded }
        // 甲文的预览上次在这个窗口看到第 120 行
        sessionA.setPreviewScrolledLine(120, for: env.first.windowID)
        let window = try host(env.first)
        defer { window.isHidden = true }

        let webA = try await waitForPreview(in: window, containing: "甲文第1段")
        let startA = try await settledScrollY(webA)
        XCTAssertGreaterThan(startA, 500, "甲文接着上次的第 120 行看")

        env.first.openFile(env.docB, display: .preview)
        XCTAssertEqual(env.first.currentDocument, env.docB)
        let webB = try await waitForPreview(in: window, containing: "乙文第1段")
        let startB = try await settledScrollY(webB)
        XCTAssertLessThan(startB, 100, "乙文在这个窗口没看过预览：从开头排，不能沿用甲文的第 120 行")
    }

    /// 离开时停在哪儿，返回来还在哪儿，哪怕中间那一篇是另一种显示方式：换页时显示方式跟着变，不是在同一篇里从编辑切到预览。
    func testReturningKeepsThePlaceAcrossDisplays() async throws {
        let env = try await makeEnvironment(), model = env.first
        model.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(model.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        session.setPreviewScrolledLine(120, for: model.windowID)
        let window = try host(model)
        defer { window.isHidden = true }
        let before = try await settledScrollY(waitForPreview(in: window, containing: "甲文第1段"))
        XCTAssertGreaterThan(before, 500)

        model.openFile(env.docB)
        let other = try XCTUnwrap(model.documentSession(for: env.docB))
        try await waitUntil("乙排好") { (other.existingEditorController(for: model.windowID)?.textView.bounds.width ?? 0) > 0 }
        let editor = try XCTUnwrap(other.existingEditorController(for: model.windowID))
        editor.textView.setContentOffset(CGPoint(x: 0, y: 700), animated: false)
        // 乙也看过预览，停在别处：回到编辑着的乙，不能照那一行滚
        other.setPreviewScrolledLine(5, for: model.windowID)
        try await Task.sleep(for: .milliseconds(200))
        let line = editor.currentTopLine
        XCTAssertGreaterThan(line, 20)

        model.goBackAlongTrail()
        let after = try await settledScrollY(waitForPreview(in: window, containing: "甲文第1段"))
        XCTAssertEqual(after, before, accuracy: 1, "预览着的甲")
        model.goForwardAlongTrail()
        try await waitUntil { editor.view.window != nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(editor.currentTopLine, line, accuracy: 0.05, "编辑着的乙")
    }

    /// 网页进程被系统收掉（App 在后台时常有）再载入，还停在刚才那一行：从大纲跳过去的也算，不只是用手滚到的。
    func testReloadingAfterTheWebProcessDiesKeepsTheLine() async throws {
        let env = try await makeEnvironment(), model = env.first
        model.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(model.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        session.setPreviewScrolledLine(120, for: model.windowID)
        let window = try host(model)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "甲文第1段")
        let coordinator = try XCTUnwrap(web.navigationDelegate as? GFMPreviewWebView.Coordinator)
        var deaths = 0
        func dieAndReload() async throws -> Double {
            // 每次隔一分钟，不算接连
            deaths += 1
            let later = Duration.seconds(60 * deaths)
            coordinator.now = { .now + later }
            web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
            try await waitUntil("旧的正文没了") { !model.isCurrentPageDrawn }
            try await waitUntil("重新画好") { model.isCurrentPageDrawn }
            return try await settledScrollY(web)
        }
        let opened = try await settledScrollY(web)
        XCTAssertGreaterThan(opened, 500)
        var reloaded = try await dieAndReload()
        XCTAssertEqual(reloaded, opened, accuracy: 2, "打开以后没动过")

        model.jumpToHeading(line: 300, inDocument: env.docA)
        let jumped = try await settledScrollY(web)
        XCTAssertGreaterThan(jumped, opened + 500)
        reloaded = try await dieAndReload()
        XCTAssertEqual(reloaded, jumped, accuracy: 2, "从大纲跳过去的")

        web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
        XCTAssertEqual(model.screen.stoppedPreview, ObjectIdentifier(session), "刚画好又没了，停下")
        coordinator.manualReloadAfterCrash()
        try await waitUntil("重新画好") { model.isCurrentPageDrawn }
        XCTAssertNil(model.screen.stoppedPreview)
        reloaded = try await settledScrollY(web)
        XCTAssertEqual(reloaded, jumped, accuracy: 2, "点了「重新载入」")
    }

    /// 预览的视图里不带正文，靠版本号知道改过，要画时才取：改了字跟着换；网页崩溃重来，刚写的也在；换到另一篇，取的是那一篇的。
    func testPreviewShowsTheLatestTextOfItsOwnDocument() async throws {
        let env = try await makeEnvironment(), model = env.first
        env.second.openFile(env.docB)
        _ = try await loadedSession(env.docB, in: env.second)
        model.openFile(env.docA, display: .preview)
        let session = try await loadedSession(env.docA, in: model)
        let window = try host(model)
        defer { window.isHidden = true }
        var web = try await waitForPreview(in: window, containing: "甲文第1段")

        appendTextWithoutKeyboard("刚写的一句。\n", to: session, in: model)
        web = try await waitForPreview(in: window, containing: "刚写的一句")
        appendTextWithoutKeyboard("崩溃前又写了一句。\n", to: session, in: model)
        web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
        web = try await waitForPreview(in: window, containing: "崩溃前又写了一句")

        model.openFile(env.docB, display: .preview)
        web = try await waitForPreview(in: window, containing: "乙文第1段")
        let text = try await web.callAsyncJavaScript(
            "return document.getElementById('content').textContent", arguments: [:], in: nil, contentWorld: .page
        ) as? String
        XCTAssertEqual(text?.contains("甲文"), false)
    }

    /// 从总览回来时，缩略图盖到网页真的换上这一篇才撤（`WindowModel.isCurrentPageDrawn`）。撤早了，露出来的是白页或者上一篇。
    func testPreviewCountsAsDrawnOnlyOnceThePageShowsTheDocument() async throws {
        let env = try await makeEnvironment(), model = env.first
        // 两篇都在第二个窗口里开着：会话已经载入，下面等的只是网页
        for doc in [env.docA, env.docB] {
            env.second.openFile(doc, inNewTab: true)
            let session = try XCTUnwrap(env.second.documentSession(for: doc))
            try await waitUntil { session.isLoaded }
        }
        model.openFile(env.docA, display: .preview)
        _ = try XCTUnwrap(model.documentSession(for: env.docA))
        XCTAssertFalse(model.isCurrentPageDrawn, "网页还没建")
        let window = try host(model)
        defer { window.isHidden = true }
        try await waitUntil { model.isCurrentPageDrawn }
        let web = try XCTUnwrap(Self.webView(in: window))

        func shown() async throws -> String {
            try await web.callAsyncJavaScript(
                "return document.getElementById('content').textContent.slice(0, 3)", arguments: [:], in: nil, contentWorld: .page
            ) as? String ?? ""
        }
        let first = try await shown()
        XCTAssertEqual(first, "甲文第")
        for (doc, expected) in [(env.docB, "乙文第"), (env.docA, "甲文第")] {
            model.openFile(doc, display: .preview)
            _ = try XCTUnwrap(model.documentSession(for: doc))
            XCTAssertFalse(model.isCurrentPageDrawn, "同一个网页，还是上一篇")
            try await waitUntil { model.isCurrentPageDrawn }
            let text = try await shown()
            XCTAssertEqual(text, expected)
        }
    }

    /// 大纲的「当前位置」（只显示预览时）：从大纲跳到哪一节就是哪一节，文末滚不到顶的短章节也一样；
    /// 人滚过、点过目录链接以后，按屏幕上最先看到的那一段；切回编辑区还是同一节。
    func testReadingLineInPreviewFollowsJumpsAndScrolling() async throws {
        let env = try await makeEnvironment()
        let long = (1...4).map { mark in
            "# 长\(mark)\n\n" + (1...30).map { "长\(mark)第\($0)段。" }.joined(separator: "\n\n") + "\n\n"
        }
        let text = "[去长3](#长3)\n\n" + long.joined() + "# 短1\n\n一段。\n\n# 短2\n\n一段。\n"
        try Data(text.utf8).write(to: try XCTUnwrap(env.store.url(for: env.docA)))
        let headings = OutlineScanner.headings(in: text), model = env.first
        model.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(model.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        let window = try host(model)
        defer { window.isHidden = true }
        var web = try await waitForPreview(in: window, containing: "短2")
        _ = try await settledScrollY(web)

        func current() -> String? {
            model.readingLine(inDocument: env.docA)
                .flatMap { OutlineScanner.headingIndex(atLine: $0, in: headings) }
                .map { headings[$0].title }
        }
        func show(_ display: DocDisplay) throws {
            model.tabs[try XCTUnwrap(model.tabs.firstIndex { $0.id == model.selectedID })].display = display
        }
        func jump(to title: String) async throws {
            model.jumpToHeading(line: try XCTUnwrap(headings.first { $0.title == title }).line, inDocument: env.docA)
            _ = try await settledScrollY(web)
        }
        /// 人滚了一下，长3的标题离顶端还差 gap 点。跳转留下的「不回报」窗口照手指按上去那样作废
        func scrollToLong3(gap: Double) async throws {
            _ = try await web.callAsyncJavaScript(
                """
                const heading = [...document.querySelectorAll('#content h1')].find((h) => h.textContent.trim() === '长3');
                const anchor = Number(document.documentElement.dataset.scrollAnchorOffset || 0);
                document.documentElement.dataset.ignoreScrollUntil = '0';
                window.scrollTo(0, heading.getBoundingClientRect().top + window.scrollY - anchor - gap);
                """,
                arguments: ["gap": gap], in: nil, contentWorld: .page
            )
            _ = try await settledScrollY(web)
        }

        XCTAssertNil(current(), "停在第一个标题前面，哪一节都不标")
        for title in headings.map(\.title) {
            try await jump(to: title)
            XCTAssertEqual(current(), title, "从大纲跳过去")
        }
        try await scrollToLong3(gap: 0)
        XCTAssertEqual(current(), "长3", "标题正好在顶端")
        try await scrollToLong3(gap: 20)
        XCTAssertEqual(current(), "长3", "标题上面露出来的只有空白")
        try await scrollToLong3(gap: 60)
        XCTAssertEqual(current(), "长2", "标题上面还露着前一节的字")

        // 窄屏选了并排也只显示预览
        try show(.split)
        try await jump(to: "短2")
        XCTAssertEqual(current(), "短2")
        try await scrollToLong3(gap: 60)
        XCTAssertEqual(current(), "长2")
        try show(.preview)

        // 点正文里的目录链接，再切回编辑区
        try await jump(to: "短2")
        _ = try await web.callAsyncJavaScript(
            "document.querySelector('#content a').click()", arguments: [:], in: nil, contentWorld: .page
        )
        _ = try await settledScrollY(web)
        XCTAssertEqual(current(), "长3", "点目录链接过去")
        try show(.edit)
        try await waitUntil { session.previewScrolledLine(for: model.windowID) == nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(current(), "长3", "切回编辑区")

        // 再打开预览，还没滚动时接着编辑区；从大纲跳转以后切回编辑区，停在跳到的那一节
        try show(.preview)
        try await Task.sleep(for: .milliseconds(200))
        web = try await waitForPreview(in: window, containing: "短2")
        _ = try await settledScrollY(web)
        XCTAssertEqual(current(), "长3", "刚打开预览")
        try await jump(to: "短2")
        try show(.edit)
        try await waitUntil { session.previewScrolledLine(for: model.windowID) == nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(current(), "短2", "预览里跳转以后切回编辑区")
    }

    /// 从大纲里删掉一节：先问，问的时候正文不动；点了「删除」别处也一个字不动，另一个窗口跟着换，能撤销，会存盘。
    func testDeletingASectionFromTheOutline() async throws {
        let env = try await makeEnvironment(), model = env.first
        let text = "开头\n\n# 甲\n一\n\n## 乙\n二\n\n# 丙\n三\n", url = try XCTUnwrap(env.store.url(for: env.docA))
        try Data(text.utf8).write(to: url)
        for display in [DocDisplay.edit, .preview] {
            model.openFile(env.docA, display: display)
            let session = try XCTUnwrap(model.documentSession(for: env.docA))
            try await waitUntil { session.isLoaded }
            env.second.openFile(env.docA)
            let peer = try XCTUnwrap(env.second.documentSession(for: env.docA))
                .editorController(for: env.second.windowID, preferences: env.second.editorPreferences)

            await model.requestDeleteFromOutline(Heading(level: 1, title: "甲", line: 2), 2..<5, includesSubsections: false, of: text, inDocument: env.docA)
            let request = try XCTUnwrap(model.pendingSectionDeletion), dialog = WindowDialog.deleteSection(request)
            XCTAssertEqual(dialog.title(in: model), "删除“甲”？")
            XCTAssertEqual(dialog.message(in: model), "共3行。删除后可以在编辑区撤销。")
            XCTAssertEqual(session.currentText, text, "还没点「删除」")
            model.cancelDialog(request.id)
            model.confirmDeleteFromOutline(request)
            XCTAssertEqual(session.currentText, text, "点了「取消」")

            let asked = await model.deleteInOutline("甲", in: env.docA)
            XCTAssertTrue(asked)
            let left = "开头\n\n## 乙\n二\n\n# 丙\n三\n"
            XCTAssertEqual(session.currentText, left)
            XCTAssertEqual(peer.currentText, left, "另一个窗口")
            _ = await session.flushSaveIfNeeded()
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), left, "存盘")

            let undo = try XCTUnwrap(session.existingEditorController(for: model.windowID)?.textView.undoManager)
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            XCTAssertEqual(session.currentText, text, "撤销，\(display)")
            XCTAssertEqual(peer.currentText, text, "撤销以后另一个窗口，\(display)")
            _ = await session.flushSaveIfNeeded()
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text, "撤销以后存盘")
        }
    }

    /// 另一个窗口正在用输入法组字：两个窗口删完一样，这个窗口还能撤销。
    func testDeletingWhileAnotherWindowIsComposing() async throws {
        let env = try await makeEnvironment(), model = env.first
        model.openFile(env.docA)
        let session = try XCTUnwrap(model.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        let editor = session.editorController(for: model.windowID, preferences: model.editorPreferences)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        for round in 0..<2 {
            session.applyExternalBatchReplacement("# 甲\n一\n\n# 乙\n二\n")
            let other = WindowModel(shared: env.shared, isPrimaryWindow: false)
            other.openFile(env.docA)
            let peer = session.editorController(for: other.windowID, preferences: other.editorPreferences)
            // 真的在屏幕上打字，提交组字才会报上来
            let window = UIWindow(windowScene: scene)
            window.rootViewController = peer
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            XCTAssertTrue(peer.textView.becomeFirstResponder())
            peer.textView.primarySelectedRange = NSRange(location: 10, length: 0)
            peer.textView.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0))
            try await waitUntil { editor.currentText.contains("pin") }
            // 拿这个窗口来删，撤销该记在它这里
            _ = session.editorController(for: model.windowID, preferences: model.editorPreferences)
            let before = session.currentText
            let asked = await model.deleteInOutline("甲", in: env.docA) {
                XCTAssertNotNil(peer.textView.markedTextRange, "前提：点「删除」时还在组字")
            }
            XCTAssertTrue(asked)
            try await Task.sleep(for: .milliseconds(30))
            for (name, text) in [("这个窗口", editor.currentText), ("另一个窗口", peer.currentText), ("会话", session.currentText)] {
                XCTAssertFalse(text.contains("甲"), "第\(round)遍，\(name)")
                XCTAssertTrue(text.contains("乙"), "第\(round)遍，\(name)")
            }
            editor.textView.undoManager?.undo()
            XCTAssertEqual(session.currentText, before, "第\(round)遍，撤销")
            session.releaseEditorController(for: other.windowID)
        }
    }

    /// 不能改的、行号已经对不上的、大纲认错了边界的，一个字都不删，说明原因；能删了以后照常能删。
    func testDeletingFromTheOutlineStopsWhenItCannotBeSure() async throws {
        let env = try await makeEnvironment(), model = env.first
        model.openFile(env.docA)
        let text = "# 甲\n一\n\n# 乙\n二\n", heading = Heading(level: 1, title: "甲", line: 0)
        func request(_ lines: Range<Int> = 0..<3, of text: String, in path: WorkspacePath? = nil) async -> PendingSectionDeletion? {
            await model.requestDeleteFromOutline(heading, lines, includesSubsections: false, of: text, inDocument: path ?? env.docA)
            return model.pendingSectionDeletion
        }
        /// 刚弹的出错提示，看过就收
        func reason() -> String? {
            defer { model.pendingErrorAlert = nil }
            return model.pendingErrorAlert?.message
        }
        var asked = await request(of: text)
        XCTAssertNil(asked, "还没载入")
        let session = try XCTUnwrap(model.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        session.applyExternalBatchReplacement(text)

        for (name, block, allow) in [
            ("只读", { session.encoding = .legacy("GB18030") }, { session.encoding = .utf8 }),
            ("冲突", { session.hasExternalConflict = true }, { session.hasExternalConflict = false }),
        ] as [(String, () -> Void, () -> Void)] {
            block()
            XCTAssertFalse(model.canDeleteFromOutline(ofDocument: env.docA), name)
            asked = await request(of: text)
            XCTAssertNil(asked, name)
            allow()
            XCTAssertTrue(model.canDeleteFromOutline(ofDocument: env.docA), "\(name)解除")
            // 问着的时候变成这样，按钮不再管用
            asked = await request(of: text)
            let pending = try XCTUnwrap(asked, "\(name)解除")
            block()
            model.confirmDeleteFromOutline(pending)
            XCTAssertEqual(session.currentText, text, name)
            allow()
            model.withdrawStaleDialogs()
        }
        asked = await request(of: text, in: env.docB)
        XCTAssertNil(asked, "不在当前标签页")
        XCTAssertNil(reason())

        // 菜单弹着的时候，前面多了一行
        let newer = "新加的\n" + text
        session.applyExternalBatchReplacement(newer)
        asked = await request(of: text)
        XCTAssertNil(asked, "正文换过了")
        XCTAssertEqual(reason(), "文稿刚刚更改过，请再试一次。")
        // 问着的时候又改了：自动撤下，按钮也不管用
        asked = await request(1..<4, of: newer)
        let stale = try XCTUnwrap(asked)
        session.applyExternalBatchReplacement(newer + "又一行\n")
        model.confirmDeleteFromOutline(stale)
        XCTAssertEqual(session.currentText, newer + "又一行\n")
        XCTAssertNil(model.pendingSectionDeletion)

        // 头一行的 `$$` 没配上；中间一节没了，它就和「字 $$」配上，「二」成了公式里的字
        let formula = "$$ 甲\n# 一\n$$ 后\n# 二\n字 $$\n# 三\n"
        session.applyExternalBatchReplacement(formula)
        let deleted = await model.deleteInOutline("一", in: env.docA)
        XCTAssertFalse(deleted)
        XCTAssertEqual(session.currentText, formula)
        XCTAssertEqual(reason(), "无法确定此章节的范围，请在正文中删除。")

        session.applyExternalBatchReplacement(text)
        let ordinary = await model.deleteInOutline("甲", in: env.docA)
        XCTAssertTrue(ordinary)
        XCTAssertEqual(session.currentText, "# 乙\n二\n")
        session.detach(.deletedRemotely)
        XCTAssertFalse(model.canDeleteFromOutline(ofDocument: env.docA), "断开")
    }

    /// 在预览里点待办的方框：源码里只改那一个字，方框跟着变，网页不重画；另一个窗口跟着换，能撤销，会存盘。
    /// 正文刚改过、网页还没换上，或者不能改的，点了不动；网页换上了、能改了，照常能点。
    func testTappingATaskInThePreviewChangesTheSource() async throws {
        let env = try await makeEnvironment(), model = env.first
        let text = "第一段\n\n- [ ] 甲\n- [x] 乙\n", url = try XCTUnwrap(env.store.url(for: env.docA))
        try Data(text.utf8).write(to: url)
        model.openFile(env.docA, display: .preview)
        let session = try await loadedSession(env.docA, in: model)
        env.second.openFile(env.docA)
        let peer = try XCTUnwrap(env.second.documentSession(for: env.docA))
            .editorController(for: env.second.windowID, preferences: env.second.editorPreferences)
        let window = try host(model)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一段")

        func run(_ script: String) async throws -> String? {
            try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? String
        }
        /// 网页上的方框，勾上的写 `x`，不能点的加括号
        func waitForBoxes(_ expected: String, _ what: String, line: UInt = #line) async throws {
            var shown: String?
            for _ in 0..<150 {
                shown = try await run("""
                return [...document.querySelectorAll('#content input')].map((b) => {
                  const box = b.getAttribute('aria-label') + (b.checked ? 'x' : '');
                  return b.disabled ? `(${box})` : box;
                }).join(' ')
                """)
                if shown == expected { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("\(what)：网页上是\(shown ?? "空的")", line: line)
        }
        /// 点一下，交回点的时候网页画的是第几遍
        func tap(_ name: String) async throws -> String? {
            try await run("""
            document.querySelector('#content input[aria-label="\(name)"]').click();
            return document.documentElement.dataset.renderSerial;
            """)
        }

        try await waitForBoxes("甲 乙x", "刚打开")
        _ = try await run("document.querySelector('#content p').dataset.same = 'yes'")
        _ = try await tap("甲")
        let done = "第一段\n\n- [x] 甲\n- [x] 乙\n"
        try await waitUntil("源码跟着改") { session.currentText == done }
        try await waitForBoxes("甲x 乙x", "点了甲")
        XCTAssertEqual(peer.currentText, done, "另一个窗口")
        _ = await session.flushSaveIfNeeded()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), done, "存盘")
        _ = try await tap("乙")
        let swapped = "第一段\n\n- [x] 甲\n- [ ] 乙\n"
        try await waitUntil("接着点另一个") { session.currentText == swapped }
        try await waitForBoxes("甲x 乙", "点了乙")
        try await Task.sleep(for: .milliseconds(600))
        let kept = try await run("return document.querySelector('#content p').dataset.same ?? null")
        XCTAssertEqual(kept, "yes", "只换方框，不整页重画")

        let undo = try XCTUnwrap(session.existingEditorController(for: model.windowID)?.textView.undoManager)
        undo.undo()
        XCTAssertEqual(session.currentText, done, "撤销")
        try await waitForBoxes("甲x 乙x", "撤销以后")

        // 上面刚打了一行，预览要等一会儿才换。它的第3行是乙，此刻的第3行是甲
        let editor = try XCTUnwrap(session.existingEditorController(for: model.windowID)).textView
        let before = try await run("return document.documentElement.dataset.renderSerial")
        editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "新的一行\n")
        let tapped = try await tap("乙")
        XCTAssertEqual(tapped, before, "前提：点的时候网页还没换上")
        _ = try await waitForPreview(in: window, containing: "新的一行")
        XCTAssertEqual(session.currentText, "新的一行\n" + done, "行号对不上，不改")
        try await waitForBoxes("甲x 乙x", "没改成，方框还是原来的样子")
        // 新的一版已经发给网页，网页还没换上：扣住这一遍，点了再放
        _ = try await run("""
        const render = MDPreview.render;
        MDPreview.render = (...version) => { window.held = () => { MDPreview.render = render; render(...version); }; };
        """)
        session.applyExternalBatchReplacement("又一行\n" + session.currentText)
        var isHeld = false
        for _ in 0..<150 where !isHeld {
            isHeld = try await run("return window.held ? 'yes' : null") != nil
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(isHeld, "前提：新的一版已经发给网页")
        _ = try await tap("乙")
        try await Task.sleep(for: .milliseconds(300))
        _ = try await run("window.held()")
        _ = try await waitForPreview(in: window, containing: "又一行")
        XCTAssertEqual(session.currentText, "又一行\n新的一行\n" + done)
        _ = try await tap("乙")
        try await waitUntil("换上以后照常能点") { session.currentText == "又一行\n新的一行\n" + swapped }

        session.hasExternalConflict = true
        try await waitForBoxes("(甲x) (乙)", "有冲突，不能改")
        session.hasExternalConflict = false
        try await waitForBoxes("甲x 乙", "冲突解决了")
        // 系统重读文件的那一下
        session.backing.lockWritesPermanently()
        _ = try await tap("甲")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(session.currentText, "又一行\n新的一行\n" + swapped, "锁写以后")
        try await waitForBoxes("甲x 乙", "没改成，方框不变")
    }

    /// 点代码块右上角的拷贝按钮：系统剪贴板里是那段代码，末尾的换行不带，按钮换成勾、过两秒换回来。
    /// 文稿里用标签写的 `<pre>` 没有按钮。代码块外面套着链接的，点按钮只拷贝、不打开链接，点代码照常打开。
    func testTappingCopyInThePreviewPutsTheCodeOnThePasteboard() async throws {
        let env = try await makeEnvironment(), model = env.first
        let text = "```js\nconst a = 1;\nlet b = '中文';\n```\n\n> ```\n> 引用里的\n> ```\n\n<pre>手写的</pre>\n"
            + "\n<a href=\"乙文.md\">\n\n```\n链接里的\n```\n\n</a>\n"
        try Data(text.utf8).write(to: try XCTUnwrap(env.store.url(for: env.docA)))
        model.openFile(env.docA, display: .preview)
        _ = try await loadedSession(env.docA, in: model)
        let window = try host(model)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "手写的")
        func number(_ script: String) async throws -> Int {
            try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? Int ?? -1
        }
        func tap(_ index: Int) async throws {
            try await run("document.querySelectorAll('#content button.mdmde-copy')[\(index)].click()", in: web)
        }
        let buttons = try await number("return document.querySelectorAll('#content button').length")
        XCTAssertEqual(buttons, 3, "三个代码块各一个，手写的没有")

        UIPasteboard.general.string = ""
        try await tap(0)
        try await waitUntil("拷到了") { UIPasteboard.general.string == "const a = 1;\nlet b = '中文';" }
        let checked = try await number("return document.querySelectorAll('#content button.is-copied').length")
        XCTAssertEqual(checked, 1)
        try await tap(1)
        try await waitUntil("换一块拷") { UIPasteboard.general.string == "引用里的" }
        var left = -1
        for _ in 0..<150 where left != 0 {
            try await Task.sleep(for: .milliseconds(100))
            left = try await number("return document.querySelectorAll('#content button.is-copied').length")
        }
        XCTAssertEqual(left, 0, "勾过两秒换回来")

        let wrapped = try await number("return document.querySelectorAll('#content a .mdmde-code button').length")
        XCTAssertEqual(wrapped, 1, "前提：第三块包在链接里")
        try await tap(2)
        try await waitUntil("链接里的也拷得到") { UIPasteboard.general.string == "链接里的" }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(model.currentDocument, env.docA, "拷贝不打开外面那个链接")
        try await run("document.querySelector('#content a code').click()", in: web)
        try await waitUntil("点代码照常打开链接") { model.currentDocument == env.docB }
    }

    /// 删掉的后面有同名的：收起的还是原来那几个。
    func testDeletingKeepsTheOtherHeadingsCollapsed() async throws {
        let env = try await makeEnvironment(), model = env.first
        model.openFile(env.docA)
        let session = try XCTUnwrap(model.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        session.applyExternalBatchReplacement("## 小结\n### 甲\n## 小结\n### 乙\n")
        func tree() -> OutlineTree { OutlineTree(OutlineScanner.headings(in: session.currentText)) }
        model.setCollapsedHeadings([tree().keys[2]], inDocument: env.docA)
        let asked = await model.deleteInOutline("小结", all: true, in: env.docA)
        XCTAssertTrue(asked)
        XCTAssertEqual(model.collapsedHeadings(inDocument: env.docA), [tree().keys[0]])
    }

    /// 只看预览时从大纲删掉一节：删在上面的，预览还停在正看着的那一节，大纲也还标着它；删掉的就是正看着的，停到它下面那一节；
    /// 删在下面的一点不动。再从大纲跳转，行号和以前跳过的一样也要跳。
    func testPreviewStaysPutWhenASectionIsDeleted() async throws {
        let env = try await makeEnvironment(), model = env.first
        let sections = (1...5).map { mark in
            "# 长\(mark)\n\n" + (1...30).map { "长\(mark)第\($0)段。" }.joined(separator: "\n\n") + "\n\n"
        }
        // 一段比一屏还长，后面只剩一节
        let paragraph = String(repeating: "很长的一段，看到中间。", count: 400)
        let text = sections.joined() + "# 长段\n\n\(paragraph)\n\n# 末节\n\n末节第1段\n"
        try Data(text.utf8).write(to: try XCTUnwrap(env.store.url(for: env.docA)))
        model.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(model.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        let window = try host(model)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "末节第1段")
        _ = try await settledScrollY(web)

        func headings() -> [Heading] { OutlineScanner.headings(in: session.currentText) }
        func marked() -> String? {
            let headings = headings()
            return model.readingLine(inDocument: env.docA).flatMap { OutlineScanner.headingIndex(atLine: $0, in: headings) }.map { headings[$0].title }
        }
        /// 网页顶上正好是哪个标题。停在最顶时是第一个，它上面还空着文首的留白
        func onTop() async throws -> String? {
            _ = try await settledScrollY(web)
            return try await web.callAsyncJavaScript(
                """
                const anchor = Number(document.documentElement.dataset.scrollAnchorOffset || 0);
                const top = window.scrollY === 0 ? parseFloat(getComputedStyle(document.getElementById('content')).paddingTop) : anchor;
                return [...document.querySelectorAll('#content h1')].find((h) => Math.abs(h.getBoundingClientRect().top - top) < 3)?.textContent.trim() ?? null;
                """, arguments: [:], in: nil, contentWorld: .page
            ) as? String
        }
        func delete(_ title: String) async throws {
            let asked = await model.deleteInOutline(title, all: true, in: env.docA)
            XCTAssertTrue(asked, title)
            for _ in 0..<150 {
                let raw = try await web.callAsyncJavaScript(
                    "return document.getElementById('content').textContent.includes(m)", arguments: ["m": "\(title)第1段"], in: nil, contentWorld: .page
                )
                if raw as? Bool == false { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTFail("删掉\(title)以后预览没有重画")
        }
        func jump(to title: String) throws {
            model.jumpToHeading(line: try XCTUnwrap(headings().first { $0.title == title }).line, inDocument: env.docA)
        }

        // 看着长段中间，删掉它后面的末节
        try jump(to: "长段")
        _ = try await settledScrollY(web)
        _ = try await web.callAsyncJavaScript(
            "document.documentElement.dataset.ignoreScrollUntil = '0'; window.scrollBy(0, 900)", arguments: [:], in: nil, contentWorld: .page
        )
        let middle = try await settledScrollY(web)
        try await delete("末节")
        let after = try await settledScrollY(web)
        XCTAssertEqual(after, middle, accuracy: 1, "删在下面，不该动")

        try jump(to: "长3")
        var top = try await onTop()
        XCTAssertEqual(top, "长3")
        try await delete("长1")
        top = try await onTop()
        XCTAssertEqual(top, "长3", "删掉上面一节")
        XCTAssertEqual(marked(), "长3")
        try await delete("长3")
        top = try await onTop()
        XCTAssertEqual(top, "长4", "删掉正看着的")
        XCTAssertEqual(marked(), "长4")

        // 长4在第62行，跳过去；删掉长2以后，长5也在第62行
        try jump(to: "长4")
        try await delete("长2")
        XCTAssertEqual(marked(), "长4")
        try jump(to: "长5")
        top = try await onTop()
        XCTAssertEqual(top, "长5", "行号和上次跳的一样")
        XCTAssertEqual(marked(), "长5")

        // 网页没了，还没重新画好的时候删掉上面一节
        let coordinator = try XCTUnwrap(web.navigationDelegate as? GFMPreviewWebView.Coordinator)
        coordinator.now = { .now + .seconds(60) }
        coordinator.webViewWebContentProcessDidTerminate(web)
        let asked = await model.deleteInOutline("长4", all: true, in: env.docA)
        XCTAssertTrue(asked)
        try await waitUntil("重新画好") { model.isCurrentPageDrawn }
        top = try await onTop()
        XCTAssertEqual(top, "长5", "重新载入以后")
    }

    /// 同一个窗口里一个标签页编辑、一个标签页预览同一篇：大纲各标各的，不把预览看到的地方当成编辑区的。
    /// 选了并排时，窄屏只显示预览，宽屏显示着编辑区：跳转和大纲按同一个条件分。
    func testReadingLineKeepsEditingAndPreviewTabsApart() async throws {
        let env = try await makeEnvironment()
        let model = env.first
        model.openFile(env.docA)
        let session = try XCTUnwrap(model.documentSession(for: env.docA))
        XCTAssertNil(model.readingLine(inDocument: env.docA), "还没载入")
        try await waitUntil { session.isLoaded }
        _ = session.editorController(for: model.windowID, preferences: model.editorPreferences)
        XCTAssertEqual(model.readingLine(inDocument: env.docA), 0)
        XCTAssertNil(model.readingLine(inDocument: env.docB), "不在当前标签页")

        let editingTab = model.selectedID
        model.showPreview(.newTab, allowsSplit: false)
        XCTAssertNotEqual(model.selectedID, editingTab)
        model.jumpToHeading(line: 120, inDocument: env.docA)
        XCTAssertEqual(model.readingLine(inDocument: env.docA), 120)
        model.selectTab(editingTab, animated: false)
        XCTAssertEqual(model.readingLine(inDocument: env.docA), 0, "编辑的那一页没动过")

        model.tabs[try XCTUnwrap(model.tabs.firstIndex { $0.id == editingTab })].display = .split
        model.usesSidebarLayout = true
        XCTAssertEqual(model.readingLine(inDocument: env.docA), 0, "宽屏并排，看编辑区")
        model.usesSidebarLayout = false
        XCTAssertEqual(model.readingLine(inDocument: env.docA), 120, "窄屏排不下并排，看预览")
        model.jumpToHeading(line: 60, inDocument: env.docA)
        XCTAssertEqual(model.readingLine(inDocument: env.docA), 60)
    }

    /// 外部改名、跨目录移动（R6）：旧标签页停在原页并断开为「已移走」，预览仍显示旧文不崩溃、不自动跟随；
    /// 用户轻点「打开新位置」后，以新会话打开新路径并按新目录重建预览一次（`<base href>` 指向新目录）。
    func testExternalRenameAndMoveKeepPreviewReadingPosition() async throws {
        let env = try await makeEnvironment()
        env.first.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(env.first.documentSession(for: env.docA))
        let oldTabID = env.first.selectedID
        try await waitUntil { session.isLoaded }
        let window = try host(env.first)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "甲文第1段")
        _ = try await settledScrollY(web)

        // 挪进子文件夹并改名：旧标签页断开保持原内容，不自动迁到新路径
        let originalURL = try XCTUnwrap(env.store.url(for: env.docA))
        let archive = originalURL.deletingLastPathComponent().appending(path: "归档", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        await env.store.rescanAllWorkspacesAsync()
        let movedURL = archive.appending(path: "甲文改名.md")
        try await coordinatedMove(originalURL, to: movedURL)
        try await waitUntil { session.isDetached }
        await env.store.rescanAllWorkspacesAsync()

        XCTAssertEqual(session.detachment, .deletedRemotely)
        XCTAssertEqual(env.first.currentDocument, env.docA, "R6下旧标签页不自动跟随外部移动")
        XCTAssertTrue(env.first.documentSession(for: env.docA) === session)
        let oldBase = try await web.callAsyncJavaScript(
            "return document.querySelector('base') ? document.querySelector('base').href : ''",
            arguments: [:], in: nil, contentWorld: .page
        ) as? String
        XCTAssertFalse(try XCTUnwrap(oldBase).removingPercentEncoding?.contains("/归档/") == true)
        let newPath = try XCTUnwrap(env.first.movedLocationPath(for: session))
        XCTAssertEqual(newPath.names.suffix(2), ["归档", "甲文改名.md"])

        // 旧会话无未保留改动：轻点「打开新位置」在原标签页换为新会话，预览按新目录重建一次
        env.first.openMovedDocument(from: oldTabID, sessionID: session.id)
        try await waitUntil { env.first.currentDocument == newPath }
        let fresh = try XCTUnwrap(env.first.documentSession(for: newPath))
        XCTAssertNotEqual(fresh.id, session.id, "打开新位置创建新会话")
        try await waitUntil { fresh.isLoaded }

        var base: String?
        var afterOpen: WKWebView?
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, base?.removingPercentEncoding?.contains("/归档/") != true {
            try await Task.sleep(for: .milliseconds(100))
            afterOpen = try? await waitForPreview(in: window, containing: "甲文第1段")
            base = try? await afterOpen?.callAsyncJavaScript(
                "return document.querySelector('base') ? document.querySelector('base').href : ''",
                arguments: [:], in: nil, contentWorld: .page
            ) as? String
        }
        XCTAssertTrue(base?.removingPercentEncoding?.contains("/归档/") == true, "新会话预览基地址指向新目录：\(base ?? "nil")")
        XCTAssertNotNil(fresh.pageViews(display: .preview, windowID: env.first.windowID))
    }

    /// 修复重构计划 2B：预览的协调器按会话判断换没换文稿。同一个会话换了路径写法（大小写、Unicode规范化）只跟上新路径，
    /// 不清阅读位置、不当成新文稿重排，网页没了几次也接着数；换成别的会话才算换了文稿。
    /// 旧实现按路径判断，改名就当成换了文稿（白盒用例：接口跟着改了，没法原样跑在旧实现上）。
    func testPreviewCoordinatorKeepsDocumentOnRenameOfSameSession() {
        let first = NSObject()
        let second = NSObject()
        var textReads = 0
        var startLineReads = 0
        var crashReports: [Bool] = []
        var preview = GFMPreviewWebView(
            documentIdentity: ObjectIdentifier(first),
            markdown: {
                textReads += 1
                return "甲文"
            },
            revision: 1,
            workspaceRootURL: nil,
            documentDirectoryURL: nil,
            initialLine: {
                startLineReads += 1
                return 0
            },
            remoteMedia: .blocked,
            bodyFontSize: 17,
            topContentInset: 0,
            bottomContentInset: 0,
            scrollIndicatorTopInset: 0,
            scrollIndicatorBottomInset: 0,
            usesOLEDBlack: false,
            theme: .system,
            onOpenLink: { _, _ in },
            onScrollToLine: nil
        )
        preview.onCrashLimitReached = { crashReports.append($0) }
        let coordinator = preview.makeCoordinator()
        let readsAtStart = startLineReads

        /// 网页没了一次。返回是不是停下了。
        func die() -> Bool {
            let stops = crashReports.count(where: \.self)
            coordinator.webViewWebContentProcessDidTerminate(WKWebView())
            return crashReports.count(where: \.self) > stops
        }
        XCTAssertFalse(die())
        XCTAssertTrue(die(), "接连两次")

        XCTAssertFalse(coordinator.handleDocumentSwitchIfNeeded(to: ObjectIdentifier(first)))
        XCTAssertEqual(startLineReads, readsAtStart, "没换文稿，不取起始行")
        XCTAssertTrue(die(), "没换文稿，不从头数")

        XCTAssertTrue(coordinator.handleDocumentSwitchIfNeeded(to: ObjectIdentifier(second)))
        XCTAssertFalse(die(), "换了文稿，从头数")
        XCTAssertEqual(coordinator.activeDocumentIdentity, ObjectIdentifier(second))
        XCTAssertEqual(startLineReads, readsAtStart + 1, "换了文稿，从新文稿的起始行开始")
        XCTAssertEqual(textReads, 0, "改名、换会话都还没到渲染，不取正文")
    }

    /// 预览交给 App 的是文稿里原样写的链接。长按、导航拿到的已经解析过：多出来的 `../` 没有了，`iCloud://` 变成小写，要换得回来。
    /// 斟酌自己的几种开头都点得动，大小写写错的也点得动（由 App 说明）；写在图片里的去掉。
    func testPreviewHandsOverLinksAsWritten() async throws {
        let page = PreviewPage()
        let prefixes = [WorkspaceScope.local, .iCloud, .external].map(\.prefix) + [SettingsMap.prefix]
        let links = prefixes.map { $0 + "笔 记/甲（一）.md#节" } + ["icloud://笔记/甲.md", "../日记/甲.md", "日记/甲.md", "/日记/", "https://Example.com/A", "a%23b.md"]
        page.text = links.map { "[链接](<\($0)>)" }.joined(separator: "\n\n") + "\n\n[节](#节)\n\n![图](iCloud://笔记/图.png)\n\n<svg width='40' height='20'><a href='../图里/乙.md'><text y='20'>乙</text></a></svg>\n"
        let window = try host(PreviewHost(page: page))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "链接"), coordinator = try XCTUnwrap(web.navigationDelegate as? GFMPreviewWebView.Coordinator)
        func run(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
            try await web.callAsyncJavaScript("const links = [...document.links];" + script, arguments: arguments, in: nil, contentWorld: .page)
        }
        func plain(_ link: String?) -> String? { link.map { $0.removingPercentEncoding ?? $0 } }

        let resolved = try await run("return links.map((a) => a.href)") as? [String]
        XCTAssertEqual(resolved?.count, links.count + 1)
        for (index, link) in links.enumerated() {
            for press in ["touchstart", "pointerdown"] {
                _ = try await run("document.body.dispatchEvent(new Event(press, { bubbles: true })); links[index].firstChild.parentElement.dispatchEvent(new Event(press, { bubbles: true }));", ["press": press, "index": index])
                let written = await coordinator.link(at: try XCTUnwrap(URL(string: try XCTUnwrap(resolved?[index]))))
                XCTAssertEqual(plain(written), plain(link), press)
            }
            _ = try await run("links[index].click()", ["index": index])
        }
        try await waitUntil { page.openedLinks.count == links.count }
        XCTAssertEqual(page.openedLinks.map(plain), links.map(plain))
        // 没按过、问不出是哪一个的，照头一个写着的；网页上没有的，从解析过的换回来
        _ = try await run("document.body.dispatchEvent(new Event('touchstart', { bubbles: true }))")
        let first = await coordinator.link(at: try XCTUnwrap(URL(string: "mdmde-asset://ws/%E6%97%A5%E8%AE%B0/%E7%94%B2.md")))
        XCTAssertEqual(plain(first), "../日记/甲.md")
        let missing = await coordinator.link(at: try XCTUnwrap(URL(string: "mdmde-asset://ws/b.md")))
        XCTAssertEqual(missing, "/b.md")
        let anchor = await coordinator.link(at: try XCTUnwrap(URL(string: try XCTUnwrap(resolved?.last))))
        XCTAssertEqual(plain(anchor), "#节")
        XCTAssertNil(coordinator.menu(for: anchor))
        XCTAssertNotNil(coordinator.menu(for: "iCloud://笔记/甲.md"))
        // 公式、图表里的是 SVG 的，不在 document.links 里
        let inside = try await run("return new URL(document.querySelector('#content svg a').getAttribute('href'), document.baseURI).href") as? String
        let written = await coordinator.link(at: try XCTUnwrap(URL(string: try XCTUnwrap(inside))))
        XCTAssertEqual(plain(written), "../图里/乙.md")
        let image = try await run("return document.querySelector('#content img').hasAttribute('src')") as? Bool
        XCTAssertEqual(image, false)
    }

    /// 长文开着预览，顶栏胶囊每缩一帧就换一次顶部留白：只换留白不碰正文，改了字、要重画时才取，只取一次。
    func testPreviewReadsTheTextOnlyWhenItHasToRender() async throws {
        let page = PreviewPage()
        let window = try host(PreviewHost(page: page))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一版")
        XCTAssertEqual(page.textReads, 1, "第一次画出来")

        for step in 1...12 {
            let inset = 60 - Double(step) * 4
            page.topInset = inset
            // 到了页面上再换下一次：攒在一起换，SwiftUI 只更新一轮
            var padding: Double?
            let deadline = Date().addingTimeInterval(15)
            while padding != inset, Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
                padding = try await web.callAsyncJavaScript(
                    "return parseFloat(getComputedStyle(document.getElementById('content')).paddingTop)",
                    arguments: [:], in: nil, contentWorld: .page
                ) as? Double
            }
            guard padding == inset else { return XCTFail("页面没有拿到第\(step)次的留白") }
        }
        XCTAssertEqual(page.textReads, 1, "只换了留白")

        page.write("第二版。")
        _ = try await waitForPreview(in: window, containing: "第二版")
        XCTAssertEqual(page.textReads, 2, "改了字，重画一次")
    }

    // MARK: 重画（ADR-003）

    /// 停一次笔整篇重画，开始了停不下来。画的途中又改了几次，中间几版不画，这一遍到了屏幕上再画最新的。
    func testEditsDuringARedrawAreDrawnOnceAsTheLatestText() async throws {
        let page = PreviewPage()
        let window = try host(PreviewHost(page: page))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一版")
        try await waitUntil { page.isTypeset }
        try await holdDrawing(in: web)

        page.write("第2版。")
        try await waitForHeldFrames(3, in: web)
        for version in 3...6 {
            page.write("第\(version)版。")
            try await Task.sleep(for: .milliseconds(60))
        }
        let whileBusy = try await drawnTexts(in: web)
        XCTAssertEqual(whileBusy, ["第2版。"], "还没画完，不往网页里塞新的")
        XCTAssertEqual(page.textReads, 2, "正文也不用取")
        for _ in 1...3 {
            try await releaseFrames(1, in: web)
            XCTAssertFalse(page.isTypeset, "第2版的公式和图都好了，可还有更新的一版没画，不算排好")
        }

        try await releaseFrames(in: web)
        _ = try await waitForPreview(in: window, containing: "第6版")
        try await waitUntil("排好") { page.isTypeset }
        let all = try await drawnTexts(in: web)
        XCTAssertEqual(all, ["第2版。", "第6版。"])
    }

    /// 换了文稿不等上一篇画完；上一篇收尾也不能碍着这一篇接着更新。
    func testSwitchingDocumentsDoesNotWaitForTheRedraw() async throws {
        let first = PreviewPage(), second = PreviewPage()
        second.text = "另一篇。"
        let shown = ShownPage(first)
        let window = try host(SwitchingPreviewHost(shown: shown))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一版")
        try await waitUntil { first.isTypeset }
        try await holdDrawing(in: web)
        first.write("第2版。")
        try await waitForHeldFrames(3, in: web)

        shown.page = second
        _ = try await waitForPreview(in: window, containing: "另一篇")
        try await waitForHeldFrames(6, in: web)
        second.write("另一篇改过。")
        try await releaseFrames(3, in: web)
        var texts = try await drawnTexts(in: web)
        XCTAssertEqual(texts, ["第2版。", "另一篇。"], "上一篇收尾，不能当成这一篇画完了")

        try await releaseFrames(in: web)
        _ = try await waitForPreview(in: window, containing: "另一篇改过")
        try await waitUntil("排好") { second.isTypeset }
        texts = try await drawnTexts(in: web)
        XCTAssertEqual(texts, ["第2版。", "另一篇。", "另一篇改过。"])
    }

    /// 切走又切回来：离开以前画的那一遍这时才上屏，不能算画好了，网页上还是另一篇的字。
    func testALateDrawingDoesNotCountAfterComingBack() async throws {
        let first = PreviewPage(), second = PreviewPage()
        second.text = "另一篇。"
        let shown = ShownPage(first)
        let window = try host(SwitchingPreviewHost(shown: shown))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一版")
        try await waitUntil { first.isTypeset }
        try await holdDrawing(in: web)
        first.write("第2版。")
        try await waitForHeldFrames(3, in: web)
        shown.page = second
        try await waitForHeldFrames(6, in: web)

        // 换回来的这一遍网页迟迟没画
        try await run("window.draw = MDPreview.render; MDPreview.render = () => {}", in: web)
        first.isDrawn = false
        let reads = first.textReads
        shown.page = first
        try await waitUntil("发出去") { first.textReads == reads + 1 }
        try await releaseFrames(3, in: web)
        _ = try await waitForPreview(in: window, containing: "另一篇")
        XCTAssertFalse(first.isDrawn, "上屏的是切走以前那一遍")

        try await run("MDPreview.render = draw", in: web)
        first.write("第3版。")
        try await releaseFrames(in: web)
        _ = try await waitForPreview(in: window, containing: "第3版")
        try await waitUntil("画好") { first.isDrawn && first.isTypeset }
    }

    /// 公式和图画得慢，字不等它们；画出错了，下一版照常画。
    func testSlowDiagramsAndErrorsDoNotHoldBackTheNextText() async throws {
        let page = PreviewPage()
        let window = try host(PreviewHost(page: page))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一版")
        try await waitUntil { page.isTypeset }
        try await run(
            """
            const render = MDPreview.render;
            // 要有人引用着，不然等着的会被当垃圾回收，带着错误返回，就不算一直没画完
            window.unfinished = [];
            MDPreview.render = (markdown, options) => {
              if (markdown.includes('出错')) throw new Error('画不出来');
              render(markdown, options);
              return new Promise((done) => window.unfinished.push(done));
            };
            """, in: web
        )
        for text in ["图一直没画完。", "接着改。", "这一版出错。", "改好了。"] {
            let reads = page.textReads
            page.write(text)
            try await waitUntil("画：\(text)") { page.textReads == reads + 1 }
        }
        _ = try await waitForPreview(in: window, containing: "改好了")
    }

    /// 画的途中网页没了：重新载入以后画的是最新的，之后改了照常更新。
    func testPageDyingDuringARedrawKeepsUpAfterReloading() async throws {
        let page = PreviewPage()
        let window = try host(PreviewHost(page: page))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一版")
        try await waitUntil { page.isTypeset }
        try await holdDrawing(in: web)
        page.write("第2版。")
        try await waitUntil("开始画第2版") { page.textReads == 2 }
        page.write("第3版。")

        web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
        _ = try await waitForPreview(in: window, containing: "第3版")
        page.write("第4版。")
        _ = try await waitForPreview(in: window, containing: "第4版")
    }

    /// 关掉预览时正等着字上屏：拆下来的网页不再画，等下去就永远等不到，网页视图也一直放不掉。
    func testClosingThePreviewDuringARedrawLetsThePageGo() async throws {
        let page = PreviewPage()
        let window = try host(PreviewHost(page: page))
        defer { window.isHidden = true }
        weak var closed: WKWebView?
        do {
            let web = try await waitForPreview(in: window, containing: "第一版")
            try await waitUntil { page.isTypeset }
            try await holdDrawing(in: web)
            page.write("第2版。")
            try await waitForHeldFrames(3, in: web)
            closed = web
        }
        window.rootViewController = UIViewController()
        try await waitUntil("网页视图放掉") { closed == nil }
    }

    // MARK: 网页进程没了（ADR-003）

    /// 图太多的文稿每次都画得出来，画完解码图片时才崩。画好不算过去，撑过30秒才算：接连两次就停下，
    /// 点了「重新载入」、撑过来了，都从头数。
    func testStopsReloadingAPageThatKeepsDyingAfterItDrew() async throws {
        let page = PreviewPage(), other = PreviewPage()
        let shown = ShownPage(page)
        let window = try host(SwitchingPreviewHost(shown: shown))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一版")
        try await waitUntil { page.isTypeset }
        let coordinator = try XCTUnwrap(web.navigationDelegate as? GFMPreviewWebView.Coordinator)
        var passed = Duration.zero
        coordinator.now = { .now + passed }

        /// 过了几秒，网页没了。返回有没有自动重新载入；载入了的等它画好。
        func die(after seconds: Double) async throws -> Bool {
            let page = shown.page
            passed += .seconds(seconds)
            page.isTypeset = false
            web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
            guard page.crashReports.last != true else { return false }
            try await waitUntil("重新画好") { page.isTypeset }
            return true
        }
        var reloaded = try await die(after: 60)
        XCTAssertTrue(reloaded, "头一次")
        reloaded = try await die(after: 5)
        XCTAssertFalse(reloaded, "画好才5秒又没了")
        XCTAssertFalse(page.isDrawn, "网页空了，总览的缩略图不能照着它拍")
        // 又载入的话，下一拍就会报横幅收起
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(page.crashReports.last, true, "停下以后不会自己又载入")
        comeToForeground(window.windowScene)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(page.crashReports.last, true, "切出去再回来，也等用户点")

        let reports = page.crashReports.count
        try XCTUnwrap(page.reload)()
        try await waitUntil("重新画好") { page.isTypeset }
        XCTAssertEqual(page.crashReports[reports...], [false, false], "点了「重新载入」，横幅马上收起，不等画好")
        XCTAssertTrue(page.isDrawn)
        reloaded = try await die(after: 5)
        XCTAssertTrue(reloaded, "点了「重新载入」，从头数")
        reloaded = try await die(after: 31)
        XCTAssertTrue(reloaded, "撑过来了，从头数")
        reloaded = try await die(after: 5)
        XCTAssertFalse(reloaded)

        shown.page = other
        try await waitUntil("停着的时候换一篇，照常画出来") { other.isTypeset }
        reloaded = try await die(after: 5)
        XCTAssertTrue(reloaded, "换了一篇，从头数")
        reloaded = try await die(after: 5)
        XCTAssertFalse(reloaded)

        window.rootViewController = UIViewController()
        try await waitUntil("关掉预览，横幅也收起，再打开时不会先冒出来") { other.crashReports.last == false }
    }

    /// 停下以后改「远程图片和媒体」也会重新载入，画好了横幅才收。没画好就在后台没了，横幅要留着：回到前台不自己再试，收了就只剩一片空白。
    func testBannerStaysUntilTheStoppedPageDrawsAgain() async throws {
        let page = PreviewPage()
        let window = try host(PreviewHost(page: page))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一版")
        try await waitUntil { page.isTypeset }
        let coordinator = try XCTUnwrap(web.navigationDelegate as? GFMPreviewWebView.Coordinator)
        var isInBackground = false
        coordinator.isInBackground = { isInBackground }
        func die() {
            // 进程真没了，正在载入的也就断了
            web.stopLoading()
            web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
        }
        die()
        die()
        XCTAssertEqual(page.crashReports.last, true)

        // 一开始载入就没了，画不出来
        let reports = page.crashReports.count
        page.remoteMedia = .httpsOnly
        while page.crashReports.count == reports { await Task.yield() }
        isInBackground = true
        die()
        isInBackground = false
        comeToForeground(window.windowScene)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(page.crashReports.last, true)

        page.isTypeset = false
        page.remoteMedia = .blocked
        try await waitUntil("画好") { page.isTypeset }
        XCTAssertEqual(page.crashReports.last, false)
    }

    /// 后台里的网页常被系统收走，不是文稿的问题：还在后台不载入，载入了多半又被收走，藏着的窗口还会一直载入下去；
    /// 回到前台再载入，来回多少次都不算接连。
    func testPagesTakenAwayInTheBackgroundReloadInTheForeground() async throws {
        let page = PreviewPage()
        let window = try host(PreviewHost(page: page))
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "第一版")
        try await waitUntil { page.isTypeset }
        let coordinator = try XCTUnwrap(web.navigationDelegate as? GFMPreviewWebView.Coordinator)
        var isInBackground = false
        coordinator.isInBackground = { isInBackground }
        func die() {
            page.isTypeset = false
            web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
        }

        for round in 1...3 {
            isInBackground = true
            let reports = page.crashReports.count
            die()
            XCTAssertFalse(page.isDrawn)
            // 载入的话，下一拍就会报横幅收起
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(page.crashReports.count, reports, "第\(round)次：还在后台，不载入")
            isInBackground = false
            comeToForeground(window.windowScene)
            try await waitUntil("第\(round)次回来，重新画好") { page.isTypeset }
        }
        // App 挂起以后才没了的，回到前台才知道
        for round in 1...3 {
            comeToForeground(window.windowScene)
            die()
            try await waitUntil("挂起以后没了，第\(round)次回来，重新画好") { page.isTypeset }
        }
        XCTAssertFalse(page.crashReports.contains(true))

        comeToForeground(nil)
        die()
        XCTAssertEqual(page.crashReports.last, true, "回来的是别的窗口，这一个照样算接连")
    }

    /// 远程图片按设置里那一档直接生效，不用逐篇点：默认和「仅HTTPS」都不去连http的，选「HTTPS与HTTP」马上显示，
    /// 之后打开的文稿也直接显示，改回「不加载」马上又拦下。
    /// 用本机的http服务看到底连没连：页面上不显示，不等于没有发出请求。
    func testRemoteImageFollowsTheSettingWithoutAsking() async throws {
        let server = try await PixelServer.start()
        defer { server.stop() }
        let env = try await makeEnvironment()
        // 两篇的图片地址要不一样：同一个地址第二次用的是页面里的缓存，不会再去连
        for (doc, text, image) in [(env.docA, "甲文第1段", "a.png"), (env.docB, "乙文第1段", "b.png")] {
            let markdown = "\(text)，下面是http图片。\n\n![图](http://127.0.0.1:\(server.port)/\(image))\n"
            try Data(markdown.utf8).write(to: try XCTUnwrap(env.store.url(for: doc)))
        }
        XCTAssertEqual(env.shared.remoteMedia, .blocked, "默认不加载")

        env.first.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(env.first.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        let window = try host(env.first)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "甲文第1段")
        let widthByDefault = try await loadedImageWidth(web, policy: .blocked)
        XCTAssertEqual(widthByDefault, 0)

        env.shared.remoteMedia = .httpsOnly
        let widthWithHTTPSOnly = try await loadedImageWidth(web, policy: .httpsOnly)
        XCTAssertEqual(widthWithHTTPSOnly, 0)
        XCTAssertEqual(server.requestCount, 0, "拦下的图片一次都不能去连")

        env.shared.remoteMedia = .httpsAndHTTP
        let width = try await loadedImageWidth(web, policy: .httpsAndHTTP)
        XCTAssertEqual(width, 1)
        let requestsForA = server.requestCount
        XCTAssertGreaterThan(requestsForA, 0)

        env.first.openFile(env.docB, display: .preview)
        let other = try await waitForPreview(in: window, containing: "乙文第1段")
        let widthInOther = try await loadedImageWidth(other, policy: .httpsAndHTTP)
        XCTAssertEqual(widthInOther, 1, "换一篇也直接显示")
        XCTAssertGreaterThan(server.requestCount, requestsForA)

        let requestsWhileAllowed = server.requestCount
        env.shared.remoteMedia = .blocked
        let widthAfterTurningOff = try await loadedImageWidth(other, policy: .blocked)
        XCTAssertEqual(widthAfterTurningOff, 0)
        XCTAssertEqual(server.requestCount, requestsWhileAllowed)
    }

    /// 预览的滚动条和Safari一样：页面背景黑就用白的，背景白就用黑的。设置里选深浅色、「跟随系统」时系统换深浅色，都要跟上。
    /// 等页面换好了再核对：WebKit在页面颜色变了以后会再挑一次，对透明的网页视图它总是挑黑的。
    func testScrollIndicatorContrastsWithPageBackground() async throws {
        let env = try await makeEnvironment()
        env.shared.editorPreferences.theme = .dark
        env.first.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(env.first.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        let window = try host(env.first)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "甲文第1段")
        try await assertIndicator(.white, onDark: true, in: web, "设置里选深色")

        env.shared.editorPreferences.theme = .light
        try await assertIndicator(.black, onDark: false, in: web, "设置里改选浅色")

        env.shared.editorPreferences.theme = .system
        window.overrideUserInterfaceStyle = .dark
        try await assertIndicator(.white, onDark: true, in: web, "跟随系统，系统换成深色")
        window.overrideUserInterfaceStyle = .light
        try await assertIndicator(.black, onDark: false, in: web, "跟随系统，系统换回浅色")
    }

    /// 编辑区和预览的字左边对齐、每行放得下的字一样多：来回切换时正文不往旁边挪，纯中文的段落也不重新换行。
    /// 手机上两边都离屏幕边16点；宽屏上都不超过设置里的「正文宽度」，换一档一起变。
    func testTextStaysPutBetweenEditorAndPreview() async throws {
        let env = try await makeEnvironment()
        env.first.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(env.first.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        let window = try host(env.first)
        defer { window.isHidden = true }
        window.rootViewController?.traitOverrides.horizontalSizeClass = .compact
        let web = try await waitForPreview(in: window, containing: "甲文第1段")
        let editor = try XCTUnwrap(Self.first(UITextView.self, in: window), "只看预览时编辑区也在")
        let character = ("国" as NSString).size(withAttributes: [.font: try XCTUnwrap(editor.font)]).width
        for (width, limit) in [(375, 700), (390, 700), (402, 700), (440, 700), (834, 700), (834, 600), (1194, 820), (1194, 2000), (1194, 700)] as [(CGFloat, Double)] {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 812)
            env.shared.editorPreferences.maxLineWidth = limit
            window.layoutIfNeeded()
            // 左边在哪儿只看宽度和「正文宽度」：两边都量到了才比
            let textWidth = min(Double(width) - 32, limit - 10)
            let expected = (textWidth / character).rounded(.down) * character
            var page: [Double] = []
            let deadline = Date().addingTimeInterval(5)
            while page.first != Double(width) || editor.bounds.width != width || abs((page.last ?? 0) - expected) > 1, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
                page = try await web.callAsyncJavaScript(
                    """
                    const a = document.getElementById('content'), s = getComputedStyle(a), left = parseFloat(s.paddingLeft);
                    // 右边多留的那份间距放不下字，不算（extra.css 的 --mdmde-line-end）
                    const lineEnd = parseFloat(s.fontSize) / 8;
                    return [window.innerWidth, a.getBoundingClientRect().left + left, a.clientWidth - left - parseFloat(s.paddingRight) - lineEnd];
                    """, arguments: [:], in: nil, contentWorld: .page
                ) as? [Double] ?? []
            }
            XCTAssertEqual(page.first, Double(width), "网页没换到这个宽度")
            guard page.count == 3 else { return }
            let what = "宽\(width)，正文宽度\(limit)"
            XCTAssertEqual(page[2], expected, accuracy: 1, "\(what)，预览一行的宽度")
            XCTAssertEqual(editor.textContainerInset.left + editor.textContainer.lineFragmentPadding, page[1], accuracy: 0.6, "\(what)，左边没对齐")
            let editorText = editor.textContainer.size.width - 2 * editor.textContainer.lineFragmentPadding
            XCTAssertEqual((editorText / character).rounded(.down), (page[2] / character).rounded(.down), "\(what)，每行的字数不一样")
        }
    }

    /// 停在最顶时，编辑区和预览的第一行一样高，切换时不上下挪。预览的第一行离顶栏至少16点：顶栏后面的虚化一直画着，
    /// 再近字顶就糊了（iOS 27.3 模拟器，16点起和没有虚化时一样）。开头是大标题、小标题、正文都一样。
    func testFirstLineSitsAtTheSameHeightInEditorAndPreview() async throws {
        for (text, selector, size) in [("# 大标题", "h1", 34.0), ("### 小标题", "h3", 21.25), ("正文", "p", 17)] {
            let env = try await makeEnvironment()
            try Data("\(text)开头\n\n\(longText("甲"))".utf8).write(to: try XCTUnwrap(env.store.url(for: env.docA)))
            env.first.openFile(env.docA, display: .preview)
            let session = try XCTUnwrap(env.first.documentSession(for: env.docA))
            try await waitUntil { session.isLoaded }
            let window = try host(env.first)
            defer { window.isHidden = true }
            let web = try await waitForPreview(in: window, containing: "甲文第1段")
            let editor = try XCTUnwrap(Self.first(UITextView.self, in: window), "只看预览时编辑区也在")
            _ = try await settledScrollY(web)
            // 网页里一行字的方框上下正好是字体的上沿、下沿
            let raw = try await web.callAsyncJavaScript(
                """
                const range = document.createRange(), first = document.querySelector('#content > ' + selector);
                range.selectNodeContents(first);
                return [first.getBoundingClientRect().top, range.getBoundingClientRect().bottom];
                """, arguments: ["selector": selector], in: nil, contentWorld: .page
            )
            let page = try XCTUnwrap(raw as? [Double])
            XCTAssertGreaterThanOrEqual(page[0], 16, "\(text)")
            let previewBaseline = page[1] + UIFont.systemFont(ofSize: size).descender
            let layout = try XCTUnwrap(editor.textLayoutManager)
            layout.ensureLayout(for: NSTextRange(location: layout.documentRange.location))
            let fragment = try XCTUnwrap(layout.textLayoutFragment(for: layout.documentRange.location))
            let line = try XCTUnwrap(fragment.textLineFragments.first)
            let editorBaseline = editor.textContainerInset.top + fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
            XCTAssertEqual(previewBaseline, editorBaseline, accuracy: 1.5, "\(text)")
        }
    }

    /// 「远程图片和媒体」只存本机：重开App还在，不进同步的那一份（一台设备上放宽了，别的设备不跟着放宽）。
    func testRemoteMediaSettingIsKeptLocally() throws {
        let suite = "mdmde.remoteMedia.\(UUID().uuidString)"
        let defaults = MemoryDefaults()
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root)
        let shared = SharedAppStore(store: store, defaults: defaults)
        XCTAssertEqual(shared.remoteMedia, .blocked)
        let synced = shared.makeSyncedPreferencesPayload()
        for policy in RemoteMediaPolicy.allCases.reversed() {
            shared.remoteMedia = policy
            XCTAssertEqual(shared.makeSyncedPreferencesPayload(), synced)
            XCTAssertEqual(SharedAppStore(store: store, defaults: defaults).remoteMedia, policy)
        }
    }

    /// http能不能加载还要系统放行：没有这一项，内容安全策略放行了，请求也会被App传输安全拦下。
    /// 只放开网页内容，App自己的网络请求照旧只许https。
    func testTransportSecurityExceptionCoversOnlyWebContent() throws {
        let ats = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any])
        XCTAssertEqual(ats["NSAllowsArbitraryLoadsInWebContent"] as? Bool, true)
        XCTAssertEqual(ats.count, 1, "不放开别的：\(ats)")
    }

    // MARK: - 工具

    /// 等页面换好深浅色，再多等一会儿让WebKit处理完，核对滚动条颜色。页面自己不铺底色，背景是网页视图的底色。
    private func assertIndicator(
        _ expected: UIScrollView.IndicatorStyle, onDark isDark: Bool, in web: WKWebView, _ step: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        var current: Bool?
        let deadline = Date().addingTimeInterval(10)
        while current != isDark, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            current = try? await web.callAsyncJavaScript(
                "return matchMedia('(prefers-color-scheme: dark)').matches", arguments: [:], in: nil, contentWorld: .page
            ) as? Bool
        }
        XCTAssertEqual(current, isDark, "\(step)：页面没有换过来", file: file, line: line)
        var white: CGFloat = -1
        web.scrollView.backgroundColor?.resolvedColor(with: web.traitCollection).getWhite(&white, alpha: nil)
        XCTAssertEqual(white, isDark ? 0 : 1, accuracy: 0.01, "\(step)：背景没有换过来", file: file, line: line)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(web.scrollView.indicatorStyle, expected, "\(step)：滚动条颜色不对", file: file, line: line)
    }

    /// 等外壳按这个放行范围载入完、图片有了结果，返回图片的实际宽度。没加载出来是0。
    private func loadedImageWidth(
        _ web: WKWebView, policy: RemoteMediaPolicy, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> Int {
        let query = policy == .blocked ? "" : "?\(PreviewSchemeHandler.remoteMediaQueryName)=\(policy.rawValue)"
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let raw = try? await web.callAsyncJavaScript(
                """
                const image = document.querySelector('#content img');
                return location.search === query && image && image.complete ? image.naturalWidth : -1;
                """,
                arguments: ["query": query], in: nil, contentWorld: .page
            )
            if let width = (raw as? NSNumber)?.intValue, width >= 0 { return width }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("预览没有按\(policy)载入完", file: file, line: line)
        return -1
    }

    private func makeEnvironment() async throws -> Environment {
        let (root, defaults) = makeIsolatedStorage()
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory))
        let shared = SharedAppStore(store: store, defaults: defaults)
        let first = WindowModel(shared: shared, isPrimaryWindow: false)
        let second = WindowModel(shared: shared, isPrimaryWindow: false)
        let docA = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "甲文")
        let docB = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "乙文")
        try Data(longText("甲").utf8).write(to: try XCTUnwrap(store.url(for: docA)))
        try Data(longText("乙").utf8).write(to: try XCTUnwrap(store.url(for: docB)))
        return Environment(store: store, shared: shared, first: first, second: second, docA: docA, docB: docB)
    }

    /// 300 段，每段隔一个空行：第 120 行在第 61 段。
    private func longText(_ mark: String) -> String {
        (1...300).map { "\(mark)文第\($0)段，用来把预览撑长。" }.joined(separator: "\n\n") + "\n"
    }

    private func host(_ model: WindowModel) throws -> UIWindow {
        try host(CurrentTabHost(model: model).environment(model))
    }

    private func host(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return window
    }

    private func waitForPreview(in window: UIWindow, containing marker: String) async throws -> WKWebView {
        var found: WKWebView?
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let web = Self.webView(in: window) {
                let hasMarker = try? await web.callAsyncJavaScript(
                    "const c = document.getElementById('content'); return !!(c && c.textContent.includes(m))",
                    arguments: ["m": marker], in: nil, contentWorld: .page
                ) as? Bool
                if hasMarker == true {
                    found = web
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try XCTUnwrap(found, "预览没有排出「\(marker)」")
    }

    /// 记下网页画了哪几版，并且扣住：画好的一直到不了屏幕上，直到 `releaseFrames`。
    private func holdDrawing(in web: WKWebView) async throws {
        try await run(
            """
            window.drawnTexts = [];
            const render = MDPreview.render;
            MDPreview.render = (markdown, options) => { window.drawnTexts.push(markdown); return render(markdown, options); };
            const nextFrame = window.requestAnimationFrame, hold = (callback) => window.heldFrames.push(callback);
            window.heldFrames = [];
            window.requestAnimationFrame = hold;
            window.releaseFrames = (count) => {
              window.requestAnimationFrame = nextFrame;
              window.heldFrames.splice(0, count).forEach((callback) => callback());
              if (count !== Infinity) window.requestAnimationFrame = hold;
            };
            """, in: web
        )
    }

    /// 放行最早扣住的几个。不给就全放，以后也不再扣。
    private func releaseFrames(_ count: Int? = nil, in web: WKWebView) async throws {
        try await run("releaseFrames(\(count.map(String.init) ?? "Infinity"))", in: web)
        // 放行以后还有一帧，再回到这边
        try await Task.sleep(for: .milliseconds(100))
    }

    /// 等扣住的够这么多。画一遍，等上屏的有三处：排队的、报「字换上了」的、报「公式和图也好了」的。
    private func waitForHeldFrames(_ count: Int, in web: WKWebView) async throws {
        var held = 0
        let deadline = Date().addingTimeInterval(15)
        while held < count, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
            held = try await web.callAsyncJavaScript("return heldFrames.length", arguments: [:], in: nil, contentWorld: .page) as? Int ?? 0
        }
        XCTAssertEqual(held, count)
    }

    private func drawnTexts(in web: WKWebView) async throws -> [String] {
        try await web.callAsyncJavaScript("return window.drawnTexts", arguments: [:], in: nil, contentWorld: .page) as? [String] ?? []
    }

    private func run(_ script: String, _ arguments: [String: Any] = [:], in web: WKWebView) async throws {
        _ = try await web.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
    }

    /// 系统告诉大家：这个窗口要回到前台了。
    private func comeToForeground(_ scene: UIScene?) {
        NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: scene)
    }

    /// 滚动位置连续几次读数不变才算停稳（排版、按行号滚动都是异步的）。
    private func settledScrollY(_ web: WKWebView) async throws -> Double {
        var last = -1.0
        var stableReads = 0
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(150))
            let raw = try await web.callAsyncJavaScript("return window.scrollY", arguments: [:], in: nil, contentWorld: .page)
            let y = (raw as? NSNumber)?.doubleValue ?? -1
            if abs(y - last) < 0.5 {
                stableReads += 1
                if stableReads >= 3 { return y }
            } else {
                stableReads = 0
                last = y
            }
        }
        return last
    }

    private static func webView(in view: UIView) -> WKWebView? {
        first(WKWebView.self, in: view)
    }

    private static func first<V: UIView>(_ type: V.Type, in view: UIView) -> V? {
        if let match = view as? V { return match }
        for sub in view.subviews {
            if let match = first(type, in: sub) { return match }
        }
        return nil
    }
}

/// 只显示当前标签页的文稿页：换文稿时视图身份不变，和 App 里同一个标签页导航到别的文稿一样。
private struct CurrentTabHost: View {
    let model: WindowModel

    var body: some View {
        if let path = model.currentDocument {
            DocumentTabView(
                tabID: model.selectedID,
                path: path,
                chromeTopInset: 0,
                chromeBottomInset: 0,
                scrollIndicatorBottomInset: 0,
                topSafeArea: 0,
                bottomSafeArea: 0,
                allowsSplit: false,
                onScrollChromeUpdate: { _ in }
            )
        }
    }
}

/// 一个预览要显示的东西，由用例直接换；数着正文被取了几次。
@MainActor @Observable
private final class PreviewPage {
    var topInset: CGFloat = 60
    var remoteMedia = RemoteMediaPolicy.blocked
    var revision = 1
    @ObservationIgnored var text = "第一版。"
    @ObservationIgnored private(set) var textReads = 0
    /// 预览报上来的
    @ObservationIgnored var isDrawn = false
    @ObservationIgnored var isTypeset = false
    @ObservationIgnored var crashReports: [Bool] = []
    /// 横幅上的「重新载入」
    @ObservationIgnored var reload: (() -> Void)?
    /// 点了哪些链接
    @ObservationIgnored var openedLinks: [String] = []

    func readText() -> String {
        textReads += 1
        return text
    }

    /// 改了字，停了笔。
    func write(_ text: String) {
        self.text = text
        revision += 1
    }
}

/// 预览此刻显示哪一篇：换了，视图还是同一个，和同一个标签页换文稿一样。
@MainActor @Observable
private final class ShownPage {
    var page: PreviewPage
    init(_ page: PreviewPage) { self.page = page }
}

private struct SwitchingPreviewHost: View {
    let shown: ShownPage
    var body: some View { PreviewHost(page: shown.page) }
}

private struct PreviewHost: View {
    let page: PreviewPage

    var body: some View {
        var preview = GFMPreviewWebView(
            documentIdentity: ObjectIdentifier(page),
            markdown: { page.readText() },
            revision: page.revision,
            workspaceRootURL: nil,
            documentDirectoryURL: nil,
            initialLine: { 0 },
            remoteMedia: page.remoteMedia,
            bodyFontSize: 17,
            topContentInset: page.topInset,
            bottomContentInset: 0,
            scrollIndicatorTopInset: 0,
            scrollIndicatorBottomInset: 0,
            usesOLEDBlack: false,
            theme: .system,
            onOpenLink: { link, _ in page.openedLinks.append(link) },
            onScrollToLine: nil
        )
        preview.onRendered = { document, _ in page.isDrawn = document == ObjectIdentifier(page) }
        preview.onTypeset = { page.isTypeset = $0 }
        preview.onCrashLimitReached = { page.crashReports.append($0) }
        preview.onRegisterReloadHandler = { page.reload = $0 }
        return preview
    }
}

/// 本机的http服务：问哪个地址都回一张1×1的PNG，记着被问了几次。
private final class PixelServer: @unchecked Sendable {
    private static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    private let listener: NWListener
    private let queue = DispatchQueue(label: "mdmde.tests.pixel-server")
    private let lock = NSLock()
    private var requests = 0

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var requestCount: Int { lock.withLock { requests } }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
    }

    static func start() async throws -> PixelServer {
        let server = try PixelServer()
        server.listener.newConnectionHandler = { [weak server] in server?.answer($0) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            server.listener.stateUpdateHandler = { [listener = server.listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume()
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func stop() { listener.cancel() }

    private func answer(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, _ in
            guard let self, let data, !data.isEmpty else { return connection.cancel() }
            lock.withLock { requests += 1 }
            let head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(Self.png.count)\r\n"
                + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + Self.png, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
