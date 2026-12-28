// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 文稿里的链接指到别的根文件夹、别处、设置。认成什么在包里测（`FormatAndWorkspaceTests`、`LinkCheckTests`），
/// 这里看的是：点了真的打开那一个，新建落在写着的那一处，够不着的说清楚，不说成没有。
/// 那一处还没扫到时怎样在 `LaunchStageTests`。
@MainActor
final class LinkPlacesTests: XCTestCase {
    private struct App {
        let env: FolderEnvironment
        let store: WorkspaceStore
        let window: WindowModel
        var cloud: URL { env.root.appending(path: "Cloud", directoryHint: .isDirectory) }
        var folder: URL { env.root.appending(path: "外面/资料", directoryHint: .isDirectory) }

        /// 这几处现在有哪些文件，相对临时目录。
        func files() -> Set<String> {
            Set(FileManager.default.enumerator(atPath: env.root.path)?.compactMap { $0 as? String }.filter { $0.hasSuffix(".md") } ?? [])
        }
    }

    /// 本机两个根文件夹和一篇散文件，iCloud 里一个，另挂一个外部文件夹。`state` 给了的，iCloud 停在那个状态。
    private func makeApp(iCloud state: ICloudAvailabilityState? = nil, mountsFolder: Bool = true) async throws -> App {
        let env = try makeFolderEnvironment()
        try makeFolder(env, "Documents/笔记", ["稿.md": "# 稿\n", "README.md": "# 本机的\n"])
        try makeFolder(env, "Documents/日记", ["甲.md": "# 甲\n\n## 第二节\n"])
        try Data("# 散\n".utf8).write(to: env.documents.appending(path: "散.md"))
        try makeFolder(env, "Cloud/笔记", ["README.md": "# 云里的\n", "云.md": "# 云\n"])
        let folder = try makeFolder(env, "外面/资料", ["手册.md": "# 手册\n"])
        let cloud = env.root.appending(path: "Cloud", directoryHint: .isDirectory)
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: state == nil ? cloud : nil, initialICloudState: state,
            localDeviceName: "iPhone", securityScope: env.ledger.system, newFolderID: TestFolderID.maker(env.defaults)
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, backupDirectory: env.root.appending(path: "Backups", directoryHint: .isDirectory))
        let app = App(env: env, store: store, window: WindowModel(shared: shared, isPrimaryWindow: false))
        if mountsFolder { try await pick(folder, in: app.window) }
        app.window.openFile("笔记/稿.md")
        return app
    }

    /// 点一下，等它到磁盘上看完。`toast` 是这一下该出的轻提示，没有的为空。
    private func tap(
        _ link: String, from source: WorkspacePath = "笔记/稿.md", in app: App, expecting toast: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) async {
        app.window.toastMessage = nil
        app.window.openMarkdownLink(link, fromDocument: source, inNewTab: true)
        await app.window.linkLookup?.value
        XCTAssertEqual(app.window.toastMessage, toast, link, file: file, line: line)
    }

    /// 正弹着的提示框写的什么、有哪些按钮，看过就关掉。没有弹为空。
    private func alert(in app: App) -> [String]? {
        guard let dialog = app.window.dialogs.all.first else { return nil }
        defer { for dialog in app.window.dialogs.all { app.window.cancelDialog(dialog.id) } }
        return [dialog.title(in: app.window), dialog.message(in: app.window) ?? ""] + dialog.buttons(in: app.window).map(\.title)
    }

    /// 从哪一处的文稿里点，都打开写着的那一篇，不会错开成别处同名的。
    func testLinksOpenDocumentsInOtherPlaces() async throws {
        let app = try await makeApp()
        for source in ["笔记/稿.md", "散.md", "iCloud://笔记/云.md", "External://资料/手册.md"] as [WorkspacePath] {
            for (link, target) in [
                ("Local://笔记/README.md", "笔记/README.md"), ("iCloud://%E7%AC%94%E8%AE%B0/README", "iCloud://笔记/README.md"), ("Local://散", "散.md"),
                ("External://资料/手册.md", "External://资料/手册.md"), ("Local://日记/甲.md", "日记/甲.md"),
            ] as [(String, WorkspacePath)] {
                await tap(link, from: source, in: app)
                XCTAssertEqual(app.window.currentDocument, target, "\(source.address) 里点 \(link)")
            }
        }
        for (link, source, target) in [
            ("../日记/甲.md", "笔记/稿.md", "日记/甲.md"), ("../散.md", "笔记/稿.md", "散.md"), ("../笔记/README.md", "日记/甲.md", "笔记/README.md"),
        ] as [(String, WorkspacePath, WorkspacePath)] {
            await tap(link, from: source, in: app)
            XCTAssertEqual(app.window.currentDocument, target, "\(source.address) 里点 \(link)")
        }
        XCTAssertTrue(app.window.dialogs.all.isEmpty)
        // 带着标题的，载入以后去找那个标题
        await tap("iCloud://笔记/云.md#没有", in: app)
        try await waitUntil { app.window.toastMessage == "“云.md”里没有标题“没有”" }
    }

    /// 指着文件夹的在文件列表里展开，页面不动。
    func testLinksToFoldersInOtherPlaces() async throws {
        let app = try await makeApp()
        for (link, folder) in [("../日记/", "日记"), ("../日记", "日记"), ("iCloud://笔记/", "iCloud://笔记"), ("External://资料", "External://资料")] as [(String, WorkspacePath)] {
            app.window.revealTarget = nil
            await tap(link, in: app)
            XCTAssertEqual(app.window.revealTarget, folder, link)
            XCTAssertEqual(app.window.tabs.map(\.documentPath), ["笔记/稿.md"], link)
        }
        // 放着根文件夹的那一层，展开那一节
        for (link, source, section) in [
            ("../", "笔记/稿.md", .local), ("Local://", "iCloud://笔记/云.md", .local), ("iCloud://", "笔记/稿.md", .iCloud), ("External://", "笔记/稿.md", .external),
        ] as [(String, WorkspacePath, WorkspaceScope)] {
            for isExpanded in [false, true] {
                app.window.setLocationSectionExpanded(section, isExpanded)
                app.window.fileTreeDetent = WindowModel.collapsedFileSheetDetent
                app.window.revealTarget = nil
                await tap(link, from: source, in: app)
                XCTAssertTrue(app.window.isLocationSectionExpanded(section), link)
                XCTAssertEqual(app.window.fileTreeDetent, .medium, link)
                // 列表长的时候要滚到那里才看得见，本来就展开着的也一样
                XCTAssertEqual(app.window.revealTarget.map(\.scope), section, link)
                XCTAssertTrue(app.window.dialogs.all.isEmpty, link)
            }
        }
    }

    /// 索引里没有的，到磁盘上看过才说没有：在“文件”App 里刚放进来的打开它，不显示的说清楚。
    func testFilesTheListDoesNotKnowYet() async throws {
        let app = try await makeApp(), folder = app.env.documents.appending(path: "日记", directoryHint: .isDirectory)
        try Data("%PDF-1.4".utf8).write(to: folder.appending(path: "附录.pdf"))
        try Data("# 乙\n".utf8).write(to: folder.appending(path: "乙.md"))
        try makeFolder(app.env, "Documents/日记/新夹", ["丙.md": ""])
        try makeFolder(app.env, "Documents/日记/.github", ["说明.md": "# 说明\n"])
        XCTAssertFalse(app.store.isFile("日记/附录.pdf"))

        await tap("../日记/附录.pdf", in: app)
        guard case .quickLook(let shown)? = app.window.dialogs.all.first else { return XCTFail("没有打开：\(app.window.dialogs.all)") }
        XCTAssertEqual(shown.url.lastPathComponent, "附录.pdf")
        _ = alert(in: app)
        // 又放进来的，省了 `.md` 也一样
        try Data("# 丁\n".utf8).write(to: folder.appending(path: "丁.md"))
        await tap("../日记/丁", in: app)
        XCTAssertEqual(app.window.currentDocument, "日记/丁.md")
        app.window.revealTarget = nil
        try makeFolder(app.env, "Documents/日记/新夹 2", ["丙.md": ""])
        await tap("../日记/新夹%202/", in: app)
        XCTAssertEqual(app.window.revealTarget, "日记/新夹 2")

        for link in ["../日记/.github/说明.md", "../日记/.github/"] {
            await tap(link, in: app)
            XCTAssertEqual(alert(in: app), ["无法打开链接", "链接“\(link)”指向的项目存在，但斟酌不显示隐藏的文件和文件包里的内容。", "好"])
        }
        // 看的时候切到了别的标签页，不再跳过去、弹出来
        let count = app.window.tabs.count
        app.window.openMarkdownLink("../日记/没有.md", fromDocument: "笔记/稿.md", inNewTab: true)
        app.window.selectTab(app.window.tabs[0].id == app.window.selectedID ? app.window.tabs[1].id : app.window.tabs[0].id)
        await app.window.linkLookup?.value
        XCTAssertNil(alert(in: app))
        XCTAssertEqual(app.window.tabs.count, count)
    }

    /// 只差大小写的不直接打开，说出真名，点了「打开」才打开。写错的是上面的文件夹，也说得出来。
    func testCaseHasToMatch() async throws {
        let app = try await makeApp()
        for (link, message, button, target) in [
            ("iCloud://笔记/readme.md", "链接“iCloud://笔记/readme.md”的大小写与文稿“README.md”不一致。", "打开“README.md”", "iCloud://笔记/README.md"),
            ("../日记/甲.MD", "链接“../日记/甲.MD”的大小写与文稿“甲.md”不一致。", "打开“甲.md”", "日记/甲.md"),
            // 根文件夹里面的，照旧提一句别处会怎样
            ("readme.md", "链接“readme.md”的大小写与文稿“README.md”不一致，在GitHub等区分大小写的环境中会失效。", "打开“README.md”", "笔记/README.md"),
        ] as [(String, String, String, WorkspacePath)] {
            await tap(link, in: app)
            let request = try XCTUnwrap(app.window.pendingMissingLocalLink, link)
            XCTAssertEqual(alert(in: app), ["链接大小写不一致", message, button, "取消"])
            XCTAssertEqual(app.window.currentDocument, "笔记/稿.md", link)
            app.window.ask(.missingLink(request))
            app.window.confirmMissingLink(request)
            XCTAssertEqual(app.window.currentDocument, target)
            app.window.closeTab(app.window.selectedID)
        }
        try makeFolder(app.env, "Documents/Work", ["甲.md": ""])
        await app.store.rescanAllWorkspacesAsync()
        await tap("../work/甲.md", in: app)
        XCTAssertEqual(alert(in: app)?[1], "链接“../work/甲.md”的大小写与文稿“Work/甲.md”不一致。")
        // 外部文件夹的名字写错了大小写，不说成没有打开它。那里没有的那一篇，建在真的那个文件夹里
        try await pick(try makeFolder(app.env, "外面/Ziliao", ["手册.md": ""]), in: app.window)
        await tap("External://ziliao/手册.md", in: app)
        XCTAssertEqual(alert(in: app)?[1], "链接“External://ziliao/手册.md”的大小写与文稿“Ziliao/手册.md”不一致。")
        await tap("External://ziliao/没有.md", in: app)
        XCTAssertEqual(app.window.pendingMissingLocalLink?.suggestedPath, "External://Ziliao/没有.md")
        XCTAssertEqual(alert(in: app)?.first, "找不到文稿")
        await tap("External://ziliao/没有/", in: app)
        XCTAssertEqual(alert(in: app)?.first, "找不到文件夹")
    }

    /// 开头写错的（大小写、中文键盘的全角冒号和斜杠、少了斜杠）说出该怎么写，不当成一个文件夹去新建。点「打开」就照对的打开。
    /// 后面的名字也写错了大小写的一起说对；说出来的照抄就能用，空格这类留着编码。
    func testMisspelledPrefixes() async throws {
        let app = try await makeApp()
        try makeFolder(app.env, "Documents/Work", ["a b.md": ""])
        await app.store.rescanAllWorkspacesAsync()
        for (link, correct, target) in [
            ("icloud://笔记/README.md", "iCloud://笔记/README.md", "iCloud://笔记/README.md"), ("LOCAL://散", "Local://散", "散.md"),
            ("iCloud：//笔记/README.md", "iCloud://笔记/README.md", "iCloud://笔记/README.md"),
            ("external%EF%BC%9A//%E8%B5%84%E6%96%99/%E6%89%8B%E5%86%8C.md", "External://资料/手册.md", "External://资料/手册.md"),
            ("iCloud：／／笔记/README.md", "iCloud://笔记/README.md", "iCloud://笔记/README.md"), ("iCloud:/笔记/云.md", "iCloud://笔记/云.md", "iCloud://笔记/云.md"),
            ("icloud://笔记/readme.md", "iCloud://笔记/README.md", "iCloud://笔记/README.md"), ("local://work/A%20B.md", "Local://Work/a%20b.md", "Work/a b.md"),
        ] as [(String, String, WorkspacePath)] {
            await tap(link, in: app)
            let request = try XCTUnwrap(app.window.pendingMissingLocalLink, link)
            XCTAssertEqual(alert(in: app), ["链接写法有误", "链接“\(LinkAddress.readable(link))”应为“\(correct)”。", "打开", "取消"])
            XCTAssertEqual(app.window.tabs.map(\.documentPath), ["笔记/稿.md"], link)
            app.window.ask(.missingLink(request))
            app.window.confirmMissingLink(request)
            XCTAssertEqual(app.window.currentDocument, target, link)
            app.window.closeTab(app.window.selectedID)
        }
    }

    /// 没有的那一篇，新建在写着的那一处，别处一个文件都不多。建不出来的不给新建。
    func testCreatingWhatTheLinkNames() async throws {
        let app = try await makeApp()
        for (link, path, file) in [
            ("../日记/新/稿", "日记/新/稿.md", "Documents/日记/新/稿.md"), ("../新散.md", "新散.md", "Documents/新散.md"),
            ("iCloud://笔记/新稿.md", "iCloud://笔记/新稿.md", "Cloud/笔记/新稿.md"), ("iCloud://新云散", "iCloud://新云散.md", "Cloud/新云散.md"),
            ("External://资料/新稿.md", "External://资料/新稿.md", "外面/资料/新稿.md"), ("Local://日记/云.md", "日记/云.md", "Documents/日记/云.md"),
            ("会议10:30.md", "笔记/会议10:30.md", "Documents/笔记/会议10:30.md"), ("iCloud://笔记/a%3Ab", "iCloud://笔记/a:b.md", "Cloud/笔记/a:b.md"),
        ] as [(String, WorkspacePath, String)] {
            let before = app.files()
            await tap(link, in: app)
            let request = try XCTUnwrap(app.window.pendingMissingLocalLink, link)
            XCTAssertEqual(request.suggestedPath, path)
            XCTAssertEqual(
                WindowDialog.missingLink(request).message(in: app.window),
                "链接“\(LinkAddress.decoded(link))”指向的文稿"
                    + (link.hasPrefix("iCloud") ? "可能尚未从iCloud同步，或已被删除。" : link.contains("://") ? "不在此设备上，或已被移动。" : "不存在或已被移动。")
            )
            app.window.confirmMissingLink(request)
            try await waitUntil(link) { app.window.currentDocument == path }
            XCTAssertEqual(app.files().subtracting(before), [file], link)
        }
        let before = app.files()
        for (link, title, message) in [
            ("../没有的/新稿.md", "找不到文稿", "链接“../没有的/新稿.md”指向的文稿不存在或已被移动。"),
            ("iCloud://没有的/新稿.md", "找不到文稿", "链接“iCloud://没有的/新稿.md”指向的文稿可能尚未从iCloud同步，或已被删除。"),
            ("../没有/", "找不到文件夹", "链接“../没有/”指向的文件夹不存在或已被移动。"),
            ("../../外面.md", "无法打开链接", "链接“../../外面.md”指向的位置无法访问。"),
        ] {
            await tap(link, in: app)
            XCTAssertEqual(alert(in: app), [title, message, "好"])
        }
        // 够不着的，说的是真的原因
        for (link, reason) in [
            ("../%E5%A4%96%E9%9D%A2.md", "指向“资料”文件夹外面，无法访问"), ("?x=1", "指向的位置无法访问"),
        ] {
            await tap(link, from: "External://资料/手册.md", in: app)
            XCTAssertEqual(alert(in: app), ["无法打开链接", "链接“\(link.removingPercentEncoding ?? link)”\(reason)。", "好"])
        }
        // 不是文字的不给新建
        for link in ["../日记/没有.png", "iCloud://笔记/没有.pdf", "../日记/没有.svg"] {
            await tap(link, in: app)
            XCTAssertEqual(alert(in: app)?.dropFirst(2), ["好"], link)
        }
        // 外部文件夹外面没有地方放，真走到新建这一步也不会落到本地
        do {
            _ = try await app.store.createDocumentAtFullLogicalPath("External://新稿.md")
            XCTFail("建出来了")
        } catch {}
        XCTAssertEqual(app.files(), before)
    }

    /// 那一处用不了，或者这台设备上没有：不说文稿不存在，不给新建。只写了开头的也说一声，不能点了没有反应。
    func testPlacesThatAreNotThere() async throws {
        for (state, words) in [(ICloudAvailabilityState.loading, "正在连接iCloud，请稍候…"), (.unavailable(.notSignedIn), "iCloud不可用，无法打开“README.md”")] {
            let app = try await makeApp(iCloud: state)
            app.window.setLocationSectionExpanded(.iCloud, false)
            // 冻结着的，列表里那一节还在，写着怎么了：照样展开它
            XCTAssertEqual(app.store.isICloudFrozen, state != .loading)
            await tap("iCloud://", in: app, expecting: state == .loading ? words : nil)
            XCTAssertEqual(app.window.isLocationSectionExpanded(.iCloud), state != .loading)
            await tap("iCloud://笔记/README.md", in: app, expecting: words)
            XCTAssertNil(alert(in: app), words)
            XCTAssertEqual(app.window.tabs.map(\.documentPath), ["笔记/稿.md"], words)
        }
        let off = try await makeApp(iCloud: .disabledByUser)
        for (link, title, error) in [
            ("iCloud://笔记/README.md", "无法打开文稿", ICloudDriveDisabledError.file), ("iCloud://笔记/", "无法打开文件夹", .folder), ("iCloud://", "无法打开文件夹", .folder),
        ] {
            await tap(link, in: off)
            XCTAssertEqual(alert(in: off), [title, error.localizedDescription, "好"])
        }
        let app = try await makeApp()
        for link in ["External://没挂的/稿.md", "External://没挂的/", "External://没挂的"] {
            await tap(link, in: app)
            XCTAssertEqual(alert(in: app), ["找不到文件夹", "此设备上尚未打开“没挂的”文件夹。请先轻点“打开文件夹…”选择它，再打开这个链接。", "好"])
        }
        XCTAssertEqual(app.window.tabs.map(\.documentPath), ["笔记/稿.md"])
        let bare = try await makeApp(mountsFolder: false)
        await tap("External://", in: bare)
        XCTAssertEqual(alert(in: bare), ["找不到文件夹", "此设备上尚未打开外部文件夹。请先轻点“打开文件夹…”选择一个。", "好"])
        XCTAssertNil(bare.window.revealTarget)
    }

    /// 设置的各级一样按选项、按菜单里指定的打开。没有这一级的、漏写前缀的、大小写不对的留在原处，说一声。
    func testLinksToSettings() async throws {
        let app = try await makeApp(), window = app.window
        let diary = try XCTUnwrap(app.store.workspace(at: "日记"))
        let localNotes = try XCTUnwrap(app.store.workspace(at: "笔记"))
        let cloudNotes = try XCTUnwrap(app.store.workspace(at: "iCloud://笔记"))
        let external = try XCTUnwrap(app.store.workspace(at: try XCTUnwrap(app.store.externalNames.path(of: "External://资料"))))
        for (link, place) in [
            ("Settings://", SettingsPlace.main), ("Settings://%E9%99%84%E4%BB%B6", .attachments),
            ("Settings://附件/Local:", .assetFolder(.localRoot)),
            ("Settings://附件/Local:日记/", .assetFolder(.folder(diary.id))),
            ("Settings://附件/Local:笔记", .assetFolder(.folder(localNotes.id))),
            ("Settings://附件/iCloud:笔记", .assetFolder(.folder(cloudNotes.id))),
            ("Settings://附件/External:资料", .assetFolder(.folder(external.id))),
            ("Settings://关于斟酌/法律信息/GPL-3.0", .legalText(.gpl)),
        ] {
            let count = window.tabs.count
            await tap(link, in: app)
            XCTAssertEqual(window.currentPage.settingsPlace, place, link)
            XCTAssertEqual(window.tabs.count, count + 1, link)
            window.closeTab(window.selectedID)
            XCTAssertEqual(window.currentDocument, "笔记/稿.md", link)
        }
        await tap("Settings://%E6%B2%A1%E6%9C%89%E7%9A%84", in: app)
        XCTAssertEqual(alert(in: app), ["找不到设置", "链接“Settings://没有的”指向的设置不存在或已重新命名。", "好"])
        for link in ["Settings://附件/没有的", "Settings://附件/笔记", "Settings://附件/日记"] {
            await tap(link, in: app)
            XCTAssertEqual(alert(in: app), ["找不到设置", "链接“\(link)”指向的设置不在此设备上，或已重新命名。", "好"], link)
        }
        for (wrong, right, target) in [
            ("Settings://关于斟酌/法律信息/gpl-3.0", "Settings://关于斟酌/法律信息/GPL-3.0", SettingsPlace.legalText(.gpl)),
            ("Settings://附件/local:日记", "Settings://附件/Local:日记", .assetFolder(.folder(diary.id))),
            ("Settings://附件/local:", "Settings://附件/Local:", .assetFolder(.localRoot)),
        ] {
            await tap(wrong, in: app)
            let request = try XCTUnwrap(window.pendingMissingLocalLink, wrong)
            XCTAssertEqual(alert(in: app), ["链接写法有误", "链接“\(wrong)”应为“\(right)”。", "打开", "取消"], wrong)
            XCTAssertEqual(window.currentDocument, "笔记/稿.md", wrong)
            window.ask(.missingLink(request))
            window.confirmMissingLink(request)
            XCTAssertEqual(window.currentPage.settingsPlace, target, wrong)
            window.closeTab(window.selectedID)
        }
        // 没有指定的照选项：就在这一页里换过去，「<」回得来
        window.openPlacement = .replaceCurrent
        window.openMarkdownLink("Settings://外观", fromDocument: "笔记/稿.md")
        try await waitUntil { window.currentPage.settingsPlace == .appearance }
        XCTAssertEqual(window.tabs.count, 1)
        XCTAssertEqual(window.previousTrailPage?.documentPath, "笔记/稿.md")
    }

    /// 网页、邮件、电话、短信先问；别的 App 的说打不开，不说成找不到文稿。
    func testLinksOutOfTheApp() async throws {
        let app = try await makeApp()
        for (link, url) in [
            ("https://example.com/a.md", "https://example.com/a.md"), ("//example.com/a.md", "https://example.com/a.md"), ("mailto:a@b.com", "mailto:a@b.com"),
            ("tel:123", "tel:123"), ("SMS:123", "SMS:123"),
        ] {
            await tap(link, in: app)
            XCTAssertEqual(app.window.pendingExternalURL?.absoluteString, url, link)
            _ = alert(in: app)
        }
        for (link, scheme) in [("obsidian://open?vault=a", "obsidian"), ("file:///etc/hosts", "file")] {
            await tap(link, in: app)
            XCTAssertEqual(alert(in: app), ["无法打开链接", "不支持以“\(scheme):”开头的链接。", "好"])
        }
        // 网址本身写坏了的，不说成不支持 http
        for link in ["https://example.com:8O80/", "http://localhost:{port}/api"] {
            await tap(link, in: app)
            XCTAssertEqual(alert(in: app), ["无法打开链接", "链接“\(link)”无效。", "好"])
        }
        XCTAssertEqual(app.window.tabs.map(\.documentPath), ["笔记/稿.md"])
    }

    /// 编辑菜单给不给「打开链接」。开头写错的图片不给：点了会叫人改对开头，可图片改对了照样显示不出。
    func testEditMenuOffersToOpenLinks() {
        let view = EditorTextView(usingTextLayoutManager: true), structure = DocumentStructureModule(textView: view)
        let module = LinkActionModule(structure: structure) { _, _ in }
        for (text, opens) in [
            ("[甲](甲.md)", true), ("[甲](icloud://笔记/甲.md)", true), ("<iCloud://笔记/甲.md>", true), ("[标签]: iCloud://笔记/甲.md", true), ("![图](图.png)", true),
            ("![图](Local://笔记/图.png)", true), ("![图](icloud://笔记/图.png)", false), ("[节](#节)", false),
        ] {
            view.text = text
            structure.resetIndex(for: text)
            let menu = module.linkMenuGroup(for: [NSValue(range: NSRange(location: (text as NSString).length - 3, length: 0))])
            XCTAssertEqual(menu?.children.first?.title, opens ? "打开链接" : "拷贝链接", text)
        }
    }

    /// 菜单里另一种打开方式：文稿、设置有，和设置里选的相反；文件夹、网页、本篇里的没有。
    func testAlternateWayOfOpening() {
        for (link, isOffered) in [
            ("甲.md", true), ("../日记/甲", true), ("iCloud://笔记/甲.md", true), ("Settings://", true), ("Settings://附件/", true),
            ("../日记/", false), ("iCloud://笔记/", false), ("iCloud://", false), ("#节", false), ("https://a.com", false), ("obsidian://open", false), ("icloud://笔记/甲.md", false),
        ] {
            var opened: [Bool?] = []
            let action = LinkActionModule.alternateTabAction(for: link) { opened.append($0 == link ? $1 : nil) }
            action?.performWithSender(nil, target: nil)
            XCTAssertEqual(opened, isOffered ? [SharedAppStore.storedOpenPlacement != .newTab] : [], link)
        }
    }
}
