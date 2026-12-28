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
        XCTAssertEqual(draft.recovery(fingerprint: SessionBackup.digest(Data("改完\n".utf8))), .alreadySaved)
        XCTAssertEqual(draft.recovery(fingerprint: SessionBackup.digest(Data("原文".utf8))), .resume)
        XCTAssertEqual(draft.recovery(fingerprint: SessionBackup.digest(Data("另改".utf8))), .conflict)
        XCTAssertEqual(draft.recovery(fingerprint: nil), .readOnly)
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
            let path = WorkspacePath(.local, [url.lastPathComponent])
            let doc = try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                DocumentSessionCore(logicalPath: path, document: MemoryDocument(fileURL: url, files: self.files),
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

    /// 写不进的提示：几份一起写不进只说一次；最后一份也写进去了、不用再备份了，才算好；好了以后又写不进，再说一次。
    func testWriteFailureIsOverOnceEveryDraftIsSafe() async throws {
        let disk = MemoryBackups(), backups = SessionBackups(storage: disk)
        var alerts: [SessionBackups.Issue] = [], recovered: [SessionBackups.Issue] = []
        backups.onIssue = { alerts.append($0) }
        backups.onRecovery = { recovered.append($0) }
        let other = SessionBackup(id: UUID(), revision: 1, text: "乙", logicalPath: "乙.md", origin: .init(url: url, fileID: "2"),
                                  fingerprint: Data(), legacyEncoding: nil, detached: false, tabIDs: [])
        disk.failure = .noSpace
        _ = await backups.write(sample(5)).value
        _ = await backups.write(other).value
        XCTAssertEqual(alerts, [.writeFailed])
        disk.failure = nil
        _ = await backups.write(sample(4)).value
        await backups.remove(other.id, through: 1).value
        XCTAssertEqual(recovered, [], "最新那一版还没写进去")
        _ = await backups.write(sample(6)).value
        XCTAssertEqual(recovered, [.writeFailed])
        disk.failure = .noSpace
        _ = await backups.write(sample(7)).value
        XCTAssertEqual(alerts, [.writeFailed, .writeFailed])
        // 文稿存进了原件，这份备份不需要了
        await backups.remove(id, through: 7).value
        XCTAssertEqual(recovered, [.writeFailed, .writeFailed])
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
        first.detach(.deletedRemotely)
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
        await d.pool.discardAndWait(id: first.id, revision: first.mutationRevision)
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
    /// 断开那一刻的提前补写没写成，原定停笔一秒的那次备份仍要执行。随机序列要到种子673才撞得到。
    func testFailedBackupOnDetachIsRetriedByTheScheduledOne() async throws {
        let d = Device()
        let doc = try await d.open(url)
        doc.userEdited("断开前写的") {}
        d.disk.failure = .noSpace
        doc.detach(.deletedRemotely)
        await d.backups.drain()
        XCTAssertNil(d.disk.drafts[doc.id], "提前补写应当没写成")
        d.disk.failure = nil
        await d.files.clock.advance(by: 1000)
        await d.backups.drain()
        XCTAssertEqual(d.disk.drafts[doc.id]?.text, "断开前写的")
    }

    /// 从每一步的持久状态另起一个会话池，模拟此刻进程消失。原池的协调可以跨多步挂起。
    func testRandomBackupSequences() async throws {
        let seeds = SequenceRun.seeds("BACKUP")
        for seed in seeds {
            let trace = SequenceRun(seed: seed, verbose: seeds.count == 1)
            var rng = SeededGenerator(seed: seed)
            // 单独一条随机数，原有各组的步骤不变
            var updates = SeededGenerator(seed: ~seed)
            let device = Device()
            let doc = try await device.open(url)
            var pending: Task<Bool, Never>?
            var lastSafe = "原文"
            var visible = [true, true]
            var previous: SessionBackup?
            var typed: TypedText?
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
                    typed = TypedText(input, before: device.files)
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
                    doc.detach(.deletedRemotely)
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
                if typed?.isWritten(to: url, in: device.files) == true { typed = nil }
                if let typed, doc.currentText != typed.text { stepViolation = "打过的字没写进原件就不见了" }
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
                    // 重启以前App可能更新过：数据容器换了地址，文件原样搬过去
                    let moved = Bool.random(using: &updates)
                    let now = moved ? address(in: "更新以后") : url
                    trace.record("重启，容器\(moved ? "换了地址" : "没变")")
                    reboot.files.install(disk, at: now)
                    let foreign = Bool.random(using: &rng)
                    if foreign { reboot.fileID = "另一个文件" }
                    let restored = try await reboot.restart(backup.relocated(to: now), at: now)
                    let expected = DocumentSaveSnapshot(editorText: backup.text, isMarkdown: true).diskText
                    if restored.currentText != backup.text && disk != expected { stepViolation = "恢复丢失备份正文" }
                    if foreign || backup.detached {
                        _ = await restored.flushSaveIfNeeded()
                        if reboot.files.text(at: now) != disk { stepViolation = "恢复写进了另一篇" }
                    } else if SessionBackup.digest(Data(disk.utf8)) == backup.fingerprint, backup.unresolvedConflict != true {
                        // 原件还是写备份时那一份：必须接着能写，也存得进去，不能一直只读
                        let resumed = !restored.isDetached && !restored.hasExternalConflict
                        let saved = await restored.flushSaveIfNeeded()
                        if !resumed || !saved || reboot.files.text(at: now) != expected { stepViolation = "原件没变，却不能接着写" }
                    }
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
        await doc.scheduleExternalModificationCheck().value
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

// MARK: - 数据容器换地址

@available(macOS 14, iOS 17, *)
extension SessionBackupTests {
    /// 同一条逻辑路径在某个数据容器里的地址。
    private func address(in container: String, _ path: String = "备份.md") -> URL {
        URL(fileURLWithPath: "/应用/\(container)/Documents/\(path)")
    }

    /// 在一个容器里打开、输入，停笔一秒写好备份，还没自动保存就被结束。
    private func interruptedDraft(_ text: String, in container: String) async throws -> SessionBackup {
        let device = Device()
        let doc = try await device.open(address(in: container))
        doc.applyExternalBatchReplacement(text)
        await device.files.clock.advance(by: 1000)
        return try XCTUnwrap(device.disk.drafts[doc.id])
    }

    /// App更新、重装以后再启动：容器换了目录名，里面的文件原样搬过去，文件标识不变。
    private func relaunch(
        _ draft: SessionBackup, in container: String, path: String = "备份.md", disk: String = "原文", fileID: String = "1"
    ) async throws -> (device: Device, session: DocumentSessionCore, url: URL) {
        let device = Device(), url = address(in: container, path)
        device.fileID = fileID
        device.files.install(disk, at: url)
        device.disk.drafts[draft.id] = draft
        return (device, try await device.restart(draft.relocated(to: url), at: url), url)
    }

    /// 自家容器里的本机文稿，换了容器还是同一篇：没存的字接着写。恢复以后存不进、没存又被结束，容器再换一次也一样。
    func testLocalDraftResumesAfterTheContainerMoves() async throws {
        let first = try await interruptedDraft("第一次没存", in: "甲")
        let second = try await relaunch(first, in: "乙")
        XCTAssertFalse(second.session.isDetached || second.session.hasExternalConflict)
        XCTAssertTrue(second.session.canEdit && second.session.showsRecoveryNotice)
        XCTAssertEqual(second.session.currentText, "第一次没存")
        second.session.applyExternalBatchReplacement("第二次没存")
        second.device.files.writeFailure = .noSpace
        let refused = await second.session.flushSaveIfNeeded()
        XCTAssertFalse(refused)
        _ = await second.session.backUpNow()?.value
        let next = try XCTUnwrap(second.device.disk.drafts[first.id])
        XCTAssertEqual(next.origin.url, second.url, "之后写的备份记现在的地址")

        let third = try await relaunch(next, in: "丙")
        XCTAssertTrue(third.session.canEdit)
        XCTAssertEqual(third.session.currentText, "第二次没存")
        let saved = await third.session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        await third.device.backups.drain()
        XCTAssertEqual(third.device.files.text(at: third.url), "第二次没存\n")
        XCTAssertNil(third.device.disk.drafts[first.id])
    }

    /// 同一个位置成了另一个文件：内容一样也进冲突，不写进去。没处理又换一次容器，还是冲突，标识碰巧对上也不放行。
    func testReplacedOriginalInTheMovedContainerStaysAConflict() async throws {
        let draft = try await interruptedDraft("没存的字", in: "甲")
        let replaced = try await relaunch(draft, in: "乙", fileID: "2")
        _ = await replaced.session.backUpNow()?.value
        let again = try await relaunch(XCTUnwrap(replaced.device.disk.drafts[draft.id]), in: "丙", fileID: "1")
        for (device, session, url) in [replaced, again] {
            XCTAssertTrue(session.hasExternalConflict, url.path)
            XCTAssertEqual(session.currentText, "没存的字")
            let saved = await session.flushSaveIfNeeded()
            XCTAssertFalse(saved)
            await device.files.clock.advance(by: 3000)
            XCTAssertEqual(device.files.text(at: url), "原文")
        }
    }

    /// 打开停在文件协调上的时候，原件被换成另一个文件：打开以后再核对一次。
    func testOriginalReplacedWhileRecoveringInTheMovedContainerIsAConflict() async throws {
        let draft = try await interruptedDraft("没存的字", in: "甲")
        let device = Device(), now = address(in: "乙")
        device.files.install("原文", at: now)
        device.files.holdCoordination()
        let fresh = device.makePool()
        let session = try XCTUnwrap(fresh.restore(draft.relocated(to: now), at: now) {
            DocumentSessionCore(id: draft.id, logicalPath: draft.logicalPath,
                                document: MemoryDocument(fileURL: now, files: device.files),
                                files: device.files, clock: device.files.clock)
        })
        for _ in 0..<50 where device.files.heldCount == 0 { await Task.yield() }
        XCTAssertEqual(device.files.heldCount, 1)
        device.fileID = "2"
        device.files.releaseCoordination()
        await session.waitForOpening()
        XCTAssertTrue(session.hasExternalConflict)
        await device.files.clock.advance(by: 3000)
        XCTAssertEqual(device.files.text(at: now), "原文")
    }

    /// 外部文件夹、iCloud的地址对不上，就是换了地方；断开的稿不重新接上。名字、内容、文件标识都一样也不写。
    /// `was`是写备份时在不在自家iCloud容器里，`is`是现在：逻辑路径是本机的，实际可能落在那里（符号链接），这样的也不放宽。
    func testOnlyAttachedLocalDraftsFollowTheContainer() async throws {
        let account = Data([1]), generation = UUID()
        func origin(_ url: URL, inICloud: Bool) -> BackupOrigin {
            BackupOrigin(url: url, fileID: "1", account: inICloud ? account : nil, generation: inICloud ? generation : nil)
        }
        let others: [(path: WorkspacePath, was: Bool, is: Bool, detached: Bool)] = [
            ("External://资料/备份.md", false, false, false), ("iCloud://备份.md", true, true, false), ("iCloud://备份.md", false, false, false),
            ("备份.md", true, true, false), ("备份.md", true, false, false), ("备份.md", false, true, false),
            ("备份.md", false, false, true),
        ]
        for other in others {
            let draft = SessionBackup(
                id: UUID(), revision: 1, text: "没存的字", logicalPath: other.path, origin: origin(address(in: "甲"), inICloud: other.was),
                fingerprint: SessionBackup.digest(Data("原文".utf8)), legacyEncoding: nil, detached: other.detached, tabIDs: []
            )
            let device = Device(), now = address(in: "乙")
            device.files.install("原文", at: now)
            let fresh = device.makePool()
            fresh.backupOrigin = { origin($1, inICloud: other.is) }
            let session = try XCTUnwrap(fresh.restore(draft.relocated(to: now), at: now) {
                DocumentSessionCore(id: draft.id, logicalPath: other.path, document: MemoryDocument(fileURL: now, files: device.files),
                                    files: device.files, clock: device.files.clock)
            })
            await session.waitForOpening()
            XCTAssertTrue(session.isDetached, "\(other)")
            XCTAssertEqual(session.currentText, "没存的字", "\(other)")
            let saved = await session.flushSaveIfNeeded()
            XCTAssertFalse(saved, "\(other)")
            XCTAssertEqual(device.files.text(at: now), "原文", "\(other)")
        }
    }

    /// 落盘的样子，一个字节都不改。这一份读不出来了，就是改了写法：`BackupDirectory`里的版本号加一，这里跟着换。
    private static let savedRecord = #"""
    {"version":2,"backup":{"fingerprint":"dhznUs83VREXJJhWipmcraC4zoIR9gt3ANC3uPJjRF4=","id":"7D1F0C52-3B0E-4C7A-9A55-0E6B2C1D4F88","text":"没存的字\n\n","revision":7,"detached":false,"origin":{"url":"file:\/\/\/var\/mobile\/Containers\/Data\/Application\/2F6A0B7E-94C1-4E0B-8D35-61D2F0C9A7B4\/Documents\/%E7%AC%94%E8%AE%B0\/%E6%97%A7%E7%A8%BF.md","fileID":"42"},"tabIDs":["A0C4E6D2-58B1-4F3D-B7A9-1E2D3C4B5A69"],"logicalPath":"Local:\/\/笔记\/旧稿.md"},"checksum":"XIeGsbqrMVXapnuHfWPbknpg9odbVHOf+xGY9oddbtU="}
    """#

    /// 放进备份目录，像上一次运行留下的。文件名里的ID和记录里的一样。
    private func install(_ record: String) throws -> URL {
        let file = directory.appendingPathComponent("7D1F0C52-3B0E-4C7A-9A55-0E6B2C1D4F88.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(record.utf8).write(to: file)
        return file
    }

    /// 已经存下的备份：读得出来，校验和对得上，换了容器也接着写。
    func testSavedBackupResumesInTheMovedContainer() async throws {
        _ = try install(Self.savedRecord)
        let found = await store.list()
        XCTAssertTrue(store.unreadable.isEmpty)
        let draft = try XCTUnwrap(found.first)
        let moved = try await relaunch(draft, in: "乙", path: "笔记/旧稿.md", disk: "原文\n", fileID: "42")
        XCTAssertTrue(moved.session.canEdit)
        XCTAssertEqual(moved.session.currentText, "没存的字\n\n")
        let saved = await moved.session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(moved.device.files.text(at: moved.url), "没存的字\n")
    }

    /// 只有版本号不是这一版，别的都认得出、校验和也对：照样不收，只提示一次，文件原样留着。
    /// 退回旧版App时，旧版就靠这一条不去动新版写下的，再升回来接得上。
    func testBackupInAnotherVersionIsKeptUntouched() async throws {
        for version in [1, 3] {
            let record = Self.savedRecord.replacingOccurrences(of: #""version":2,"#, with: #""version":\#(version),"#)
            XCTAssertNotEqual(record, Self.savedRecord)
            let file = try install(record), backups = SessionBackups(storage: BackupDirectory(directory))
            var issues: [SessionBackups.Issue] = []
            backups.onIssue = { issues.append($0) }
            for _ in 0..<2 {
                let found = await backups.list()
                XCTAssertTrue(found.isEmpty, "第\(version)版")
            }
            XCTAssertEqual(issues, [.unreadable], "第\(version)版")
            XCTAssertEqual(try Data(contentsOf: file), Data(record.utf8), "第\(version)版")
        }
    }

    /// 旧版写下的，路径没写在哪一处：认不出，只提示一次，文件原样留着，不连累别的（作者定，`data-safety.md`）。版本号碰巧对上也一样。
    func testBackupWithAnUnknownPathIsKeptUntouched() async throws {
        let old = #"""
        {"backup":{"text":"没存的字\n\n","id":"7D1F0C52-3B0E-4C7A-9A55-0E6B2C1D4F88","detached":false,"fingerprint":"dhznUs83VREXJJhWipmcraC4zoIR9gt3ANC3uPJjRF4=","logicalPath":"笔记\/旧稿.md","revision":7,"tabIDs":["A0C4E6D2-58B1-4F3D-B7A9-1E2D3C4B5A69"],"origin":{"url":"file:\/\/\/var\/mobile\/Containers\/Data\/Application\/2F6A0B7E-94C1-4E0B-8D35-61D2F0C9A7B4\/Documents\/%E7%AC%94%E8%AE%B0\/%E6%97%A7%E7%A8%BF.md","fileID":"42"}},"checksum":"ju8in\/7RggM6Mw\/yLmw2vIx7OFE8TjqEOV76dAMDV9A=","version":1}
        """#
        for record in [old, old.replacingOccurrences(of: #""version":1}"#, with: #""version":2}"#)] {
            let file = try install(record), backups = SessionBackups(storage: BackupDirectory(directory))
            var issues: [SessionBackups.Issue] = []
            backups.onIssue = { issues.append($0) }
            _ = await backups.write(sample()).value
            for _ in 0..<2 {
                let found = await backups.list()
                XCTAssertEqual(found.map(\.id), [id], "别的照常读得出")
            }
            XCTAssertEqual(issues, [.unreadable])
            XCTAssertEqual(backups.unreadable.count, 1)
            await backups.remove(id, through: 1).value
            XCTAssertEqual(try Data(contentsOf: file), Data(record.utf8))
        }
    }

    /// 名字里有冒号、长得像开头的，备份读回来还是原来那一篇，不会接到另一处同名的文稿上。
    func testBackupsOfOddlyNamedDocumentsGoBackToTheirOwnFile() async throws {
        let paths: [WorkspacePath] = [
            "笔记/2026-12-27T12:12.md", "iCloud://a:b/12:30.md", WorkspacePath(.local, ["iCloud:笔记", "甲.md"]), "iCloud://笔记/甲.md",
            WorkspacePath(.iCloud, ["External:笔记", "甲.md"]), "External://笔记/甲.md", WorkspacePath(.local, ["Local:", "\u{301}甲.md"]),
        ]
        for path in paths {
            _ = await store.write(SessionBackup(
                id: UUID(), revision: 1, text: path.address, logicalPath: path, origin: .init(url: url, fileID: "1"),
                fingerprint: SessionBackup.digest(Data()), legacyEncoding: nil, detached: false, tabIDs: []
            )).value
        }
        let found = await SessionBackups(storage: BackupDirectory(directory)).list()
        XCTAssertEqual(Set(found.map(\.logicalPath)), Set(paths))
        for draft in found { XCTAssertEqual(draft.text, draft.logicalPath.address) }
    }
}
