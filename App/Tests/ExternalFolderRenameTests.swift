// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 外部文件夹在外面改名、换地方、暂时找不到，再经「打开文件夹…」「重新选择…」、移除接回来时，窗口里的东西跟不跟得上：
//   · 开着的页、标签页、收藏、没存的字，退出重开以后还在不在、是不是原来那一篇；
//   · 别的坏掉的行顺带接回来；
//   · 前面的同名文件夹改名、移除，几个文件夹同时打开、移除，后面的不受影响。
// 路径里写的是挂上时的名字（`TestFolderID`），列表里现在叫什么另外核对。
// 只看挂载表的在 ExternalFolderMountTests，会话怎么跟的在包里的 FolderRelocationTests。

import MarkdownCore
import XCTest
@testable import MDMdE

@MainActor
final class ExternalFolderRenameTests: XCTestCase {
    // MARK: - 改名以后再选一次

    /// 挂着「资料」，两篇开着，一篇有没存的字。外面改名成「资料新」，再用「打开文件夹…」选它。
    /// 开着的页马上出「原文件已移走」横幅、给得出新位置，不能一声不响地锁着；列表里叫新名字，标签页和收藏还指着那一篇，没存的字还在。
    /// 移动通知还没到的，先说「原文件不可用」，通知到了补上「打开新位置」。
    func testOpenPagesShowTheyWereMovedRightAfterPicking() async throws {
        for isNoticed in [true, false] {
            let o = try await renameAndPick(isNoticed: isNoticed)
            let how = isNoticed ? "移动通知已经到了" : "通知还没到就重选"
            for (session, tab, name) in [(o.dirty, o.dirtyTab, "稿.md"), (o.clean, o.cleanTab, "净.md")] {
                XCTAssertTrue(session.isDetached, "【\(how)】\(name)：没有横幅，可编辑=\(session.canEdit)")
                if isNoticed {
                    XCTAssertEqual(session.movedToURL.map(resolved), resolved(o.renamed.appending(path: name)), how)
                }
                let page = try XCTUnwrap(o.window.tabs.first { $0.id == tab })
                XCTAssertEqual(page.documentPath, "External://资料/\(name)", how)
                XCTAssertEqual(o.window.subtitle(of: page), "External://资料新", how)
                XCTAssertTrue(o.window.documentSession(for: "External://资料/\(name)", tabID: tab) === session, "【\(how)】显示的还是原来那个会话")
            }
            XCTAssertEqual(o.dirty.currentText, "没存的字", how)
            XCTAssertEqual(o.window.favorites, ["External://资料/净.md"], how)
            XCTAssertEqual(o.store.externalFolderNames, ["资料新"], how)
            for (session, name) in [(o.dirty, "稿.md"), (o.clean, "净.md")] {
                if !isNoticed { session.document.presentedItemDidMove(to: o.renamed.appending(path: name)) }
                try await waitUntil { o.window.movedLocationPath(for: session) == "External://资料/\(name)" }
            }
        }
    }

    /// 改了名、斟酌还没重新扫描的时候从列表点开一篇，打不开。重选以后这一页自己按新地址打开，不用点「重试」。
    func testPageThatFailedToOpenOpensAfterPickingAgain() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        let (_, window) = makeApp(env)
        try await pick(folder, in: window)
        let renamed = env.root.appending(path: "外面/资料新", directoryHint: .isDirectory)
        try await coordinatedMove(folder, to: renamed)
        window.openFile("External://资料/稿.md")
        let tab = window.selectedID
        let failed = try XCTUnwrap(window.documentSession(for: "External://资料/稿.md", tabID: tab))
        try await waitUntil { failed.loadError != nil }
        try await pick(renamed, in: window)
        XCTAssertEqual(window.tabs.first { $0.id == tab }?.documentPath, "External://资料/稿.md")
        let opened = try await loaded("External://资料/稿.md", in: window)
        XCTAssertFalse(opened === failed)
        XCTAssertEqual(opened.currentText, "# 稿\n")
        XCTAssertTrue(opened.canEdit)
    }

    /// 切出去改名，回到斟酌，不用重选：这一行按书签接到新地址，名字不变，里面的文件都在；开着的页有横幅、给得出新位置。
    func testComingBackToTheAppIsEnough() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        let (store, window) = makeApp(env)
        try await pick(folder, in: window)
        window.openFile("External://资料/稿.md")
        let page = try await loaded("External://资料/稿.md", in: window)
        page.applyExternalBatchReplacement("没存的字")
        let renamed = env.root.appending(path: "外面/资料新", directoryHint: .isDirectory)
        try await coordinatedMove(folder, to: renamed)
        try await waitUntil { page.isPendingExternalMoveDetach }
        window.handleSceneDidBecomeActive()
        try await waitUntil { page.isDetached }
        XCTAssertEqual(store.externalFolderNames, ["资料"])
        XCTAssertTrue(store.isFile("External://资料/稿.md"))
        XCTAssertEqual(page.movedToURL.map(resolved), resolved(renamed.appending(path: "稿.md")))
        XCTAssertEqual(page.currentText, "没存的字")
        XCTAssertEqual(env.ledger.activeFolders, ["资料新": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 从列表打开的是新的一份，能写，写进改了名的文件夹。
    func testDocumentOpenedFromTheListAfterwardsCanBeEdited() async throws {
        let o = try await renameAndPick()
        o.window.newTab(animated: false)
        o.window.openFile("External://资料/没开过.md")
        let other = try await loaded("External://资料/没开过.md", in: o.window)
        XCTAssertTrue(other.canEdit)
        // 有旧页占着同一篇时，关掉旧页再打开
        o.window.closeTab(o.cleanTab)
        try await waitUntil { !o.window.tabs.contains { $0.id == o.cleanTab } }
        o.window.openFile("External://资料/净.md")
        let fresh = try await loaded("External://资料/净.md", in: o.window)
        XCTAssertFalse(fresh === o.clean)
        fresh.applyExternalBatchReplacement("新打的字")
        let saved = await fresh.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(text(o.renamed.appending(path: "净.md")), "新打的字\n")
        XCTAssertEqual(text(o.renamed.appending(path: "稿.md")), "# 稿\n", "旧页没存的字不往新位置写")
    }

    /// 关掉有没存的字的旧页：「另存副本」存得下，「放弃更改」关得掉。
    func testClosingAnOldPageCanKeepACopyOrDiscard() async throws {
        for keepsCopy in [true, false] {
            let o = try await renameAndPick()
            o.window.closeTab(o.dirtyTab)
            try await waitUntil { o.window.pendingUnsavedClose != nil }
            o.window.resolveUnsavedClose(try XCTUnwrap(o.window.pendingUnsavedClose), keepCopy: keepsCopy)
            try await waitUntil { !o.window.tabs.contains { $0.id == o.dirtyTab } }
            let copies = try FileManager.default.contentsOfDirectory(atPath: o.store.builtInRootURL.path).filter { $0.hasPrefix("稿") }
            XCTAssertEqual(copies.count, keepsCopy ? 1 : 0)
            if let copy = copies.first { XCTAssertEqual(text(o.store.builtInRootURL.appending(path: copy)), "没存的字\n") }
            XCTAssertEqual(text(o.renamed.appending(path: "稿.md")), "# 稿\n")
        }
    }

    /// 补救框已经弹出来，选「另存副本」「放弃更改」的同时文件夹正在重选：选的照样算数，标签页关得掉。
    func testAnsweringThePromptWhilePickingAgainStillCounts() async throws {
        for keepsCopy in [true, false] {
            let env = try makeFolderEnvironment()
            let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
            let (store, window) = makeApp(env)
            try await pick(folder, in: window)
            window.openFile("External://资料/稿.md")
            let page = try await loaded("External://资料/稿.md", in: window)
            let tab = window.selectedID
            page.applyExternalBatchReplacement("没存的字")
            let renamed = env.root.appending(path: "外面/资料新", directoryHint: .isDirectory)
            try await coordinatedMove(folder, to: renamed)
            try await waitUntil { page.isPendingExternalMoveDetach }
            window.closeTab(tab)
            try await waitUntil { window.pendingUnsavedClose != nil }
            let request = try XCTUnwrap(window.pendingUnsavedClose)
            window.revealTarget = nil
            window.mountFolder(url: renamed, replacingWorkspaceID: nil)
            window.resolveUnsavedClose(request, keepCopy: keepsCopy)
            try await waitUntil { window.revealTarget != nil && !window.tabs.contains { $0.id == tab } }
            let copies = try FileManager.default.contentsOfDirectory(atPath: store.builtInRootURL.path).filter { $0.hasPrefix("稿") }
            XCTAssertEqual(copies.count, keepsCopy ? 1 : 0)
        }
    }

    /// 没改动的旧页不挡住在 App 里给那一篇改名，也不挡住移除这个文件夹。
    func testUntouchedOldPageDoesNotBlockRenamingOrRemoving() async throws {
        let o = try await renameAndPick(editsOne: false)
        o.window.rename(path: "External://资料/净.md", to: "净改名.md")
        try await waitUntil { o.store.isFile("External://资料/净改名.md") || o.window.pendingErrorAlert != nil }
        XCTAssertNil(o.window.pendingErrorAlert, o.window.pendingErrorAlert?.message ?? "")
        o.window.removeWorkspace(at: "External://资料")
        try await waitUntil { o.store.externalFolderNames.isEmpty || o.window.pendingErrorAlert != nil }
        XCTAssertNil(o.window.pendingErrorAlert, o.window.pendingErrorAlert?.message ?? "")
    }

    /// 选好以后退出再打开 App：标签页还在，还是原来那一篇；没存的字还找得回来。
    func testRelaunchKeepsTheTabsAndTheUnsavedText() async throws {
        let env = try makeFolderEnvironment()
        do {
            let o = try await renameAndPick(in: env)
            o.window.handleSceneDidEnterBackground()
            _ = await o.dirty.backUpNow()?.value
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        let (store, window) = makeApp(env, isPrimary: true)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.externalFolderNames, ["资料新"])
        XCTAssertTrue(store.isFile("External://资料/净.md"))
        XCTAssertTrue(window.tabs.contains { $0.documentPath == "External://资料/净.md" }, "标签页没了：\(window.tabs.map { $0.documentPath ?? "起始页" })")
        try await waitUntil { window.tabs.contains { self.shownText(of: $0, in: window) == "没存的字" } }
        XCTAssertEqual(text(env.root.appending(path: "外面/资料新/稿.md")), "# 稿\n")
    }

    /// 改了名，原来的地址上马上又来了别的文件夹：新建的，或者另一个挂着的改成了这个名字。重选改了名的那个，认得出是原来那一行，
    /// 收藏跟着它走，不跟到占了旧地址的那个；另一个挂着的也还是自己那一行。
    func testRenamedFolderIsRecognisedThoughAnotherTookItsPlace() async throws {
        for isMounted in [false, true] {
            let env = try makeFolderEnvironment()
            let one = try makeFolder(env, "外面/笔记", ["稿.md": "# 一\n"]), two = try makeFolder(env, "外面/资料", ["稿.md": "# 二\n"])
            let (store, window) = makeApp(env)
            for folder in isMounted ? [one, two] : [one] { try await pick(folder, in: window) }
            let ids = store.workspaces.filter(\.isExternalBookmark).map(\.id)
            window.toggleFavorite("External://笔记/稿.md")
            if isMounted { window.toggleFavorite("External://资料/稿.md") }
            let moved = env.root.appending(path: "外面/笔记新", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: one, to: moved)
            try FileManager.default.moveItem(at: two, to: one)
            try await pick(moved, in: window)
            if isMounted { try await pick(one, in: window) }
            XCTAssertEqual(store.workspaces.filter(\.isExternalBookmark).map(\.id), ids, "没有另挂一份")
            XCTAssertEqual(store.externalFolderNames, isMounted ? ["笔记新", "笔记"] : ["笔记新"])
            XCTAssertEqual(Set(window.favorites), isMounted ? ["External://笔记/稿.md", "External://资料/稿.md"] : ["External://笔记/稿.md"])
            XCTAssertEqual(store.url(for: "External://笔记/稿.md").map(text), "# 一\n")
            if isMounted { XCTAssertEqual(store.url(for: "External://资料/稿.md").map(text), "# 二\n") }
            XCTAssertEqual(env.ledger.violations, [])
        }
    }

    // MARK: - 换了地方

    /// 「资料」在外面整个挪了地方，按书签自己接了回来；或者重新选的时候选了另一个也叫「资料」的。开着的页连着的还是老地方：
    /// 断开，没存的字留着，两边都不写。标签页、收藏还是那一行；从列表打开的是现在这个文件夹里的，能写，写进现在的地方。
    func testOldPagesLetGoWhenTheFolderIsElsewhereUnderTheSameName() async throws {
        for picksAnother in [false, true] {
            let how = picksAnother ? "重新选了另一个同名的" : "挪了地方接回来的"
            let env = try makeFolderEnvironment()
            let one = try makeFolder(env, "一/资料", ["稿.md": "# 一的稿\n", "净.md": "# 一的净\n"])
            let (store, window) = makeApp(env)
            try await pick(one, in: window)
            let id = try XCTUnwrap(store.workspaces.first(where: \.isExternalBookmark)?.id)
            window.toggleFavorite("External://资料/净.md")
            window.openFile("External://资料/稿.md")
            let dirtyTab = window.selectedID, dirty = try await loaded("External://资料/稿.md", in: window)
            window.openFile("External://资料/净.md", inNewTab: true)
            let clean = try await loaded("External://资料/净.md", in: window)
            dirty.applyExternalBatchReplacement("一没存的字")
            let two: URL
            if picksAnother {
                two = try makeFolder(env, "二/资料", ["稿.md": "# 二的稿\n", "净.md": "# 二的净\n"])
                window.revealTarget = nil
                window.mountFolder(url: two, replacingWorkspaceID: id)
                try await waitUntil { window.revealTarget != nil || window.pendingErrorAlert != nil }
            } else {
                two = env.root.appending(path: "二/资料", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: two.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: one, to: two)
                await window.shared.rescanAndCheckExternalModifications()
            }
            XCTAssertEqual(store.workspaces.filter(\.isExternalBookmark).map(\.id), [id], how)
            XCTAssertEqual(store.externalFolderNames, ["资料"], how)
            XCTAssertTrue(dirty.isDetached && clean.isDetached, "【\(how)】还连着老地方")
            XCTAssertEqual(dirty.currentText, "一没存的字", how)
            XCTAssertTrue(window.documentSession(for: "External://资料/稿.md", tabID: dirtyTab) === dirty, how)
            XCTAssertEqual(window.favorites, ["External://资料/净.md"], how)
            window.newTab(animated: false)
            window.openFile("External://资料/稿.md")
            let fresh = try await loaded("External://资料/稿.md", in: window)
            XCTAssertFalse(fresh === dirty, how)
            XCTAssertEqual(fresh.currentText, picksAnother ? "# 二的稿\n" : "# 一的稿\n", how)
            fresh.applyExternalBatchReplacement("新打的字")
            let isSaved = await fresh.flushSaveIfNeeded()
            XCTAssertTrue(isSaved, how)
            XCTAssertEqual(text(two.appending(path: "稿.md")), "新打的字\n", how)
            XCTAssertEqual(text(one.appending(path: "稿.md")), picksAnother ? "# 一的稿\n" : "<读不出>", how)
            XCTAssertEqual(env.ledger.activeFolders, ["资料": 1], how)
            XCTAssertEqual(env.ledger.violations, [], how)
        }
    }

    // MARK: - 两个同名文件夹

    /// 两个都叫「Documents」的，后一个列着「Documents 2」。移除前一个：后一个还叫「Documents 2」，标签页、收藏、别的文稿里写着它名字的链接都还指着它，
    /// 正写着的照常存进去。退出重开也一样。再打开一个叫「Documents」的，不会把前一个的收藏、链接认成自己的。
    func testRemovingTheFirstOfTwoKeepsTheSecondAsItWas() async throws {
        let env = try makeFolderEnvironment()
        let one = try makeFolder(env, "一/Documents", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/Documents", ["稿.md": "# 二\n"])
        let third = try makeFolder(env, "三/Documents", ["稿.md": "# 三\n"])
        // 编号要用随机的：由名字算的，第三个会和第一个一样
        func launch() -> (WorkspaceStore, WindowModel) { makeApp(env, isPrimary: true, usesRandomIDs: true) }
        let link = "External://Documents%202/稿.md"
        let removed: WorkspacePath, kept: WorkspacePath
        do {
            let (store, window) = launch()
            for folder in [one, two] { try await pick(folder, in: window) }
            XCTAssertEqual(store.externalFolderNames, ["Documents", "Documents 2"])
            removed = try XCTUnwrap(store.externalNames.path(of: "External://Documents"))
            kept = try XCTUnwrap(store.externalNames.path(of: "External://Documents 2"))
            for folder in [removed, kept] { window.toggleFavorite(folder.appending("稿.md")) }
            window.openFile(kept.appending("稿.md"))
            let session = try await loaded(kept.appending("稿.md"), in: window)
            session.applyExternalBatchReplacement("二没存的字")
            window.removeWorkspace(at: removed)
            try await waitUntil { store.externalFolderNames.count == 1 || window.pendingErrorAlert != nil }
            XCTAssertNil(window.pendingErrorAlert, window.pendingErrorAlert?.message ?? "")
            XCTAssertEqual(store.externalFolderNames, ["Documents 2"])
            XCTAssertEqual(window.favorites, [kept.appending("稿.md")])
            XCTAssertEqual(window.currentDocument, kept.appending("稿.md"))
            XCTAssertFalse(session.isDetached)
            let isSaved = await session.flushSaveIfNeeded()
            XCTAssertTrue(isSaved)
            XCTAssertEqual(text(two.appending(path: "稿.md")), "二没存的字\n")
            window.saveTabs()
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        for opensThird in [false, true] {
            let (store, window) = launch()
            await store.rescanAllWorkspacesAsync()
            if opensThird { try await pick(third, in: window) }
            XCTAssertEqual(store.externalFolderNames, opensThird ? ["Documents 2", "Documents"] : ["Documents 2"])
            XCTAssertNotEqual(store.externalNames.path(of: "External://Documents"), removed, "移除过的编号不给别的用")
            XCTAssertEqual(window.favorites, [kept.appending("稿.md")])
            XCTAssertEqual(window.tabs.compactMap(\.documentPath), [kept.appending("稿.md")])
            window.newTab(animated: false)
            window.openMarkdownLink(link, fromDocument: "斟酌笔记/欢迎使用斟酌.md")
            XCTAssertEqual(window.currentDocument, kept.appending("稿.md"))
            XCTAssertEqual(store.url(for: kept.appending("稿.md")).map(text), "二没存的字\n")
        }
    }

    /// 前一个「资料」改名重选。它的旧页后退再前进、退出重开，都不能变成后一个的同名文稿。
    func testOldPageNeverTurnsIntoTheOtherFoldersDocument() async throws {
        for relaunches in [false, true] {
            let env = try makeFolderEnvironment()
            let one = try makeFolder(env, "一/资料", ["稿.md": "# 一的稿\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二的稿\n"])
            let (store, window) = makeApp(env, isPrimary: true)
            for folder in [one, two] { try await pick(folder, in: window) }
            window.openFile("斟酌笔记/欢迎使用斟酌.md")
            _ = try await loaded("斟酌笔记/欢迎使用斟酌.md", in: window)
            window.openFile("External://资料/稿.md")
            _ = try await loaded("External://资料/稿.md", in: window)
            let renamed = env.root.appending(path: "一/资料新", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: one, to: renamed)
            await window.shared.rescanAndCheckExternalModifications()
            try await pick(renamed, in: window)
            XCTAssertEqual(store.externalFolderNames, ["资料新", "资料 2"])
            if relaunches {
                window.handleSceneDidEnterBackground()
                let (reopened, next) = makeApp(env, isPrimary: true)
                await reopened.rescanAllWorkspacesAsync()
                let path = try XCTUnwrap(next.currentDocument)
                XCTAssertEqual(path, "External://资料/稿.md")
                let session = try await loaded(path, in: next)
                XCTAssertEqual(session.currentText, "# 一的稿\n")
            } else {
                window.goBackAlongTrail()
                try await waitUntil { window.currentDocument == "斟酌笔记/欢迎使用斟酌.md" }
                window.goForwardAlongTrail()
                try await waitUntil { window.currentDocument == "External://资料/稿.md" }
                let session = try await loaded("External://资料/稿.md", in: window)
                XCTAssertEqual(session.currentText, "# 一的稿\n")
            }
        }
    }

    /// 前一个「资料」改了名重选：列表里叫「资料新」，后一个还叫「资料 2」。收藏、高亮、当前页一个都不动。
    func testRenamedPickOnlyChangesItsOwnName() async throws {
        let env = try makeFolderEnvironment()
        let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
        let (store, window) = makeApp(env)
        for folder in [one, two] { try await pick(folder, in: window) }
        window.toggleFavorite("External://资料/稿.md")
        window.toggleFavorite("External://资料 2/稿.md")
        window.openFile("External://资料 2/稿.md")
        let session = try await loaded("External://资料 2/稿.md", in: window)
        window.fileTreeHighlight = "External://资料/稿.md"
        let favorites = window.favorites
        let renamed = env.root.appending(path: "一/资料新", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: one, to: renamed)
        try await pick(renamed, in: window)
        XCTAssertEqual(store.externalFolderNames, ["资料新", "资料 2"])
        XCTAssertEqual(window.fileTreeHighlight, "External://资料/稿.md")
        XCTAssertEqual(window.favorites, favorites)
        XCTAssertEqual(window.currentDocument, "External://资料 2/稿.md")
        XCTAssertFalse(session.isDetached)
        XCTAssertEqual(store.url(for: "External://资料/稿.md").map(text), "# 一\n")
        XCTAssertEqual(store.url(for: "External://资料 2/稿.md").map(text), "# 二\n")
    }

    /// 前一个「资料」整个挪了地方，按书签接了回来，里面开着的页成了旧页。移除它：旧页跟着文件夹一起走，退出重开也不会变成后一个的同名文稿。
    func testOldPageGoesAwayWithItsFolder() async throws {
        let env = try makeFolderEnvironment()
        let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
        let (store, window) = makeApp(env, isPrimary: true)
        for folder in [one, two] { try await pick(folder, in: window) }
        window.openFile("External://资料/稿.md")
        let page = try await loaded("External://资料/稿.md", in: window)
        try FileManager.default.createDirectory(at: env.root.appending(path: "三"), withIntermediateDirectories: true)
        let moved = env.root.appending(path: "三/资料", directoryHint: .isDirectory)
        try await coordinatedMove(one, to: moved)
        await window.shared.rescanAndCheckExternalModifications()
        try await waitUntil { page.isDetached }
        XCTAssertEqual(page.movedToURL.map(resolved), resolved(moved.appending(path: "稿.md")))
        window.removeWorkspace(at: "External://资料")
        try await waitUntil { store.externalFolderNames == ["资料 2"] || window.pendingErrorAlert != nil }
        XCTAssertNil(window.pendingErrorAlert, window.pendingErrorAlert?.message ?? "")
        XCTAssertNil(window.currentDocument)
        window.handleSceneDidEnterBackground()
        let (reopened, next) = makeApp(env, isPrimary: true)
        await reopened.rescanAllWorkspacesAsync()
        XCTAssertNil(next.currentDocument)
    }

    // MARK: - 别的坏掉的行

    /// 外接盘上挂着三个文件夹，启动时盘没插，都等重新授权。插上以后只替一个重新选，三个一起回来。
    func testFoldersOnADiskPluggedInLateComeBackTogether() async throws {
        let env = try makeFolderEnvironment()
        let folders = try ["一", "二", "三"].map { try makeFolder(env, "外接盘/\($0)", ["稿.md": "# \($0)\n"]) }
        var ids: [UUID] = []
        do {
            let store = makeStore(env)
            for folder in folders { ids.append(try await store.mountExternalFolder(url: folder).id) }
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        for folder in folders { env.ledger.failBookmarkResolution(for: folder) }
        let store = makeStore(env)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.workspaces.filter(\.isExternalBookmark).map(\.bookmarkNeedsReauth), [true, true, true])
        for folder in folders { env.ledger.failBookmarkResolution(for: folder, false) }
        _ = try await store.mountExternalFolder(url: folders[0], replacingWorkspaceID: ids[0])
        try await waitUntil { !store.workspaces.contains(where: \.bookmarkNeedsReauth) }
        XCTAssertEqual(store.workspaces.filter(\.isExternalBookmark).map(\.id), ids)
        XCTAssertTrue(store.isFile("External://三/稿.md"))
        XCTAssertEqual(env.ledger.activeFolders, ["一": 1, "二": 1, "三": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 等重新授权的一行，文件夹找得到却读不了，又正被别的程序占着。回前台时再找它，它照旧等重新授权，不挡着别处；放开以后接回来。
    func testComingBackDoesNotWaitForAFolderThatDoesNotAnswer() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": ""])
        _ = try await makeStore(env).mountExternalFolder(url: folder)
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        env.ledger.failBookmarkResolution(for: folder)
        let (store, window) = makeApp(env)
        await store.rescanAllWorkspacesAsync()
        env.ledger.failBookmarkResolution(for: folder, false)
        env.ledger.denyAccess(to: folder)
        let lock = try await holdCopyDirectory(folder)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        window.handleSceneDidBecomeActive()
        try makeFolder(env, "Documents/外面新建的", ["新.md": ""])
        window.handleSceneDidBecomeActive()
        try await waitUntil { store.isFile("外面新建的/新.md") }
        XCTAssertEqual(store.workspaces.filter(\.isExternalBookmark).map(\.bookmarkNeedsReauth), [true])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        lock.signal()
        try await waitUntil { store.isFile("External://资料/稿.md") }
    }

    /// iPad上和「文件」并排，在「文件」里改了名，斟酌一直在前台。不用重选，也不用切出去再回来：在斟酌里做点别的
    /// （新建一篇、打开别的文件夹），重新扫描时这一行按书签接回来，名字不变；里面开着的页有横幅、给得出新位置。
    func testRenamedFolderComesBackWithTheNextScan() async throws {
        for opensAnother in [true, false] {
            let env = try makeFolderEnvironment()
            let folder = try makeFolder(env, "外面/资料", ["净.md": "# 净\n"]), other = try makeFolder(env, "外面/别的", ["别.md": "# 别\n"])
            let (store, window) = makeApp(env)
            try await pick(folder, in: window)
            window.openFile("External://资料/净.md")
            let page = try await loaded("External://资料/净.md", in: window)
            try await coordinatedMove(folder, to: env.root.appending(path: "外面/资料新"))
            try await waitUntil { page.isPendingExternalMoveDetach }
            if opensAnother { try await pick(other, in: window) } else { _ = try await store.createDocument(in: WorkspacePath(.local)) }
            try await waitUntil { store.url(for: "External://资料/净.md").map { self.resolved($0).contains("资料新") } == true }
            XCTAssertEqual(store.externalFolderNames, opensAnother ? ["资料", "别的"] : ["资料"])
            try await waitUntil { page.isDetached }
            XCTAssertEqual(page.movedToURL.map(resolved), resolved(env.root.appending(path: "外面/资料新/净.md")))
            XCTAssertEqual(env.ledger.activeFolders, opensAnother ? ["资料新": 1, "别的": 1] : ["资料新": 1])
            XCTAssertEqual(env.ledger.violations, [])
        }
    }

    /// 「资料」改名「资料旧」，原址上又有了新的「资料」；把「资料旧」再打开一次（另挂一行）。后来新的「资料」删掉了。
    /// 重开 App：「资料旧」这一行还在，最近打开、收藏还认得。
    func testReaddedFolderIsStillListedAfterTheNewcomerIsGone() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        let renamed = env.root.appending(path: "外面/资料旧", directoryHint: .isDirectory)
        let addedID: UUID
        do {
            let (store, window) = makeApp(env)
            try await pick(folder, in: window)
            try FileManager.default.moveItem(at: folder, to: renamed)
            _ = try makeFolder(env, "外面/资料", ["别的.md": "# 别\n"])
            await store.rescanAllWorkspacesAsync()
            try await pick(renamed, in: window)
            XCTAssertEqual(store.externalFolderNames, ["资料", "资料旧"])
            addedID = try XCTUnwrap(store.workspace(at: "External://资料旧")).id
            window.openFile("External://资料旧/稿.md")
            _ = try await loaded("External://资料旧/稿.md", in: window)
            window.toggleFavorite("External://资料旧/稿.md")
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        try FileManager.default.removeItem(at: folder)
        let (store, window) = makeApp(env)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.workspaces.first { $0.id == addedID }?.displayName, "资料旧")
        XCTAssertTrue(store.isFile("External://资料旧/稿.md"))
        XCTAssertTrue(window.shared.recent.contains("External://资料旧/稿.md"))
        XCTAssertEqual(window.favorites, ["External://资料旧/稿.md"])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 外接盘断开了一会儿，这期间打开过别的文件夹，后来原样接回来：不用重新选，断开时打的字照常存进去。
    func testDiskThatComesBackAsItWasNeedsNoPicking() async throws {
        for opensAnother in [false, true] {
            let env = try makeFolderEnvironment()
            let folder = try makeFolder(env, "外接盘/资料", ["稿.md": "# 稿\n"]), other = try makeFolder(env, "外面/别处", ["别.md": ""])
            let (store, window) = makeApp(env)
            try await pick(folder, in: window)
            window.openFile("External://资料/稿.md")
            let session = try await loaded("External://资料/稿.md", in: window)
            // 断开：地址上什么都没有，书签也解析不出来
            let disk = env.root.appending(path: "外接盘"), unplugged = env.root.appending(path: "拔走的盘")
            env.ledger.failBookmarkResolution(for: folder)
            XCTAssertEqual(rename(disk.path, unplugged.path), 0)
            session.applyExternalBatchReplacement("断开时打的字")
            await window.shared.rescanAndCheckExternalModifications()
            if opensAnother { try await pick(other, in: window) }
            XCTAssertEqual(rename(unplugged.path, disk.path), 0)
            env.ledger.failBookmarkResolution(for: folder, false)
            await window.shared.rescanAndCheckExternalModifications()
            let label = "断开时打开过别的=\(opensAnother)"
            XCTAssertEqual(store.workspace(at: "External://资料")?.bookmarkNeedsReauth, false, label)
            XCTAssertTrue(store.isFile("External://资料/稿.md"), label)
            try await waitUntil { !session.isCheckingExternalRemoval }
            let saved = await session.flushSaveIfNeeded()
            XCTAssertTrue(saved, label)
            XCTAssertEqual(text(folder.appending(path: "稿.md")), "断开时打的字\n", label)
            XCTAssertEqual(env.ledger.violations, [], label)
        }
    }

    /// 两行指到了同一处，列表里只留一行：没列出来的那一行，收藏跟到列出来的那一行。
    /// 两行里都单独设过行号的，留下的那一行照它自己的。
    func testFavoritesFollowTheRowThatStaysWhenTwoPointToTheSameFolder() async throws {
        // 「资料」改名「资料旧」、原址来了新的，把「资料旧」也挂上；后来新的删了，「资料旧」又改回「资料」
        let env = try makeFolderEnvironment()
        let home = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"])
        let away = env.root.appending(path: "一/资料旧", directoryHint: .isDirectory)
        let (store, window) = makeApp(env)
        try await pick(home, in: window)
        try FileManager.default.moveItem(at: home, to: away)
        _ = try makeFolder(env, "一/资料", ["稿.md": "# 新来的\n"])
        await store.rescanAllWorkspacesAsync()
        try await pick(away, in: window)
        XCTAssertEqual(store.externalFolderNames, ["资料", "资料旧"])
        window.toggleFavorite("External://资料旧/稿.md")
        for (path, shows) in [("External://资料旧/稿.md", true), ("External://资料/稿.md", false)] as [(WorkspacePath, Bool)] {
            window.openFile(path)
            window.shared.sessions.setShowsLineNumbers(shows, for: try await loaded(path, in: window))
        }
        try FileManager.default.removeItem(at: home)
        try FileManager.default.moveItem(at: away, to: home)
        try await pick(makeFolder(env, "外面/别处", ["别.md": ""]), in: window)
        // 选好只等新挂的那一份，别的行在后台各扫各的
        try await waitUntil { store.externalFolderNames == ["资料", "别处"] }
        XCTAssertEqual(window.favorites, ["External://资料/稿.md"])
        XCTAssertEqual(window.shared.sessions.showsLineNumbers(for: "External://资料/稿.md"), false)
        XCTAssertNil(window.shared.sessions.showsLineNumbers(for: "External://资料旧/稿.md"))
        XCTAssertEqual(store.url(for: "External://资料/稿.md").map(text), "# 一\n")
    }

    /// 前一个「资料」在「文件」里挪进了斟酌自己的文件夹：收藏跟过去，后一个的不动。
    func testFavoritesFollowAFolderMovedIntoTheApp() async throws {
        let env = try makeFolderEnvironment()
        let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
        let (store, window) = makeApp(env)
        for folder in [one, two] { try await pick(folder, in: window) }
        for path in ["External://资料/稿.md", "External://资料 2/稿.md"] as [WorkspacePath] { window.toggleFavorite(path) }
        try FileManager.default.moveItem(at: one, to: env.documents.appending(path: "资料"))
        try await pick(makeFolder(env, "外面/别处", ["别.md": ""]), in: window)
        // 选好只等新挂的那一份，别的行在后台各扫各的
        try await waitUntil { store.externalFolderNames == ["资料 2", "别处"] }
        XCTAssertEqual(Set(window.favorites), ["资料/稿.md", "External://资料 2/稿.md"])
        XCTAssertEqual(store.url(for: "资料/稿.md").map(text), "# 一\n")
        XCTAssertEqual(store.url(for: "External://资料 2/稿.md").map(text), "# 二\n")
    }

    /// 文件夹在别处删了（或外接盘拔了），里面开过的文稿没有没存的字：从列表移除得掉。有没存的字的照样挡下。
    func testDeadFolderCanBeRemovedUnlessSomethingIsUnsaved() async throws {
        for hasUnsavedText in [false, true] {
            let env = try makeFolderEnvironment()
            let folder = try makeFolder(env, "外面/资料", ["净.md": "# 净\n"])
            let (store, window) = makeApp(env)
            try await pick(folder, in: window)
            window.openFile("External://资料/净.md")
            let page = try await loaded("External://资料/净.md", in: window)
            try FileManager.default.removeItem(at: folder)
            if hasUnsavedText { page.applyExternalBatchReplacement("没存的字") }
            await window.shared.rescanAndCheckExternalModifications()
            window.removeWorkspace(at: "External://资料")
            try await waitUntil { store.externalFolderNames.isEmpty || window.pendingErrorAlert != nil }
            XCTAssertEqual(store.externalFolderNames, hasUnsavedText ? ["资料"] : [], window.pendingErrorAlert?.message ?? "")
            if hasUnsavedText { XCTAssertEqual(page.currentText, "没存的字") }
        }
    }

    // MARK: - 同时打开、移除几个

    /// 两个同名文件夹，前一个改了名。重选它（或替它重新授权）的同时另一个窗口在打开别的文件夹，几笔等的是同一轮扫描：
    /// 只有它自己换名字，「资料 2」的收藏、开着的页都不动。
    func testOverlappingMountsLeaveTheOtherFolderAlone() async throws {
        for (reauthorizes, opensOtherFirst) in [(false, false), (false, true), (true, false), (true, true)] {
            let env = try makeFolderEnvironment()
            let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
            let extra = try makeFolder(env, "外面/别处", ["稿.md": "# 别\n"])
            var ids: [UUID] = []
            do {
                let store = makeStore(env)
                for folder in [one, two] { ids.append(try await store.mountExternalFolder(url: folder).id) }
            }
            try await waitUntil { env.ledger.activeFolders.isEmpty }
            if reauthorizes { env.ledger.revokeBookmarks(for: one) }
            let (store, window) = makeApp(env)
            await store.rescanAllWorkspacesAsync()
            let other = WindowModel(shared: window.shared, isPrimaryWindow: false)
            window.openFile("External://资料 2/稿.md")
            window.toggleFavorite("External://资料 2/稿.md")
            let session = try await loaded("External://资料 2/稿.md", in: window)
            session.applyExternalBatchReplacement("二没存的字")
            let renamed = env.root.appending(path: "一/资料新", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: one, to: renamed)

            if opensOtherFirst { other.mountFolder(url: extra, replacingWorkspaceID: nil) }
            window.mountFolder(url: renamed, replacingWorkspaceID: reauthorizes ? ids[0] : nil)
            if !opensOtherFirst { other.mountFolder(url: extra, replacingWorkspaceID: nil) }
            try await waitUntil { window.revealTarget != nil && other.revealTarget != nil }
            let label = "重新授权=\(reauthorizes) 先打开别的=\(opensOtherFirst)"
            XCTAssertEqual(store.externalFolderNames, ["资料新", "资料 2", "别处"], label)
            XCTAssertEqual(window.favorites, ["External://资料 2/稿.md"], label)
            XCTAssertEqual(window.currentDocument, "External://资料 2/稿.md", label)
            XCTAssertFalse(session.isDetached, "【\(label)】原件好好的，页面却断开了")
            let saved = await session.flushSaveIfNeeded()
            XCTAssertTrue(saved, label)
            XCTAssertEqual(text(two.appending(path: "稿.md")), "二没存的字\n", label)
            XCTAssertEqual(text(renamed.appending(path: "稿.md")), "# 一\n", label)
        }
    }

    /// 移除「资料」和打开别的文件夹等的是同一轮扫描：移除只报一次，别的一个都不报。
    func testRemovalIsReportedOnce() async throws {
        let env = try makeFolderEnvironment()
        let folders = try ["一", "二", "三"].map { try makeFolder(env, "\($0)/资料", ["稿.md": "# \($0)\n"]) }
        let extra = try makeFolder(env, "外面/别处", ["稿.md": "# 别\n"])
        let store = makeStore(env)
        for folder in folders { _ = try await store.mountExternalFolder(url: folder) }
        let changes = store.recordExternalFolderChanges()
        async let opened = store.mountExternalFolder(url: extra)
        async let removed = store.unmountAndRescan("External://资料")
        let isRemoved = try await (opened, removed).1
        XCTAssertTrue(isRemoved)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(changes.removed, ["External://资料"])
        XCTAssertEqual(changes.merged, [:])
        XCTAssertEqual(store.externalFolderNames, ["资料 2", "资料 3", "别处"])
    }

    /// 上一条在窗口里走一遍：正在打开的是个大文件夹，扫描要一会儿，这时移除「资料」。
    func testRemovingWhileABigFolderIsOpeningKeepsTheOthersReferences() async throws {
        for _ in 0..<3 {
            let env = try makeFolderEnvironment()
            let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
            let big = try makeFolder(env, "外面/别处", Dictionary(uniqueKeysWithValues: (0..<1500).map { ("稿\($0).md", "") }))
            let (store, window) = makeApp(env)
            for folder in [one, two] { try await pick(folder, in: window) }
            window.openFile("External://资料 2/稿.md")
            window.toggleFavorite("External://资料 2/稿.md")
            let session = try await loaded("External://资料 2/稿.md", in: window)
            window.revealTarget = nil
            window.mountFolder(url: big, replacingWorkspaceID: nil)
            for _ in 0..<200 where env.ledger.activeCount(big) == 0 { await Task.yield() }
            XCTAssertNil(store.workspace(at: "External://别处"), "还在扫描")
            window.removeWorkspace(at: "External://资料")
            try await waitUntil(timeout: 20) { window.revealTarget != nil && store.workspace(at: "External://资料") == nil }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(store.externalFolderNames, ["资料 2", "别处"])
            XCTAssertEqual(window.favorites, ["External://资料 2/稿.md"])
            XCTAssertEqual(window.currentDocument, "External://资料 2/稿.md")
            XCTAssertFalse(session.isDetached)
        }
    }

    /// 打开别的文件夹，列表和索引刚换上，这时移除「资料」。「资料 2」里开着的稿原件好好的，不能断开，没存的字照常存进去。
    func testRemovingRightAfterAScanKeepsTheOthersPagesConnected() async throws {
        let env = try makeFolderEnvironment()
        let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
        let extra = try makeFolder(env, "外面/别处", ["别.md": ""])
        let (store, window) = makeApp(env)
        for folder in [one, two] { try await pick(folder, in: window) }
        window.openFile("External://资料 2/稿.md")
        window.toggleFavorite("External://资料 2/稿.md")
        let session = try await loaded("External://资料 2/稿.md", in: window)
        session.applyExternalBatchReplacement("二的字")
        let applied = store.onIndexApplied
        var isRemoving = false
        store.onIndexApplied = {
            applied?($0)
            guard !isRemoving, store.workspace(at: "External://别处") != nil else { return }
            isRemoving = true
            window.removeWorkspace(at: "External://资料")
        }
        try await pick(extra, in: window)
        try await waitUntil { store.externalFolderNames == ["资料 2", "别处"] }
        XCTAssertEqual(window.currentDocument, "External://资料 2/稿.md")
        XCTAssertEqual(window.favorites, ["External://资料 2/稿.md"])
        XCTAssertFalse(session.isDetached)
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(text(two.appending(path: "稿.md")), "二的字\n")
    }

    /// 移除「资料」，大文件夹还在重新扫描，这时从列表里点开「资料 2」的稿：是它自己的，能写，扫完也不断开。
    func testOpeningFromTheListWhileTheDiskIsStillBeingScanned() async throws {
        let env = try makeFolderEnvironment()
        let big = try makeFolder(env, "外面/大", Dictionary(uniqueKeysWithValues: (0..<2000).map { ("稿\($0).md", "") }))
        let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
        let (store, window) = makeApp(env)
        for folder in [big, one, two] { try await pick(folder, in: window) }
        window.removeWorkspace(at: "External://资料")
        try await waitUntil { store.externalFolderNames == ["大", "资料 2"] }
        window.openFile("External://资料 2/稿.md")
        let session = try await loaded("External://资料 2/稿.md", in: window)
        XCTAssertEqual(session.currentText, "# 二\n")
        XCTAssertTrue(session.canEdit)
        await store.rescanAllWorkspacesAsync()
        XCTAssertFalse(session.isDetached)
    }

    /// 三个同名文件夹，移除「资料 2」（里面有篇稿正等着存，关得慢），紧接着移除「资料」。留下的是第三个，不能移除错。
    func testRemovingTwoSameNamedFoldersRemovesTheRightOnes() async throws {
        let env = try makeFolderEnvironment()
        let folders = try ["一", "二", "三"].map { try makeFolder(env, "\($0)/资料", ["稿.md": "# \($0)\n"]) }
        let (store, window) = makeApp(env)
        for folder in folders { try await pick(folder, in: window) }
        let ids = store.workspaces.filter(\.isExternalBookmark).map(\.id)
        window.toggleFavorite("External://资料 3/稿.md")
        window.openFile("External://资料 2/稿.md")
        let session = try await loaded("External://资料 2/稿.md", in: window)
        session.applyExternalBatchReplacement("二的字")
        // 别的程序正在读这一篇，存盘要等它读完
        let release = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            Thread.detachNewThread {
                NSFileCoordinator().coordinate(readingItemAt: folders[1].appending(path: "稿.md"), options: .withoutChanges, error: nil) { _ in
                    ready.resume()
                    _ = release.wait(timeout: .now() + holdLimit)
                }
            }
        }
        window.removeWorkspace(at: "External://资料 2")
        try await Task.sleep(for: .milliseconds(100))
        window.removeWorkspace(at: "External://资料")
        try await waitUntil { store.workspaces.filter(\.isExternalBookmark).count == 2 }
        release.signal()
        try await waitUntil { store.workspaces.filter(\.isExternalBookmark).count == 1 || window.pendingErrorAlert != nil }
        XCTAssertNil(window.pendingErrorAlert, window.pendingErrorAlert?.message ?? "")
        XCTAssertEqual(store.workspaces.filter(\.isExternalBookmark).map(\.id), [ids[2]])
        XCTAssertEqual(store.externalFolderNames, ["资料 3"])
        XCTAssertEqual(window.favorites, ["External://资料 3/稿.md"], "第三个的收藏还在")
        XCTAssertEqual(text(folders[1].appending(path: "稿.md")), "二的字\n")
    }

    /// 同一个文件夹同时打开两次：只挂一行，两次都成功。
    func testOpeningTheSameFolderTwiceAtOnceMountsItOnce() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        let store = makeStore(env)
        async let first = store.mountExternalFolder(url: folder)
        async let second = store.mountExternalFolder(url: folder)
        let ids = try await [first.id, second.id]
        XCTAssertEqual(Set(ids).count, 1)
        XCTAssertEqual(store.externalFolderNames, ["资料"])
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 重复打开一个文件夹、还在扫描的时候把它移除：移除算数，打开报错，访问不占着；再选一次能挂上。
    func testRemovingAFolderWhileItIsBeingReopened() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        let store = makeStore(env)
        let record = try await store.mountExternalFolder(url: folder)
        let reopening = Task { try await store.mountExternalFolder(url: folder) }
        await Task.yield()
        let removed = await store.unmountAndRescan(record.path)
        XCTAssertTrue(removed)
        if case .success(let back) = await reopening.result { XCTFail("报告打开成功，列表里却没有：\(back.path.address)") }
        XCTAssertEqual(store.externalFolderNames, [])
        XCTAssertEqual(env.ledger.activeFolders, [:])
        _ = try await store.mountExternalFolder(url: folder)
        XCTAssertEqual(store.externalFolderNames, ["资料"])
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    // MARK: - 挂载表读不出

    /// 存着的挂载表读不出（坏了，或者用过以后的版本又退回来）：不能当成一个都没挂过。指着外部文件夹的收藏、标签页、最近打开都留着，
    /// 原来那一份另存着，接着打开别的文件夹也盖不掉。
    func testUnreadableMountTableIsNotAnEmptyOne() async throws {
        let env = try makeFolderEnvironment(), key = "mdmde_mountedFolderBookmarks_v1", broken = Data("以后的写法".utf8)
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"]), other = try makeFolder(env, "外面/别的", ["乙.md": ""])
        let path: WorkspacePath
        do {
            let (_, window) = makeApp(env, isPrimary: true)
            try await pick(folder, in: window)
            path = "External://资料/稿.md"
            window.openFile(path)
            _ = try await loaded(path, in: window)
            window.toggleFavorite(path)
            window.saveTabs()
        }
        env.defaults.set(broken, forKey: key)
        for round in 1...3 {
            let (store, window) = makeApp(env, isPrimary: true)
            await store.rescanAllWorkspacesAsync()
            XCTAssertEqual(window.favorites, [path], "第\(round)次打开")
            XCTAssertEqual(window.shared.recent.filter(\.isExternal), [path], "第\(round)次打开")
            XCTAssertEqual(window.tabs.map(\.documentPath), [path], "第\(round)次打开")
            XCTAssertEqual(store.externalFolderNames, round == 3 ? ["别的"] : [])
            // 第二次打开时又挂了一个，挂载表重新存过
            if round == 2 { try await pick(other, in: window) }
            window.saveTabs()
            let kept = env.defaults.array(forKey: "mdmde_unreadableMountedFolders_v1") as? [Data]
            XCTAssertEqual(kept, [broken], "第\(round)次打开")
        }
    }

    /// 挂载表读不出时，里面还有没存的字：恢复成只读的一页，字都在，原件不动。重新打开那个文件夹以后也一样，里面同名的那一篇照常写。
    func testUnsavedTextSurvivesAnUnreadableMountTable() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"]), file = folder.appending(path: "稿.md")
        do {
            let (store, window) = makeApp(env, isPrimary: true, usesRandomIDs: true)
            try await pick(folder, in: window)
            let path = try XCTUnwrap(store.externalNames.path(of: "External://资料/稿.md"))
            window.openFile(path)
            let session = try await loaded(path, in: window)
            session.applyExternalBatchReplacement("没存的字")
            _ = await session.backUpNow()?.value
            window.saveTabs()
        }
        env.defaults.set(Data("以后的写法".utf8), forKey: "mdmde_mountedFolderBookmarks_v1")
        let (store, window) = makeApp(env, isPrimary: true, usesRandomIDs: true)
        await store.rescanAllWorkspacesAsync()
        try await waitUntil { window.existingSession(for: window.currentTab) != nil }
        let page = try XCTUnwrap(window.existingSession(for: window.currentTab)), tab = window.selectedID
        XCTAssertEqual(page.currentText, "没存的字")
        XCTAssertFalse(page.canEdit)
        try await pick(folder, in: window)
        XCTAssertEqual(page.currentText, "没存的字")
        XCTAssertTrue(window.tabs.contains { $0.id == tab && window.existingSession(for: $0) === page })
        let isSaved = await page.flushSaveIfNeeded()
        XCTAssertFalse(isSaved)
        XCTAssertEqual(text(file), "# 稿\n")
        let path = try XCTUnwrap(store.externalNames.path(of: "External://资料/稿.md"))
        window.openFile(path, inNewTab: true)
        let fresh = try await loaded(path, in: window)
        XCTAssertFalse(fresh === page)
        XCTAssertTrue(fresh.canEdit)
        await page.discardAndCloseDocument()
    }

    // MARK: - Git 图标

    /// 挂上以后才 `git init` 的外部文件夹，重新扫描时图标跟上，和文稿目录里的一样。
    func testGitMarkFollowsTheDiskAfterRescan() async throws {
        let env = try makeFolderEnvironment()
        let outside = try makeFolder(env, "外面/资料", ["稿.md": ""]), inside = try makeFolder(env, "Documents/项目", ["稿.md": ""])
        let store = makeStore(env)
        _ = try await store.mountExternalFolder(url: outside)
        XCTAssertEqual(store.workspace(at: "External://资料")?.isGitRepository, false)
        for folder in [outside, inside] {
            try FileManager.default.createDirectory(at: folder.appending(path: ".git"), withIntermediateDirectories: true)
        }
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.workspace(at: "项目")?.isGitRepository, true)
        XCTAssertEqual(store.workspace(at: "External://资料")?.isGitRepository, true)
    }

    // MARK: - 辅助

    private struct Opened {
        let store: WorkspaceStore
        let window: WindowModel
        let renamed: URL
        /// 有没存的字的那一篇，和没动过的那一篇。
        let dirty: DocumentSession
        let clean: DocumentSession
        let dirtyTab: UUID
        let cleanTab: UUID
    }

    /// `isNoticed`：重选以前会话收没收到移动通知。经协调的改名当场就到，不经协调的系统过一阵才通知，等不等得到说不准。
    private func renameAndPick(
        in given: FolderEnvironment? = nil, isNoticed: Bool = true, editsOne: Bool = true
    ) async throws -> Opened {
        let env = try given ?? makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n", "净.md": "# 净\n", "没开过.md": "# 没开过\n"])
        let (store, window) = makeApp(env, isPrimary: true)
        try await pick(folder, in: window)
        window.openFile("External://资料/稿.md")
        let dirtyTab = window.selectedID
        let dirty = try await loaded("External://资料/稿.md", in: window)
        window.openFile("External://资料/净.md", inNewTab: true)
        let cleanTab = window.selectedID
        let clean = try await loaded("External://资料/净.md", in: window)
        window.toggleFavorite("External://资料/净.md")
        if editsOne { dirty.applyExternalBatchReplacement("没存的字") }
        // 书签找不回去了，这一行不会自己接回来，要重选
        env.ledger.revokeBookmarks(for: folder)
        let renamed = env.root.appending(path: "外面/资料新", directoryHint: .isDirectory)
        if isNoticed {
            try await coordinatedMove(folder, to: renamed)
        } else {
            try FileManager.default.moveItem(at: folder, to: renamed)
        }
        await store.rescanAllWorkspacesAsync()
        // 开着的页知道原件不在了，原来的文件夹又访问不到，100毫秒的核对没有结论，一直锁着等。
        // 不经协调的不等这一步：系统的通知可能一直不来
        if isNoticed {
            for session in [dirty, clean] { try await waitUntil { session.isPendingExternalMoveDetach } }
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(dirty.isDetached || clean.isDetached)
        try await pick(renamed, in: window)
        return Opened(
            store: store, window: window, renamed: renamed, dirty: dirty, clean: clean, dirtyTab: dirtyTab, cleanTab: cleanTab
        )
    }

    private func makeStore(_ env: FolderEnvironment, usesRandomIDs: Bool = false) -> WorkspaceStore {
        WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.documents, localDeviceName: "iPhone",
            trashItem: { try FileManager.default.removeItem(at: $0) }, securityScope: env.ledger.system,
            newFolderID: usesRandomIDs ? { _ in UUID() } : TestFolderID.maker(env.defaults)
        )
    }

    private func makeApp(_ env: FolderEnvironment, isPrimary: Bool = false, usesRandomIDs: Bool = false) -> (WorkspaceStore, WindowModel) {
        let store = makeStore(env, usesRandomIDs: usesRandomIDs)
        let shared = SharedAppStore(
            store: store, defaults: env.defaults, backupDirectory: env.root.appending(path: "Backups", directoryHint: .isDirectory)
        )
        return (store, WindowModel(shared: shared, isPrimaryWindow: isPrimary))
    }

    private func loaded(_ path: WorkspacePath, in window: WindowModel) async throws -> DocumentSession {
        let session = try XCTUnwrap(window.documentSession(for: path), "取不到 \(path.address) 的会话")
        try await waitUntil { session.isLoaded || session.loadError != nil }
        XCTAssertNil(session.loadError)
        return session
    }

    private func shownText(of tab: BrowserTab, in window: WindowModel) -> String? {
        guard let path = tab.documentPath, let session = window.documentSession(for: path, tabID: tab.id), session.isLoaded else { return nil }
        return session.currentText
    }

    private func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "<读不出>" }
    private func resolved(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
}
