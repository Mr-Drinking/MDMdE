// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

@available(macOS 14, iOS 17, *)
@MainActor
final class ExternalMoveAndChannelTests: XCTestCase {
    private let copies = URL(fileURLWithPath: "/copies")

    @MainActor
    private final class World {
        let clock: ManualSessionClock
        let files: MemoryFileSystem
        let channel: FileChangeChannel
        let pool: SessionPool<DocumentSessionCore>
        var persistedSnapshots: [WorkspacePath: SavedViewportSnapshot] = [:]
        var cloudUnavailable = false
        var inaccessibleWorkspaces: Set<WorkspacePath> = []

        init(caseSensitive: Bool = true, snapshots: [WorkspacePath: SavedViewportSnapshot] = [:]) {
            clock = ManualSessionClock()
            files = MemoryFileSystem(caseSensitive: caseSensitive, clock: clock)
            channel = FileChangeChannel()
            var onPersist: (([WorkspacePath: SavedViewportSnapshot]) -> Void)?
            pool = SessionPool(workspace: files, files: files, snapshots: snapshots, fileChanges: channel) { next in
                onPersist?(next)
            }
            persistedSnapshots = snapshots
            onPersist = { [weak self] next in self?.persistedSnapshots = next }
            pool.isCloudUnavailableForSession = { [weak self] path in
                (self?.cloudUnavailable ?? false) && path.isInICloud
            }
            pool.isWorkspaceInaccessible = { [weak self] path in
                guard let self else { return false }
                return inaccessibleWorkspaces.contains(path.root)
            }
        }

        func open(_ name: String, text: String = "原文\n", cloud: Bool = false) async throws -> DocumentSessionCore {
            let path: WorkspacePath = cloud ? "iCloud://\(name).md" : "\(name).md"
            let url = try XCTUnwrap(files.candidateFileAddress(for: path))
            if !files.fileExists(at: url) { files.install(text, at: url) }
            let session = try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                DocumentSessionCore(
                    logicalPath: path,
                    document: MemoryDocument(fileURL: url, files: files),
                    files: files,
                    clock: clock
                )
            })
            await session.waitForOpening()
            XCTAssertTrue(session.isLoaded)
            return session
        }

        func openExact(_ path: WorkspacePath, text: String = "原文\n") async throws -> DocumentSessionCore {
            let url = try XCTUnwrap(files.candidateFileAddress(for: path))
            if !files.fileExists(at: url) { files.install(text, at: url) }
            let session = try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                DocumentSessionCore(
                    logicalPath: path,
                    document: MemoryDocument(fileURL: url, files: files),
                    files: files,
                    clock: clock
                )
            })
            await session.waitForOpening()
            XCTAssertTrue(session.isLoaded)
            return session
        }
    }

    // MARK: - 失败情况专项

    func testAtomicDeleteAndRecreateSameAndDifferentBytesDoNotDetach() async throws {
        // 相同字节：恢复编辑、不进入冲突、不断开
        let w1 = World()
        let same = try await w1.open("原子同")
        same.applyExternalBatchReplacement("本机草稿")
        try w1.files.deleteExternally(at: same.fileURL)
        await w1.clock.advance(by: 30)
        XCTAssertTrue(same.backing.isWriteBlocked, "判定期间必须暂停写盘，防止写回已删文件")
        XCTAssertFalse(same.isDetached)
        w1.files.install("原文\n", at: same.fileURL)
        await w1.clock.advance(by: 100)
        XCTAssertFalse(same.isDetached, "100ms内文件回来了，不算已移走或已删除")
        XCTAssertFalse(same.hasExternalConflict)
        XCTAssertFalse(same.backing.isWriteBlocked)
        let saved = await same.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(w1.files.text(at: same.fileURL), "本机草稿\n")

        // 不同字节且有未存改动：不覆盖、不断开、进冲突
        let w2 = World()
        let dirty = try await w2.open("原子异")
        dirty.applyExternalBatchReplacement("本机修改")
        try w2.files.deleteExternally(at: dirty.fileURL)
        await w2.clock.advance(by: 20)
        w2.files.install("外部新内容\n", at: dirty.fileURL)
        await w2.clock.advance(by: 100)
        await dirty.scheduleExternalModificationCheck(force: true).value
        XCTAssertFalse(dirty.isDetached)
        XCTAssertTrue(dirty.hasExternalConflict)
        XCTAssertEqual(w2.files.text(at: dirty.fileURL), "外部新内容\n")
        XCTAssertEqual(dirty.currentText, "本机修改")

        // 不同字节且无未存改动：自动重载
        let w3 = World()
        let clean = try await w3.open("原子净")
        try w3.files.deleteExternally(at: clean.fileURL)
        await w3.clock.advance(by: 20)
        w3.files.install("外部新版\n", at: clean.fileURL)
        await w3.clock.advance(by: 100)
        await clean.scheduleExternalModificationCheck(force: true).value
        XCTAssertFalse(clean.isDetached)
        XCTAssertEqual(clean.currentText, "外部新版\n")
    }

    func testICloudPlaceholderEvictionIsNotDeletion() async throws {
        let w = World()
        let draft = try await w.open("云稿", cloud: true)
        let url = draft.fileURL
        try w.files.deleteExternally(at: url)
        w.files.install("", at: url, placeholder: true)
        await w.clock.advance(by: 150)
        XCTAssertFalse(draft.isDetached, "iCloud回收本地副本变占位符不算删除")
        XCTAssertFalse(draft.backing.isWriteBlocked)
        XCTAssertTrue(w.pool.existingSession(for: draft.logicalPath) === draft)
    }

    func testICloudUnavailableAndInaccessibleParentDoNotMarkDeleted() async throws {
        let w = World()
        let cloud = try await w.open("云端", cloud: true)
        w.cloudUnavailable = true
        try w.files.deleteExternally(at: cloud.fileURL)
        w.channel.publish(FileChangeBatch(changes: [FileChange(path: cloud.logicalPath, kind: .deleted, isDirectory: false)]))
        await w.clock.advance(by: 150)
        XCTAssertFalse(cloud.isDetached, "iCloud不可用不算已移走")
        w.cloudUnavailable = false
        await w.pool.checkExternalModifications().value
        XCTAssertTrue(cloud.isDetached, "iCloud恢复以后重新核对，原件真的没了照常断开")

        let w2 = World()
        let ext = try await w2.openExact("External://外接/甲.md")
        w2.inaccessibleWorkspaces.insert("External://外接")
        try w2.files.deleteExternally(at: ext.fileURL)
        await w2.clock.advance(by: 150)
        XCTAssertFalse(ext.isDetached, "父目录不可访问或书签失效时不算已删除")
    }

    func testCaseOnlyAndNFCOnlyMovesKeepSessionAttached() async throws {
        let w = World()
        let doc = try await w.openExact("笔记/cafe\u{0301}.md")
        doc.applyExternalBatchReplacement("持续编辑")
        let nfcURL = URL(fileURLWithPath: "/local/笔记/café.md")
        try await w.files.move(from: doc.fileURL, to: nfcURL)
        await w.clock.advance(by: 150)
        XCTAssertFalse(doc.isDetached, "仅NFC/NFD变化不算移动")
        XCTAssertFalse(doc.backing.isWriteBlocked)
        XCTAssertEqual(doc.logicalPath, "笔记/café.md")

        let upperURL = URL(fileURLWithPath: "/local/笔记/CAFÉ.md")
        try await w.files.move(from: nfcURL, to: upperURL)
        await w.clock.advance(by: 150)
        XCTAssertFalse(doc.isDetached, "仅大小写变化不算移动")
        XCTAssertFalse(doc.backing.isWriteBlocked)
        XCTAssertEqual(doc.logicalPath, "笔记/CAFÉ.md")
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(w.files.text(at: upperURL), "持续编辑\n")
    }

    func testFolderDeletionViaChannelDetachesEveryChildAfterDelay() async throws {
        let w = World()
        let a = try await w.openExact("文件夹/甲.md")
        let b = try await w.openExact("文件夹/子/乙.md")
        let sibling = try await w.openExact("文件夹别的/丙.md")
        a.applyExternalBatchReplacement("甲的未存")
        w.files.removeSilently(at: a.fileURL)
        w.files.removeSilently(at: b.fileURL)
        w.channel.publish(FileChangeBatch(changes: [
            FileChange(path: "文件夹/甲.md", kind: .deleted),
            FileChange(path: "文件夹", kind: .deleted, isDirectory: true),
            FileChange(path: "文件夹/子/乙.md", kind: .deleted),
        ]))
        await w.clock.advance(by: 50)
        XCTAssertFalse(a.isDetached)
        XCTAssertFalse(b.isDetached)
        XCTAssertTrue(a.backing.isWriteBlocked)
        XCTAssertTrue(b.backing.isWriteBlocked)
        await w.clock.advance(by: 100)
        XCTAssertEqual(a.detachment, .deletedRemotely)
        XCTAssertEqual(b.detachment, .deletedRemotely)
        XCTAssertFalse(sibling.isDetached, "同名不同目录的兄弟不受影响")
        XCTAssertEqual(a.currentText, "甲的未存")
        let savedA = await a.flushSaveIfNeeded()
        XCTAssertFalse(savedA)
    }

    func testMoveAwayAndMoveBackNeverReattaches() async throws {
        let w = World()
        let doc = try await w.open("往返")
        let originalURL = doc.fileURL
        let away = URL(fileURLWithPath: "/local/暂走.md")
        doc.applyExternalBatchReplacement("旧稿文字")
        try await w.files.move(from: originalURL, to: away)
        try await w.files.move(from: away, to: originalURL)
        await w.clock.advance(by: 200)
        XCTAssertEqual(doc.detachment, .deletedRemotely, "移走再移回原址仍保持断开")
        XCTAssertTrue(doc.backing.isWriteBlocked)
        XCTAssertNil(w.pool.existingSession(for: "往返.md"), "旧会话已让出路径")

        let fresh = try await w.open("往返")
        XCTAssertNotEqual(fresh.id, doc.id)
        XCTAssertEqual(fresh.currentText, "原文\n")
        XCTAssertEqual(doc.currentText, "旧稿文字")
        let savedOld = await doc.flushSaveIfNeeded()
        XCTAssertFalse(savedOld)
        XCTAssertEqual(w.files.text(at: originalURL), "原文\n")
    }

    func testCaseSensitivePoolKeepsDistinctCasedDocumentsSeparate() async throws {
        let w = World(caseSensitive: true)
        let upper = try await w.openExact("笔记/README.md", text: "大写\n")
        let lower = try await w.openExact("笔记/readme.md", text: "小写\n")
        XCTAssertNotEqual(upper.id, lower.id)
        XCTAssertTrue(w.pool.existingSession(for: "笔记/README.md") === upper)
        XCTAssertTrue(w.pool.existingSession(for: "笔记/readme.md") === lower)
        XCTAssertTrue(w.pool.existingSession(for: "笔记/cafe\u{0301}.md") == nil)
        let nfc = try await w.openExact("笔记/café.md", text: "咖啡\n")
        XCTAssertTrue(w.pool.existingSession(for: "笔记/cafe\u{0301}.md") === nfc, "NFC/NFD在池内命中同一会话")
    }

    func testSaveCloseAndPruneBlockedDuringRemovalCheckWindow() async throws {
        let w = World()
        let doc = try await w.open("核对中")
        doc.applyExternalBatchReplacement("不要丢失")
        let away = URL(fileURLWithPath: "/local/新位置.md")
        try await w.files.move(from: doc.fileURL, to: away)
        await w.clock.advance(by: 0)
        XCTAssertTrue(doc.backing.isWriteBlocked)
        XCTAssertTrue(doc.isCheckingExternalRemoval)
        XCTAssertFalse(doc.canPrune)
        XCTAssertNil(w.pool.existingSession(for: "核对中.md"), "真实外移当即解绑旧路径")
        let savedBefore = await doc.flushSaveIfNeeded()
        XCTAssertFalse(savedBefore)
        XCTAssertEqual(w.files.text(at: away), "原文\n")
        await w.clock.advance(by: 120)
        XCTAssertEqual(doc.detachment, .deletedRemotely)
        XCTAssertEqual(doc.movedToURL, away)
        XCTAssertEqual(doc.currentText, "不要丢失")
        let savedAfter = await doc.flushSaveIfNeeded()
        XCTAssertFalse(savedAfter)
        XCTAssertEqual(w.files.text(at: away), "原文\n")
    }

    func testTrashMoveDetachesImmediatelyWithoutNewLocation() async throws {
        let w = World()
        let doc = try await w.open("废纸篓")
        let trash = URL(fileURLWithPath: "/local/.Trash/废纸篓.md")
        doc.applyExternalBatchReplacement("未存")
        try await w.files.move(from: doc.fileURL, to: trash)
        await w.clock.advance(by: 0)
        XCTAssertEqual(doc.detachment, .deletedRemotely)
        XCTAssertNil(doc.movedToURL)
        XCTAssertTrue(doc.backing.isWriteBlocked)
        XCTAssertEqual(doc.currentText, "未存")
    }

    func testInternalRenameUpdatesSnapshotsWithoutDetaching() async throws {
        let old: WorkspacePath = "笔记/旧.md"
        let new: WorkspacePath = "笔记/新.md"
        let saved = SavedViewportSnapshot(caretOffset: 12, topLine: 88)
        let w = World(snapshots: [old: saved])
        let session = try await w.openExact(old)
        let opID = UUID()
        w.channel.publish(FileChangeBatch(
            changes: [
                FileChange(path: old, kind: .deleted, operationID: opID),
                FileChange(path: new, kind: .added, operationID: opID),
            ],
            internalRewrites: [old: new]
        ))
        XCTAssertFalse(session.isDetached)
        XCTAssertNil(w.persistedSnapshots[old])
        XCTAssertEqual(w.persistedSnapshots[new], saved)
    }

    // MARK: - 随机交错不变量测试

    func testRandomExternalMoveAndDeleteSequences() async throws {
        for seed in SequenceRun.seeds("EXTERNAL_MOVE") {
            var rng = SeededGenerator(seed: seed)
            var log: [String] = []
            let w = World()
            let doc = try await w.open("主稿", text: "初始\n")
            let originalURL = doc.fileURL
            var currentLocation = originalURL
            var externallyMovedOrDeleted = false
            var movedURLs: Set<URL> = []
            var externalWriteCountAfterMove = 0
            var expectedText = "初始\n"
            var typed: TypedText?
            var moveIndex = 0
            var deletedAt: Date?
            var knownHistoryCounts: [URL: Int] = [:]
            /// 每个地址上的文件有过的各版，文件挪了跟着挪。
            var versions = [originalURL: ["初始"]]

            func install(_ text: String, at url: URL) {
                w.files.install(text, at: url)
                versions[url, default: []].append(text.trimmingCharacters(in: .newlines))
            }

            func move(to target: URL) async -> Bool {
                guard (try? await w.files.move(from: currentLocation, to: target)) != nil else { return false }
                if target != currentLocation { versions[target] = versions.removeValue(forKey: currentLocation) }
                return true
            }

            /// 屏幕上的字是会话跟着的那一份原件有过的一版，会话存的、别处写的都算。
            func isKnownVersion(_ text: String) -> Bool {
                let text = text.trimmingCharacters(in: .newlines)
                return versions[doc.fileURL]?.contains(text) == true
                    || w.files.writeLog.contains { $0.text.trimmingCharacters(in: .newlines) == text }
            }

            func snapshotHistories() {
                for url in [originalURL] + Array(movedURLs) {
                    knownHistoryCounts[url] = w.files.history(at: url).count
                }
            }

            func checkInvariants(_ step: String) {
                if typed?.isWritten(in: w.files) == true { typed = nil }
                if let typed {
                    XCTAssertEqual(doc.currentText, typed.text, "seed=\(seed) step=\(step) steps=\(log) 打过的字没写进磁盘就不见了")
                } else {
                    XCTAssertTrue(isKnownVersion(doc.currentText), "seed=\(seed) step=\(step) steps=\(log) 屏幕上的字不是原件有过的任何一版")
                }
                if !externallyMovedOrDeleted, let delTime = deletedAt,
                   w.clock.now.timeIntervalSince(delTime) >= Double(DocumentSessionCore.externalRemovalCheckDelay) / 1000.0
                {
                    externallyMovedOrDeleted = true
                    expectedText = doc.currentText
                    snapshotHistories()
                }
                if !externallyMovedOrDeleted, doc.isDetached || doc.isPendingExternalMoveDetach {
                    externallyMovedOrDeleted = true
                    expectedText = doc.currentText
                    snapshotHistories()
                }
                if externallyMovedOrDeleted {
                    for url in [originalURL] + Array(movedURLs) {
                        let history = w.files.history(at: url)
                        let start = knownHistoryCounts[url] ?? 0
                        let newSessionWrites = history.dropFirst(start).filter {
                            if case .session = $0 { return true }
                            return false
                        }
                        if !newSessionWrites.isEmpty {
                            externalWriteCountAfterMove += newSessionWrites.count
                            XCTFail("seed=\(seed) step=\(step) steps=\(log) 外部移动/删除后仍向 \(url.path) 写入：\(newSessionWrites)")
                        }
                    }
                    // 没打过字、打的都写进磁盘了的，断开以前照常换成正在读的那一份：是移走以前别处写进来的
                    if !doc.isDetached, !doc.isPendingExternalMoveDetach, typed == nil { expectedText = doc.currentText }
                    XCTAssertEqual(doc.currentText, expectedText, "seed=\(seed) step=\(step) steps=\(log) 旧页文字丢失或被篡改")
                }
            }

            for step in 0..<20 {
                let op = Int.random(in: 0..<10, using: &rng)
                switch op {
                case 0:
                    let addition = "e\(step)"
                    if doc.canEdit {
                        expectedText = doc.currentText + addition
                        typed = TypedText(expectedText, before: w.files)
                        doc.applyExternalBatchReplacement(expectedText)
                    } else {
                        // 断开、核对或已锁写期间仍可能调用批量替换，验证不会篡改旧页正文
                        let before = doc.currentText
                        doc.applyExternalBatchReplacement(before + addition)
                        expectedText = before
                    }
                    log.append("edit")
                case 1:
                    if Int.random(in: 0..<2, using: &rng) == 0 {
                        w.files.holdCoordination()
                        log.append("hold")
                    }
                    let saveTask = Task { _ = await doc.flushSaveIfNeeded() }
                    await Task.yield()
                    w.files.releaseCoordination()
                    await saveTask.value
                    log.append("save")
                case 2:
                    if w.files.fileExists(at: currentLocation) {
                        moveIndex += 1
                        let dest = URL(fileURLWithPath: "/local/外移\(moveIndex).md")
                        _ = await move(to: dest)
                        currentLocation = dest
                        movedURLs.insert(dest)
                        if !externallyMovedOrDeleted {
                            externallyMovedOrDeleted = true
                            expectedText = doc.currentText
                            snapshotHistories()
                        }
                        log.append("move(\(moveIndex))")
                    }
                case 3:
                    if w.files.fileExists(at: currentLocation) && currentLocation != originalURL {
                        _ = await move(to: originalURL)
                        currentLocation = originalURL
                        log.append("moveBack")
                    }
                case 4:
                    if w.files.fileExists(at: currentLocation) {
                        try? w.files.deleteExternally(at: currentLocation)
                        if !externallyMovedOrDeleted {
                            // 模拟 100ms 内的原子写重建 vs 持续缺失
                            if Int.random(in: 0..<2, using: &rng) == 0 {
                                await w.clock.advance(by: 20, waiting: false)
                                install("原子重建\(step)\n", at: currentLocation)
                                deletedAt = nil
                                log.append("atomicRecreate")
                            } else {
                                deletedAt = w.clock.now
                                log.append("delete")
                            }
                        } else {
                            log.append("deleteAfter")
                        }
                    }
                case 5:
                    if !w.files.fileExists(at: originalURL) {
                        install("占位新稿\(step)\n", at: originalURL)
                        if !externallyMovedOrDeleted, let delTime = deletedAt,
                           w.clock.now.timeIntervalSince(delTime) < Double(DocumentSessionCore.externalRemovalCheckDelay) / 1000.0
                        {
                            // 在 100ms 窗口内原路径重新出现，按规格等同于原子重建
                            deletedAt = nil
                            log.append("reoccupyWithinWindow")
                        } else {
                            log.append("reoccupy")
                        }
                    }
                case 6:
                    await w.clock.advance(by: [0, 30, 100, 200].randomElement(using: &rng)!, waiting: false)
                    log.append("tick")
                case 7:
                    if !w.files.fileExists(at: currentLocation) {
                        let cased = URL(fileURLWithPath: "/local/MAIN.md")
                        install("他稿\n", at: cased)
                        log.append("other")
                    } else {
                        let caseTarget = currentLocation.deletingLastPathComponent().appendingPathComponent(
                            currentLocation.lastPathComponent == "主稿.md" ? "主稿.MD" : "主稿.md"
                        )
                        _ = await move(to: caseTarget)
                        currentLocation = caseTarget
                        log.append("case")
                    }
                case 8:
                    w.channel.publish(FileChangeBatch(
                        changes: [FileChange(path: doc.logicalPath, kind: .updated, forceDiskCheck: true)],
                        isRescan: true
                    ))
                    log.append("rescan")
                default:
                    _ = await doc.saveCopyOfCurrentText(into: copies)
                    log.append("copy")
                }
                checkInvariants("op\(step)")
            }
            w.files.releaseCoordination()
            await w.clock.advance(by: 500)
            for action in w.clock.startedActions { await action.value }
            checkInvariants("final")
            XCTAssertEqual(externalWriteCountAfterMove, 0, "seed=\(seed) steps=\(log)")
        }
    }
}

extension ExternalMoveAndChannelTests {
    func testR6AuditRepeatedRescansMustNotSwallowMove() async throws {
        let w = World()
        let doc = try await w.open("初稿")
        doc.userEdited("本机输入") {}
        let old = doc.fileURL
        for _ in 0..<2 {
            w.files.removeSilently(at: old)
            w.channel.publish(.init(changes: [.init(path: doc.logicalPath, kind: .deleted)], isRescan: true))
            await w.clock.advance(by: 20)
            w.files.install("原文\n", at: old)
            w.channel.publish(.init(changes: [.init(path: doc.logicalPath, kind: .added)], isRescan: true))
            await w.clock.advance(by: 100)
            await doc.scheduleExternalModificationCheck(force: true).value
            XCTAssertFalse(doc.isDetached)
            XCTAssertFalse(doc.backing.isWriteBlocked)
        }
        let target = old.deletingLastPathComponent().appendingPathComponent("移走.md")
        try await w.files.move(from: old, to: target)
        await w.clock.advance(by: 150)
        XCTAssertEqual(doc.backing.latestPresentedEvent, 1)
        XCTAssertTrue(doc.backing.isWriteLockedPermanently)
        XCTAssertTrue(doc.isDetached)
        XCTAssertEqual(doc.movedToURL, target)
        XCTAssertEqual(doc.currentText, "本机输入")
    }

    func testR6AuditRetryAfterParentRecovers() async throws {
        let w = World()
        let doc = try await w.openExact("目录/还在.md")
        let url = doc.fileURL
        doc.userEdited("可保存") {}
        w.files.inaccessibleParentURLs.insert(url.deletingLastPathComponent())
        try w.files.deleteExternally(at: url)
        await w.clock.advance(by: 150)
        XCTAssertFalse(doc.isDetached)
        w.files.inaccessibleParentURLs.removeAll()
        w.files.install("原文\n", at: url)
        w.channel.publish(.init(changes: [.init(path: doc.logicalPath, kind: .added)], isRescan: true))
        await w.pool.checkExternalModifications().value
        await w.clock.advance(by: 2500)
        XCTAssertFalse(doc.isDetached)
        XCTAssertFalse(doc.backing.isWriteBlocked)
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(w.files.text(at: url), "可保存\n")
    }

    func testR6AuditAtomicRecreationRestartsAutosave() async throws {
        let w = World()
        let doc = try await w.open("原子")
        doc.userEdited("应自动保存") {}
        let original = doc.fileURL
        try w.files.deleteExternally(at: original)
        await w.clock.advance(by: 30)
        w.files.install("原文\n", at: original)
        await w.clock.advance(by: 100)
        await doc.scheduleExternalModificationCheck(force: true).value
        XCTAssertTrue(doc.canEdit)
        XCTAssertFalse(doc.backing.isWriteBlocked)
        await w.clock.advance(by: 5000)
        XCTAssertEqual(w.files.text(at: original), "应自动保存\n")
        XCTAssertFalse(doc.hasUnsavedChanges)
    }

    func testR6AuditDeferredEditDoesNotLeaveSessionPermanentlyDirty() async throws {
        let w = World()
        let doc = try await w.open("核对")
        let url = doc.fileURL
        w.files.deliveryDelays = [[30]]
        try w.files.deleteExternally(at: url)
        doc.userEdited("回调送达前的字") {}
        XCTAssertFalse(doc.backing.hasUnsavedChanges, "暂停时不交给系统文稿")
        XCTAssertTrue(doc.hasUnsavedChanges)
        await w.clock.advance(by: 35)
        w.files.install("原文\n", at: url)
        await w.clock.advance(by: 120)
        await doc.scheduleExternalModificationCheck(force: true).value
        XCTAssertFalse(doc.backing.isWriteBlocked)
        XCTAssertTrue(doc.backing.hasUnsavedChanges, "核对完由会话补记")
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertEqual(w.files.originalAttempts, 1)
        XCTAssertEqual(w.files.text(at: url), "回调送达前的字\n")
    }

    /// 系统登记了删除、主线程还没收到时打了字，核对的 100 毫秒里又进了冲突：「保留我的版本」写成以后要能走出冲突、能关。
    func testKeepingLocalAfterTypingDuringAPauseLeavesTheConflict() async throws {
        let w = World()
        let doc = try await w.open("暂停中冲突")
        let url = doc.fileURL
        w.files.deliveryDelays = [[30]]
        try w.files.deleteExternally(at: url)
        doc.userEdited("本机的字") {}
        await w.clock.advance(by: 35)
        w.files.install("另一台设备的版本\n", at: url)
        doc.hasExternalConflict = true
        await w.clock.advance(by: 120)
        XCTAssertFalse(doc.isCheckingExternalRemoval)
        XCTAssertTrue(doc.hasUnsavedChanges)
        await doc.resolveConflictInQueue {
            // 和 App 的 `keepLocal` 一样：读一次磁盘，记下修改时间，再按读到的那一版写
            guard let disk = await doc.coordinatedReadDataWithModDate() else { return XCTFail("读不出原件") }
            doc.noteKnownDiskModificationDate(disk.modDate)
            let result = await doc.saveLocalConflictVersion(overwriting: SessionBackup.digest(disk.data))
            XCTAssertEqual(result, .saved)
            doc.refreshRemainingConflictStateAfterResolution()
        }
        XCTAssertFalse(doc.hasExternalConflict)
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertEqual(w.files.originalAttempts, 1, "写一次就够")
        XCTAssertEqual(w.files.text(at: url), "本机的字\n")
        let closed = await doc.closeDocument()
        XCTAssertTrue(closed)
    }

    func testR6AuditUnrelatedDeleteDoesNotSkipRescan() async throws {
        let w = World()
        let doc = try await w.open("乙")
        w.files.install("外部新版\n", at: doc.fileURL)
        w.channel.publish(.init(changes: [.init(path: "甲.md", kind: .deleted)], isRescan: true))
        for _ in 0..<100 where doc.currentText != "外部新版\n" {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(doc.currentText, "外部新版\n", "同轮重扫必须巡检乙")
    }

    func testR6AuditCaseRenameAndOldNameReoccupation() async throws {
        let w = World(caseSensitive: true)
        let a: WorkspacePath = "目录/a.md", b: WorkspacePath = "目录/A.md"
        let doc = try await w.openExact(a)
        let old = doc.fileURL
        let target = try XCTUnwrap(w.files.candidateFileAddress(for: b))
        try await w.files.move(from: old, to: target)
        w.files.install("新文稿\n", at: old)
        await w.clock.advance(by: 150)
        let diff = FileChangeCoalescer.diff(oldFiles: [a], oldFolders: ["目录"], newFiles: [a, b], newFolders: ["目录"])
        w.channel.publish(.init(changes: diff.changes, caseOrNFCRenames: diff.caseOrNFCRenames, isRescan: true))
        XCTAssertEqual(doc.logicalPath, b)
        XCTAssertFalse(doc.isDetached)
        XCTAssertTrue(w.pool.existingSession(for: b) === doc)
        let other = w.pool.obtain(path: a, fileURL: old, reuse: { _ in }) {
            DocumentSessionCore(logicalPath: a, document: MemoryDocument(fileURL: old, files: w.files),
                                files: w.files, clock: w.clock, onFilesChanged: {})
        }
        XCTAssertNotNil(other, "已腾出的原名应能打开独立新稿")
        let reopened = try await w.openExact(b)
        XCTAssertTrue(reopened === doc, "新名不可再建立第二个可写会话")
    }

    /// 正在读原件的那一下，外面把它只改了大小写，旧名字又放上另一个文件：读到的是那一份，不算数，再按新名字读。
    /// 没改动的不闪成别人的字，有没存的字的不误进冲突，存进自己的原件。改名的通知读完才到的也一样。
    func testReadInFlightIgnoresTheFileThatTookTheOldName() async throws {
        for (isEdited, isLate) in [(false, false), (false, true), (true, false), (true, true)] {
            let w = World(), how = "有没存的字=\(isEdited) 通知晚到=\(isLate)"
            let doc = try await w.openExact("目录/a.md")
            let old = doc.fileURL, new = try XCTUnwrap(w.files.candidateFileAddress(for: "目录/A.md"))
            if isEdited { doc.applyExternalBatchReplacement("没存的字\n") }
            let barrier = w.files.suspendCoordination()
            let check = try await barrier.start { await doc.scheduleExternalModificationCheck(force: true).value }
            try await w.files.move(from: old, to: new)
            w.files.install("另一个文件\n", at: old)
            if !isLate { await w.clock.advance(by: 0) }
            barrier.release()
            _ = try await check.value
            await w.clock.advance(by: 0)
            await doc.scheduleExternalModificationCheck(force: true).value
            XCTAssertEqual(doc.logicalPath, "目录/A.md", how)
            XCTAssertEqual(doc.currentText, isEdited ? "没存的字\n" : "原文\n", how)
            XCTAssertFalse(w.files.history(at: new).contains(.adopted("另一个文件\n")), "【\(how)】闪成过别人的字")
            XCTAssertFalse(doc.hasExternalConflict, how)
            if !isEdited { doc.applyExternalBatchReplacement("接着写\n") }
            let isSaved = await doc.flushSaveIfNeeded()
            XCTAssertTrue(isSaved, how)
            XCTAssertEqual(w.files.text(at: new), isEdited ? "没存的字\n" : "接着写\n", how)
            XCTAssertEqual(w.files.text(at: old), "另一个文件\n", how)
        }
    }

    func testR6AuditConflictRevertCannotReplaceMovedDraft() async throws {
        let w = World()
        let doc = try await w.open("冲突")
        doc.userEdited("本机输入") {}
        doc.hasExternalConflict = true
        let old = doc.fileURL
        let chosen = DecodedDocumentText(decoding: Data("选择版本\n".utf8))
        let barrier = w.files.suspendCoordination()
        let task = try await barrier.start {
            await doc.resolveConflictInQueue {
                await doc.finishConflictResolutionAdoptingDisk(fallback: chosen, modDate: nil)
            }
        }
        try await w.files.move(from: old, to: URL(fileURLWithPath: "/local/移走.md"))
        await w.clock.advance(by: 0)
        XCTAssertTrue(doc.isPendingExternalMoveDetach)
        barrier.release()
        try await task.value
        await w.clock.advance(by: 150)
        XCTAssertTrue(doc.isDetached)
        XCTAssertEqual(doc.currentText, "本机输入")
        XCTAssertTrue(doc.hasUnkeptChanges)
    }
}

extension ExternalMoveAndChannelTests {
    func testR6AuditConfirmedPresenceRestoresRecoverableBackup() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let w = World()
        let store = SessionBackups(storage: BackupDirectory(folder))
        let doc = try await w.open("原件仍在")
        doc.backups = store
        doc.backupOrigin = BackupOrigin(url: doc.fileURL, fileID: "1")
        doc.currentOrigin = { [url = doc.fileURL] in BackupOrigin(url: url, fileID: "1") }
        doc.userEdited("恢复用草稿") {}
        await w.clock.advance(by: 1300)
        let saved = await store.list()
        XCTAssertEqual(saved.first?.detached, false)
        w.channel.publish(.init(changes: [.init(path: doc.logicalPath, kind: .deleted)], isRescan: true))
        await w.clock.advance(by: 150)
        await doc.scheduleExternalModificationCheck(force: true).value
        XCTAssertFalse(doc.isDetached)
        XCTAssertTrue(doc.hasUnsavedChanges)
        XCTAssertFalse(doc.backing.isWriteBlocked)
        let persisted = await store.list()
        let draft = try XCTUnwrap(persisted.first)
        XCTAssertEqual(draft.text, "恢复用草稿")
        XCTAssertEqual(draft.detached, false)
        XCTAssertEqual(draft.recovery(fingerprint: SessionBackup.digest(Data("原文\n".utf8))), .resume)
    }
}

extension ExternalMoveAndChannelTests {
    func testR6AuditLastCaseChangeDoesNotHideRealMove() async throws {
        let w = World()
        let doc = try await w.open("起点")
        let from = doc.fileURL
        let interim = URL(fileURLWithPath: "/local/end.md")
        let final = URL(fileURLWithPath: "/local/END.md")
        doc.userEdited("移动前正文") {}
        w.files.deliveryDelays = [[35], [5]]
        try await w.files.move(from: from, to: interim)
        try await w.files.move(from: interim, to: final)
        await w.clock.advance(by: 160)
        XCTAssertTrue(doc.backing.isWriteLockedPermanently)
        XCTAssertTrue(doc.isDetached)
        XCTAssertEqual(doc.logicalPath, "起点.md")
        XCTAssertEqual(doc.movedToURL, final)
        XCTAssertEqual(doc.currentText, "移动前正文")
    }
}

extension ExternalMoveAndChannelTests {
    func testR6AuditNFCSpellingUsesActualDiskBytes() async throws {
        let w = World()
        let old: WorkspacePath = "目录/cafe\u{0301}.md"
        let new: WorkspacePath = "目录/café.md"
        let doc = try await w.openExact(old)
        let diff = FileChangeCoalescer.diff(oldFiles: [old], oldFolders: ["目录"], newFiles: [new], newFolders: ["目录"])
        XCTAssertTrue(try XCTUnwrap(diff.caseOrNFCRenames[old]).isSpelledLike(new))
        w.channel.publish(.init(changes: diff.changes, caseOrNFCRenames: diff.caseOrNFCRenames, isRescan: true))
        XCTAssertFalse(doc.isDetached)
        XCTAssertTrue(w.pool.existingSession(for: new) === doc)
        XCTAssertTrue(doc.logicalPath.isSpelledLike(new))
    }
}

extension ExternalMoveAndChannelTests {
    func testMoveWhileConflictCopyWaitsCancelsWrite() async throws {
        let w = World()
        let doc = try await w.open("副本")
        doc.userEdited("还在编辑") {}
        doc.hasExternalConflict = true
        let barrier = w.files.suspendCoordination()
        let task = try await barrier.start {
            await doc.resolveConflictInQueue {
                let copied = await doc.saveConflictBackups(
                    for: [], extraDiskData: nil, extraLocalData: doc.unsavedLocalDataForBackup
                )
                XCTAssertFalse(copied)
            }
        }
        try await w.files.move(from: doc.fileURL, to: URL(fileURLWithPath: "/outside/原件.md"))
        barrier.release()
        try await task.value
        XCTAssertTrue(w.files.copies.isEmpty)
        await w.clock.advance(by: 150)
        XCTAssertTrue(doc.isDetached)
        XCTAssertEqual(doc.currentText, "还在编辑")
    }

    func testVerificationRetriesAfterUnavailableWorkspace() async throws {
        let w = World()
        let doc = try await w.openExact("External://外接/文稿.md")
        w.inaccessibleWorkspaces.insert("External://外接")
        try w.files.deleteExternally(at: doc.fileURL)
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isCheckingExternalRemoval)
        XCTAssertTrue(doc.canEdit, "访问不到时照常输入，字留在编辑器和备份里")
        XCTAssertTrue(doc.backing.isWriteBlocked, "但不写盘")
        w.inaccessibleWorkspaces.removeAll()
        await w.pool.checkExternalModifications().value
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isDetached)
    }

    func testLockedMoveWaitsForWorkspaceWithoutReconnecting() async throws {
        let w = World()
        let doc = try await w.openExact("External://外接/文稿.md")
        let target = doc.fileURL.deletingLastPathComponent().appendingPathComponent("新.md")
        w.inaccessibleWorkspaces.insert("External://外接")
        try await w.files.move(from: doc.fileURL, to: target)
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isCheckingExternalRemoval)
        XCTAssertFalse(doc.isDetached)
        w.inaccessibleWorkspaces.removeAll()
        await w.pool.checkExternalModifications().value
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isDetached)
        XCTAssertEqual(doc.movedToURL, target)
    }
}

extension ExternalMoveAndChannelTests {
    func testOpeningCaseRenameBeforeDeliveryDoesNotDuplicateWriter() async throws {
        let w = World(caseSensitive: true)
        let old = try await w.openExact("目录/a.md")
        let url = old.fileURL
        let target = try XCTUnwrap(w.files.candidateFileAddress(for: "目录/A.md"))
        w.files.deliveryDelays = [[200]]
        try await w.files.move(from: url, to: target)
        w.files.install("新稿\n", at: url)
        let reopened = try await w.openExact("目录/A.md")
        XCTAssertTrue(reopened === old)
        await w.clock.advance(by: 400)
        XCTAssertFalse(old.isDetached)
        let replacement = try await w.openExact("目录/a.md")
        XCTAssertNotEqual(old.id, replacement.id)
        XCTAssertEqual(replacement.currentText, "新稿\n")
    }

    func testRescanRecoversLostDeletionWithNoRemainingDiff() async throws {
        let w = World()
        let old = try await w.open("漏报")
        w.files.removeSilently(at: old.fileURL)
        w.channel.publish(.init(isRescan: true))
        await w.pool.checkExternalModifications().value
        await w.clock.advance(by: 150)
        XCTAssertTrue(old.isDetached)
        XCTAssertTrue(old.backing.isWriteLockedPermanently)
    }

    /// 一份扫完，只巡检它自己那几篇：别处的有没有变，等那一份扫完再说。没说是哪一份的，全部都看。
    func testRescanChecksOnlyDocumentsInTheScannedPart() async throws {
        let first = UUID(), second = UUID()
        let places: [(part: IndexPart, folder: WorkspacePath)] = [
            (.local, WorkspacePath(.local)), (.iCloud, WorkspacePath(.iCloud)),
            (.external(first), WorkspacePath(externalFolder: first)), (.external(second), WorkspacePath(externalFolder: second)),
        ]
        for scanned in places.map(\.part) + [nil] {
            let w = World()
            var documents: [(part: IndexPart, session: DocumentSessionCore)] = []
            for place in places { documents.append((place.part, try await w.openExact(place.folder.appending("甲.md")))) }
            for document in documents { w.files.removeSilently(at: document.session.fileURL) }
            w.channel.publish(.init(isRescan: true, rescannedPart: scanned))
            await w.pool.checkExternalModifications(in: scanned).value
            await w.clock.advance(by: 150)
            for document in documents {
                XCTAssertEqual(document.session.isDetached, scanned == nil || scanned == document.part, "扫的是\(String(describing: scanned))，看\(document.part)")
            }
        }
    }

    func testRandomMoveDuringHeldSave() async throws {
        for seed in SequenceRun.seeds("EXTERNAL_MOVE") {
            var rng = SeededGenerator(seed: seed)
            let run = SequenceRun(seed: seed, verbose: false)
            let w = World()
            let old = try await w.open("原件")
            let start = old.fileURL
            old.userEdited("未存\(seed)") {}
            let barrier = w.files.suspendCoordination()
            let save = try await barrier.start { await old.flushSaveIfNeeded() }
            let destination = start.deletingLastPathComponent().appendingPathComponent("新名.md")
            let delay = [[], [10, 160], [180], [0]].randomElement(using: &rng)!
            run.record("暂停保存，移动，回调延迟\(delay)")
            w.files.deliveryDelays = [delay]
            try await w.files.move(from: start, to: destination)
            XCTAssertTrue(old.backing.isWriteLockedPermanently, run.failure("入口未锁写"))
            if Bool.random(using: &rng) {
                w.files.install("同名新稿\n", at: start)
                run.record("旧名已被占用")
            }
            if Bool.random(using: &rng) {
                let fresh = try await w.open("新名")
                XCTAssertNotEqual(fresh.id, old.id, run.failure("新地址复用旧稿"))
                XCTAssertEqual(fresh.currentText, "原文\n", run.failure("新地址正文变化"))
            }
            let delayBeforeScan = Int.random(in: 0...100, using: &rng)
            run.record("推进\(delayBeforeScan)毫秒，重扫")
            await w.clock.advance(by: delayBeforeScan)
            w.channel.publish(.init(isRescan: true))
            if Bool.random(using: &rng) { await w.clock.advance(by: 150) }
            barrier.release()
            let saved = try await save.value
            await w.pool.checkExternalModifications().value
            await w.clock.advance(by: 400)
            XCTAssertFalse(saved, run.failure("外移后保存成功"))
            XCTAssertTrue(old.isDetached, run.failure("永久锁写却未断开"))
            XCTAssertEqual(old.movedToURL, destination, run.failure("目标错误"))
            XCTAssertEqual(old.currentText, "未存\(seed)", run.failure("旧稿丢字"))
            XCTAssertEqual(w.files.text(at: destination), "原文\n", run.failure("写入新址"))
            if let other = w.files.text(at: start) {
                XCTAssertEqual(other, "同名新稿\n", run.failure("写入旧址"))
            }
        }
    }
}

extension ExternalMoveAndChannelTests {
    func testCopyOfMovedDraftKeepsOriginalNameAndExtension() async throws {
        let w = World()
        let old = try await w.open("旧稿")
        old.userEdited("旧页文字") {}
        let newURL = URL(fileURLWithPath: "/outside/已改名.txt")
        try await w.files.move(from: old.fileURL, to: newURL)
        await w.clock.advance(by: 110)
        let written = await old.saveCopyOfCurrentText(into: copies)
        let name = try XCTUnwrap(written)
        XCTAssertTrue(name.hasPrefix("旧稿 (未保存的更改 "), name)
        XCTAssertTrue(name.hasSuffix(".md"), name)
        XCTAssertEqual(w.files.text(at: copies.appendingPathComponent(name)), "旧页文字\n")
        XCTAssertEqual(w.files.text(at: newURL), "原文\n")
    }
}

// 核对期间照常输入，只暂停写盘。原件回来后补记并按停笔节奏存进去；写法变化的通知被盖过时不能一直停在核对中。
extension ExternalMoveAndChannelTests {
    func testTypingDuringRemovalCheckIsSavedOnceOriginalReturns() async throws {
        let w = World()
        let doc = try await w.open("核对中输入")
        let url = doc.fileURL
        try w.files.deleteExternally(at: url)
        await w.clock.advance(by: 10)
        XCTAssertTrue(doc.isCheckingExternalRemoval)
        XCTAssertTrue(doc.canEdit, "核对期间照常输入")
        XCTAssertTrue(doc.backing.isWriteBlocked, "但不写盘")
        doc.userEdited("核对期间打的字") {}
        let early = await doc.flushSaveIfNeeded()
        XCTAssertFalse(early, "核对没结束不能写")
        XCTAssertNil(w.files.text(at: url))
        w.files.install("原文\n", at: url)
        await w.clock.advance(by: 120)
        await doc.scheduleExternalModificationCheck(force: true).value
        XCTAssertFalse(doc.isCheckingExternalRemoval)
        XCTAssertFalse(doc.backing.isWriteBlocked)
        await w.clock.advance(by: 2500)
        XCTAssertEqual(w.files.text(at: url), "核对期间打的字\n", "停笔两秒后自动存进原件")
        XCTAssertFalse(doc.hasUnsavedChanges)
    }

    func testTypingDuringRemovalCheckStaysOnPageWhenOriginalIsGone() async throws {
        let w = World()
        let doc = try await w.open("真删了")
        try w.files.deleteExternally(at: doc.fileURL)
        await w.clock.advance(by: 10)
        doc.userEdited("删掉前一刻打的字") {}
        await w.clock.advance(by: 150)
        XCTAssertTrue(doc.isDetached)
        XCTAssertFalse(doc.canEdit)
        XCTAssertEqual(doc.currentText, "删掉前一刻打的字", "字留在旧页上可以另存")
        XCTAssertTrue(doc.hasUnsavedChanges)
        XCTAssertNil(w.files.text(at: doc.fileURL))
    }

    func testCaseRenameHiddenByLaterDeletionDoesNotLeaveSessionPaused() async throws {
        let w = World(caseSensitive: false)
        let doc = try await w.openExact("目录/a.md")
        doc.userEdited("本机草稿") {}
        let lower = doc.fileURL
        let upper = lower.deletingLastPathComponent().appending(path: "A.md")
        // 改写法的通知晚到；另一个程序紧接着在新写法上先删后建（原子替换），删除通知先处理
        w.files.deliveryDelays = [[200], [0]]
        try await w.files.move(from: lower, to: upper)
        try w.files.deleteExternally(at: upper)
        w.files.install("原文\n", at: upper)
        await w.clock.advance(by: 400)
        await doc.scheduleExternalModificationCheck(force: true).value
        XCTAssertFalse(doc.isDetached)
        XCTAssertFalse(doc.isCheckingExternalRemoval, "不能一直停在核对中")
        XCTAssertEqual(doc.logicalPath, "目录/A.md", "补上写法变化")
        XCTAssertTrue(doc.canEdit)
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(w.files.text(at: upper), "本机草稿\n")
        XCTAssertTrue(w.pool.existingSession(for: "目录/A.md") === doc)
    }
}
