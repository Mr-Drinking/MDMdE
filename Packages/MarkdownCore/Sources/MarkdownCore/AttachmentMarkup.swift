// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 粘贴、拖进文稿的文件（作者定，2026-12-12；2026-12-14 补：图片可按设置转 PNG / HEIF，粘贴后光标落在 [] 内）：
// 有原文件名就沿用；图片插 `![](…)`，视频、音频插 `<video>`、`<audio>`，别的文件插普通链接。

import Foundation

public enum AttachmentMarkup {
    public enum Kind: Equatable, Sendable {
        case image
        case video
        case audio
        case file
    }

    /// 插进文稿的那一段。`linkPath` 是 `AssetFolderRules.linkPath` 编过码的相对路径，`fileName` 是存下来的文件名。
    public static func markup(kind: Kind, linkPath: String, fileName: String) -> String {
        switch kind {
        case .image:
            return "![](\(linkPath))"
        case .video:
            return "<video src=\"\(linkPath)\" controls></video>"
        case .audio:
            return "<audio src=\"\(linkPath)\" controls></audio>"
        case .file:
            return "[\(escapedLinkText(fileName))](\(linkPath))"
        }
    }

    /// 图片标记 `![](…)` 里 `[]` 内部（`![` 之后）的 UTF-16 偏移；不是空 alt 图片标记时返回 `nil`。
    public static func imageAltCaretOffset(in markup: String) -> Int? {
        guard markup.hasPrefix("![](") else { return nil }
        return 2
    }

    /// 存进附件文件夹用的名字（不含扩展名）和扩展名（不带点）。
    /// - Parameters:
    ///   - suggestedName: 原文件名（「文件」里的文件、「照片」里的照片会带），可能带也可能不带扩展名；没有就是 nil。
    ///   - fileExtension: 实际内容的扩展名，比如 `heic`、`pdf`。
    ///   - replacingExtension: 图片转码后需要从原文件名末尾剥掉的旧扩展名（例如 `IMG_0001.HEIC` 转成 `png` 时传入 `HEIC`）。
    ///   - stamp: 没有原文件名时用的时间戳，比如 `20261212-153000`。
    public static func fileName(
        suggestedName: String?,
        fileExtension: String,
        replacingExtension: String? = nil,
        kind: Kind,
        stamp: String
    ) -> (base: String, ext: String) {
        let ext = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var base = (suggestedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let stripExt = (replacingExtension ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if !stripExt.isEmpty, base.lowercased().hasSuffix("." + stripExt.lowercased()) {
            base = String(base.dropLast(stripExt.count + 1))
        } else if !ext.isEmpty, base.lowercased().hasSuffix("." + ext.lowercased()) {
            base = String(base.dropLast(ext.count + 1))
        }
        base = sanitized(base)
        if base.isEmpty {
            base = (kind == .image ? "img-" : "file-") + stamp
        }
        return (base, ext)
    }

    /// 系统给的名字里「/」多半是磁盘上的「:」，都换成「-」，链接里不用编码；去掉控制符和换行（组合表情里的零宽连接符这类格式字符留着）、
    /// 开头的「.」（文件面板不显示点开头的文件）和首尾空白。
    static func sanitized(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "/", ":": scalars.append("-")
            default:
                if FileNameCollisionRules.isDisallowedControlScalar(scalar) { continue }
                scalars.append(scalar)
            }
        }
        var name = FileNameCollisionRules.normalizedNFC(String(scalars))
        // 同一循环中剥除前导点号与空白，防止 `". .secret"` 剥完一个点后留出隐藏点文件 `".secret"`
        while let first = name.unicodeScalars.first,
              first == "." || CharacterSet.whitespacesAndNewlines.contains(first)
        {
            name.unicodeScalars.removeFirst()
        }
        return FileNameCollisionRules.normalizedNFC(name)
    }

    /// 链接文字里的方括号配得上对的照原样写，配不上的会让链接断开，写成 HTML 实体。
    /// 不写成 `\[`、`\]`：预览把一对 `\[…\]` 当公式。
    static func escapedLinkText(_ text: String) -> String {
        var depth = 0, isBalanced = !text.contains("](") && !text.contains("[^")
        for character in text {
            if character == "[" { depth += 1 } else if character == "]" { depth -= 1 }
            if depth < 0 { isBalanced = false }
        }
        isBalanced = isBalanced && depth == 0
        return text.reduce(into: "") { result, character in
            switch character {
            case "\\": result += "\\\\"
            case "[" where !isBalanced: result += "&#91;"
            case "]" where !isBalanced: result += "&#93;"
            default: result.append(character)
            }
        }
    }
}
