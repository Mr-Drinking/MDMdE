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
}

extension String {
    /// 字节序列不是合法 UTF-8 时返回 nil（String(decoding:as:) 会悄悄替换成 U+FFFD，这里不能用）。
    fileprivate init?(validatingUTF8Bytes bytes: [UInt8]) {
        guard let s = String(bytes: bytes, encoding: .utf8) else { return nil }
        self = s
    }
}
