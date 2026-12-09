// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 每篇打开的文稿对应一个 UIDocument（ADR-007）：
//   · 自动保存、安全原子写入；
//   · 读入先按严格 UTF-8（去 BOM、统一 LF），失败再按非有损 GB 18030 / Big5 / UTF-16 探测；
//   · 非 UTF-8 或解码有损文件以只读态打开，需用户确认「转为 UTF-8 并编辑」后才允许写盘；
//   · 外部修改冲突期间严格锁死写盘（暂停 autosave 与保存），覆写 presentedItemDidChange 感知前台外部修改，
//     支持 NSFileVersion 冲突版本查看与解决，每次落盘同步回调更新修改时间。

import Foundation
import MarkdownCore
import UIKit

private nonisolated final class WriteGate: @unchecked Sendable {
    private let lock = NSLock()
    private var blocked = false

    var isBlocked: Bool {
        lock.lock()
        defer { lock.unlock() }
        return blocked
    }

    func setBlocked(_ value: Bool) {
        lock.lock()
        blocked = value
        lock.unlock()
    }
}

/// 从后台回调回到主线程时用的弱引用盒子（只在主线程上解引用）。
private nonisolated final class WeakDocumentBox: @unchecked Sendable {
    weak var document: MarkdownDocument?

    init(_ document: MarkdownDocument) {
        self.document = document
    }
}

final class MarkdownDocument: UIDocument {
    /// 磁盘与内存同步的纯文本内容。
    var text: String = ""

    /// 最近一次读入时的换行与 BOM 归一化报告。
    private(set) var lastNormalizationReport = NormalizationReport()

    /// 若读入时非 UTF-8 或解码存在替换字符，记录编码名称。
    private(set) var detectedLegacyEncodingName: String?

    /// 是否非 UTF-8 或存在有损解码（为 true 时禁止静默写盘，需用户明确确认转换）。
    private(set) var isLossyOrLegacy = false

    /// 是否已经完成首次打开。
    private(set) var hasOpened = false

    /// 最近一次读入或交给系统写盘的文本。判断磁盘变化是不是自己写的，用它而不是 `text`：
    /// `text` 会随停笔防抖更新，比磁盘上的内容新，拿它比对会把自己的自动保存误判成外部修改。
    private(set) var lastPersistedText = ""

    /// 供外部查询/控制写盘锁定（冲突期间或未确认转换的非 UTF-8 文件期间禁止写盘）。
    private nonisolated let writeGate = WriteGate()
    var isWriteBlocked: Bool {
        get { writeGate.isBlocked }
        set { writeGate.setBlocked(newValue) }
    }

    /// 供 UIDocument 在保存时直接向保活的编辑器索取最新纯文本。
    var textProvider: (() -> String)?

    /// 外部改写磁盘文件且 UIDocument 重新载入后回调。
    var onExternalReload: ((String) -> Void)?

    /// UIDocument 状态变化（如冲突、保存失败）回调。
    var onStateChanged: ((UIDocument.State) -> Void)?

    /// 前台期间 NSFilePresenter 检测到外部改动时回调。
    var onPresentedItemDidChange: (() -> Void)?

    /// 每次 UIDocument 成功写盘（含自动保存）后回调，用于同步更新已知磁盘修改时间。
    var onDidSaveToDisk: (() -> Void)?

    override init(fileURL url: URL) {
        super.init(fileURL: url)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDocumentStateChanged(_:)),
            name: UIDocument.stateChangedNotification,
            object: self
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleDocumentStateChanged(_ notification: Notification) {
        onStateChanged?(documentState)
    }

    nonisolated override func presentedItemDidChange() {
        super.presentedItemDidChange()
        // 系统在文件协调队列上调用这里；回主线程时只带一个弱引用盒子，不把文稿对象本身跨隔离区传递
        let box = WeakDocumentBox(self)
        Task { @MainActor in
            box.document?.onPresentedItemDidChange?()
        }
    }

    /// 标记文稿已被用户修改，让 UIDocument 按系统节奏自动合并保存。
    func noteUserEdit() {
        guard !isWriteBlocked else { return }
        updateChangeCount(.done)
    }

    override func autosave(completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        if writeGate.isBlocked {
            completionHandler?(false)
            return
        }
        super.autosave(completionHandler: completionHandler)
    }

    override func contents(forType typeName: String) throws -> Any {
        if writeGate.isBlocked {
            throw CocoaError(.fileWriteNoPermission)
        }
        let latest = textProvider?() ?? text
        text = latest
        // UIDocument 在主线程取内容、在后台写盘；先记下即将写入的文本，后台写完之前的比对也不会误报冲突
        lastPersistedText = latest
        return TextNormalizer.encode(latest)
    }

    nonisolated override func writeContents(
        _ contents: Any,
        andAttributes additionalFileAttributes: [AnyHashable: Any]?,
        safelyTo url: URL,
        for saveOperation: UIDocument.SaveOperation
    ) throws {
        if writeGate.isBlocked {
            throw CocoaError(.fileWriteNoPermission)
        }
        try super.writeContents(contents, andAttributes: additionalFileAttributes, safelyTo: url, for: saveOperation)
        let box = WeakDocumentBox(self)
        Task { @MainActor in
            box.document?.onDidSaveToDisk?()
        }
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
        isLossyOrLegacy = decoded.isLossyOrLegacy

        let wasOpened = hasOpened
        let changed = (decoded.text != text)
        hasOpened = true
        lastPersistedText = decoded.text

        if wasOpened {
            if changed {
                if !hasUnsavedChanges {
                    text = decoded.text
                }
                onExternalReload?(decoded.text)
            }
        } else {
            text = decoded.text
        }
    }

    /// 返回当前未解决的 NSFileVersion 冲突版本列表。
    func unresolvedConflictVersions() -> [NSFileVersion] {
        NSFileVersion.unresolvedConflictVersionsOfItem(at: fileURL) ?? []
    }

    func markAllConflictsResolved() {
        for version in unresolvedConflictVersions() {
            version.isResolved = true
        }
    }

    // MARK: - 严格无损解码：严格 UTF-8 优先，失败再按非有损 GB 18030 / Big5 / UTF-16 探测（ADR-007）

    nonisolated struct DecodedTextResult: Sendable {
        let text: String
        let report: NormalizationReport
        let legacyEncodingName: String?
        let isLossyOrLegacy: Bool
    }

    /// 纯函数，任何线程都能调用（全文搜索在后台任务里用它解码磁盘上的文稿）。
    nonisolated static func decodeText(from data: Data) -> DecodedTextResult {
        if let utf8 = TextNormalizer.decodeUTF8(data) {
            return DecodedTextResult(text: utf8.text, report: utf8.report, legacyEncodingName: nil, isLossyOrLegacy: false)
        }

        // 非 UTF-8 候选编码（禁用有损转换，去掉无条件匹配任意字节的 ISO-8859-1）
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        let big5 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
        let candidates: [(String.Encoding, String)] = [
            (String.Encoding(rawValue: gb18030), "GB18030"),
            (String.Encoding(rawValue: big5), "Big5"),
            (.utf16, "UTF-16"),
            (.utf16LittleEndian, "UTF-16 LE"),
            (.utf16BigEndian, "UTF-16 BE"),
        ]

        var converted: NSString?
        var usedLossy: ObjCBool = false
        let suggestedRaw = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: candidates.map { $0.0.rawValue },
                .useOnlySuggestedEncodingsKey: true,
                .allowLossyKey: false,
            ],
            convertedString: &converted,
            usedLossyConversion: &usedLossy
        )

        if let converted, !usedLossy.boolValue {
            let normalized = normalizeNewlinesOnly(converted as String)
            let name = candidates.first(where: { $0.0.rawValue == suggestedRaw })?.1 ?? "传统编码"
            return DecodedTextResult(text: normalized.text, report: normalized.report, legacyEncodingName: name, isLossyOrLegacy: true)
        }

        for (encoding, name) in candidates {
            if let str = String(data: data, encoding: encoding) {
                let normalized = normalizeNewlinesOnly(str)
                return DecodedTextResult(text: normalized.text, report: normalized.report, legacyEncodingName: name, isLossyOrLegacy: true)
            }
        }

        // 只读容错展示：包含无法识别字节时绝不静默写回磁盘
        let fallback = String(decoding: data, as: UTF8.self)
        let normalized = normalizeNewlinesOnly(fallback)
        return DecodedTextResult(
            text: normalized.text,
            report: normalized.report,
            legacyEncodingName: "包含无法识别字节的编码",
            isLossyOrLegacy: true
        )
    }

    nonisolated private static func normalizeNewlinesOnly(_ raw: String) -> (text: String, report: NormalizationReport) {
        let data = Data(raw.utf8)
        if let result = TextNormalizer.decodeUTF8(data) {
            return result
        }
        return (raw, NormalizationReport())
    }
}
