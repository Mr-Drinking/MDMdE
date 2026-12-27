// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import CoreText
import UIKit
import WebKit
import XCTest
@testable import MDMdE

/// 预览的中西文间距是自己加的（`Web/Preview/src/autospace.mjs`），照的是编辑区，也就是系统的排法。系统的规则没有文档，是量来的，
/// 前两条核对它现在还是那样；不对了就重跑 `scripts/gen-autospace-table.mjs`。最后一条核对预览真的和编辑区一样宽。
@MainActor
final class AutospaceTests: SwipeTestCase {
    private static let preview = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Web/Preview").standardizedFileURL

    /// 每一句，和一共该加多少（千分之几的字号）。
    private func sentences() throws -> [(text: String, gap: CGFloat)] {
        let file = try Data(contentsOf: Self.preview.appending(path: "test/autospace.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: file) as? [[Any]]).map { row in
            (try XCTUnwrap(row[0] as? String), try XCTUnwrap(row[1] as? [[Int]]).reduce(0) { $0 + CGFloat($1[1]) })
        }
    }

    /// 系统加了多少：标成中文比标成英文宽出来的，标成英文时它不加。
    private func gap(_ text: String) -> CGFloat {
        let widths = ["zh-Hans", "en"].map { language in
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 100), NSAttributedString.Key(kCTLanguageAttributeName as String): language,
            ]
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), nil, nil, nil)
        }
        return (widths[0] - widths[1]) * 10
    }

    func testTheSystemStillSpacesTheseSentencesThisWay() throws {
        for (text, expected) in try sentences() { XCTAssertEqual(gap(text), expected, accuracy: 5, text) }
    }

    /// 规则表里每一段的两头，和紧挨着外面的那个字；再隔一段抽一个，免得表里漏了一整段。
    func testTheSystemStillSortsCharactersThisWay() throws {
        let tables = try String(contentsOf: Self.preview.appending(path: "src/autospace-table.mjs"), encoding: .utf8).split(separator: "`")
        for (table, neighbor) in [(tables[1], "A"), (tables[3], "中")] {
            var listed = IndexSet(), values = IndexSet(stride(from: 0x20, to: 0x33480, by: 37))
            for range in table.split(whereSeparator: \.isWhitespace) {
                let ends = range.split(separator: "-").compactMap { Int($0, radix: 16) }, first = ends[0], last = ends[ends.count - 1]
                listed.insert(integersIn: first...last)
                values.formUnion([first - 1, first, last, last + 1])
            }
            XCTAssertGreaterThan(listed.rangeView.count, 50)
            // 左括号在汉字后面也加，另有规则，不在表里
            for value in values where value != 0x28 {
                guard let scalar = Unicode.Scalar(value), ![.unassigned, .control, .privateUse].contains(scalar.properties.generalCategory) else { continue }
                let isSpaced = abs(gap("\(neighbor)\(scalar)") - 125) < 5
                XCTAssertEqual(isSpaced, listed.contains(value), "\(neighbor) 和 U+\(String(value, radix: 16)) \(scalar)")
            }
        }
    }

    func testThePreviewIsSpacedLikeTheEditor() async throws {
        // 带 Markdown 记号的两边显示的字不同；假名、间隔号、增补平面的汉字两边用的字体不同，「?」和 A 之间的字距也不同
        var others = CharacterSet(charactersIn: "*_~`[]<>#$|\\&^?·𠀀")
        others.insert(charactersIn: "\u{3041}"..."\u{30FF}")
        others.insert(charactersIn: "\u{FF66}"..."\u{FF9F}")
        let texts = try sentences().map(\.text).filter { !$0.isEmpty && $0.rangeOfCharacter(from: others) == nil }
        XCTAssertGreaterThan(texts.count, 60)
        let app = try await openInAWindow(.wide, texts: [texts.joined(separator: "\n\n")], displays: [.split]), win = app.win
        let editor = try XCTUnwrap(win.existingSession(for: win.currentTab)?.existingEditorController(for: win.windowID)).textView
        let web = try XCTUnwrap(first(WKWebView.self, in: app.window))
        var widths: [Double] = []
        for _ in 0..<100 where widths.count != texts.count {
            widths = try await web.callAsyncJavaScript("""
                return [...document.querySelectorAll('#content > p')].map((p) => {
                  const range = document.createRange();
                  range.selectNodeContents(p);
                  return range.getBoundingClientRect().width;
                });
                """, arguments: [:], in: nil, contentWorld: .page) as? [Double] ?? []
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(widths.count, texts.count)
        var start = editor.beginningOfDocument
        for (text, width) in zip(texts, widths) {
            let end = try XCTUnwrap(editor.position(from: start, offset: text.utf16.count))
            let range = try XCTUnwrap(editor.textRange(from: start, to: end))
            XCTAssertEqual(editor.text(in: range), text)
            XCTAssertEqual(width, editor.firstRect(for: range).width, accuracy: 0.5, text)
            start = editor.position(from: end, offset: 2) ?? end
        }
        app.close()
    }
}
