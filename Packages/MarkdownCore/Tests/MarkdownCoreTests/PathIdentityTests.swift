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
