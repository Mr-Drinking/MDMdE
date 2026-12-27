// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置里的一页。设置是一个标签页（`TabPage.settings`）：每进一级，它的前进后退记录里多一条，返回、右滑再一级一级退出来。
// 各级叫什么、路径怎么写在 SettingsMap.swift。

import Foundation

/// 设置「附件」里的一行：哪个根文件夹。只记标识，要用时现查：那一页开着的时候，文件夹可能在别的窗口里改了名、移除了。
/// 拿着打开时的记录去存，会存到旧名字底下，被以后同名的新文件夹捡到。
public enum AssetFolderTarget: Hashable, Sendable {
    case folder(UUID)
    /// 本地、iCloud 根目录下散着的文稿
    case localRoot, iCloudRoot

    public var isRoot: Bool { if case .folder = self { false } else { true } }
}

public enum SettingsPlace: Hashable, Sendable {
    case main
    case iCloud, appearance, editor, preview, tabs, navigationButtons, files
    /// 附件：图片格式，和各个根文件夹放在哪里
    case attachments
    case assetFolder(AssetFolderTarget)
    case about, legal
    case legalText(LegalText)
    case thirdParty
    /// 一个第三方组件，记它在清单里的标识
    case component(String)

    /// 法律信息里能看全文的几份
    public enum LegalText: Hashable, CaseIterable, Sendable {
        case gpl, linkingException, trademarks
        /// 移植进来的代码
        case chromium, vscodeLists, vscodeMatching, markdownIt
    }

    /// 上一级，第一级为 nil。
    public var parent: SettingsPlace? {
        switch self {
        case .main: nil
        case .iCloud, .appearance, .editor, .preview, .tabs, .navigationButtons, .files, .attachments, .about: .main
        case .assetFolder: .attachments
        case .legal: .about
        case .legalText, .thirdParty: .legal
        case .component: .thirdParty
        }
    }

    /// 从第一级一路到这一级，路径照它写。
    public var trail: [SettingsPlace] { (parent?.trail ?? []) + [self] }
}

/// 只存「开着设置」，不存停在哪一级，重开 App 从第一级开始：各级以后会增减、改名，存下的读不出来，那个标签页的记录就整条丢了。
extension SettingsPlace: Codable {
    public init(from decoder: any Decoder) throws { self = .main }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode("main")
    }
}
