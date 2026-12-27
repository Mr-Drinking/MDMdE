// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 写作工具排除范围模块（ADR-008 / ADR-012）：
// 把围栏代码块、YAML 头、行内代码与公式、链接网址排除在 Apple 写作工具改写和校对范围之外。

import MarkdownCore
import UIKit

final class WritingToolsModule: EditorModule {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule

    init(textView: EditorTextView, structure: DocumentStructureModule) {
        self.textView = textView
        self.structure = structure
    }

    func install() {}
    func teardown() {}

    func ignoredRanges(in enclosingRange: NSRange) -> [NSValue] {
        var ranges: [NSRange] = structure.codeBlockRanges.compactMap { range in
            let overlap = NSIntersectionRange(range, enclosingRange)
            return overlap.length > 0 ? overlap : nil
        }

        // 行内代码、公式、自动链接整段排除；Markdown 链接排除 `[`/`![` 与 `](网址)` 语法标记，链接文字仍可改写
        let ns = textView.textStorage.string as NSString
        var location = max(0, enclosingRange.location)
        let end = min(ns.length, NSMaxRange(enclosingRange))
        while location < end {
            let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
            defer { location = max(NSMaxRange(paragraph), location + 1) }
            guard !structure.index.codeBlocks.isCode(at: paragraph.location) else { continue }
            let parsed = structure.parsedParagraph(text: ns.substring(with: paragraph), at: paragraph.location)
            for span in parsed.spans {
                let locals: [NSRange]
                switch span.kind {
                case .codeSpan, .mathSpan, .htmlCode, .htmlKeyboard, .autolink, .angledCode:
                    locals = [span.wholeRange]
                case .link:
                    locals = [span.openMarkerRange, span.closeMarkerRange]
                default:
                    continue
                }
                for local in locals where local.length > 0 {
                    let absolute = NSRange(location: paragraph.location + local.location, length: local.length)
                    let overlap = NSIntersectionRange(absolute, enclosingRange)
                    if overlap.length > 0 {
                        ranges.append(overlap)
                    }
                }
            }
        }
        return ranges.sorted { $0.location < $1.location }.map { NSValue(range: $0) }
    }
}
