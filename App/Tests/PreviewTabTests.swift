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
        XCTAssertNotNil(fresh.captureContentSnapshot(display: .preview, windowID: env.first.windowID, quality: .thumbnail))
    }

    /// 修复重构计划 2B：预览的协调器按会话判断换没换文稿。同一个会话换了路径写法（大小写、Unicode规范化）只跟上新路径，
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
