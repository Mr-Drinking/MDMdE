// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 每篇打开的文稿对应一个 UIDocument（ADR-007）：
//   · 自动保存、安全原子写入；
//   · 读入先按严格 UTF-8（去 BOM、统一 LF），失败再按 GB 18030 / Big5 / UTF-16 探测；
//   · 写出恒为 UTF-8、无 BOM、LF；
//   · 外部修改和冲突通过回调通知 DocumentSession，绝不静默覆盖未保存内容。

import Foundation
import MarkdownCore
import UIKit

final class MarkdownDocument: UIDocument {
    /// 磁盘与内存同步的纯文本内容。
    var text: String = ""

    /// 最近一次读入时的换行与 BOM 归一化报告。
    private(set) var lastNormalizationReport = NormalizationReport()

    /// 若读入时非 UTF-8 而回退到传统中文/通用编码，记录编码名称供轻提示。
    private(set) var detectedLegacyEncodingName: String?

    /// 是否已经完成首次打开。
    private(set) var hasOpened = false

    /// 供 UIDocument 在保存时直接向保活的编辑器索取最新纯文本（避免每次击键复制整篇字符串）。
    var textProvider: (() -> String)?

    /// 外部改写磁盘文件且 UIDocument 重新载入后回调。
    var onExternalReload: ((String) -> Void)?

    /// UIDocument 状态变化（如冲突、保存失败）回调。
    var onStateChanged: ((UIDocument.State) -> Void)?

    override init(fileURL url: URL) {
        super.init(fileURL: url)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDocumentStateChanged(_:)),
            name: UIDocument.stateChangedNotification,
            object: self
        )
    }

    @objc private func handleDocumentStateChanged(_ notification: Notification) {
        onStateChanged?(documentState)
    }

    /// 标记文稿已被用户修改，让 UIDocument 按系统节奏自动合并保存。
    func noteUserEdit() {
        updateChangeCount(.done)
    }

    override func contents(forType typeName: String) throws -> Any {
        let latest = textProvider?() ?? text
        text = latest
        return TextNormalizer.encode(latest)
    }

    override func load(fromContents contents: Any, ofType typeName: String?) throws {
        let rawData: Data
        if let data = contents as? Data {
            rawData = data
        } else if let wrapper = contents as? FileWrapper, let data = wrapper.regularFileContents {
            rawData = data
        } else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let decoded = Self.decodeText(from: rawData)
        lastNormalizationReport = decoded.report
        detectedLegacyEncodingName = decoded.legacyEncodingName

        let wasOpened = hasOpened
        let changed = (decoded.text != text)
        text = decoded.text
        hasOpened = true

        if wasOpened && changed {
            onExternalReload?(decoded.text)
        }
    }

    // MARK: - 解码：严格 UTF-8 优先，失败再按 GB 18030 / Big5 / UTF-16 探测（ADR-007）

    static func decodeText(from data: Data) -> (text: String, report: NormalizationReport, legacyEncodingName: String?) {
        if let utf8 = TextNormalizer.decodeUTF8(data) {
            return (utf8.text, utf8.report, nil)
        }

        // 非 UTF-8 候选编码：优先简体中文 GB 18030、繁体 Big5，其次 UTF-16 与系统探测
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        let big5 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
        let candidates: [(String.Encoding, String)] = [
            (String.Encoding(rawValue: gb18030), "GB18030"),
            (String.Encoding(rawValue: big5), "Big5"),
            (.utf16, "UTF-16"),
            (.isoLatin1, "ISO-8859-1"),
        ]

        var converted: NSString?
        let suggestedRaw = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: candidates.map { $0.0.rawValue },
                .useOnlySuggestedEncodingsKey: false,
            ],
            convertedString: &converted,
            usedLossyConversion: nil
        )

        if let converted {
            let normalized = normalizeNewlinesOnly(converted as String)
            let name = candidates.first(where: { $0.0.rawValue == suggestedRaw })?.1 ?? "非UTF-8编码"
            return (normalized.text, normalized.report, name)
        }

        for (encoding, name) in candidates {
            if let str = String(data: data, encoding: encoding) {
                let normalized = normalizeNewlinesOnly(str)
                return (normalized.text, normalized.report, name)
            }
        }

        // 兜底：无损替代解码，确保不会打不开文件
        let fallback = String(decoding: data, as: UTF8.self)
        let normalized = normalizeNewlinesOnly(fallback)
        return (normalized.text, normalized.report, "未知编码（已容错解码）")
    }

    private static func normalizeNewlinesOnly(_ raw: String) -> (text: String, report: NormalizationReport) {
        let data = Data(raw.utf8)
        if let result = TextNormalizer.decodeUTF8(data) {
            return result
        }
        return (raw, NormalizationReport())
    }
}
