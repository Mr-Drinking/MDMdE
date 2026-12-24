// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
import XCTest

final class TabThumbnailFilesTests: XCTestCase {
    private var folder: URL!
    private var files: TabThumbnailFiles!
    private let a = UUID(), b = UUID()

    override func setUpWithError() throws {
        // 文件夹自己不建：第一次存时才有
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("TabThumbnails-\(UUID().uuidString)", isDirectory: true)
        files = TabThumbnailFiles(folder: folder)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    private func content(_ tab: UUID, _ document: String) -> String? {
        files.items(for: [tab: .document(document)])[tab].flatMap { try? String(contentsOf: $0.url, encoding: .utf8) }
    }

    func testSavedPictureComesBackForTheSamePage() throws {
        files.save(Data("甲".utf8), tab: a, page: .document("Workspace/斟酌笔记/稿.md"), isDark: true)
        files.save(Data("乙".utf8), tab: b, page: .document("Workspace/斟酌笔记/稿.md"), isDark: false)
        let found = files.items(for: [a: .document("Workspace/斟酌笔记/稿.md"), b: .document("Workspace/斟酌笔记/稿.md")])
        XCTAssertEqual(found.count, 2, "同一篇开在两个标签页里，各有各的画面")
        XCTAssertEqual(found[a]?.isDark, true)
        XCTAssertEqual(found[b]?.isDark, false)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(found[a]).url, encoding: .utf8), "甲")
    }

    /// 标签页换到了别的文稿（离开前没来得及存新的、换了账号被清成起始页）：原来那张不能拿来用。
    func testPictureOfAnotherDocumentIsNotUsed() {
        files.save(Data("甲".utf8), tab: a, page: .document("iCloud/稿.md"), isDark: false)
        XCTAssertTrue(files.items(for: [a: .document("iCloud/另一篇.md")]).isEmpty)
        XCTAssertTrue(files.items(for: [b: .document("iCloud/稿.md")]).isEmpty, "别的标签页也不借用")
        XCTAssertTrue(files.items(for: [a: .document("iCloud/稿.MD")]).isEmpty, "按字节认路径")
    }

    /// 同一个标签页在原位换成同一篇的另一种页：画面不一样，不能混用。
    func testPictureOfAnotherKindOfPageIsNotUsed() {
        let pages: [TabPage] = [.document("稿.md"), .preview("稿.md"), .splitPreview("稿.md")]
        for page in pages {
            files.save(Data("画面".utf8), tab: a, page: page, isDark: false)
            for other in pages { XCTAssertEqual(files.items(for: [a: other])[a] != nil, other == page, "拍的是\(page)，取\(other)") }
        }
        XCTAssertEqual(names.count, 1)
    }

    func testNewPictureReplacesTheOldOne() {
        files.save(Data("旧".utf8), tab: a, page: .document("稿.md"), isDark: false)
        files.save(Data("别的标签页".utf8), tab: b, page: .document("稿.md"), isDark: false)
        files.save(Data("新".utf8), tab: a, page: .document("稿.md"), isDark: true)
        XCTAssertEqual(content(a, "稿.md"), "新")
        files.save(Data("换了一篇".utf8), tab: a, page: .document("另一篇.md"), isDark: true)
        XCTAssertNil(content(a, "稿.md"))
        XCTAssertEqual(content(a, "另一篇.md"), "换了一篇")
        XCTAssertEqual(content(b, "稿.md"), "别的标签页")
        XCTAssertEqual(names.count, 2, "一个标签页只留一张")
    }

    func testRemovingATabKeepsTheOthers() {
        files.save(Data("甲".utf8), tab: a, page: .document("稿.md"), isDark: false)
        files.save(Data("乙".utf8), tab: b, page: .document("稿.md"), isDark: false)
        files.remove(tab: a)
        XCTAssertNil(content(a, "稿.md"))
        XCTAssertEqual(content(b, "稿.md"), "乙")
    }

    /// 文稿改了名还是那一篇：文件跟着换名，别的标签页的不动。没有的、已经占着的都不出错。
    func testRenamedDocumentKeepsItsPicture() {
        files.save(Data("甲".utf8), tab: a, page: .document("旧/稿.md"), isDark: true)
        files.save(Data("乙".utf8), tab: b, page: .document("旧/稿.md"), isDark: false)
        files.rename(tab: a, from: .document("旧/稿.md"), to: .document("新/稿.md"))
        XCTAssertEqual(content(a, "新/稿.md"), "甲")
        XCTAssertEqual(files.items(for: [a: .document("新/稿.md")])[a]?.isDark, true)
        XCTAssertNil(content(a, "旧/稿.md"))
        XCTAssertEqual(content(b, "旧/稿.md"), "乙")
        files.rename(tab: UUID(), from: .document("旧/稿.md"), to: .document("新/稿.md"))
        XCTAssertEqual(names.count, 2)
    }

    /// 重开 App 时清一遍：关掉了的、停在别处的、不认识的都不留。
    func testKeepOnlyDropsEverythingElse() throws {
        files.save(Data("甲".utf8), tab: a, page: .document("稿.md"), isDark: false)
        files.save(Data("乙".utf8), tab: b, page: .document("旧稿.md"), isDark: false)
        files.save(Data("关掉了".utf8), tab: UUID(), page: .document("稿.md"), isDark: false)
        try Data("写到一半".utf8).write(to: folder.appendingPathComponent("说不清.tmp"))
        files.keepOnly([a: .document("稿.md"), b: .document("新稿.md")])
        XCTAssertEqual(content(a, "稿.md"), "甲")
        XCTAssertEqual(names.count, 1)
    }

    /// 文件名里看不出是哪一篇，也不会因为路径太长存不下。
    func testLongPathsFitInAFileName() {
        let path = "Workspace/" + Array(repeating: "很长的文件夹名字", count: 40).joined(separator: "/") + "/稿.md"
        files.save(Data("甲".utf8), tab: a, page: .document(path), isDark: false)
        XCTAssertEqual(content(a, path), "甲")
        XCTAssertFalse(names.joined().contains("稿"))
    }

    /// 存不下、文件夹不在：只是没有画面，不出错。
    func testFailuresLeaveNoPicture() throws {
        XCTAssertTrue(files.items(for: [a: .document("稿.md")]).isEmpty)
        files.remove(tab: a)
        files.keepOnly([:])
        // 同名的已经是个文件，文件夹建不出来
        try Data().write(to: folder)
        files.save(Data("甲".utf8), tab: a, page: .document("稿.md"), isDark: false)
        XCTAssertTrue(files.items(for: [a: .document("稿.md")]).isEmpty)
    }
}
