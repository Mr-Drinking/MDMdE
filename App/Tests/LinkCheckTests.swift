// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Synchronization
import XCTest
@testable import MDMdE

/// 断链检查、反向链接接上真的磁盘、索引和会话以后。判断的规则在包里测（`MarkdownCoreTests/LinkCheckTests`），
/// 这里看的是：该看的字和文件都看到了，不知道的不说成没有，知道了以后照常报得出。
@MainActor
final class LinkCheckTests: XCTestCase {
    private typealias Reason = LinkCheck.BrokenLink.Reason

    // MARK: - 断链

    /// 没存盘的字也算：刚写的断链报得出，指向别的文稿里刚写的标题不报。改好了就没有了。
    func testUsesTextThatIsNotSavedYet() async throws {
        let env = try makeFolderEnvironment()
        try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "# 稿\n[好](乙.md)[坏](没有.md)\n", "乙.md": "# 乙\n"])
        let app = makeApp(env)
        let session = try await loadedSession("斟酌笔记/稿.md", in: app.window), other = try await loadedSession("斟酌笔记/乙.md", in: app.window)
        appendTextWithoutKeyboard("[新标题](乙.md#新写的) [本篇](#稿) [没写](乙.md#没写的) [大小写](稿.MD) [文件夹](./)", to: session, in: app.window)
        appendTextWithoutKeyboard("\n## 新写的\n", to: other, in: app.window)
        let report = try await report(for: session, in: app)
        XCTAssertEqual(reasons(report), [
            "没有.md": .noFile, "乙.md#没写的": .noAnchor("没写的"), "稿.MD": .wrongCase(actual: "斟酌笔记/稿.md"),
        ])
        XCTAssertEqual(report.unchecked, 0)
        XCTAssertTrue(session.hasUnsavedChanges && other.hasUnsavedChanges, "用的是编辑器里的字，不逼着它们先存盘")
        try Data("# 有了\n".utf8).write(to: env.documents.appending(path: "斟酌笔记/没有.md"))
        appendTextWithoutKeyboard("\n## 没写的\n", to: other, in: app.window)
        let fixed = try await self.report(for: session, in: app)
        XCTAssertEqual(Array(reasons(fixed).keys), ["稿.MD"])
    }

    /// 扫描故意不收的，磁盘上有就是好的；真没有的照样报。
    func testFilesTheIndexLeavesOutAreFound() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "[隐藏](.github/a.md)[链接](链/b.md)[包](c.rtfd/TXT.rtf)![图](刚存的.png)[收件箱](Inbox/没有.md)\n"])
        try makeFolder(env, "Documents/斟酌笔记/.github", ["a.md": ""])
        try makeFolder(env, "Documents/斟酌笔记/c.rtfd", ["TXT.rtf": ""])
        let elsewhere = try makeFolder(env, "Documents/别处", ["b.md": ""])
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "链"), withDestinationURL: elsewhere)
        let app = makeApp(env)
        let session = try await loadedSession("斟酌笔记/稿.md", in: app.window)
        try Data().write(to: folder.appending(path: "刚存的.png"))
        for path in ["斟酌笔记/.github/a.md", "斟酌笔记/链/b.md", "斟酌笔记/c.rtfd/TXT.rtf", "斟酌笔记/刚存的.png"] as [WorkspacePath] {
            XCTAssertFalse(app.store.isFile(path), "\(path.address)进了索引，这一条就没测到")
        }
        let before = try await report(for: session, in: app)
        XCTAssertEqual(reasons(before), ["Inbox/没有.md": .noFile])
        XCTAssertEqual(before.unchecked, 0)
        // 不在索引里的不去读，里面有没有这个标题不知道，要数出来
        appendTextWithoutKeyboard("[标题](.github/a.md#没有)[页首](.github/a.md#top)", to: session, in: app.window)
        let headings = try await report(for: session, in: app)
        XCTAssertEqual(reasons(headings), ["Inbox/没有.md": .noFile])
        XCTAssertEqual(headings.unchecked, 1)
        for path in [".github/a.md", "链", "c.rtfd", "刚存的.png"] { try FileManager.default.removeItem(at: folder.appending(path: path)) }
        let after = try await report(for: session, in: app)
        XCTAssertEqual(reasons(after).count, 7)
    }

    /// 列不出的文件夹里有没有，不知道；列得出了就知道了。别的文件夹照常报。
    func testUnreadableFolderIsUnknown() async throws {
        let env = try makeFolderEnvironment()
        try makeFolder(env, "资料", ["稿.md": "[里面](锁着/没有.md)[外面](没有.md)\n"])
        let locked = try makeFolder(env, "资料/锁着", ["有.md": ""])
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: locked.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let app = makeApp(env)
        try await pick(env.root.appending(path: "资料", directoryHint: .isDirectory), in: app.window)
        let session = try await loadedSession("External://资料/稿.md", in: app.window)
        let before = try await report(for: session, in: app)
        XCTAssertEqual(reasons(before), ["没有.md": .noFile])
        XCTAssertEqual(before.unchecked, 1)
        // 索引以为齐了、磁盘上却进不去的，也不能说没有
        let root = env.root.appending(path: "资料", directoryHint: .isDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
        XCTAssertEqual(WorkspaceStore.presence(ofExactCasePath: ["锁着", "没有.md"], under: root), .unknown)
        XCTAssertEqual(WorkspaceStore.presence(ofExactCasePath: ["没有.md"], under: root), .absent)
        XCTAssertEqual(WorkspaceStore.presence(ofExactCasePath: ["稿.MD"], under: root), .absent)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        await app.store.rescanAllWorkspacesAsync()
        let after = try await report(for: session, in: app)
        XCTAssertEqual(reasons(after), ["没有.md": .noFile, "锁着/没有.md": .noFile])
        XCTAssertEqual(after.unchecked, 0)
    }

    /// 外接盘刚拔下，还没有重扫，索引看着是齐的：整个根目录都不在，不能说里面的文件没有。
    func testFolderThatJustWentAwayIsUnknown() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "资料", ["稿.md": "[坏](没有.md)\n"]), away = env.root.appending(path: "拔下的")
        let app = makeApp(env)
        try await pick(folder, in: app.window)
        let session = try await loadedSession("External://资料/稿.md", in: app.window)
        try FileManager.default.moveItem(at: folder, to: away)
        XCTAssertEqual(app.store.stage(ofPath: "External://资料/没有.md"), .complete, "索引已经知道了，这一条就没测到")
        let gone = try await report(for: session, in: app)
        XCTAssertEqual(reasons(gone), [:])
        XCTAssertEqual(gone.unchecked, 1)
        try FileManager.default.moveItem(at: away, to: folder)
        let back = try await report(for: session, in: app)
        XCTAssertEqual(reasons(back), ["没有.md": .noFile])
    }

    /// 开着的一篇在外面被改名移走了：旧页还停在原来的路径上，图片和旁边的文稿都跟着文件夹走了，照旧路径查到的全不算。
    func testPageLeftBehindHasNoReport() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "Documents/斟酌笔记/项目", ["稿.md": "[乙](乙.md)[坏](没有.md)\n", "乙.md": ""])
        let app = makeApp(env)
        let session = try await loadedSession("斟酌笔记/项目/稿.md", in: app.window)
        let before = try await report(for: session, in: app)
        XCTAssertEqual(reasons(before), ["没有.md": .noFile])
        // 查到一半移走的也不算
        app.shared.linkCheckLimit = .seconds(5)
        let release = await occupy(folder.appending(path: "乙.md"))
        appendTextWithoutKeyboard("[标题](乙.md#没有)", to: session, in: app.window)
        let checking = Task { await app.shared.linkReport(for: session) }
        try await Task.sleep(for: .milliseconds(200))
        let moved = folder.deletingLastPathComponent().appending(path: "项目二")
        try FileManager.default.moveItem(at: folder, to: moved)
        session.document.presentedItemDidMove(to: moved.appending(path: "稿.md"))
        try await waitUntil { session.isDetached }
        release.signal()
        let interrupted = await checking.value
        XCTAssertNil(interrupted)
        await app.store.rescanAllWorkspacesAsync()
        let after = await app.shared.linkReport(for: session)
        XCTAssertNil(after)
        let fresh = try await loadedSession("斟酌笔记/项目二/稿.md", in: app.window)
        let there = try await report(for: fresh, in: app)
        XCTAssertEqual(reasons(there)["没有.md"], .noFile, "新位置照常查")
        await session.discardAndCloseDocument()
    }

    /// 只在云端的：文件是有的，里面有什么标题不知道，也不去下载。下载下来就知道了。
    func testCloudOnlyTargetsAreNotOpened() async throws {
        let env = try makeFolderEnvironment(), gate = DownloadGate()
        let notes = try makeFolder(env, "Cloud/随笔", ["稿.md": "[云](云.md)[标题](云.md#没有)[坏](没有.md)\n"])
        try Data().write(to: notes.appending(path: ICloudPlaceholder.placeholderName(forRealFileName: "云.md")))
        let app = makeApp(env, cloud: env.root.appending(path: "Cloud", directoryHint: .isDirectory), gate: gate)
        let session = try await loadedSession("iCloud://随笔/稿.md", in: app.window)
        let before = try await report(for: session, in: app)
        XCTAssertEqual(reasons(before), ["没有.md": .noFile])
        XCTAssertEqual(before.unchecked, 1)
        var found = Backlinks.Report()
        await app.shared.findBacklinks(to: "iCloud://随笔/稿.md") { found = $0 }
        XCTAssertEqual(found, .init(unread: 1), "没下载的里面有没有，也不知道")
        XCTAssertEqual(gate.callCount, 0, "不触发下载")
        let download = Task { try await app.store.ensureDownloaded(path: "iCloud://随笔/云.md") }
        try await waitUntil { gate.callCount == 1 }
        gate.succeed(0)
        _ = try await download.value
        let known: [String: Reason] = ["没有.md": .noFile, "云.md#没有": .noAnchor("没有")]
        let after = try await report(for: session, in: app)
        XCTAssertEqual(reasons(after), known)
        // 云端又有更新：本机这份里没有的标题，新的那份里也许有
        let key = ICloudSyncService.normalizedPathKey(for: try XCTUnwrap(app.store.url(for: "iCloud://随笔/云.md")))
        app.store.applyMetadataAvailability([key: .init(syncStatus: .outdated, isMissingLocalContent: false, canRequestDownload: true)])
        let outdated = try await report(for: session, in: app)
        XCTAssertEqual(reasons(outdated), ["没有.md": .noFile])
        XCTAssertEqual(outdated.unchecked, 1)
        app.store.applyMetadataAvailability([key: .localCurrent])
        let current = try await report(for: session, in: app)
        XCTAssertEqual(reasons(current), known)
    }

    /// 没下载的文件包里面有什么不知道。下载下来就知道了。
    func testInsideACloudOnlyPackageIsUnknown() async throws {
        let env = try makeFolderEnvironment()
        let notes = try makeFolder(env, "Cloud/随笔", ["稿.md": "[有](包.rtfd/TXT.rtf)[没有](包.rtfd/没有.rtf)[包](包.rtfd)\n"])
        let placeholder = notes.appending(path: ICloudPlaceholder.placeholderName(forRealFileName: "包.rtfd"))
        try Data().write(to: placeholder)
        let app = makeApp(env, cloud: env.root.appending(path: "Cloud", directoryHint: .isDirectory))
        let session = try await loadedSession("iCloud://随笔/稿.md", in: app.window)
        XCTAssertTrue(app.store.isCloudOnlyFile("iCloud://随笔/包.rtfd"))
        let before = try await report(for: session, in: app)
        XCTAssertEqual(reasons(before), [:])
        XCTAssertEqual(before.unchecked, 2)
        try FileManager.default.removeItem(at: placeholder)
        try makeFolder(env, "Cloud/随笔/包.rtfd", ["TXT.rtf": ""])
        await app.store.rescanAllWorkspacesAsync()
        let after = try await report(for: session, in: app)
        XCTAssertEqual(reasons(after), ["包.rtfd/没有.rtf": .noFile])
        XCTAssertEqual(after.unchecked, 0)
    }

    /// 账号刚退出、换掉，通知还没到：容器里已经空了，或者是别人的。索引看着还是齐的，不能说原来的文件没有。
    func testAccountThatJustChangedIsUnknown() async throws {
        let env = try makeFolderEnvironment(), ours = Data("甲".utf8)
        try makeFolder(env, "Cloud/随笔", ["稿.md": "[坏](没有.md)\n"])
        let app = makeApp(env, cloud: env.root.appending(path: "Cloud", directoryHint: .isDirectory))
        let live = Mutex<Data?>(ours)
        app.store.cloudAccountCheck = { ICloudAccountCheck(expected: ours) { live.withLock { $0 } } }
        let session = try await loadedSession("iCloud://随笔/稿.md", in: app.window)
        for account in [nil, Data("乙".utf8)] {
            live.withLock { $0 = account }
            XCTAssertEqual(app.store.stage(ofPath: "iCloud://随笔/没有.md"), .complete, "索引已经知道了，这一条就没测到")
            let changed = try await report(for: session, in: app)
            XCTAssertEqual(reasons(changed), [:])
            XCTAssertEqual(changed.unchecked, 1)
        }
        // 查的途中才换的也一样：头一次核对时还是我们的，读完盘再核对就不是了
        let checks = Mutex(0)
        app.store.cloudAccountCheck = { ICloudAccountCheck(expected: ours) { checks.withLock { $0 += 1; return $0 } == 1 ? ours : nil } }
        let halfway = try await report(for: session, in: app)
        XCTAssertEqual(reasons(halfway), [:])
        XCTAssertEqual(halfway.unchecked, 1)
        app.store.cloudAccountCheck = { ICloudAccountCheck(expected: ours) { ours } }
        let back = try await report(for: session, in: app)
        XCTAssertEqual(reasons(back), ["没有.md": .noFile])
    }

    /// 目标文稿被别的程序占着，一直读不到：到时限就照不知道交出来，别的照常报。
    func testStuckTargetDoesNotHoldTheReport() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "[卡](乙.md#没有)[通](丙.md#没有)[坏](没有.md)\n", "乙.md": "", "丙.md": ""])
        let app = makeApp(env)
        app.shared.linkCheckLimit = .milliseconds(600)
        let session = try await loadedSession("斟酌笔记/稿.md", in: app.window)
        let release = await occupy(folder.appending(path: "乙.md"))
        let start = ContinuousClock.now
        let stuck = try await report(for: session, in: app)
        XCTAssertLessThan(start.duration(to: .now), .seconds(5), "到时限就该交出来")
        release.signal()
        XCTAssertEqual(reasons(stuck), ["丙.md#没有": .noAnchor("没有"), "没有.md": .noFile])
        XCTAssertEqual(stuck.unchecked, 1)
        app.shared.linkCheckLimit = .seconds(10)
        let free = try await report(for: session, in: app)
        XCTAssertEqual(free.broken.count, 3)
    }

    /// 还没载入完的不算，免得把空的当成「没有断链」。
    func testDocumentStillOpeningHasNoReport() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "[坏](没有.md)\n"])
        let app = makeApp(env)
        let release = await occupy(folder.appending(path: "稿.md"))
        let session = try XCTUnwrap(app.window.documentSession(for: "斟酌笔记/稿.md"))
        XCTAssertFalse(session.isLoaded)
        let early = await app.shared.linkReport(for: session)
        XCTAssertNil(early)
        release.signal()
        try await waitUntil { session.isLoaded }
        let later = try await report(for: session, in: app)
        XCTAssertEqual(later.broken.count, 1)
    }

    // MARK: - 反向链接

    /// 开着的用没存盘的字，没开的读盘；各种写法都认，别的根文件夹里同名的不算。
    func testFindsBacklinksInOpenAndSavedDocuments() async throws {
        let env = try makeFolderEnvironment()
        try makeFolder(env, "Documents/斟酌笔记", ["甲 1.md": "[自己](甲%201.md)\n", "开着.md": "# 开着\n", "无关.md": "说说甲，没有链接\n"])
        try makeFolder(env, "Documents/斟酌笔记/夹", ["盘上.md": "第一行\n见[甲](../%E7%94%B2%201.md#节)。\n", "图.md": "![](../图.png)\n"])
        try makeFolder(env, "Documents/别处", ["同名.md": "[甲](甲%201.md)\n", "甲 1.md": ""])
        try Data("[散](斟酌笔记/甲%201)\n".utf8).write(to: env.documents.appending(path: "散.md"))
        try Data().write(to: env.documents.appending(path: "斟酌笔记/图.png"))
        let app = makeApp(env)
        let open = try await loadedSession("斟酌笔记/开着.md", in: app.window)
        appendTextWithoutKeyboard("[刚写的](<甲 1.md>)", to: open, in: app.window)
        let found = await backlinks(to: "斟酌笔记/甲 1.md", in: app)
        XCTAssertEqual(Set(found.links.map { "\($0.path.inner):\($0.link.line + 1) \($0.excerpt)" }), [
            "斟酌笔记/开着.md:2 [刚写的](<甲 1.md>)", "斟酌笔记/夹/盘上.md:2 见[甲](../%E7%94%B2%201.md#节)。", "散.md:1 [散](斟酌笔记/甲%201)",
        ])
        XCTAssertEqual(found.unread, 0)
        let image = await backlinks(to: "斟酌笔记/图.png", in: app)
        XCTAssertEqual(image.links.map(\.path), ["斟酌笔记/夹/图.md"])
    }

    /// 链接两头不在一处的：断链照目标那一处查，引用几处都找。别处没下载的数出来，用不了的不当成没有。
    func testLinksBetweenPlaces() async throws {
        let env = try makeFolderEnvironment()
        try makeFolder(env, "Documents/斟酌笔记", [
            "稿.md": "[云](iCloud://随笔/云.md#节)[外](External://资料/手册)[旁](../别处/甲.md)[坏](iCloud://随笔/没有.md)[差](iCloud://随笔/yun.MD)[没标题](iCloud://随笔/云.md#没有)"
                + "[没挂](External://没挂的/a.md)[设置](Settings://附件/Local:斟酌笔记)[漏前缀](Settings://附件/斟酌笔记)[没这一级](Settings://附件/没有的)[开头](icloud://随笔/云.md)\n",
            "图.png": "",
        ])
        try makeFolder(env, "Documents/别处", ["甲.md": "[稿](../斟酌笔记/稿.md)\n![](../斟酌笔记/图.png)\n[图](../斟酌笔记/图.png)\n"])
        let notes = try makeFolder(env, "Cloud/随笔", ["云.md": "# 云\n\n## 节\n\n[稿](Local://斟酌笔记/%E7%A8%BF.md)\n", "Yun.md": ""])
        try Data().write(to: notes.appending(path: ICloudPlaceholder.placeholderName(forRealFileName: "没下.md")))
        let folder = try makeFolder(env, "资料", ["手册.md": "[稿](Local://斟酌笔记/稿)[开头写错](local://斟酌笔记/稿.md)\n"])
        let app = makeApp(env, cloud: env.root.appending(path: "Cloud", directoryHint: .isDirectory))
        try await pick(folder, in: app.window)
        let session = try await loadedSession("斟酌笔记/稿.md", in: app.window)
        let report = try await report(for: session, in: app)
        XCTAssertEqual(reasons(report), [
            "iCloud://随笔/没有.md": .noFile, "iCloud://随笔/yun.MD": .wrongCase(actual: "iCloud://随笔/Yun.md"), "iCloud://随笔/云.md#没有": .noAnchor("没有"),
            "Settings://附件/斟酌笔记": .noSetting, "Settings://附件/没有的": .noSetting, "icloud://随笔/云.md": .misspelled(correct: "iCloud://%E9%9A%8F%E7%AC%94/%E4%BA%91.md"),
        ])
        XCTAssertEqual(report.unchecked, 1, "这台设备上没有挂的文件夹，里面有什么不知道")

        let found = await backlinks(to: "斟酌笔记/稿.md", in: app)
        XCTAssertEqual(Set(found.links.map(\.path)), ["External://资料/手册.md", "iCloud://随笔/云.md", "别处/甲.md"])
        XCTAssertEqual(found.unread, 1)
        let picture = await backlinks(to: "斟酌笔记/图.png", in: app)
        XCTAssertEqual(picture.links.map(\.link.line), [2], "别的根文件夹里的图，预览里显示不出，点得开")
        let cloud = await backlinks(to: "iCloud://随笔/云.md", in: app)
        XCTAssertEqual(cloud.links.map(\.path), ["斟酌笔记/稿.md", "斟酌笔记/稿.md"])
    }

    /// 外部文件夹的名字写错了大小写，和点它时说的一样：说得出真名，没有的就说没有，不当成那个文件夹没有打开。
    func testMisnamedExternalFolder() async throws {
        let env = try makeFolderEnvironment()
        try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "[差](External://ziliao/手册.md)[没有](External://ziliao/没有.md)[没挂](External://没挂的/a.md)[夹](External://ziliao)\n"])
        let app = makeApp(env)
        try await pick(try makeFolder(env, "Ziliao", ["手册.md": ""]), in: app.window)
        let report = try await report(for: try await loadedSession("斟酌笔记/稿.md", in: app.window), in: app)
        XCTAssertEqual(reasons(report), [
            "External://ziliao/手册.md": .wrongCase(actual: "External://Ziliao/手册.md"), "External://ziliao/没有.md": .noFile, "External://ziliao": .wrongCase(actual: "External://Ziliao"),
        ])
        XCTAssertEqual(report.unchecked, 1)
    }

    /// 别处有一篇被别的程序占着、一直读不到：到时限算没看成，找得完，不让每个文件的面板都一直转圈。放开以后照常。
    func testStuckDocumentElsewhereDoesNotHoldTheSearch() async throws {
        let env = try makeFolderEnvironment()
        try makeFolder(env, "Documents/斟酌笔记", ["甲.md": "", "乙.md": "[甲](甲.md)\n"])
        let folder = try makeFolder(env, "资料", ["卡.md": "[甲](Local://斟酌笔记/甲.md)\n"])
        let app = makeApp(env)
        try await pick(folder, in: app.window)
        app.shared.linkCheckLimit = .milliseconds(500)
        let release = await occupy(folder.appending(path: "卡.md")), start = ContinuousClock.now
        let stuck = await backlinks(to: "斟酌笔记/甲.md", in: app)
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        XCTAssertEqual(stuck.links.map(\.path), ["斟酌笔记/乙.md"])
        XCTAssertEqual(stuck.unread, 1)
        release.signal()
        app.shared.linkCheckLimit = .seconds(10)
        let free = await backlinks(to: "斟酌笔记/甲.md", in: app)
        XCTAssertEqual(Set(free.links.map(\.path)), ["斟酌笔记/乙.md", "External://资料/卡.md"])
        XCTAssertEqual(free.unread, 0)
    }

    /// 找的途中前面的同名文件夹移除了：后面这个里找到的不受影响。
    func testBacklinksFollowTheirFolder() async throws {
        let env = try makeFolderEnvironment()
        let files = ["甲.md": "", "乙.md": "[甲](甲.md)\n"]
        let one = try makeFolder(env, "一/资料", files), two = try makeFolder(env, "二/资料", files)
        let app = makeApp(env)
        for folder in [one, two] { try await pick(folder, in: app.window) }
        let release = await occupy(two.appending(path: "乙.md"))
        var latest = Backlinks.Report()
        let search = Task { await app.shared.findBacklinks(to: "External://资料 2/甲.md") { latest = $0 } }
        try await Task.sleep(for: .milliseconds(200))
        app.window.removeWorkspace(at: "External://资料")
        try await waitUntil { app.store.externalFolderNames == ["资料 2"] }
        release.signal()
        await search.value
        XCTAssertEqual(latest.links.map(\.path), ["External://资料 2/乙.md"])
    }

    /// 几千篇的文件夹：找得完，主线程不停。
    func testManyDocumentsDoNotStopTheMainThread() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "Documents/斟酌笔记", ["甲.md": "# 甲\n"])
        let filler = Data(String(repeating: "正文里说到了甲，没有链接。", count: 60).utf8), linking = Data("[甲](甲.md)".utf8)
        for index in 0..<3000 { try (index % 100 == 0 ? linking : filler).write(to: folder.appending(path: "\(index).md")) }
        let app = makeApp(env)
        // 几台模拟器一起跑的时候，系统偶尔顿一下也会算进来：真停在主线程上的话，哪一次都快不了
        var stalls: [Double] = []
        while stalls.count < 3, stalls.last ?? 1 >= 0.1 {
            let watch = MainWatch()
            try await Task.sleep(for: .milliseconds(30))
            watch.reset()
            let found = await backlinks(to: "斟酌笔记/甲.md", in: app)
            stalls.append(watch.finish())
            XCTAssertEqual(found.links.count, 30)
        }
        XCTAssertLessThan(try XCTUnwrap(stalls.last), 0.1, "\(stalls)")
    }

    // MARK: - 面板

    /// 面板开着时别处改了名、补上了文件、删掉了文稿，两节都跟着变；关掉以后不再查。
    func testPanelFollowsTheFileList() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "Documents/斟酌笔记", [
            "稿.md": "[坏](没有.md)[差](readme.md)\n", "README.md": "", "甲.md": "见[稿](稿.md)。\n", "乙.md": "[稿](稿.md)\n",
        ])
        let app = makeApp(env), panel = LinksPanel()
        _ = try await loadedSession("斟酌笔记/稿.md", in: app.window)
        app.window.openFile("斟酌笔记/稿.md")
        XCTAssertEqual(panel.check, .running)
        let tasks = [
            Task { await panel.checkLinks(in: "斟酌笔记/稿.md", tab: app.window.selectedID, window: app.window) },
            Task { await panel.findReferences(to: "斟酌笔记/稿.md", in: app.shared) },
        ]
        func broken() -> [String]? { if case .done(let report) = panel.check { report.broken.map(\.source) } else { nil } }
        func references() -> Set<WorkspacePath> { Set(panel.references.links.map(\.path)) }
        try await waitUntil { broken() == ["[坏](没有.md)", "[差](readme.md)"] }
        try await waitUntil { !panel.isSearching }
        XCTAssertEqual(references(), ["斟酌笔记/甲.md", "斟酌笔记/乙.md"])

        let files = FileManager.default
        try Data().write(to: folder.appending(path: "没有.md"))
        try files.moveItem(at: folder.appending(path: "甲.md"), to: folder.appending(path: "丙.md"))
        try files.removeItem(at: folder.appending(path: "乙.md"))
        await app.store.rescanAllWorkspacesAsync()
        try await waitUntil { broken() == ["[差](readme.md)"] && references() == ["斟酌笔记/丙.md"] }
        XCTAssertFalse(panel.isSearching, "再查的时候不转圈，旧的先留着")

        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        try files.removeItem(at: folder.appending(path: "丙.md"))
        await app.store.rescanAllWorkspacesAsync()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(references(), ["斟酌笔记/丙.md"], "面板关掉以后不再查")
    }

    /// 文稿还没载入完就打开面板：等它，不说成没有断链。查的途中和原件断开了，说查不了。
    func testPanelWaitsForTheDocument() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "[坏](没有.md)\n"])
        let app = makeApp(env), panel = LinksPanel()
        let release = await occupy(folder.appending(path: "稿.md"))
        app.window.openFile("斟酌笔记/稿.md")
        let task = Task { await panel.checkLinks(in: "斟酌笔记/稿.md", tab: app.window.selectedID, window: app.window) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(panel.check, .running)
        release.signal()
        try await waitUntil { if case .done(let report) = panel.check { report.broken.count == 1 } else { false } }
        let session = try await loadedSession("斟酌笔记/稿.md", in: app.window), moved = env.documents.appending(path: "移走的.md")
        try FileManager.default.moveItem(at: folder.appending(path: "稿.md"), to: moved)
        session.document.presentedItemDidMove(to: moved)
        try await waitUntil { session.isDetached }
        await app.store.rescanAllWorkspacesAsync()
        try await waitUntil { panel.check == .unavailable }
        task.cancel()
        await session.discardAndCloseDocument()
    }

    /// 打不开的先说查不了，重新打开以后接着查；面板开着时正文改了，也再查一遍。
    func testPanelRecoversAndFollowsTheText() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "[坏](没有.md)\n"]), file = folder.appending(path: "稿.md")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let app = makeApp(env), panel = LinksPanel()
        app.window.openFile("斟酌笔记/稿.md")
        let session = try XCTUnwrap(app.window.documentSession(for: "斟酌笔记/稿.md"))
        try await waitUntil { session.loadError != nil }
        let task = Task { await panel.checkLinks(in: "斟酌笔记/稿.md", tab: app.window.selectedID, window: app.window) }
        try await waitUntil { panel.check == .unavailable }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        session.retryOpening()
        func broken() -> [String] { if case .done(let report) = panel.check { report.broken.map { "\($0.link.line) \($0.source)" } } else { [] } }
        try await waitUntil { broken() == ["0 [坏](没有.md)"] }
        session.applyExternalBatchReplacement("开头加了一段\n\n[坏](没有.md)\n\n[又坏](也没有.md)\n")
        try await waitUntil { broken() == ["2 [坏](没有.md)", "4 [又坏](也没有.md)"] }
        task.cancel()
        await task.value
    }

    /// 从文件列表里打开面板：没打开的那一篇照盘上的字查，不为它建会话；打开着的用编辑器里的字，没存盘的也算。
    /// 面板开着时才在别的窗口打开的，也换成那边正在写的字。
    func testPanelChecksDocumentsThatAreNotOpen() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "[坏](没有.md)\n", "别的.md": ""])
        let app = makeApp(env), path: WorkspacePath = "斟酌笔记/稿.md"
        _ = try await loadedSession("斟酌笔记/别的.md", in: app.window)
        func broken(_ panel: LinksPanel) -> [String]? { if case .done(let report) = panel.check { report.broken.map(\.source) } else { nil } }

        let panel = LinksPanel(), task = Task { await panel.checkLinks(in: path, tab: nil, window: app.window) }
        try await waitUntil { broken(panel) == ["[坏](没有.md)"] }
        XCTAssertNil(app.shared.sessions.existingSession(for: path), "只是看一眼，不打开它")
        try Data().write(to: folder.appending(path: "没有.md"))
        await app.store.rescanAllWorkspacesAsync()
        try await waitUntil { broken(panel) == [] }

        let session = try await loadedSession(path, in: app.window)
        session.applyExternalBatchReplacement("[又坏](也没有.md)\n")
        try await waitUntil("后来才打开的") { broken(panel) == ["[又坏](也没有.md)"] }
        task.cancel()
        await task.value
        let again = LinksPanel(), next = Task { await again.checkLinks(in: path, tab: nil, window: app.window) }
        try await waitUntil { broken(again) == ["[又坏](也没有.md)"] }
        next.cancel()
        await next.value
    }

    /// 从文件列表里打开的，查的是列表里现在这一个：当前页也叫这个名字，却是和原件断开的旧页时，不看旧页的字。没下载的说查不了，不去下载。
    func testPanelFromTheFileListLooksAtTheListedFile() async throws {
        let env = try makeFolderEnvironment(), gate = DownloadGate()
        let folder = try makeFolder(env, "Documents/斟酌笔记", ["稿.md": "[旧](旧的没有.md)\n"]), path: WorkspacePath = "斟酌笔记/稿.md"
        let notes = try makeFolder(env, "Cloud/随笔", [:])
        try Data().write(to: notes.appending(path: ICloudPlaceholder.placeholderName(forRealFileName: "云.md")))
        let app = makeApp(env, cloud: env.root.appending(path: "Cloud", directoryHint: .isDirectory), gate: gate)
        let old = try await loadedSession(path, in: app.window), moved = env.documents.appending(path: "移走的.md")
        app.window.openFile(path)
        try FileManager.default.moveItem(at: folder.appending(path: "稿.md"), to: moved)
        old.document.presentedItemDidMove(to: moved)
        try await waitUntil { old.isDetached }
        try Data("[新](新的没有.md)\n".utf8).write(to: folder.appending(path: "稿.md"))
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(app.window.currentDocument, path)

        let listed = LinksPanel(), page = LinksPanel(), cloud = LinksPanel()
        let tasks = [
            Task { await listed.checkLinks(in: path, tab: nil, window: app.window) },
            Task { await page.checkLinks(in: path, tab: app.window.selectedID, window: app.window) },
            Task { await cloud.checkLinks(in: "iCloud://随笔/云.md", tab: nil, window: app.window) },
        ]
        try await waitUntil { if case .done(let report) = listed.check { report.broken.map(\.source) == ["[新](新的没有.md)"] } else { false } }
        try await waitUntil { page.check == .unavailable && cloud.check == .unavailable }
        XCTAssertEqual(gate.callCount, 0, "不触发下载")
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        await old.discardAndCloseDocument()
    }

    /// 每种断链怎么说。
    func testReasonsReadWell() {
        func words(_ target: LinkCheck.BrokenLink.Target, _ reason: Reason, in document: ShownPath = "库/稿.md") -> String {
            LinkCheck.BrokenLink(link: .init(href: "", kind: .link, line: 0, start: 0, length: 0), source: "", target: target, reason: reason)
                .explanation(in: document)
        }
        XCTAssertEqual(words(.path("库/图/没有.png"), .noFile), "找不到“没有.png”")
        XCTAssertEqual(words(.path("iCloud://库/没有.md"), .noFile, in: "iCloud://库/稿.md"), "找不到“没有.md”，可能尚未从iCloud同步")
        XCTAssertEqual(words(.path("库/readme.md"), .wrongCase(actual: "库/README.md")), "大小写不一致，应为“README.md”")
        XCTAssertEqual(words(.path("库/readme"), .wrongCase(actual: "库/README.md")), "大小写不一致，应为“README.md”")
        XCTAssertEqual(words(.path("库/Docs/a.md"), .wrongCase(actual: "库/docs/a.md")), "大小写不一致，应为“docs/a.md”")
        XCTAssertEqual(words(.path("iCloud://readme.md"), .wrongCase(actual: "iCloud://README.md"), in: "iCloud://稿.md"), "大小写不一致，应为“README.md”")
        XCTAssertEqual(words(.path("库/稿.md"), .misspelled(correct: "iCloud://%E7%AC%94%E8%AE%B0/甲.md")), "链接写法有误，应为“iCloud://笔记/甲.md”")
        XCTAssertEqual(words(.setting("附件/没有的"), .noSetting), "设置里没有“附件/没有的”")
        XCTAssertEqual(words(.path("库/稿.md"), .noAnchor("节")), "此文件里没有标题“节”")
        XCTAssertEqual(words(.path("库/乙.md"), .noAnchor("节")), "“乙.md”里没有标题“节”")
    }

    // MARK: - 辅助

    private struct App {
        let store: WorkspaceStore
        let shared: SharedAppStore
        let window: WindowModel
    }

    private func makeApp(_ env: FolderEnvironment, cloud: URL? = nil, gate: DownloadGate? = nil) -> App {
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: cloud, localDeviceName: "iPhone",
            trashItem: { try FileManager.default.removeItem(at: $0) },
            downloadUbiquitousItem: { url, placeholder in
                guard let gate else { throw CancellationError() }
                return try await gate.download(logicalURL: url, placeholderURL: placeholder)
            },
            securityScope: env.ledger.system, newFolderID: TestFolderID.maker(env.defaults)
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, backupDirectory: env.root.appending(path: "Backups", directoryHint: .isDirectory))
        return App(store: store, shared: shared, window: WindowModel(shared: shared, isPrimaryWindow: false))
    }

    private func report(for session: DocumentSession, in app: App) async throws -> LinkCheck.Report {
        let report = await app.shared.linkReport(for: session)
        return try XCTUnwrap(report)
    }

    private func reasons(_ report: LinkCheck.Report) -> [String: Reason] {
        Dictionary(report.broken.map { ($0.link.href.removingPercentEncoding ?? $0.link.href, $0.reason) }) { first, _ in first }
    }

    private func backlinks(to target: WorkspacePath, in app: App) async -> Backlinks.Report {
        var latest = Backlinks.Report()
        await app.shared.findBacklinks(to: target) { latest = $0 }
        return latest
    }
}
