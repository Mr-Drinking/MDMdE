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

    /// 坏记录原样留着。提示过的同一份不再提示，内容变了再提示。
    func testUnreadableIsReportedOncePerRecord() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(id.uuidString + ".json")
        try Data("损坏".utf8).write(to: file)
        var errors: [SessionBackups.Issue] = []
        func launch(acknowledging known: Set<String>) async -> SessionBackups {
            let backups = SessionBackups(storage: BackupDirectory(directory))
            backups.acknowledgedUnreadable = known
            backups.onIssue = { errors.append($0) }
            _ = await backups.list()
            return backups
        }
        let first = await launch(acknowledging: [])
        XCTAssertEqual(errors, [.unreadable])
        XCTAssertEqual(first.unreadable.count, 1)
        _ = await launch(acknowledging: first.unreadable)
        XCTAssertEqual(errors, [.unreadable])
        try Data("又坏了".utf8).write(to: file)
        _ = await launch(acknowledging: first.unreadable)
        XCTAssertEqual(errors, [.unreadable, .unreadable])
        XCTAssertEqual(try Data(contentsOf: file), Data("又坏了".utf8))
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

@MainActor
final class MemoryBackups: SessionBackupStorage {
    var drafts: [SessionID: SessionBackup] = [:]
    var failure: MemoryFileSystem.Failure?
    func list() -> BackupInventory { BackupInventory(drafts: Array(drafts.values)) }
    func write(_ backup: SessionBackup) throws {
        if let failure { throw failure }
        guard drafts[backup.id].map({ $0.revision <= backup.revision }) ?? true else { return }
        drafts[backup.id] = backup
    }
    func remove(_ id: SessionID, through revision: Int) {
        if let found = drafts[id], found.revision <= revision { drafts[id] = nil }
    }
}

@available(macOS 14, iOS 17, *)
extension SessionBackupTests {
    @MainActor
    final class Device {
        let files = MemoryFileSystem()
        let disk = MemoryBackups()
        lazy var backups = SessionBackups(storage: disk)
        lazy var pool = makePool()
        var fileID = "1"
        func makePool() -> SessionPool<DocumentSessionCore> {
            let pool = SessionPool<DocumentSessionCore>(workspace: files, files: files, backups: backups)
            pool.backupOrigin = { [weak self] _, url in BackupOrigin(url: url, fileID: self?.fileID) }
            return pool
        }

        func open(_ url: URL, text: String = "原文") async throws -> DocumentSessionCore {
            files.install(text, at: url)
            let doc = try XCTUnwrap(pool.obtain(path: url.lastPathComponent, fileURL: url, reuse: { _ in }) {
                DocumentSessionCore(logicalPath: url.lastPathComponent, document: MemoryDocument(fileURL: url, files: self.files),
                                    files: self.files, clock: self.files.clock)
            })
            await doc.waitForOpening()
            return doc
        }

        func restart(_ draft: SessionBackup, at target: URL?) async throws -> DocumentSessionCore {
            let fresh = makePool()
            let doc = try XCTUnwrap(fresh.restore(draft, at: target) {
                DocumentSessionCore(id: draft.id, logicalPath: draft.logicalPath,
                                    document: MemoryDocument(fileURL: draft.origin.url, files: self.files),
                                    files: self.files, clock: self.files.clock)
            })
            await doc.waitForOpening()
            return doc
        }
    }

    func testWriteFailure() async throws {
        let d = Device()
        var alerts: [SessionBackups.Issue] = []
        d.backups.onIssue = { alerts.append($0) }
        let doc = try await d.open(url)
        doc.userEdited("改一") {}
        await d.files.clock.advance(by: 900)
        doc.userEdited("改二") {}
        await d.files.clock.advance(by: 999)
        XCTAssertNil(d.disk.drafts[doc.id])
        await d.files.clock.advance(by: 1)
        XCTAssertEqual(d.disk.drafts[doc.id]?.text, "改二")
        d.disk.failure = .noSpace
        doc.userEdited("改三") {}
        await d.files.clock.advance(by: 1000)
        d.pool.backUpAll()
        await d.backups.drain()
        XCTAssertEqual(d.disk.drafts[doc.id]?.text, "改二")
        XCTAssertEqual(alerts, [.writeFailed])
        await d.files.clock.advance(by: 1000)
        await d.backups.drain()
        XCTAssertEqual(d.files.text(at: url), "改三\n")
        XCTAssertNil(d.disk.drafts[doc.id])
    }

    func testConflict() async throws {
        let d = Device()
        let doc = try await d.open(url)
        doc.applyExternalBatchReplacement("输入")
        d.pool.backUpAll()
        await d.backups.drain()
        let backup = try XCTUnwrap(d.disk.drafts[doc.id])
        d.files.install("别处更改", at: url)
        let recovered = try await d.restart(backup, at: url)
        XCTAssertTrue(recovered.hasExternalConflict)
        XCTAssertEqual(recovered.currentText, "输入")
        let saved = await recovered.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(d.files.text(at: url), "别处更改")
        d.files.readFailure = .permissionDenied
        let denied = try await d.restart(backup, at: url)
        XCTAssertTrue(denied.isDetached)
        XCTAssertEqual(denied.currentText, "输入")
    }

    func testSameAddress() async throws {
        let d = Device()
        let first = try await d.open(url)
        first.applyExternalBatchReplacement("旧稿")
        first.markDeletedRemotely()
        let second = try await d.open(url)
        second.applyExternalBatchReplacement("新稿")
        d.pool.backUpAll()
        await d.backups.drain()
        let old = try await d.restart(XCTUnwrap(d.disk.drafts[first.id]), at: url)
        XCTAssertTrue(old.isDetached)
        XCTAssertTrue(old.hasUnkeptChanges)
        XCTAssertEqual(old.currentText, "旧稿")
        let new = try await d.restart(XCTUnwrap(d.disk.drafts[second.id]), at: url)
        XCTAssertTrue(new.canEdit)
        XCTAssertEqual(new.currentText, "新稿")
        await d.pool.discardAndRemove(id: first.id, revision: first.mutationRevision)
        await d.backups.drain()
        XCTAssertNil(d.disk.drafts[first.id])
        XCTAssertNotNil(d.disk.drafts[second.id])
    }

    func testNewerRevisionDuringSave() async throws {
        let d = Device()
        let doc = try await d.open(url)
        doc.applyExternalBatchReplacement("一")
        let block = d.files.suspendCoordination()
        let task = try await block.start { await doc.backing.saveOriginal(overwriting: doc.backing.lastSavedContents.text.fingerprint) }
        doc.applyExternalBatchReplacement("二")
        await d.files.clock.advance(by: 1000)
        block.release()
        _ = try await task.value
        await d.backups.drain()
        XCTAssertEqual(d.files.text(at: url), "一\n")
        XCTAssertEqual(d.disk.drafts[doc.id]?.text, "二")
        let restored = try await d.restart(XCTUnwrap(d.disk.drafts[doc.id]), at: url)
        XCTAssertEqual(restored.currentText, "二")
        XCTAssertTrue(restored.canEdit)
    }
}

@available(macOS 14, iOS 17, *)
extension SessionBackupTests {
    /// 从每一步的持久状态另起一个会话池，模拟此刻进程消失。原池的协调可以跨多步挂起。
    func testRandomBackupSequences() async throws {
        let seeds = SequenceRun.seeds("BACKUP")
        for seed in seeds {
            let trace = SequenceRun(seed: seed, verbose: seeds.count == 1)
            var rng = SeededGenerator(seed: seed)
            let device = Device()
            let doc = try await device.open(url)
            var pending: Task<Bool, Never>?
            var lastSafe = "原文"
            var visible = [true, true]
            var previous: SessionBackup?
            var changedAt = device.files.clock.now
            var stepViolation: String?

            func release() async {
                device.files.releaseCoordination()
                _ = await pending?.value
                pending = nil
                await device.backups.drain()
            }

            for step in 0..<14 {
                let window = Int.random(in: 0...1, using: &rng)
                let choice = Int.random(in: 0..<10, using: &rng)
                var checkpoint = false
                let before = device.files.text(at: url)
                let wasLocked = doc.isDetached
                switch choice {
                case 0...3 where !doc.isDetached:
                    visible[window] = true
                    let input = "窗口\(window)第\(step)笔"
                    trace.record(input)
                    doc.userEdited(input) {}
                    changedAt = device.files.clock.now
                case 4 where !doc.isDetached && pending == nil && doc.hasUnsavedChanges:
                    trace.record("挂住原件协调并开始保存")
                    device.files.holdCoordination()
                    pending = Task { await doc.flushSaveIfNeeded() }
                    for _ in 0..<30 where device.files.heldCount == 0 { await Task.yield() }
                case 5:
                    trace.record("放开协调")
                    await release()
                case 6:
                    let failures: [MemoryFileSystem.Failure?] = [nil, .permissionDenied, .noSpace, .interrupted]
                    device.disk.failure = failures.randomElement(using: &rng)!
                    trace.record("备份故障 \(String(describing: device.disk.failure))")
                case 7:
                    visible[window] = false
                    trace.record("注销窗口\(window)")
                    if !visible.contains(true) {
                        device.pool.backUpAll()
                        checkpoint = true
                    }
                case 8 where step >= 8 && !wasLocked:
                    trace.record("原件断开")
                    doc.markDeletedRemotely()
                    checkpoint = true
                default:
                    trace.record("进入后台")
                    device.pool.backUpAll()
                    checkpoint = true
                }

                let advance = Int.random(in: 0...1300, using: &rng)
                trace.record("推进\(advance)毫秒")
                let beforeTick = device.files.clock.now.timeIntervalSince(changedAt)
                await device.files.clock.advance(by: advance, waiting: pending == nil)
                if beforeTick < 1 && device.files.clock.now.timeIntervalSince(changedAt) >= 1 { checkpoint = true }
                // 假时钟不等待被挂住的原件，只等备份落完。
                for _ in 0..<4 where pending != nil { await Task.yield() }
                await device.backups.drain()
                let disk = device.files.text(at: url) ?? ""
                let backup = device.disk.drafts[doc.id]
                if checkpoint && device.disk.failure == nil { lastSafe = doc.currentText }
                if !doc.hasUnsavedChanges { lastSafe = doc.currentText }
                if let old = previous, backup == nil {
                    let version = doc.backing.lastSavedContents.text.revision ?? -1
                    if version < old.revision { stepViolation = "未保存就清除了备份" }
                }
                if wasLocked && before != disk { stepViolation = "断开后写回原件" }
                if let backup {
                    if backup.id != doc.id || backup.revision > doc.mutationRevision { stepViolation = "串用会话或版本" }
                    let reboot = Device()
                    reboot.files.install(disk, at: url)
                    let foreign = Bool.random(using: &rng)
                    if foreign { reboot.fileID = "另一个文件" }
                    let restored = try await reboot.restart(backup, at: url)
                    if foreign || backup.detached {
                        _ = await restored.flushSaveIfNeeded()
                        if reboot.files.text(at: url) != disk { stepViolation = "恢复写进了另一篇" }
                    }
                    let expected = DocumentSaveSnapshot(editorText: backup.text, isMarkdown: true).diskText
                    if restored.currentText != backup.text && disk != expected { stepViolation = "恢复丢失备份正文" }
                }
                let savedText = DocumentSaveSnapshot(editorText: lastSafe, isMarkdown: true).diskText
                if disk != lastSafe && disk != savedText && backup?.text != lastSafe {
                    // 更晚的输入或保存可以取代上一份，不能倒退到更早的文字。
                    if backup?.text == doc.currentText || doc.backing.lastSavedContents.text.editorText == doc.currentText {
                        lastSafe = doc.currentText
                    } else {
                        stepViolation = "最近一次停笔或后台的文字无法恢复"
                    }
                }
                previous = backup
                if let stepViolation {
                    await release()
                    return XCTFail(trace.failure(stepViolation))
                }
            }
            await release()
            for task in device.files.clock.startedActions { await task.value }
        }
    }
}

@available(macOS 14, iOS 17, *)
extension SessionBackupTests {
    func testRecoveredTrailingBlankLinesDoNotDisappear() async throws {
        let d = Device()
        let doc = try await d.open(url, text: "一行\n")
        doc.applyExternalBatchReplacement("一行\n\n\n")
        await d.files.clock.advance(by: 1000)
        let draft = try XCTUnwrap(d.disk.drafts[doc.id])
        let recovered = try await d.restart(draft, at: url)
        XCTAssertEqual(recovered.currentText, "一行\n\n\n")
        XCTAssertTrue(recovered.showsRecoveryNotice)
    }

    /// 一直输入不停笔时，备份不会无限往后推：从第一笔起最迟十秒补一次，之后重新计时。
    func testContinuousTypingStillBacksUpWithinMaxWait() async throws {
        let d = Device()
        let doc = try await d.open(url)
        var text = "原文"
        func type(_ steps: Int) async {
            for _ in 0..<steps {
                text += "字"
                doc.userEdited(text) {}
                await d.files.clock.advance(by: 500)
                await d.backups.drain()
            }
        }
        await type(19)
        XCTAssertNil(d.disk.drafts[doc.id], "停笔前一秒的防抖仍然有效")
        await type(1)
        XCTAssertEqual(d.disk.drafts[doc.id]?.text, text)
        let first = try XCTUnwrap(d.disk.drafts[doc.id]?.revision)
        await type(19)
        XCTAssertEqual(d.disk.drafts[doc.id]?.revision, first)
        await type(1)
        XCTAssertEqual(d.disk.drafts[doc.id]?.text, text)
    }

    /// 内容没变、文件被整份换过（重新下载、别的 App 原样写回）：比对磁盘时跟上新的文件标识，重启后仍能接着编辑。
    func testSameContentReplacementKeepsRecoveryEditable() async throws {
        let d = Device()
        let doc = try await d.open(url)
        d.fileID = "2"
        d.files.install("原文", at: url)
        await doc.checkExternalModification()
        doc.userEdited("接着写") {}
        await d.files.clock.advance(by: 1000)
        await d.backups.drain()
        let draft = try XCTUnwrap(d.disk.drafts[doc.id])
        XCTAssertEqual(draft.origin.fileID, "2")
        let restored = try await d.restart(draft, at: url)
        XCTAssertFalse(restored.isDetached)
        XCTAssertTrue(restored.canEdit)
        XCTAssertEqual(restored.currentText, "接着写")
    }

    func testReadonlyRestartPreservesOriginalFingerprint() async throws {
        let d = Device()
        let doc = try await d.open(url)
        doc.applyExternalBatchReplacement("找回")
        await d.files.clock.advance(by: 1000)
        let draft = try XCTUnwrap(d.disk.drafts[doc.id])
        let recovered = try await d.restart(draft, at: nil)
        _ = await recovered.backUpNow()?.value
        XCTAssertEqual(d.disk.drafts[doc.id]?.fingerprint, draft.fingerprint)
    }

    func testRestartChecksAccountAfterOpeningWait() async throws {
        let d = Device()
        let doc = try await d.open(url)
        let account = Data([1])
        let generation = UUID()
        doc.backupOrigin = BackupOrigin(url: url, fileID: "1", account: account, generation: generation)
        doc.applyExternalBatchReplacement("旧账号")
        await d.files.clock.advance(by: 1000)
        let draft = try XCTUnwrap(d.disk.drafts[doc.id])
        let fresh = d.makePool()
        var current = account
        fresh.backupOrigin = { _, url in BackupOrigin(url: url, fileID: "1", account: current, generation: generation) }
        d.files.holdCoordination()
        let restored = try XCTUnwrap(fresh.restore(draft, at: url) {
            DocumentSessionCore(id: draft.id, logicalPath: draft.logicalPath,
                                document: MemoryDocument(fileURL: self.url, files: d.files), files: d.files, clock: d.files.clock)
        })
        for _ in 0..<50 where d.files.heldCount == 0 { await Task.yield() }
        XCTAssertEqual(d.files.heldCount, 1)
        current = Data([2])
        d.files.install("新账号", at: url)
        d.files.releaseCoordination()
        await restored.waitForOpening()
        XCTAssertTrue(restored.isDetached)
        XCTAssertEqual(restored.currentText, "旧账号")
        await d.files.clock.advance(by: 3000)
        XCTAssertEqual(d.files.text(at: url), "新账号")
    }
}
