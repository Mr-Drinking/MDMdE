// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 同步富文本 HTML 生成器（ADR-007）：
// 专供编辑器「默认复制富文本」与「导出富文本」使用，纯 Swift 同步执行（无需拉起 WKWebView）：
//   · 照 BlockParser 切成的块、InlineParser 认的强调写，和编辑器、预览一样；
//   · 输出不依赖外部 CSS 的干净语义 HTML（适合直接粘贴进系统备忘录、邮件、Pages、微信等）；
//   · 不输出 KaTeX 双重 DOM（.katex-mathml + .katex-html），避免公式粘贴到外部 App 后重复和版面炸裂；
//   · 中文保留 font-synthesis-style: none（ADR-013），且不写死深色模式浅色文字。

import Foundation

public enum RichTextHTMLRenderer {

    /// 将任意 Markdown 片段同步转换为可直接写入 `public.html` 剪贴板的完整 HTML 文档。
    public static func renderDocument(_ markdown: String) -> String {
        let body = renderBodyFragment(markdown)
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
        body { font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; font-size: 16px; line-height: 1.6; font-synthesis-style: none; }
        h1, h2, h3, h4, h5, h6 { font-weight: 600; margin: 1em 0 0.5em; }
        p { margin: 0.5em 0; }
        blockquote { margin: 0.6em 0; padding: 0.1em 0.9em; border-left: 3px solid #d0d7de; color: #57606a; }
        code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; background: #f3f4f6; padding: 0.12em 0.35em; border-radius: 4px; font-size: 0.92em; }
        pre { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; background: #f3f4f6; padding: 10px 12px; border-radius: 6px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        table { border-collapse: collapse; margin: 0.8em 0; }
        th, td { border: 1px solid #d0d7de; padding: 6px 10px; }
        th:not([align]), td:not([align]) { text-align: left; }
        th { background: #f6f8fa; font-weight: 600; }
        ul, ol { padding-left: 1.5em; margin: 0.5em 0; }
        hr { border: none; border-top: 1px solid #d0d7de; margin: 1em 0; }
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    /// 仅渲染 `<body>` 内部 HTML 片段，便于单元测试直接校验结构。
    public static func renderBodyFragment(_ markdown: String) -> String {
        let source = Source(markdown), blocks = source.document.blocks
        // 一行里的几个字：不套段落，在备忘录里粘贴行内选区不会强行多出一个换行
        if blocks.count == 1, source.document.lineStarts.count == 1, blocks[0].kind == .paragraph || blocks[0].kind == .html {
            return source.inline(blocks[0])
        }
        return source.render(blocks.indices).joined(separator: "\n")
    }

    /// 切好块的一篇文稿。
    private struct Source {
        let units: [UInt16]
        let document: BlockDocument

        init(_ markdown: String) {
            units = markdown.utf16Units
            document = BlockDocument(units: units)
        }

        /// 这一块的字，一行一个。
        private func lines(of block: Block) -> [String] {
            document.pieces[block.pieces].map { String(repeating: " ", count: $0.padding) + String(decoding: units[$0.start..<$0.end], as: UTF16.self) }
        }

        /// 这一块里的字，换行写成 `<br>`。
        func inline(_ block: Block) -> String {
            inline(lines(of: block), syntax: block.kind == .html ? .html : block.kind == .reference ? .addresses : .markdown)
        }

        private func inline(_ lines: [String], syntax: InlineParser.Syntax = .markdown) -> String {
            let text = lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"), units = text.utf16Units
            let spans = InlineParser.spans(in: units, pieces: CollectionOfOne(Piece(start: 0, end: units.count)), syntax: syntax)
            return renderSlice(ns: text as NSString, range: NSRange(location: 0, length: units.count), spans: spans).replacingOccurrences(of: "\n", with: "<br>")
        }

        /// 并排的几块，一块一段 HTML。
        func render(_ range: Range<Int>) -> [String] {
            var html: [String] = [], index = range.lowerBound
            while index < range.upperBound {
                // 后面层数更大的都在这一块里面
                let block = document.blocks[index]
                let end = (index + 1..<range.upperBound).first { document.blocks[$0].level <= block.level } ?? range.upperBound
                html.append(render(block, contents: index + 1..<end))
                index = end
            }
            return html.filter { !$0.isEmpty }
        }

        private func render(_ block: Block, contents: Range<Int>) -> String {
            switch block.kind {
            case .paragraph, .html, .reference:
                return "<p>\(inline(block))</p>"
            case .heading(let level), .underlinedHeading(let level):
                return "<h\(level)>\(inline(block))</h\(level)>"
            case .hr:
                return "<hr>"
            case .frontMatter:
                return renderFrontmatter(lines(of: block))
            case .codeBlock, .fence:
                return "<pre><code>\(escapeHTML(lines(of: block).joined(separator: "\n")))</code></pre>"
            case .math:
                return "<pre><code>\(escapeHTML(lines(of: block).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))</code></pre>"
            case .blockquote:
                return "<blockquote>\(render(contents).joined(separator: "\n"))</blockquote>"
            case .footnote:
                // 开头的 `[^1]:` 照原样写在头一段前面
                let marker = document.markers(on: block.start).last { $0.kind == .footnote }
                var label = marker.map { escapeHTML(String(decoding: units[$0.start..<$0.end], as: UTF16.self)) } ?? "", rest = contents
                if let first = contents.first, document.blocks[first].kind == .paragraph {
                    label += " " + inline(document.blocks[first])
                    rest = first + 1..<contents.upperBound
                }
                return (["<p>\(label)</p>"] + render(rest)).joined(separator: "\n")
            case .bulletList:
                return "<ul>\(render(contents).joined())</ul>"
            case .orderedList(let start):
                return (start == 1 ? "<ol>" : "<ol start=\"\(start)\">") + render(contents).joined() + "</ol>"
            case .listItem:
                return "<li>\(renderItem(contents))</li>"
            case .table:
                let alignments = alignments(of: block)
                let rows = contents.map { row(document.blocks[$0], tag: $0 == contents.lowerBound ? "th" : "td", alignments) }
                return "<table><thead>\(rows[0])</thead><tbody>\(rows.dropFirst().joined())</tbody></table>"
            case .tableRow:
                return ""
            }
        }

        /// 头一段直接写在 `<li>` 里，后面的照常。
        private func renderItem(_ contents: Range<Int>) -> String {
            guard let first = contents.first, document.blocks[first].kind == .paragraph else { return render(contents).joined() }
            var lines = lines(of: document.blocks[first]), box = ""
            let words = lines[0].utf16Units
            if let checkbox = ParagraphIndex.Structure.checkbox(in: words, from: 0, to: words.count) {
                box = checkbox.isChecked ? "☑ " : "☐ "
                lines[0] = String(decoding: words[checkbox.end...], as: UTF16.self)
            }
            return box + inline(lines) + render(first + 1..<contents.upperBound).joined()
        }

        /// 每一列写的对齐，看表头下面那一行。认表格时核对过：每格都是 `:?-+:?`，格数和表头一样。
        private func alignments(of table: Block) -> [TableFormatter.Alignment] {
            let line = table.start + 1
            // 前面只可能有引用的 `>` 和缩进
            let start = document.markers(on: line).last?.end ?? document.lineStarts[line]
            return String(decoding: units[start..<document.lines[line].eMark], as: UTF16.self).split(separator: "|")
                .compactMap { TableFormatter.alignment(of: $0.trimmingCharacters(in: .whitespaces)) }
        }

        /// 写了对齐的列每一格都带 `align`，和 GitHub 一样。样式表里不能再给这些格写 `text-align`，会盖掉它。
        private func row(_ block: Block, tag: String, _ alignments: [TableFormatter.Alignment]) -> String {
            let cells = zip(lines(of: block), alignments).map { text, alignment in
                let align = alignment == .none ? "" : " align=\"\(alignment.rawValue)\""
                // 格子里的 `\|` 就是竖线
                return "<\(tag)\(align)>\(inline([text.replacingOccurrences(of: "\\|", with: "|")]))</\(tag)>"
            }
            return "<tr>\(cells.joined())</tr>"
        }
    }

    private static func renderFrontmatter(_ yamlLines: [String]) -> String {
        var rows: [String] = []
        for raw in yamlLines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            if let colon = trimmed.firstIndex(of: ":") {
                let key = escapeHTML(String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces))
                let val = escapeHTML(String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
                rows.append("<tr><th>\(key)</th><td>\(val)</td></tr>")
            }
        }
        guard !rows.isEmpty else { return "" }
        return "<table><tbody>\(rows.joined())</tbody></table>"
    }

    private static func renderSlice(ns: NSString, range: NSRange, spans: [InlineSpan]) -> String {
        guard range.length > 0 else { return "" }
        let end = NSMaxRange(range)
        // 挑出落在当前范围内且不被同层更外侧 span 包含的顶层 spans
        let inside = spans.filter {
            $0.wholeRange.location >= range.location && NSMaxRange($0.wholeRange) <= end
        }

        var topLevel: [InlineSpan] = []
        var cursor = range.location
        for span in inside {
            if span.wholeRange.location >= cursor {
                topLevel.append(span)
                cursor = NSMaxRange(span.wholeRange)
            }
        }

        var html = ""
        var pos = range.location
        for span in topLevel {
            if span.wholeRange.location > pos {
                html += plain(ns.substring(with: NSRange(location: pos, length: span.wholeRange.location - pos)))
            }
            let innerSpans = inside.filter {
                $0.wholeRange.location >= span.contentRange.location
                    && NSMaxRange($0.wholeRange) <= NSMaxRange(span.contentRange)
                    && $0 != span
            }
            switch span.kind {
            case .escape, .angledCode:
                html += escapeHTML(ns.substring(with: span.contentRange))
            case .codeSpan, .mathSpan:
                html += "<code>\(escapeHTML(ns.substring(with: span.contentRange)))</code>"
            case .strong, .htmlStrong:
                html += "<strong>\(renderSlice(ns: ns, range: span.contentRange, spans: innerSpans))</strong>"
            case .emphasis, .htmlEmphasis:
                html += "<em>\(renderSlice(ns: ns, range: span.contentRange, spans: innerSpans))</em>"
            case .strikethrough, .htmlStrikethrough:
                html += "<del>\(renderSlice(ns: ns, range: span.contentRange, spans: innerSpans))</del>"
            case .htmlCode:
                html += "<code>\(renderSlice(ns: ns, range: span.contentRange, spans: innerSpans))</code>"
            case .htmlInsert:
                html += "<ins>\(renderSlice(ns: ns, range: span.contentRange, spans: innerSpans))</ins>"
            case .htmlKeyboard:
                html += "<kbd>\(renderSlice(ns: ns, range: span.contentRange, spans: innerSpans))</kbd>"
            case .htmlTag:
                // 保留安全的常见行内排版标签（br/sub/sup），其余转义防注入
                let rawTag = ns.substring(with: span.wholeRange)
                let low = rawTag.lowercased()
                if low == "<br>" || low == "<br/>" || low == "<br />"
                    || low == "<sub>" || low == "</sub>"
                    || low == "<sup>" || low == "</sup>"
                {
                    html += rawTag
                } else {
                    html += escapeHTML(rawTag)
                }
            case .link(let url, let isImage):
                let label = renderSlice(ns: ns, range: span.contentRange, spans: innerSpans)
                if isImage {
                    let alt = escapeHTML(LinkAddress.unescaped(ns.substring(with: span.contentRange)))
                    html += alt.isEmpty ? "[图片]" : "[图片：\(alt)]"
                } else if isSafeHref(url) {
                    html += "<a href=\"\(escapeHTML(url))\">\(label)</a>"
                } else {
                    html += label
                }
            case .autolink(let url):
                let label = escapeHTML(ns.substring(with: span.contentRange))
                if isSafeHref(url) {
                    html += "<a href=\"\(escapeHTML(url))\">\(label)</a>"
                } else {
                    html += label
                }
            }
            pos = NSMaxRange(span.wholeRange)
        }
        if pos < end {
            html += plain(ns.substring(with: NSRange(location: pos, length: end - pos)))
        }
        return html
    }

    /// 链接地址能不能写进 `href`。不是私有的：带控制符的地址经过 `InlineParser` 多半不成链接，整套渲染测不全这道检查，单测直接调用它。
    static func isSafeHref(_ url: String) -> Bool {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        // 拒绝任何 ASCII 控制字符（含 \t、\n、\r、C0 与 DEL），防止 WHATWG URL 解析剥离后绕过协议检查
        for scalar in trimmed.unicodeScalars {
            if scalar.value <= 0x1F || scalar.value == 0x7F {
                return false
            }
        }
        // 相对链接与页内锚点放行；带协议头的仅放行严格白名单
        if let colonIdx = trimmed.firstIndex(of: ":") {
            let prefix = trimmed[..<colonIdx]
            let isRelativeBeforeColon = prefix.contains("/") || prefix.contains("?") || prefix.contains("#")
            if !isRelativeBeforeColon {
                let scheme = prefix.lowercased()
                return scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "tel"
            }
        }
        return true
    }

    /// 正文里没有标记的字：实体先解开（`&nbsp;` 是空格），再写成 HTML。
    private static func plain(_ text: String) -> String { escapeHTML(HTMLEntity.decoded(text)) }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
