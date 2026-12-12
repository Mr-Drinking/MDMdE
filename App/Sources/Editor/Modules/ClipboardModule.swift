// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 剪贴板与拖入模块（ADR-007 / ADR-012）：
//   · 默认写作模式（关闭行号）：直接接管系统「拷贝 / 剪切」，写入干净语义 HTML（public.html）与纯文本后备，
//     粘贴到系统备忘录、邮件、Pages、微信时呈现富文本，且公式保留干净源码不会出现 KaTeX 双重 DOM 炸裂；
//   · 源码模式（打开行号）：直接接管系统「拷贝 / 剪切」，仅写入纯 Markdown 源码；
//   · 不在编辑菜单里额外塞入「拷贝为富文本 / 拷贝Markdown源码」冗余按钮。

import MarkdownCore
import UIKit
import UniformTypeIdentifiers

final class ClipboardModule: NSObject, EditorModule, UITextPasteDelegate {
    private unowned let textView: EditorTextView
    private var showsLineNumbers: Bool
    private let onDidProgrammaticEdit: () -> Void
    private let onShowToast: ((String) -> Void)?
    private let onSaveImage: (Data, String) -> String?
    /// 这篇文稿不能加图片时的提示（外部文稿），能加时为 nil。在读图片之前先问，免得读不出来时给出不相干的提示。
    private let imageInsertionBlockedMessage: () -> String?

    // 文件提供方可能同时提供转码版本，优先保留动图和 HEIC。
    private static let imageTypes: [UTType] = [.gif, .heic, .jpeg, .png]

    init(
        textView: EditorTextView,
        preferences: EditorPreferences,
        onDidProgrammaticEdit: @escaping () -> Void,
        onShowToast: ((String) -> Void)?,
        onSaveImage: @escaping (Data, String) -> String?,
        imageInsertionBlockedMessage: @escaping () -> String?
    ) {
        self.textView = textView
        self.showsLineNumbers = preferences.showsLineNumbers
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
        self.onShowToast = onShowToast
        self.onSaveImage = onSaveImage
        self.imageInsertionBlockedMessage = imageInsertionBlockedMessage
        super.init()
    }

    func install() {
        textView.onCustomCopy = { [weak self] in
            self?.handleCopy(isCut: false) ?? false
        }
        textView.onCustomCut = { [weak self] in
            self?.handleCopy(isCut: true) ?? false
        }
        textView.pasteDelegate = self
        textView.acceptsImageOnlyPaste = true
        let accepted = [UTType.text, .url, .rtfd, .image] + Self.imageTypes
        textView.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: accepted.map(\.identifier))
    }

    func teardown() {
        textView.onCustomCopy = nil
        textView.onCustomCut = nil
        textView.pasteDelegate = nil
        textView.acceptsImageOnlyPaste = false
        textView.pasteConfiguration = nil
    }

    func preferencesDidChange(_ preferences: EditorPreferences) {
        showsLineNumbers = preferences.showsLineNumbers
    }

    func textPasteConfigurationSupporting(
        _ supporting: any UITextPasteConfigurationSupporting,
        transform item: any UITextPasteItem
    ) {
        let provider = item.itemProvider
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        let hasTextType = types.contains { $0.conforms(to: .text) || $0.conforms(to: .rtfd) || $0.conforms(to: .flatRTFD) }
        // 「文件」里的文件除了 public.file-url 还登记一个 public.url，带本机文件地址的一律不算网址
        let isFileReference = types.contains { $0.conforms(to: .fileURL) }
        let hasWebAddress = !isFileReference && types.contains { $0.conforms(to: .url) }
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
            // PDF 等既不是图片也不是文字的文件，系统默认会插入一长串本机的 file:// 路径（MarkdownCore.PasteContentRule）
            switch PasteContentRule.handling(hasImage: false, plainText: nil, hasTextType: hasTextType, hasWebAddress: hasWebAddress) {
            case .unsupportedFile:
                onShowToast?("这一版只能加入图片和文字，PDF 等其他文件不会加进文稿。")
                item.setNoResult()
            case .image, .text:
                item.setDefaultResult()
            }
            return
        }

        let fromShortcutsBar = textView.lastShortcutsBarPasteDate.map { Date().timeIntervalSince($0) < 2 } ?? false
        Task { [weak self] in
            // 同时带文字时文字优先；网页图片附带的只是图片地址，照样存图（MarkdownCore.PasteContentRule）
            let text = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                ? await Self.loadPlainText(from: provider) : nil
            let handling = PasteContentRule.handling(
                hasImage: true, plainText: text, hasTextType: hasTextType, hasWebAddress: hasWebAddress
            )
            guard handling == .image else {
                item.setDefaultResult()
                return
            }
            guard let self, self.textView.isEditable, self.textView.window != nil else {
                item.setNoResult()
                return
            }
            if let message = self.imageInsertionBlockedMessage() {
                self.onShowToast?(message)
                item.setNoResult()
                return
            }
            let image = await Self.loadImage(from: provider)
            guard let image else {
                self.onShowToast?(fromShortcutsBar
                    ? "键盘上的粘贴按钮粘不进图片。请长按正文，在菜单里选“粘贴”，或者按 ⌘V。"
                    : "无法读取图片。")
                item.setNoResult()
                return
            }
            if let path = self.onSaveImage(image.data, image.fileExtension) {
                // UIKit 按实际的粘贴或拖放位置插入纯文本，并处理选区与撤销。
                item.setResult(string: "![](\(path))")
            } else {
                item.setNoResult()
            }
        }
    }

    /// 一次粘贴或拖进来好几项（「文件」里多选几张图一起拖）：每项各占一段。系统默认只隔一个空格，几个链接会挤在同一行。
    func textPasteConfigurationSupporting(
        _ supporting: any UITextPasteConfigurationSupporting,
        combineItemAttributedStrings itemStrings: [NSAttributedString],
        for textRange: UITextRange
    ) -> NSAttributedString {
        guard itemStrings.count > 1 else { return itemStrings.first ?? NSAttributedString() }
        return NSAttributedString(
            string: PasteContentRule.joinedItems(itemStrings.map(\.string)),
            attributes: textView.typingAttributes
        )
    }

    private static func loadPlainText(from provider: NSItemProvider) async -> String? {
        guard provider.canLoadObject(ofClass: NSString.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                continuation.resume(returning: object as? String)
            }
        }
    }

    private static func loadImage(from provider: NSItemProvider) async -> (data: Data, fileExtension: String)? {
        for type in imageTypes where provider.registeredTypeIdentifiers.contains(type.identifier) {
            let bytes: Data? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let bytes, !bytes.isEmpty, let fileExtension = type.preferredFilenameExtension {
                return (bytes, fileExtension)
            }
        }
        guard provider.canLoadObject(ofClass: UIImage.self) else { return nil }
        let png: Data? = await withCheckedContinuation { continuation in
            provider.loadObject(ofClass: UIImage.self) { image, _ in
                continuation.resume(returning: (image as? UIImage)?.pngData())
            }
        }
        return png.map { ($0, "png") }
    }

    // MARK: - 内部实现

    private func handleCopy(isCut: Bool) -> Bool {
        // 多段选区（iOS 26 起 selectedRanges 可能有多段）全部拷贝，段与段之间换行
        let ns = textView.textStorage.string as NSString
        let ranges = textView.selectedRanges
            .filter { $0.length > 0 && NSMaxRange($0) <= ns.length }
            .sorted { $0.location < $1.location }
        guard !ranges.isEmpty,
              let selected = selectedMarkdown(from: ranges.map { NSValue(range: $0) })
        else { return false }

        if showsLineNumbers {
            writePlainMarkdown(selected)
        } else {
            writeRichText(selected)
        }

        if isCut {
            // 从后往前删，前面的位置不受影响；每段都走 UITextInput，自然进入撤销栈
            for sel in ranges.reversed() {
                if let start = textView.position(from: textView.beginningOfDocument, offset: sel.location),
                   let end = textView.position(from: start, offset: sel.length),
                   let textRange = textView.textRange(from: start, to: end)
                {
                    textView.replace(textRange, withText: "")
                }
            }
            onDidProgrammaticEdit()
        }
        return true
    }

    private func writeRichText(_ markdown: String) {
        let html = RichTextHTMLRenderer.renderDocument(markdown)
        var item: [String: Any] = [
            UTType.utf8PlainText.identifier: markdown,
        ]
        if let htmlData = html.data(using: .utf8) {
            item[UTType.html.identifier] = htmlData
        }
        UIPasteboard.general.setItems([item], options: [:])
    }

    private func writePlainMarkdown(_ markdown: String) {
        UIPasteboard.general.setItems([
            [UTType.utf8PlainText.identifier: markdown],
        ], options: [:])
    }

    private func selectedMarkdown(from ranges: [NSValue]) -> String? {
        let ns = textView.textStorage.string as NSString
        let pieces: [String] = ranges.compactMap { value in
            let r = value.rangeValue
            guard r.length > 0, r.location >= 0, NSMaxRange(r) <= ns.length else { return nil }
            return ns.substring(with: r)
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: "\n")
    }
}
