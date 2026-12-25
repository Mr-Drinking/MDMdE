// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 选编码、转成 UTF-8 的 App 流程（ADR-007「编码」）。规则和时序在包里（`EncodingChoiceTests`）。
@MainActor
final class EncodingMenuTests: XCTestCase {
    /// 系统支持的都在表里。系统以后加了新的，这里会失败，补一行就好。UTF-8、ASCII、带转义的ASCII不用选，DOS 861系统读错。
    func testTableCoversEverySystemEncoding() {
        let icelandic = String.Encoding(rawValue: 0x8000_0416)
        let unused: Set<String.Encoding> = [.utf8, .ascii, .nonLossyASCII, icelandic]
        // 第一个字母该是Ç。系统改好了，这里会失败，把它加回表里
        XCTAssertEqual(String(data: Data([0x80]), encoding: icelandic), "Ć")
        XCTAssertEqual(
            Set(String.availableStringEncodings).subtracting(unused).map(\.rawValue).sorted(),
            LegacyEncoding.all.map(\.encoding.rawValue).sorted()
        )
    }

    /// iOS上按代码页950读粤语用字不报错，字却没了：不能算读得通。
    func testBig5WithHongKongCharactersIsNotOffered() throws {
        let text = "佢哋喺度食嘢，好鍾意嗰間茶餐廳。\n"
        let data = try XCTUnwrap(text.data(using: XCTUnwrap(LegacyEncoding.named("Big5-HKSCS")).encoding))
        XCTAssertNil(DecodedDocumentText(decoding: data, as: "Big5"))
        XCTAssertEqual(DecodedDocumentText(decoding: data).text, text)
        XCTAssertEqual(EncodingChoices(for: data).common.first { $0.isGuess }?.id, "Big5-HKSCS")
    }

    /// 从横幅走到底：猜的不对就换一种，确认以后原件另存在旁边，接着写，存进去的是UTF-8。
    func testChoosingThenConvertingInAWindow() async throws {
        let (root, defaults) = makeIsolatedStorage()
        let folder = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = "Сегодня я закончил черновик третьей главы.\n"
        let bytes = try XCTUnwrap(text.data(using: XCTUnwrap(LegacyEncoding.named("KOI8-R")).encoding))
        let url = folder.appending(path: "旧稿.md")
        try bytes.write(to: url)

        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: folder)
        let app = SharedAppStore(store: store, defaults: defaults)
        let window = WindowModel(shared: app)
        await app.store.rescanAllWorkspacesAsync()
        window.openFile("旧稿.md")
        let session = try await loadedSession("旧稿.md", in: window)
        XCTAssertNotEqual(session.currentText, text)
        XCTAssertFalse(session.canEdit)

        // 弹窗开着的时候换了编码：照原来的字问的，撤下
        window.ask(.utf8Convert(PendingDocumentAction(path: "旧稿.md", sessionID: session.id, revision: session.mutationRevision, shownText: session.textRevision)))
        XCTAssertTrue(session.chooseEncoding("KOI8-R"))
        XCTAssertEqual(session.currentText, text)
        window.withdrawStaleDialogs()
        XCTAssertNil(window.pendingUTF8Convert)

        // 弹窗开着的时候原件在别处换了一篇：没人看过新的，撤下，晚到的确认也不转
        let old = PendingDocumentAction(path: "旧稿.md", sessionID: session.id, revision: session.mutationRevision, shownText: session.textRevision)
        window.ask(.utf8Convert(old))
        let other = try XCTUnwrap("Другой текст.\n".data(using: XCTUnwrap(LegacyEncoding.named("KOI8-R")).encoding))
        try other.write(to: url)
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertEqual(session.currentText, "Другой текст.\n")
        window.confirmUTF8Conversion(old)
        XCTAssertFalse(session.canEdit || session.isConvertingToUTF8)
        try bytes.write(to: url)
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertEqual(session.currentText, text)

        window.ask(.utf8Convert(PendingDocumentAction(path: "旧稿.md", sessionID: session.id, revision: session.mutationRevision, shownText: session.textRevision)))
        XCTAssertEqual(window.dialogs.all.first?.message(in: window)?.contains("俄文（KOI8-R）"), true)
        XCTAssertTrue(window.press("转为UTF-8并编辑"))
        try await waitUntil { session.canEdit }
        session.applyExternalBatchReplacement(text + "дальше\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text + "дальше\n")
        let copies = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("转换前的原件") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: XCTUnwrap(copies.first))), bytes)
        XCTAssertFalse(session.hasExternalConflict)
        _ = await session.closeDocument()
    }
}
