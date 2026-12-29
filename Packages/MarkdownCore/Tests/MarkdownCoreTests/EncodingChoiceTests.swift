// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 用户自己选编码，再转成 UTF-8（ADR-007「编码」）。转错了要找得回来，选好的编码要一直跟着这篇。
@available(macOS 14, iOS 17, *)
@MainActor
final class EncodingChoiceTests: XCTestCase {
    private static let samples: [(id: String, text: String)] = [
        ("GB18030", "# 日记\n\n今天把第三章的草稿改完了，明天开始写第四章。\n"),
        ("Big5", "# 日記\n\n今天把第三章的草稿改完了，明天開始寫第四章。\n"),
        ("Big5-HKSCS", "# 日記\n\n佢哋喺度食嘢，好鍾意嗰間茶餐廳。\n"),
        ("Shift_JIS", "# 日記\n\n今日は第三章の下書きを直した。明日から第四章を書き始める。\n"),
        ("EUC-JP", "# 日記\n\n今日は第三章の下書きを直した。明日から第四章を書き始める。\n"),
        ("EUC-KR", "# 일기\n\n오늘은 세 번째 장의 초고를 고쳤다. 내일부터 네 번째 장을 쓴다.\n"),
        ("Windows-1251", "# Дневник\n\nСегодня я закончил черновик третьей главы.\n"),
        ("Windows-1252", "# Journal\n\nJ’ai terminé le troisième chapitre, déjà relu à voix haute.\n"),
    ]

    private static func bytes(_ id: String, _ text: String? = nil) throws -> Data {
        let text = text ?? samples.first { $0.id == id }?.text
        return try XCTUnwrap(XCTUnwrap(text).data(using: XCTUnwrap(LegacyEncoding.named(id)).encoding))
    }

    private let url = URL(fileURLWithPath: "/local/旧稿.md")
    private let files = MemoryFileSystem()
    private let disk = MemoryBackups()
    private lazy var backups = SessionBackups(storage: disk)
    private lazy var pool = makePool()

    private func makePool() -> SessionPool<DocumentSessionCore> {
        let pool = SessionPool<DocumentSessionCore>(workspace: files, files: files, backups: backups)
        pool.backupOrigin = { _, url in BackupOrigin(url: url, fileID: url.path) }
        return pool
    }

    private func makeSession(_ id: SessionID = UUID(), path: WorkspacePath = "旧稿.md", at url: URL) -> DocumentSessionCore {
        DocumentSessionCore(id: id, logicalPath: path, document: MemoryDocument(fileURL: url, files: files), files: files, clock: files.clock)
    }

    private func open(_ data: Data) async throws -> DocumentSessionCore {
        files.install(data, at: url)
        let session = try XCTUnwrap(pool.obtain(path: "旧稿.md", fileURL: url, reuse: { _ in }) { self.makeSession(at: self.url) })
        await session.waitForOpening()
        XCTAssertTrue(session.isLoaded)
        return session
    }

    private var copies: [Data] { files.copies.compactMap(files.data(at:)) }

    // MARK: 编码表和菜单

    func testTableHasNoDuplicates() {
        let all = LegacyEncoding.common + LegacyEncoding.more
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertEqual(Set(all.map(\.name)).count, all.count)
        XCTAssertEqual(Set(all.map(\.encoding.rawValue)).count, all.count)
        // 旧版的备份里存着这几个名字
        for id in ["GB18030", "Big5", "UTF-16", "UTF-16 LE", "UTF-16 BE"] { XCTAssertEqual(LegacyEncoding.named(id)?.id, id) }
    }

    /// 每种编码写的稿：猜得对、排在外层；读不通的列在后面，一种也不少。
    func testMenuPutsTheRightEncodingOutside() throws {
        for (id, text) in Self.samples {
            let data = try Self.bytes(id)
            let decoded = DecodedDocumentText(decoding: data)
            XCTAssertEqual(decoded.encoding.shownAs, id)
            XCTAssertEqual(decoded.text, text, id)
            let choices = EncodingChoices(for: data)
            XCTAssertEqual(choices.common.filter(\.isGuess).map(\.id), [id])
            XCTAssertTrue(choices.more.allSatisfy { !$0.isGuess }, id)
            let listed = (choices.common + choices.more).map(\.encoding)
            XCTAssertEqual(Set(listed + choices.unreadable), Set(LegacyEncoding.common + LegacyEncoding.more), id)
            XCTAssertEqual(listed.count + choices.unreadable.count, LegacyEncoding.common.count + LegacyEncoding.more.count, id)
            XCTAssertTrue(listed.allSatisfy { DecodedDocumentText(decoding: data, as: $0.id) != nil }, id)
            XCTAssertTrue(choices.unreadable.allSatisfy { DecodedDocumentText(decoding: data, as: $0.id) == nil }, id)
            XCTAssertFalse(choices.common.contains { $0.id.hasPrefix("UTF-16") }, id)
            // 只用0x80以下字节的编码，读不了要选编码的文稿
            for sevenBit in ["ISO-2022-JP", "HZ-GB-2312", "UTF-7"] { XCTAssertFalse(listed.contains { $0.id == sevenBit }, id) }
        }
    }

    /// 两种 Big5 都读得通时读出来一样，外层只列一种；有粤语用字的，普通 Big5 读不通。
    func testHongKongCharactersNeedTheExtendedBig5() throws {
        XCTAssertFalse(EncodingChoices(for: try Self.bytes("Big5")).common.contains { $0.id == "Big5-HKSCS" })
        XCTAssertTrue(EncodingChoices(for: try Self.bytes("Big5-HKSCS")).unreadable.contains { $0.id == "Big5" })
    }

    /// 带 0x00 的只有 UTF-16 读得通；有标记的不必再选大小端。
    func testUTF16Menu() throws {
        let units = Array("短。\n".utf16)
        let little = Data(units.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        XCTAssertTrue(EncodingChoices(for: little).common.map(\.id).contains("UTF-16 LE"))
        XCTAssertEqual(EncodingChoices(for: [0xFF, 0xFE] + little).common.map(\.id), ["UTF-16"])
        XCTAssertNil(DecodedDocumentText(decoding: [0xFF, 0xFE] + little.dropLast(), as: "UTF-16"), "少半个字")
        XCTAssertNil(DecodedDocumentText(decoding: little, as: "UTF-16"), "没有标记，大小端要自己选")
    }

    /// Word 的项目符号存成 UTF-16 是私用区的字，真写在文件里，不是坏的。旧编码读出私用区照旧算读不通。
    func testPrivateUseCharactersInUTF16() throws {
        let text = "会议记录\n\u{F0B7} 第一项\n", little = Data(text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        XCTAssertEqual(DecodedDocumentText(decoding: [0xFF, 0xFE] + little).encoding, .legacy("UTF-16"))
        let unmarked = DecodedDocumentText(decoding: little)
        XCTAssertEqual(unmarked.encoding, .undetermined(guess: "UTF-16 LE"))
        XCTAssertEqual(unmarked.text, text)
    }

    /// 开头几千字节全是链接、代码，正文在后面：照正文猜，不照开头猜。正文到后面才出现猜不中的字，换一种再猜。
    func testLongASCIIPrefixDoesNotMisleadTheGuess() throws {
        let prefix = String(repeating: "- [link title](https://example.com/a/b/c?d=e) and some text\n", count: 90)
        for (id, text) in Self.samples {
            let long = prefix + String(repeating: text, count: 8) + prefix
            let decoded = DecodedDocumentText(decoding: try Self.bytes(id, long))
            XCTAssertEqual(decoded.encoding.shownAs, id)
            XCTAssertTrue(decoded.text == long, id)
        }
        let common = String(repeating: "今天把第三章的草稿改完了，明天開始寫第四章。\n", count: 200)
        let late = common + "佢哋喺度食嘢，好鍾意嗰間茶餐廳。\n"
        XCTAssertTrue(DecodedDocumentText(decoding: try Self.bytes("Big5-HKSCS", late)).text == late)
    }

    func testUTF8AndDamagedUTF8CannotBeReadAsAnotherEncoding() {
        let text = "今天把第三章的草稿改完了，明天开始写第四章。\n"
        var damaged = Data(text.utf8)
        damaged.remove(at: 10)
        for id in ["GB18030", "Windows-1251", "CP437"] {
            XCTAssertNil(DecodedDocumentText(decoding: Data(text.utf8), as: id))
            XCTAssertNil(DecodedDocumentText(decoding: damaged, as: id))
            XCTAssertEqual(DecodedDocumentText(decoding: damaged, preferring: id).encoding, .damaged)
        }
    }

    /// 旧 DOS 文件末尾的 0x1A 不妨碍选。
    func testTrailingDOSMarkerDoesNotBlockTheChoice() throws {
        let data = try Self.bytes("GB18030") + [0x1A]
        XCTAssertEqual(DecodedDocumentText(decoding: data, as: "GB18030")?.text.hasPrefix("# 日记\n"), true)
    }

    // MARK: 换编码

    /// 只换显示：原件一个字节不动，关得掉，重读磁盘、系统自己重读都还照选的读。
    func testChoosingAnEncodingOnlyChangesWhatIsShown() async throws {
        let bytes = try Self.bytes("EUC-KR"), session = try await open(bytes)
        let right = session.currentText
        XCTAssertTrue(session.chooseEncoding("GB18030"))
        XCTAssertEqual(session.encoding, .legacy("GB18030"))
        XCTAssertNotEqual(session.currentText, right)
        let shown = session.currentText
        let document = try XCTUnwrap(session.backing as? MemoryDocument)
        await document.rereadBySystem()
        files.writeExternally(bytes, at: url)
        await session.scheduleExternalModificationCheck(force: true).value
        // 只多了一行：还照选的读
        files.writeExternally(bytes + Data("ok\n".utf8), at: url)
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertEqual(session.encoding, .legacy("GB18030"))
        XCTAssertEqual(session.currentText, shown + "ok\n")
        XCTAssertFalse(session.canEdit || session.hasUnsavedChanges || session.hasExternalConflict)

        XCTAssertFalse(session.chooseEncoding("Shift_JIS-没有这种"))
        XCTAssertFalse(session.chooseEncoding("UTF-16"), "读不通的不换")
        XCTAssertEqual(session.encoding, .legacy("GB18030"))
        XCTAssertTrue(session.chooseEncoding("EUC-KR"))
        XCTAssertEqual(session.currentText, right + "ok\n")
        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
        XCTAssertTrue(files.writeLog.isEmpty && files.copies.isEmpty && disk.drafts.isEmpty)
    }

    func testDamagedAndUTF8DocumentsOfferNoChoice() async throws {
        var damaged = Data("今天把第三章的草稿改完了，明天开始写第四章。\n".utf8)
        damaged.remove(at: 10)
        let session = try await open(damaged)
        XCTAssertFalse(session.canChooseEncoding || session.chooseEncoding("GB18030"))
        XCTAssertEqual(session.encoding, .damaged)
        files.writeExternally("好的。\n", at: url)
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertFalse(session.canChooseEncoding || session.chooseEncoding("GB18030"))
        XCTAssertTrue(session.canEdit)
    }

    // MARK: 转换

    /// 猜的、自己选的都能转：先有原件的副本，再写原件，之后就是普通的 UTF-8 稿。
    func testConversionKeepsACopyOfTheOriginalBytes() async throws {
        for (id, text) in Self.samples {
            let bytes = try Self.bytes(id), before = files.copies.count
            pool = makePool()
            let session = try await open(bytes)
            let outcome = await session.convertShownText()
            XCTAssertEqual(outcome, .converted, id)
            XCTAssertEqual(files.data(at: url), bytes, "写原件由平常的保存做")
            XCTAssertEqual(copies.dropFirst(before), [bytes], id)
            XCTAssertTrue(files.copies.last?.lastPathComponent.hasPrefix("旧稿 (转换前的原件 ") == true)
            XCTAssertTrue(session.canEdit && session.hasUnsavedChanges, id)
            await files.clock.advance(by: 2500)
            XCTAssertEqual(files.text(at: url), text, "\(id)：没打字也要存成UTF-8")
            session.applyExternalBatchReplacement(session.currentText + "续写。\n")
            await files.clock.advance(by: 5000)
            XCTAssertEqual(files.text(at: url), text + "续写。\n", id)
            XCTAssertNil(session.backing.chosenEncoding, "原件已经是UTF-8，不再照旧编码读")
            let closed = await session.closeDocument()
            XCTAssertTrue(closed)
        }
    }

    /// 选错了编码转换、又写了字：原来的字节在副本里，照对的编码还读得出。
    func testConvertingWithTheWrongEncodingCanBeUndoneFromTheCopy() async throws {
        let bytes = try Self.bytes("EUC-KR"), session = try await open(bytes)
        session.chooseEncoding("GB18030")
        let outcome = await session.convertShownText()
        XCTAssertEqual(outcome, .converted)
        session.applyExternalBatchReplacement("改过的字\n")
        await files.clock.advance(by: 5000)
        XCTAssertEqual(files.text(at: url), "改过的字\n")
        XCTAssertEqual(copies.first.flatMap { DecodedDocumentText(decoding: $0, as: "EUC-KR")?.text }, Self.samples.first { $0.id == "EUC-KR" }?.text)
    }

    /// 副本存不下就不转换，原件不动、照旧只读；有空间了再点一次就能转。
    func testNoConversionWithoutACopy() async throws {
        let bytes = try Self.bytes("Shift_JIS"), session = try await open(bytes)
        files.writeFailure = .noSpace
        let failed = await session.convertShownText()
        XCTAssertEqual(failed, .copyFailed)
        XCTAssertFalse(session.canEdit || session.hasUnsavedChanges || session.isConvertingToUTF8)
        await files.clock.advance(by: 20000)
        XCTAssertEqual(files.data(at: url), bytes)
        XCTAssertTrue(files.copies.isEmpty && disk.drafts.isEmpty)
        files.writeFailure = nil

        files.contentFailure = .permissionDenied
        let unreadable = await session.convertShownText()
        XCTAssertEqual(unreadable, .unreadable)
        XCTAssertFalse(session.canEdit)
        files.contentFailure = nil

        let converted = await session.convertShownText()
        XCTAssertEqual(converted, .converted)
        XCTAssertTrue(session.canEdit)
    }

    /// 点「转换」时原件已经是别的内容，或者弹窗开着的时候换过编码：不转，换上现在的，看过再点。
    func testOutdatedRequestsDoNotConvert() async throws {
        let session = try await open(try Self.bytes("EUC-JP"))
        session.chooseEncoding("Windows-1251")
        let stale = await session.convertToUTF8AndEdit(from: "EUC-JP")
        XCTAssertEqual(stale, .outdated)
        XCTAssertFalse(session.canEdit)

        let newer = try Self.bytes("EUC-JP", "別の日記です。今日は雨が降っていた。\n")
        files.writeExternally(newer, at: url)
        session.chooseEncoding("EUC-JP")
        let outcome = await session.convertShownText()
        XCTAssertEqual(outcome, .outdated)
        XCTAssertEqual(session.currentText, "別の日記です。今日は雨が降っていた。\n")
        XCTAssertFalse(session.canEdit)
        XCTAssertEqual(files.data(at: url), newer)
        XCTAssertTrue(files.copies.isEmpty)
        let again = await session.convertShownText()
        XCTAssertEqual(again, .converted)
        XCTAssertEqual(copies, [newer])
    }

    /// 核对过文字、点了转换，轮到之前原件在别处换了一篇，已经载入：没人看过新的，不转。
    func testContentReplacedAfterTheUserLookedIsNotConverted() async throws {
        let session = try await open(try Self.bytes("Shift_JIS")), seen = session.textRevision
        let newer = try Self.bytes("Shift_JIS", "別の日記です。今日は雨が降っていた。\n")
        files.writeExternally(newer, at: url)
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertEqual(session.encoding.shownAs, "Shift_JIS")
        let outcome = await session.convertToUTF8AndEdit(from: "Shift_JIS", showing: seen)
        XCTAssertEqual(outcome, .outdated)
        XCTAssertFalse(session.canEdit)
        await files.clock.advance(by: 20000)
        XCTAssertEqual(files.data(at: url), newer)
        XCTAssertTrue(files.copies.isEmpty)
        let again = await session.convertToUTF8AndEdit(from: "Shift_JIS", showing: session.textRevision)
        XCTAssertEqual(again, .converted)
    }

    /// 副本还在写，原件在别处换了，系统也重读过了：转的是用户看过的那份，新的那一版不盖掉，进冲突由用户选。
    func testOriginalReplacedWhileTheCopyIsWritten() async throws {
        let bytes = try Self.bytes("GB18030"), newer = try Self.bytes("GB18030", "另一台设备上重写的一篇，内容完全不同。\n")
        let session = try await open(bytes), document = try XCTUnwrap(session.backing as? MemoryDocument)
        files.holdCoordination()
        let conversion = Task { await session.convertShownText() }
        for _ in 0..<20 where files.heldCount == 0 { await Task.yield() }
        files.releaseCoordination()
        files.holdCoordination()
        for _ in 0..<50 where files.heldCount == 0 { await Task.yield() }
        XCTAssertEqual(files.heldCount, 1, "停在写副本上")
        XCTAssertTrue(session.isConvertingToUTF8)
        XCTAssertFalse(session.chooseEncoding("Windows-1251"), "正在转换，不能换")
        files.writeExternally(newer, at: url)
        document.onExternalReload?(DecodedDocumentText(decoding: newer, preferring: document.chosenEncoding))
        files.releaseCoordination()
        let outcome = await conversion.value
        XCTAssertEqual(outcome, .converted)
        XCTAssertEqual(session.currentText, Self.samples[0].text)
        XCTAssertEqual(copies, [bytes])
        await files.clock.advance(by: 20000)
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertEqual(files.data(at: url), newer)
    }

    /// 转换途中 iCloud 出了问题：冻结优先，不放开编辑，原件不动。
    func testFreezeDuringConversion() async throws {
        let bytes = try Self.bytes("GB18030"), session = try await open(bytes)
        files.holdCoordination()
        let conversion = Task { await session.convertShownText() }
        for _ in 0..<20 where files.heldCount == 0 { await Task.yield() }
        XCTAssertTrue(session.freeze(generation: 1))
        files.releaseCoordination()
        let outcome = await conversion.value
        XCTAssertEqual(outcome, .outdated)
        XCTAssertFalse(session.canEdit || session.hasUnsavedChanges || session.canChooseEncoding)
        await files.clock.advance(by: 20000)
        XCTAssertEqual(files.data(at: url), bytes)
    }

    // MARK: 重启恢复

    /// 选的和 App 自己猜的不一样，确认转换、写了字，还没存进原件就退出：重启后接着写，不误报冲突。
    func testChosenEncodingSurvivesARestart() async throws {
        let bytes = try Self.bytes("EUC-KR"), session = try await open(bytes)
        session.chooseEncoding("GB18030")
        await session.convertShownText()
        _ = await session.backUpNow()?.value
        let draft = try XCTUnwrap(disk.drafts[session.id])
        XCTAssertEqual(draft.confirmedEncoding, "GB18030")
        XCTAssertNotEqual(DecodedDocumentText(decoding: bytes).encoding.shownAs, "GB18030")
        XCTAssertEqual(files.data(at: url), bytes)

        pool = makePool()
        let restored = try XCTUnwrap(pool.restore(draft, at: url) { self.makeSession(draft.id, at: self.url) })
        await restored.waitForOpening()
        XCTAssertFalse(restored.hasExternalConflict)
        XCTAssertTrue(restored.canEdit)
        XCTAssertEqual(restored.currentText, draft.text)
        await files.clock.advance(by: 5000)
        XCTAssertEqual(files.text(at: url), draft.text)
        XCTAssertEqual(copies, [bytes])
    }

    /// 同一份备份的另一个入口：重启时 iCloud 不正常，先恢复成冻结页，之后重新载入。再写的备份也还记着是选的。
    func testChosenEncodingSurvivesAFrozenRestart() async throws {
        let account = Data("account-A".utf8), generation = UUID(), url = URL(fileURLWithPath: "/cloud/旧稿.md")
        let bytes = try Self.bytes("EUC-KR"), origin = BackupOrigin(url: url, fileID: url.path, account: account, generation: generation)
        pool.backupOrigin = { _, _ in origin }
        files.install(bytes, at: url)
        for confirmed in [true, nil] {
            let draft = SessionBackup(
                id: UUID(), revision: 3, text: "备份里的字\n", logicalPath: "iCloud://旧稿.md", origin: origin,
                fingerprint: SessionBackup.digest(bytes), legacyEncoding: "GB18030", detached: false, tabIDs: [], isEncodingConfirmed: confirmed
            )
            files.iCloudFreeze = ICloudFreezeMachine()
            let generation = files.iCloudFreeze.apply(.unavailable(.notSignedIn)).generation
            pool = makePool()
            pool.backupOrigin = { _, _ in origin }
            pool.freezeICloudSessions(generation: generation, oldRoot: URL(fileURLWithPath: "/cloud"), activeTabSessionIDs: [])
            let session = try XCTUnwrap(pool.restore(draft, at: url) { self.makeSession(draft.id, path: "iCloud://旧稿.md", at: url) })
            await session.waitForOpening()
            XCTAssertTrue(session.isFrozen)
            _ = await session.backUpNow()?.value
            XCTAssertEqual(disk.drafts[draft.id]?.isEncodingConfirmed, confirmed)
            let outcomes = await pool.reloadFrozenICloudSessions(
                expectedGeneration: generation, accountChanged: false,
                resolveTargetResult: { _ in .ready(url) }, isStillNormal: { true },
                makeFreshDocument: { _, url in (MemoryDocument(fileURL: url, files: self.files), self.files) }
            )
            // 旧版备份里是 App 自己认的，和现在认出来的对不上，就不能接着写
            XCTAssertEqual(outcomes[session.id], confirmed == true ? .resumedDirty : .enteredConflict)
            await files.clock.advance(by: 20000)
            XCTAssertEqual(files.data(at: url), confirmed == true ? Data("备份里的字\n".utf8) : bytes)
            files.install(bytes, at: url)
        }
    }

    /// 没有确认过的不写这一项，旧格式的校验和不变。
    func testBackupOmitsTheFlagUnlessConfirmed() throws {
        let draft = SessionBackup(
            id: UUID(), revision: 1, text: "字\n", logicalPath: "a.md", origin: BackupOrigin(url: url, fileID: nil),
            fingerprint: Data(repeating: 0, count: 32), legacyEncoding: "GB18030", detached: false, tabIDs: []
        )
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(draft), as: UTF8.self).contains("isEncodingConfirmed"))
        XCTAssertNil(draft.confirmedEncoding)
    }
}
