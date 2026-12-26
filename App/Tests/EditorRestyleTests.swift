// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 改字以后，屏幕上每一段都和重新打开时一样，没变的段落不重新生成。
/// 哪几段该重套由 MarkdownCore 定（RestyleTests），那里假设「改到的段落文本视图自己会重新生成，别的不会」；这里在真的编辑器里核对。
@MainActor
final class EditorRestyleTests: XCTestCase {
    private static let article = """
    ---
    title: 样例
    ---
    # 标题

    一段正文，**跨着行的
    粗体**和`代码`，$x_1$ 后面还有字。

    | 价格**“一百”**元 | 乙 | 丙 |
    | --- | --- | --- |
    | **粗** | *斜 | 体* |

    > 引用**跨着
    > 行**的
    > ```swift
    > let a = 1 // ** 不是 **
    > ```
    接着写的

    9. 第九步
       ```sh
       # 注释
       ```
    10. 第十步
        - 子项

          $$
          a * b * c
          $$

    <!--
    # 藏起来的
    -->

    下划线
    ===

        缩进代码

    末段，写到这里。
    """

    /// 一个段落：从哪儿开始、现在是什么样、画在多高的地方。
    private struct Shown {
        let start: Int, paragraph: NSTextParagraph, top: CGFloat
        var text: NSAttributedString { paragraph.attributedString }
    }

    private var window: UIWindow!

    override func setUp() async throws {
        window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws { window.isHidden = true }

    /// 高到放得下整篇，每一段都排了版。
    private func open(_ text: String) -> EditorViewController {
        let editor = EditorViewController(preferences: EditorPreferences())
        window.rootViewController?.addChild(editor)
        editor.view.frame = CGRect(x: 0, y: 0, width: 390, height: 4000)
        window.rootViewController?.view.addSubview(editor.view)
        editor.loadDocumentText(text, restoreCaret: 0, restoreScrollY: nil)
        editor.view.layoutIfNeeded()
        return editor
    }

    private func shown(in editor: EditorViewController) throws -> [Shown] {
        let layout = try XCTUnwrap(editor.textView.textLayoutManager), content = try XCTUnwrap(layout.textContentManager)
        layout.ensureLayout(for: layout.documentRange)
        var found: [Shown] = []
        layout.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
            if let paragraph = fragment.textElement as? NSTextParagraph {
                let start = content.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location)
                found.append(Shown(start: start, paragraph: paragraph, top: fragment.layoutFragmentFrame.minY))
            }
            return true
        }
        return found
    }

    func testEveryParagraphLooksLikeAFreshOne() throws {
        let pieces = ["```", "```\n", "$$", "$$\n", "**", "*", "`", "> ", "- ", "    ", "# ", "|", "\n", "\n\n", "<!--", "-->", "---\n", "===", "字", "字", "字，"]
        let live = open(Self.article), fresh = open(Self.article), view = live.textView
        defer { for editor in [live, fresh] { editor.teardown(); editor.view.removeFromSuperview(); editor.removeFromParent() } }
        var regenerated = 0, kept = 0
        for seed in UInt64(1)...6 {
            var random = SplitMix(state: seed), log: [String] = []
            live.loadDocumentText(Self.article, restoreCaret: 0, restoreScrollY: nil)
            var before = try shown(in: live)
            for step in 0..<40 {
                let length = view.textStorage.length, start = Int.random(in: 0...length, using: &random)
                let removed = Bool.random(using: &random) ? 0 : Int.random(in: 0...min(4, length - start), using: &random), new = pieces.randomElement(using: &random)!
                log.append("{\(start), \(removed)} → \(new.debugDescription)")
                let from = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: start)), to = try XCTUnwrap(view.position(from: from, offset: removed))
                view.replace(try XCTUnwrap(view.textRange(from: from, to: to)), withText: new)
                live.flushPendingTextChange()
                fresh.loadDocumentText(view.text, restoreCaret: 0, restoreScrollY: nil)
                let after = try shown(in: live), expected = try shown(in: fresh)
                let place = "种子 \(seed) 第 \(step) 步：\(log.suffix(3))"
                XCTAssertEqual(after.map(\.start), expected.map(\.start), place)
                for (one, other) in zip(after, expected) where !one.text.isEqual(to: other.text) {
                    return XCTFail("\(place)，样式过期了：\(one.text.string.debugDescription)\n有 \(one.text)\n应为 \(other.text)\n全文 \(view.text.debugDescription)")
                }
                // 没改到、也没变样的，还是原来那一个；挨着改动的那几段文本视图可能顺带重新生成，不算
                let shift = new.utf16.count - removed, old = Dictionary(uniqueKeysWithValues: before.map { ($0.start, $0) })
                for (index, one) in after.enumerated() {
                    let isAbove = index + 1 < after.count && after[index + 1].start < start, isBelow = one.start > start + new.utf16.count
                    guard isAbove || isBelow, let previous = old[isAbove ? one.start : one.start - shift], previous.text.isEqual(to: one.text) else { continue }
                    if previous.paragraph === one.paragraph { kept += 1 } else { regenerated += 1 }
                    if isAbove, zip(before, after).prefix(index + 1).allSatisfy({ $0.text.isEqual(to: $1.text) }) { XCTAssertEqual(previous.top, one.top, accuracy: 0.5, "\(place)，上面的正文挪了") }
                }
                before = after
            }
        }
        // 太散的并成一截时会带上几段没变的（`ParagraphIndex.takeRestyleRanges`），这一篇短，不会碰到
        XCTAssertGreaterThan(kept, 1000)
        XCTAssertLessThan(regenerated, kept / 50, "没变的段落也重新生成了 \(regenerated) 次，留着的 \(kept) 次")
    }
}
