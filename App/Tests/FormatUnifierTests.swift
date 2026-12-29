// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 「统一格式」：设置里改所有文稿，「更多」里改当前这一篇。列表怎么改在包里测（`ListFormatTests`），开着的一篇轮到时的先后在 `SessionRewriteTests`。
@MainActor
final class FormatUnifierTests: XCTestCase {
    private struct Env {
        let files: FolderEnvironment
        let store: WorkspaceStore
        let shared: SharedAppStore
        let win: WindowModel

        func url(_ name: String) -> URL { files.documents.appending(path: name) }
        func bytes(_ url: URL) throws -> Data { try Data(contentsOf: url) }
        func text(_ name: String) throws -> String { String(decoding: try Data(contentsOf: url(name)), as: UTF8.self) }
    }

    /// 本机的几篇：名字和内容。
    private func makeEnv(_ texts: [String: String]) async throws -> Env {
        let files = try makeFolderEnvironment()
        for (name, text) in texts {
            let url = files.documents.appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let store = WorkspaceStore(defaults: files.defaults, documentsDirectoryURL: files.documents)
        let shared = SharedAppStore(store: store, defaults: files.defaults, backupDirectory: files.root.appending(path: "Backups"))
        await store.rescanAllWorkspacesAsync()
        return Env(files: files, store: store, shared: shared, win: WindowModel(shared: shared, isPrimaryWindow: false))
    }

    private var asked: (WindowModel) -> PendingFormatUnification? {
        { win in win.dialogs.all.lazy.compactMap { if case .unifyFormats(let request) = $0 { request } else { nil } }.first }
    }

    private func buttons(_ win: WindowModel) -> [String] { win.dialogs.all.first?.buttons(in: win).map(\.title) ?? [] }

    private func tap(_ title: String, in win: WindowModel) throws {
        try XCTUnwrap(win.dialogs.all.first?.buttons(in: win).first { $0.title == title }, "没有「\(title)」").action(win, "")
    }

    // MARK: 所有文稿

    /// 没打开的、开着没存的、外部文件夹里的都改；不用改的一个字节不动。恢复以后逐字节还原。
    func testEveryDocumentIsUnifiedAndRestored() async throws {
        let env = try await makeEnv([
            "库/甲.md": "* 甲\r\n    * 子\r\n\r\n\r\n", "库/开着.md": "* 开着\n", "库/没列表.md": "正文\r\n\r\n", "库/已经是.md": "- 是\n  - 子", "库/记事.txt": "* 不是Markdown\n",
        ])
        let outside = try makeFolder(env.files, "外部/资料", ["丙.md": "+ 丙\n"])
        try await pick(outside, in: env.win)
        let created = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: env.url("库/甲.md").path)[.creationDate] as? Date)
        let session = try await loadedSession("库/开着.md", in: env.win)
        appendTextWithoutKeyboard("* 没存的", to: session, in: env.win)
        session.userEdited("* 开着\n* 没存的", synchronizeEditors: {})
        let names = ["库/没列表.md", "库/已经是.md", "库/记事.txt"], untouched = try names.map { try env.bytes(env.url($0)) }
        let before = (try env.bytes(env.url("库/甲.md")), try env.bytes(outside.appending(path: "丙.md")))

        env.win.requestUnifyAll()
        try await waitUntil("问要不要统一") { self.asked(env.win) != nil }
        XCTAssertEqual(asked(env.win)?.paths.count, 3)
        XCTAssertEqual(buttons(env.win), ["取消", "统一格式"], "没有换写法，不用「以后再说」")
        let message = try XCTUnwrap(env.win.dialogs.all.first?.message(in: env.win))
        XCTAssertTrue(message.contains("3篇文稿") && message.contains("1篇在外部文件夹中"), message)
        try tap("统一格式", in: env.win)
        try await waitUntil("做完") { env.win.toastMessage != nil }
        XCTAssertEqual(env.win.toastMessage, "已统一3篇文稿的格式")
        XCTAssertEqual(try env.text("库/甲.md"), "- 甲\n  - 子\n")
        XCTAssertEqual(try env.text("库/开着.md"), "- 开着\n- 没存的\n")
        XCTAssertEqual(session.currentText, "- 开着\n- 没存的")
        XCTAssertFalse(session.hasUnsavedChanges || session.hasExternalConflict)
        XCTAssertEqual(try env.bytes(outside.appending(path: "丙.md")), Data("- 丙\n".utf8))
        XCTAssertEqual(try names.map { try env.bytes(env.url($0)) }, untouched)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: env.url("库/甲.md").path)[.creationDate] as? Date, created, "还是原来那个文件")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: env.url("库").path).count, 5, "不留临时文件、副本")
        XCTAssertEqual(env.shared.formats.originalCount, 3)
        XCTAssertNil(env.shared.formats.work)

        env.win.toastMessage = nil
        env.win.requestRestoreFormats()
        XCTAssertEqual(buttons(env.win), ["恢复", "删除原件", "取消"])
        try tap("恢复", in: env.win)
        try await waitUntil("恢复完") { env.win.toastMessage != nil }
        XCTAssertEqual(env.win.toastMessage, "已恢复3篇文稿")
        XCTAssertEqual(try env.bytes(env.url("库/甲.md")), before.0)
        XCTAssertEqual(try env.bytes(outside.appending(path: "丙.md")), before.1)
        XCTAssertEqual(try env.text("库/开着.md"), "* 开着\n* 没存的\n")
        XCTAssertEqual(session.currentText, "* 开着\n* 没存的\n")
        XCTAssertEqual(env.shared.formats.originalCount, 0)
    }

    /// 动不了的一个字节不变，别的照改，做完说清楚哪几篇、为什么。
    func testWhatCannotBeChangedIsSkippedAndNamed() async throws {
        let env = try await makeEnv(["库/甲.md": "* 甲\n", "库/只读.md": "* 只读\n", "库/冲突.md": "* 冲突\n", "库/node_modules/包/README.md": "* 依赖\n"])
        let legacy = try XCTUnwrap("* 旧编码的日记，今天下雨了。\n".data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))))
        try legacy.write(to: env.url("库/旧编码.md"))
        try FileManager.default.createSymbolicLink(at: env.url("库/替身.md"), withDestinationURL: env.url("库/甲.md"))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: env.url("库/只读.md").path)
        await env.store.rescanAllWorkspacesAsync()
        let conflicted = try await loadedSession("库/冲突.md", in: env.win)
        conflicted.hasExternalConflict = true

        env.win.requestUnifyAll()
        try await waitUntil { self.asked(env.win) != nil }
        XCTAssertFalse(try XCTUnwrap(asked(env.win)).paths.contains("库/node_modules/包/README.md"))
        try tap("统一格式", in: env.win)
        try await waitUntil("说明") { env.win.pendingErrorAlert != nil }
        let alert = try XCTUnwrap(env.win.pendingErrorAlert)
        XCTAssertEqual(alert.title, "4篇文稿未统一")
        for line in ["已统一1篇文稿的格式。", "“旧编码.md”：不是UTF-8编码，需要先转换。", "“冲突.md”：有冲突的版本尚未处理。"] { XCTAssertTrue(alert.message.contains(line), "\(line)\n\(alert.message)") }
        for line in ["“只读.md”：文件是只读的。", "“替身.md”：是指向另一个文件的链接。"] { XCTAssertTrue(alert.message.contains(line), "\(line)\n\(alert.message)") }
        XCTAssertEqual(try env.text("库/甲.md"), "- 甲\n")
        XCTAssertEqual(try env.text("库/只读.md"), "* 只读\n")
        XCTAssertEqual(try env.text("库/冲突.md"), "* 冲突\n")
        XCTAssertEqual(try env.text("库/node_modules/包/README.md"), "* 依赖\n")
        XCTAssertEqual(try env.bytes(env.url("库/旧编码.md")), legacy)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: env.url("库/替身.md").path), env.url("库/甲.md").path, "替身还是替身")
        XCTAssertEqual(env.shared.formats.originalCount, 1)
    }

    /// 留不下原件的不改。统一以后又写过的，恢复时不动，原件还留着；换回去了才不留。
    func testOriginalsComeFirst() async throws {
        let env = try await makeEnv(["库/甲.md": "* 甲\n", "库/乙.md": "* 乙\n"])
        let blocked = env.files.root.appending(path: "Backups").appendingPathExtension("originals")
        try Data("占着这个名字".utf8).write(to: blocked)
        let paths: [WorkspacePath] = ["库/甲.md", "库/乙.md"], formats = env.shared.formats
        let failed = await formats.unify(paths, as: ListFormat(), permit: nil)
        XCTAssertEqual(failed?.skipped.map(\.reason), [.copyFailed, .copyFailed])
        XCTAssertEqual(try env.text("库/甲.md"), "* 甲\n")
        try FileManager.default.removeItem(at: blocked)

        let done = await formats.unify(paths, as: ListFormat(), permit: nil)
        XCTAssertEqual(done?.changed, 2)
        try Data("- 甲\n- 又写的\n".utf8).write(to: env.url("库/甲.md"))
        let restored = await formats.restore(permit: nil)
        XCTAssertEqual(restored?.changed, 1)
        XCTAssertEqual(restored?.skipped.map(\.reason), [.edited])
        XCTAssertEqual(try env.text("库/甲.md"), "- 甲\n- 又写的\n")
        XCTAssertEqual(try env.text("库/乙.md"), "* 乙\n")
        XCTAssertEqual(formats.originals.all().map(\.path), ["库/甲.md"])
        formats.deleteOriginals()
        XCTAssertEqual(formats.originalCount, 0)
        XCTAssertEqual(try env.text("库/甲.md"), "- 甲\n- 又写的\n", "删的是留下的原件，不是文稿")
    }

    /// 改了名的说找不到，原件还留着，改回来就能恢复。留了原件、还没改就被结束的，开着没开着都算恢复。
    func testRestoringWhatMovedOrWasNeverRewritten() async throws {
        let env = try await makeEnv(["库/甲.md": "* 甲\n", "库/乙.md": "* 乙\n", "库/丙.md": "* 丙\n"]), formats = env.shared.formats
        let done = await formats.unify(["库/甲.md"], as: ListFormat(), permit: nil)
        XCTAssertEqual(done?.changed, 1)
        for name in ["乙", "丙"] { try formats.originals.keep(Data("* \(name)\n".utf8), of: WorkspacePath(.local, ["库", name + ".md"]), rewrittenAs: Data("- \(name)\n".utf8)) }
        _ = try await loadedSession("库/丙.md", in: env.win)
        let renamed = try await env.store.rename(path: "库/甲.md", to: "改名.md", cloudPermit: nil)
        let first = await formats.restore(permit: nil)
        XCTAssertEqual(first?.changed, 2)
        XCTAssertEqual(first?.skipped.map(\.reason), [.missing])
        XCTAssertEqual(["库/改名.md", "库/乙.md", "库/丙.md"].map { try? env.text($0) }, ["- 甲\n", "* 乙\n", "* 丙\n"])
        XCTAssertEqual(formats.originalCount, 1)
        _ = try await env.store.rename(path: renamed, to: "甲.md", cloudPermit: nil)
        let second = await formats.restore(permit: nil)
        XCTAssertEqual(second?.changed, 1)
        XCTAssertEqual(try env.text("库/甲.md"), "* 甲\n")
    }

    /// 此刻读不出的不当成已经统一：另外列出来，读得出了照样改。
    func testWhatCannotBeReadIsNotCalledUnified() async throws {
        let env = try await makeEnv(["库/甲.md": "- 已经是\n", "库/锁着.md": "* 锁着\n"]), locked = env.url("库/锁着.md").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        env.win.requestUnifyAll()
        try await waitUntil { self.asked(env.win) != nil }
        let request = try XCTUnwrap(asked(env.win))
        XCTAssertEqual(request.paths, [])
        XCTAssertEqual(request.unchecked, ["库/锁着.md"])
        XCTAssertTrue(try XCTUnwrap(env.win.dialogs.all.first?.message(in: env.win)).hasPrefix("1篇尚未下载或无法读取"))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked)
        try tap("统一格式", in: env.win)
        try await waitUntil { env.win.toastMessage != nil }
        XCTAssertEqual(try env.text("库/锁着.md"), "- 锁着\n")
    }

    /// 停在一篇上：做完的算数，剩下的没动；接着再来一次就都做完。
    func testStoppingHalfway() async throws {
        let names = (1...6).map { "库/\($0).md" }, env = try await makeEnv(Dictionary(uniqueKeysWithValues: names.map { ($0, "* 字\n") }))
        let formats = env.shared.formats, paths = names.map { WorkspacePath(.local, $0.split(separator: "/").map(String.init)) }
        let release = await occupy(env.url("库/3.md"))
        let first = Task { await formats.unify(paths, as: ListFormat(), permit: nil) }
        try await waitUntil("停在第三篇") { formats.work == .unifying(done: 2, total: 6) }
        try await Task.sleep(for: .milliseconds(100))
        let another = await formats.unify(paths, as: ListFormat(), permit: nil)
        XCTAssertNil(another, "一笔没做完，不开始第二笔")
        formats.stop()
        let report = await first.value
        XCTAssertEqual(report?.isStopped, true)
        XCTAssertEqual(report?.changed, 2)
        XCTAssertEqual(try names.map(env.text), ["- 字\n", "- 字\n"] + Array(repeating: "* 字\n", count: 4))
        release.signal()
        let rest = await formats.unify(paths, as: ListFormat(), permit: nil)
        XCTAssertEqual(rest?.changed, 4)
        XCTAssertEqual(Set(try names.map(env.text)), ["- 字\n"])
        XCTAssertEqual(formats.originalCount, 6)
    }

    // MARK: 没下载的

    /// 先下载再看要不要改；等不到的跳过，后面没下载的不再久等，已经在本机的照改。正等着下载时点「停止」马上停。
    func testUndownloadedDocuments() async throws {
        let files = try makeFolderEnvironment(), cloud = files.root.appending(path: "Cloud/Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        for name in ["甲", "乙", "丙", "丁"] { try Data("占位".utf8).write(to: cloud.appending(path: ".\(name).md.icloud")) }
        try Data("* 本机\n".utf8).write(to: files.documents.appending(path: "本机.md"))
        // 甲、丁下得来，乙、丙一直没有回音
        let store = WorkspaceStore(
            defaults: files.defaults, documentsDirectoryURL: files.documents, iCloudDocumentsDirectoryURL: cloud,
            downloadUbiquitousItem: { url, placeholder in
                guard url.lastPathComponent != "乙.md", url.lastPathComponent != "丙.md" else {
                    try await Task.sleep(for: .seconds(600))
                    throw CancellationError()
                }
                try? FileManager.default.removeItem(at: XCTUnwrap(placeholder))
                try Data((url.lastPathComponent == "甲.md" ? "* 云端\n" : "- 已经是\n").utf8).write(to: url)
                return url
            }
        )
        let shared = SharedAppStore(store: store, defaults: files.defaults), formats = shared.formats
        await store.rescanAllWorkspacesAsync()
        let found = await formats.candidates(for: ListFormat())
        XCTAssertEqual(found.toChange, ["本机.md"])
        XCTAssertEqual(Set(found.unchecked), ["iCloud://甲.md", "iCloud://乙.md", "iCloud://丙.md", "iCloud://丁.md"])

        formats.patience = .milliseconds(300)
        let paths: [WorkspacePath] = ["iCloud://甲.md", "iCloud://乙.md", "iCloud://丙.md", "iCloud://丁.md", "本机.md"]
        let report = await formats.unify(paths, as: ListFormat(), permit: try store.iCloudImportPermit())
        XCTAssertEqual(report?.changed, 2)
        XCTAssertEqual(report?.skipped.map(\.path), ["iCloud://乙.md", "iCloud://丙.md"])
        XCTAssertEqual(report?.skipped.map(\.reason), [.undownloaded, .undownloaded])
        XCTAssertEqual(try String(contentsOf: cloud.appending(path: "甲.md"), encoding: .utf8), "- 云端\n")
        XCTAssertEqual(try String(contentsOf: cloud.appending(path: "丁.md"), encoding: .utf8), "- 已经是\n")
        XCTAssertEqual(try String(contentsOf: files.documents.appending(path: "本机.md"), encoding: .utf8), "- 本机\n")
        XCTAssertEqual(formats.originalCount, 2)

        formats.patience = .seconds(600)
        let permit = try store.iCloudImportPermit()
        let waiting = Task { await formats.unify(["iCloud://乙.md"], as: ListFormat(), permit: permit) }
        try await waitUntil { store.syncStatus(for: "iCloud://乙.md") == .downloading }
        formats.stop()
        let stopped = await waiting.value
        XCTAssertEqual(stopped?.isStopped, true)
        XCTAssertEqual(stopped?.skipped.count, 0)
    }

    // MARK: 换写法

    /// 换了写法马上记下，再问已有的文稿：「以后再说」只留设置，「取消」换回去，「统一格式」才动文稿。
    func testAskingAfterTheSettingChanges() async throws {
        let env = try await makeEnv(["库/甲.md": "- 甲\n  - 子\n"]), star = ListFormat(bullet: .asterisk)
        env.win.changeListFormat(to: star)
        XCTAssertEqual(env.shared.editorPreferences.listFormat, star)
        try await waitUntil { self.asked(env.win) != nil }
        XCTAssertEqual(buttons(env.win), ["统一格式", "以后再说", "取消"])
        try tap("以后再说", in: env.win)
        XCTAssertEqual(env.shared.editorPreferences.listFormat, star)
        XCTAssertTrue(env.win.dialogs.all.isEmpty)
        XCTAssertEqual(try env.text("库/甲.md"), "- 甲\n  - 子\n")

        // 接连换了两样才问，取消时一起换回去
        env.win.changeListFormat(to: ListFormat(bullet: .plus))
        env.win.changeListFormat(to: ListFormat(bullet: .plus, indentation: .tab))
        try await waitUntil { self.asked(env.win) != nil }
        XCTAssertEqual(env.win.dialogs.all.count, 1)
        try tap("取消", in: env.win)
        XCTAssertEqual(env.shared.editorPreferences.listFormat, star)
        XCTAssertEqual(try env.text("库/甲.md"), "- 甲\n  - 子\n")

        env.win.changeListFormat(to: ListFormat(bullet: .asterisk, indentation: .tab))
        try await waitUntil { self.asked(env.win) != nil }
        try tap("统一格式", in: env.win)
        try await waitUntil { env.win.toastMessage != nil }
        XCTAssertEqual(try env.text("库/甲.md"), "* 甲\n\t* 子\n")

        // 没有要改的不问；从别的设备同步来的也不问
        env.win.toastMessage = nil
        env.win.requestUnifyAll()
        try await waitUntil { env.win.toastMessage == "所有文稿的格式已经统一" }
        env.shared.editorPreferences.listFormat = ListFormat()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(env.win.dialogs.all.isEmpty)
        XCTAssertEqual(try env.text("库/甲.md"), "* 甲\n\t* 子\n")
    }

    // MARK: 当前这一篇

    /// 「更多」里的「统一格式」：光标跟着原来的字，能撤销，别的文稿不动。
    func testUnifyingTheCurrentDocument() async throws {
        let text = "正文\n\n* 甲\n    * 子项的字\n* 乙\n", env = try await makeEnv(["库/甲.md": text, "库/乙.md": "* 乙\n"])
        env.win.openFile("库/甲.md")
        let session = try await loadedSession("库/甲.md", in: env.win)
        XCTAssertTrue(env.win.canUnifyCurrentDocument)
        let view = session.editorController(for: env.win.windowID, preferences: env.win.editorPreferences).textView
        view.primarySelectedRange = NSRange(location: (text as NSString).range(of: "的字").location, length: 0)
        env.win.unifyCurrentDocument()
        XCTAssertEqual(view.text, "正文\n\n- 甲\n  - 子项的字\n- 乙\n")
        XCTAssertEqual(view.primarySelectedRange.location, (view.text as NSString).range(of: "的字").location)
        XCTAssertEqual(env.win.toastMessage, "已统一格式")
        env.win.unifyCurrentDocument()
        XCTAssertEqual(env.win.toastMessage, "格式已经统一")
        view.undoManager?.undo()
        XCTAssertEqual(view.text, text)
        XCTAssertEqual(try env.text("库/乙.md"), "* 乙\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try env.text("库/甲.md"), text)
        XCTAssertEqual(env.shared.formats.originalCount, 0, "能撤销，不另留原件")
    }
}
