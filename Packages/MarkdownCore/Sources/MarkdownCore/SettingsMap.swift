// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置各级的名字和路径（`Settings://附件/Local:斟酌笔记`）：写出来、照着找回去、按名字搜。规矩和文稿的路径一样，只是开头一定要写。

import Foundation

extension SettingsPlace {
    /// 名字写死的各级。根文件夹、第三方组件叫什么要查，为 nil。
    public var fixedTitle: String? {
        switch self {
        case .main: "设置"
        case .iCloud: "iCloud"
        case .appearance: "外观"
        case .editor: "编辑器"
        case .preview: "预览"
        case .tabs: "标签页"
        case .navigationButtons: "返回和前进按钮"
        case .files: "文件"
        case .attachments: "附件"
        case .about: "关于斟酌"
        case .legal: "法律信息"
        case .legalText(let text): text.title
        case .thirdParty: "第三方组件"
        case .assetFolder, .component: nil
        }
    }
}

extension SettingsPlace.LegalText {
    public var title: String {
        switch self {
        case .gpl: "GPL-3.0"
        case .linkingException: "libgit2链接例外"
        case .trademarks: "名称与品牌"
        case .chromium: "Chromium"
        case .vscodeLists: "VS Code（列表）"
        case .vscodeMatching: "VS Code（链接）"
        case .markdownIt: "markdown-it"
        }
    }
}

/// 每一级下面有哪些。根文件夹随时会增减、改名，要用时现拼一份，不留着。
public struct SettingsMap: Sendable {
    /// 「附件」里列着的一个根文件夹或根目录。
    public struct Folder: Sendable {
        public let target: AssetFolderTarget
        /// 在哪一处（本地、iCloud、外部）。写进路径、独立成页时用它开头（`Local:斟酌笔记`、`Local:`）
        public let scope: WorkspaceScope
        /// 在那一节里叫什么。页面上按节分开列，只写它
        public let name: String

        public init(target: AssetFolderTarget, scope: WorkspaceScope, name: String) {
            self.target = target
            self.scope = scope
            self.name = name
        }
    }

    public static let prefix = "Settings://"

    private let folders: [(target: AssetFolderTarget, title: String)]
    private let components: [(id: String, title: String)]
    private let areFoldersListed: Bool

    /// - Parameters:
    ///   - areFoldersListed: 根文件夹列齐了。iCloud 还没扫到时没有，「附件」里找不到的，不能说没有。
    ///   - components: 第三方组件，标识是 `ThirdPartyNotices.Component.id`。同名不同版本的，名字写成标识（`d3-array@2.12.1`）。
    public init(folders: [Folder] = [], areFoldersListed: Bool = true, components: [(id: String, name: String)] = []) {
        self.areFoldersListed = areFoldersListed
        // 自己成一页、写进路径时前面没有小标题，统一用所在处加冒号作单段前缀（`Local:斟酌笔记`、`iCloud:斟酌笔记`、`External:资料`）；
        // 根目录散文件末尾带冒号、不接名字（`Local:`、`iCloud:`），不与普通文件夹撞名，每一截 `/` 都对应完整页面。
        self.folders = folders.map { folder in
            assert(folder.target != .localRoot || folder.scope == .local)
            assert(folder.target != .iCloudRoot || folder.scope == .iCloud)
            assert(folder.target.isRoot || !folder.name.isEmpty)
            let title = folder.target.isRoot ? "\(folder.scope.scheme):" : "\(folder.scope.scheme):\(folder.name)"
            return (folder.target, title)
        }
        let componentCounts = Dictionary(components.map { ($0.name, 1) }, uniquingKeysWith: +)
        self.components = components.map { ($0.id, componentCounts[$0.name] == 1 ? $0.name : $0.id) }
    }

    /// 这一级的名字，地址栏、标签条、菜单、路径里都用它；第一级也是页面顶上的大标题。文件夹、组件已经不在了为空。
    public func title(of place: SettingsPlace) -> String {
        switch place {
        case .assetFolder(let target): folders.first { $0.target == target }?.title ?? ""
        case .component(let id): components.first { $0.id == id }?.title ?? ""
        default: place.fixedTitle ?? ""
        }
    }

    /// 下一级，先后和页面上列的一样。
    public func children(of place: SettingsPlace) -> [SettingsPlace] {
        switch place {
        case .main: [.iCloud, .appearance, .editor, .preview, .tabs, .navigationButtons, .files, .attachments, .about]
        case .attachments: folders.map { .assetFolder($0.target) }
        case .about: [.legal]
        case .legal:
            [.gpl, .linkingException, .trademarks].map(SettingsPlace.legalText) + [.thirdParty]
                + [.chromium, .vscodeLists, .vscodeMatching, .markdownIt].map(SettingsPlace.legalText)
        case .thirdParty: components.map { .component($0.id) }
        case .iCloud, .appearance, .editor, .preview, .tabs, .navigationButtons, .files, .assetFolder, .legalText, .component: []
        }
    }

    /// 写全的路径，第一级是`Settings://`。地址栏点开、拷贝路径写它。
    public func path(to place: SettingsPlace) -> String { Self.prefix + inner(place) }

    /// `path(to:)` 去掉开头。第一级就是设置自己，不写名字
    private func inner(_ place: SettingsPlace) -> String {
        place.trail.dropFirst().map { title(of: $0) }.joined(separator: "/")
    }

    /// `Settings://`后面写的是哪一级，没有这一级为 nil。和文稿路径一样，地址栏里不分大小写，前后多写的斜杠不算。
    public func place(at path: String) -> SettingsPlace? { place(at: path, .caseInsensitive) }

    /// 链接里写的是哪一级。
    public enum Match: Equatable, Sendable {
        case exact(SettingsPlace)
        /// 只差大小写，真名是这一级。
        case caseMismatch(SettingsPlace)
        case missing
        /// 根文件夹还没列齐，说不出有没有。
        case unknown
    }

    /// 链接里写的分大小写，和指着文稿的一样（`LocalLinkMatch`）。
    public func match(_ path: String) -> Match {
        let path = path.trimmingCharacters(in: Self.padding)
        if let place = place(at: path, []) { return .exact(place) }
        // 同处有两个只差大小写的文件夹时，只把前缀写错大小写的（`local:notes`）优先对回文件夹名一字不差的那一个
        if let normalized = canonicalizingAttachmentScope(in: path), let place = place(at: normalized, []) { return .caseMismatch(place) }
        if let place = place(at: path, .caseInsensitive) { return .caseMismatch(place) }
        let attachments = title(of: .attachments) + "/"
        guard path.removing(prefix: attachments) != nil else { return .missing }
        return areFoldersListed ? .missing : .unknown
    }

    /// 把 `附件/` 后面写错大小写的前缀（`local:`、`icloud:`、`external:`）改回标准大小写，文件夹名不动。
    private func canonicalizingAttachmentScope(in path: String) -> String? {
        let attachments = title(of: .attachments) + "/"
        guard let rest = path.removing(prefix: attachments) else { return nil }
        for scope in WorkspaceScope.allCases {
            let prefix = "\(scope.scheme):"
            let length = prefix.unicodeScalars.count, head = String(rest.unicodeScalars.prefix(length))
            if head != prefix, head.compare(prefix, options: .caseInsensitive) == .orderedSame {
                return attachments + prefix + String(rest.unicodeScalars.dropFirst(length))
            }
        }
        return nil
    }

    /// 前后多写的，不算
    private static let padding = CharacterSet(charactersIn: "/").union(.whitespacesAndNewlines)

    private func place(at path: String, _ options: String.CompareOptions) -> SettingsPlace? {
        let path = path.trimmingCharacters(in: Self.padding)
        return path.isEmpty ? .main : find(path, under: .main, options)
    }

    private func find(_ path: String, under place: SettingsPlace, _ options: String.CompareOptions) -> SettingsPlace? {
        let parts = WorkspacePath.components(of: path, omittingEmpty: false)
        for child in children(of: place) {
            let title = title(of: child)
            if path.compare(title, options: options) == .orderedSame { return child }
            // 组件的名字里有斜杠（`@braintree/sanitize-url`），名字占几段就比几段
            let length = WorkspacePath.components(of: title).count
            if parts.count > length, parts.prefix(length).joined(separator: "/").compare(title, options: options) == .orderedSame,
               let found = find(parts.dropFirst(length).joined(separator: "/"), under: child, options) { return found }
        }
        return nil
    }

    /// 从第一级往下，每一级后面紧跟着它里面的。
    var all: [SettingsPlace] {
        func below(_ place: SettingsPlace) -> [SettingsPlace] { [place] + children(of: place).flatMap(below) }
        return below(.main)
    }

    /// 按名字、路径模糊找，排法和找文稿一样。空着的列出全部。
    public func search(_ needle: String) -> [SettingsPlace] {
        PathResolver.ranked(all, matching: needle, name: title(of:), path: inner)
    }
}
