// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 附件（粘贴、拖进文稿的图片、视频和其他文件）放在哪（作者定，2026-12-12）：每个根文件夹各自选位置和文件夹名。

import Foundation

/// 附件文件夹的位置。
public enum AssetPlacement: String, Codable, CaseIterable, Sendable {
    /// 就近：从文稿所在的文件夹往上找，用最近的一个；一个都没有就在文稿旁边新建。
    case nearest
    /// 统一：从根文件夹往下找，用最上层的一个；一个都没有就在根文件夹里新建。
    case topmost
}

/// 一个根文件夹的附件设置。
public struct AssetFolderSetting: Codable, Equatable, Sendable {
    public var placement: AssetPlacement
    public var folderName: String

    public init(placement: AssetPlacement = .nearest, folderName: String = AssetFolderRules.defaultFolderName) {
        self.placement = placement
        self.folderName = folderName
    }

    /// 没设过的根文件夹用这个：和原来一样，放在文稿旁边的 `assets/`。
    public static let standard = AssetFolderSetting()
}

public enum AssetFolderRules {
    public static let defaultFolderName = "assets"

    /// 检查用户填的文件夹名，返回 NFC 规范化并去掉首尾空白后的名字。空的、带「/」「:」、控制符或换行的不行
    /// （零宽连接符这类格式字符可以，见 `FileNameCollisionRules.isDisallowedControlScalar`）；
    /// 以「.」开头的也不行：文件面板不显示点开头的文件夹，用户会找不到自己的附件。
    /// 若用于根目录散文件（`forbiddingReservedRootNames == true`），额外禁止与系统保留目录（`Inbox`）撞名。
    public static func validatedFolderName(
        _ raw: String,
        forbiddingReservedRootNames: Bool = false
    ) -> String? {
        let name = FileNameCollisionRules.normalizedNFC(raw)
        guard !name.isEmpty,
              !WorkspacePath.isDotName(name),
              !name.hasScalar("/"),
              !name.hasScalar(":"),
              !name.unicodeScalars.contains(where: FileNameCollisionRules.isDisallowedControlScalar)
        else { return nil }
        if forbiddingReservedRootNames && !FileTreeCreateRules.isValidAppRootFolderName(name) {
            return nil
        }
        return name
    }

    /// 选附件文件夹并保留磁盘上已有目录的真实大小写（如设置 `assets` 命中已有的 `Assets`）。
    /// 没有任何已有目录时返回配置的 `preferredName` 并标 `needsCreate = true`。
    public static func chooseFolder(
        documentPath: String,
        placement: AssetPlacement,
        preferredName: String,
        existingFolderName: (_ levelsUp: Int) -> String?
    ) -> (levelsUp: Int, folderName: String, needsCreate: Bool) {
        let top = max(WorkspacePath.components(of: documentPath).count - 2, 0)
        let order = placement == .nearest ? Array(0...top) : Array((0...top).reversed())
        for level in order {
            if let existing = existingFolderName(level) {
                return (level, existing, false)
            }
        }
        return (placement == .nearest ? 0 : top, preferredName, true)
    }

    /// 插进文稿的相对链接：往上几级就加几个 `../`。
    public static func linkPath(levelsUp: Int, folderName: String, fileName: String) -> String {
        LinkAddress.encoded(String(repeating: "../", count: max(levelsUp, 0)) + folderName + "/" + fileName)
    }
}
