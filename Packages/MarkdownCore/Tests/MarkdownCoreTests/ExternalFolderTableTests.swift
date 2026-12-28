// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 外部文件夹的挂载表：编号不变，名字只在挂上、重新选的时候定，读不出不当成空（ADR-007「外部文件夹」）。
final class ExternalFolderTableTests: XCTestCase {
    private func table(_ folderNames: String...) -> (ExternalFolderTable, [UUID]) {
        var table = ExternalFolderTable()
        let ids = folderNames.map { _ in UUID() }
        for (id, name) in zip(ids, folderNames) { table.pick(id, folderName: name, bookmark: Data(name.utf8)) }
        return (table, ids)
    }

    func testSameNamedFoldersAreNumberedInOrder() {
        XCTAssertEqual(table("资料", "笔记", "资料", "资料").0.rows.map(\.name), ["资料", "笔记", "资料 2", "资料 3"])
        XCTAssertEqual(table("Notes", "notes", "notes 2").0.rows.map(\.name), ["Notes", "notes 2", "notes 2 2"], "不区分大小写")
        XCTAssertEqual(table("", "").0.rows.map(\.name), ["外部文件夹", "外部文件夹 2"])
    }

    /// 文稿里写着名字：别的文件夹移除、改名，名字一个都不动。让出来的名字给以后新挂的。
    func testNamesDoNotFollowOtherFolders() {
        var (table, ids) = table("Documents", "Documents", "Documents")
        table.remove(ids[0])
        XCTAssertEqual(table.rows.map(\.name), ["Documents 2", "Documents 3"])
        table.pick(ids[2], folderName: "资料", bookmark: Data())
        XCTAssertEqual(table.rows.map(\.name), ["Documents 2", "资料"])
        table.pick(UUID(), folderName: "Documents", bookmark: Data())
        XCTAssertEqual(table.rows.map(\.name), ["Documents 2", "资料", "Documents"])
        XCTAssertEqual(table.rows.prefix(2).map(\.id), Array(ids.dropFirst()))
    }

    /// 再选一次：文件夹自己改了名的跟上，没改的不动，哪怕前面的已经移除、不用再带序号了。
    func testPickingAgainOnlyFollowsTheFoldersOwnName() {
        var (table, ids) = table("Documents", "Documents")
        table.remove(ids[0])
        table.pick(ids[1], folderName: "Documents", bookmark: Data("新的".utf8))
        XCTAssertEqual(table[ids[1]]?.name, "Documents 2")
        XCTAssertEqual(table[ids[1]]?.bookmark, Data("新的".utf8))
        // 本来就叫「笔记 2」的改成了「笔记」，不是去掉序号
        table.pick(ids[1], folderName: "笔记 2", bookmark: Data())
        XCTAssertEqual(table[ids[1]]?.name, "笔记 2")
        table.pick(ids[1], folderName: "笔记", bookmark: Data())
        XCTAssertEqual(table[ids[1]]?.name, "笔记")
        XCTAssertEqual(table.rows.map(\.id), [ids[1]])
    }

    func testSavedTableComesBack() throws {
        var (table, ids) = table("Documents", "Documents", "10:30 资料")
        table.remove(ids[0])
        let data = try XCTUnwrap(table.encode())
        let (loaded, isComplete) = ExternalFolderTable.decode(data)
        XCTAssertEqual(loaded, table)
        XCTAssertTrue(isComplete)
        XCTAssertEqual(loaded.encode(), data, "没变的写出来也一样")
        var again = loaded
        again.pick(ids[1], folderName: "Documents", bookmark: table.rows[0].bookmark)
        XCTAssertEqual(again, table, "文件夹自己叫什么也记着")
    }

    /// 0.6.2 存下的：名字没有去重，冒号写成斜杠。编号照旧，名字换成现在的写法，换过一次就定了。
    func testTableSavedByAnEarlierVersion() throws {
        let ids = (0..<5).map { _ in UUID() }
        let saved = zip(ids, ["Documents", "Documents", "10/30 资料", "10:30 资料", ""]).map { id, name in
            ["id": id.uuidString, "displayName": name, "bookmarkData": Data([1, 2]).base64EncodedString()]
        }
        var (table, isComplete) = ExternalFolderTable.decode(try JSONSerialization.data(withJSONObject: saved))
        XCTAssertTrue(isComplete)
        XCTAssertEqual(table.rows.map(\.id), ids)
        XCTAssertEqual(table.rows.map(\.name), ["Documents", "Documents 2", "10:30 资料", "10:30 资料 2", "外部文件夹"])
        XCTAssertEqual(table.rows.map(\.bookmark), Array(repeating: Data([1, 2]), count: 5))
        table.remove(ids[0])
        XCTAssertEqual(ExternalFolderTable.decode(table.encode()).table.rows.map(\.name), ["Documents 2", "10:30 资料", "10:30 资料 2", "外部文件夹"])
        table.pick(ids[1], folderName: "Documents", bookmark: Data())
        XCTAssertEqual(table[ids[1]]?.name, "Documents 2")
    }

    /// 读不出、读不全的说得出来，读得出的行留着；从没存过、存着空的不算。
    func testUnreadableTableIsNotEmpty() throws {
        let (table, ids) = table("资料", "笔记")
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(table.encode())) as? [Any])
        rows.insert(["id": UUID().uuidString, "以后的写法": 1], at: 1)
        for (data, ids, isComplete) in [
            (try JSONSerialization.data(withJSONObject: rows), ids, false), (try JSONSerialization.data(withJSONObject: ["rows": rows]), [], false),
            (Data("坏了".utf8), [], false), (Data(), [], false), (nil, [], true), (Data("[]".utf8), [], true),
        ] as [(Data?, [UUID], Bool)] {
            let found = ExternalFolderTable.decode(data)
            XCTAssertEqual(found.table.rows.map(\.id), ids)
            XCTAssertEqual(found.isComplete, isComplete, data.map { String(decoding: $0, as: UTF8.self) } ?? "没存过")
        }
    }
}
