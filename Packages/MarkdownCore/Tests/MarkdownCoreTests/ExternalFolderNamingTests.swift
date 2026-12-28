// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 修复重构计划 3E-6 补（作者 2026-12-17 早上定）：用「打开文件夹…」挂整个「我的iPhone」时，文件面板里那一行叫「我的iPhone」
// （iPad 上叫「我的iPad」，和「文件」App 一致），不再叫「本地文件」；别的名字的取法不变。
// 根文件夹本身也可能叫「我的iPhone」，地址栏里写不写开头都认得出是它，显示的路径和输入的路径来回对得上。

import XCTest
@testable import MarkdownCore

final class ExternalFolderNamingTests: XCTestCase {

    private func name(_ localized: String?, _ directory: String, on device: String = "iPhone") -> String {
        ExternalFolderNaming.displayName(localizedName: localized, lastPathComponent: directory, localDeviceName: device)
    }

    // MARK: 名字

    /// 「File Provider Storage」是「文件」App 里的「我的iPhone」本身：叫「我的iPhone」「我的iPad」。
    /// 系统给的显示名是它、取不到显示名时目录名是它，两条路一样。
    func testWholeOnMyDeviceIsNamedLikeTheFilesApp() {
        XCTAssertEqual(name("File Provider Storage", "File Provider Storage"), "我的iPhone")
        XCTAssertEqual(name("File Provider Storage", "File Provider Storage", on: "iPad"), "我的iPad")
        // 显示名取不到（nil）、是空的或全是空白：按目录名
        for localized in [nil, "", "  ", "\n"] {
            XCTAssertEqual(name(localized, "File Provider Storage"), "我的iPhone", "显示名：\(String(describing: localized))")
            XCTAssertEqual(name(localized, "File Provider Storage", on: "iPad"), "我的iPad", "显示名：\(String(describing: localized))")
        }
        // 显示名是「File Provider Storage」、目录名是别的，也认
        XCTAssertEqual(name("File Provider Storage", "其他"), "我的iPhone")
    }

    /// 「我的」加设备名和文件面板「我的iPhone」分区的标题是同一处拼的。
    func testRootNameIsTheDeviceSectionTitle() {
        for device in ["iPhone", "iPad"] {
            XCTAssertEqual(
                name(nil, "File Provider Storage", on: device),
                WorkspaceScope.external.sectionTitle(localDeviceName: device)
            )
        }
        XCTAssertEqual(WorkspaceScope.external.sectionTitle(localDeviceName: "iPhone"), "我的iPhone")
        XCTAssertEqual(WorkspaceScope.external.sectionTitle(localDeviceName: "iPad"), "我的iPad")
        XCTAssertEqual(WorkspaceScope.local.sectionTitle(localDeviceName: "iPhone"), "本地工作区")
        XCTAssertEqual(WorkspaceScope.iCloud.sectionTitle(localDeviceName: "iPad"), "iCloud工作区")
    }

    /// 别的照原来的取法：iCloud云盘、空名字、先看显示名再看目录名，认目录名要一字不差。
    func testOtherNamesAreTakenAsBefore() {
        for device in ["iPhone", "iPad"] {
            XCTAssertEqual(name("com~apple~CloudDocs", "com~apple~CloudDocs", on: device), "iCloud云盘")
            XCTAssertEqual(name(nil, "com~apple~CloudDocs", on: device), "iCloud云盘")
            XCTAssertEqual(name(" ", "com~apple~CloudDocs", on: device), "iCloud云盘")
            XCTAssertEqual(name(nil, "", on: device), "外部文件夹")
            XCTAssertEqual(name("", "", on: device), "外部文件夹")
            XCTAssertEqual(name("\t", "", on: device), "外部文件夹")
        }
        // 显示名优先：别的 App 的文件夹系统给的是「Documents」，就叫「Documents」
        XCTAssertEqual(name("Documents", "Documents"), "Documents")
        XCTAssertEqual(name("资料", "File Provider Storage"), "资料")
        XCTAssertEqual(name(nil, "资料"), "资料")
        // 显示名带空白的照原样用，不修剪
        XCTAssertEqual(name(" 资料 ", "资料"), " 资料 ")
        // 大小写、空白不一样的不认
        XCTAssertEqual(name(nil, "file provider storage"), "file provider storage")
        XCTAssertEqual(name("File Provider Storage ", "x"), "File Provider Storage ")
        XCTAssertEqual(name(nil, "COM~APPLE~CLOUDDOCS"), "COM~APPLE~CLOUDDOCS")
        // 本来就叫「我的iPhone」的文件夹照原名（重名由列表去重，叫「我的iPhone 2」）
        XCTAssertEqual(name(nil, "我的iPhone"), "我的iPhone")
    }

    /// 系统的显示名把磁盘上的冒号写成斜杠：换回来，不然路径断成两截。早先存下的还写着斜杠，列出来时也换，换了再去重。
    func testColonsAreKeptAsOnDisk() {
        XCTAssertEqual(name("10/30 资料", "10:30 资料"), "10:30 资料")
        XCTAssertEqual(name(nil, "10:30 资料"), "10:30 资料")
        XCTAssertEqual(ExternalFolderNaming.listedName(for: "10/30 资料"), "10:30 资料")
        XCTAssertEqual(listed([("10:30 资料", nil), ("10/30 资料", nil), ("a/b/c", nil)]), ["10:30 资料", "10:30 资料 2", "a:b:c"])
    }

    // MARK: 地址栏：根文件夹也叫「我的iPhone」

    /// 文件面板里叫「我的iPhone」的那一行，路径是`External://我的iPhone/…`。
    /// 「我的iPhone」就是根文件夹的名字，写不写开头都不会当成分区去掉，别的文件夹里有同名文稿也不会认错。
    func testAddressOfTheRootNamedLikeTheDeviceRoundTrips() {
        for device in ["iPhone", "iPad"] {
            let rootName = WorkspaceScope.external.sectionTitle(localDeviceName: device)
            let root: WorkspacePath = "External://\(rootName)"
            let doc = root.appending("a.md")
            let nested = root.appending(rootName).appending("a.md")
            // 「资料」排在前面，也有一篇 a.md
            let roots: [WorkspacePath] = ["斟酌笔记", "External://资料", root]
            let documents: Set<WorkspacePath> = ["斟酌笔记/a.md", "External://资料/a.md", doc, "\(root)/b.md", nested]
            let folders: Set<WorkspacePath> = ["斟酌笔记", "External://资料", root, "\(root)/\(rootName)"]
            func resolve(_ raw: String, from current: WorkspacePath? = nil) -> PathResolution {
                PathResolver.resolve(
                    raw, currentDocument: current, lastOpenedFolder: nil, roots: roots, documents: documents, folders: folders
                )
            }

            XCTAssertEqual(doc.address, "External://\(rootName)/a.md")
            for head in ["External://", ""] {
                for current: WorkspacePath? in [nil, "斟酌笔记/a.md", "External://资料/a.md"] {
                    XCTAssertEqual(resolve("\(head)\(rootName)/a.md", from: current), .document(doc), "\(head)，从\(current?.address ?? "起始页")")
                    XCTAssertEqual(resolve("\(head)\(rootName)/a", from: current), .document(doc))
                    XCTAssertEqual(resolve("\(head)\(rootName)", from: current), .folder(root))
                    XCTAssertEqual(resolve("\(head)\(rootName)/\(rootName)/a.md", from: current), .document(nested))
                }
            }
            // 不存在的：建在这个根文件夹里
            XCTAssertEqual(
                PathResolver.suggestedNewDocumentPath(
                    from: "External://\(rootName)/新稿.md", currentDocument: nil, defaultWorkspace: "斟酌笔记", roots: roots,
                    documents: documents, folders: folders
                ),
                "\(root)/新稿.md"
            )
        }
    }

    // MARK: 列表里的名字

    private func listed(_ rows: [(String, String?)]) -> [String] {
        let rows = rows.map { ExternalFolderNaming.Row(id: UUID(), displayName: $0.0, keptName: $0.1) }
        let names = ExternalFolderNaming.listedNames(for: rows)
        return rows.map { names[$0.id] ?? "没有名字" }
    }

    func testSameNamedFoldersAreNumberedInOrder() {
        XCTAssertEqual(listed([("资料", nil), ("笔记", nil), ("资料", nil), ("资料", nil)]), ["资料", "笔记", "资料 2", "资料 3"])
        XCTAssertEqual(listed([("Notes", nil), ("notes", nil), ("notes 2", nil)]), ["Notes", "notes 2", "notes 2 2"], "不区分大小写")
        XCTAssertEqual(listed([("", nil), ("", nil)]), ["外部文件夹", "外部文件夹 2"])
    }

    /// 还没扫到的行占着上次的名字，先扫完的同名行绕开；都扫完了照先后排。
    func testRowsNotScannedYetKeepTheirNames() {
        // 上次「资料」「资料 2」，后一个先扫完
        XCTAssertEqual(listed([("资料", "资料"), ("资料", nil)]), ["资料", "资料 2"])
        // 上次关掉以前，前一个刚重选成「资料新」，后一个还没来得及顶上来
        XCTAssertEqual(listed([("资料新", nil), ("资料", "资料 2")]), ["资料新", "资料 2"])
        XCTAssertEqual(listed([("资料新", "资料"), ("资料", nil)]), ["资料", "资料 2"], "收藏还指着前一个，后一个不能先叫「资料」")
        XCTAssertEqual(listed([("资料新", nil), ("资料", nil)]), ["资料新", "资料"])
        // 前一个改成了后一个正占着的名字
        XCTAssertEqual(listed([("笔记", nil), ("笔记", "笔记")]), ["笔记 2", "笔记"])
        XCTAssertEqual(listed([("笔记", nil), ("笔记", nil)]), ["笔记", "笔记 2"])
    }
}
