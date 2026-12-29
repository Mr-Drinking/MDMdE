// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 原件有损坏时的会话：一直只读，任何一步都不把容错显示的文字写回去；原件修好了要能接着写（ADR-007「编码」）。
@available(macOS 14, iOS 17, *)
@MainActor
final class DamagedDocumentSessionTests: XCTestCase {
    private let intact = "今天把第三章的草稿改完了，明天开始写第四章。\n"
    private let url = URL(fileURLWithPath: "/local/坏稿.md")
    private let files = MemoryFileSystem()
    private let disk = MemoryBackups()
    private lazy var backups = SessionBackups(storage: disk)
    private lazy var pool: SessionPool<DocumentSessionCore> = {
        let pool = SessionPool<DocumentSessionCore>(workspace: files, files: files, backups: backups)
        pool.backupOrigin = { _, url in BackupOrigin(url: url, fileID: url.path) }
        return pool
    }()

    /// 去掉第几个字节。
    private func damaged(at offset: Int = 10) -> Data {
        var bytes = Data(intact.utf8)
        bytes.remove(at: offset)
        return bytes
    }

    private var gb18030: Data { Data("你好，旧编码写的稿子。\n".unicodeScalars.reduce(into: [UInt8]()) { $0 += Self.gbk[$1] ?? [UInt8($1.value)] }) }
    private static let gbk: [Unicode.Scalar: [UInt8]] = [
        "你": [0xC4, 0xE3], "好": [0xBA, 0xC3], "，": [0xA3, 0xAC], "旧": [0xBE, 0xC9], "编": [0xB1, 0xE0], "码": [0xC2, 0xEB],
        "写": [0xD0, 0xB4], "的": [0xB5, 0xC4], "稿": [0xB8, 0xE5], "子": [0xD7, 0xD3], "。": [0xA1, 0xA3],
    ]

    private func open(_ data: Data) async throws -> DocumentSessionCore {
        files.install(data, at: url)
        let session = try XCTUnwrap(pool.obtain(path: "坏稿.md", fileURL: url, reuse: { _ in }) {
            DocumentSessionCore(
                logicalPath: "坏稿.md", document: MemoryDocument(fileURL: self.url, files: self.files),
                files: self.files, clock: self.files.clock
            )
        })
        await session.waitForOpening()
        XCTAssertTrue(session.isLoaded)
        return session
    }

    private func keepMine(_ session: DocumentSessionCore) async { await resolve(session, keepingMine: true) }

    func testDamagedOriginalIsNeverWritten() async throws {
        let bytes = damaged()
        let session = try await open(bytes)
        XCTAssertEqual(session.encoding, .damaged)
        XCTAssertTrue(session.currentText.contains("\u{FFFD}"))
        XCTAssertTrue(session.currentText.hasSuffix("明天开始写第四章。\n"))
        XCTAssertFalse(session.canEdit)

        // 按钮不在，晚到的确认、别处调用也不放行
        let revision = session.mutationRevision
        await session.convertShownText()
        XCTAssertEqual(session.encoding, .damaged)
        XCTAssertEqual(session.mutationRevision, revision)
        session.applyExternalBatchReplacement("改过的字\n")
        await files.clock.advance(by: 5000)
        let left = await session.flushSaveIfNeeded()
        XCTAssertTrue(left, "没有更改，离开时不拦")
        await session.scheduleExternalModificationCheck().value
        XCTAssertEqual(files.data(at: url), bytes)
        XCTAssertTrue(files.writeLog.isEmpty && files.copies.isEmpty && disk.drafts.isEmpty)
        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
        XCTAssertEqual(files.data(at: url), bytes)
    }

    func testRepairedOriginalCanBeEditedAgain() async throws {
        let session = try await open(damaged())
        files.writeExternally(intact, at: url)
        await session.scheduleExternalModificationCheck().value
        XCTAssertEqual(session.encoding, .utf8)
        XCTAssertEqual(session.currentText, intact)
        XCTAssertTrue(session.canEdit)
        session.applyExternalBatchReplacement("接着写。\n")
        await files.clock.advance(by: 5000)
        XCTAssertEqual(files.text(at: url), "接着写。\n")
    }

    /// 横幅、弹窗还停在旧编码那一版，原件已经换成了坏的。
    func testConversionConfirmedAfterTheOriginalWasDamaged() async throws {
        let session = try await open(gb18030)
        XCTAssertEqual(session.encoding, .legacy("GB18030"))
        XCTAssertEqual(session.currentText, "你好，旧编码写的稿子。\n")
        let bytes = damaged()
        files.writeExternally(bytes, at: url)
        await session.scheduleExternalModificationCheck().value
        XCTAssertEqual(session.encoding, .damaged)
        await session.convertShownText()
        XCTAssertFalse(session.canEdit)
        await files.clock.advance(by: 20000)
        XCTAssertEqual(files.data(at: url), bytes)
    }

    /// 放行方向：完好的旧编码照旧能转换、能存。
    func testIntactLegacyOriginalStillConverts() async throws {
        let session = try await open(gb18030)
        XCTAssertFalse(session.canEdit)
        await session.convertShownText()
        XCTAssertTrue(session.canEdit)
        session.applyExternalBatchReplacement(session.currentText + "续写。\n")
        await files.clock.advance(by: 5000)
        XCTAssertEqual(files.text(at: url), "你好，旧编码写的稿子。\n续写。\n")
        XCTAssertEqual(session.encoding, .utf8)
    }

    /// 点了转换、还没打字，系统自己重读了一次（别的程序原样写回原件）：重读会清掉改动标记，转换照样要写进原件。
    /// 没点转换的，重读以后不能变成有改动。
    func testConversionSurvivesSystemReread() async throws {
        let session = try await open(gb18030)
        let document = try XCTUnwrap(session.backing as? MemoryDocument)
        await document.rereadBySystem()
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertFalse(session.hasUnsavedChanges || document.hasUnsavedChanges)

        await session.convertShownText()
        await document.rereadBySystem()
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertTrue(session.hasUnsavedChanges)
        XCTAssertTrue(document.hasUnsavedChanges)
        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
        XCTAssertEqual(files.text(at: url), "你好，旧编码写的稿子。\n")
    }

    /// 本机有没存的字，原件在别处变成了坏的：进冲突。保留本机的，坏的那一版按原始字节另存；不当成一样的丢掉。
    func testKeepingLocalChangesSavesTheDamagedBytesFirst() async throws {
        let session = try await open(Data(intact.utf8))
        let bytes = damaged()
        // 本机的字正好和坏稿显示出来的一样，也不能当成同一份
        session.applyExternalBatchReplacement(String(decoding: bytes, as: UTF8.self))
        files.writeExternally(bytes, at: url)
        await session.scheduleExternalModificationCheck().value
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertEqual(files.data(at: url), bytes)
        await keepMine(session)
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(files.copies.compactMap(files.data(at:)), [bytes])
        XCTAssertEqual(files.text(at: url), String(decoding: bytes, as: UTF8.self))
        XCTAssertTrue(session.canEdit)
    }

    /// 坏在不同字节上的两版，显示出来一模一样，各留一份；字节也一样的只留一份。
    func testConflictCopiesTellDamagedVersionsApartByTheirBytes() async throws {
        let session = try await open(Data(intact.utf8))
        session.hasExternalConflict = true
        var first = Data(intact.utf8), second = first
        first[10] = 0x41 | 0x80
        first[9] = 0xFF
        second[10] = 0x41 | 0x80
        second[9] = 0xFE
        XCTAssertEqual(DecodedDocumentText(decoding: first).text, DecodedDocumentText(decoding: second).text)
        let versions = ["手机", "平板", "电脑"].map { ConflictCopySource(url: URL(fileURLWithPath: "/versions/" + $0 + ".md"), device: $0) }
        for (version, bytes) in zip(versions, [first, second, first]) { files.install(bytes, at: version.url) }
        let saved = await session.saveConflictBackups(
            for: versions, excludingContents: ConflictContent(DecodedDocumentText(decoding: Data(intact.utf8))), extraDiskData: nil
        )
        XCTAssertTrue(saved)
        XCTAssertEqual(files.copies.compactMap(files.data(at:)), [first, second])

        // 选定的就是其中一份坏的：另一份照样要留
        let kept = await session.saveConflictBackups(
            for: Array(versions.prefix(2)), excludingContents: ConflictContent(DecodedDocumentText(decoding: first)), extraDiskData: nil
        )
        XCTAssertTrue(kept)
        XCTAssertEqual(files.copies.compactMap(files.data(at:)), [first, second, second])
    }

    /// 旧版 App 把坏稿认成 UTF-16，用户点了转换，还没存就退出了：备份里是乱码，原件还是原来的字节。不接着存，进冲突由用户选。
    func testBackupOfMojibakeDoesNotOverwriteTheOriginal() async throws {
        let cases = [(damaged(), "UTF-16", false), (gb18030, "UTF-16", false), (gb18030, "GB18030", true)]
        for (index, (original, name, resumes)) in cases.enumerated() {
            let path: WorkspacePath = "旧备份\(index).md", url = URL(fileURLWithPath: "/local/旧备份\(index).md")
            files.install(original, at: url)
            let draft = SessionBackup(
                id: UUID(), revision: 3, text: "备份里的字\n", logicalPath: path, origin: BackupOrigin(url: url, fileID: url.path),
                fingerprint: SessionBackup.digest(original), legacyEncoding: name, detached: false, tabIDs: []
            )
            let session = try XCTUnwrap(pool.restore(draft, at: url) {
                DocumentSessionCore(
                    id: draft.id, logicalPath: path, document: MemoryDocument(fileURL: url, files: self.files),
                    files: self.files, clock: self.files.clock
                )
            })
            await session.waitForOpening()
            XCTAssertEqual(session.currentText, "备份里的字\n")
            XCTAssertEqual(session.hasExternalConflict, !resumes, "\(index)")
            await files.clock.advance(by: 20000)
            XCTAssertEqual(files.data(at: url), resumes ? Data("备份里的字\n".utf8) : original, "\(index)")
            guard !resumes else { continue }
            // 能恢复：保留备份里的字，原件的字节先另存
            await keepMine(session)
            XCTAssertEqual(files.copies.last.flatMap(files.data(at:)), original)
            XCTAssertEqual(files.text(at: url), "备份里的字\n")
            XCTAssertTrue(session.canEdit)
        }
    }

    /// 同一份旧备份的第二个入口：重启时 iCloud 不正常，先恢复成冻结页，之后点「重新载入」。
    func testFrozenBackupOfMojibakeEntersConflictOnReload() async throws {
        let account = Data("account-A".utf8), container = UUID()
        pool.backupOrigin = { _, url in BackupOrigin(url: url, fileID: url.path, account: account, generation: container) }
        for (index, (original, name, resumes)) in [(damaged(), "UTF-16", false), (gb18030, "GB18030", true)].enumerated() {
            let path: WorkspacePath = "iCloud://坏稿\(index).md", url = URL(fileURLWithPath: "/cloud/坏稿\(index).md")
            files.install(original, at: url)
            let draft = SessionBackup(
                id: UUID(), revision: 3, text: "备份里的字\n", logicalPath: path,
                origin: BackupOrigin(url: url, fileID: url.path, account: account, generation: container),
                fingerprint: SessionBackup.digest(original), legacyEncoding: name, detached: false, tabIDs: []
            )
            files.iCloudFreeze = ICloudFreezeMachine()
            let generation = files.iCloudFreeze.apply(.unavailable(.notSignedIn)).generation
            pool.freezeICloudSessions(generation: generation, oldRoot: URL(fileURLWithPath: "/cloud"), activeTabSessionIDs: [])
            let session = try XCTUnwrap(pool.restore(draft, at: url) {
                DocumentSessionCore(
                    id: draft.id, logicalPath: path, document: MemoryDocument(fileURL: url, files: self.files),
                    files: self.files, clock: self.files.clock
                )
            })
            await session.waitForOpening()
            XCTAssertTrue(session.isFrozen)
            let outcomes = await pool.reloadFrozenICloudSessions(
                expectedGeneration: generation, accountChanged: false,
                resolveTargetResult: { _ in .ready(url) }, isStillNormal: { true },
                makeFreshDocument: { _, url in (MemoryDocument(fileURL: url, files: self.files), self.files) }
            )
            XCTAssertEqual(outcomes[session.id], resumes ? .resumedDirty : .enteredConflict)
            XCTAssertEqual(session.currentText, "备份里的字\n")
            await files.clock.advance(by: 20000)
            XCTAssertEqual(files.data(at: url), resumes ? Data("备份里的字\n".utf8) : original)
        }
    }

    /// 变成只读以后，编辑器里仍来了一笔晚到的输入：字留在备份里，不写进原件，重启恢复也不写。
    func testLateInputInADamagedDocumentNeverReachesTheOriginal() async throws {
        let bytes = damaged()
        let session = try await open(bytes)
        session.userEdited(session.currentText + "晚到的字") {}
        await files.clock.advance(by: 20000)
        await backups.drain()
        XCTAssertEqual(files.data(at: url), bytes)
        let draft = try XCTUnwrap(disk.drafts[session.id])
        XCTAssertTrue(draft.text.hasSuffix("晚到的字"))
        XCTAssertEqual(draft.recovery(fingerprint: SessionBackup.digest(bytes), encoding: .damaged, at: draft.origin), .conflict)
    }

    /// 总闸：就算会话被放开了编辑，原件有读不出的字节，普通保存也不写，转进冲突。
    func testSaveGateHoldsEvenIfTheSessionWasMadeEditable() async throws {
        let bytes = damaged()
        let session = try await open(bytes)
        session.encoding = .utf8
        session.applyExternalBatchReplacement("改过的字\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertEqual(files.data(at: url), bytes)
        await keepMine(session)
        XCTAssertEqual(files.copies.compactMap(files.data(at:)), [bytes])
        XCTAssertEqual(files.text(at: url), "改过的字\n")
    }

    /// 本机的字照着好的原件写，恢复时磁盘上已经是另一份 GBK：再写备份，指纹和编码都还是原来那一版的，不能各取一半。
    func testBackupKeepsFingerprintAndEncodingOfTheSameOriginal() async throws {
        files.install(gb18030, at: url)
        let draft = SessionBackup(
            id: UUID(), revision: 3, text: "备份里的字\n", logicalPath: "坏稿.md", origin: BackupOrigin(url: url, fileID: url.path),
            fingerprint: SessionBackup.digest(Data(intact.utf8)), legacyEncoding: nil, detached: false, tabIDs: []
        )
        let session = try XCTUnwrap(pool.restore(draft, at: url) {
            DocumentSessionCore(
                id: draft.id, logicalPath: "坏稿.md", document: MemoryDocument(fileURL: self.url, files: self.files),
                files: self.files, clock: self.files.clock
            )
        })
        await session.waitForOpening()
        XCTAssertTrue(session.hasExternalConflict)
        _ = await session.backUpNow()?.value
        let written = try XCTUnwrap(disk.drafts[session.id])
        XCTAssertEqual(written.fingerprint, draft.fingerprint)
        XCTAssertNil(written.legacyEncoding)
    }

    /// 预组合的 é 和 e 加组合重音，Swift 里相等，写到磁盘上是两串字节，各留一份。
    func testConflictCopiesCompareBytesNotCanonicalEquivalence() async throws {
        let session = try await open(Data(intact.utf8))
        session.hasExternalConflict = true
        let saved = await session.saveConflictBackups(
            for: [], excludingContents: ConflictContent(editorText: "caf\u{E9}"), extraDiskData: Data("cafe\u{301}".utf8)
        )
        XCTAssertTrue(saved)
        XCTAssertEqual(files.copies.count, 1)
    }

    // MARK: - 随机序列

    /// 原件在好的、两种坏的、写着 U+FFFD 的、两种旧编码的之间随机变，中间夹着输入、换编码、转换、保存、冲突处理和写入故障。
    /// 不变量：会话盖掉的每一份不是 UTF-8 的字节，都原样留在某份副本里；故障停下以后能接着写、关得掉。
    func testRandomDamageSequencesNeverLoseBytes() async throws {
        let lossy = String(decoding: damaged(at: 10), as: UTF8.self)
        // 坏在同一个字上的两种坏法，显示出来一样
        var other = Data(intact.utf8)
        other.replaceSubrange(9...10, with: Data(intact.utf8)[9...9])
        XCTAssertEqual(String(decoding: other, as: UTF8.self), lossy)
        other[9] = 0xE9
        let versions = [Data(intact.utf8), damaged(at: 10), other, Data(lossy.utf8), gb18030, Data("另一篇好的。\n".utf8),
                        try XCTUnwrap("今日は庭園の本を二冊借りた。\n".data(using: .japaneseEUC))]
        let legacy = versions.filter { DecodedDocumentText(decoding: $0).encoding != .utf8 }
        XCTAssertEqual(legacy.count, 4)

        let seeds = SequenceRun.seeds("DAMAGE")
        for seed in seeds {
            let trace = SequenceRun(seed: seed, verbose: seeds.lowerBound == seeds.upperBound)
            var rng = SeededGenerator(seed: seed)
            let files = MemoryFileSystem()
            let pool = SessionPool<DocumentSessionCore>(workspace: files, files: files, backups: SessionBackups(storage: MemoryBackups()))
            pool.backupOrigin = { _, url in BackupOrigin(url: url, fileID: url.path) }
            files.install(versions.randomElement(using: &rng)!, at: url)
            let document = MemoryDocument(fileURL: url, files: files)
            let session = try XCTUnwrap(pool.obtain(path: "坏稿.md", fileURL: url, reuse: { _ in }) {
                DocumentSessionCore(logicalPath: "坏稿.md", document: document, files: files, clock: files.clock)
            })
            await session.waitForOpening()
            var tasks: [Task<Void, Never>] = []

            func violation() -> String? {
                if document.readCollisions > 0 { return "系统的重读在途，会话又叫它读了一次" }
                let copies = files.copies.compactMap(files.data(at:))
                return files.overwritten.contains { legacy.contains($0) && !copies.contains($0) } ? "盖掉了不是UTF-8的字节，没有留副本" : nil
            }

            for step in 0..<24 {
                switch Int.random(in: 0..<15, using: &rng) {
                case 0...2:
                    let index = Int.random(in: versions.indices, using: &rng)
                    trace.record("外部写成第\(index)份")
                    files.writeExternally(versions[index], at: url)
                case 3...4:
                    // 有时正好打成和坏稿显示出来的一样
                    let text = Bool.random(using: &rng) ? "输入\(step)" : lossy
                    trace.record("输入" + (text == lossy ? "坏稿显示的字" : ""))
                    session.userEdited(text) {}
                case 5:
                    trace.record("转换")
                    tasks.append(Task { await session.convertShownText() })
                case 6:
                    trace.record("保存")
                    tasks.append(Task { _ = await session.flushSaveIfNeeded() })
                case 7:
                    trace.record("保留我的")
                    tasks.append(Task { await self.resolve(session, keepingMine: true) })
                case 8:
                    trace.record("重新载入")
                    tasks.append(Task { await self.resolve(session, keepingMine: false) })
                case 9:
                    let fault: MemoryFileSystem.Failure? = Bool.random(using: &rng) ? .noSpace : nil
                    trace.record(fault == nil ? "写入正常" : "空间满")
                    files.writeFailure = fault
                case 10...11:
                    let turns = Int.random(in: 0...12, using: &rng)
                    trace.record("系统自行重读，读到后隔\(turns)拍交出")
                    tasks.append(Task { await document.rereadBySystem { for _ in 0..<turns { await Task.yield() } } })
                case 12...13:
                    let id = ["GB18030", "EUC-JP", "Windows-1251", "CP437"].randomElement(using: &rng)!
                    trace.record("换成\(id)")
                    session.chooseEncoding(id)
                default:
                    let milliseconds = Int.random(in: 0...3000, using: &rng)
                    trace.record("推进\(milliseconds)毫秒")
                    await files.clock.advance(by: milliseconds, waiting: false)
                }
                for _ in 0..<Int.random(in: 0...6, using: &rng) { await Task.yield() }
                if let message = violation() { return XCTFail(trace.failure(message)) }
            }

            trace.record("收尾：原件修好，重新载入，接着写")
            files.writeFailure = nil
            for task in tasks { await task.value }
            files.writeExternally(versions[0], at: url)
            await session.scheduleExternalModificationCheck(force: true).value
            if session.hasExternalConflict { await resolve(session, keepingMine: false) }
            session.userEdited("最后写的。\n") {}
            let saved = await session.flushSaveIfNeeded()
            if let message = violation() { return XCTFail(trace.failure(message)) }
            guard saved, session.canEdit, files.text(at: url) == "最后写的。\n", await session.closeDocument() else {
                return XCTFail(trace.failure("原件修好以后写不进去或者关不掉"))
            }
        }
    }

    /// 和 App 的「保留我的版本」「重新载入」同样的先后，读不成、存不成就停下。
    private func resolve(_ session: DocumentSessionCore, keepingMine: Bool) async {
        await session.resolveConflictInQueue {
            if keepingMine, session.encoding.isReadOnly { return }
            let mine = session.latestTextSnapshot()
            guard let disk = await session.coordinatedReadDataWithModDate(), session.isStillResolvable else { return }
            let decoded = session.decode(disk.data)
            guard await session.saveConflictBackups(
                for: [], excludingContents: keepingMine ? ConflictContent(editorText: mine) : ConflictContent(decoded),
                extraDiskData: keepingMine ? disk.data : nil,
                extraLocalData: keepingMine ? nil : session.unsavedLocalDataForBackup
            ), session.isStillResolvable else { return }
            if keepingMine {
                session.noteKnownDiskModificationDate(disk.modDate)
                guard case .saved = await session.saveLocalConflictVersion(overwriting: SessionBackup.digest(disk.data)),
                      session.isStillResolvable else { return }
                session.refreshRemainingConflictStateAfterResolution()
            } else {
                await session.finishConflictResolutionAdoptingDisk(fallback: decoded, modDate: disk.modDate)
            }
        }
    }
}
