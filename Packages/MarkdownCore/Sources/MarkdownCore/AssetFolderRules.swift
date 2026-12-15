// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 附件（粘贴、拖进文稿的图片、视频和其他文件）放在哪（作者定，2026-12-12）：每个根文件夹各自选位置和文件夹名，外部文稿不加附件。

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
    /// 若用于根目录散文件（`forbiddingReservedRootNames == true`），额外禁止与系统保留目录（`Inbox`、`外部文稿`）撞名。
    public static func validatedFolderName(
        _ raw: String,
        forbiddingReservedRootNames: Bool = false
    ) -> String? {
        let name = FileNameCollisionRules.normalizedNFC(raw)
        guard !name.isEmpty,
              !name.hasPrefix("."),
              !name.contains("/"),
              !name.contains(":"),
              !name.unicodeScalars.contains(where: FileNameCollisionRules.isDisallowedControlScalar)
        else { return nil }
        if forbiddingReservedRootNames {
            let reserved = ["Inbox", "外部文稿"]
            if reserved.contains(where: { FileNameCollisionRules.equalsCaseInsensitively($0, name) }) {
                return nil
            }
        }
        return name
    }

    /// 选附件文件夹。
    /// - Parameters:
    ///   - documentPath: 文稿的逻辑路径，第一段是根文件夹，比如 `斟酌笔记/笔记/2026/周记.md`。
    ///   - placement: 就近或统一。
    ///   - hasFolder: 从文稿所在的文件夹往上第几级（0 是文稿所在的文件夹，最大是根文件夹）里已经有附件文件夹。
    /// - Returns: 附件文件夹在往上第几级，以及要不要新建。
    public static func choose(
        documentPath: String,
        placement: AssetPlacement,
        hasFolder: (_ levelsUp: Int) -> Bool
    ) -> (levelsUp: Int, needsCreate: Bool) {
        let top = max(documentPath.split(separator: "/").count - 2, 0)
        let order = placement == .nearest ? Array(0...top) : Array((0...top).reversed())
        for level in order where hasFolder(level) {
            return (level, false)
        }
        return (placement == .nearest ? 0 : top, true)
    }

    /// 选附件文件夹并保留磁盘上已有目录的真实大小写（如设置 `assets` 命中已有的 `Assets`）。
    /// 没有任何已有目录时返回配置的 `preferredName` 并标 `needsCreate = true`。
    public static func chooseFolder(
        documentPath: String,
        placement: AssetPlacement,
        preferredName: String,
        existingFolderName: (_ levelsUp: Int) -> String?
    ) -> (levelsUp: Int, folderName: String, needsCreate: Bool) {
        let top = max(documentPath.split(separator: "/").count - 2, 0)
        let order = placement == .nearest ? Array(0...top) : Array((0...top).reversed())
        for level in order {
            if let existing = existingFolderName(level) {
                return (level, existing, false)
            }
        }
        return (placement == .nearest ? 0 : top, preferredName, true)
    }

    /// 插进文稿的相对链接：往上几级就加几个 `../`。空格、括号、尖括号、引号和 `%`、`#`、`?`、`&` 转成百分号编码，
    /// 免得链接在 Markdown 里断开或被当成锚点、查询串；汉字照原样写，GitHub 和预览都认。
    public static func linkPath(levelsUp: Int, folderName: String, fileName: String) -> String {
        let raw = String(repeating: "../", count: max(levelsUp, 0)) + folderName + "/" + fileName
        var result = ""
        for scalar in raw.unicodeScalars {
            switch scalar {
            case " ": result += "%20"
            case "%": result += "%25"
            case "#": result += "%23"
            case "?": result += "%3F"
            case "(": result += "%28"
            case ")": result += "%29"
            case "<": result += "%3C"
            case ">": result += "%3E"
            // 视频、音频的链接写在 HTML 属性里
            case "\"": result += "%22"
            case "&": result += "%26"
            case "\\": result += "%5C"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    result += String(format: "%%%02X", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }
}
