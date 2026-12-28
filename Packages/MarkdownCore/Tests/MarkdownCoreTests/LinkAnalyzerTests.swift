// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 用仓库里提交的 `Web/Preview/dist/links.js` 真跑。认得的链接和预览渲染出来的一不一致，在 `Web/Preview/test/verify.mjs` 里比。
#if canImport(JavaScriptCore)
import XCTest
@testable import MarkdownCore

final class LinkAnalyzerTests: XCTestCase {
    private static let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL
    private let analyzer = LinkAnalyzer(script: repository.appending(path: "Web/Preview/dist/links.js"))

    /// 每个链接：地址、种类、源码里的原样文字、第几行（从 1 数）。
    private func links(in text: String) async throws -> [String] {
        let analysis = await analyzer.analysis(of: text)
        return try XCTUnwrap(analysis).links.map { link in
            let source = (text as NSString).substring(with: NSRange(location: link.start, length: link.length))
            return "\(link.line + 1) \(link.kind) \(link.href.removingPercentEncoding ?? link.href) \(source)"
        }
    }

    func testFindsLinksAndWhereTheyAre() async throws {
        let text = #"""
        ---
        tags: [甲, 乙]
        ---
        😀[一](a%20b.md)和[二](<a b.md>)，[转义](a\(1\).md)，[实体](a&amp;b.md)
        [跨行
        文字](c.md#节 "标题")，[引用][Ref]，[ref]，[没有定义][nope]，write[s]，[^注]

        > 引用里[换
        > 行](d.md)

        > [!NOTE]
        > 提示块[三](e.md)

        | 表 | 头 |
        | --- | --- |
        | [a\|b](f.md) | [同样](g.md) [同样](g.md) |

        - [ ] 任务[四](h.md)
          [![图](i.png)](j.md)

        <p><img src="k.png"><!-- <img src="no.png"> --></p>

        行内<a href='l.md'>五</a>，`[代码](no.md)`，$f[x](no.md)$，https://example.com/a.md

        $$
        \left[ a \right](no.md)
        $$

            [缩进代码](no.md)

        [ref]: m.md
        [没用到]: no.md

        [^注]: 脚注里[六](n.md)
        """#
        let found = try await links(in: text)
        XCTAssertEqual(found, [
            "4 link a b.md [一](a%20b.md)", "4 link a b.md [二](<a b.md>)", #"4 link a(1).md [转义](a\(1\).md)"#, "4 link a&b.md [实体](a&amp;b.md)",
            "5 link c.md#节 [跨行\n文字](c.md#节 \"标题\")", "6 link m.md [引用][Ref]", "6 link m.md [ref]",
            "8 link d.md [换\n> 行](d.md)", "12 link e.md [三](e.md)",
            #"16 link f.md [a\|b](f.md)"#, "16 link g.md [同样](g.md)", "16 link g.md [同样](g.md)",
            "18 link h.md [四](h.md)", "19 link j.md [![图](i.png)](j.md)", "19 media i.png ![图](i.png)",
            "21 media k.png <img src=\"k.png\">", "23 link l.md <a href='l.md'>", "34 link n.md [六](n.md)",
        ])
    }

    /// 标题锚点照 GitHub：表情去掉、空格不合并、同名的顺延，图片的替代文字不算。
    func testAnchors() async throws {
        let analysis = await analyzer.analysis(of: """
        # 🚀 开始
        ## Q & A
        ## Q & A
        ### ![图](a.png) `代码`、$x^2$
        # Links
        <a id="老锚点" name='old&amp;new'></a>
        """)
        let anchors = try XCTUnwrap(analysis).anchors
        XCTAssertEqual(anchors.map { "\($0.line) \($0.kind) \($0.id)" }, [
            "0 heading -开始", "1 heading q--a", "2 heading q--a-1", "3 heading -代码x2", "4 heading links", "5 id 老锚点", "5 name old&new",
        ])
    }

    /// 跳不跳得到，和预览同一张对照表：`Web/Preview/test/verify.mjs` 拿它问预览，这里拿它问 `reaches`。
    func testAnchorsMatchThePreview() async throws {
        struct Case: Decodable { let markdown: String, reaches: [String], misses: [String] }
        let table = try Data(contentsOf: Self.repository.appending(path: "Web/Preview/test/anchors.json"))
        for item in try JSONDecoder().decode([Case].self, from: table) {
            let result = await analyzer.analysis(of: item.markdown)
            let analysis = try XCTUnwrap(result)
            XCTAssertEqual(item.reaches.filter { !analysis.reaches($0) }, [], item.markdown)
            XCTAssertEqual(item.misses.filter { analysis.reaches($0) }, [], item.markdown)
        }
    }

    /// 跳到哪一行。同一个名字有几处时取写在前面的，带前缀的先找；页首、第几行不用有锚点，有同名的先去那里（同预览）。
    func testLineOfAnAnchor() async throws {
        let result = await analyzer.analysis(of: """
        <a name="设置"></a>
        <a id="设置"></a>
        # 设置
        # 设置
        <a id="user-content-设置"></a>

        <a id="Top"></a>
        <a id="user-content-install"></a>
        <a id="user-content-Install"></a>
        <a name="旧"></a>
        <a name="旧"></a>
        """)
        let analysis = try XCTUnwrap(result)
        for (fragment, line) in [
            ("设置", 2), ("%E8%AE%BE%E7%BD%AE", 2), ("设置-1", 3), ("user-content-设置", 2), ("没有", nil),
            ("", 0), ("top", 0), ("Top", 6), ("L10", 9), ("L10-L20", 9), ("L0", 0), ("L10x", nil), ("L１０", nil),
            // 照原样的先于小写的；大得离谱的行号停在文末，不溢出、不当成第 1 行
            ("Install", 8), ("install", 7), ("旧", 9), ("L9223372036854775807", Int(Int32.max)), ("L99999999999999999999", Int(Int32.max)),
        ] as [(String, Int?)] {
            XCTAssertEqual(analysis.line(of: fragment), line, fragment)
        }
    }

    /// 给人看的原文：跨行的并成一行，太长的截断，截在整个字上。
    func testSourceOfALink() async throws {
        let long = String(repeating: "👨‍👩‍👧", count: 60)
        let text = "见[跨行的\n  文字](a.md)和[\(long)](b.md)"
        let result = await analyzer.analysis(of: text)
        let links = try XCTUnwrap(result).links
        XCTAssertEqual(links[0].source(in: text as NSString), "[跨行的 文字](a.md)")
        // 引用块里下一行行首的 `>` 不是链接里的字；HTML 标签自己的收尾是
        for (quoted, shown) in [
            ("> 见[跨行的\n> 文字](a.md)", "[跨行的 文字](a.md)"), ("> > 见[跨\n> > 行](a.md)", "[跨 行](a.md)"),
            ("<div>\n<a href=\"a.md\"\n>文字</a>\n</div>", "<a href=\"a.md\" >"),
        ] {
            let result = await analyzer.analysis(of: quoted)
            XCTAssertEqual(try XCTUnwrap(result).links.map { $0.source(in: quoted as NSString) }, [shown], quoted)
        }
        let shown = links[1].source(in: text as NSString)
        XCTAssertTrue(shown.hasSuffix("👨‍👩‍👧…"), shown)
        XCTAssertLessThan((shown as NSString).length, 220)
        XCTAssertEqual(LinkAnalysis.Link(href: "a.md", kind: .link, line: 0, start: 0, length: 0).source(in: "正文"), "a.md")
        XCTAssertEqual(links[1].source(in: "短了"), "b.md", "正文对不上时给地址")
    }

    /// 没有编码的锚点从头走到尾：解析、断链检查、反向链接。
    func testRawVariationSelectorAfterTheHash() async throws {
        let text = "<p><a href=\"#\u{FE0F}-设置\">设置</a><a href=\"乙.md#\u{FE0F}-设置\">乙</a></p>\n\n## \u{2699}\u{FE0F} 设置\n"
        let result = await analyzer.analysis(of: text)
        let analysis = try XCTUnwrap(result), files: Set<WorkspacePath> = ["库/甲.md", "库/乙.md"]
        let report = await LinkCheck.report(on: analysis, of: text, at: "库/甲.md", files: files, folders: ["库"], settings: SettingsMap(), presence: { _ in [:] }, analyses: { _ in ["库/乙.md": analysis] })
        XCTAssertEqual(report, .init())
        XCTAssertEqual(Backlinks.links(to: "库/乙.md", in: analysis, at: "库/甲.md", text: text, files: files, folders: ["库"]).count, 1)
    }

    /// HTML 的元素名恰好和 JavaScript 对象自带的属性同名，也不能让整篇算不出来。
    func testElementNamesThatObjectsAlreadyHave() async throws {
        let found = try await links(in: "<constructor name=\"x\" length=\"3\"><a href=\"a.md\" constructor=\"y\">甲</a></constructor>\n\n<toString valueOf=\"z\">\n")
        XCTAssertEqual(found, ["1 link a.md <a href=\"a.md\" constructor=\"y\">"])
    }

    /// 十万字的样例：每个链接都找得到自己在哪儿。
    func testEveryLinkInALongDocumentIsLocated() async throws {
        let text = try String(contentsOf: Self.repository.appending(path: "samples/long-100k.md"), encoding: .utf8)
        let found = await analyzer.analysis(of: text)
        let links = try XCTUnwrap(found).links
        XCTAssertGreaterThan(links.count, 100)
        let lines = LineIndex(text: text)
        for link in links {
            let source = (text as NSString).substring(with: NSRange(location: link.start, length: link.length))
            XCTAssertTrue(source.contains(link.href.removingPercentEncoding ?? link.href), "\(link)：\(source)")
            XCTAssertEqual(lines.zeroBasedLine(atUTF16Offset: link.start), link.line)
        }
    }

    /// 算不出是「不知道」，不能当成没有链接。
    func testFailureIsNotEmpty() async {
        let missing = LinkAnalyzer(script: URL(filePath: "/没有/links.js"))
        let result = await missing.analysis(of: "[a](b.md)")
        XCTAssertNil(result)
        let empty = await analyzer.analysis(of: "")
        XCTAssertEqual(empty, LinkAnalysis(links: [], anchors: []))
    }

    /// 别人的文稿可以写成什么样都行：层层套着的、没有写完的，不能崩，算完还能接着用。
    func testHostileTextDoesNotBreakIt() async throws {
        let hostile = [
            String(repeating: "> ", count: 20_000) + "[a](b.md)", String(repeating: "[", count: 20_000), String(repeating: "- ", count: 5_000) + "a",
            String(repeating: "[a](", count: 5_000), "<a " + String(repeating: "b ", count: 20_000), "[a](" + String(repeating: "(", count: 20_000),
            "<div>\n" + String(repeating: "<a href=\"", count: 5_000), "a\0b[c](d.md)\u{2028}[e](f.md)",
            "外^[甲 ^[乙[a](b.md)] ^[丙[a](b.md)]]，![图^[说明[a](b.md)]](c.png)",
            // 许多个不收尾的公式、注释、`<noscript>`：每个都从头找到底的话，几万字就要好几秒，别的文稿也跟着等
            String(repeating: "\\(", count: 20_000), String(repeating: "$$a\n", count: 5_000), String(repeating: "\\[a\n", count: 5_000),
            "<div>\n" + String(repeating: "<!-- ", count: 10_000), "<div>\n" + String(repeating: "<noscript>", count: 10_000),
        ]
        for text in hostile {
            let start = ContinuousClock.now
            let result = await analyzer.analysis(of: text)
            XCTAssertNotNil(result, "\(text.prefix(20))…")
            XCTAssertLessThan(start.duration(to: .now), .seconds(1.2), "\(text.prefix(20))…")
        }
        let found = try await links(in: "[a](b.md)")
        XCTAssertEqual(found, ["1 link b.md [a](b.md)"])
    }

    /// 粗筛不能漏：随机的文件名、随机的写法，从同一个文件夹、别的根文件夹、别处指过来，解析认得是指向它的，粗筛都得放过去。
    func testRoughFilterNeverHidesALink() async throws {
        let seed = ProcessInfo.processInfo.environment["MDMDE_LINKS_SEED"].flatMap(UInt64.init) ?? .random(in: 0..<1_000_000)
        var random = SeededGenerator(seed: seed)
        let pieces = [
            "笔记", "a", "Z9", "é", "が", "_", "-", " ", ":", "(", ")", "&", "'", "#", "%", "[", "]", "！", "·", "🚀", ".",
            "\u{FA19}社", "k\u{2126}", "\u{212B}", "\u{1EC5}", "\u{EA}\u{303}", "e\u{301}",
        ]
        var found = 0, foundOutside = 0
        for round in 0..<300 {
            let name = (0..<Int.random(in: 1...6, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            let stem = name.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            guard !stem.isEmpty else { continue }
            let (source, folder, heads): (WorkspacePath, WorkspacePath, [String]) = [
                ("库/稿.md", "库", [""]), ("日记/稿.md", "库", ["../库/", "Local://库/"]), ("日记/稿.md", "iCloud://库", ["iCloud://库/"]),
                ("iCloud://日记/稿.md", "库", ["Local://库/"]), ("External://别的/稿.md", "External://库", ["External://库/"]),
            ].randomElement(using: &random)!
            let target = folder.appending(stem + ".md"), plainHead = heads.randomElement(using: &random)!
            let head = Bool.random(using: &random) ? plainHead : plainHead.unicodeScalars.map { "&#\($0.value);" }.joined()
            var written = Bool.random(using: &random) ? stem + ".md" : stem
            // 照原样写，全拆开，全拼上，或者一个字一个写法
            switch Int.random(in: 0..<4, using: &random) {
            case 0: written = written.decomposedStringWithCanonicalMapping
            case 1: written = written.precomposedStringWithCanonicalMapping
            case 2: written = written.map { Bool.random(using: &random) ? String($0).decomposedStringWithCanonicalMapping : String($0) }.joined()
            default: break
            }
            let encoded = written.addingPercentEncoding(withAllowedCharacters: .alphanumerics.intersection(.init(charactersIn: "\0"..."\u{7F}")))!
            let escaped = written.unicodeScalars.map { $0.isASCII && $0.properties.generalCategory != .control && !$0.properties.isAlphabetic && $0.properties.numericType == nil && $0 != " " ? "\\\($0)" : "\($0)" }.joined()
            let entities = written.unicodeScalars.map { "&#\($0.value);" }.joined()
            let destination = [head + encoded, "<\(head)" + "\(escaped)>".replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "\\#", with: "%23"), head + entities.replacingOccurrences(of: "&#37;", with: "%25").replacingOccurrences(of: "&#35;", with: "%23").replacingOccurrences(of: "&#32;", with: "%20")].randomElement(using: &random)!
            let text = "正文[链接](\(destination))。"
            let result = await analyzer.analysis(of: text)
            let links = Backlinks.links(to: target, in: try XCTUnwrap(result), at: source, text: text, files: [target, source], folders: [folder])
            guard !links.isEmpty else { continue }
            found += 1
            foundOutside += target.isExternal ? 1 : 0
            XCTAssertTrue(Backlinks.mightLink(text, to: target, from: source), "种子\(seed)，第\(round)轮：\(source)里的\(text) → \(target)")
        }
        XCTAssertGreaterThan(found, 200, "种子\(seed)：多数写法应当认得出来，不然这条等于没测")
        XCTAssertGreaterThan(foundOutside, 20, "种子\(seed)：外部文件夹里的也要认得出来")
    }
}
#endif
