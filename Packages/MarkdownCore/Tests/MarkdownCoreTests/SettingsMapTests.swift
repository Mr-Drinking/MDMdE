// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 设置的层级、名字和路径（`Settings://附件/斟酌笔记`）。
final class SettingsMapTests: XCTestCase {
    private let local = AssetFolderTarget.folder(UUID()), cloud = AssetFolderTarget.folder(UUID()), external = AssetFolderTarget.folder(UUID())
    private let namedLikeRoot = AssetFolderTarget.folder(UUID()), upper = AssetFolderTarget.folder(UUID()), lower = AssetFolderTarget.folder(UUID())
    private var map: SettingsMap {
        SettingsMap(
            folders: [
                .init(target: .localRoot, name: "根目录", section: "本地工作区"),
                .init(target: local, name: "斟酌笔记", section: "本地工作区"),
                .init(target: upper, name: "Notes", section: "本地工作区"),
                .init(target: .iCloudRoot, name: "根目录", section: "iCloud工作区"),
                .init(target: cloud, name: "斟酌笔记", section: "iCloud工作区"),
                .init(target: lower, name: "notes", section: "iCloud工作区"),
                .init(target: namedLikeRoot, name: "本地工作区根目录", section: "iCloud工作区"),
                .init(target: external, name: "资料", section: "我的iPhone"),
            ],
            components: [
                ("@braintree/sanitize-url@7.1.1", "@braintree/sanitize-url"), ("d3-array@2.12.1", "d3-array"), ("d3-array@3.2.4", "d3-array"),
                ("mermaid@12.0.0", "mermaid"),
            ]
        )
    }

    func testPaths() {
        let paths: [(SettingsPlace, String)] = [
            (.main, "Settings://"),
            (.navigationButtons, "Settings://返回和前进按钮"),
            (.attachments, "Settings://附件"),
            (.assetFolder(external), "Settings://附件/资料"),
            // 本地、iCloud 各有一个同名的，写上在哪一节才分得开；根目录总写上
            (.assetFolder(local), "Settings://附件/斟酌笔记（本地工作区）"),
            (.assetFolder(cloud), "Settings://附件/斟酌笔记（iCloud工作区）"),
            (.assetFolder(.localRoot), "Settings://附件/本地工作区根目录"),
            (.assetFolder(.iCloudRoot), "Settings://附件/iCloud工作区根目录"),
            (.assetFolder(namedLikeRoot), "Settings://附件/本地工作区根目录（iCloud工作区）"),
            (.assetFolder(upper), "Settings://附件/Notes（本地工作区）"),
            (.assetFolder(lower), "Settings://附件/notes（iCloud工作区）"),
            (.legalText(.gpl), "Settings://关于斟酌/法律信息/GPL-3.0"),
            (.component("@braintree/sanitize-url@7.1.1"), "Settings://关于斟酌/法律信息/第三方组件/@braintree/sanitize-url"),
            (.component("d3-array@2.12.1"), "Settings://关于斟酌/法律信息/第三方组件/d3-array@2.12.1"),
        ]
        for (place, path) in paths { XCTAssertEqual(map.path(to: place), path) }
    }

    /// 每一级都有名字、列在上一级里，写出来的路径各不相同，原样输入就回到它。
    func testEveryPathLeadsBack() {
        let all = map.all
        XCTAssertEqual(all.first, .main)
        XCTAssertEqual(Set(all.map { map.path(to: $0) }).count, all.count)
        XCTAssertTrue(SettingsPlace.LegalText.allCases.allSatisfy { all.contains(.legalText($0)) })
        for place in all {
            XCTAssertFalse(map.title(of: place).isEmpty, "\(place)")
            for child in map.children(of: place) { XCTAssertEqual(child.parent, place) }
            let path = map.path(to: place), inner = path.dropFirst(SettingsMap.prefix.count)
            for input in [path, path + "/", "settings：//\(inner)", "SETTINGS://\(inner.uppercased())"] {
                let found = PathResolver.resolve(
                    input, currentDocument: "笔记/甲.md", lastOpenedFolder: nil, workspaceNames: ["笔记"], documents: ["笔记/甲.md"], folders: ["笔记"],
                    settings: map
                )
                XCTAssertEqual(found, .settings(place), input)
            }
        }
    }

    /// 链接里分大小写：一字不差才算，只差大小写的找得到真名。
    func testLinksMatchCase() {
        for place in map.all {
            let inner = String(map.path(to: place).dropFirst(SettingsMap.prefix.count))
            for path in [inner, "/\(inner)/"] { XCTAssertEqual(map.match(path), .exact(place), path) }
            for wrong in [inner.uppercased(), inner.lowercased()] where wrong != inner { XCTAssertEqual(map.match(wrong), .caseMismatch(place), wrong) }
        }
        // 只差大小写的两个文件夹，各是各的
        let twins = SettingsMap(folders: [upper, lower].enumerated().map { .init(target: $1, name: ["Notes", "notes"][$0], section: "本地工作区") })
        XCTAssertEqual(twins.match("附件/Notes（本地工作区）"), .exact(.assetFolder(upper)))
        XCTAssertEqual(twins.match("附件/notes（本地工作区）"), .exact(.assetFolder(lower)))
        XCTAssertEqual(map.match("附件/没有的"), .missing)
        // 照页面上看到的名字写的：几个都叫这个，不去猜；别的只差大小写的，说的就是这一个
        XCTAssertEqual(map.match("附件/斟酌笔记"), .ambiguous([.assetFolder(local), .assetFolder(cloud)]))
        XCTAssertEqual(map.match("附件/Notes/"), .caseMismatch(.assetFolder(upper)))
        XCTAssertEqual(twins.match("附件/notes"), .caseMismatch(.assetFolder(lower)))
        let partial = SettingsMap(areFoldersListed: false)
        XCTAssertEqual(partial.match("附件/没有的"), .unknown)
        XCTAssertEqual(partial.match("附件"), .exact(.attachments))
        XCTAssertEqual(partial.match("没有的"), .missing)
    }

    func testUnknownPaths() {
        for path in ["没有的", "附件/没有的", "附件/斟酌笔记", "附件附件", "外观/附件", "设置/附件"] { XCTAssertNil(map.place(at: path), path) }
        // 不写开头的不找设置（作者定）
        for input in ["附件", "设置", "设置/附件", "关于斟酌/法律信息"] {
            XCTAssertEqual(
                PathResolver.resolve(input, currentDocument: nil, lastOpenedFolder: nil, workspaceNames: [], documents: [], folders: [], settings: map),
                .notFound, input
            )
        }
    }

    /// 文件夹、组件不在了，名字是空的，不会指到别的上面。
    func testMissingFolder() {
        let empty = SettingsMap()
        XCTAssertEqual(empty.title(of: .assetFolder(local)), "")
        XCTAssertEqual(empty.title(of: .component("mermaid@12.0.0")), "")
        XCTAssertEqual(empty.children(of: .attachments), [])
        XCTAssertNil(empty.place(at: "附件/资料"))
    }

    func testSearch() {
        XCTAssertEqual(map.search(""), map.all)
        XCTAssertEqual(map.search("gpl"), [.legalText(.gpl)])
        XCTAssertEqual(map.search("附件").prefix(1), [.attachments], "名字对得上的在前")
        XCTAssertEqual(Set(map.search("附件")), Set([.attachments] + map.children(of: .attachments)))
        XCTAssertEqual(map.children(of: .attachments).count, 8)
        XCTAssertEqual(map.search("附件/资料"), [.assetFolder(external)])
        XCTAssertEqual(map.search("settings"), [], "开头不算在路径里")
    }
}
