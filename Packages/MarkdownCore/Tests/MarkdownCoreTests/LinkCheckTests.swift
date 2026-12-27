// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class LinkCheckTests: XCTestCase {
    private typealias Reason = LinkCheck.BrokenLink.Reason

    private func link(_ href: String, _ kind: LinkAnalysis.Link.Kind = .link, at start: Int = 0) -> LinkAnalysis.Link {
        .init(href: href, kind: kind, line: 0, start: start, length: 1)
    }

    private func analysis(_ links: [LinkAnalysis.Link] = [], headings: [String] = [], ids: [String] = []) -> LinkAnalysis {
        .init(
            links: links,
            anchors: headings.map { .init(id: $0, kind: .heading, line: 0) } + ids.map { .init(id: $0, kind: .id, line: 0) }
        )
    }

    /// 查一篇里的几个链接，交回断了的（写法和原因）和说不准的有几处。`disk` 里没有的路径当作不知道。
    private func check(
        _ links: [LinkAnalysis.Link], at path: String = "库/文/稿.md", headings: [String] = ["开头"], ids: [String] = [],
        files: Set<String>, folders: Set<String> = ["库", "库/文"],
        disk: [String: DiskPresence] = [:], others: [String: LinkAnalysis] = [:]
    ) async -> (broken: [String: Reason], unchecked: Int) {
        let report = await LinkCheck.report(
            on: analysis(links, headings: headings, ids: ids), of: "", at: path, files: files, folders: folders,
            presence: { paths in disk.filter { paths.contains($0.key) } },
            analyses: { paths in others.filter { paths.contains($0.key) } }
        )
        return (Dictionary(report.broken.map { ($0.link.href, $0.reason) }) { first, _ in first }, report.unchecked)
    }

    func testDestinations() {
        let cases: [(String, String, LinkDestination)] = [
            ("https://example.com/a.md", "库/a.md", .external), ("mailto:a@b.com", "库/a.md", .external),
            ("obsidian://open", "库/a.md", .external), ("//example.com/a.md", "库/a.md", .external),
            ("", "库/a.md", .here(fragment: "")), ("#", "库/a.md", .here(fragment: "")), ("#%E9%94%9A", "库/a.md", .here(fragment: "%E9%94%9A")),
            ("b.md", "库/文/a.md", .path("库/文/b.md", fragment: nil)), ("../b%20c.md#x", "库/文/a.md", .path("库/b c.md", fragment: "x")),
            ("/b.md?raw=1", "库/文/a.md", .path("库/b.md", fragment: nil)), ("./", "库/文/a.md", .path("库/文", fragment: nil)),
            ("库/b.md", "iCloud:散.md", .path("iCloud:库/b.md", fragment: nil)),
            ("../../b.md", "库/文/a.md", .unreachable), ("%E7%AC%94%E8%AE%B0:b.md", "库/a.md", .unreachable),
            // HTML 里写的没有编码：「## ⚙️ 设置」的锚点以 U+FE0F 开头，和 `#` 凑成一个 `Character`
            ("#\u{FE0F}-设置", "库/a.md", .here(fragment: "\u{FE0F}-设置")), ("b.md#\u{FE0F}-设置", "库/a.md", .path("库/b.md", fragment: "\u{FE0F}-设置")),
            ("b.md?\u{FE0F}", "库/a.md", .path("库/b.md", fragment: nil)),
        ]
        for (href, path, expected) in cases {
            XCTAssertEqual(LinkDestination(href: href, in: path), expected, href)
        }
    }

    func testFragmentOfALink() {
        for (href, fragment) in [
            ("b.md#节", "节"), ("b.md?plain=1#L5", "L5"), ("#a#b", "a#b"), ("b.md#", ""), ("b.md", nil), ("a%23b.md", nil), ("b.md#\u{FE0F}-设置", "\u{FE0F}-设置"),
        ] as [(String, String?)] {
            XCTAssertEqual(LinkDestination.fragment(of: href), fragment, href)
        }
    }

    /// 找得到的一律不报，也不算说不准：各种写法、文件夹、锚点。
    func testReachableLinksAreFine() async {
        let result = await check(
            [
                link("b.md"), link("b"), link("../%E5%9B%BE/a%20b.png", .media), link("/%E6%96%87/b.md?raw=1#%E6%A0%87%E9%A2%98"), link("../文"), link("/"),
                link("b.md#"), link("b.md#Top"), link("b.md#L10-L20"), link("b.md#user-content-标题"), link("b.md#老"), link("a.pdf#page=3"),
                link("#开头"), link("稿.md#开头"), link("#here"), link(""), link("https://example.com"), link("//example.com/b.md"),
            ],
            ids: ["here"], files: ["库/文/稿.md", "库/文/b.md", "库/图/a b.png", "库/文/a.pdf"], folders: ["库", "库/文", "库/图"],
            others: ["库/文/b.md": analysis(headings: ["标题"], ids: ["老"])]
        )
        XCTAssertEqual(result.broken, [:])
        XCTAssertEqual(result.unchecked, 0)
    }

    /// `甲.md` 旁边有个 `甲` 文件夹：`甲/` 是文件夹，不去 `甲.md` 里找标题；`甲` 是省了 `.md` 的那一篇。点链接时也是这样认的。
    func testFolderBesideADocumentOfTheSameName() async {
        let result = await check(
            [link("甲/"), link("甲/#没有"), link("甲"), link("甲#没有"), link("甲/", .media)], files: ["库/文/稿.md", "库/文/甲.md"],
            folders: ["库", "库/文", "库/文/甲"], others: ["库/文/甲.md": analysis(headings: ["标题"])]
        )
        XCTAssertEqual(result.broken, ["甲#没有": .noAnchor("没有")])
        XCTAssertEqual(result.unchecked, 0)
    }

    /// 断链检查和点链接说的是同一回事：打得开的不报，报的真名就是点了以后说的那个。
    func testCheckAgreesWithFollowingTheLink() async {
        let files: Set<String> = ["库/文/稿.md", "库/文/甲.md", "库/文/docs.md", "库/文/DOCS.md", "库/文/没扩展名", "库/README.md"]
        let folders: Set<String> = ["库", "库/文", "库/文/甲", "库/文/Docs", "库/文/图"]
        var seen: Set<String> = []
        for name in ["甲", "甲.md", "docs", "Docs", "dOCS", "DOCS.md", "图", "没扩展名", "没有", "没有.md", "../README", "../readme.md", "..", ".", "../文"] {
            for link in [name, name + "/", "./" + name, name + "/#节"] {
                let path = WorkspacePath.resolveLink(link, from: "库/文/稿.md")!, places = [path, path + ".md"].map { ($0, DiskPresence.absent) }
                let result = await check([self.link(link)], files: files, folders: folders, disk: Dictionary(uniqueKeysWithValues: places))
                let (kind, expected): (String, Reason?) = switch LocalLinkMatch.resolve(link, from: "库/文/稿.md", files: files, folders: folders) {
                case .exact, .folder: ("打得开", nil)
                case .caseMismatch(let actual): ("大小写", .wrongCase(actual: actual))
                case .missing: ("没有", .noFile)
                }
                XCTAssertEqual(result.broken[link], expected, link)
                XCTAssertEqual(result.unchecked, 0, link)
                seen.insert(kind)
            }
        }
        XCTAssertEqual(seen, ["打得开", "大小写", "没有"], "三种都要碰到")
        // 隐藏的文件夹不在索引里，磁盘上有就是好的
        let hidden = await check([link(".github/")], files: files, folders: folders, disk: ["库/文/.github": .present])
        XCTAssertEqual(hidden.broken, [:])
    }

    func testBrokenLinksSayWhy() async {
        let links = [
            link("没有.md"), link("没有"), link("readme.md"), link("b", .media), link("#没有"), link("#Here"), link("b.md#%E6%B2%A1%E6%9C%89"),
        ]
        let absent = ["没有.md", "没有", "readme.md", "b"].map { ("库/文/" + $0, DiskPresence.absent) }
        let result = await check(
            links, ids: ["here"], files: ["库/文/稿.md", "库/文/b.md", "库/文/README.md"],
            disk: Dictionary(uniqueKeysWithValues: absent), others: ["库/文/b.md": analysis(headings: ["标题"])]
        )
        XCTAssertEqual(result.broken, [
            "没有.md": .noFile, "没有": .noFile, "readme.md": .wrongCase(actual: "库/文/README.md"),
            // 图片不能省 `.md`，旁边有 b.md 也不算
            "b": .noFile, "#没有": .noAnchor("没有"), "#Here": .noAnchor("Here"), "b.md#%E6%B2%A1%E6%9C%89": .noAnchor("没有"),
        ])
        XCTAssertEqual(result.unchecked, 0)
    }

    /// 不知道的不报：索引没齐、读不出、没下载、出了根文件夹。只数出来有几处。
    func testUnknownIsNotBroken() async {
        let links = [link("a.md"), link("c"), link("b.md#标题"), link("../../外面.md"), link("d.md")]
        let result = await check(
            links, files: ["库/文/稿.md", "库/文/b.md"],
            // 省了 `.md` 的两种写法都要确实没有才算
            disk: ["库/文/a.md": .unknown, "库/文/c": .absent, "库/文/c.md": .unknown]
        )
        XCTAssertEqual(result.broken, [:])
        XCTAssertEqual(result.unchecked, links.count)
    }

    /// 索引里还没有、磁盘上有的（刚存的附件、隐藏文件夹里的）是好的，不算说不准。
    func testFilesOnlyOnDiskAreFine() async {
        let result = await check(
            [link(".github/x.md"), link("刚存的.png", .media), link("c")], files: ["库/文/稿.md"],
            disk: ["库/文/.github/x.md": .present, "库/文/刚存的.png": .present, "库/文/c": .absent, "库/文/c.md": .present]
        )
        XCTAssertEqual(result.broken, [:])
        XCTAssertEqual(result.unchecked, 0)
    }

    /// 上面那些文稿不去读，里面有没有这个标题不知道，要数出来。不看正文也知道跳得到的不数。
    func testHeadingsInFilesOnlyOnDiskAreCounted() async {
        let links = [
            link(".github/x.md#标题"), link("c#标题"),
            link(".github/x.md#"), link(".github/x.md#top"), link(".github/x.md#L10"), link("手册.pdf#page=3"), link("刚存的.md#节", .media),
        ]
        let result = await check(links, files: ["库/文/稿.md"], disk: [
            "库/文/.github/x.md": .present, "库/文/c": .absent, "库/文/c.md": .present, "库/文/手册.pdf": .present, "库/文/刚存的.md": .present,
        ])
        XCTAssertEqual(result.broken, [:])
        XCTAssertEqual(result.unchecked, 2)
    }

    /// 没下载的文稿里有什么标题不知道；页首、第几行不用看正文，不算说不准。
    func testPlacesThatNeedNoHeading() async {
        let result = await check(
            [link("b.md#"), link("b.md#Top"), link("b.md#L10-L20"), link("b.md#user-content-top")], files: ["库/文/稿.md", "库/文/b.md"]
        )
        XCTAssertEqual(result.broken, [:])
        XCTAssertEqual(result.unchecked, 1)
    }

    func testReportFollowsTheText() async {
        let report = await LinkCheck.report(
            on: analysis([link("甲.md", at: 30), link("#乙", at: 20), link("丙.md", at: 10)]), of: "", at: "库/稿.md", files: ["库/稿.md"], folders: ["库"],
            presence: { Dictionary(uniqueKeysWithValues: $0.map { ($0, .absent) }) }, analyses: { _ in [:] }
        )
        XCTAssertEqual(report.broken.map(\.link.start), [10, 20, 30])
        XCTAssertEqual(report.broken.map(\.target), ["库/丙.md", "库/稿.md", "库/甲.md"])
    }

    func testCaseVariantsForManyPathsAtOnce() {
        let names: Set<String> = ["库/README.md", "库/ReadMe.md", "库/图/A.png", "库/别的.md"]
        XCTAssertEqual(
            LocalLinkMatch.caseVariants(of: ["库/readme.md", "库/图/a.PNG", "库/没有.md"], in: names),
            // 有几个都对得上时，取列表里排在前面的
            ["库/readme.md": ["库/README.md", "库/ReadMe.md"].min { $0.localizedStandardCompare($1) == .orderedAscending }!, "库/图/a.PNG": "库/图/A.png"]
        )
    }

    // MARK: - 反向链接

    func testCandidatesAreTheDocumentsThatCanReachIt() {
        let files: Set<String> = [
            "库/a.md", "库/深/b.markdown", "库/图.png", "库 2/c.md", "散.md", "iCloud:库/d.md", "iCloud:散.md", "External:库/e.md", "External:库/深/f.md",
        ]
        XCTAssertEqual(Set(Backlinks.candidates(for: "库/a.md", in: files)), ["库/深/b.markdown", "散.md"])
        XCTAssertEqual(Set(Backlinks.candidates(for: "库/图.png", in: files)), ["库/a.md", "库/深/b.markdown", "散.md"])
        XCTAssertEqual(Set(Backlinks.candidates(for: "iCloud:库/d.md", in: files)), ["iCloud:散.md"])
        XCTAssertEqual(Set(Backlinks.candidates(for: "External:库/e.md", in: files)), ["External:库/深/f.md"])
        // 散文件只有同一分区的散文件指得到
        XCTAssertEqual(Set(Backlinks.candidates(for: "散.md", in: files)), [])
        for target in files {
            for source in Backlinks.candidates(for: target, in: files) {
                let name = WorkspacePath.stripScopePrefix(target)
                let ways = [name, "/" + WorkspacePath.relative(target), "../" + WorkspacePath.relative(target)]
                XCTAssertTrue(ways.contains { WorkspacePath.resolveLink($0, from: source) == target }, "\(source)指不到\(target)")
            }
        }
    }

    func testLinksToADocument() {
        let text = "见[甲](甲.md#节)和[没写扩展名](甲)，[别的](乙.md)，![图](甲.md)"
        let hrefs: [(String, LinkAnalysis.Link.Kind)] = [("甲.md#节", .link), ("甲", .link), ("乙.md", .link), ("甲.md", .media)]
        let links = hrefs.enumerated().map { link($1.0, $1.1, at: $0) }
        func found(_ files: Set<String>) -> [Int] {
            Backlinks.links(to: "库/甲.md", in: analysis(links), at: "库/稿.md", text: text, files: files, folders: ["库"]).map(\.link.start)
        }
        XCTAssertEqual(found(["库/甲.md", "库/乙.md"]), [0, 1, 3])
        // 真有一个没有扩展名的「甲」时，省了扩展名的指的是它
        XCTAssertEqual(found(["库/甲.md", "库/甲"]), [0, 3])
    }

    /// `甲/` 指的是文件夹，有没有这个文件夹都不算引用了 `甲.md`。
    func testLinksToAFolderAreNotLinksToTheDocumentBesideIt() {
        let links = ["甲/", "甲", "甲.md", "./甲/#节"].enumerated().map { link($1, at: $0) }, text = "见甲"
        for folders in [["库", "库/甲"], ["库"]] as [Set<String>] {
            let found = Backlinks.links(to: "库/甲.md", in: analysis(links), at: "库/稿.md", text: text, files: ["库/甲.md"], folders: folders)
            XCTAssertEqual(found.map(\.link.start), [1, 2])
        }
    }

    func testExcerptKeepsTheLinkInSight() {
        let before = String(repeating: "前", count: 100), after = String(repeating: "后", count: 200)
        let text = "上一行\n\(before)[甲](甲.md)\(after)\n下一行"
        let start = (text as NSString).range(of: "[甲]").location
        let result = Backlinks.links(to: "库/甲.md", in: analysis([link("甲.md", at: start)]), at: "库/稿.md", text: text, files: ["库/甲.md"], folders: ["库"])
        XCTAssertEqual(result.map(\.excerpt), ["…" + String(repeating: "前", count: 24) + "[甲](甲.md)" + String(repeating: "后", count: 111) + "…"])
        let short = Backlinks.links(to: "库/甲.md", in: analysis([link("甲.md", at: 2)]), at: "库/稿.md", text: "  [甲](甲.md) \n", files: ["库/甲.md"], folders: ["库"])
        XCTAssertEqual(short.map(\.excerpt), ["[甲](甲.md)"])
    }

    func testRoughFilterSkipsOnlyTheHopeless() {
        XCTAssertFalse(Backlinks.mightLink("说了100%的话，A & B；别的[乙](乙.md)", to: "库/甲.md"))
        for text in ["[x](甲.md)", "[x](%E7%94%B2.md)", "[x](&#30002;.md)", "[x](甲)", "[[x]](../库/甲.md)"] {
            XCTAssertTrue(Backlinks.mightLink(text, to: "库/甲.md"), text)
        }
        XCTAssertTrue(Backlinks.mightLink("[x](a\\_b.md)", to: "库/a_b.md"), "标点前面可能有反斜杠")
        // 同一个字的几种写法：NFD、兼容汉字「神」、欧姆号、先拼好一半的越南文
        for (name, written) in [
            ("caf\u{E9}", "cafe\u{301}"), ("\u{FA19}社", "\u{FA19}社"), ("神社", "\u{FA19}社"), ("10k\u{2126}", "10k\u{2126}"), ("Nguy\u{1EC5}n", "Nguy\u{EA}\u{303}n"),
        ] {
            XCTAssertTrue(Backlinks.mightLink("[x](\(written).md)", to: "库/\(name).md"), "\(name) \(written.unicodeScalars.map(\.value))")
        }
        XCTAssertTrue(Backlinks.mightLink("什么也没有", to: "库/——.md"), "名字里没有字，筛不了")
    }
}
