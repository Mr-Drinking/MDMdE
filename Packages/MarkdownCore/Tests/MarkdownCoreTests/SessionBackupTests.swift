// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

@available(macOS 14, iOS 17, *)
@MainActor
final class SessionBackupTests: XCTestCase {
    let id = UUID()
    let url = URL(fileURLWithPath: "/local/备份.md")
    lazy var directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    lazy var store = SessionBackups(storage: BackupDirectory(directory))

    override func setUp() async throws {
        let folder = directory
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    }

    func sample(_ revision: Int = 1, text: String = "e\u{301}\r\n\n") -> SessionBackup {
        SessionBackup(id: id, revision: revision, text: text, logicalPath: "备份.md",
                      origin: .init(url: url, fileID: "1"), fingerprint: SessionBackup.digest(Data("原文".utf8)),
                      legacyEncoding: nil, detached: false, tabIDs: [UUID()])
    }

    func testInterruptedWrite() async throws {
        let first = sample()
        let saved = await store.write(first).value
        XCTAssertTrue(saved)
        let partial = directory.appendingPathComponent(id.uuidString + ".tmp")
        try Data([1, 2]).write(to: partial)
        let next = SessionBackups(storage: BackupDirectory(directory))
        let scan = await next.list()
        let found = try XCTUnwrap(scan.first)
        XCTAssertEqual(found.tabIDs, first.tabIDs)
        XCTAssertEqual(Data(found.text.utf8), Data(first.text.utf8))
        XCTAssertEqual(found.id, first.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        #if os(iOS) || os(macOS)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        #endif
    }

    func testUnreadable() async throws {
        var errors: [SessionBackups.Issue] = []
        store.onIssue = { errors.append($0) }
        _ = await store.write(sample()).value
        let file = directory.appendingPathComponent(id.uuidString + ".json")
        let bad = Data("损坏".utf8)
        try bad.write(to: file)
        for _ in 0..<2 {
            let found = await store.list()
            XCTAssertTrue(found.isEmpty)
        }
        XCTAssertEqual(errors, [.unreadable])
        _ = await store.write(sample(2)).value
        await store.remove(id, through: 2).value
        XCTAssertEqual(try Data(contentsOf: file), bad)
    }

    func testNewerRevision() async throws {
        _ = store.write(sample())
        _ = store.write(sample(3, text: "新字"))
        _ = store.write(sample(2))
        await store.remove(id, through: 2).value
        let scan = await store.list()
        XCTAssertEqual(scan.first?.text, "新字")
        await store.remove(id, through: 3).value
        let after = await store.list()
        XCTAssertTrue(after.isEmpty)
    }

    func testIdentity() {
        let generation = UUID()
        let origin = BackupOrigin(url: url, fileID: "1", account: Data([1]), generation: generation)
        XCTAssertTrue(origin.matches(origin))
        XCTAssertFalse(origin.matches(.init(url: url, fileID: "1", account: Data([2]), generation: generation)))
        XCTAssertFalse(origin.matches(.init(url: url, fileID: "1", account: Data([1]), generation: UUID())))
        XCTAssertFalse(origin.matches(.init(url: url, fileID: "1", generation: generation)))
        XCTAssertFalse(origin.matches(.init(url: url, fileID: "2", account: Data([1]), generation: generation)))
        XCTAssertFalse(origin.matches(nil))
        XCTAssertFalse(origin.matches(sample().origin))
    }

    func testAlreadySaved() {
        let draft = sample(text: "改完")
        XCTAssertEqual(draft.recovery(disk: Data("改完\n".utf8)), .alreadySaved)
        XCTAssertEqual(draft.recovery(disk: Data("原文".utf8)), .resume)
        XCTAssertEqual(draft.recovery(disk: Data("另改".utf8)), .conflict)
        XCTAssertEqual(draft.recovery(disk: nil), .readOnly)
    }
}
