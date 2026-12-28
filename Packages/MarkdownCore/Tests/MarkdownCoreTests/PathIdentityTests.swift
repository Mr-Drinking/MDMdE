// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

final class PathIdentityTests: XCTestCase {
    func testNFCAndCaseNormalization() {
        let nfc: WorkspacePath = "笔记/café.md"
        let nfd: WorkspacePath = "笔记/cafe\u{0301}.md"
        XCTAssertEqual(nfc, nfd)
        XCTAssertFalse(nfc.isSpelledLike(nfd))
        XCTAssertEqual(("笔记/README.md" as WorkspacePath).folded, ("笔记/readme.md" as WorkspacePath).folded)
        XCTAssertNotEqual("笔记/README.md" as WorkspacePath, "笔记/readme.md")
        XCTAssertNotEqual(("笔记/a.md" as WorkspacePath).folded, ("iCloud://笔记/a.md" as WorkspacePath).folded, "在哪一处照样分")
        XCTAssertEqual(PathIdentity.canonicalKeyTrimmingSlashes("/笔记/Cafe\u{0301}.md/"), PathIdentity.canonicalKeyTrimmingSlashes("笔记/CAFÉ.md"))
        XCTAssertEqual(FavoriteSyncKey.identity(ofCanonicalPath: "/笔记/Cafe\u{0301}.md/"), PathIdentity.canonicalKeyTrimmingSlashes("笔记/café.md"))
    }

    func testDiskPathNormalizationAndCaseOnlyDetection() {
        let a = URL(fileURLWithPath: "/private/var/mobile/笔记/cafe\u{0301}.md")
        let b = URL(fileURLWithPath: "/var/mobile/笔记/CAFÉ.md/")
        let c = URL(fileURLWithPath: "/var/mobile/归档/café.md")
        XCTAssertTrue(PathIdentity.isCaseOrNFCOnlyChange(from: a, to: b))
        XCTAssertFalse(PathIdentity.isCaseOrNFCOnlyChange(from: a, to: c))
        XCTAssertEqual(PathIdentity.normalizeFilePath("/private/var/mobile/a/"), "/var/mobile/a")
        XCTAssertEqual(PathIdentity.normalizeFilePath("/"), "/")
        XCTAssertEqual(ICloudWorkspaceRules.normalizeFilePath("/private/var/mobile/a/"), PathIdentity.normalizeFilePath("/private/var/mobile/a/"))
    }

    func testPrefixMatchingAndRewriteRespectBoundariesAndNFC() {
        let inside: WorkspacePath = "笔记/cafe\u{0301}/一.md", beside: WorkspacePath = "笔记/日记本.md", folder: WorkspacePath = "笔记/子"
        XCTAssertTrue(inside.isSameOrDescendant(of: "笔记/café"))
        XCTAssertFalse(beside.isSameOrDescendant(of: "笔记/日记"))
        XCTAssertTrue(("笔记/子/a.md" as WorkspacePath).isDescendant(of: folder))
        XCTAssertFalse(folder.isDescendant(of: folder))
        XCTAssertFalse(folder.isSameOrDescendant(of: "iCloud://笔记"), "别处有同名的也不算")
        XCTAssertTrue(PathIdentity.isSameOrDescendant("/a/cafe\u{0301}/b", of: "/a/café"))
        XCTAssertTrue(PathIdentity.isSameOrDescendant("/a/b", of: "/"))
        XCTAssertFalse(PathIdentity.isSameOrDescendant("/ab", of: "/a"))
        XCTAssertFalse(PathIdentity.isSameOrDescendant("/a", of: ""))

        let mappings: [WorkspacePath: WorkspacePath] = ["笔记/café": "归档/咖啡", "归档/咖啡": "最终"]
        XCTAssertEqual(inside.rewritten(using: mappings), "归档/咖啡/一.md")
        XCTAssertNil(beside.rewritten(using: mappings))
    }

    /// 名字以单独的附标、零宽连接符、变体选择符开头的，和前面的 `/`、`iCloud:` 粘成一个 `Character`，照样切得开、认得出在哪一处。
    /// 切不开的话，整个文件夹改名、移动、删除时会漏掉它，里面打开着的稿就跟不上。
    func testNamesThatStickToTheSlash() {
        for mark in ["\u{301}", "\u{200D}", "\u{FE0F}", "\u{20E3}", "\u{338}", "\u{903}"] {
            let name = mark + "甲.md", folder = mark + "夹"
            for scope in WorkspaceScope.allCases {
                let place = WorkspacePath(scope), root = WorkspacePath(ShownPath(scope, [folder])), path = root.appending(folder).appending(name)
                XCTAssertEqual(WorkspacePath(stored: path.stored), path)
                XCTAssertEqual(path.name, name)
                XCTAssertEqual(root.shown.name, folder)
                XCTAssertEqual(path.parent, root.appending(folder))
                XCTAssertEqual(path.root, root)
                XCTAssertEqual(path.pathInRoot, "\(folder)/\(name)")
                XCTAssertEqual(path.ancestors, [root.appending(folder), root])
                XCTAssertEqual(path.inner, "\(folder)/\(folder)/\(name)")
                XCTAssertEqual(path.address, "\(scope.prefix)\(folder)/\(folder)/\(name)")
                XCTAssertTrue(path.isMarkdown)
                // 按字节核对：`String` 的比较把写法不同的也算一样
                XCTAssertEqual(Array(path.name.utf8), Array(name.utf8))

                XCTAssertTrue(path.isDescendant(of: root))
                XCTAssertTrue(path.isSameOrDescendant(of: root.appending(folder)))
                XCTAssertFalse(path.isDescendant(of: root.appending(mark)))
                XCTAssertFalse(WorkspacePath(ShownPath(scope, [folder + mark])).isSameOrDescendant(of: root))
                XCTAssertEqual(path.rewritten(from: root, to: "新"), "新/\(folder)/\(name)")
                XCTAssertEqual(path.rewritten(using: [root.appending(folder): place.appending("新")]), place.appending("新").appending(name))
                let shelf = place.appending("库")
                XCTAssertEqual(
                    shelf.appending(mark + "ABC").appending("x.md").canonicalizingExistingAncestors(in: [shelf, shelf.appending(mark + "abc")]),
                    shelf.appending(mark + "abc").appending("x.md")
                )

                // 链接、地址栏
                for link in ["./\(name)", "/\(folder)/\(name)", "\(scope.prefix)\(folder)/\(folder)/\(name)", "../\(folder)/\(name)"] {
                    XCTAssertEqual(WorkspacePath.resolveLink(link, from: root.appending(folder).appending("稿.md")), path, link)
                }
                XCTAssertEqual(LinkAddress.relativeNames(from: root.appending("稿.md"), to: path), [folder, name])
                XCTAssertEqual(AddressInput(scope.prefix.lowercased() + folder), AddressInput(link: scope.prefix + folder))
                XCTAssertEqual(
                    PathResolver.resolve(
                        path.address, currentDocument: nil, lastOpenedFolder: nil, roots: [root], documents: [path], folders: [root, root.appending(folder)]
                    ), .document(path)
                )
            }
            XCTAssertEqual(ICloudFavoriteCodec.path(forCanonicalPath: "\(folder)/\(name)", roots: []), "iCloud://\(folder)/\(name)")
            // 冒号后面粘着附标，照样是冒号：没编码的是网址的协议，编过码的只是名字，绕不到另一处去
            XCTAssertNil(WorkspacePath.resolveLink("iCloud:\(folder)/甲.md", from: "库/稿.md"))
            XCTAssertEqual(WorkspacePath.resolveLink("iCloud%3A\(folder)/甲.md", from: "库/稿.md"), WorkspacePath(.local, ["库", "iCloud:\(folder)", "甲.md"]))
            XCTAssertEqual(LinkAddress.relative(["a:\(name)"]), "a%3A\(name)")
            // 斜杠后面粘着附标，照样是斜杠：名字里不能藏着下一级
            for raw in ["a/\(name)", "/\(name)"] {
                XCTAssertFalse(FileTreeCreateRules.isValidItemName(raw), raw)
                XCTAssertNil(AssetFolderRules.validatedFolderName(raw), raw)
            }
            // 没下载的 iCloud 占位符，点后面就是附标
            XCTAssertEqual(ICloudPlaceholder.realFileName(fromPlaceholderName: ".\(name).icloud").map { Array($0.utf8) }, Array(name.utf8))
            XCTAssertFalse(FileTreeCreateRules.isValidItemName(".\(name)"))
        }
    }

    func testDictionaryLookupUsesIdentityKey() {
        var table: [WorkspacePath: String] = [:]
        table["笔记/cafe\u{0301}.md"] = "doc-1"
        XCTAssertEqual(table["笔记/café.md"], "doc-1")
        XCTAssertNil(table["笔记/CAFÉ.md"])

        var insensitive: [WorkspacePath.Folded: String] = [:]
        insensitive[("笔记/Cafe\u{0301}.md" as WorkspacePath).folded] = "fav-1"
        XCTAssertEqual(insensitive[("笔记/café.md" as WorkspacePath).folded], "fav-1")
    }
}
