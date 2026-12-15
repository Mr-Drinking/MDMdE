// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 同步富文本 HTML 生成器（ADR-007）：
// 专供编辑器「默认复制富文本」与「导出富文本」使用，纯 Swift 同步执行（无需拉起 WKWebView）：
//   · 复用 InlineParser 与 TableFormatter 保持与编辑器/GitHub 相同的强调定界口径；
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
        th, td { border: 1px solid #d0d7de; padding: 6px 10px; text-align: left; }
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
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard !lines.isEmpty else { return "" }

        // 单行且不含块级前缀时，直接输出干净行内片段（在备忘录里粘贴行内选区不会强行多出一个换行段落）
        if lines.count == 1 {
            let parsed = InlineParser.parse(lines[0])
            if case .paragraph = parsed.blockKind {
                return renderInline(lines[0], parsed: parsed)
            }
        }

        var out: [String] = []
        var i = 0

        // 复用 CodeBlockMap 判定已闭合的 YAML Frontmatter（无缩进 `---` 且有闭合线）
        let codeMap = CodeBlockMap(text: normalized)
        if let firstEntry = codeMap.entries.first, firstEntry.kind == .frontmatter {
            let ns = normalized as NSString
            let fmBlock = ns.substring(with: firstEntry.range)
            let fmLines = fmBlock.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if fmLines.count >= 2 {
                let inner = Array(fmLines.dropFirst().dropLast(fmLines.last?.isEmpty == true ? 2 : 1))
                out.append(renderFrontmatter(inner))
                i = fmLines.count - (fmLines.last?.isEmpty == true ? 1 : 0)
            }
        }

        while i < lines.count {
            let line = lines[i]
            let indentCols = leadingIndentColumns(line)
            let trimmedLeft = line.drop(while: { $0 == " " || $0 == "\t" })
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 围栏代码块（0–3 空格缩进，反引号 info string 不能含反引号）
            if indentCols <= 3, trimmedLeft.hasPrefix("```") || trimmedLeft.hasPrefix("~~~") {
                let fenceChar = trimmedLeft.first!
                let fenceLen = trimmedLeft.prefix(while: { $0 == fenceChar }).count
                let info = trimmedLeft.dropFirst(fenceLen)
                if !(fenceChar == "`" && info.contains("`")) {
                    var codeLines: [String] = []
                    i += 1
                    while i < lines.count {
                        let cIndent = leadingIndentColumns(lines[i])
                        let cLeft = lines[i].drop(while: { $0 == " " || $0 == "\t" })
                        let cRun = cLeft.prefix(while: { $0 == fenceChar }).count
                        if cIndent <= 3, cRun >= fenceLen,
                           cLeft.dropFirst(cRun).allSatisfy({ $0 == " " || $0 == "\t" })
                        {
                            i += 1
                            break
                        }
                        codeLines.append(lines[i])
                        i += 1
                    }
                    let body = escapeHTML(codeLines.joined(separator: "\n"))
                    out.append("<pre><code>\(body)</code></pre>")
                    continue
                }
            }

            // 缩进代码块（4 空格或 Tab，不打断前序段落）
            if indentCols >= 4 {
                var codeLines: [String] = []
                while i < lines.count {
                    let cur = lines[i]
                    if cur.trimmingCharacters(in: .whitespaces).isEmpty {
                        var peek = i + 1
                        while peek < lines.count && lines[peek].trimmingCharacters(in: .whitespaces).isEmpty {
                            peek += 1
                        }
                        if peek < lines.count && leadingIndentColumns(lines[peek]) >= 4 {
                            while i < peek {
                                codeLines.append("")
                                i += 1
                            }
                            continue
                        }
                        break
                    }
                    guard leadingIndentColumns(cur) >= 4 else { break }
                    codeLines.append(stripFourIndentColumns(cur))
                    i += 1
                }
                let body = escapeHTML(codeLines.joined(separator: "\n"))
                out.append("<pre><code>\(body)</code></pre>")
                continue
            }

            // 块级公式 `$$ ... $$`
            if indentCols <= 3, trimmed == "$$" {
                var mathLines: [String] = []
                i += 1
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces) != "$$" {
                    mathLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                let expr = escapeHTML(mathLines.joined(separator: "\n"))
                out.append("<pre><code>\(expr)</code></pre>")
                continue
            }
            if trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count > 4 {
                let startIdx = trimmed.index(trimmed.startIndex, offsetBy: 2)
                let endIdx = trimmed.index(trimmed.endIndex, offsetBy: -2)
                let inner = String(trimmed[startIdx..<endIdx]).trimmingCharacters(in: .whitespaces)
                out.append("<pre><code>\(escapeHTML(inner))</code></pre>")
                i += 1
                continue
            }

            // GFM 表格
            if i + 1 < lines.count,
               let headerCells = TableFormatter.cells(of: lines[i]),
               let delimCells = TableFormatter.cells(of: lines[i + 1]),
               headerCells.count == delimCells.count,
               delimCells.allSatisfy({ TableFormatter.alignment(of: $0) != nil })
            {
                var tableHTML = "<table><thead><tr>"
                for cell in headerCells {
                    tableHTML += "<th>\(renderInline(cell))</th>"
                }
                tableHTML += "</tr></thead><tbody>"
                i += 2
                while i < lines.count, let row = TableFormatter.cells(of: lines[i]), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    tableHTML += "<tr>"
                    for col in 0..<headerCells.count {
                        let cell = col < row.count ? row[col] : ""
                        tableHTML += "<td>\(renderInline(cell))</td>"
                    }
                    tableHTML += "</tr>"
                    i += 1
                }
                tableHTML += "</tbody></table>"
                out.append(tableHTML)
                continue
            }

            let parsed = InlineParser.parse(line)
            switch parsed.blockKind {
            case .thematicBreak:
                out.append("<hr>")
                i += 1

            case .heading(let level, let markerRange, let closingRange):
                let ns = line as NSString
                let start = NSMaxRange(markerRange)
                let end = closingRange?.location ?? ns.length
                let content = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
                    .trimmingCharacters(in: .whitespaces)
                out.append("<h\(level)>\(renderInline(content))</h\(level)>")
                i += 1

            case .blockquote:
                var quoteLines: [String] = []
                while i < lines.count {
                    let p = InlineParser.parse(lines[i])
                    guard case .blockquote(_, let markerRange, _, _) = p.blockKind else { break }
                    let ns = lines[i] as NSString
                    let rest = ns.substring(from: min(ns.length, NSMaxRange(markerRange)))
                        .trimmingCharacters(in: .whitespaces)
                    quoteLines.append(rest)
                    i += 1
                }
                let inner = quoteLines.map { renderInline($0) }.joined(separator: "<br>")
                out.append("<blockquote><p>\(inner)</p></blockquote>")

            case .listItem(let markerRange, _, _):
                let nsLine = line as NSString
                let markerStr = nsLine.substring(with: markerRange)
                let isOrdered = markerStr.first?.isNumber == true
                let tag = isOrdered ? "ol" : "ul"
                var itemsHTML = "<\(tag)>"
                while i < lines.count {
                    let p = InlineParser.parse(lines[i])
                    guard case .listItem(let mRange, let boxRange, let checked) = p.blockKind else { break }
                    let ns = lines[i] as NSString
                    let m = ns.substring(with: mRange)
                    if (m.first?.isNumber == true) != isOrdered { break }
                    let start = boxRange.map(NSMaxRange) ?? NSMaxRange(mRange)
                    let content = ns.substring(from: min(ns.length, start)).trimmingCharacters(in: .whitespaces)
                    let boxPrefix: String
                    if let checked {
                        boxPrefix = checked ? "☑ " : "☐ "
                    } else {
                        boxPrefix = ""
                    }
                    itemsHTML += "<li>\(boxPrefix)\(renderInline(content))</li>"
                    i += 1
                }
                itemsHTML += "</\(tag)>"
                out.append(itemsHTML)

            case .paragraph, .codeBlock, .setextUnderline:
                var paraRawLines: [String] = []
                var setextLevel: Int?
                while i < lines.count {
                    let cur = lines[i]
                    let curIndent = leadingIndentColumns(cur)
                    let curLeft = cur.drop(while: { $0 == " " || $0 == "\t" })
                    let curTrim = cur.trimmingCharacters(in: .whitespaces)
                    if curTrim.isEmpty || (curIndent <= 3 && (curLeft.hasPrefix("```") || curLeft.hasPrefix("~~~"))) || curTrim == "$$" {
                        break
                    }
                    if !paraRawLines.isEmpty, let uLevel = InlineParser.setextUnderlineLevel(of: cur) {
                        setextLevel = uLevel
                        i += 1
                        break
                    }
                    let p = InlineParser.parse(cur)
                    if case .paragraph = p.blockKind {
                        paraRawLines.append(curTrim)
                        i += 1
                    } else {
                        break
                    }
                }
                if !paraRawLines.isEmpty {
                    let joined = paraRawLines.joined(separator: "\n")
                    let rendered = renderInline(joined).replacingOccurrences(of: "\n", with: "<br>")
                    if let level = setextLevel {
                        out.append("<h\(level)>\(rendered)</h\(level)>")
                    } else {
                        out.append("<p>\(rendered)</p>")
                    }
                } else {
                    i += 1
                }
            }
        }

        return out.joined(separator: "\n")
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

    private static func renderInline(_ text: String, parsed: ParsedParagraph? = nil) -> String {
        let structure = parsed ?? InlineParser.parse(text)
        let ns = text as NSString
        return renderSlice(ns: ns, range: NSRange(location: 0, length: ns.length), spans: structure.spans)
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
                html += escapeHTML(ns.substring(with: NSRange(location: pos, length: span.wholeRange.location - pos)))
            }
            let innerSpans = inside.filter {
                $0.wholeRange.location >= span.contentRange.location
                    && NSMaxRange($0.wholeRange) <= NSMaxRange(span.contentRange)
                    && $0 != span
            }
            switch span.kind {
            case .escape:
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
                    let alt = escapeHTML(ns.substring(with: span.contentRange))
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
            html += escapeHTML(ns.substring(with: NSRange(location: pos, length: end - pos)))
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

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func leadingIndentColumns(_ line: String) -> Int {
        var cols = 0
        for s in line.unicodeScalars {
            if s == " " { cols += 1 }
            else if s == "\t" { cols += 4 - (cols % 4) }
            else { break }
        }
        return cols
    }

    private static func stripFourIndentColumns(_ line: String) -> String {
        var cols = 0
        var idx = line.unicodeScalars.startIndex
        let end = line.unicodeScalars.endIndex
        while idx < end && cols < 4 {
            let s = line.unicodeScalars[idx]
            if s == " " {
                cols += 1
                idx = line.unicodeScalars.index(after: idx)
            } else if s == "\t" {
                cols += 4 - (cols % 4)
                idx = line.unicodeScalars.index(after: idx)
            } else {
                break
            }
        }
        return String(line.unicodeScalars[idx...])
    }
}
