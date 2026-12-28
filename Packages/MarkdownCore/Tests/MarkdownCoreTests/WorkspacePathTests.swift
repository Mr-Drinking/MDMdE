// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 路径：在哪一处、各级名字分开记，存成写全的地址。
final class WorkspacePathTests: XCTestCase {
    /// 名字里有什么字都读得回来，一个字节都不变：备份的校验和、缩略图的文件名都按它算。
    func testAddressReadsBackByteForByte() throws {
        var random = SeededGenerator(seed: 20_261_228)
        let pieces = [
            "笔记", "a", ":", "：", "iCloud:", "Local:", "External:", "Settings:", "..", ".", " ", "%2F", "%3A", "#", "?", "\\", "\"", "|", "\u{301}", "\u{200D}", "\u{FE0F}",
            "caf\u{E9}", "cafe\u{301}", "🚀", "12:30", "\t",
        ]
        for _ in 0..<2_000 {
            let names = (0..<Int.random(in: 0...4, using: &random)).map { _ in
                (0..<Int.random(in: 1...3, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            }
            let path = WorkspacePath(WorkspaceScope.allCases.randomElement(using: &random)!, names)
            let back = try XCTUnwrap(WorkspacePath(stored: path.stored), path.stored)
            XCTAssertEqual(back, path)
            XCTAssertEqual(back.names.map { Array($0.utf8) }, names.map { Array($0.utf8) }, path.stored)
            XCTAssertTrue(back.isSpelledLike(path))
            let decoded = try JSONDecoder().decode([WorkspacePath: WorkspacePath].self, from: JSONEncoder().encode([path: path]))
            XCTAssertEqual(decoded, [path: path])
        }
    }

    /// 存成 JSON 就是写全的，当字典的键也是。外部文件夹存的是编号，不是名字。
    func testSavedForm() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        XCTAssertEqual(
            String(decoding: try encoder.encode(["iCloud://笔记/甲.md": ["草稿.md", "External://资料"]] as [WorkspacePath: [WorkspacePath]]), as: UTF8.self),
            #"{"iCloud://笔记/甲.md":["Local://草稿.md","External://\#(TestFolderID.of("资料"))"]}"#
        )
    }

    /// 没写在哪一处的、写得不对的都是坏数据，不猜。
    func testUnknownAddressesAreRejected() {
        for text in [
            "", "笔记/甲.md", "/笔记/甲.md", "iCloud:笔记/甲.md", "External:资料/甲.md", "icloud://笔记/甲.md", "Settings://附件", " Local://甲.md",
            "Local:///甲.md", "Local://甲//乙.md", "Local://甲/", "iCloud：//甲.md",
        ] {
            XCTAssertNil(WorkspacePath(stored: text), text)
            XCTAssertThrowsError(try JSONDecoder().decode([WorkspacePath].self, from: JSONEncoder().encode([text])), text)
        }
        XCTAssertEqual(WorkspacePath(stored: "iCloud://"), WorkspacePath(.iCloud))
    }

    func testGoingUp() {
        let path: WorkspacePath = "iCloud://笔记/写作/大纲.md", root: WorkspacePath = "iCloud://笔记", loose: WorkspacePath = "iCloud://草稿.md", section = WorkspacePath(.iCloud)
        XCTAssertEqual([path, root, loose, section].map(\.name), ["大纲.md", "笔记", "草稿.md", ""])
        XCTAssertEqual([path, root, loose, section].map(\.parent), ["iCloud://笔记/写作", nil, nil, nil])
        XCTAssertEqual([path, root, loose, section].map(\.container), ["iCloud://笔记/写作", section, section, section])
        XCTAssertEqual([path, root, loose, section].map(\.root), [root, root, loose, section])
        XCTAssertEqual([path, root, loose, section].map(\.ancestors), [["iCloud://笔记/写作", root], [], [], []])
        XCTAssertEqual([path, root, loose, section].map(\.pathInRoot), ["写作/大纲.md", "", "", ""])
        XCTAssertEqual([path, root, loose].map(\.location), [section, section, section])
        XCTAssertEqual(("External://资料/深/甲.md" as WorkspacePath).location, "External://资料", "外部文件夹各是一处")
        XCTAssertEqual(path.container.appending("新名.md"), "iCloud://笔记/写作/新名.md")
        XCTAssertEqual(loose.container.appending("新名.md"), "iCloud://新名.md")
    }

    /// 名字长得像另一处的开头，或者干脆同名：各是各的，不相等、不在对方里面，改名、移动也不连累。
    func testNamesThatLookLikeAnotherPlace() {
        for scope in WorkspaceScope.allCases {
            for other in WorkspaceScope.allCases where other != scope {
                let scheme = other.prefix.replacingOccurrences(of: "/", with: "")
                for head in [scheme, scheme.lowercased(), ""] {
                    let lookalike = WorkspacePath(ShownPath(scope, [head + "笔记"])), real = WorkspacePath(ShownPath(other, ["笔记"]))
                    let document = lookalike.appending("甲.md"), realDocument = real.appending("甲.md")
                    XCTAssertNotEqual(document, realDocument)
                    XCTAssertNotEqual(document.folded, realDocument.folded)
                    XCTAssertEqual(document.scope, scope)
                    XCTAssertFalse(document.isSameOrDescendant(of: real) || realDocument.isSameOrDescendant(of: lookalike))
                    XCTAssertNotEqual(document.location, realDocument.location)
                    XCTAssertNil(document.rewritten(using: [real: "Local://别处"]))
                    XCTAssertEqual(WorkspacePath(stored: document.stored), document)
                    // 写成链接、从地址栏打开，也还是它
                    XCTAssertEqual(WorkspacePath.resolveLink(LinkAddress.encoded(document.address), from: "库/稿.md"), document)
                    let index: Set<WorkspacePath> = [document, realDocument]
                    XCTAssertEqual(PathResolver.resolve(
                        document.address, currentDocument: nil, lastOpenedFolder: nil, roots: [lookalike, real], documents: index, folders: [lookalike, real]
                    ), .document(document))
                }
            }
        }
    }

    /// 改名、移动：下面各级跟着走，写法不变；只以同样的字开头的不动。
    func testRewriting() {
        let folder: WorkspacePath = "笔记/a:b", target: WorkspacePath = "iCloud://归档"
        XCTAssertEqual(("笔记/a:b/c/12:30.md" as WorkspacePath).rewritten(from: folder, to: target), "iCloud://归档/c/12:30.md")
        XCTAssertEqual(folder.rewritten(from: folder, to: target), target)
        XCTAssertNil(("笔记/a:b2/c.md" as WorkspacePath).rewritten(from: folder, to: target))
        XCTAssertNil(("笔记" as WorkspacePath).rewritten(from: folder, to: target))
    }

    func testListingOrderComparesNumbers() {
        let paths: [WorkspacePath] = ["库/第10章.md", "库/第2章.md", "库/第1章.md"]
        XCTAssertEqual(paths.sortedForListing(), ["库/第1章.md", "库/第2章.md", "库/第10章.md"])
        XCTAssertTrue(paths[1].isListed(before: paths[0]))
        XCTAssertFalse(paths[0].isListed(before: paths[0]))
    }

    /// 几处混在一起的，先后同文件面板的各节，和文件夹叫什么、开头写的是哪几个字母都没关系。
    func testListingOrderFollowsTheFilePanel() {
        let paths: [WorkspacePath] = ["External://2026/甲.md", "iCloud://2026/甲.md", "资料/甲.md", "Zoo/甲.md", "2026/甲.md", "iCloud://Zoo/甲.md"]
        let order: [WorkspaceScope] = [.local, .local, .local, .iCloud, .iCloud, .external]
        XCTAssertEqual(paths.sortedForListing().map(\.scope), order)
        XCTAssertEqual(paths.sorted().map(\.scope), order)
        XCTAssertTrue(paths[2].isListed(before: paths[1]))
        XCTAssertFalse(paths[0].isListed(before: paths[1]))
    }
}
