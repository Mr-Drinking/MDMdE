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
        let docA: String
        let docB: String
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
        func dieAndReload() async throws -> Double {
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
        XCTAssertTrue(newPath.hasSuffix("/归档/甲文改名.md"))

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
    /// 不清阅读位置、不当成新文稿重排，也不复位熔断横幅；换成别的会话才算换了文稿。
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

        XCTAssertFalse(coordinator.handleDocumentSwitchIfNeeded(to: ObjectIdentifier(first)))
        XCTAssertEqual(startLineReads, readsAtStart, "没换文稿，不取起始行")
        XCTAssertTrue(crashReports.isEmpty)

        XCTAssertTrue(coordinator.handleDocumentSwitchIfNeeded(to: ObjectIdentifier(second)))
        XCTAssertEqual(coordinator.activeDocumentIdentity, ObjectIdentifier(second))
        XCTAssertEqual(startLineReads, readsAtStart + 1, "换了文稿，从新文稿的起始行开始")
        XCTAssertEqual(textReads, 0, "改名、换会话都还没到渲染，不取正文")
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

        page.text = "第二版。"
        page.revision += 1
        _ = try await waitForPreview(in: window, containing: "第二版")
        XCTAssertEqual(page.textReads, 2, "改了字，重画一次")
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
    /// 按页面实际的背景核对：WebKit在页面背景变了以后会再挑一次颜色，对透明的网页视图它总是挑黑的。
    func testScrollIndicatorContrastsWithPageBackground() async throws {
        let env = try await makeEnvironment()
        env.shared.editorPreferences.theme = .dark
        env.first.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(env.first.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        let window = try host(env.first)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "甲文第1段")
        try await assertIndicator(.white, onBackground: "rgb(0, 0, 0)", in: web, "设置里选深色")

        env.shared.editorPreferences.theme = .light
        try await assertIndicator(.black, onBackground: "rgb(255, 255, 255)", in: web, "设置里改选浅色")

        env.shared.editorPreferences.theme = .system
        window.overrideUserInterfaceStyle = .dark
        try await assertIndicator(.white, onBackground: "rgb(0, 0, 0)", in: web, "跟随系统，系统换成深色")
        window.overrideUserInterfaceStyle = .light
        try await assertIndicator(.black, onBackground: "rgb(255, 255, 255)", in: web, "跟随系统，系统换回浅色")
    }

    /// 横屏时滚动条贴着屏幕边，和Safari一样，只有正文避开刘海那一侧的安全区。预览、编辑区一致；
    /// 建立时就有安全区、转屏后才有，都一样。量的是滚动条实际画在哪儿：系统可能自己再加安全区，看设置的值看不出来。
    func testScrollIndicatorsHugTheScreenEdgeBesideTheNotch() async throws {
        let env = try await makeEnvironment()
        env.first.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(env.first.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        let window = try host(env.first, sideInsets: 62)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "甲文第1段")
        let editor = try XCTUnwrap(Self.first(UITextView.self, in: window), "只看预览时编辑区也在")

        for inset in [62.0, 40] {
            window.rootViewController?.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
            var padding = 0.0
            let deadline = Date().addingTimeInterval(5)
            while abs(padding - inset - 20) > 0.5, Date() < deadline {
                // 只改安全区、窗口大小不变，SwiftUI偶尔不重新量，催它排一次（真转屏时大小会变）
                window.rootViewController?.view.setNeedsLayout()
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                let raw = try await web.callAsyncJavaScript(
                    "return parseFloat(getComputedStyle(document.getElementById('content')).paddingRight)",
                    arguments: [:], in: nil, contentWorld: .page
                )
                padding = (raw as? NSNumber)?.doubleValue ?? 0
            }
            XCTAssertEqual(padding, inset + 20, accuracy: 0.5, "预览的正文照旧避开安全区")
            XCTAssertGreaterThanOrEqual(editor.textContainerInset.right, inset, "编辑区的正文照旧避开安全区")
            for (name, view) in [("预览", web.scrollView), ("编辑区", editor)] as [(String, UIScrollView)] {
                let gap = try await indicatorGap(in: view)
                XCTAssertLessThan(gap, 10, "\(name)的滚动条要贴着屏幕边，安全区\(inset)")
            }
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

    /// 等页面背景换好，再多等一会儿让WebKit处理完背景变化，核对滚动条颜色。
    private func assertIndicator(
        _ expected: UIScrollView.IndicatorStyle, onBackground background: String, in web: WKWebView, _ step: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        var current: String?
        let deadline = Date().addingTimeInterval(10)
        while current != background, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            current = try? await web.callAsyncJavaScript(
                "return getComputedStyle(document.body).backgroundColor", arguments: [:], in: nil, contentWorld: .page
            ) as? String
        }
        XCTAssertEqual(current, background, "\(step)：页面背景没有换过来", file: file, line: line)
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
        let docA = try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "甲文")
        let docB = try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "乙文")
        try Data(longText("甲").utf8).write(to: try XCTUnwrap(store.url(for: docA)))
        try Data(longText("乙").utf8).write(to: try XCTUnwrap(store.url(for: docB)))
        return Environment(store: store, shared: shared, first: first, second: second, docA: docA, docB: docB)
    }

    /// 300 段，每段隔一个空行：第 120 行在第 61 段。
    private func longText(_ mark: String) -> String {
        (1...300).map { "\(mark)文第\($0)段，用来把预览撑长。" }.joined(separator: "\n\n") + "\n"
    }

    /// `sideInsets`：左右各多出这么宽的安全区，当作横屏的刘海。
    private func host(_ model: WindowModel, sideInsets: CGFloat = 0) throws -> UIWindow {
        try host(CurrentTabHost(model: model).environment(model), sideInsets: sideInsets)
    }

    private func host(_ view: some View, sideInsets: CGFloat = 0) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.rootViewController?.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: sideInsets, bottom: 0, right: sideInsets)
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

    /// 竖直滚动条离滚动视图右边缘多远。滚动条是滚动视图里又细又长、靠右的那个子视图。
    private func indicatorGap(in view: UIScrollView, file: StaticString = #filePath, line: UInt = #line) async throws -> CGFloat {
        var bar: CGRect?
        try await waitUntil(file: file, line: line) {
            // 滚动条过一会儿就淡出，还没找到就接着闪
            view.flashScrollIndicators()
            bar = view.subviews.map(\.frame).first { $0.width > 0 && $0.width < 12 && $0.height > 30 && $0.midX > view.bounds.midX }
            return bar != nil
        }
        return view.bounds.maxX - (try XCTUnwrap(bar, file: file, line: line)).maxX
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
                scrollIndicatorTopInset: 0,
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
    var revision = 1
    @ObservationIgnored var text = "第一版。"
    @ObservationIgnored private(set) var textReads = 0

    func readText() -> String {
        textReads += 1
        return text
    }
}

private struct PreviewHost: View {
    let page: PreviewPage

    var body: some View {
        GFMPreviewWebView(
            documentIdentity: ObjectIdentifier(page),
            markdown: { page.readText() },
            revision: page.revision,
            workspaceRootURL: nil,
            documentDirectoryURL: nil,
            initialLine: { 0 },
            remoteMedia: .blocked,
            bodyFontSize: 17,
            topContentInset: page.topInset,
            bottomContentInset: 0,
            scrollIndicatorTopInset: 0,
            scrollIndicatorBottomInset: 0,
            usesOLEDBlack: false,
            theme: .system,
            onOpenLink: { _, _ in },
            onScrollToLine: nil
        )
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
