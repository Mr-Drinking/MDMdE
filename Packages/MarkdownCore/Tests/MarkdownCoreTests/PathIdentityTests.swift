// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

final class PathIdentityTests: XCTestCase {
    func testNFCAndCaseNormalization() {
        let nfc = "笔记/café.md"
        let nfd = "笔记/cafe\u{0301}.md"
        XCTAssertEqual(PathIdentity(nfc, caseSensitive: true), PathIdentity(nfd, caseSensitive: true))
        XCTAssertEqual(PathIdentity("笔记/README.md", caseSensitive: false), PathIdentity("笔记/readme.md", caseSensitive: false))
        XCTAssertNotEqual(PathIdentity("笔记/README.md", caseSensitive: true), PathIdentity("笔记/readme.md", caseSensitive: true))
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
        XCTAssertTrue(PathIdentity.matches("笔记/cafe\u{0301}/一.md", prefix: "笔记/café"))
        XCTAssertFalse(PathIdentity.matches("笔记/日记本.md", prefix: "笔记/日记"))
        XCTAssertTrue(PathIdentity.isStrictDescendant("笔记/子/a.md", of: "笔记/子"))
        XCTAssertFalse(PathIdentity.isStrictDescendant("笔记/子", of: "笔记/子"))
        XCTAssertTrue(PathIdentity.matches("/a/b", prefix: "/"))
        XCTAssertTrue(PathIdentity.isStrictDescendant("/a/b", of: "/"))
        XCTAssertFalse(PathIdentity.isStrictDescendant("/", of: "/"))

        let mappings = ["笔记/café": "归档/咖啡", "归档/咖啡": "最终"]
        XCTAssertEqual(PathIdentity.rewritten("笔记/cafe\u{0301}/一.md", using: mappings), "归档/咖啡/一.md")
        XCTAssertNil(PathIdentity.rewritten("笔记/日记本.md", using: mappings))
    }

    /// 名字以单独的附标、零宽连接符、变体选择符开头的，和前面的 `/`、`iCloud:` 粘成一个 `Character`，照样切得开、认得出在哪一处。
    /// 切不开的话，整个文件夹改名、移动、删除时会漏掉它，里面打开着的稿就跟不上。
    func testNamesThatStickToTheSlash() {
        for mark in ["\u{301}", "\u{200D}", "\u{FE0F}", "\u{20E3}", "\u{338}", "\u{903}"] {
            let name = mark + "甲.md", folder = mark + "夹"
            for (scope, place) in [("", WorkspaceDisplayScope.workspace), ("iCloud:", .iCloud), ("External:", .external)] {
                let root = scope + folder, path = "\(root)/\(folder)/\(name)"
                XCTAssertEqual(WorkspacePath.name(of: path), name)
                XCTAssertEqual(WorkspacePath.name(of: root), folder)
                XCTAssertEqual(WorkspacePath.parent(of: path), "\(root)/\(folder)")
                XCTAssertEqual(WorkspacePath.workspace(of: path), root)
                XCTAssertEqual(WorkspacePath.relative(path), "\(folder)/\(name)")
                XCTAssertEqual(WorkspacePath.ancestors(of: path), ["\(root)/\(folder)", root])
                XCTAssertEqual(WorkspacePath.displayScope(of: path), place)
                XCTAssertEqual(WorkspacePath.stripScopePrefix(path), "\(folder)/\(folder)/\(name)")
                XCTAssertEqual(WorkspacePath.displayPath(of: path), "\(place.prefix)\(folder)/\(folder)/\(name)")
                XCTAssertEqual(WorkspacePath.isICloudContainerPath(root), place == .iCloud)
                XCTAssertTrue(WorkspacePath.isMarkdownFile(path))
                // 按字节核对：`String` 的比较把写法不同的也算一样
                XCTAssertEqual(Array(WorkspacePath.name(of: path).utf8), Array(name.utf8))

                XCTAssertTrue(PathIdentity.isStrictDescendant(path, of: root))
                XCTAssertTrue(PathIdentity.matches(path, prefix: "\(root)/\(folder)", caseSensitive: false))
                XCTAssertFalse(PathIdentity.isStrictDescendant(path, of: "\(root)/"  + mark))
                XCTAssertFalse(PathIdentity.matches(root + mark, prefix: root))
                XCTAssertEqual(WorkspacePathMigration.rewritten(path, from: root, to: "新"), "新/\(folder)/\(name)")
                XCTAssertEqual(WorkspacePathMigration.rewritten(path, using: ["\(root)/\(folder)": "\(scope)新"]), "\(scope)新/\(name)")
                XCTAssertEqual(
                    WorkspacePath.canonicalizingExistingAncestors(of: "\(scope)库/\(mark)ABC/x.md", folders: ["\(scope)库", "\(scope)库/\(mark)abc"]),
                    "\(scope)库/\(mark)abc/x.md"
                )

                // 链接、地址栏
                for link in ["./\(name)", "/\(folder)/\(name)", "\(place.prefix)\(folder)/\(folder)/\(name)", "../\(folder)/\(name)"] {
                    XCTAssertEqual(WorkspacePath.resolveLink(link, from: "\(root)/\(folder)/稿.md"), path, link)
                }
                XCTAssertEqual(LinkAddress.relativePath(from: "\(root)/稿.md", to: path), "\(folder)/\(name)")
                XCTAssertEqual(AddressInput(place.prefix.lowercased() + folder), AddressInput(link: place.prefix + folder))
                XCTAssertEqual(
                    PathResolver.resolve(
                        WorkspacePath.displayPath(of: path), currentDocument: nil, lastOpenedFolder: nil, workspaceNames: [root], documents: [path], folders: [root, "\(root)/\(folder)"]
                    ), .document(path)
                )
            }
            XCTAssertEqual(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "\(folder)/\(name)", roots: []), "iCloud:\(folder)/\(name)")
            // 冒号、斜杠后面粘着附标，照样是冒号、斜杠：编过码的 `iCloud:` 不能绕到另一处去，名字里不能藏着下一级
            XCTAssertNil(WorkspacePath.resolveLink("iCloud%3A\(folder)/甲.md", from: "库/稿.md"))
            XCTAssertNil(WorkspacePath.resolveLink("Local://库/a%3A\(name)", from: "库/稿.md"))
            XCTAssertTrue(WorkspacePath.hasColonInName("a%3A\(name)"))
            for raw in ["a/\(name)", "a:\(name)", "/\(name)"] {
                XCTAssertFalse(FileTreeCreateRules.isValidItemName(raw), raw)
                XCTAssertNil(AssetFolderRules.validatedFolderName(raw), raw)
            }
            XCTAssertNil(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "a:\(name)", roots: []))
            // 没下载的 iCloud 占位符，点后面就是附标
            XCTAssertEqual(ICloudPlaceholder.realFileName(fromPlaceholderName: ".\(name).icloud").map { Array($0.utf8) }, Array(name.utf8))
            XCTAssertFalse(FileTreeCreateRules.isValidItemName(".\(name)"))
        }
    }

    func testDictionaryLookupUsesIdentityKey() {
        var table: [PathIdentity: String] = [:]
        table[PathIdentity("笔记/cafe\u{0301}.md", caseSensitive: true)] = "doc-1"
        XCTAssertEqual(table[PathIdentity("笔记/café.md", caseSensitive: true)], "doc-1")
        XCTAssertNil(table[PathIdentity("笔记/CAFÉ.md", caseSensitive: true)])

        var insensitive: [PathIdentity: String] = [:]
        insensitive[PathIdentity("笔记/Cafe\u{0301}.md", caseSensitive: false)] = "fav-1"
        XCTAssertEqual(insensitive[PathIdentity("笔记/café.md", caseSensitive: false)], "fav-1")
    }
}
