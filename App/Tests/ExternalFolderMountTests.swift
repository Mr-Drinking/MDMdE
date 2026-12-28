// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 修复重构计划 3E-4：外部文件夹的挂载表。从 `WorkspaceStore` 外面看挂载、重新授权、卸载的结果：
//   · 列表里有哪些外部文件夹、各自的 ID 和名字、能不能用，退出 App 再打开以后还剩什么；
//   · 名字变了以后报给上层的改名；
//   · 安全作用域的开始和结束配没配上（系统调用换成记账的，见 FolderAccessLedger.swift；
//     系统的那几个调用从外面数不出来，不换掉就看不到）。
// 3E-4 收挂载表时补的用例钉的是收成子对象之前就有的行为：在旧实现上（只把系统调用换成可以注入的）全部通过，收完也全部通过。
// 最后一条是 3E-4 改的（挂载时列表不先换，等扫描完和文件索引一起换上），旧实现上不过；
// 「列表和索引什么时候一起换」的另一条在 WorkspaceListTests（`testRescanSwapsListAndIndexTogether`）。
// 「做不出书签就不挂」一节是 3E-6 第 6 件改的：原来钉着「做不出书签只在这次运行里挂着」的三条，连同施工前在窗口上
// 补钉的一条，改写成了现在的四条。
// 「挂整个「我的iPhone」时那一行的名字」一节是 3E-6 补（作者 2026-12-17 早上定）加的：那一行叫「我的iPhone」「我的iPad」，
// 不再叫「本地文件」；旧版存成「本地文件」的不改名（钉原来行为的那一条旧实现上也通过）。

import MarkdownCore
import XCTest
@testable import MDMdE

@MainActor
final class ExternalFolderMountTests: XCTestCase {
    // MARK: - 新挂、重复挂

    func testNewMountHoldsOneAccessAndComesBackAfterRelaunch() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        try FileManager.default.createDirectory(at: folder.appending(path: ".git"), withIntermediateDirectories: true)
        var store: WorkspaceStore? = makeStore(env)

        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        XCTAssertEqual(mounted.path, externalName("资料"))
        XCTAssertEqual(mounted.origin, .externalBookmark)
        XCTAssertEqual(mounted.section, .external)
        XCTAssertFalse(mounted.bookmarkNeedsReauth)
        XCTAssertTrue(mounted.isGitRepository)
        XCTAssertTrue(try XCTUnwrap(mounted.rootURL).isSameFile(as: folder))
        XCTAssertEqual(store?.isFile("\(mounted.path)/稿.md"), true)
        XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0, "新挂的不算改名")
        // 函数开头那一次访问已经结束，留下的是挂载表占着的一次
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])

        // 退出 App：占着的都放掉。再打开：同一个 ID，还能用，仍然只占一次
        try await relaunch(&store, env)
        let restored = try XCTUnwrap(store?.workspace(at: mounted.path))
        XCTAssertEqual(restored.id, mounted.id)
        XCTAssertFalse(restored.bookmarkNeedsReauth)
        XCTAssertTrue(restored.isGitRepository)
        XCTAssertEqual(store?.isFile("\(mounted.path)/稿.md"), true)
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    func testMountingAFolderThatIsAlreadyMountedReusesIt() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)

        let first = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        let starts = env.ledger.startCount(folder)
        let interruptions = env.ledger.interruptionCount(folder)
        let again = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        XCTAssertEqual(env.ledger.startCount(folder), starts + 1, "只有挂载开头看地址的那一次，挂载表接着用原来的")
        XCTAssertEqual(env.ledger.interruptionCount(folder), interruptions, "访问没有断过")
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(again.path, first.path)
        XCTAssertEqual(externalWorkspaces(store).map(\.path), [externalName("资料")], "不挂第二份")
        XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1], "重复挂不多占一次")
        XCTAssertEqual(env.ledger.bookmarksMade(for: folder), 2, "书签续成新的")
        XCTAssertEqual(env.ledger.lastResolvedBookmark(for: folder), 2)

        // 替它自己重新选一次（它本来就能用，选的还是这个目录）：也还是这一个工作区
        let reauthorized = try await XCTUnwrap(store).mountExternalFolder(url: folder, replacingWorkspaceID: first.id)
        XCTAssertEqual(reauthorized.id, first.id)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [first.id])
        XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [first.id])
        XCTAssertEqual(env.ledger.lastResolvedBookmark(for: folder), 3, "存下来的是最后做的那一份")
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    func testCurrentExternalReferencesDoNotTurnIntoLocalCopiesWhenBookmarkExpires() async throws {
        let env = try makeFolderEnvironment()
        let external = try makeFolder(in: env, "外面/外部文稿", files: ["稿.md"])
        let local = try makeFolder(in: env, "Documents/外部文稿", files: ["稿.md"])
        try Data("本机另一个文稿".utf8).write(to: local.appending(path: "稿.md"))
        var store: WorkspaceStore? = makeStore(env)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: external)
        let path: WorkspacePath = "External://外部文稿/稿.md"
        XCTAssertEqual(mounted.path, "External://外部文稿")
        do {
            let win = WindowModel(
                shared: SharedAppStore(store: try XCTUnwrap(store), defaults: env.defaults), isPrimaryWindow: true
            )
            win.openFile(path)
            win.toggleFavorite(path)
            win.saveTabs()
            XCTAssertEqual(win.currentDocument, path)
        }

        env.ledger.revokeBookmarks(for: external)
        try await relaunch(&store, env)
        let relaunched = try XCTUnwrap(store)
        let win = WindowModel(
            shared: SharedAppStore(store: relaunched, defaults: env.defaults), isPrimaryWindow: true
        )
        XCTAssertTrue(relaunched.workspaceNeedsReauth(forPath: path))
        XCTAssertTrue(relaunched.isFile("外部文稿/稿.md"))
        XCTAssertEqual(win.currentDocument, path)
        XCTAssertEqual(win.favorites, [path])
        // 别的文稿里的链接指着它，点了也是请用户重新选，不说找不到
        win.openMarkdownLink(path.address, fromDocument: "外部文稿/稿.md")
        XCTAssertNotNil(win.fileImporterRequest)
        XCTAssertNil(win.pendingMissingLocalLink)
    }

    /// 本地的文件夹在外面删掉了，正好又挂着同名的外部文件夹：原来的标签页换成起始页，最近打开里去掉，都不指到外部那一份上。
    func testTabsOfADeletedLocalFolderDoNotMoveToItsExternalNamesake() async throws {
        let env = try makeFolderEnvironment()
        let local = try makeFolder(in: env, "Documents/日记", files: ["稿.md"])
        let external = try makeFolder(in: env, "外面/日记", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        _ = try await XCTUnwrap(store).mountExternalFolder(url: external)
        do {
            let win = WindowModel(shared: SharedAppStore(store: try XCTUnwrap(store), defaults: env.defaults), isPrimaryWindow: true)
            win.openFile("日记/稿.md")
            win.saveTabs()
            XCTAssertEqual(win.currentDocument, "日记/稿.md")
            XCTAssertTrue(win.recent.contains("日记/稿.md"))
        }

        try FileManager.default.removeItem(at: local)
        try await relaunch(&store, env)
        let relaunched = try XCTUnwrap(store)
        let win = WindowModel(shared: SharedAppStore(store: relaunched, defaults: env.defaults), isPrimaryWindow: true)
        XCTAssertTrue(relaunched.isFile("External://日记/稿.md"))
        XCTAssertEqual(win.tabs.map(\.currentPage), [.startPage])
        XCTAssertFalse(win.recent.contains { $0.name == "稿.md" })
    }

    // MARK: - 重新授权

    /// 书签失效以后这一行留在列表里等重新授权。用户重新选了以后还是原来的工作区：ID 不变，按 ID 记的附件设置还在；
    /// 选的文件夹换了名字，工作区跟着改名，并把改名报给上层（标签页、收藏的路径要跟着改）。
    func testReauthorizingKeepsTheWorkspaceAndFollowsTheNewName() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        let setting = AssetFolderSetting(placement: .nearest, folderName: "图")
        store?.setAssetFolderSetting(setting, for: mounted)

        env.ledger.revokeBookmarks(for: folder)
        try await relaunch(&store, env)
        let broken = try XCTUnwrap(store?.workspace(at: mounted.path))
        XCTAssertEqual(broken.id, mounted.id)
        XCTAssertTrue(broken.bookmarkNeedsReauth)
        XCTAssertNil(broken.rootURL)
        XCTAssertEqual(store?.isFile("\(mounted.path)/稿.md"), false)
        XCTAssertEqual(env.ledger.activeFolders, [:], "打不开的文件夹不占安全作用域")

        // 重新选了原来那个文件夹
        let fixed = try await XCTUnwrap(store).mountExternalFolder(url: folder, replacingWorkspaceID: mounted.id)
        XCTAssertEqual(fixed.id, mounted.id)
        XCTAssertEqual(fixed.path, mounted.path)
        XCTAssertFalse(fixed.bookmarkNeedsReauth)
        XCTAssertEqual(store?.isFile("\(mounted.path)/稿.md"), true)
        XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)
        XCTAssertEqual(store?.assetFolderSetting(for: fixed), setting)
        XCTAssertEqual(externalWorkspaces(store).count, 1)
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])

        // 文件夹在外面改了名，旧书签又失效；重新授权时选的是改了名的那个
        env.ledger.revokeBookmarks(for: folder)
        let renamedFolder = folder.deletingLastPathComponent().appending(path: "资料新", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: renamedFolder)
        try await relaunch(&store, env)
        XCTAssertEqual(store?.workspace(at: mounted.path)?.bookmarkNeedsReauth, true)

        let moved = try await XCTUnwrap(store).mountExternalFolder(url: renamedFolder, replacingWorkspaceID: mounted.id)
        XCTAssertEqual(moved.id, mounted.id)
        XCTAssertEqual(moved.path, externalName("资料新"))
        XCTAssertEqual(store?.isFile("\(moved.path)/稿.md"), true)
        let shifted = try XCTUnwrap(store).consumeExternalNameChanges().renamed
        XCTAssertEqual(shifted.map(\.old), [mounted.path])
        XCTAssertEqual(shifted.map(\.new), [moved.path])
        XCTAssertEqual(store?.assetFolderSetting(for: moved), setting)
        XCTAssertEqual(env.ledger.activeFolders, ["资料新": 1])

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [mounted.id])
        XCTAssertEqual(externalWorkspaces(store).map(\.path), [moved.path])
        XCTAssertEqual(externalWorkspaces(store).map(\.bookmarkNeedsReauth), [false])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 重新授权时选中了另一个已经挂着的目录：两行并成一行，留下的是已经挂着的那个，等重新授权的那一行取下。
    func testReauthorizingOntoAnotherMountedFolderMergesTheTwo() async throws {
        let env = try makeFolderEnvironment()
        let lost = try makeFolder(in: env, "外面/资料", files: ["旧.md"])
        let kept = try makeFolder(in: env, "外面/笔记", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let lostRecord = try await XCTUnwrap(store).mountExternalFolder(url: lost)
        let keptRecord = try await XCTUnwrap(store).mountExternalFolder(url: kept)
        env.ledger.revokeBookmarks(for: lost)
        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.bookmarkNeedsReauth), [true, false])
        XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1])
        let starts = env.ledger.startCount(kept), interruptions = env.ledger.interruptionCount(kept)

        let merged = try await XCTUnwrap(store).mountExternalFolder(url: kept, replacingWorkspaceID: lostRecord.id)
        XCTAssertEqual(merged.id, keptRecord.id)
        XCTAssertEqual(merged.path, keptRecord.path)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [keptRecord.id])
        XCTAssertEqual(store?.isFile("\(keptRecord.path)/稿.md"), true)
        // 原来指着「资料」的标签页、收藏改指「笔记」
        let shifted = try XCTUnwrap(store).consumeExternalNameChanges().renamed
        XCTAssertEqual(shifted.map(\.old), [lostRecord.path])
        XCTAssertEqual(shifted.map(\.new), [keptRecord.path])
        XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1])
        XCTAssertEqual(env.ledger.bookmarksMade(for: kept), 2, "留下的那个书签续成新的")
        XCTAssertEqual(env.ledger.startCount(kept), starts + 1, "只有挂载开头看地址的那一次")
        XCTAssertEqual(env.ledger.interruptionCount(kept), interruptions, "留下的那个访问没有断过")

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [keptRecord.id], "取下的那一行下次启动也没有")
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 同上，两个文件夹同名：列表里是「资料」（等重新授权）和「资料 2」。并掉以后剩下的那个顶上来改叫「资料」。
    func testMergingSameNamedFoldersLetsTheSurvivorTakeTheName() async throws {
        let env = try makeFolderEnvironment()
        let lost = try makeFolder(in: env, "外面/一/资料", files: ["旧.md"])
        let kept = try makeFolder(in: env, "外面/二/资料", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let lostRecord = try await XCTUnwrap(store).mountExternalFolder(url: lost)
        let keptRecord = try await XCTUnwrap(store).mountExternalFolder(url: kept)
        XCTAssertEqual([lostRecord.path, keptRecord.path], [externalName("资料"), externalName("资料 2")])
        env.ledger.revokeBookmarks(for: lost)
        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.path), [externalName("资料"), externalName("资料 2")])

        let merged = try await XCTUnwrap(store).mountExternalFolder(url: kept, replacingWorkspaceID: lostRecord.id)
        XCTAssertEqual(merged.id, keptRecord.id)
        XCTAssertEqual(merged.path, externalName("资料"))
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [keptRecord.id])
        XCTAssertEqual(store?.isFile("\(externalName("资料"))/稿.md"), true)
        let shifted = try XCTUnwrap(store).consumeExternalNameChanges().renamed
        XCTAssertEqual(shifted.map(\.old), [externalName("资料 2")])
        XCTAssertEqual(shifted.map(\.new), [externalName("资料")])
        XCTAssertEqual(env.ledger.activeCount(lost), 0)
        XCTAssertEqual(env.ledger.activeCount(kept), 1)
        XCTAssertEqual(env.ledger.violations, [])
    }

    // MARK: - 书签解析不回来

    /// 书签做出来了，但马上解析不回来：这次运行直接用用户选的那个地址，函数开头那一次访问留给挂载表占着。
    /// 下次启动它等重新授权。
    func testBookmarkThatDoesNotResolveFallsBackToThePickedFolderForThisRun() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        env.ledger.failBookmarkResolution(for: folder)
        var store: WorkspaceStore? = makeStore(env)

        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        XCTAssertFalse(mounted.bookmarkNeedsReauth)
        XCTAssertTrue(try XCTUnwrap(mounted.rootURL).isSameFile(as: folder))
        XCTAssertEqual(store?.isFile("\(mounted.path)/稿.md"), true)
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])

        try await relaunch(&store, env)
        let restored = try XCTUnwrap(store?.workspace(at: mounted.path))
        XCTAssertEqual(restored.id, mounted.id)
        XCTAssertTrue(restored.bookmarkNeedsReauth)
        XCTAssertEqual(env.ledger.activeFolders, [:])

        // 书签又解析得了：重新授权以后照常
        env.ledger.failBookmarkResolution(for: folder, false)
        let fixed = try await XCTUnwrap(store).mountExternalFolder(url: folder, replacingWorkspaceID: mounted.id)
        XCTAssertEqual(fixed.id, mounted.id)
        XCTAssertFalse(fixed.bookmarkNeedsReauth)
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    // MARK: - 3E-6 第 6 件改的：做不出书签就不挂

    /// 做不出书签就不挂：报斟酌记不住这个位置，挂载表、存进偏好的书签、工作区列表、文件索引都不变，
    /// 开头那一次访问随挂载返回结束，不多占。做不出书签、又读不了的，照旧报读不了。
    /// （原来这次运行里照样挂上、能用，存不下书签，下一次重新解析或者下次启动就悄悄没有了。）
    func testFolderWithoutABookmarkIsNotMounted() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        env.ledger.failBookmarkCreation(for: folder)
        var store: WorkspaceStore? = makeStore(env)
        let listBefore = try XCTUnwrap(store).workspaces

        // 挂两次（第二次是用户再选一遍同一个）：每次都报错，什么都不留下
        for _ in 0..<2 {
            do {
                _ = try await XCTUnwrap(store).mountExternalFolder(url: folder)
                XCTFail("做不出书签的文件夹不该挂上")
            } catch let error as ExternalFolderNotRememberableError {
                XCTAssertEqual(error.folderName, "资料")
            }
            XCTAssertEqual(store?.workspaces, listBefore)
            XCTAssertEqual(store?.isFile("\(externalName("资料"))/稿.md"), false)
            XCTAssertNil(savedBookmarks(env), "不存进偏好")
            XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)
            XCTAssertEqual(env.ledger.activeFolders, [:], "没挂上的那一次访问已经结束")
        }

        let missing = env.root.appending(path: "外面/不存在", directoryHint: .isDirectory)
        do {
            _ = try await XCTUnwrap(store).mountExternalFolder(url: missing)
            XCTFail("读不了、也做不出书签的文件夹不该挂上")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileReadNoPermission)
        }
        XCTAssertEqual(store?.workspaces, listBefore)
        XCTAssertNil(savedBookmarks(env))
        XCTAssertEqual(env.ledger.activeFolders, [:])

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).count, 0)

        // 这个位置后来做得出书签了：照常挂上，存下书签，下次启动还在
        env.ledger.failBookmarkCreation(for: folder, false)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        XCTAssertFalse(mounted.bookmarkNeedsReauth)
        XCTAssertEqual(try savedBookmarkIDs(env), [mounted.id])
        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [mounted.id])
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 已经挂着的文件夹再挂一次（或者替它自己重新选一次），这回做不出书签：报错，它照旧挂着、能用，
    /// 存下来的还是原来那份书签（下次启动照常解析），占着的仍是一次。
    /// （原来同样还是这一个工作区；这一条的差别只在报不报错。）
    func testMountingAMountedFolderAgainWithoutABookmarkChangesNothing() async throws {
        let env = try makeFolderEnvironment()
        let kept = try makeFolder(in: env, "外面/笔记", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let keptRecord = try await XCTUnwrap(store).mountExternalFolder(url: kept)
        let listBefore = try XCTUnwrap(store).workspaces
        let savedBefore = try XCTUnwrap(savedBookmarks(env))
        env.ledger.failBookmarkCreation(for: kept)

        for replacing in [nil, keptRecord.id] {
            do {
                _ = try await XCTUnwrap(store).mountExternalFolder(url: kept, replacingWorkspaceID: replacing)
                XCTFail("做不出书签时不该当成挂上了")
            } catch let error as ExternalFolderNotRememberableError {
                XCTAssertEqual(error.folderName, "笔记")
                XCTAssertTrue(error.localizedDescription.contains("原有位置仍保留"))
            }
            XCTAssertEqual(store?.workspaces, listBefore)
            XCTAssertEqual(store?.isFile("\(keptRecord.path)/稿.md"), true)
            XCTAssertEqual(savedBookmarks(env), savedBefore, "存下来的书签不动")
            XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)
            XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1], "不多占")
        }
        XCTAssertEqual(env.ledger.bookmarksMade(for: kept), 1)

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [keptRecord.id])
        XCTAssertEqual(externalWorkspaces(store).map(\.bookmarkNeedsReauth), [false])
        XCTAssertEqual(env.ledger.lastResolvedBookmark(for: kept), 1, "还是第一次做的那一份")
        XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 重新授权时做不出书签：报错，那一行仍然等重新授权（不换成选的地址，选中已经挂着的目录也不并进去），
    /// 存下来的书签不动，选的文件夹不占安全作用域；下次启动还是这样。之后做得出书签了，照常重新授权。
    /// （原来这次运行里那一行指着选的地址、能用，或者并进已经挂着的那一个；下次启动又等重新授权。）
    func testReauthorizingWithoutABookmarkKeepsTheRowWaiting() async throws {
        let env = try makeFolderEnvironment()
        let kept = try makeFolder(in: env, "外面/笔记", files: ["稿.md"])
        let lost = try makeFolder(in: env, "外面/资料", files: ["旧.md"])
        let other = try makeFolder(in: env, "外面/别处", files: ["新.md"])
        var store: WorkspaceStore? = makeStore(env)
        let keptRecord = try await XCTUnwrap(store).mountExternalFolder(url: kept)
        let lostRecord = try await XCTUnwrap(store).mountExternalFolder(url: lost)
        env.ledger.revokeBookmarks(for: lost)
        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.bookmarkNeedsReauth), [false, true])
        let listBefore = try XCTUnwrap(store).workspaces
        let savedBefore = try XCTUnwrap(savedBookmarks(env))
        env.ledger.failBookmarkCreation(for: other)
        env.ledger.failBookmarkCreation(for: kept)

        // 替等重新授权的「资料」选了一个新目录「别处」；再选已经挂着的「笔记」（做得出书签时会并成一行）
        for (picked, name) in [(other, "别处"), (kept, "笔记")] {
            do {
                _ = try await XCTUnwrap(store).mountExternalFolder(url: picked, replacingWorkspaceID: lostRecord.id)
                XCTFail("做不出书签时不该重新授权成功")
            } catch let error as ExternalFolderNotRememberableError {
                XCTAssertEqual(error.folderName, name)
            }
            let waiting = try XCTUnwrap(store?.workspace(at: lostRecord.path))
            XCTAssertEqual(waiting.id, lostRecord.id)
            XCTAssertTrue(waiting.bookmarkNeedsReauth)
            XCTAssertNil(waiting.rootURL)
            XCTAssertEqual(store?.workspaces, listBefore)
            XCTAssertEqual(store?.isFile("\(externalName("别处"))/新.md"), false)
            XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)
            XCTAssertEqual(savedBookmarks(env), savedBefore, "存下来的书签不动")
            XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1], "选的文件夹不占")
        }

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [keptRecord.id, lostRecord.id])
        XCTAssertEqual(externalWorkspaces(store).map(\.bookmarkNeedsReauth), [false, true])
        XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1])

        // 「别处」做得出书签了：照常重新授权，还是原来那个工作区
        env.ledger.failBookmarkCreation(for: other, false)
        let fixed = try await XCTUnwrap(store).mountExternalFolder(url: other, replacingWorkspaceID: lostRecord.id)
        XCTAssertEqual(fixed.id, lostRecord.id)
        XCTAssertFalse(fixed.bookmarkNeedsReauth)
        XCTAssertEqual(store?.isFile("\(fixed.path)/新.md"), true)
        XCTAssertEqual(try savedBookmarkIDs(env), [keptRecord.id, lostRecord.id])
        XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1, "别处": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 从窗口挂（「打开文件夹…」、文件夹行上的「重新选择…」、拖进文件面板、在「文件」App 里用斟酌打开，都走
    /// `WindowModel.mountFolder`）做不出书签：弹「无法打开文件夹」，说明是斟酌记不住这个位置（用词待作者定）；
    /// 文件面板不展开、不滚过去，等重新授权的那一行照旧等着。（原来照样挂上、不提示。）
    func testWindowSaysTheFolderLocationCannotBeRemembered() async throws {
        let env = try makeFolderEnvironment()
        let lost = try makeFolder(in: env, "外面/笔记", files: ["旧.md"])
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        let other = try makeFolder(in: env, "外面/别处", files: ["新.md"])
        var store: WorkspaceStore? = makeStore(env)
        let lostRecord = try await XCTUnwrap(store).mountExternalFolder(url: lost)
        env.ledger.revokeBookmarks(for: lost)
        try await relaunch(&store, env)
        let live = try XCTUnwrap(store)
        let win = WindowModel(shared: SharedAppStore(store: live, defaults: env.defaults), isPrimaryWindow: false)
        env.ledger.failBookmarkCreation(for: folder)
        env.ledger.failBookmarkCreation(for: other)
        let listBefore = live.workspaces

        win.mountFolder(url: folder, replacingWorkspaceID: nil, revealAfterMount: true)
        try await waitUntil { win.pendingErrorAlert != nil }
        var alert = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertEqual(alert.title, "无法打开文件夹")
        XCTAssertTrue(alert.message.contains("“资料”"), alert.message)
        XCTAssertTrue(alert.message.contains("无法记住"), alert.message)
        XCTAssertFalse(alert.message.contains("原有位置"))
        XCTAssertNil(alert.blockingDocument)
        XCTAssertNil(win.revealTarget)
        XCTAssertFalse(win.expanded.contains(externalName("资料")))
        XCTAssertEqual(live.workspaces, listBefore)
        win.pendingErrorAlert = nil

        // 文件夹行上的「重新选择…」：替等重新授权的「笔记」选了做不出书签的「别处」
        win.mountFolder(url: other, replacingWorkspaceID: lostRecord.id, revealAfterMount: true)
        try await waitUntil { win.pendingErrorAlert != nil }
        alert = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertEqual(alert.title, "无法打开文件夹")
        XCTAssertTrue(alert.message.contains("“别处”"), alert.message)
        XCTAssertTrue(alert.message.contains("无法记住"), alert.message)
        XCTAssertTrue(alert.message.contains("原有位置仍保留"))
        XCTAssertNil(win.revealTarget)
        XCTAssertEqual(live.workspace(at: lostRecord.path)?.bookmarkNeedsReauth, true)
        XCTAssertEqual(live.workspaces, listBefore)
        XCTAssertEqual(env.ledger.activeFolders, [:])
        XCTAssertEqual(env.ledger.violations, [])
    }

    // MARK: - 卸载

    func testUnmountEndsAccessAndForgetsTheFolder() async throws {
        let env = try makeFolderEnvironment()
        let first = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        let second = try makeFolder(in: env, "外面/笔记", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let firstRecord = try await XCTUnwrap(store).mountExternalFolder(url: first)
        let secondRecord = try await XCTUnwrap(store).mountExternalFolder(url: second)
        store?.setAssetFolderSetting(AssetFolderSetting(placement: .nearest, folderName: "图"), for: firstRecord)
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1, "笔记": 1])

        let missed = try await XCTUnwrap(store).unmountExternalWorkspace(at: externalName("没有这个"))
        XCTAssertFalse(missed)
        let builtIn = try await XCTUnwrap(store).unmountExternalWorkspace(at: WorkspaceStore.defaultWorkspacePath)
        XCTAssertFalse(builtIn, "只有挂载的外部文件夹能移除")
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1, "笔记": 1])

        let removed = try await XCTUnwrap(store).unmountExternalWorkspace(at: firstRecord.path)
        XCTAssertTrue(removed)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [secondRecord.id])
        XCTAssertEqual(store?.isFile("\(firstRecord.path)/稿.md"), false)
        XCTAssertEqual(store?.isFile("\(secondRecord.path)/稿.md"), true)
        XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1], "卸掉的那个放掉了，别的还占着")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.appending(path: "稿.md").path), "只取下引用，原件不动")

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [secondRecord.id])

        // 它的附件设置跟着清掉（按 ID 记的，看存进偏好的那一份）；再挂回来是一个新的工作区
        let savedSettings = try JSONDecoder().decode(
            [String: AssetFolderSetting].self,
            from: XCTUnwrap(env.defaults.data(forKey: "mdmde_assetFolderSettings_v1"))
        )
        XCTAssertFalse(savedSettings.keys.contains { $0.contains(firstRecord.id.uuidString) })
        let remounted = try await XCTUnwrap(store).mountExternalFolder(url: first)
        XCTAssertNotEqual(remounted.id, firstRecord.id)
        XCTAssertEqual(store?.assetFolderSetting(for: remounted), .standard)
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1, "笔记": 1])

        // 等重新授权的那一行也能移除
        env.ledger.revokeBookmarks(for: second)
        try await relaunch(&store, env)
        XCTAssertEqual(store?.workspace(at: secondRecord.path)?.bookmarkNeedsReauth, true)
        let removedBroken = try await XCTUnwrap(store).unmountExternalWorkspace(at: secondRecord.path)
        XCTAssertTrue(removedBroken)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [remounted.id])
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 移除一个文件夹，列表、文件索引、名字当场一起换好，不等扫描：索引里没有它了，顺移了名字的同名文件夹叫新名字，
    /// 里面的文件还是自己的。
    func testUnmountedFolderLeavesTheListAndTheIndexTogether() async throws {
        let env = try makeFolderEnvironment()
        let first = try makeFolder(in: env, "一/资料", files: ["稿.md", "一的.md"])
        let second = try makeFolder(in: env, "二/资料", files: ["稿.md", "二的.md"])
        let store = makeStore(env)
        let record = try await store.mountExternalFolder(url: first)
        let other = try await store.mountExternalFolder(url: second)
        XCTAssertEqual(other.path, "\(record.path) 2")
        _ = store.consumeExternalNameChanges()

        XCTAssertTrue(store.unmountExternalWorkspace(record.id))
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [other.id])
        XCTAssertEqual(Set(store.files.filter(\.isExternal)), ["\(record.path)/稿.md", "\(record.path)/二的.md"])
        XCTAssertEqual(Set(store.childPaths[record.path] ?? []), ["\(record.path)/稿.md", "\(record.path)/二的.md"])
        XCTAssertNil(store.childPaths[other.path])
        XCTAssertEqual(store.url(for: "\(record.path)/稿.md").map { WorkspaceStore.sameFile($0, second.appending(path: "稿.md")) }, true)
        XCTAssertNil(store.url(for: "\(other.path)/稿.md"))
        let changes = store.consumeExternalNameChanges()
        XCTAssertEqual(changes.removed, [record.path])
        XCTAssertEqual(changes.renamed.map(\.old), [other.path])
        XCTAssertEqual(changes.renamed.map(\.new), [record.path])
        // 后台那次扫描收尾时才放手，机器忙时晚一步
        try await waitUntil("放开移除的那一个") { env.ledger.activeFolders == ["资料": 1] }

        let indexed = (store.files, store.folders)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.files, indexed.0, "扫出来的和内存里改的一样")
        XCTAssertEqual(store.folders, indexed.1)
        XCTAssertEqual(env.ledger.violations, [])
    }

    // MARK: - 拿不到安全作用域、书签过期、App 自己的目录

    /// 开始访问返回 false 的地址（不带安全作用域、但 App 读得了的目录）：照样挂得上，不占、也不去结束。
    func testFolderThatGetsNoSecurityScopeStillMountsAndIsNeverEnded() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        let unresolvable = try makeFolder(in: env, "外面/笔记", files: ["稿.md"])
        env.ledger.denyAccess(to: folder)
        env.ledger.denyAccess(to: unresolvable)
        env.ledger.failBookmarkResolution(for: unresolvable)
        var store: WorkspaceStore? = makeStore(env)

        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        XCTAssertFalse(mounted.bookmarkNeedsReauth)
        XCTAssertEqual(store?.isFile("\(mounted.path)/稿.md"), true)
        // 书签解析不回来、退回去直接用选的地址时也一样
        let fallback = try await XCTUnwrap(store).mountExternalFolder(url: unresolvable)
        XCTAssertFalse(fallback.bookmarkNeedsReauth)
        XCTAssertEqual(store?.isFile("\(fallback.path)/稿.md"), true)
        XCTAssertEqual(env.ledger.activeFolders, [:])

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.bookmarkNeedsReauth), [false, true])
        let removed = try await XCTUnwrap(store).unmountExternalWorkspace(at: mounted.path)
        XCTAssertTrue(removed)
        XCTAssertEqual(env.ledger.activeFolders, [:])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 解析时系统说书签过期了：能访问就重做一份存起来；访问不了就留着旧的。
    func testStaleBookmarkIsRenewedWhenItResolves() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        let denied = try makeFolder(in: env, "外面/笔记", files: ["稿.md"])
        env.ledger.denyAccess(to: denied)
        var store: WorkspaceStore? = makeStore(env)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        _ = try await XCTUnwrap(store).mountExternalFolder(url: denied)
        // 挂第二个的时候不动第一个
        XCTAssertEqual(env.ledger.bookmarksMade(for: folder), 1)
        XCTAssertEqual(env.ledger.bookmarksMade(for: denied), 1)

        env.ledger.reportStaleOnce(for: folder)
        env.ledger.reportStaleOnce(for: denied)
        try await relaunch(&store, env)
        XCTAssertEqual(env.ledger.bookmarksMade(for: folder), 2)
        XCTAssertEqual(env.ledger.bookmarksMade(for: denied), 1)
        XCTAssertEqual(store?.workspace(at: mounted.path)?.bookmarkNeedsReauth, false)

        try await relaunch(&store, env)
        XCTAssertEqual(env.ledger.bookmarksMade(for: folder), 2, "不过期就不重做")
        XCTAssertEqual(env.ledger.lastResolvedBookmark(for: folder), 2, "重做的那一份存下来了")
        XCTAssertEqual(env.ledger.lastResolvedBookmark(for: denied), 1)
        XCTAssertEqual(externalWorkspaces(store).map(\.bookmarkNeedsReauth), [false, false])
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// App 自己文稿目录里的文件夹不挂成外部文件夹：回到它所在的本地工作区，开头那一次访问结束，不存书签。
    func testFolderInsideTheAppDocumentsIsNotMounted() async throws {
        let env = try makeFolderEnvironment()
        let inner = env.documents.appending(path: "项目/深层", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        var store: WorkspaceStore? = makeStore(env)

        let matched = try await XCTUnwrap(store).mountExternalFolder(url: inner)
        XCTAssertEqual(matched.path, "项目")
        XCTAssertFalse(matched.isExternalBookmark)
        XCTAssertEqual(externalWorkspaces(store).count, 0)
        XCTAssertEqual(env.ledger.activeFolders, [:])
        XCTAssertEqual(env.ledger.bookmarksMade(for: inner), 0)

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).count, 0)
        XCTAssertEqual(env.ledger.violations, [])
    }

    // MARK: - 3E-4 改的：挂载时列表等扫描完再换

    /// 重新授权时选中了另一个已经挂着的目录：挂载表马上改好，工作区列表等扫描完才换。
    /// 这中间被并掉的那一行还在列表里，仍然是等重新授权的样子（没有地址、不占安全作用域），不是一行带着失效权限的文件夹。
    /// 改之前列表在挂载表改完的同一步里就换了，这一条不过。
    func testWorkspaceBeingMergedAwayStaysAsANeedsReauthRowUntilTheScanLands() async throws {
        let env = try makeFolderEnvironment()
        let lost = try makeFolder(in: env, "外面/资料", files: ["旧.md"])
        let kept = try makeFolder(in: env, "外面/笔记", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let lostRecord = try await XCTUnwrap(store).mountExternalFolder(url: lost)
        let keptRecord = try await XCTUnwrap(store).mountExternalFolder(url: kept)
        env.ledger.revokeBookmarks(for: lost)
        try await relaunch(&store, env)
        let live = try XCTUnwrap(store)

        let merging = Task { try await live.mountExternalFolder(url: kept, replacingWorkspaceID: lostRecord.id) }
        // 让挂载跑到它等扫描的地方：书签续上了就是挂载表已经改好（改表的那一段中间不让出主线程），扫描还在后台
        for _ in 0..<2000 where env.ledger.bookmarksMade(for: kept) < 2 { await Task.yield() }
        XCTAssertEqual(env.ledger.bookmarksMade(for: kept), 2, "书签已经续上了")
        XCTAssertEqual(externalWorkspaces(live).map(\.id), [lostRecord.id, keptRecord.id], "列表还是原来那一份")
        let stillListed = try XCTUnwrap(live.workspace(at: lostRecord.path))
        XCTAssertTrue(stillListed.bookmarkNeedsReauth)
        XCTAssertNil(stillListed.rootURL)
        XCTAssertEqual(env.ledger.activeCount(lost), 0)
        XCTAssertEqual(env.ledger.activeCount(kept), 2, "挂载表占着一次，挂载函数开头的那一次要到它返回才结束")

        let merged = try await merging.value
        XCTAssertEqual(merged.id, keptRecord.id)
        XCTAssertEqual(externalWorkspaces(live).map(\.id), [keptRecord.id])
        XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    // MARK: - 3E-6 补：挂整个「我的iPhone」时那一行的名字（作者 2026-12-17 早上定）

    /// 用「打开文件夹…」挂整个「我的iPhone」（磁盘上的目录名是「File Provider Storage」）：那一行叫「我的iPhone」，
    /// iPad 上叫「我的iPad」，和文件面板这一节的标题一样（原来叫「本地文件」）；路径写成「External://我的iPhone/…」。
    /// 同一个目录再挂一次还是这一行；另一个本来就叫「我的iPhone」的文件夹照列表的去重规则叫「我的iPhone 2」。退出 App 再打开，名字不变。
    func testMountingTheWholeOnMyDeviceIsNamedAfterTheDevice() async throws {
        for device in ["iPhone", "iPad"] {
            let env = try makeFolderEnvironment()
            let root = try makeFolder(in: env, "AppGroup/File Provider Storage", files: ["稿.md"])
            let namesake = try makeFolder(in: env, "外面/我的\(device)", files: ["别的.md"])
            var store: WorkspaceStore? = makeStore(env, localDeviceName: device)
            let title = WorkspaceSection.external.sectionTitle(localDeviceName: device)
            XCTAssertEqual(title, "我的\(device)")

            let mounted = try await XCTUnwrap(store).mountExternalFolder(url: root)
            XCTAssertEqual(mounted.path, externalName(title), device)
            XCTAssertEqual(mounted.displayName, title, device)
            XCTAssertEqual(store?.isFile("\(mounted.path)/稿.md"), true)
            XCTAssertEqual(mounted.path.appending("稿.md").address, "External://\(title)/稿.md")
            XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)
            XCTAssertEqual(env.ledger.activeFolders, ["File Provider Storage": 1])

            let again = try await XCTUnwrap(store).mountExternalFolder(url: root)
            XCTAssertEqual(again.id, mounted.id)
            XCTAssertEqual(again.path, mounted.path)
            XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)

            let other = try await XCTUnwrap(store).mountExternalFolder(url: namesake)
            XCTAssertEqual(other.path, externalName("\(title) 2"), device)
            XCTAssertEqual(store?.isFile("\(other.path)/别的.md"), true)
            XCTAssertEqual(externalWorkspaces(store).map(\.path), [externalName(title), externalName("\(title) 2")])
            XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)

            try await relaunch(&store, env)
            XCTAssertEqual(externalWorkspaces(store).map(\.id), [mounted.id, other.id])
            XCTAssertEqual(externalWorkspaces(store).map(\.path), [externalName(title), externalName("\(title) 2")])
            XCTAssertEqual(try savedDisplayNames(env), [title, title], "存下来的是去重之前的名字")
            XCTAssertEqual(env.ledger.violations, [])
        }
    }

    /// 磁盘上名字带冒号的文件夹，系统的显示名写成斜杠：列表里照磁盘上的写，路径不断成两截，里面的文稿打得开，重开以后还是。
    /// 早先挂上的，存着的名字里是斜杠、跟着的名字是旧写法，也一样，还是原来那一行。
    func testFolderNamesWithColons() async throws {
        let env = try makeFolderEnvironment()
        let root = try makeFolder(in: env, "外面/10:30 资料", files: ["12:30.md"]), path = externalName("10:30 资料")
        XCTAssertEqual(try root.resourceValues(forKeys: [.localizedNameKey]).localizedName, "10/30 资料")
        var store: WorkspaceStore? = makeStore(env)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: root)
        XCTAssertEqual(mounted.path, path)
        XCTAssertEqual(store?.isFile(path.appending("12:30.md")), true)
        XCTAssertEqual(try savedDisplayNames(env), ["10:30 资料"])
        for (saved, followed) in [("10:30 资料", path.address), ("10/30 资料", "External:10/30 资料")] {
            try setSavedDisplayName(env, of: mounted.id, to: saved)
            env.defaults.set([mounted.id.uuidString: followed], forKey: "mdmde_followedExternalNames_v1")
            try await relaunch(&store, env)
            XCTAssertEqual(externalWorkspaces(store).map(\.path), [path], saved)
            XCTAssertEqual(externalWorkspaces(store).map(\.id), [mounted.id], saved)
            XCTAssertEqual(store?.isFile(path.appending("12:30.md")), true, saved)
            XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0, saved)
        }
    }

    /// 旧版挂整个「我的iPhone」时存成「本地文件」的那一行，名字照旧：退出 App 再打开、挂别的文件夹、
    /// 重新扫描、书签失效等重新授权，都还叫「本地文件」，ID 和里面的文稿不变。名字存在挂载表里，是路径 `External://本地文件/…`
    /// 的第一级，标签页、收藏、最近打开都记着它，取法改了不跟着改名。（钉的是原来就有的行为，旧实现上也通过。）
    func testRowSavedAsLocalFilesKeepsItsName() async throws {
        let env = try makeFolderEnvironment()
        let root = try makeFolder(in: env, "AppGroup/File Provider Storage", files: ["稿.md"])
        let other = try makeFolder(in: env, "外面/资料", files: ["别的.md"])
        var store: WorkspaceStore? = makeStore(env)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: root)
        try setSavedDisplayName(env, of: mounted.id, to: "本地文件")
        let legacy = externalName("本地文件")

        try await relaunch(&store, env)
        let restored = try XCTUnwrap(store?.workspace(at: legacy))
        XCTAssertEqual(restored.id, mounted.id)
        XCTAssertFalse(restored.bookmarkNeedsReauth)
        XCTAssertEqual(store?.isFile("\(legacy)/稿.md"), true)
        XCTAssertEqual(legacy.appending("稿.md").address, "External://本地文件/稿.md")

        // 挂别的文件夹：名字照存下来的
        let otherRecord = try await XCTUnwrap(store).mountExternalFolder(url: other)
        XCTAssertEqual(externalWorkspaces(store).map(\.path), [legacy, otherRecord.path])
        XCTAssertEqual(store?.consumeExternalNameChanges().renamed.count, 0)
        await store?.rescanAllWorkspacesAsync()
        XCTAssertEqual(externalWorkspaces(store).map(\.path), [legacy, otherRecord.path])
        XCTAssertEqual(store?.isFile("\(legacy)/稿.md"), true)
        XCTAssertEqual(try savedDisplayNames(env), ["本地文件", "资料"])

        // 书签失效、等重新授权：还叫「本地文件」
        env.ledger.revokeBookmarks(for: root)
        try await relaunch(&store, env)
        let waiting = try XCTUnwrap(store?.workspace(at: legacy))
        XCTAssertEqual(waiting.id, mounted.id)
        XCTAssertTrue(waiting.bookmarkNeedsReauth)
        XCTAssertEqual(externalWorkspaces(store).map(\.path), [legacy, otherRecord.path])
        XCTAssertEqual(try savedDisplayNames(env), ["本地文件", "资料"])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 旧版的「本地文件」那一行改叫「我的iPhone」的三条路：对着它再用「打开文件夹…」选一次「我的iPhone」（重复挂）、
    /// 它等重新授权时替它选「我的iPhone」，都还是这一个工作区，名字照现在的取法改叫「我的iPhone」，和文件夹在外面改了名
    /// 再选一次一样报给上层（标签页、收藏跟着改，见下一条）；移除以后重新打开，是一个新的工作区，叫「我的iPhone」。
    /// 旧实现上三条路都还叫「本地文件」。
    func testPickingTheWholeOnMyDeviceAgainTakesTheNewName() async throws {
        let env = try makeFolderEnvironment()
        let root = try makeFolder(in: env, "AppGroup/File Provider Storage", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: root)
        let legacy = externalName("本地文件")
        let renamed = externalName("我的iPhone")

        // 重复挂
        try setSavedDisplayName(env, of: mounted.id, to: "本地文件")
        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.path), [legacy])
        let again = try await XCTUnwrap(store).mountExternalFolder(url: root)
        XCTAssertEqual(again.id, mounted.id)
        XCTAssertEqual(again.path, renamed)
        XCTAssertEqual(store?.isFile("\(renamed)/稿.md"), true)
        var shifted = try XCTUnwrap(store).consumeExternalNameChanges().renamed
        XCTAssertEqual(shifted.map(\.old), [legacy])
        XCTAssertEqual(shifted.map(\.new), [renamed])
        XCTAssertEqual(try savedDisplayNames(env), ["我的iPhone"])

        // 等重新授权时替它选
        try setSavedDisplayName(env, of: mounted.id, to: "本地文件")
        env.ledger.revokeBookmarks(for: root)
        try await relaunch(&store, env)
        XCTAssertEqual(store?.workspace(at: legacy)?.bookmarkNeedsReauth, true)
        let fixed = try await XCTUnwrap(store).mountExternalFolder(url: root, replacingWorkspaceID: mounted.id)
        XCTAssertEqual(fixed.id, mounted.id)
        XCTAssertEqual(fixed.path, renamed)
        XCTAssertFalse(fixed.bookmarkNeedsReauth)
        shifted = try XCTUnwrap(store).consumeExternalNameChanges().renamed
        XCTAssertEqual(shifted.map(\.old), [legacy])
        XCTAssertEqual(shifted.map(\.new), [renamed])

        // 移除以后重新打开
        try setSavedDisplayName(env, of: mounted.id, to: "本地文件")
        try await relaunch(&store, env)
        let removed = try await XCTUnwrap(store).unmountExternalWorkspace(at: legacy)
        XCTAssertTrue(removed)
        let remounted = try await XCTUnwrap(store).mountExternalFolder(url: root)
        XCTAssertNotEqual(remounted.id, mounted.id)
        XCTAssertEqual(remounted.path, renamed)
        XCTAssertEqual(externalWorkspaces(store).map(\.path), [renamed])
        XCTAssertEqual(env.ledger.activeFolders, ["File Provider Storage": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 上一条的重复挂从窗口走（「打开文件夹…」都走 `WindowModel.mountFolder`）：开着的标签页、收藏跟着从「本地文件」
    /// 改到「我的iPhone」上，不弹提示。
    func testWindowCarriesTabsAndFavoritesWhenTheOldRowTakesTheNewName() async throws {
        let env = try makeFolderEnvironment()
        let root = try makeFolder(in: env, "AppGroup/File Provider Storage", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: root)
        try setSavedDisplayName(env, of: mounted.id, to: "本地文件")
        try await relaunch(&store, env)
        let live = try XCTUnwrap(store)
        let oldDoc: WorkspacePath = "\(externalName("本地文件"))/稿.md"
        let newDoc: WorkspacePath = "\(externalName("我的iPhone"))/稿.md"
        let win = WindowModel(shared: SharedAppStore(store: live, defaults: env.defaults), isPrimaryWindow: false)
        win.openFile(oldDoc)
        win.toggleFavorite(oldDoc)
        XCTAssertEqual(win.currentDocument, oldDoc)
        XCTAssertEqual(win.favorites, [oldDoc])

        win.mountFolder(url: root, replacingWorkspaceID: nil)
        try await waitUntil { win.currentDocument == newDoc }
        XCTAssertEqual(win.favorites, [newDoc])
        XCTAssertEqual(externalWorkspaces(live).map(\.id), [mounted.id])
        XCTAssertTrue(live.isFile(newDoc))
        XCTAssertNil(win.pendingErrorAlert)
        XCTAssertEqual(env.ledger.violations, [])
    }

    // MARK: - 重构 G3：挂载、卸载只动目标那一行

    /// 「笔记」里正开着一篇没存的文稿。挂别的、重复挂别的、替别的重新授权、卸掉别的，它的访问都没有断过，也没有重新开始；
    /// 它的书签中途失效也不碰它。文稿照常存得进去。
    func testChangingOneFolderLeavesTheOthersAccessAlone() async throws {
        let env = try makeFolderEnvironment()
        let note = try makeFolder(in: env, "外面/笔记", files: ["稿.md"])
        let first = try makeFolder(in: env, "外面/资料", files: ["别的.md"])
        let second = try makeFolder(in: env, "外面/别处", files: ["别的.md"])
        let store = makeStore(env)
        let noteRecord = try await store.mountExternalFolder(url: note)
        let win = WindowModel(shared: SharedAppStore(store: store, defaults: env.defaults), isPrimaryWindow: false)
        win.openFile("\(noteRecord.path)/稿.md")
        let session = try XCTUnwrap(win.documentSession(for: "\(noteRecord.path)/稿.md"))
        try await waitUntil { session.isLoaded }
        session.applyExternalBatchReplacement("还没存的字")
        let starts = env.ledger.startCount(note)
        let interruptions = env.ledger.interruptionCount(note)
        func check(_ step: String, line: UInt = #line) {
            XCTAssertEqual(env.ledger.startCount(note), starts, "\(step)：重新开始了访问", line: line)
            XCTAssertEqual(env.ledger.interruptionCount(note), interruptions, "\(step)：访问断过", line: line)
            XCTAssertEqual(store.workspace(at: noteRecord.path)?.bookmarkNeedsReauth, false, step, line: line)
            XCTAssertTrue(store.isFile("\(noteRecord.path)/稿.md"), step, line: line)
        }

        let record = try await store.mountExternalFolder(url: first)
        check("挂别的")
        _ = try await store.mountExternalFolder(url: first)
        check("重复挂别的")
        env.ledger.revokeBookmarks(for: note)
        let moved = try await store.mountExternalFolder(url: second, replacingWorkspaceID: record.id)
        XCTAssertEqual(moved.id, record.id)
        XCTAssertEqual(env.ledger.activeCount(first), 0, "换掉的地址不再占着")
        check("替别的重新授权")
        env.ledger.failBookmarkCreation(for: first)
        do {
            _ = try await store.mountExternalFolder(url: first)
            XCTFail("做不出书签不该挂上")
        } catch is ExternalFolderNotRememberableError {}
        check("别的没挂上")
        let removed = await store.unmountExternalWorkspace(at: moved.path)
        XCTAssertTrue(removed)
        check("卸掉别的")

        let isSaved = await session.flushSaveIfNeeded()
        XCTAssertTrue(isSaved)
        XCTAssertEqual(try String(contentsOf: note.appending(path: "稿.md"), encoding: .utf8), "还没存的字\n")
        XCTAssertEqual(env.ledger.activeFolders, ["笔记": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 已经挂着的文件夹在外面改了名，记着的还是旧地址。再选它一次：认得出是同一个，ID 不变、名字跟上，不挂第二份。
    func testFolderRenamedOutsideIsRecognisedWhenPickedAgain() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        let renamed = folder.deletingLastPathComponent().appending(path: "资料新", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: renamed)

        let again = try await XCTUnwrap(store).mountExternalFolder(url: renamed)
        XCTAssertEqual(again.id, mounted.id)
        XCTAssertEqual(again.path, externalName("资料新"))
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [mounted.id], "不挂第二份")
        XCTAssertEqual(store?.isFile("\(again.path)/稿.md"), true)
        let shifted = try XCTUnwrap(store).consumeExternalNameChanges().renamed
        XCTAssertEqual(shifted.map(\.old), [mounted.path])
        XCTAssertEqual(shifted.map(\.new), [again.path])
        XCTAssertEqual(env.ledger.activeFolders, ["资料新": 1], "旧地址不再占着")

        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [mounted.id])
        XCTAssertEqual(externalWorkspaces(store).map(\.bookmarkNeedsReauth), [false])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 启动时没解析出来、等重新授权的那一行（外接盘没插好），后来又找得到了：用「打开文件夹…」选它，接回原来那一行。
    func testWaitingFolderThatIsBackIsReusedWhenPickedAgain() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(in: env, "外面/资料", files: ["稿.md"])
        var store: WorkspaceStore? = makeStore(env)
        let mounted = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        env.ledger.failBookmarkResolution(for: folder)
        try await relaunch(&store, env)
        XCTAssertEqual(externalWorkspaces(store).map(\.bookmarkNeedsReauth), [true])
        env.ledger.failBookmarkResolution(for: folder, false)
        let again = try await XCTUnwrap(store).mountExternalFolder(url: folder)
        XCTAssertEqual(again.id, mounted.id)
        XCTAssertEqual(externalWorkspaces(store).map(\.id), [mounted.id])
        XCTAssertEqual(store?.isFile("\(again.path)/稿.md"), true)
        XCTAssertEqual(env.ledger.activeFolders, ["资料": 1])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 随机地挂、卸、替某一行重新授权、收回书签、让书签做不出来、在外面改名、退出再打开，每一步都和一份只记道理的模型对：
    /// 有哪几行、各是什么状态；占着的访问正好是能用的那几行各一次；没被操作的行，访问没有断过也没有重新开始。
    /// 出错时按提示里的种子重放：`TEST_RUNNER_MDMDE_MOUNT_SEED`、`TEST_RUNNER_MDMDE_MOUNT_SEQUENCES`。
    func testRandomMountSequences() async throws {
        let variables = ProcessInfo.processInfo.environment
        let firstSeed = variables["MDMDE_MOUNT_SEED"].flatMap(UInt64.init) ?? 1
        let count = variables["MDMDE_MOUNT_SEQUENCES"].flatMap(UInt64.init) ?? 1000
        for seed in firstSeed..<(firstSeed + count) {
            let env = try makeFolderEnvironment()
            let run = try MountRun(seed: seed, root: env.root, defaults: env.defaults, ledger: env.ledger)
            let problem = try await run.play(steps: 14)
            try? FileManager.default.removeItem(at: env.root)
            if let problem {
                return XCTFail("种子 \(seed)：\(problem)\n\(run.log.joined(separator: "\n"))")
            }
        }
    }

    // MARK: - 辅助

    /// 本机默认当 iPhone（不随跑测试的模拟器是 iPhone 还是 iPad 变）。
    private func makeStore(_ env: FolderEnvironment, localDeviceName: String = "iPhone") -> WorkspaceStore {
        WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.documents,
            localDeviceName: localDeviceName,
            trashItem: { try FileManager.default.removeItem(at: $0) },
            securityScope: env.ledger.system
        )
    }

    /// 退出 App 再打开：原来的存储对象释放（占着的安全作用域都要放掉），用同一份偏好和同一个账本再建一个。
    private func relaunch(
        _ store: inout WorkspaceStore?, _ env: FolderEnvironment, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        store = nil
        try await waitUntil("存储对象释放以后放开安全作用域", file: file, line: line) { env.ledger.activeFolders.isEmpty }
        store = makeStore(env)
        // 外部文件夹先照上次的名字列着，在后台打开、扫描
        await store?.rescanAllWorkspacesAsync()
    }

    /// 文稿目录以外的一个文件夹，当作「文件」App 里别处的文件夹。
    private func makeFolder(in env: FolderEnvironment, _ path: String, files: [String]) throws -> URL {
        let folder = env.root.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in files {
            try Data("# \(name)\n".utf8).write(to: folder.appending(path: name))
        }
        return folder
    }

    private func externalWorkspaces(_ store: WorkspaceStore?) -> [WorkspaceRecord] {
        store?.workspaces.filter(\.isExternalBookmark) ?? []
    }

    /// 挂载表存进偏好的书签（原样的数据，比较前后变没变）。键和存法见 ExternalFolderMounts.swift。
    private func savedBookmarks(_ env: FolderEnvironment) -> Data? {
        env.defaults.data(forKey: "mdmde_mountedFolderBookmarks_v1")
    }

    /// 存进偏好的书签各是哪个工作区的，按存的先后。
    private func savedBookmarkIDs(_ env: FolderEnvironment) throws -> [UUID] {
        guard let data = savedBookmarks(env) else { return [] }
        let entries = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try entries.map { try XCTUnwrap(($0["id"] as? String).flatMap(UUID.init(uuidString:))) }
    }

    /// 存进偏好的各个文件夹的名字（去重之前的），按存的先后。
    private func savedDisplayNames(_ env: FolderEnvironment) throws -> [String] {
        guard let data = savedBookmarks(env) else { return [] }
        let entries = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try entries.map { try XCTUnwrap($0["displayName"] as? String) }
    }

    /// 把存进偏好的这个文件夹的名字改掉，当作旧版存下来的（旧版挂整个「我的iPhone」存的是「本地文件」）。
    /// 存储对象手里还有一份，改完要接着退出 App 再打开才读得到。
    private func setSavedDisplayName(_ env: FolderEnvironment, of id: UUID, to name: String) throws {
        let data = try XCTUnwrap(savedBookmarks(env))
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let idx = try XCTUnwrap(entries.firstIndex { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == id })
        entries[idx]["displayName"] = name
        let encoded = try JSONSerialization.data(withJSONObject: entries)
        env.defaults.set(encoded, forKey: "mdmde_mountedFolderBookmarks_v1")
    }

    private func externalName(_ folderName: String) -> WorkspacePath {
        WorkspacePath(.external, [folderName])
    }
}

private extension URL {
    func isSameFile(as other: URL) -> Bool {
        WorkspaceStore.sameFile(self, other)
    }
}

/// 一次随机序列：真的挂载表、真的文件夹、记账的系统调用，加一份模型。每一步以后各行都重新打开一遍，和 App 里一样。
@MainActor
private final class MountRun {
    private struct Folder {
        var url: URL
        /// 用过的地址：书签按做的时候的地址记账，收回时要都收回。
        var pastURLs: [URL]
        var canBookmark = true
    }

    private struct Row: Equatable {
        let id: UUID
        var folder: Int
        /// 开着的地址；等重新授权的没有。
        var url: URL?
        var name: String
        var isBookmarkValid: Bool
    }

    private(set) var log: [String] = []
    private var random: SplitMix
    private let defaults: UserDefaults
    private let ledger: FolderAccessLedger
    private var folders: [Folder] = []
    private var rows: [Row] = []
    private var mounts: ExternalFolderMounts
    /// 各行最近一次打开的结果。
    private var opened: [UUID: URL] = [:]
    private var renames = 0

    init(seed: UInt64, root: URL, defaults: UserDefaults, ledger: FolderAccessLedger) throws {
        random = SplitMix(state: seed)
        self.defaults = defaults
        self.ledger = ledger
        for index in 0..<4 {
            let url = root.appending(path: "外面/夹\(index)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            folders.append(Folder(url: url, pastURLs: [url]))
        }
        mounts = ExternalFolderMounts(defaults: defaults, system: ledger.system, localDeviceName: "iPhone")
    }

    /// 返回第一处对不上的地方。
    func play(steps: Int) async throws -> String? {
        for _ in 0..<steps {
            let before = rows.compactMap { row in row.url.map { (row.id, $0, ledger.startCount($0), ledger.interruptionCount($0)) } }
            var touched = try await step()
            touched.formUnion(await openAll())
            if let problem = mismatch() { return problem }
            for (id, url, starts, interruptions) in before where !touched.contains(id) {
                if ledger.startCount(url) != starts || ledger.interruptionCount(url) != interruptions {
                    return "没被操作的“\(url.lastPathComponent)”，访问断过或者重新开始了"
                }
            }
        }
        return nil
    }

    /// 各行都重新打开一遍。地址上没有东西了的、等重新授权的，书签还行就接到现在的地址，不行的原样留着。
    private func openAll() async -> Set<UUID> {
        for row in mounts.rows {
            guard let request = mounts.openRequest(for: row.id) else { continue }
            let result = ExternalFolderMounts.open(request, system: ledger.system)
            for gone in mounts.adopt(result, for: row.id) { opened[gone] = nil }
            opened[row.id] = result.folder?.url
            await Task.yield()
        }
        var touched: Set<UUID> = []
        for index in rows.indices where rows[index].isBookmarkValid && rows[index].url != folders[rows[index].folder].url {
            rows[index].url = folders[rows[index].folder].url
            touched.insert(rows[index].id)
        }
        return touched
    }

    /// 做一步，返回这一步动到的行。
    private func step() async throws -> Set<UUID> {
        let folder = Int(random.next() % UInt64(folders.count))
        let row = rows.isEmpty ? nil : rows[Int(random.next() % UInt64(rows.count))]
        switch random.next() % 12 {
        case 0..<4:
            return try await mount(folder, replacing: nil)
        case 4, 5:
            return try await mount(folder, replacing: row?.id)
        case 6, 7:
            guard let row else { return [] }
            log.append("卸 \(row.name)")
            mounts.unmount([row.id])
            opened[row.id] = nil
            rows.removeAll { $0.id == row.id }
            return [row.id]
        case 8:
            log.append("收回书签 \(folders[folder].url.lastPathComponent)")
            for url in folders[folder].pastURLs { ledger.revokeBookmarks(for: url) }
            for index in rows.indices where rows[index].folder == folder { rows[index].isBookmarkValid = false }
            return []
        case 9:
            folders[folder].canBookmark.toggle()
            log.append("\(folders[folder].url.lastPathComponent)做得出书签：\(folders[folder].canBookmark)")
            ledger.failBookmarkCreation(for: folders[folder].url, !folders[folder].canBookmark)
            return []
        case 10:
            renames += 1
            let old = folders[folder].url
            let new = old.deletingLastPathComponent().appending(path: "夹\(folder)改\(renames)", directoryHint: .isDirectory)
            log.append("外面改名 \(old.lastPathComponent)→\(new.lastPathComponent)")
            try FileManager.default.moveItem(at: old, to: new)
            folders[folder].url = new
            folders[folder].pastURLs.append(new)
            ledger.failBookmarkCreation(for: new, !folders[folder].canBookmark)
            return []
        default:
            log.append("退出再打开")
            mounts = ExternalFolderMounts(defaults: defaults, system: ledger.system, localDeviceName: "iPhone")
            opened = [:]
            if !ledger.activeFolders.isEmpty { log.append("退出后还占着 \(ledger.activeFolders)") }
            for index in rows.indices {
                rows[index].url = rows[index].isBookmarkValid ? folders[rows[index].folder].url : nil
            }
            return Set(rows.map(\.id))
        }
    }

    private func mount(_ folder: Int, replacing: UUID?) async throws -> Set<UUID> {
        let url = folders[folder].url
        log.append("挂 \(url.lastPathComponent)，替 \(rows.first { $0.id == replacing }?.name ?? "无")")
        // 打开过的认得出是哪一个，改了名、书签失效了也认得；没打开的认书签
        let others = rows.filter { $0.id != replacing && $0.folder == folder }
        let known = others.first { $0.url != nil } ?? others.first { $0.isBookmarkValid }
        // 同一个文件夹的行，看的时候各访问过一次
        let sameFolder = rows.filter { $0.folder == folder }.map(\.id)
        let result: Result<UUID, any Error>
        do {
            let access = mounts.beginAccess(to: url)
            defer { withExtendedLifetime(access) {} }
            let pick = await mounts.inspect(url, access: access, replacing: replacing)
            result = Result { try mounts.mount(pick, replacing: replacing) }
        }
        guard folders[folder].canBookmark else {
            guard case .failure(let error) = result, error is ExternalFolderNotRememberableError else {
                log.append("该报记不住位置，实际 \(result)")
                rows.removeAll()
                return []
            }
            return Set(sameFolder)
        }
        let id = try result.get()
        let target = known?.id ?? rows.first { $0.id == replacing }?.id
        if let target, target != id { log.append("该落在 \(target)，实际 \(id)") }
        if known != nil { rows.removeAll { $0.id == replacing } }
        let row = Row(id: target ?? id, folder: folder, url: url, name: url.lastPathComponent, isBookmarkValid: true)
        if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index] = row } else { rows.append(row) }
        return Set(sameFolder + [id] + (replacing.map { [$0] } ?? []))
    }

    private func mismatch() -> String? {
        let saved = mounts.rows
        if saved.map(\.id) != rows.map(\.id) { return "有哪几行对不上：\(saved.map(\.displayName))，该是 \(rows.map(\.name))" }
        for (record, row) in zip(saved, rows) {
            if record.displayName != row.name { return "名字“\(record.displayName)”，该是“\(row.name)”" }
            if opened[row.id]?.resolvingSymlinksInPath().path != row.url?.resolvingSymlinksInPath().path {
                return "“\(row.name)”的地址不对：\(opened[row.id]?.path ?? "无")，该是 \(row.url?.path ?? "无")"
            }
        }
        // 每一步都在函数返回以后核对，挂载开头的那一次访问已经结束
        var expected: [String: Int] = [:]
        for row in rows { if let url = row.url { expected[url.lastPathComponent, default: 0] += 1 } }
        if ledger.activeFolders != expected { return "占着的访问 \(ledger.activeFolders)，该是 \(expected)" }
        return ledger.violations.first
    }
}
