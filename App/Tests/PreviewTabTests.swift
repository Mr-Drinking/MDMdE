// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import MDMdE

/// 修复重构计划 2B：文稿页的预览按会话认文稿，不按逻辑路径。
///   · 同一个标签页换到另一篇已经载入的文稿（它在别的窗口开着）：预览第一帧就按新文稿的行号排，不沿用上一篇的；
///   · 同一个会话在外部改名、挪到别的文件夹：不算换了文稿，不跳回开头；3E-6 第 3 件起文稿页也不闪，还是那一个网页视图。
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

    /// 外部改名、跨目录移动（「文件」App 里做的）：文稿页不闪，预览还是原来那个网页视图、页面不重新加载，
    /// 留在刚才看的地方；跨目录移动以后相对路径按新目录解析（修复重构计划 2B、3E-6 第 3 件）。
    ///
    /// 从收到移动通知到会话迁到新路径（要等重新扫描完工作区），标签页还按旧路径找会话：文稿页每次重新读，
    /// 都要按旧路径取得到同一个会话（`SessionLookupWatcher`）。改之前这一小段里取不到，文稿页闪一下、
    /// 换了一个网页视图，靠会话记下的阅读位置接上（2B 施工时量到，记为后续）。
    /// 截图、按行滚动的闭包是网页视图按会话登记的，换了路径照样用得上。
    func testExternalRenameAndMoveKeepPreviewReadingPosition() async throws {
        let env = try await makeEnvironment()
        env.first.openFile(env.docA, display: .preview)
        let session = try XCTUnwrap(env.first.documentSession(for: env.docA))
        try await waitUntil { session.isLoaded }
        let window = try host(env.first)
        defer { window.isHidden = true }
        let web = try await waitForPreview(in: window, containing: "甲文第1段")

        // 像用户那样往下翻（手指按上去时桥接脚本清掉程序滚动的「不回报」窗口，这里照做），等它把位置报上来
        _ = try await settledScrollY(web)
        _ = try await web.callAsyncJavaScript(
            "document.documentElement.dataset.ignoreScrollUntil = '0'; window.scrollTo(0, 2400); return 0",
            arguments: [:], in: nil, contentWorld: .page
        )
        try await waitUntil { (session.previewScrolledLine(for: env.first.windowID) ?? 0) > 20 }
        let before = try await settledScrollY(web)
        XCTAssertGreaterThan(before, 1500)
        // 页面里做个记号：页面重新加载过、换了网页视图，记号就没了
        _ = try await web.callAsyncJavaScript(
            "window.__keptAcrossMove = 'kept'; return 0", arguments: [:], in: nil, contentWorld: .page
        )
        let lookups = SessionLookupWatcher(env.first, session: session)

        // 「文件」App 里在同一个文件夹改名：还是这个会话、这个网页视图
        let originalURL = try XCTUnwrap(env.store.url(for: env.docA))
        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲文改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { env.first.currentDocument?.hasSuffix("/甲文改名.md") == true }
        let renamedPath = try XCTUnwrap(env.first.currentDocument)
        XCTAssertTrue(env.first.documentSession(for: renamedPath) === session, "外部改名还是同一个会话")
        await assertSamePage(web, in: window, after: "外部改名")
        let afterRename = try await waitForPreview(in: window, containing: "甲文第1段")
        let renamedY = try await settledScrollY(afterRename)
        XCTAssertEqual(renamedY, before, accuracy: 40, "外部改名不是换了文稿，预览不能跳回开头")

        // 挪到别的文件夹：相对路径的图片要按新目录解析，但留在刚才看的地方
        let archive = renamedURL.deletingLastPathComponent().appending(path: "归档", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        await env.store.rescanAllWorkspacesAsync()
        let movedURL = archive.appending(path: "甲文改名.md")
        try await coordinatedMove(renamedURL, to: movedURL)
        try await waitUntil { env.first.currentDocument?.hasSuffix("/归档/甲文改名.md") == true }
        XCTAssertTrue(env.first.documentSession(for: try XCTUnwrap(env.first.currentDocument)) === session)
        var base: String?
        var afterMove: WKWebView?
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, base?.removingPercentEncoding?.contains("/归档/") != true {
            try await Task.sleep(for: .milliseconds(100))
            afterMove = try? await waitForPreview(in: window, containing: "甲文第1段")
            base = try? await afterMove?.callAsyncJavaScript(
                "return document.querySelector('base') ? document.querySelector('base').href : ''",
                arguments: [:], in: nil, contentWorld: .page
            ) as? String
        }
        XCTAssertTrue(base?.removingPercentEncoding?.contains("/归档/") == true, "基地址跟着换到新目录：\(base ?? "nil")")
        await assertSamePage(web, in: window, after: "跨目录移动")
        let moved = try XCTUnwrap(afterMove)
        let movedY = try await settledScrollY(moved)
        XCTAssertEqual(movedY, before, accuracy: 120, "跨目录移动后预览留在刚才看的地方")

        // 两次都是：迁到新路径之前，文稿页按旧路径每次都取得到这个会话
        await lookups.finish()
        XCTAssertFalse(
            lookups.samplesBeforeMigration(from: env.docA, movedTo: renamedURL).isEmpty,
            "改名以后、迁到新路径之前文稿页重新读过（读的时机没盯上的话，下面的检查就落空了）"
        )
        XCTAssertFalse(
            lookups.samplesBeforeMigration(from: renamedPath, movedTo: movedURL).isEmpty,
            "移动以后、迁到新路径之前文稿页重新读过"
        )
        for sample in lookups.samples where sample.found !== session {
            XCTFail("文稿页按「\(sample.path ?? "nil")」没有取到这个会话（文件这时在 \(sample.fileURL.path(percentEncoded: false))）")
        }

        // 截图、按行滚动的闭包是按会话登记的，换了路径照样用得上
        XCTAssertNotNil(session.captureContentSnapshot(display: .preview, windowID: env.first.windowID, quality: .thumbnail))
        session.scrollPreview(toLine: 0, windowID: env.first.windowID)
        let scrolledBack = try await settledScrollY(moved)
        XCTAssertLessThan(scrolledBack, 100, "按行滚动的闭包还接在这个预览上")
    }

    /// 修复重构计划 2B：预览的协调器按会话判断换没换文稿。同一个会话换了路径（外部改名、移动）只跟上新路径，
    /// 不清阅读位置、不当成新文稿重排，也不复位熔断横幅；换成别的会话才算换了文稿。
    /// 旧实现按路径判断，改名就当成换了文稿（白盒用例：接口跟着改了，没法原样跑在旧实现上）。
    func testPreviewCoordinatorKeepsDocumentOnRenameOfSameSession() {
        let first = NSObject()
        let second = NSObject()
        var startLineReads = 0
        var crashReports: [Bool] = []
        var preview = GFMPreviewWebView(
            documentPath: "斟酌笔记/甲文.md",
            documentIdentity: ObjectIdentifier(first),
            markdown: "甲文",
            revision: 1,
            workspaceRootURL: nil,
            documentDirectoryURL: nil,
            initialLine: {
                startLineReads += 1
                return 0
            },
            allowRemoteMedia: false,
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

        XCTAssertFalse(coordinator.handleDocumentSwitchIfNeeded(to: ObjectIdentifier(first), path: "斟酌笔记/归档/甲文改名.md"))
        XCTAssertEqual(coordinator.activeDocumentPath, "斟酌笔记/归档/甲文改名.md", "闭包里的守卫按新路径比对")
        XCTAssertEqual(startLineReads, readsAtStart, "没换文稿，不取起始行")
        XCTAssertTrue(crashReports.isEmpty)

        XCTAssertTrue(coordinator.handleDocumentSwitchIfNeeded(to: ObjectIdentifier(second), path: "斟酌笔记/乙文.md"))
        XCTAssertEqual(coordinator.activeDocumentIdentity, ObjectIdentifier(second))
        XCTAssertEqual(startLineReads, readsAtStart + 1, "换了文稿，从新文稿的起始行开始")
    }

    // MARK: - 工具

    private func makeEnvironment() async throws -> Environment {
        let suite = "mdmde.previewTab.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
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

    private func host(_ model: WindowModel) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: CurrentTabHost(model: model).environment(model))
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

    /// 文稿页没有闪：窗口里还是原来那个网页视图，页面也没有重新加载过（加载完以后做的记号还在）。
    private func assertSamePage(
        _ web: WKWebView,
        in window: UIWindow,
        after step: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let current = Self.webView(in: window)
        XCTAssertTrue(current === web, "\(step)以后文稿页换了一个网页视图（闪过一下）", file: file, line: line)
        let mark = try? await current?.callAsyncJavaScript(
            "return window.__keptAcrossMove || ''", arguments: [:], in: nil, contentWorld: .page
        ) as? String
        XCTAssertEqual(mark, "kept", "\(step)以后预览页面是重新加载的", file: file, line: line)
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
        if let web = view as? WKWebView { return web }
        for sub in view.subviews {
            if let web = webView(in: sub) { return web }
        }
        return nil
    }

    /// 照「文件」App 的做法协调移动，文稿的 UIDocument 会收到 presentedItemDidMove。
    /// 要在后台线程做：主线程同步等协调时，UIDocument 让出文件要回主线程，会互相等死。
    private func coordinatedMove(_ source: URL, to destination: URL) async throws {
        try await Task.detached { try Self.moveCoordinated(source, to: destination) }.value
    }

    private nonisolated static func moveCoordinated(_ source: URL, to destination: URL) throws {
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var moveError: Error?
        coordinator.coordinate(
            writingItemAt: source, options: .forMoving,
            writingItemAt: destination, options: .forReplacing,
            error: &coordError
        ) { from, to in
            do {
                try FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
            } catch {
                moveError = error
            }
        }
        if let error = coordError ?? moveError { throw error }
    }

    private func waitUntil(
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("等待超时", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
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
