// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 粘贴、拖进文稿的文件（作者定，2026-12-12）：原样拷进附件文件夹，不转码；有原文件名就沿用。
// 图片插 `![](…)`；视频、音频插 `<video>`、`<audio>`，预览里能直接播放；别的文件（PDF、压缩包……）插普通链接。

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

    /// 存进附件文件夹用的名字（不含扩展名）和扩展名（不带点）。
    /// - Parameters:
    ///   - suggestedName: 原文件名（「文件」里的文件、「照片」里的照片会带），可能带也可能不带扩展名；没有就是 nil。
    ///   - fileExtension: 实际内容的扩展名，比如 `heic`、`pdf`。
    ///   - stamp: 没有原文件名时用的时间戳，比如 `20261212-153000`。
    public static func fileName(suggestedName: String?, fileExtension: String, kind: Kind, stamp: String) -> (base: String, ext: String) {
        let ext = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var base = (suggestedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !ext.isEmpty, base.lowercased().hasSuffix("." + ext.lowercased()) {
            base = String(base.dropLast(ext.count + 1))
        }
        base = sanitized(base)
        if base.isEmpty {
            base = (kind == .image ? "img-" : "file-") + stamp
        }
        return (base, ext)
    }

    /// 文件名里不能有「/」「:」和换行；去掉开头的「.」（文件面板不显示点开头的文件）和首尾空白。
    static func sanitized(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "/", ":": scalars.append("-")
            default:
                if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) { continue }
                scalars.append(scalar)
            }
        }
        var name = String(scalars).trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// 链接文字里的 `\`、`[`、`]` 要转义，否则链接在 Markdown 里断开。
    static func escapedLinkText(_ text: String) -> String {
        var result = ""
        for character in text {
            if character == "\\" || character == "[" || character == "]" { result.append("\\") }
            result.append(character)
        }
        return result
    }
}
