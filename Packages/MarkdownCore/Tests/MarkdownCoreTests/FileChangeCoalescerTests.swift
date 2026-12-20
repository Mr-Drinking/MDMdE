// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

final class FileChangeCoalescerTests: XCTestCase {
    func testDeleteThenAddBecomesForcedUpdate() {
        let events = [
            FileChange(path: "笔记/a.md", kind: .deleted),
            FileChange(path: "笔记/a.md", kind: .added),
        ]
        let result = FileChangeCoalescer.coalesce(events)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].path, "笔记/a.md")
        XCTAssertEqual(result[0].kind, .updated)
        XCTAssertTrue(result[0].forceDiskCheck)
    }

    func testAddThenDeleteCancelsOut() {
        let events = [
            FileChange(path: "笔记/a.md", kind: .added),
            FileChange(path: "笔记/a.md", kind: .deleted),
        ]
        XCTAssertTrue(FileChangeCoalescer.coalesce(events).isEmpty)
    }

    func testDeleteThenUpdateBecomesForcedUpdate() {
        let events = [
            FileChange(path: "笔记/a.md", kind: .deleted),
            FileChange(path: "笔记/a.md", kind: .updated),
        ]
        let result = FileChangeCoalescer.coalesce(events)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].kind, .updated)
        XCTAssertTrue(result[0].forceDiskCheck)
    }

    func testFolderDeletionFoldsDescendantsButKeepsSiblings() {
        let events = [
            FileChange(path: "笔记/旧/a.md", kind: .updated),
            FileChange(path: "笔记/旧", kind: .deleted, isDirectory: true),
            FileChange(path: "笔记/旧/子/b.md", kind: .deleted),
            FileChange(path: "笔记/旧的.md", kind: .deleted),
        ]
        let result = FileChangeCoalescer.coalesce(events)
        XCTAssertEqual(result.map(\.path), ["笔记/旧", "笔记/旧的.md"])
        XCTAssertEqual(result.map(\.kind), [.deleted, .deleted])
        XCTAssertTrue(result[0].isDirectory)
    }

    func testRecreatedFolderAfterDeletionKeepsNewChild() {
        let events = [
            FileChange(path: "笔记/旧/a.md", kind: .deleted),
            FileChange(path: "笔记/旧", kind: .deleted, isDirectory: true),
            FileChange(path: "笔记/旧", kind: .added, isDirectory: true),
            FileChange(path: "笔记/旧/new.md", kind: .added),
        ]
        let result = FileChangeCoalescer.coalesce(events)
        XCTAssertEqual(result.map(\.path), ["笔记/旧", "笔记/旧/new.md"])
        XCTAssertEqual(result.map(\.kind), [.updated, .added])
    }

    func testNFCEquivalentEventsCoalesceAndSessionEventStaysIsolated() {
        let sessionID = SessionID()
        let movedURL = URL(fileURLWithPath: "/local/笔记/乙.md")
        let events = [
            FileChange(path: "笔记/cafe\u{0301}.md", kind: .deleted, movedToURL: movedURL, sourceSessionID: sessionID),
            FileChange(path: "笔记/café.md", kind: .added),
            FileChange(path: "笔记/x.md", kind: .deleted),
            FileChange(path: "笔记/x.md", kind: .deleted),
        ]
        let result = FileChangeCoalescer.coalesce(events)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result[0].sourceSessionID, sessionID)
        XCTAssertEqual(result[0].movedToURL, movedURL)
        XCTAssertEqual(result[0].kind, .deleted)
        XCTAssertEqual(result[1].kind, .added)
        XCTAssertNil(result[1].sourceSessionID)
        XCTAssertEqual(result[2].path, "笔记/x.md")
        XCTAssertEqual(result[2].kind, .deleted)
    }

    func testDiffSkipsIgnoredAndDetectsCaseOrNFCOnlyRename() {
        let diff = FileChangeCoalescer.diff(
            oldFiles: ["笔记/a.md", "笔记/cafe\u{0301}.md", "iCloud:云.md"],
            oldFolders: ["笔记"],
            newFiles: ["笔记/A.md", "笔记/café.md", "笔记/new.md"],
            newFolders: ["笔记"],
            ignoringDeleted: { WorkspacePath.isICloudContainerPath($0) }
        )
        XCTAssertEqual(diff.caseOrNFCRenames["笔记/a.md"], "笔记/A.md")
        XCTAssertEqual(diff.caseOrNFCRenames["笔记/cafe\u{0301}.md"], "笔记/café.md")
        XCTAssertFalse(diff.changes.contains { $0.path == "iCloud:云.md" })
        XCTAssertFalse(diff.changes.contains { $0.path == "笔记/a.md" && $0.kind == .deleted })
        XCTAssertTrue(diff.changes.contains { $0.path == "笔记/new.md" && $0.kind == .added })
    }

    @MainActor
    func testChannelCoalescesAndDispatchesToSubscribers() {
        let channel = FileChangeChannel()
        var received: [FileChangeBatch] = []
        let token = channel.subscribe { received.append($0) }
        channel.publish(FileChangeBatch(changes: [
            FileChange(path: "a.md", kind: .added),
            FileChange(path: "a.md", kind: .deleted),
        ]))
        XCTAssertTrue(received.isEmpty)

        channel.publish(FileChangeBatch(changes: [
            FileChange(path: "b.md", kind: .deleted),
            FileChange(path: "b.md", kind: .added),
        ]))
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].changes.map(\.kind), [.updated])

        channel.unsubscribe(token)
        channel.publish(FileChangeBatch(changes: [FileChange(path: "c.md", kind: .added)]))
        XCTAssertEqual(received.count, 1)
    }
}
