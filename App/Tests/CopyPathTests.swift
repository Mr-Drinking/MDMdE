// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 「拷贝路径」拷了以后真的粘贴。写成什么在包里测（`FormatToggleTests.testPastingALink`），这里看的是：
/// 系统剪贴板里放得对，编辑器接上了，知道自己写的是哪一篇；别处拿到的还是原样的文字。
@MainActor
final class CopyPathTests: SwipeTestCase {
    func testCopiedPathsBecomeLinks() async throws {
        let app = try await openInAWindow(.phone, texts: ["正文"], displays: [.edit]), win = app.win
        let editor = try XCTUnwrap(win.existingSession(for: win.currentTab)?.existingEditorController(for: win.windowID)), view = editor.textView
        /// `|` 是插入点，一对 `|` 之间是选中的字。
        func paste(into marked: String, expecting expected: String, _ what: String) async throws {
            let parts = marked.components(separatedBy: "|"), text = parts.joined()
            editor.loadDocumentText(text, restoreCaret: 0)
            view.becomeFirstResponder()
            view.primarySelectedRange = NSRange(location: parts[0].utf16.count, length: parts.count > 2 ? parts[1].utf16.count : 0)
            view.paste(nil)
            let written = expected.replacingOccurrences(of: "|", with: "")
            try await waitUntil("\(what)，粘进 \(marked)，现在是 \(view.text ?? "")") { view.text == written }
            XCTAssertEqual(view.primarySelectedRange, NSRange(location: expected.components(separatedBy: "|")[0].utf16.count, length: 0), marked)
            view.undoManager?.undo()
            XCTAssertEqual(view.text, text, "一步撤销：\(marked)")
        }

        let root = app.docs[0].root, path = root.appending("我的 笔记").appending("C# (1).md")
        let full = path.address, address = "\(root.address)/我的%20笔记/C%23%20%281%29.md"
        XCTAssertEqual(win.copyPathStyle, .long, "默认拷长的")
        for (style, text) in [(CopyPathStyle.long, full), (.short, "我的 笔记/C# (1).md")] {
            win.copyPathStyle = style
            win.copyPath(of: path)
            XCTAssertEqual(UIPasteboard.general.string, text)
            for (marked, expected) in [
                ("见[甲](|)。", "见[甲](\(address)|)。"), ("见[甲](|旧.md|)。", "见[甲](\(address)|)。"), ("见|日记|。", "见[日记](\(address))|。"),
                // 图片只认所在根文件夹里的，换成相对这一篇的
                ("![图](|)", "![图](\(String(repeating: "../", count: app.docs[0].names.count - 2))我的%20笔记/C%23%20%281%29.md|)"),
                ("见|。", "见\(text)|。"), ("```\n|\n```", "```\n\(text)|\n```"),
            ] {
                try await paste(into: marked, expecting: expected, style.rawValue)
            }
        }
        // 文件夹在链接里用 `/` 收尾，文字照旧
        win.copyPathStyle = .long
        win.copyPath(of: root)
        XCTAssertEqual(UIPasteboard.general.string, root.address)
        try await paste(into: "[库](|)", expecting: "[库](\(root.address)/|)", "文件夹")
        // 设置的总是写全的，附件根文件夹里的冒号保留原样
        let rootFolder = try XCTUnwrap(win.store.workspace(at: root))
        for place in [SettingsPlace.appearance, .assetFolder(.folder(rootFolder.id))] {
            win.copyPath(of: place)
            XCTAssertEqual(UIPasteboard.general.string, win.settingsMap.path(to: place))
            try await paste(into: "[设置](|)", expecting: "[设置](\(LinkAddress.encoded(win.settingsMap.path(to: place)))|)", "设置")
        }
        // 别处来的字，长得一样也照原样
        UIPasteboard.general.string = full
        try await paste(into: "[甲](|)", expecting: "[甲](\(full)|)", "别处来的字")
    }
}
