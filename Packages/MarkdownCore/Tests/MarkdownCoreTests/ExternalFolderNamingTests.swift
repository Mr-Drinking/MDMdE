// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 修复重构计划 3E-6 补（作者 2026-12-17 早上定）：用「打开文件夹…」挂整个「我的iPhone」时，文件面板里那一行叫「我的iPhone」
// （iPad 上叫「我的iPad」，和「文件」App 一致），不再叫「本地文件」；别的名字的取法不变。
// 根文件夹本身也可能叫「我的iPhone」以后，地址栏里的「我的iPhone/」「iPhone/」前缀只去掉一次，显示的路径和输入的路径来回对得上。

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
                WorkspaceDisplayScope.device.sectionTitle(localDeviceName: device)
            )
        }
        XCTAssertEqual(WorkspaceDisplayScope.device.sectionTitle(localDeviceName: "iPhone"), "我的iPhone")
        XCTAssertEqual(WorkspaceDisplayScope.device.sectionTitle(localDeviceName: "iPad"), "我的iPad")
        XCTAssertEqual(WorkspaceDisplayScope.workspace.sectionTitle(localDeviceName: "iPhone"), "本地工作区")
        XCTAssertEqual(WorkspaceDisplayScope.iCloud.sectionTitle(localDeviceName: "iPad"), "iCloud工作区")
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

    // MARK: 地址栏：根文件夹也叫「我的iPhone」

    /// 文件面板里叫「我的iPhone」的那一行，逻辑路径是 `Device:我的iPhone/…`，显示成「iPhone/我的iPhone/…」。
    /// 输入显示的路径、或者把前缀写成「我的iPhone/」，都落到这一篇：前缀只去掉一次，后面的「我的iPhone」是根文件夹。
    func testAddressOfTheRootNamedLikeTheDeviceRoundTrips() {
        for device in ["iPhone", "iPad"] {
            let rootName = WorkspaceDisplayScope.device.sectionTitle(localDeviceName: device)
            let root = WorkspacePath.deviceLogicalRoot(forFolderName: rootName)
            let doc = "\(root)/a.md"
            let sibling = "\(root)/b.md"
            let nested = "\(root)/\(rootName)/a.md"
            let other = "Device:资料/a.md"
            // 「资料」排在前面，也有一篇 a.md：前缀多去掉一次的话会落到它上面
            let workspaceNames = ["斟酌笔记", "Device:资料", root]
            let documents: Set<String> = ["斟酌笔记/a.md", other, doc, sibling, nested]
            let folders: Set<String> = ["斟酌笔记", "Device:资料", root, "\(root)/\(rootName)"]
            let scopes: [String: WorkspaceDisplayScope] = ["斟酌笔记": .workspace, "Device:资料": .device, root: .device]
            func resolve(_ raw: String, from current: String? = nil) -> PathResolution {
                PathResolver.resolve(
                    raw, currentDocument: current, lastOpenedFolder: nil, workspaceNames: workspaceNames,
                    documents: documents, folders: folders, workspaceScopes: scopes
                )
            }
            func suggest(_ raw: String) -> String? {
                PathResolver.suggestedNewDocumentPath(
                    from: raw, currentDocument: nil, defaultWorkspace: "斟酌笔记", workspaceNames: workspaceNames,
                    documents: documents, folders: folders, workspaceScopes: scopes
                )
            }

            let shown = WorkspacePath.displayPath(of: doc, scopePrefix: device)
            XCTAssertEqual(shown, "\(device)/\(rootName)/a.md")
            XCTAssertEqual(WorkspacePath.copyablePath(of: doc, scopePrefix: device, style: .absolute), shown)
            XCTAssertEqual(WorkspacePath.displayPath(of: root, scopePrefix: device), "\(device)/\(rootName)")

            // 短地址的第一段是分区，两个根都有同名文稿时会命中前一个。完整地址才能指明这个根。
            XCTAssertEqual(resolve("\(rootName)/a.md"), .document(other))

            // 显示的路径、前缀写成「我的iPhone/」、前缀大小写不一样、省略扩展名：都落到这一篇
            for raw in [
                shown, "\(rootName)/\(rootName)/a.md", "\(device.lowercased())/\(rootName)/a.md",
                "\(rootName.uppercased())/\(rootName)/a.md", "\(device)/\(rootName)/a", "\(rootName)/\(rootName)/a",
            ] {
                XCTAssertEqual(resolve(raw), .document(doc), "输入：\(raw)")
                // 当前开着的是同一个根文件夹里的另一篇，也一样
                XCTAssertEqual(resolve(raw, from: sibling), .document(doc), "输入：\(raw)")
            }
            // 根文件夹本身
            for raw in ["\(device)/\(rootName)", "\(rootName)/\(rootName)", rootName] {
                XCTAssertEqual(resolve(raw), .folder(root), "输入：\(raw)")
            }
            // 里面同名的子文件夹：多写一层就是它，不跟根文件夹混
            for raw in ["\(device)/\(rootName)/\(rootName)/a.md", "\(rootName)/\(rootName)/\(rootName)/a.md"] {
                XCTAssertEqual(resolve(raw), .document(nested), "输入：\(raw)")
            }
            XCTAssertEqual(WorkspacePath.displayPath(of: nested, scopePrefix: device), "\(device)/\(rootName)/\(rootName)/a.md")
            // iPhone、iPad 的前缀都认作本机这一节
            let otherDevice = device == "iPhone" ? "iPad" : "iPhone"
            XCTAssertEqual(resolve("\(otherDevice)/\(rootName)/a.md"), .document(doc))
            XCTAssertEqual(resolve("我的\(otherDevice)/\(rootName)/a.md"), .document(doc))

            // 不存在的路径：建议建在这个根文件夹里
            for raw in ["\(device)/\(rootName)/新稿", "\(rootName)/\(rootName)/新稿", "\(rootName)/\(rootName)/新稿.md"] {
                XCTAssertEqual(suggest(raw), "\(root)/新稿.md", "输入：\(raw)")
            }
            XCTAssertEqual(suggest("\(device)/\(rootName)/\(rootName)/新稿"), "\(root)/\(rootName)/新稿.md")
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
