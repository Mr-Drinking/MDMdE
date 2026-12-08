// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 「锁定 UTF-8 与 LF」：读入时去掉 BOM、统一换行符，并报告原文件是什么情况；写出时恒为 UTF-8 无 BOM 加 LF。

import Foundation

public enum LineEnding: String, Equatable, Sendable {
    case none, lf, crlf, cr, mixed
}

public struct NormalizationReport: Equatable, Sendable {
    public var hadBOM = false
    public var lineEnding: LineEnding = .none

    public init(hadBOM: Bool = false, lineEnding: LineEnding = .none) {
        self.hadBOM = hadBOM
        self.lineEnding = lineEnding
    }

    /// 归一化是否改动了内容。为 true 且文件在 Git 仓库里时，应先提示用户：整个文件会显示为已修改。
    public var changed: Bool { hadBOM || lineEnding == .crlf || lineEnding == .cr || lineEnding == .mixed }
}

public enum TextNormalizer {

    /// 严格按 UTF-8 解码（遇到非法字节返回 nil，由调用方再走编码探测）。
    public static func decodeUTF8(_ data: Data) -> (text: String, report: NormalizationReport)? {
        var bytes = [UInt8](data)
        var report = NormalizationReport()
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            report.hadBOM = true
            bytes.removeFirst(3)
        }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var lf = 0, crlf = 0, cr = 0
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x0D {
                if i + 1 < bytes.count, bytes[i + 1] == 0x0A { crlf += 1; i += 1 } else { cr += 1 }
                output.append(0x0A)
            } else {
                if b == 0x0A { lf += 1 }
                output.append(b)
            }
            i += 1
        }
        let kinds = [lf, crlf, cr].filter { $0 > 0 }.count
        if kinds > 1 { report.lineEnding = .mixed }
        else if crlf > 0 { report.lineEnding = .crlf }
        else if cr > 0 { report.lineEnding = .cr }
        else if lf > 0 { report.lineEnding = .lf }

        guard let text = String(validatingUTF8Bytes: output) else { return nil }
        return (text, report)
    }

    /// 写盘用：UTF-8、无 BOM、LF。
    public static func encode(_ text: String) -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        var previousWasCR = false
        for b in text.utf8 {
            if b == 0x0D { bytes.append(0x0A); previousWasCR = true; continue }
            if b == 0x0A && previousWasCR { previousWasCR = false; continue }
            previousWasCR = false
            bytes.append(b)
        }
        return Data(bytes)
    }

    /// 退出或关闭 Markdown 文稿时将末尾锁死在恰好一行空行（标准 LF 单尾换行）：
    /// · 去掉末尾多余空行（含仅由空格/制表符构成的尾部空行）；
    /// · 保留最后一个非空内容行上的尾部空格（不破坏 Markdown 双空格硬换行）；
    /// · 非空文稿恒以单个 `\n` 结尾；纯空白文稿归零为空串。
    public static func normalizeMarkdownTrailingNewline(_ text: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count + 1)
        var previousWasCR = false
        for b in text.utf8 {
            if b == 0x0D { bytes.append(0x0A); previousWasCR = true; continue }
            if b == 0x0A && previousWasCR { previousWasCR = false; continue }
            previousWasCR = false
            bytes.append(b)
        }

        // 从末尾逐行回退，跳过所有空行或仅含空格/制表符的尾部空白行
        var end = bytes.count
        while end > 0 {
            // 定位当前尾部行的起始（上一个 0x0A 之后或 0）
            var lineStart = end
            while lineStart > 0 && bytes[lineStart - 1] != 0x0A {
                lineStart -= 1
            }
            var lineIsBlank = true
            var i = lineStart
            while i < end {
                let b = bytes[i]
                if b != 0x20 && b != 0x09 {
                    lineIsBlank = false
                    break
                }
                i += 1
            }
            if lineIsBlank {
                // 连同这一行前面的换行符一起截断
                end = lineStart > 0 ? lineStart - 1 : 0
            } else {
                break
            }
        }

        guard end > 0 else { return "" }
        bytes.removeSubrange(end..<bytes.count)
        bytes.append(0x0A)
        return String(decoding: bytes, as: UTF8.self)
    }
}

extension String {
    /// 字节序列不是合法 UTF-8 时返回 nil（String(decoding:as:) 会悄悄替换成 U+FFFD，这里不能用）。
    fileprivate init?(validatingUTF8Bytes bytes: [UInt8]) {
        guard let s = String(bytes: bytes, encoding: .utf8) else { return nil }
        self = s
    }
}
