// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 同一篇文稿在几个窗口里开着时，会话替每个窗口记的那些东西（编辑器、回调、预览的滚动通道、滚动同步、顶行）互不相干，
/// 窗口不再展示这篇文稿时一起清掉（修复重构计划 3A 补：把按窗口索引的十个集合收成一个结构体之前先补的用例）。
@MainActor
final class DocumentSessionWindowTests: XCTestCase {

    // MARK: 释放

    /// 一个窗口不再展示这篇文稿：它在这篇文稿上的状态全部清掉，另一个窗口的原样留着。
    func testReleasingOneWindowDropsAllOfItsStateAndKeepsTheOther() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let a = UUID(), b = UUID()
        let probeA = WindowProbe(), probeB = WindowProbe()
        let editorA = attach(probeA, to: session, windowID: a)
        let editorB = attach(probeB, to: session, windowID: b)
        session.setLiveTopLine(12, for: a)
        session.setPreviewScrolledLine(34, for: a)
        session.setLiveTopLine(56, for: b)
        session.setPreviewScrolledLine(78, for: b)

        session.releaseEditorController(for: a)

        XCTAssertNil(session.existingEditorController(for: a))
        XCTAssertNil(editorA.onUserTextEdit, "拆掉的编辑器不再往会话报")
        XCTAssertEqual(session.liveTopLine(for: a), 0)
        XCTAssertNil(session.previewScrolledLine(for: a))
        XCTAssertEqual(session.previewStartLine(for: a), 0)
        XCTAssertEqual(session.readingLine(for: a, previewOnly: true), 0)
        session.scrollPreview(toLine: 5, windowID: a)
        XCTAssertEqual(probeA.previewScrolls, [])
        _ = session.pageViews(display: .preview, windowID: a)
        XCTAssertEqual(probeA.viewRequests, 0)
        // 指名给它的提示找不到它了，交给还开着的那个窗口
        session.notifyShowToast("给甲", preferredWindowID: a)
        XCTAssertEqual(probeA.toasts, [])
        XCTAssertEqual(probeB.toasts, ["给甲"])

        XCTAssertTrue(session.existingEditorController(for: b) === editorB)
        XCTAssertNotNil(editorB.onUserTextEdit)
        XCTAssertEqual(session.liveTopLine(for: b), 56)
        XCTAssertEqual(session.previewScrolledLine(for: b), 78)
        XCTAssertEqual(session.previewStartLine(for: b), 78)
        session.scrollPreview(toLine: 6, windowID: b)
        XCTAssertEqual(probeB.previewScrolls, [6])
        _ = session.pageViews(display: .preview, windowID: b)
        XCTAssertEqual(probeB.viewRequests, 1)
        await session.discardAndCloseDocument()
    }

    /// 修剪时只留还开着的窗口。
    func testPruningDropsWindowsThatAreNoLongerOpen() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let open = UUID(), closed = UUID(), handlersOnly = UUID(), positionOnly = UUID()
        let probeOpen = WindowProbe(), probeClosed = WindowProbe(), probeHandlersOnly = WindowProbe()
        attach(probeOpen, to: session, windowID: open)
        attach(probeClosed, to: session, windowID: closed)
        // 只登记了回调、从没取过编辑器的窗口也算
        session.registerWindowHandlers(
            for: handlersOnly,
            onOpenLink: { _, _, _ in },
            onShowToast: { probeHandlersOnly.toasts.append($0) },
            onSaveError: { _ in }
        )
        session.setLiveTopLine(12, for: open)
        session.setLiveTopLine(34, for: closed)
        session.setLiveTopLine(56, for: handlersOnly)
        // 只留下过滚动位置的也算：没有编辑器、没登记回调、没接预览的窗口漏清过
        session.setLiveTopLine(78, for: positionOnly)
        session.setPreviewScrolledLine(9, for: positionOnly)

        session.releaseEditorControllers(notIn: [open])

        XCTAssertNotNil(session.existingEditorController(for: open))
        XCTAssertEqual(session.liveTopLine(for: open), 12)
        session.scrollPreview(toLine: 1, windowID: open)
        XCTAssertEqual(probeOpen.previewScrolls, [1])

        XCTAssertNil(session.existingEditorController(for: closed))
        XCTAssertEqual(session.liveTopLine(for: closed), 0)
        session.scrollPreview(toLine: 2, windowID: closed)
        XCTAssertEqual(probeClosed.previewScrolls, [])

        XCTAssertEqual(session.liveTopLine(for: handlersOnly), 0)
        session.notifyShowToast("给只登记了回调的", preferredWindowID: handlersOnly)
        XCTAssertEqual(probeHandlersOnly.toasts, [])
        XCTAssertEqual(probeOpen.toasts, ["给只登记了回调的"])

        XCTAssertEqual(session.liveTopLine(for: positionOnly), 0)
        XCTAssertNil(session.previewScrolledLine(for: positionOnly))
        XCTAssertEqual(session.previewStartLine(for: positionOnly), 0)
        await session.discardAndCloseDocument()
    }

    func testClosingTheDocumentReleasesEveryWindow() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fallback = WindowProbe()
        let session = makeSession(url, fallback: fallback)
        await session.startOpening(snapshot: nil).value
        let a = UUID(), b = UUID()
        let probeA = WindowProbe(), probeB = WindowProbe()
        let editorA = attach(probeA, to: session, windowID: a)
        let editorB = attach(probeB, to: session, windowID: b)
        session.setLiveTopLine(12, for: a)
        session.setPreviewScrolledLine(34, for: b)

        let closed = await session.closeDocument()
        XCTAssertTrue(closed)

        for (windowID, probe, editor) in [(a, probeA, editorA), (b, probeB, editorB)] {
            XCTAssertNil(session.existingEditorController(for: windowID))
            XCTAssertNil(editor.onUserTextEdit)
            XCTAssertEqual(session.liveTopLine(for: windowID), 0)
            XCTAssertNil(session.previewScrolledLine(for: windowID))
            session.scrollPreview(toLine: 3, windowID: windowID)
            XCTAssertEqual(probe.previewScrolls, [])
        }
        // 一个窗口都不剩：提示交给建会话时给的那个
        session.notifyShowToast("关了以后")
        XCTAssertEqual(probeA.toasts + probeB.toasts, [])
        XCTAssertEqual(fallback.toasts, ["关了以后"])
    }

    // MARK: 提示、链接、保存失败交给哪个窗口

    /// 指名的窗口优先；没指名或指名的窗口不在了，给最近取过编辑器的窗口；都没有，给随便一个登记了回调的；再没有，给建会话时给的。
    func testToastsLinksAndSaveErrorsGoToTheRightWindow() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fallback = WindowProbe()
        let session = makeSession(url, fallback: fallback)
        await session.startOpening(snapshot: nil).value
        let a = UUID(), b = UUID(), c = UUID()
        let probeA = WindowProbe(), probeB = WindowProbe(), probeC = WindowProbe()
        let editorA = attach(probeA, to: session, windowID: a)
        attach(probeB, to: session, windowID: b)
        // 丙只登记了回调，没取过编辑器
        session.registerWindowHandlers(
            for: c,
            onOpenLink: { raw, page, _ in probeC.links.append("\(raw)|\(page.logicalPath.inner)") },
            onShowToast: { probeC.toasts.append($0) },
            onSaveError: { probeC.saveErrors.append($0.message) }
        )

        // 编辑器里出的提示、点的链接，交给它所在的窗口，哪怕它不是最近用过的
        editorA.onShowToast?("甲的提示")
        editorA.onOpenLink?("其他.md", true)
        XCTAssertEqual(probeA.toasts, ["甲的提示"])
        XCTAssertEqual(probeA.links, ["其他.md|笔记/审计.md"])
        XCTAssertEqual(probeB.toasts + probeC.toasts + fallback.toasts, [])

        // 没指名：最近取过编辑器的是乙
        session.notifyShowToast("不指名")
        session.document.onSaveRefused?()
        XCTAssertEqual(probeB.toasts, ["不指名"])
        XCTAssertEqual(probeB.saveErrors.count, 1)
        XCTAssertEqual(probeA.saveErrors.count + probeC.saveErrors.count + fallback.saveErrors.count, 0)

        // 再取一次甲的编辑器，甲成了最近的
        XCTAssertTrue(session.editorController(for: a, preferences: EditorPreferences()) === editorA)
        session.notifyShowToast("轮到甲")
        XCTAssertEqual(probeA.toasts, ["甲的提示", "轮到甲"])
        // 指名的窗口没登记过：也给最近的
        session.notifyShowToast("给不认识的窗口", preferredWindowID: UUID())
        XCTAssertEqual(probeA.toasts, ["甲的提示", "轮到甲", "给不认识的窗口"])

        // 取过编辑器的窗口都不在了：给还登记着回调的丙
        session.releaseEditorController(for: a)
        session.releaseEditorController(for: b)
        session.notifyShowToast("只剩丙")
        session.lastSaveError = nil
        session.document.onSaveRefused?()
        XCTAssertEqual(probeC.toasts, ["只剩丙"])
        XCTAssertEqual(probeC.saveErrors.count, 1)

        // 一个窗口都没有：给建会话时给的
        session.releaseEditorController(for: c)
        session.notifyShowToast("没有窗口")
        session.lastSaveError = nil
        session.document.onSaveRefused?()
        XCTAssertEqual(fallback.toasts, ["没有窗口"])
        XCTAssertEqual(fallback.saveErrors.count, 1)
        XCTAssertEqual(probeB.toasts, ["不指名"])
        XCTAssertEqual(probeC.toasts, ["只剩丙"])
        await session.discardAndCloseDocument()
    }

    // MARK: 文字

    /// 在一个窗口里打字，另一个窗口的编辑器跟着换；会话认的「现在的文字」来自最近取过编辑器的那个窗口。
    func testEditingInOneWindowUpdatesTheOtherAndCurrentTextFollowsTheMostRecentWindow() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let a = UUID(), b = UUID()
        let editorA = session.editorController(for: a, preferences: EditorPreferences())
        let editorB = session.editorController(for: b, preferences: EditorPreferences())
        XCTAssertEqual(editorA.currentText, "第一行。\n第二行。\n")
        XCTAssertEqual(editorB.currentText, "第一行。\n第二行。\n")

        // 甲里打字（先改编辑器里的文字，再像文本视图那样报给会话）
        editorA.applyBatchReplacementPreservingUndo("甲改过。\n")
        XCTAssertEqual(editorB.currentText, "第一行。\n第二行。\n")
        editorA.onUserTextEdit?()
        XCTAssertEqual(editorB.currentText, "甲改过。\n")
        XCTAssertEqual(session.currentText, "甲改过。\n")
        XCTAssertTrue(session.hasUnsavedChanges)

        // 会话整篇换文字：每个窗口的编辑器都换
        session.applyExternalBatchReplacement("整篇换过。\n")
        XCTAssertEqual(editorA.currentText, "整篇换过。\n")
        XCTAssertEqual(editorB.currentText, "整篇换过。\n")

        // 两个编辑器里的文字不一样（正常不会出现，这里只为分清取的是哪一个）：会话取最近取过编辑器的窗口的
        editorA.syncTextFromPeerWindow("只在甲里。\n")
        XCTAssertEqual(session.currentText, "整篇换过。\n")
        XCTAssertTrue(session.editorController(for: a, preferences: EditorPreferences()) === editorA)
        XCTAssertEqual(session.currentText, "只在甲里。\n")
        // 最近的那个窗口不在了，取剩下那个窗口的
        session.releaseEditorController(for: a)
        XCTAssertEqual(session.currentText, "整篇换过。\n")
        // 编辑器都不在了，留着最后取到的
        session.releaseEditorController(for: b)
        XCTAssertEqual(session.currentText, "整篇换过。\n")
        await session.discardAndCloseDocument()
    }

    /// 写盘锁上（这里用冲突）时每个窗口的编辑器都不能编辑，放开后都能编辑。
    func testWriteGateReachesEveryWindowsEditor() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let editorA = session.editorController(for: UUID(), preferences: EditorPreferences())
        let editorB = session.editorController(for: UUID(), preferences: EditorPreferences())
        XCTAssertTrue(editorA.textView.isEditable)
        XCTAssertTrue(editorB.textView.isEditable)

        session.hasExternalConflict = true
        XCTAssertFalse(editorA.textView.isEditable)
        XCTAssertFalse(editorB.textView.isEditable)
        session.hasExternalConflict = false
        XCTAssertTrue(editorA.textView.isEditable)
        XCTAssertTrue(editorB.textView.isEditable)
        await session.discardAndCloseDocument()
    }

    /// 文稿还没载入完就接上的编辑器，载入完都拿到文字；要跳到的行只给要跳的那个窗口，预览也带过去。
    func testEditorsAttachedBeforeLoadingGetTheTextAndThePendingJumpWhenTheDocumentOpens() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        let a = UUID(), b = UUID(), c = UUID()
        let probeA = WindowProbe(), probeB = WindowProbe(), probeC = WindowProbe()
        let editorA = attach(probeA, to: session, windowID: a)
        let editorB = attach(probeB, to: session, windowID: b)
        attach(probeC, to: session, windowID: c)
        XCTAssertFalse(session.isLoaded)
        session.setPendingJumpLine(1, windowID: a)
        session.setPendingJumpLine(1, windowID: c)
        XCTAssertEqual(session.liveTopLine(for: a), 1)
        // 丙在载入完之前就关了
        session.releaseEditorController(for: c)

        await session.startOpening(snapshot: nil).value

        XCTAssertTrue(session.isLoaded)
        XCTAssertEqual(editorA.currentText, "第一行。\n第二行。\n")
        XCTAssertEqual(editorB.currentText, "第一行。\n第二行。\n")
        XCTAssertEqual(probeA.previewScrolls, [1])
        XCTAssertEqual(probeB.previewScrolls, [])
        XCTAssertEqual(probeC.previewScrolls, [])
        XCTAssertEqual(session.liveTopLine(for: c), 0)
        // 负的行号按第一行算
        session.setLiveTopLine(7, for: b)
        session.setPendingJumpLine(-5, windowID: b)
        XCTAssertEqual(session.liveTopLine(for: b), 0)
        await session.discardAndCloseDocument()
    }

    // MARK: 滚动位置

    /// 并排时谁带谁滚，每个窗口各记各的。
    func testScrollSyncIsKeptPerWindow() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let a = UUID(), b = UUID()
        let probeA = WindowProbe(), probeB = WindowProbe()
        let editorA = attach(probeA, to: session, windowID: a)
        let editorB = attach(probeB, to: session, windowID: b)

        // 一开始由编辑区领头：甲的编辑区滚了，带的是甲自己的预览
        editorA.onTopLineChanged?(10)
        XCTAssertEqual(session.liveTopLine(for: a), 10)
        XCTAssertEqual(probeA.previewScrolls, [10])
        XCTAssertEqual(probeB.previewScrolls, [])
        XCTAssertEqual(session.liveTopLine(for: b), 0)

        // 甲的预览被拖动：从这时起预览领头，编辑区再报位置只记下、不回传
        session.previewUserDidInteract(windowID: a)
        session.previewTopLineDidChange(20, windowID: a)
        XCTAssertEqual(session.liveTopLine(for: a), 20)
        editorA.onTopLineChanged?(21)
        XCTAssertEqual(session.liveTopLine(for: a), 21)
        XCTAssertEqual(probeA.previewScrolls, [10])

        // 乙没被动过，还是编辑区领头；它的预览报来的位置是跟着走的回声，不带编辑区
        editorB.onTopLineChanged?(5)
        XCTAssertEqual(probeB.previewScrolls, [5])
        session.previewTopLineDidChange(7, windowID: b)
        XCTAssertEqual(session.liveTopLine(for: b), 5)

        // 甲在编辑区里动了一下：编辑区重新领头
        editorA.onUserInteraction?()
        editorA.onTopLineChanged?(30)
        XCTAssertEqual(probeA.previewScrolls, [10, 30])
        // 在编辑区打字也算
        session.previewUserDidInteract(windowID: a)
        editorA.onUserTextEdit?()
        editorA.onTopLineChanged?(35)
        XCTAssertEqual(probeA.previewScrolls, [10, 30, 35])

        // 重新进并排：回到编辑区领头
        session.previewUserDidInteract(windowID: a)
        session.resetScrollSync(for: a)
        editorA.onTopLineChanged?(40)
        XCTAssertEqual(probeA.previewScrolls, [10, 30, 35, 40])

        // 释放以后不留着「预览领头」：同一个窗口再接上，从编辑区领头开始
        session.previewUserDidInteract(windowID: b)
        session.releaseEditorController(for: b)
        let probeB2 = WindowProbe()
        let editorB2 = attach(probeB2, to: session, windowID: b)
        XCTAssertFalse(editorB2 === editorB)
        editorB2.onTopLineChanged?(8)
        XCTAssertEqual(probeB2.previewScrolls, [8])
        XCTAssertEqual(probeB.previewScrolls, [5])
        await session.discardAndCloseDocument()
    }

    /// 只看预览时编辑区藏在下面，转屏换了宽度重排，它也会报位置：只记下，不能把预览带走。大纲跳转照样滚得动预览；
    /// 转成放得下并排以后，又由编辑区带着走。
    func testHiddenEditorDoesNotMoveThePreview() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let window = UUID(), probe = WindowProbe()
        let editor = attach(probe, to: session, windowID: window, isSideBySide: false)
        editor.onTopLineChanged?(3)
        XCTAssertEqual(session.liveTopLine(for: window), 3)
        XCTAssertEqual(probe.previewScrolls, [])
        session.scrollPreview(toLine: 30, windowID: window)
        XCTAssertEqual(probe.previewScrolls, [30])

        attach(probe, to: session, windowID: window, isSideBySide: true)
        editor.onTopLineChanged?(4)
        XCTAssertEqual(probe.previewScrolls, [30, 4])
        attach(probe, to: session, windowID: window, isSideBySide: false)
        editor.onTopLineChanged?(5)
        XCTAssertEqual(probe.previewScrolls, [30, 4])
        await session.discardAndCloseDocument()
    }

    /// 大纲的「当前位置」：只显示预览时按预览滚到、跳到的地方，没动过就从编辑区接着算；显示着编辑区时不看预览记的
    /// （同一篇可能在另一个标签页里预览）。编辑区还没载入时用记下的顶行。
    func testReadingLineFollowsWhatTheTabShows() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let window = UUID()
        func lines() -> [Int] { [true, false].map { session.readingLine(for: window, previewOnly: $0) } }
        XCTAssertEqual(lines(), [0, 0])

        session.setLiveTopLine(9.4, for: window)
        XCTAssertEqual(lines(), [9, 9])
        session.setPreviewScrolledLine(4.6, reading: 6, for: window)
        XCTAssertEqual(lines(), [6, 9])
        XCTAssertEqual(session.previewStartLine(for: window), 4.6, "接着看的位置仍按最顶端")
        session.setPreviewScrolledLine(7, for: window)
        XCTAssertEqual(lines(), [7, 9], "跳转只给一行：不留上一次滚动记下的")
        session.setPreviewScrolledLine(nil, for: window)
        XCTAssertEqual(lines(), [9, 9])

        let editor = session.editorController(for: window, preferences: EditorPreferences())
        XCTAssertNotEqual(editor.readingLine, 9)
        XCTAssertEqual(lines(), [editor.readingLine, editor.readingLine])
        await session.discardAndCloseDocument()
    }

    /// 预览从哪一行开始：这个窗口在仅预览里滚到的行，没有就按已经载入的编辑器此刻的顶行，再没有才用记下的顶行。
    func testPreviewStartsFromItsOwnLineThenTheEditorsTopLineThenTheRememberedLine() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let window = UUID()
        XCTAssertEqual(session.previewStartLine(for: window), 0)
        XCTAssertNil(session.previewScrolledLine(for: window))
        // 清一个本来就没有的不出错
        session.setPreviewScrolledLine(nil, for: window)
        session.setPreviewScrollHandler(nil, isSideBySide: false, for: window)
        session.setPreviewView(nil, for: window)
        XCTAssertEqual(session.previewStartLine(for: window), 0)

        session.setLiveTopLine(9, for: window)
        XCTAssertEqual(session.previewStartLine(for: window), 9)
        session.setPreviewScrolledLine(4, for: window)
        XCTAssertEqual(session.previewScrolledLine(for: window), 4)
        XCTAssertEqual(session.previewStartLine(for: window), 4)
        session.setPreviewScrolledLine(nil, for: window)
        XCTAssertNil(session.previewScrolledLine(for: window))
        XCTAssertEqual(session.previewStartLine(for: window), 9)

        // 编辑器载入以后按它此刻的顶行（没有上屏，停在开头），不用记下的 9；记下的那个还在
        let editor = session.editorController(for: window, preferences: EditorPreferences())
        XCTAssertNotEqual(editor.currentTopLine, 9)
        XCTAssertEqual(session.previewStartLine(for: window), editor.currentTopLine)
        XCTAssertEqual(session.liveTopLine(for: window), 9)
        await session.discardAndCloseDocument()
    }

    /// 存光标和滚动位置时读指定的窗口；不指定就读最近取过编辑器的那个。窗口关了，它停的地方记回会话，接着存、再打开都从那里起。
    func testViewportSnapshotReadsTheGivenWindowOrTheMostRecentOne() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: SavedViewportSnapshot(caretOffset: 1)).value
        let a = UUID(), b = UUID()
        // 还没有编辑器：给打开时带进来的那一份
        XCTAssertEqual(session.viewportSnapshot(), SavedViewportSnapshot(caretOffset: 1))
        let editorA = session.editorController(for: a, preferences: EditorPreferences())
        let editorB = session.editorController(for: b, preferences: EditorPreferences())
        editorA.textView.primarySelectedRange = NSRange(location: 2, length: 0)
        editorB.textView.primarySelectedRange = NSRange(location: 5, length: 0)

        XCTAssertEqual(session.viewportSnapshot(for: a).caretOffset, 2)
        XCTAssertEqual(session.viewportSnapshot(for: b).caretOffset, 5)
        XCTAssertEqual(session.viewportSnapshot().caretOffset, 5)
        XCTAssertEqual(session.viewportSnapshot(for: UUID()).caretOffset, 1)
        session.releaseEditorController(for: b)
        XCTAssertEqual(session.viewportSnapshot().caretOffset, 2)
        XCTAssertEqual(session.viewportSnapshot(for: b).caretOffset, 5)
        // 划掉 App：最后一个窗口断开、编辑器拆了，随后又存一次，不能存成当初打开时的那一份
        session.releaseEditorController(for: a)
        XCTAssertEqual(session.viewportSnapshot().caretOffset, 2)
        XCTAssertEqual(session.editorController(for: UUID(), preferences: EditorPreferences()).currentSelection.location, 2)
        await session.discardAndCloseDocument()
    }

    /// 只看预览时滚到哪儿也存下来，再打开时预览从那里开始，和编辑区停的地方分开记。有要跳去的行就去那一行。
    func testPreviewLineIsSavedAndRestored() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("第一行。\n\n第三行。\n".utf8).write(to: url)
        let first = makeSession(url), window = UUID()
        await first.startOpening(snapshot: SavedViewportSnapshot(caretOffset: 0, topLine: 1)).value
        attach(WindowProbe(), to: first, windowID: window)
        XCTAssertEqual(first.previewStartLine(for: window), 1, "没在预览里滚过，从编辑区等着恢复的那一行开始")
        XCTAssertNil(first.viewportSnapshot().previewLine)
        first.setPreviewScrolledLine(1.5, for: window)
        let saved = first.viewportSnapshot()
        XCTAssertEqual(saved.previewLine, 1.5)
        XCTAssertEqual(saved.topLine, 1)
        await first.discardAndCloseDocument()

        let second = makeSession(url)
        await second.startOpening(snapshot: saved).value
        attach(WindowProbe(), to: second, windowID: window)
        XCTAssertEqual(second.previewStartLine(for: window), 1.5)
        XCTAssertEqual(second.viewportSnapshot(), saved)
        XCTAssertEqual(second.readingLine(for: window, previewOnly: true), 2, "顶端是空行，大纲标的是下面有字的那一行")
        let searched = UUID()
        second.setPendingJumpLine(0, windowID: searched)
        attach(WindowProbe(), to: second, windowID: searched)
        XCTAssertNil(second.previewScrolledLine(for: searched))
        await second.discardAndCloseDocument()
    }

    // MARK: - 辅助

    /// 记下会话交给一个窗口的东西。
    @MainActor
    private final class WindowProbe {
        var toasts: [String] = []
        var links: [String] = []
        var saveErrors: [String] = []
        var previewScrolls: [Double] = []
        var viewRequests = 0
    }

    private func makeDocument() throws -> (directory: URL, url: URL) {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "审计.md")
        try Data("第一行。\n第二行。\n".utf8).write(to: url)
        return (directory, url)
    }

    /// 建一个还没开始打开的会话。`fallback` 记下没有窗口可交时落到会话自己那几个回调上的东西。
    private func makeSession(_ url: URL, fallback: WindowProbe? = nil) -> DocumentSession {
        DocumentSession(
            logicalPath: "笔记/审计.md", fileURL: url,
            preferences: EditorPreferences(),
            onOpenLink: { raw, page, _ in fallback?.links.append("\(raw)|\(page.logicalPath.inner)") },
            onShowToast: { fallback?.toasts.append($0) },
            onSaveError: { fallback?.saveErrors.append($0.message) },
            assetFolderSetting: { _ in .standard },
            onFilesChanged: {}
        )
    }

    /// 像文稿页那样把一个窗口接到会话上：登记回调、接上预览的滚动和截图通道、取编辑器。
    @discardableResult
    private func attach(
        _ probe: WindowProbe, to session: DocumentSession, windowID: UUID, isSideBySide: Bool = true
    ) -> EditorViewController {
        session.registerWindowHandlers(
            for: windowID,
            onOpenLink: { raw, page, _ in probe.links.append("\(raw)|\(page.logicalPath.inner)") },
            onShowToast: { probe.toasts.append($0) },
            onSaveError: { probe.saveErrors.append($0.message) }
        )
        session.setPreviewScrollHandler({ probe.previewScrolls.append($0) }, isSideBySide: isSideBySide, for: windowID)
        session.setPreviewView({
            probe.viewRequests += 1
            return nil
        }, for: windowID)
        return session.editorController(for: windowID, preferences: EditorPreferences())
    }
}

extension DocumentSessionWindowTests {
    /// 最后一个窗口先被拆除，编辑器已经接到输入，会话还没收到文本变化通知。
    func testReleasingLastEditorKeepsTextBeforeNotification() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let windowID = UUID()
        let editor = session.editorController(for: windowID, preferences: EditorPreferences())
        editor.applyBatchReplacementPreservingUndo("变化通知还没到")
        session.releaseEditorControllers(notIn: [])
        XCTAssertEqual(session.currentText, "变化通知还没到")
        XCTAssertTrue(session.hasUnkeptChanges)
        await session.discardAndCloseDocument()
    }

    /// 两个窗口开着同一篇。写作工具、拖放改了先打开的那个窗口，变化通知要等下一轮运行循环；
    /// 这时注销它，会话取正文默认取最近取用的另一个窗口。拆之前要把这个窗口的新字交给会话、同步过去并补写备份。
    func testReleasingOlderWindowKeepsItsUnnotifiedText() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        await session.startOpening(snapshot: nil).value
        let olderID = UUID()
        let older = attach(WindowProbe(), to: session, windowID: olderID)
        let newer = attach(WindowProbe(), to: session, windowID: UUID())
        older.loadViewIfNeeded()
        newer.loadViewIfNeeded()
        let storage = older.textView.textStorage
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: "拖进来的字")
        let expected = "第一行。\n第二行。\n拖进来的字"
        let revision = session.mutationRevision
        session.releaseEditorController(for: olderID)
        XCTAssertEqual(session.currentText, expected)
        XCTAssertGreaterThan(session.mutationRevision, revision)
        XCTAssertEqual(newer.currentText, expected)
        XCTAssertTrue(session.hasUnkeptChanges)
        await session.discardAndCloseDocument()
    }
}
