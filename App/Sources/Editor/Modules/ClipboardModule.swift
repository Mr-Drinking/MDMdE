// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 剪贴板与拖入模块（ADR-007 / ADR-012）：
//   · 默认写作模式（关闭行号）：直接接管系统「拷贝 / 剪切」，写入干净语义 HTML（public.html）与纯文本后备，
//     粘贴到系统备忘录、邮件、Pages、微信时呈现富文本，且公式保留干净源码不会出现 KaTeX 双重 DOM 炸裂；
//   · 源码模式（打开行号）：直接接管系统「拷贝 / 剪切」，仅写入纯 Markdown 源码；
//   · 不在编辑菜单里额外塞入「拷贝为富文本 / 拷贝Markdown源码」冗余按钮。
//   · 粘贴、拖入的图片、视频和其他文件原样拷进附件文件夹，插入对应的链接（MarkdownCore.AttachmentMarkup）。

import MarkdownCore
import UIKit
import UniformTypeIdentifiers

/// 存进附件文件夹的一个文件：插进文稿的相对路径和存下来的文件名。
struct SavedAttachment {
    let linkPath: String
    let fileName: String
}

final class ClipboardModule: NSObject, EditorModule, UITextPasteDelegate {
    private unowned let textView: EditorTextView
    private var showsLineNumbers: Bool
    private let onDidProgrammaticEdit: () -> Void
    private let onShowToast: ((String) -> Void)?
    /// 把临时目录里的原件挪进附件文件夹（参数：原件、原文件名、种类）。
    private let onSaveAttachment: (URL, String?, AttachmentMarkup.Kind) -> SavedAttachment?
    /// 这篇文稿不能加图片和其他文件时的提示（外部文稿），能加时为 nil。在读内容之前先问，免得读不出来时给出不相干的提示。
    private let attachmentBlockedMessage: () -> String?

    init(
        textView: EditorTextView,
        preferences: EditorPreferences,
        onDidProgrammaticEdit: @escaping () -> Void,
        onShowToast: ((String) -> Void)?,
        onSaveAttachment: @escaping (URL, String?, AttachmentMarkup.Kind) -> SavedAttachment?,
        attachmentBlockedMessage: @escaping () -> String?
    ) {
        self.textView = textView
        self.showsLineNumbers = preferences.showsLineNumbers
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
        self.onShowToast = onShowToast
        self.onSaveAttachment = onSaveAttachment
        self.attachmentBlockedMessage = attachmentBlockedMessage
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
        textView.acceptsFilePaste = true
        // 图片、视频、PDF 等文件内容都收（public.data 涵盖它们；文件包另算）
        let accepted: [UTType] = [.text, .url, .rtfd, .image, .data, .package]
        textView.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: accepted.map(\.identifier))
    }

    func teardown() {
        textView.onCustomCopy = nil
        textView.onCustomCut = nil
        textView.pasteDelegate = nil
        textView.acceptsFilePaste = false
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
        let types = provider.registeredContentTypes
        let hasTextType = types.contains { $0.conforms(to: .text) || $0.conforms(to: .rtfd) || $0.conforms(to: .flatRTFD) }
        // 「文件」里的文件除了 public.file-url 还登记一个 public.url，带本机文件地址的一律不算网址
        let isFileReference = types.contains { $0.conforms(to: .fileURL) }
        let hasWebAddress = !isFileReference && types.contains { $0.conforms(to: .url) }
        let hasImage = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        // 纯文字、网址直接交给系统，不读内容
        if !hasImage, hasTextType || hasWebAddress {
            item.setDefaultResult()
            return
        }

        let fromShortcutsBar = textView.lastShortcutsBarPasteDate.map { Date().timeIntervalSince($0) < 2 } ?? false
        Task { [weak self] in
            // 同时带文字时文字优先；网页图片附带的只是图片地址，照样存图（MarkdownCore.PasteContentRule）
            let text = hasImage && provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                ? await Self.loadPlainText(from: provider) : nil
            let handling = PasteContentRule.handling(
                hasImage: hasImage, plainText: text, hasTextType: hasTextType, hasWebAddress: hasWebAddress
            )
            guard handling != .text else {
                item.setDefaultResult()
                return
            }
            guard let self, self.textView.isEditable, self.textView.window != nil else {
                item.setNoResult()
                return
            }
            if let message = self.attachmentBlockedMessage() {
                self.onShowToast?(message)
                item.setNoResult()
                return
            }
            guard let original = await Self.loadOriginal(from: provider, wantsImage: handling == .image) else {
                self.onShowToast?(fromShortcutsBar
                    ? "键盘上的粘贴按钮粘不进图片和文件。请长按正文，在菜单里选“粘贴”，或者按 ⌘V。"
                    : (handling == .image ? "无法读取图片。" : "无法读取这个文件。"))
                item.setNoResult()
                return
            }
            defer { try? FileManager.default.removeItem(at: original.url.deletingLastPathComponent()) }
            let kind = Self.kind(of: original.type)
            // 原文件名：拖放时提供方会带；经过剪贴板就没了，只剩文件地址里的名字（「文件」里拷贝的文件）
            let fileURLName = provider.suggestedName == nil && isFileReference ? await Self.loadFileURLName(from: provider) : nil
            if let saved = self.onSaveAttachment(original.url, provider.suggestedName ?? fileURLName, kind) {
                // UIKit 按实际的粘贴或拖放位置插入纯文本，并处理选区与撤销。
                item.setResult(string: AttachmentMarkup.markup(kind: kind, linkPath: saved.linkPath, fileName: saved.fileName))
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

    private static func loadFileURLName(from provider: NSItemProvider) async -> String? {
        guard provider.canLoadObject(ofClass: URL.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url?.isFileURL == true ? url?.lastPathComponent : nil)
            }
        }
    }

    private static func kind(of type: UTType) -> AttachmentMarkup.Kind {
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return .file
    }

    /// 选原件的类型。提供方按保真度从高到低登记类型，第一个就是原件；图片里有 GIF 时选 GIF，免得挑成静态的转码版。
    private static func originalType(in provider: NSItemProvider, wantsImage: Bool) -> UTType? {
        let types = provider.registeredContentTypes.filter { !$0.isDynamic }
        if wantsImage {
            if types.contains(.gif) { return .gif }
            return types.first { $0.conforms(to: .image) }
        }
        return types.first {
            ($0.conforms(to: .data) || $0.conforms(to: .package)) && !$0.conforms(to: .url) && !$0.conforms(to: .text)
        }
    }

    /// 把原件原样拷进自己的临时目录（每次一个新文件夹，用完由调用方删掉），不转码。
    private static func loadOriginal(from provider: NSItemProvider, wantsImage: Bool) async -> (url: URL, type: UTType)? {
        if let type = originalType(in: provider, wantsImage: wantsImage) {
            let url: URL? = await withCheckedContinuation { continuation in
                // 回调一结束系统就删掉这份临时文件，要在回调里拷走
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    continuation.resume(returning: url.flatMap { stage(copyOf: $0, type: type) })
                }
            }
            if let url { return (url, type) }
            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, !data.isEmpty, let url = stage(data: data, type: type) { return (url, type) }
        }
        // 最后的办法：只能拿到 UIImage 时存成 PNG（这时已经不是原件了）
        guard wantsImage, provider.canLoadObject(ofClass: UIImage.self) else { return nil }
        let png: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: UIImage.self) { image, _ in
                continuation.resume(returning: (image as? UIImage)?.pngData())
            }
        }
        guard let png, let url = stage(data: png, type: .png) else { return nil }
        return (url, .png)
    }

    nonisolated private static func stagingFolder() -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "PastedAttachments", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        return (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil ? folder : nil
    }

    /// 扩展名以实际内容的类型为准（提供方给的临时文件有时没有扩展名）。
    nonisolated private static func stagedName(_ name: String, type: UTType) -> String {
        guard let ext = type.preferredFilenameExtension else { return name }
        let url = URL(fileURLWithPath: name)
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: type) == true { return name }
        return url.deletingPathExtension().lastPathComponent + "." + ext
    }

    nonisolated private static func stage(copyOf source: URL, type: UTType) -> URL? {
        guard let folder = stagingFolder() else { return nil }
        let destination = folder.appending(path: stagedName(source.lastPathComponent, type: type))
        return (try? FileManager.default.copyItem(at: source, to: destination)) != nil ? destination : nil
    }

    nonisolated private static func stage(data: Data, type: UTType) -> URL? {
        guard let folder = stagingFolder() else { return nil }
        let destination = folder.appending(path: stagedName("pasted", type: type))
        return (try? data.write(to: destination)) != nil ? destination : nil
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
