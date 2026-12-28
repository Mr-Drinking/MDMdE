// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Synchronization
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
        _ links: [LinkAnalysis.Link], at path: WorkspacePath = "库/文/稿.md", headings: [String] = ["开头"], ids: [String] = [],
        files: Set<WorkspacePath>, folders: Set<WorkspacePath> = ["库", "库/文"], settings: SettingsMap = SettingsMap(),
        disk: [WorkspacePath: DiskPresence] = [:], others: [WorkspacePath: LinkAnalysis] = [:]
    ) async -> (broken: [String: Reason], unchecked: Int) {
        let report = await LinkCheck.report(
            on: analysis(links, headings: headings, ids: ids), of: "", at: path, files: files, folders: folders, settings: settings,
            presence: { paths in disk.filter { paths.contains($0.key) } },
            analyses: { paths in others.filter { paths.contains($0.key) } }
        )
        return (Dictionary(report.broken.map { ($0.link.href, $0.reason) }) { first, _ in first }, report.unchecked)
    }

    func testDestinations() {
        let cases: [(String, ShownPath, LinkDestination)] = [
            ("https://example.com/a.md", "库/a.md", .external), ("mailto:a@b.com", "库/a.md", .external),
            ("obsidian://open", "库/a.md", .external), ("//example.com/a.md", "库/a.md", .external),
            ("", "库/a.md", .here(fragment: "")), ("#", "库/a.md", .here(fragment: "")), ("#%E9%94%9A", "库/a.md", .here(fragment: "%E9%94%9A")),
            ("b.md", "库/文/a.md", .path("库/文/b.md", fragment: nil)), ("../b%20c.md#x", "库/文/a.md", .path("库/b c.md", fragment: "x")),
            ("/b.md?raw=1", "库/文/a.md", .path("库/b.md", fragment: nil)), ("./", "库/文/a.md", .path("库/文", fragment: nil)),
            ("库/b.md", "iCloud://散.md", .path("iCloud://库/b.md", fragment: nil)),
            ("../../日记/b.md", "库/文/a.md", .path("日记/b.md", fragment: nil)), ("iCloud://库/b.md#x", "库/a.md", .path("iCloud://库/b.md", fragment: "x")),
            ("Local://b.md?raw=1", "External://资料/a.md", .path("b.md", fragment: nil)),
            ("Settings://", "库/a.md", .settings("")), ("Settings://%E9%99%84%E4%BB%B6/a%20b?x#y", "库/a.md", .settings("附件/a b")),
            // 开头写得差一点的
            ("settings://附件#x", "库/a.md", .misspelled("Settings://附件#x")), ("iCloud：//库/b.md", "库/a.md", .misspelled("iCloud://库/b.md")),
            ("iCloud:库/b.md", "库/a.md", .misspelled("iCloud://库/b.md")), ("Settings:/外观", "库/a.md", .misspelled("Settings://外观")),
            // 放着根文件夹的那一层
            ("iCloud://", "库/a.md", .section(.iCloud)), ("External:///#x", "库/a.md", .section(.external)), ("../", "库/a.md", .section(.local)),
            ("../..", "iCloud://库/文/a.md", .section(.iCloud)), ("./", "散.md", .section(.local)),
            ("../../../b.md", "库/文/a.md", .unreachable), ("../../", "库/a.md", .unreachable), ("../b.md", "External://资料/a.md", .unreachable),
            ("../", "External://资料/a.md", .unreachable), ("?x", "散.md", .unreachable),
            ("%E7%AC%94%E8%AE%B0:b.md", "库/a.md", .path("库/笔记:b.md", fragment: nil)), ("2026-12-27T12:12.md#节", "库/a.md", .path("库/2026-12-27T12:12.md", fragment: "节")),
            // 冒号前面正好像网址的协议，要编码、要写上 `./`
            ("a:b.md", "库/a.md", .external), ("a%3Ab.md", "库/a.md", .path("库/a:b.md", fragment: nil)), ("./a:b.md", "库/a.md", .path("库/a:b.md", fragment: nil)),
            // HTML 里写的没有编码：「## ⚙️ 设置」的锚点以 U+FE0F 开头，和 `#` 凑成一个 `Character`
            ("#\u{FE0F}-设置", "库/a.md", .here(fragment: "\u{FE0F}-设置")), ("b.md#\u{FE0F}-设置", "库/a.md", .path("库/b.md", fragment: "\u{FE0F}-设置")),
            ("b.md?\u{FE0F}", "库/a.md", .path("库/b.md", fragment: nil)),
        ]
        for (href, path, expected) in cases {
            XCTAssertEqual(LinkDestination(href: href, in: path), expected, href)
        }
        // 图片出不了根文件夹，也不能写全
        for href in ["../日记/图.png", "../", "Local://库/图.png", "iCloud://库/图.png", "iCloud://", "Settings://附件"] {
            XCTAssertEqual(LinkDestination(href: href, in: "库/a.md", isMedia: true), .unreachable, href)
        }
        XCTAssertEqual(LinkDestination(href: "https://a.com/图.png", in: "库/a.md", isMedia: true), .external)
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
        let files: Set<WorkspacePath> = [
            "库/文/稿.md", "库/文/甲.md", "库/文/docs.md", "库/文/DOCS.md", "库/文/没扩展名", "库/README.md", "日记/README.md", "日记.md", "iCloud://库/甲.md", "External://库/甲.md",
        ]
        let folders: Set<WorkspacePath> = ["库", "库/文", "库/文/甲", "库/文/Docs", "库/文/图", "日记", "iCloud://库", "External://库"]
        var seen: Set<String> = []
        for name in [
            "甲", "甲.md", "docs", "Docs", "dOCS", "DOCS.md", "图", "没扩展名", "没有", "没有.md", "../README", "../readme.md", "..", ".", "../文",
            "../../日记", "../../日记/README", "../../日记/readme.md", "../../没有的/甲.md", "../../库/文/甲",
            "iCloud://库", "iCloud://库/甲", "iCloud://库/没有", "External://库/甲.MD", "Local://日记/README.md",
        ] {
            for link in [name, name + "/", name + "/#节"] + (name.contains("://") ? [] : ["./" + name]) {
                let path = ShownPath.resolveLink(link, from: "库/文/稿.md")!, places = [path, path.appendingToName(".md")].map { (WorkspacePath(test: $0.address), DiskPresence.absent) }
                let result = await check([self.link(link)], files: files, folders: folders, disk: Dictionary(uniqueKeysWithValues: places))
                let (kind, expected): (String, Reason?) = switch LocalLinkMatch.resolve(link, from: "库/文/稿.md", files: files, folders: folders) {
                case .exact, .folder: ("打得开", nil)
                case .caseMismatch(let actual): ("大小写", .wrongCase(actual: actual.shown))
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
        let absent = ["没有.md", "没有", "readme.md", "b"].map { (WorkspacePath(.local, ["库", "文", $0]), DiskPresence.absent) }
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

    /// 不知道的不报：索引没齐、读不出、没下载、够不着。只数出来有几处。
    func testUnknownIsNotBroken() async {
        let links = [
            link("a.md"), link("c"), link("b.md#标题"), link("../../../外面.md"), link("d.md"),
            // 别处那一份还没齐；图片在别的根文件夹里，预览读不到
            link("iCloud://笔记/a.md"), link("External://没挂的/a.md"), link("../../日记/图.png", .media),
        ]
        let result = await check(
            links, files: ["库/文/稿.md", "库/文/b.md"],
            // 省了 `.md` 的两种写法都要确实没有才算
            disk: ["库/文/a.md": .unknown, "库/文/c": .absent, "库/文/c.md": .unknown]
        )
        XCTAssertEqual(result.broken, [:])
        XCTAssertEqual(result.unchecked, links.count)
    }

    /// 指着整个外部文件夹，名字只差大小写：文件夹外面放不了文件，不会是哪一篇省了 `.md`，不用等着去问。
    func testWholeExternalFolderIsNeverADocument() async {
        XCTAssertEqual(LocalLinkMatch.names(writtenAs: "External://ziliao", in: "External://ziliao"), ["External://ziliao"])
        XCTAssertEqual(LocalLinkMatch.names(writtenAs: "External://ziliao/甲", in: "External://ziliao/甲"), ["External://ziliao/甲", "External://ziliao/甲.md"])
        XCTAssertEqual(LocalLinkMatch.names(writtenAs: "iCloud://甲", in: "iCloud://甲"), ["iCloud://甲", "iCloud://甲.md"])
        let result = await check([link("External://ziliao")], files: ["库/文/稿.md"], folders: ["External://Ziliao"], disk: ["External://Ziliao": .present])
        XCTAssertEqual(result.broken, ["External://ziliao": .wrongCase(actual: "External://Ziliao")])
    }

    /// 图片、音视频写了斟酌自己的地址，写对写错都显示不出：说清楚，不让人去改开头。
    func testAppAddressesInMediaAreBroken() async {
        let hrefs = ["iCloud://笔记/图.png", "Local://库/文/图.png", "icloud://笔记/图.png", "Local：//库/文/图.png", "Settings://附件"]
        let result = await check(hrefs.map { link($0, .media) } + [link("图.png", .media)], files: ["库/文/稿.md", "库/文/图.png", "iCloud://笔记/图.png"])
        XCTAssertEqual(result.broken, Dictionary(uniqueKeysWithValues: hrefs.map { ($0, .fullAddressInMedia) }))
        XCTAssertEqual(result.unchecked, 0)
    }

    /// 指到别的根文件夹、别处的，和指到旁边的一样查。网址不归这里管。
    func testLinksToOtherPlacesAreChecked() async {
        let result = await check(
            [
                link("../../日记/甲.md"), link("../../散.md"), link("iCloud://笔记/甲.md#节"), link("External://资料/手册"), link("iCloud://笔记/"),
                link("iCloud://"), link("../../"),
                link("../../日记/没有.md"), link("iCloud://笔记/没有.md"), link("iCloud://笔记/Readme.md"), link("iCloud://笔记/甲.md#没有"),
                link("icloud://笔记/甲.md"), link("obsidian://open"),
            ],
            files: ["库/文/稿.md", "日记/甲.md", "散.md", "iCloud://笔记/甲.md", "iCloud://笔记/README.md", "External://资料/手册.md"],
            folders: ["库", "库/文", "日记", "iCloud://笔记", "External://资料"],
            disk: ["日记/没有.md": .absent, "iCloud://笔记/没有.md": .absent, "iCloud://笔记/Readme.md": .absent], others: ["iCloud://笔记/甲.md": analysis(headings: ["节"])]
        )
        XCTAssertEqual(result.broken, [
            "../../日记/没有.md": .noFile, "iCloud://笔记/没有.md": .noFile, "iCloud://笔记/Readme.md": .wrongCase(actual: "iCloud://笔记/README.md"),
            "iCloud://笔记/甲.md#没有": .noAnchor("没有"), "icloud://笔记/甲.md": .misspelled(correct: "iCloud://笔记/甲.md"),
        ])
        XCTAssertEqual(result.unchecked, 0)
    }

    /// 设置的各级也查。根文件夹还没列齐时，「附件」里找不到的不知道有没有，别处的照常。
    func testLinksToSettingsAreChecked() async {
        let links = [
            link("Settings://"), link("Settings://附件/Local:日记#x"), link("Settings://附件/Local:"), link("Settings://%E5%A4%96%E8%A7%82/"),
            link("Settings://附件/local:日记"), link("Settings://附件/local:"),
            link("Settings://附件/没有的"), link("Settings://没有的"), link("Settings://关于斟酌/法律信息/gpl-3.0"),
        ]
        let folders: [SettingsMap.Folder] = [
            .init(target: .localRoot, scope: .local, name: "根目录"),
            .init(target: .folder(UUID()), scope: .local, name: "日记"),
        ]
        for isListed in [true, false] {
            let result = await check(links, files: ["库/文/稿.md"], settings: SettingsMap(folders: folders, areFoldersListed: isListed))
            var expected: [String: Reason] = [
                "Settings://附件/local:日记": .misspelled(correct: "Settings://附件/Local:日记"),
                "Settings://附件/local:": .misspelled(correct: "Settings://附件/Local:"),
                "Settings://没有的": .noSetting, "Settings://关于斟酌/法律信息/gpl-3.0": .misspelled(correct: "Settings://关于斟酌/法律信息/GPL-3.0"),
            ]
            if isListed { expected["Settings://附件/没有的"] = .noSetting }
            XCTAssertEqual(result.broken, expected)
            XCTAssertEqual(result.unchecked, isListed ? 0 : 1)
        }
        // 漏写前缀一律按找不到处理，即使有同名文件夹
        let both = folders + [SettingsMap.Folder(target: .folder(UUID()), scope: .iCloud, name: "日记")]
        let result = await check(
            [link("Settings://附件/日记"), link("Settings://附件/Local:日记"), link("Settings://附件/iCloud:日记")],
            files: ["库/文/稿.md"], settings: SettingsMap(folders: both)
        )
        XCTAssertEqual(result.broken, ["Settings://附件/日记": .noSetting])
    }

    /// 开头写错的，后面的名字也写错了大小写：说的是全改对的样子，照着改完就不断了。
    func testMisspelledLinksNameTheRealFile() async {
        let files: Set<WorkspacePath> = ["库/文/稿.md", "iCloud://Notes/README.md"], folders: Set<WorkspacePath> = ["库", "库/文", "iCloud://Notes"]
        let result = await check(
            [link("icloud://notes/readme.md#x"), link("iCloud:/Notes/没有.md"), link("settings://关于斟酌/法律信息/gpl-3.0")], files: files, folders: folders
        )
        XCTAssertEqual(result.broken, [
            "icloud://notes/readme.md#x": .misspelled(correct: "iCloud://Notes/README.md#x"), "iCloud:/Notes/没有.md": .misspelled(correct: "iCloud://Notes/没有.md"),
            "settings://关于斟酌/法律信息/gpl-3.0": .misspelled(correct: "Settings://关于斟酌/法律信息/GPL-3.0"),
        ])
    }

    /// 名字里带冒号的和别的一样查：在就是好的，没有才报。
    func testColonsInNames() async {
        let links = ["会议10:30.md", "iCloud://笔记/a%3Ab.md", "%E7%AC%94:b.md", "../10:30/图.png"]
        let good = await check(links.map { link($0) }, files: ["库/文/稿.md", "库/文/会议10:30.md", "iCloud://笔记/a:b.md", "库/文/笔:b.md", "库/10:30/图.png"])
        XCTAssertEqual(good.broken, [:])
        XCTAssertEqual(good.unchecked, 0)
        let bad = await check(links.map { link($0) }, files: ["库/文/稿.md"], disk: [
            "库/文/会议10:30.md": .absent, "iCloud://笔记/a:b.md": .absent, "库/文/笔:b.md": .absent, "库/10:30/图.png": .absent, "库/10:30/图.png.md": .absent,
        ])
        XCTAssertEqual(bad.broken, Dictionary(uniqueKeysWithValues: links.map { ($0, .noFile) }))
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
            on: analysis([link("甲.md", at: 30), link("#乙", at: 20), link("丙.md", at: 10)]), of: "", at: "库/稿.md", files: ["库/稿.md"], folders: ["库"], settings: SettingsMap(),
            presence: { Dictionary(uniqueKeysWithValues: $0.map { ($0, .absent) }) }, analyses: { _ in [:] }
        )
        XCTAssertEqual(report.broken.map(\.link.start), [10, 20, 30])
        XCTAssertEqual(report.broken.map(\.target), [.path("库/丙.md"), .path("库/稿.md"), .path("库/甲.md")])
    }

    func testCaseVariantsForManyPathsAtOnce() {
        let names: Set<WorkspacePath> = ["库/README.md", "库/ReadMe.md", "库/图/A.png", "库/别的.md"]
        XCTAssertEqual(
            LocalLinkMatch.caseVariants(of: ["库/readme.md", "库/图/a.PNG", "库/没有.md"], in: names, names: ExternalFolderNames([:])),
            // 有几个都对得上时，取列表里排在前面的
            ["库/readme.md": (["库/README.md", "库/ReadMe.md"] as [WorkspacePath]).sortedForListing()[0], "库/图/a.PNG": "库/图/A.png"]
        )
    }

    // MARK: - 反向链接

    /// 写全的路径从哪一处都指得过来，别的 Markdown 文稿一篇都不能漏看。
    func testCandidatesAreTheDocumentsThatCanReachIt() {
        let documents: Set<WorkspacePath> = ["库/a.md", "库/深/b.markdown", "库 2/c.md", "散.md", "iCloud://库/d.md", "iCloud://散.md", "External://库/e.md", "External://库/深/f.md"]
        let files = documents.union(["库/图.png", "库/数据.json"])
        for target in files {
            XCTAssertEqual(Set(Backlinks.candidates(for: target, in: files)), documents.subtracting([target]))
            for source in documents { XCTAssertEqual(WorkspacePath.resolveLink(target.address, from: source), target) }
        }
    }

    /// 从别的根文件夹、别处指过来的都算；开头写错的点不开，不算；图片只算预览里显示得出来的。
    func testLinksFromOtherPlaces() {
        let files: Set<WorkspacePath> = ["库/甲.md", "库/图.png", "日记/稿.md", "iCloud://笔记/稿.md"]
        func found(_ hrefs: [String], _ kind: LinkAnalysis.Link.Kind = .link, to target: WorkspacePath = "库/甲.md", from path: WorkspacePath) -> [Int] {
            let links = hrefs.enumerated().map { link($1, kind, at: $0) }
            return Backlinks.links(to: target, in: analysis(links), at: path, text: "见甲", files: files, folders: ["库", "日记", "iCloud://笔记"]).map(\.link.start)
        }
        XCTAssertEqual(found(["../库/甲.md", "Local://库/甲", "local://库/甲.md", "iCloud://库/甲.md", "../甲.md"], from: "日记/稿.md"), [0, 1])
        XCTAssertEqual(found(["Local://库/甲.md#节", "../库/甲.md"], from: "iCloud://笔记/稿.md"), [0])
        XCTAssertEqual(found(["../库/图.png", "Local://库/图.png"], to: "库/图.png", from: "日记/稿.md"), [0, 1], "点得开的")
        XCTAssertEqual(found(["../库/图.png", "Local://库/图.png"], .media, to: "库/图.png", from: "日记/稿.md"), [])
    }

    /// 别处一整个文件夹都不回应，里面有几十篇，照路径排在前面：走得过来的先看，马上就列出来。
    @available(macOS 15, *)
    func testNearbyDocumentsAreSearchedFirst() async {
        let far: [WorkspacePath] = (0..<40).map { "External://网盘/\($0).md" }, near: [WorkspacePath] = ["iCloud://日记/稿.md", "iCloud://库/乙.md"], startedFar = Mutex(0)
        let found = analysis([link("iCloud://库/甲.md")])
        let reports = Backlinks.reports(
            for: "iCloud://库/甲.md", in: (far + near).map { .init(path: $0, text: nil) }, files: Set(far + near + ["iCloud://库/甲.md"]),
            folders: ["iCloud://库", "iCloud://日记", "External://网盘"],
            reading: { path in
                if near.contains(path) { return "[甲](iCloud://库/甲.md)" }
                startedFar.withLock { $0 += 1 }
                try? await Task.sleep(for: .seconds(60))
                return nil
            },
            analyzing: { _ in found }
        )
        for await report in reports where report.links.count == near.count {
            XCTAssertEqual(Set(report.links.map(\.path)), Set(near))
            XCTAssertLessThan(startedFar.withLock { $0 }, far.count, "要等别处的轮完才看近处的")
            return
        }
        XCTFail("没有列出近处的")
    }

    func testLinksToADocument() {
        let text = "见[甲](甲.md#节)和[没写扩展名](甲)，[别的](乙.md)，![图](甲.md)"
        let hrefs: [(String, LinkAnalysis.Link.Kind)] = [("甲.md#节", .link), ("甲", .link), ("乙.md", .link), ("甲.md", .media)]
        let links = hrefs.enumerated().map { link($1.0, $1.1, at: $0) }
        func found(_ files: Set<WorkspacePath>) -> [Int] {
            Backlinks.links(to: "库/甲.md", in: analysis(links), at: "库/稿.md", text: text, files: files, folders: ["库"]).map(\.link.start)
        }
        XCTAssertEqual(found(["库/甲.md", "库/乙.md"]), [0, 1, 3])
        // 真有一个没有扩展名的「甲」时，省了扩展名的指的是它
        XCTAssertEqual(found(["库/甲.md", "库/甲"]), [0, 3])
    }

    /// `甲/` 指的是文件夹，有没有这个文件夹都不算引用了 `甲.md`。
    func testLinksToAFolderAreNotLinksToTheDocumentBesideIt() {
        let links = ["甲/", "甲", "甲.md", "./甲/#节"].enumerated().map { link($1, at: $0) }, text = "见甲"
        for folders in [["库", "库/甲"], ["库"]] as [Set<WorkspacePath>] {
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
        XCTAssertFalse(Backlinks.mightLink("说了100%的话，A & B；别的[乙](乙.md)", to: "库/甲.md", from: "库/稿.md"))
        for text in ["[x](甲.md)", "[x](%E7%94%B2.md)", "[x](&#30002;.md)", "[x](甲)", "[[x]](../库/甲.md)", "[x](Local://库/甲.md)"] {
            for path: WorkspacePath in ["库/稿.md", "日记/稿.md", "散.md"] { XCTAssertTrue(Backlinks.mightLink(text, to: "库/甲.md", from: path), text) }
        }
        XCTAssertTrue(Backlinks.mightLink("[x](a\\_b.md)", to: "库/a_b.md", from: "库/稿.md"), "标点前面可能有反斜杠")
        // 相对路径走不过来的，没写那一处的开头就不用解析。开头写成实体的照样是链接
        for (target, path, text) in [
            ("iCloud://库/甲.md", "库/稿.md", #"[x](iCloud\://库/甲)"#), ("iCloud://库/甲.md", "External://库/稿.md", "[x](i&#67;loud://库/%E7%94%B2.md)"),
            ("库/甲.md", "iCloud://库/稿.md", "<Local://库/甲.md>"), ("External://库/甲.md", "External://别的/稿.md", "[x](External://库/甲.md)"),
        ] as [(WorkspacePath, WorkspacePath, String)] {
            XCTAssertTrue(Backlinks.mightLink(text, to: target, from: path), text)
            for relative in ["[x](甲.md)", "[x](../库/%E7%94%B2.md)"] { XCTAssertFalse(Backlinks.mightLink(relative, to: target, from: path), "\(path)：\(relative)") }
        }
        XCTAssertTrue(Backlinks.mightLink("[x](甲.md)", to: "External://库/甲.md", from: "External://库/深/稿.md"))
        // 同一个字的几种写法：NFD、兼容汉字「神」、欧姆号、先拼好一半的越南文
        for (name, written) in [
            ("caf\u{E9}", "cafe\u{301}"), ("\u{FA19}社", "\u{FA19}社"), ("神社", "\u{FA19}社"), ("10k\u{2126}", "10k\u{2126}"), ("Nguy\u{1EC5}n", "Nguy\u{EA}\u{303}n"),
        ] {
            XCTAssertTrue(Backlinks.mightLink("[x](\(written).md)", to: "库/\(name).md", from: "库/稿.md"), "\(name) \(written.unicodeScalars.map(\.value))")
        }
        XCTAssertTrue(Backlinks.mightLink("什么也没有", to: "库/——.md", from: "库/稿.md"), "名字里没有字，筛不了")
    }
}
