// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Observation
import UIKit
import XCTest
@testable import MDMdE

/// 显不显示行号每篇文稿各记各的：「更多」里改的是当前这一篇，设置里的管没单独设过的（ADR-006「预览与编辑区」）。
/// 看的是编辑器里行号栏真的在不在。记录怎么跟着文稿走在包里测（`DocumentLineNumbersTests`）。
@MainActor
final class DocumentLineNumbersTests: XCTestCase {
    private let folder = WorkspaceStore.defaultWorkspacePath

    /// 这个窗口里，这一篇的编辑器此刻有没有行号栏。编辑器还没有才建，已经有的直接读：
    /// 再取一次会顺手套上最新的偏好，看不出改的那一刻有没有跟着变。
    private func showsGutter(_ session: DocumentSession, in win: WindowModel) throws -> Bool {
        let editor = session.existingEditorController(for: win.windowID)
            ?? session.editorController(for: win.windowID, preferences: win.editorPreferences)
        editor.loadViewIfNeeded()
        return try !XCTUnwrap(editor.textView.subviews.first { $0 is GutterCanvasView }).isHidden
    }

    func testTheMenuChangesOnlyTheCurrentDocumentInEveryWindow() async throws {
        let app = try makeTwoWindowApp(), first = app.first, second = app.second
        let a = try await app.store.createDocument(in: folder, named: "甲"), b = try await app.store.createDocument(in: folder, named: "乙")
        first.openFile(b)
        let other = try await loadedSession(b, in: first)
        first.openFile(a)
        second.openFile(a)
        let session = try await loadedSession(a, in: first)
        let peer = try await loadedSession(a, in: second)
        XCTAssertIdentical(peer, session)
        for win in [first, second] { XCTAssertFalse(try showsGutter(session, in: win)) }
        XCTAssertFalse(try showsGutter(other, in: first))
        XCTAssertEqual(first.showsLineNumbers, false)

        first.toggleLineNumbers()
        XCTAssertEqual(first.showsLineNumbers, true)
        XCTAssertEqual(second.showsLineNumbers, true, "同一篇在哪个窗口都一样")
        for win in [first, second] {
            XCTAssertTrue(try showsGutter(session, in: win))
            // 界面再来取编辑器时带的是设置里的那一份，不能把这一篇的盖掉
            _ = session.editorController(for: win.windowID, preferences: win.editorPreferences)
            XCTAssertTrue(try showsGutter(session, in: win))
        }
        XCTAssertFalse(try showsGutter(other, in: first), "别的文稿不动")
        XCTAssertFalse(app.shared.editorPreferences.showsLineNumbers, "设置不动，也就不会同步到别的设备")
        first.openFile(b)
        XCTAssertEqual(first.showsLineNumbers, false)
    }

    /// 设置里的开关只管没单独设过的，开着的当场跟着变；单独设过的，开、关都不受影响。
    func testTheSettingReachesOnlyDocumentsWithoutTheirOwnChoice() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        var sessions: [DocumentSession] = []
        for name in ["没设过", "设成显示", "设成隐藏"] {
            let path = try await app.store.createDocument(in: folder, named: name)
            win.openFile(path)
            sessions.append(try await loadedSession(path, in: win))
            if name != "没设过" { win.toggleLineNumbers() }
            if name == "设成隐藏" { win.toggleLineNumbers() }
        }
        XCTAssertEqual(try sessions.map { try showsGutter($0, in: win) }, [false, true, false])
        app.shared.editorPreferences.showsLineNumbers = true
        XCTAssertEqual(try sessions.map { try showsGutter($0, in: win) }, [true, true, false])
        app.shared.editorPreferences.fontSizeOffset = 2
        XCTAssertEqual(try sessions.map { try showsGutter($0, in: win) }, [true, true, false], "改别的设置不带着行号变")
        app.shared.editorPreferences.showsLineNumbers = false
        XCTAssertEqual(try sessions.map { try showsGutter($0, in: win) }, [false, true, false])
    }

    func testTheChoiceSurvivesRenamingAndRelaunching() async throws {
        let (root, defaults) = makeIsolatedStorage()
        func launch() -> (store: WorkspaceStore, win: WindowModel) {
            let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory))
            return (store, WindowModel(shared: SharedAppStore(store: store, defaults: defaults), isPrimaryWindow: false))
        }
        let app = launch()
        let path = try await app.store.createDocument(in: folder, named: "甲")
        app.win.openFile(path)
        _ = try await loadedSession(path, in: app.win)
        app.win.toggleLineNumbers()
        app.win.rename(path: path, to: "乙.md")
        let renamed = folder.appending("乙.md")
        try await waitUntil("改名") { app.win.currentDocument == renamed }
        let moved = try await loadedSession(renamed, in: app.win)
        XCTAssertTrue(try showsGutter(moved, in: app.win))

        let next = launch()
        next.win.openFile(renamed)
        let reopened = try await loadedSession(renamed, in: next.win)
        XCTAssertTrue(try showsGutter(reopened, in: next.win))
        // 原来的名字空出来了，新建一篇同名的从头算
        let fresh = try await next.store.createDocument(in: folder, named: "甲")
        next.win.openFile(fresh)
        let created = try await loadedSession(fresh, in: next.win)
        XCTAssertFalse(try showsGutter(created, in: next.win))
    }

    /// 菜单可能先于会话求值：没有会话时也按记着的答，轻点时再取会话。只看预览时没有编辑区可改，点了不算。
    func testTheMenuWorksBeforeTheSessionExistsAndOnlyWithAVisibleEditor() async throws {
        let app = try makeTwoWindowApp(), win = app.first
        let path = try await app.store.createDocument(in: folder, named: "甲")
        win.openFile(path)
        _ = try await loadedSession(path, in: win)
        win.toggleLineNumbers()
        // 关掉会话，页面还停在这一篇：和改名改到一半、又没改成一样
        try await app.shared.sessions.withClosedDocuments(at: [path]) {}
        XCTAssertNil(win.existingSession(for: win.currentTab))
        XCTAssertTrue(win.showsEditor)
        var changes = 0
        withObservationTracking { XCTAssertTrue(win.showsLineNumbers) } onChange: { MainActor.assumeIsolated { changes += 1 } }
        win.toggleLineNumbers()
        XCTAssertFalse(win.showsLineNumbers)
        XCTAssertEqual(changes, 1, "没有会话时求值的菜单，改了以后文字要跟着换")
        let session = try await loadedSession(path, in: win)
        XCTAssertFalse(try showsGutter(session, in: win))

        win.usesSidebarLayout = true
        win.tapPreview(allowsSplit: true)
        win.toggleLineNumbers()
        XCTAssertTrue(try showsGutter(session, in: win), "并排时编辑区看得见")
        win.usesSidebarLayout = false
        XCTAssertFalse(win.showsEditor)
        win.toggleLineNumbers()
        XCTAssertTrue(try showsGutter(session, in: win), "只看预览，不改")
    }
}
