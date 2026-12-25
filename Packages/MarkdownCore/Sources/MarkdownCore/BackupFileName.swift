// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 冲突副本和关页时另存的副本叫什么名字（ADR-007）。只算名字，不碰磁盘：同名时加序号由调用方做。
///
/// 这里的 `ext` 都是带点的扩展名（`.md`），没有扩展名传空串；返回的是不含扩展名的那一段。
public enum BackupFileName {
    /// 名字加扩展名最多占多少 UTF-8 字节：APFS 单段文件名上限 255 字节，留 8 字节给重名时加的序号（` 999` 这类）。
    public static let maxNameUTF8Bytes = 255 - 8

    /// 冲突副本里来源那一段（设备名）最多占多少 UTF-8 字节。
    public static let maxLabelUTF8Bytes = 48

    /// 冲突副本：`<原名> (冲突副本 <来源> <时间>)`。来源一般是存下那一版的设备名，清理后为空时写「冲突版本」。
    public static func conflictCopy(stem: String, label: String, stamp: String, ext: String) -> String {
        let sanitizedLabel = sanitizedComponent(label, maxUTF8Bytes: maxLabelUTF8Bytes)
        let labelPart = sanitizedLabel.isEmpty ? "冲突版本" : sanitizedLabel
        return boundedBaseName(stem: stem, suffix: " (冲突副本 \(labelPart) \(stamp))", ext: ext)
    }

    /// 关页时改动存不进原件、另存的那一份：`<原名> (未保存的更改 <时间>)`。
    public static func unsavedCopy(stem: String, stamp: String, ext: String) -> String {
        boundedBaseName(stem: stem, suffix: " (未保存的更改 \(stamp))", ext: ext)
    }

    /// 转成 UTF-8 之前另存的原件：`<原名> (转换前的原件 <时间>)`。
    public static func originalBeforeConversion(stem: String, stamp: String, ext: String) -> String {
        boundedBaseName(stem: stem, suffix: " (转换前的原件 \(stamp))", ext: ext)
    }

    /// 清理备份文件名中的路径分隔符、控制符与换行（设备名里组合表情的零宽连接符留着），并按字符边界截断至给定 UTF-8 字节上限。
    public static func sanitizedComponent(_ raw: String, maxUTF8Bytes: Int) -> String {
        var cleaned = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "/", ":": cleaned.append("-")
            default:
                if FileNameCollisionRules.isDisallowedControlScalar(scalar) {
                    continue
                }
                cleaned.append(scalar)
            }
        }
        return truncatedUTF8(String(cleaned).trimmingCharacters(in: .whitespaces), maxBytes: maxUTF8Bytes)
    }

    /// 按 APFS 255 字节单段文件名上限截断 `stem`，预留重名序号（如 ` 999`）与扩展名空间，防止长中文名触发 `ENAMETOOLONG` 锁死冲突横幅。
    /// `suffix` 整段保留；连 `suffix` 都放不下，或者 `stem` 截完是空的，就只用 `suffix`（去掉首尾空格，再截到上限）。
    public static func boundedBaseName(stem: String, suffix: String, ext: String) -> String {
        let fixedBytes = suffix.utf8.count + ext.utf8.count
        let stemBudget = max(0, maxNameUTF8Bytes - fixedBytes)
        let clippedStem = truncatedUTF8(stem, maxBytes: stemBudget)
        if clippedStem.isEmpty {
            return truncatedUTF8(suffix.trimmingCharacters(in: .whitespaces), maxBytes: max(1, maxNameUTF8Bytes - ext.utf8.count))
        }
        return clippedStem + suffix
    }

    /// 按字符（字形簇）截到不超过 `maxBytes` 个 UTF-8 字节：不把一个汉字或一个组合表情从中间截开。截过的去掉首尾空格。
    static func truncatedUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        if text.utf8.count <= maxBytes { return text }
        var result = ""
        var used = 0
        for ch in text {
            let bytes = ch.utf8.count
            if used + bytes > maxBytes { break }
            result.append(ch)
            used += bytes
        }
        return result.trimmingCharacters(in: .whitespaces)
    }
}
