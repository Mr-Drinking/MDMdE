// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import MDMdE

/// 外部文件夹的编号只在里面用。界面上写的、拷进剪贴板的、写进文稿的都是名字（ADR-007「路径的显示与输入」）：
/// 编号别的设备认不得，写进文稿就救不回来。
@MainActor
final class FolderNamesShownTests: SwipeTestCase {
    private struct Mounted {
        let env: FolderEnvironment, store: WorkspaceStore, shared: SharedAppStore, win: WindowModel
        /// 名字里有大写字母，好写错大小写。
        let root: WorkspacePath
        var id: String { root.names[0] }
    }

    /// 编号照正式版取随机的，除非给了一个。
    private func mount(id: UUID = UUID()) async throws -> Mounted {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/Docs", ["稿.md": "# 稿\n\n[坏](没有.md) [差](readme.md) [好](README.md)\n", "README.md": "# 说明\n"])
        try makeFolder(env, "外面/Docs/Sub", ["里.md": "# 里\n", "稿.md": "[好](../README.md)\n"])
        try makeFolder(env, "Documents/斟酌笔记", ["本机.md": "# 本机\n"])
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.documents, localDeviceName: "iPhone",
            trashItem: { try FileManager.default.removeItem(at: $0) }, securityScope: env.ledger.system,
            newFolderID: { _ in id }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, backupDirectory: env.root.appending(path: "Backups", directoryHint: .isDirectory))
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await pick(folder, in: win)
        return Mounted(env: env, store: store, shared: shared, win: win, root: try XCTUnwrap(store.externalNames.path(of: "External://Docs")))
    }

    /// 模型交给界面的、写进文稿的，一句一句对。
    func testTextsUseTheName() async throws {
        let m = try await mount(), win = m.win, doc = m.root.appending("稿.md"), inner = m.root.appending("Sub").appending("里.md")
        var texts: [String] = []
        func check(_ what: String, _ text: String?, _ expected: String, line: UInt = #line) {
            XCTAssertEqual(text, expected, what, line: line)
            texts.append(text ?? "")
        }
        /// 点一下链接，弹出来的提示框整个写着什么；不弹的是轻提示。
        func tap(_ link: String, from source: WorkspacePath) async -> String {
            win.toastMessage = nil
            win.openMarkdownLink(link, fromDocument: source, inNewTab: true)
            await win.linkLookup?.value
            defer { for dialog in win.dialogs.all { win.cancelDialog(dialog.id) } }
            guard let dialog = win.dialogs.all.first else { return win.toastMessage ?? "" }
            return ([dialog.message(in: win) ?? ""] + dialog.buttons(in: win).map(\.title)).joined(separator: "|")
        }

        win.openFile(inner)
        let page = try await loadedSession(inner, in: win)
        check("地址栏点开", win.currentEditableAddress, "External://Docs/Sub/里.md")
        check("地址栏", win.currentAddressDisplayText, "Sub/里.md")
        check("标签页第二行", win.subtitle(of: win.currentTab), "External://Docs/Sub")
        check("往上走", win.upLevelsForCurrentDocument().map(\.title).joined(separator: "|"), "Sub|Docs")
        check("附件设置", win.title(of: .assetFolder(.folder(try XCTUnwrap(m.store.workspace(at: m.root)).id))), "External:Docs")
        check("设置的路径", win.settingsMap.path(to: .assetFolder(.folder(try XCTUnwrap(m.store.workspace(at: m.root)).id))), "Settings://附件/External:Docs")

        XCTAssertEqual(win.searchFiles("docs/readme"), [m.root.appending("README.md")], "搜索按名字找")

        // 提示框
        win.requestRemoveWorkspace(at: m.root)
        check("移除", win.dialogs.all.first?.title(in: win), "从列表中移除“Docs”？")
        win.dismissFirstDialog()
        win.requestCreate(.file, in: m.root)
        check("新建", win.dialogs.all.first?.message(in: win), "在“Docs”中创建。不填名称则使用“未命名.md”。")
        win.dismissFirstDialog()
        for (link, source, expected) in [
            ("external://docs/readme.md#节", "斟酌笔记/本机.md", "链接“external://docs/readme.md#节”应为“External://Docs/README.md#节”。|打开|取消"),
            ("External://docs/", "斟酌笔记/本机.md", "链接“External://docs/”的大小写与文件夹“Docs”不一致。|打开“Docs”|取消"),
            ("External://docs/稿.md", "斟酌笔记/本机.md", "链接“External://docs/稿.md”的大小写与文稿“Docs/稿.md”不一致。|打开“稿.md”|取消"),
            ("../../外面.md", doc, "链接“../../外面.md”指向“Docs”文件夹外面，无法访问。|好"),
            ("没有.md", doc, "链接“没有.md”指向的文稿不存在或已被移动。|新建并打开|取消"),
            ("readme.md", doc, "链接“readme.md”的大小写与文稿“README.md”不一致，在GitHub等区分大小写的环境中会失效。|打开“README.md”|取消"),
        ] as [(String, WorkspacePath, String)] { check(link, await tap(link, from: source), expected) }

        // 出错的话：正在移除又移除一次，位置变了
        try await m.shared.sessions.withClosedDocuments(at: [m.root]) {
            do { try await m.shared.sessions.withClosedDocuments(at: [m.root]) {} } catch { check("正忙", error.localizedDescription, "“Docs”正在进行另一项文件操作，请稍后再试。") }
        }
        do { try await win.prepareForTransfer(m.root, expectedURL: m.env.root) } catch { check("位置变了", error.localizedDescription, "“Docs”的位置已改变，请刷新文件列表后再试。") }

        // 找不到、移除不成的，和导入以后说放在哪了
        check("找不到", win.missingMessage(for: m.root), "找不到“Docs”，可能已被移动或删除")
        win.requestRemoveWorkspace(at: m.root)
        guard case .removeWorkspace(let removal) = win.dialogs.all.first else { return XCTFail("该问移除") }
        win.dismissFirstDialog()
        let outside = try makeFolder(m.env, "别处", ["外来.md": "# 外来\n"]).appending(path: "外来.md")
        win.toastMessage = nil
        win.openIncomingFile(outside, pickerTarget: try m.store.importDestinationSnapshot(m.root.appending("Sub")), isPicked: true)
        try await waitUntil { win.toastMessage != nil || win.pendingErrorAlert != nil }
        check("导入", win.toastMessage, "已导入到“External://Docs/Sub”，打开的是副本，原文件未更改")

        // 断链检查、补全
        win.openFile(doc)
        _ = try await loadedSession(doc, in: win)
        let local = try await loadedSession("斟酌笔记/本机.md", in: { win.openFile("斟酌笔记/本机.md"); return win }())
        local.applyExternalBatchReplacement("[夹](External://docs/) [差](External://docs/readme.md)\n")
        let report = await m.shared.linkReport(for: local)
        check("断链检查", report?.broken.map { $0.explanation(in: m.store.shown(local.logicalPath)) }.joined(separator: "|"), "大小写不一致，应为“Docs”|大小写不一致，应为“Docs/README.md”")
        for (written, expected) in [("External://", "Docs Docs/"), ("External://Docs/Sub/", "..（Docs） External://Docs/|稿.md 稿.md|里.md 里.md|外来.md 外来.md")] {
            let text = "[甲](" + written, place = try XCTUnwrap(LinkCompletion.place(in: text as NSString, caret: text.utf16.count))
            guard case .ready(let items) = m.shared.linkCompletionItems(at: place, in: local) else { return XCTFail(written) }
            check("补全\(written)", items.map { "\($0.title)\($0.source.map { "（\($0)）" } ?? "") \($0.insertion)" }.joined(separator: "|"), expected)
        }

        // 移除了、不在列表里的，也不写出编号
        check("移除以前", m.store.shown(page.logicalPath).address, "External://Docs/Sub/里.md")
        win.removeWorkspace(at: m.root)
        try await waitUntil { m.store.externalFolderNames.isEmpty }
        check("移除以后", m.store.shown(page.logicalPath).address, "External://未打开的文件夹/Sub/里.md")
        win.removeWorkspace(removal)
        try await waitUntil { win.pendingErrorAlert != nil }
        check("移除不成", win.pendingErrorAlert?.message, "“Docs”当前不可移除。")
        for text in texts { XCTAssertFalse(text.contains(m.id), text) }
    }

    /// 「拷贝路径」拷的，文字和粘进链接的地址都是名字。
    func testCopiedPathsUseTheName() async throws {
        let m = try await mount()
        for (path, long, short, address) in [
            (m.root, "External://Docs", "Docs", "External://Docs/"), (m.root.appending("稿.md"), "External://Docs/稿.md", "稿.md", "External://Docs/稿.md"),
            (m.root.appending("Sub"), "External://Docs/Sub", "Sub", "External://Docs/Sub/"),
        ] as [(WorkspacePath, String, String, String)] {
            for (style, text) in [(CopyPathStyle.long, long), (.short, short)] {
                m.win.copyPathStyle = style
                m.win.copyPath(of: path)
                XCTAssertEqual(UIPasteboard.general.string, text)
                XCTAssertEqual(CopiedPath.address, address)
            }
        }
    }

    /// 各屏都真的打开，把画面上写着的字全认一遍。用宽的布局：边栏一直在，面板装得下，视图和手机上是同一套。
    /// 不读旁白的文字：模拟器没开辅助功能时，SwiftUI不生成它们。
    func testScreensShowTheName() async throws {
        // 编号换成好认的一串字母：认出它的一截，就是露出来了
        let m = try await mount(id: XCTUnwrap(UUID(uuidString: "FACEFACE-FACE-4FAC-AFAC-FACEFACEFACE"))), win = m.win, doc = m.root.appending("稿.md")
        for path in [m.root, doc, m.root.appending("Sub")] { win.toggleFavorite(path) }
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene), window = UIWindow(windowScene: scene)
        win.windowScene = scene
        window.rootViewController = UIHostingController(rootView: WorkspaceShell().environment(win))
        resize(window, to: .wide)
        win.isSceneActive = true
        window.makeKeyAndVisible()
        defer {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        /// 认到这一屏上有了 `expected`，说明真的画出来了，再看有没有编号。弹出来的一层矮，下面的滚出来才有。
        /// `expected` 只写字母和两个字的词：长句在有的机型上总会认错一个字。
        func read(_ screen: String, expecting expected: [String], _ open: () -> Void) async throws {
            open()
            var texts: [String] = []
            for _ in 0..<20 where !expected.allSatisfy({ wanted in texts.contains { $0.contains(wanted) } }) {
                try await Task.sleep(for: .milliseconds(200))
                texts += try await Self.texts(on: window)
                if let sheet = window.rootViewController?.presentedViewController?.view { Self.scrollToEnd(in: sheet) }
            }
            for wanted in expected { XCTAssertTrue(texts.contains { $0.contains(wanted) }, "\(screen)上没有“\(wanted)”，有\(texts)") }
            for text in texts { XCTAssertFalse(text.uppercased().contains("FACE"), "\(screen)：\(text)") }
        }
        try await read("边栏", expecting: ["Docs", "Sub"]) { win.setExpanded(m.root, true) }
        try await read("地址栏的结果", expecting: ["打开", "README.md", "External://Docs"]) { win.beginAddressEditing(); win.addressQuery = "External://Docs/README.md" }
        try await read("地址栏找到文件夹", expecting: ["定位", "Docs"]) { win.addressQuery = "docs" }
        try await read("地址栏里新建", expecting: ["新建", "External://Docs"]) { win.addressQuery = "Docs/新稿" }
        win.endAddressEditing()
        XCTAssertEqual(session.existingEditorController(for: win.windowID)?.shownPath?(), "External://Docs/稿.md", "粘贴拷来的路径时，照这个写相对的")
        for (screen, sheet, expected) in [
            ("统计", .stats(doc), ["位置", "External://Docs"]),
            ("链接与引用", .links(m.root.appending("README.md"), tab: nil), ["External://Docs/Sub/"]),
            ("移动到", .movePicker(MoveRequest(paths: ["斟酌笔记/本机.md"])), ["Docs", "External://"]),
        ] as [(String, ActiveSheet, [String])] {
            try await read(screen, expecting: expected) { win.activeSheet = sheet }
            win.activeSheet = nil
            try await waitUntil { window.rootViewController?.presentedViewController == nil }
        }
        try await read("起始页", expecting: ["Docs", "External://Docs"]) { win.newTab(animated: false) }
        try await read("附件设置", expecting: ["附件", "Docs"]) { win.openSettings(at: .attachments) }
        try await read("标签页总览", expecting: ["External://Docs"]) { win.selectTab(win.tabs[0].id); win.openTabOverview() }
        win.closeTabOverview()
    }

    private static func scrollToEnd(in view: UIView) {
        if let list = view as? UIScrollView {
            list.contentOffset.y = max(list.contentOffset.y, list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
        }
        for sub in view.subviews { scrollToEnd(in: sub) }
    }

    /// 窗口里画着的字，连同弹出来的那一层，一行一条。
    private static func texts(on window: UIWindow) async throws -> [String] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        var request = RecognizeTextRequest()
        request.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
        request.usesLanguageCorrection = false
        return try await request.perform(on: XCTUnwrap(image.cgImage)).compactMap { $0.topCandidates(1).first?.string }
    }
}
