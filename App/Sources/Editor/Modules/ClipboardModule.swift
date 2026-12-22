// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 剪贴板与拖入模块（ADR-007 / ADR-012）：
//   · 默认写作模式（关闭行号）：直接接管系统「拷贝 / 剪切」，写入干净语义 HTML（public.html）与纯文本后备，
//     粘贴到系统备忘录、邮件、Pages、微信时呈现富文本，且公式保留干净源码不会出现 KaTeX 双重 DOM 炸裂；
//   · 源码模式（打开行号）：直接接管系统「拷贝 / 剪切」，仅写入纯 Markdown 源码；
//   · 不在编辑菜单里额外塞入「拷贝为富文本 / 拷贝Markdown源码」冗余按钮。
//   · 粘贴、拖入的图片按设置保留原图或转为 PNG / HEIF（静态位图），视频和其他文件原样拷进附件文件夹，
//     插入对应的链接（MarkdownCore.AttachmentMarkup）；粘贴图片后光标落在第一张图的 [] 内。

import ImageIO
import MarkdownCore
import UIKit
import UniformTypeIdentifiers

/// 存进附件文件夹的一个文件：插进文稿的相对路径和存下来的文件名。
nonisolated struct SavedAttachment: Sendable {
    let linkPath: String
    let fileName: String
}

final class ClipboardModule: NSObject, EditorModule, UITextPasteDelegate {
    private weak var textView: EditorTextView?
    private var showsLineNumbers: Bool
    private let onDidProgrammaticEdit: () -> Void
    private let onShowToast: ((String) -> Void)?
    /// 把临时目录里的原件挪进附件文件夹（参数：原件、原文件名、种类）。没存成返回 nil，那时已经告诉用户原因。
    private let onSaveAttachment: (URL, String?, AttachmentMarkup.Kind) async -> SavedAttachment?
    /// 粘贴或拖入图片的保存格式（全局设置）。
    private let imagePasteFormat: () -> ImagePasteFormat
    /// 仅在 UITextPasteDelegate 内部流转的标记，挂在第一张图片 `![](…)` 的 `]` 字符（单字符范围，不在首尾）上。
    /// 不挂在首字符可避免系统智能插空格时把标记复制到前置空格上；绝不写入文本存储。
    private static let imageAltCaretMarkerKey = NSAttributedString.Key("mdmde.imageAltCaretMarker")
    /// 同样只在内部流转：这段链接是哪一次粘贴里的哪一个附件（`PendingAttachment`）。
    private static let pendingAttachmentKey = NSAttributedString.Key("mdmde.pendingAttachment")

    /// 粘贴、拖进来的附件，链接还没进正文的，按粘贴的先后排。弱引用：链接的文字没人要了，它就跟着没了。
    private var unfinished: [WeakAttachment] = []
    /// 正在插进正文的那几个。
    private var inserting: [PendingAttachment] = []
    /// 该插了，用户却正用输入法组字：一插就打断，没组完的拼音会留在正文里。组完再插。
    private var heldByComposition: [(text: String, attachments: [PendingAttachment])] = []
    /// 已经开始往附件文件夹里存的。关稿、改名要等它们。
    private var saving: Set<UUID> = []
    private var savingWaiters: [CheckedContinuation<Void, Never>] = []

    /// 一个粘贴或拖进来的附件：记着粘贴的位置，跟着前面的增删走。存附件要等文件夹，这时用户可能接着写、选了别处，
    /// 链接仍插在粘贴的地方，不换掉后来选中的字。
    /// 它随链接的文字交给 UIKit，插入时取回来（`performPasteOf`）。UIKit 哪天不要这段文字了，它跟着释放，等它的关稿不会一直等下去。
    private final class PendingAttachment: NSObject {
        let id = UUID()
        /// 拖进来的不记，插在 UIKit 给的位置；整篇重新载入以后对不上，也不记了，插在此刻的光标处。
        var place: PastePlace?
        var kind = AttachmentMarkup.Kind.file
        private weak var module: ClipboardModule?

        init(_ module: ClipboardModule, place: PastePlace?) {
            self.module = module
            self.place = place
        }

        isolated deinit { module?.finishSaving(id) }
    }

    private struct WeakAttachment {
        weak var value: PendingAttachment?
    }

    init(
        textView: EditorTextView,
        preferences: EditorPreferences,
        onDidProgrammaticEdit: @escaping () -> Void,
        onShowToast: ((String) -> Void)?,
        onSaveAttachment: @escaping (URL, String?, AttachmentMarkup.Kind) async -> SavedAttachment?,
        imagePasteFormat: @escaping () -> ImagePasteFormat = { .original }
    ) {
        self.textView = textView
        self.showsLineNumbers = preferences.showsLineNumbers
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
        self.onShowToast = onShowToast
        self.onSaveAttachment = onSaveAttachment
        self.imagePasteFormat = imagePasteFormat
        super.init()
    }

    func install() {
        guard let textView else { return }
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
        guard let textView else { return }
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
        let types = Self.pasteTypes(of: provider.registeredContentTypes)
        let isFileReference = types.isFileReference
        let hasTextType = types.hasTextType
        let hasWebAddress = types.hasWebAddress
        let hasImage = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        // 纯文字、网址直接交给系统，不读内容
        if !hasImage, hasTextType || hasWebAddress {
            item.setDefaultResult()
            return
        }

        let fromShortcutsBar = textView?.lastShortcutsBarPasteDate.map { Date().timeIntervalSince($0) < 2 } ?? false
        guard let textView, textView.isEditable else {
            item.setNoResult()
            return
        }
        let pending = PendingAttachment(self, place: textView.isPerformingPaste ? PastePlace(textView.primarySelectedRange) : nil)
        unfinished.removeAll { $0.value == nil }
        unfinished.append(WeakAttachment(value: pending))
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
            guard let self else {
                item.setNoResult()
                return
            }
            let imageFormat = self.imagePasteFormat()
            guard let original = await Self.loadOriginal(
                from: provider,
                wantsImage: handling == .image,
                imageFormat: imageFormat,
                isFileReference: isFileReference
            ) else {
                self.onShowToast?(fromShortcutsBar
                    ? "键盘上的粘贴按钮粘不进图片和文件。请长按正文，在菜单里选“粘贴”，或者按⌘V。"
                    : (handling == .image ? "无法读取图片。" : "无法读取这个文件。"))
                item.setNoResult()
                return
            }
            defer { try? FileManager.default.removeItem(at: original.url.deletingLastPathComponent()) }
            let kind = Self.kind(of: original.type)
            pending.kind = kind
            let prepared: (url: URL, type: UTType)
            if kind == .image, imageFormat != .original {
                prepared = await Self.transcodeImageIfNeeded(
                    at: original.url,
                    sourceType: original.type,
                    format: imageFormat
                )
            } else {
                prepared = original
            }
            // 原文件名：拖放时提供方会带；经过剪贴板就没了，只剩文件地址里的名字（「文件」里拷贝的文件）
            let fileURLName = provider.suggestedName == nil && isFileReference ? await Self.loadFileURLName(from: provider) : nil
            // 读取和转码的时候文稿可能已经不能编辑，或者编辑器已经拆掉：链接插不进去，就不往文件夹里存。
            // 只是切到别的标签页的不算，编辑器还留着，照样存、照样插。
            guard let textView = self.textView, textView.isEditable, textView.pasteDelegate === self else {
                self.onShowToast?(Self.refusedMessage(for: kind))
                item.setNoResult()
                return
            }
            self.saving.insert(pending.id)
            guard let saved = await self.onSaveAttachment(prepared.url, provider.suggestedName ?? fileURLName, kind) else {
                self.finishSaving(pending.id)
                item.setNoResult()
                return
            }
            let markup = AttachmentMarkup.markup(kind: kind, linkPath: saved.linkPath, fileName: saved.fileName)
            let attributed = NSMutableAttributedString(string: markup, attributes: item.defaultAttributes)
            attributed.addAttribute(Self.pendingAttachmentKey, value: [pending], range: NSRange(location: 0, length: attributed.length))
            if kind == .image, let caretOffset = AttachmentMarkup.imageAltCaretOffset(in: markup), caretOffset < attributed.length {
                attributed.addAttribute(
                    Self.imageAltCaretMarkerKey,
                    value: true,
                    range: NSRange(location: caretOffset, length: 1)
                )
            }
            // UIKit 等这一次粘贴的几项都有了结果，在下一轮主循环里插入（`performPasteOf`）
            item.setResult(attributedString: attributed)
        }
    }

    /// 一次粘贴或拖进来好几项（「文件」里多选几张图一起拖）：每项各占一段。系统默认只隔一个空格，几个链接会挤在同一行。
    func textPasteConfigurationSupporting(
        _ supporting: any UITextPasteConfigurationSupporting,
        combineItemAttributedStrings itemStrings: [NSAttributedString],
        for textRange: UITextRange
    ) -> NSAttributedString {
        guard itemStrings.count > 1 else { return itemStrings.first ?? NSAttributedString() }
        let items = itemStrings.map { ($0.string, Self.firstImageAltCaretOffset(in: $0)) }
        let combined = PasteContentRule.combinedPaste(items)
        let result = NSMutableAttributedString(string: combined.text, attributes: textView?.typingAttributes ?? [:])
        let attachments = itemStrings.flatMap(Self.attachments(in:))
        if !attachments.isEmpty {
            result.addAttribute(Self.pendingAttachmentKey, value: attachments, range: NSRange(location: 0, length: result.length))
        }
        if let caretOffset = combined.caretOffset, caretOffset < result.length {
            result.addAttribute(
                Self.imageAltCaretMarkerKey,
                value: true,
                range: NSRange(location: caretOffset, length: 1)
            )
        }
        return result
    }

    /// 接管最终插入，以纯文本写入文本存储（规则 8）并在粘贴图片时把光标放进第一张图的 `[]` 内。
    func textPasteConfigurationSupporting(
        _ supporting: any UITextPasteConfigurationSupporting,
        performPasteOf attributedString: NSAttributedString,
        to textRange: UITextRange
    ) -> UITextRange {
        let attachments = Self.attachments(in: attributedString)
        let plainText = attributedString.string
        guard let textView, !plainText.isEmpty else { return textRange }
        // UIKit 给的是此刻的选区。粘贴以后用户动过的（接着写、选了别处），回到粘贴的地方插，什么都不换掉，此刻的选区也不动
        if let place = attachments.first?.place?.range, place != textView.primarySelectedRange, textView.isEditable {
            if textView.markedTextRange != nil {
                heldByComposition.append((plainText, attachments))
            } else {
                insert(plainText, of: attachments, in: textView)
            }
            return keepSelectionAfterPaste(in: textView) ?? textRange
        }
        defer { finishSaving(attachments) }
        guard textView.isEditable else {
            reportNotInserted(attachments)
            return textRange
        }
        inserting = attachments
        defer { inserting = [] }
        // 没有记着位置的（拖进来的、等的时候整篇重新载入过的）只插，不换掉此刻选中的字
        let textRange = attachments.first.map { $0.place == nil } == true
            ? textView.textRange(from: textRange.end, to: textRange.end) ?? textRange : textRange

        let beforeLength = textView.textStorage.length
        let startOffset = textView.offset(from: textView.beginningOfDocument, to: textRange.start)
        let endOffset = textView.offset(from: textView.beginningOfDocument, to: textRange.end)
        let replacedLength = max(0, endOffset - startOffset)

        textView.replace(textRange, withText: plainText)
        onDidProgrammaticEdit()

        let textLength = textView.textStorage.length
        let clampedStart = min(max(0, startOffset), textLength)
        let actualInsertedLength = max(0, textLength - (beforeLength - replacedLength))
        let pastedEndOffset = min(clampedStart + actualInsertedLength, textLength)

        if let localCaret = Self.firstImageAltCaretOffset(in: attributedString) {
            // 系统智能插删空格（smartInsertDeleteType）可能在英文单词后自动在 plainText 前补一个空格；
            // 在实际插入的片段内定位 plainText，保证光标始终精准落进 `[]` 内部。
            let nsText = textView.textStorage.string as NSString
            let exactRange = NSRange(location: clampedStart, length: min(actualInsertedLength, textLength - clampedStart))
            var matched = nsText.range(of: plainText, options: [], range: exactRange)
            if matched.location == NSNotFound, clampedStart > 0 {
                let widenedStart = clampedStart - 1
                let widenedLength = min(max(actualInsertedLength, (plainText as NSString).length) + 2, textLength - widenedStart)
                matched = nsText.range(of: plainText, options: [], range: NSRange(location: widenedStart, length: widenedLength))
            }
            let insertionStart = matched.location != NSNotFound ? matched.location : clampedStart
            let caretOffset = min(insertionStart + localCaret, textLength)
            textView.primarySelectedRange = NSRange(location: caretOffset, length: 0)
            if let pos = textView.position(from: textView.beginningOfDocument, offset: caretOffset),
               let caretRange = textView.textRange(from: pos, to: pos)
            {
                return caretRange
            }
        }

        if let start = textView.position(from: textView.beginningOfDocument, offset: clampedStart),
           let end = textView.position(from: textView.beginningOfDocument, offset: pastedEndOffset),
           let pastedRange = textView.textRange(from: start, to: end)
        {
            return pastedRange
        }
        return textRange
    }

    /// 插在粘贴的地方，用户此刻的选区留在原来的字上。
    private func insert(_ text: String, of attachments: [PendingAttachment], in textView: EditorTextView) {
        defer { finishSaving(attachments) }
        guard textView.isEditable else { return reportNotInserted(attachments) }
        let selection = textView.primarySelectedRange
        let offset = min(NSMaxRange(attachments.first?.place?.range ?? selection), textView.textStorage.length)
        guard let start = textView.position(from: textView.beginningOfDocument, offset: offset),
              let target = textView.textRange(from: start, to: start)
        else { return reportNotInserted(attachments) }
        inserting = attachments
        textView.replace(target, withText: text)
        inserting = []
        onDidProgrammaticEdit()
        var kept = PastePlace(selection)
        kept.textDidChange(replacing: NSRange(location: offset, length: 0), with: (text as NSString).length, isEarlierPaste: true)
        textView.primarySelectedRange = kept.range
    }

    /// 交回给 UIKit 的范围。它会把光标放到这一段的末尾：用户选中着字的，下一轮再选回来。
    private func keepSelectionAfterPaste(in textView: EditorTextView) -> UITextRange? {
        let selection = textView.primarySelectedRange
        if selection.length > 0 {
            let collapsed = NSRange(location: NSMaxRange(selection), length: 0)
            DispatchQueue.main.async { [weak textView] in
                if let textView, textView.primarySelectedRange == collapsed { textView.primarySelectedRange = selection }
            }
        }
        return textView.selectedTextRange
    }

    /// 图片存好了，这时来了冲突，或者 iCloud 冻结了：它已经在文件夹里，不能一声不响。
    private func reportNotInserted(_ attachments: [PendingAttachment]) {
        guard let first = attachments.first else { return }
        onShowToast?("\(Self.noun(for: first.kind))已存入附件文件夹，但无法插入文稿。")
    }

    /// 编辑器处理完一次文本变化以后调：组字结束了，等着的链接可以插了。
    func textDidChange() {
        guard !heldByComposition.isEmpty, textView?.markedTextRange == nil else { return }
        DispatchQueue.main.async { [weak self] in
            if let self, self.textView?.markedTextRange == nil { self.insertHeld() }
        }
    }

    /// 不等组完字了（要关稿、要拆编辑器），或者已经组完。
    func insertHeld() {
        guard let textView, !heldByComposition.isEmpty else { return }
        let ready = heldByComposition
        heldByComposition = []
        for (text, attachments) in ready { insert(text, of: attachments, in: textView) }
    }

    /// 文本变了，记着的粘贴位置跟着走。
    func textStorageDidProcessEditing(range: NSRange, changeInLength delta: Int) {
        guard !unfinished.isEmpty else { return }
        let old = NSRange(location: range.location, length: max(0, range.length - delta))
        // 正在插的那几个后面，同一处后粘贴的排在它们后面
        var isLater = false
        for attachment in unfinished.compactMap(\.value) {
            if inserting.contains(where: { $0 === attachment }) {
                isLater = true
            } else {
                attachment.place?.textDidChange(replacing: old, with: range.length, isEarlierPaste: isLater)
            }
        }
    }

    /// 整篇换过了，原来的位置对不上。
    func documentDidReload() {
        for attachment in unfinished { attachment.value?.place = nil }
    }

    // MARK: - 等附件

    /// 有附件开始存了，链接还没进正文。
    var hasPendingAttachments: Bool { !saving.isEmpty }

    /// 等开始存了的附件都有结果：链接进了正文，或者没存成。
    func waitForPendingAttachments() async {
        while hasPendingAttachments {
            insertHeld()
            guard hasPendingAttachments else { return }
            await withCheckedContinuation { savingWaiters.append($0) }
        }
    }

    private func finishSaving(_ attachments: [PendingAttachment]) {
        for attachment in attachments { finishSaving(attachment.id) }
    }

    private func finishSaving(_ id: UUID) {
        guard saving.remove(id) != nil, saving.isEmpty else { return }
        let waiters = savingWaiters
        savingWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private static func attachments(in attributed: NSAttributedString) -> [PendingAttachment] {
        var found: [PendingAttachment] = []
        attributed.enumerateAttribute(pendingAttachmentKey, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            found += value as? [PendingAttachment] ?? []
        }
        return found
    }

    private static func firstImageAltCaretOffset(in attributed: NSAttributedString) -> Int? {
        var found: Int?
        attributed.enumerateAttribute(
            imageAltCaretMarkerKey,
            in: NSRange(location: 0, length: attributed.length)
        ) { value, range, stop in
            if (value as? Bool) == true {
                found = range.location
                stop.pointee = true
            }
        }
        return found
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

    private static func noun(for kind: AttachmentMarkup.Kind) -> String { kind == .image ? "图片" : "文件" }

    /// 等的时候文稿不能编辑了（在别处改过、正在关闭、iCloud 冻结），这次粘贴没有留下东西。
    static func refusedMessage(for kind: AttachmentMarkup.Kind) -> String { "文稿暂时无法编辑，未粘贴\(noun(for: kind))。" }

    private static func kind(of type: UTType) -> AttachmentMarkup.Kind {
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return .file
    }

    /// 粘贴、拖入的一项按登记的类型分流时要看的三件事。
    nonisolated struct PasteTypes: Equatable, Sendable {
        /// 带本机文件地址（public.file-url）
        let isFileReference: Bool
        /// 有文字类型（纯文字、富文本、HTML 等），本机文件不算
        let hasTextType: Bool
        /// 有网址类型，本机文件地址不算
        let hasWebAddress: Bool
    }

    /// 「文件」里拷来的文件除了 public.file-url 还登记一个 public.url；带本机文件地址的（含 .json/.csv/.md/.html/.swift 等文本类文件）
    /// 一律按附件保存，不当作纯文字或网址交给系统，免得插进一长串 file:// 路径。
    nonisolated static func pasteTypes(of types: [UTType]) -> PasteTypes {
        let isFileReference = types.contains { $0.conforms(to: .fileURL) }
        return PasteTypes(
            isFileReference: isFileReference,
            hasTextType: !isFileReference && types.contains { $0.conforms(to: .text) || $0.conforms(to: .rtfd) || $0.conforms(to: .flatRTFD) },
            hasWebAddress: !isFileReference && types.contains { $0.conforms(to: .url) }
        )
    }

    /// 判断给定的 UTType 集合是否应作为附件（图片或文件）保存；供单测直接验证文本类文件（.json/.csv/.md 等）不会被当作 file:// 粘贴。
    nonisolated static func candidateTypes(
        for rawTypes: [UTType],
        wantsImage: Bool,
        imageFormat: ImagePasteFormat,
        isFileReference: Bool
    ) -> [UTType] {
        let types = rawTypes.filter { !$0.isDynamic }
        var ordered: [UTType] = []
        func appendUnique(_ type: UTType) {
            if !ordered.contains(type) { ordered.append(type) }
        }
        if wantsImage {
            let imageTypes = types.filter { $0.conforms(to: .image) }
            for protected in [UTType.gif, .svg, .heics, .webP] {
                if let match = imageTypes.first(where: { $0.conforms(to: protected) }) {
                    appendUnique(match)
                }
            }
            if imageFormat == .heif,
               let heic = imageTypes.first(where: { $0.conforms(to: .heic) || $0.conforms(to: .heif) })
            {
                appendUnique(heic)
            }
            for type in imageTypes {
                appendUnique(type)
            }
            return ordered
        }
        let matching = types.filter { type in
            guard (type.conforms(to: .data) || type.conforms(to: .package)), !type.conforms(to: .url) else {
                return false
            }
            return isFileReference || !type.conforms(to: .text)
        }
        // 具体文件类型（如 .json/.md/.pdf）排在泛化的 public.data / public.content 前面，确保暂存扩展名准确
        for type in matching where type != .data && type != .item && type != .content {
            appendUnique(type)
        }
        for type in matching {
            appendUnique(type)
        }
        return ordered
    }

    /// 把原件原样拷进自己的临时目录（每次一个新文件夹，用完由调用方删掉），不转码；首选类型读取失败时依次尝试其余已登记类型。
    private static func loadOriginal(
        from provider: NSItemProvider,
        wantsImage: Bool,
        imageFormat: ImagePasteFormat,
        isFileReference: Bool
    ) async -> (url: URL, type: UTType)? {
        for type in candidateTypes(
            for: provider.registeredContentTypes,
            wantsImage: wantsImage,
            imageFormat: imageFormat,
            isFileReference: isFileReference
        ) {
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
        // 最后的办法：只能拿到 UIImage 时按设置编码（默认 PNG；选 HEIF 时直接编成 HEIC）
        guard wantsImage, provider.canLoadObject(ofClass: UIImage.self) else { return nil }
        let encoded: (Data, UTType)? = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: UIImage.self) { image, _ in
                guard let uiImage = image as? UIImage else {
                    continuation.resume(returning: nil)
                    return
                }
                if imageFormat == .heif, let heic = uiImage.heicData() {
                    continuation.resume(returning: (heic, .heic))
                } else if let png = uiImage.pngData() {
                    continuation.resume(returning: (png, .png))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
        guard let (data, type) = encoded, let url = stage(data: data, type: type) else { return nil }
        return (url, type)
    }

    /// 串行限制大图 ImageIO 转码并发度，避免一次拖入多张高像素照片在低内存设备上同时展开多幅位图触发 OOM。
    private actor ImageTranscodeGate {
        static let shared = ImageTranscodeGate()
        private var isBusy = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
            if isBusy {
                await withCheckedContinuation { continuation in
                    waiters.append(continuation)
                }
            } else {
                isBusy = true
            }
            defer {
                if !waiters.isEmpty {
                    let next = waiters.removeFirst()
                    next.resume()
                } else {
                    isBusy = false
                }
            }
            return await Task.detached(priority: .userInitiated, operation: work).value
        }
    }

    /// 按设置把静态单帧位图转成 PNG（无损，带 EXIF 旋转时自动无损转正像素并把方向置为 1）或 HEIF（`.heic`，系统默认高质量，保留 HDR GainMap）；
    /// 保留 EXIF、GPS、XMP、DPI、ICC 等元数据。所有多帧容器（动图、多页 TIFF、多图 HEIC、ICO 等）、矢量图、已是目标格式或无法转码时保留原件。
    nonisolated static func transcodeImageIfNeeded(
        at sourceURL: URL,
        sourceType: UTType,
        format: ImagePasteFormat
    ) async -> (url: URL, type: UTType) {
        guard format != .original else { return (sourceURL, sourceType) }
        let quickAnimated = sourceType.conforms(to: .gif) || sourceType.conforms(to: .heics)
        let quickVector = sourceType.conforms(to: .svg) || sourceType.conforms(to: .pdf)
        // 不提前按扩展名/UTType 跳过已是目标格式的情况：交由 CGImageSource 按真实字节嗅探（防止改错扩展名的图片漏转或误判）
        guard !quickAnimated, !quickVector else {
            return (sourceURL, sourceType)
        }

        return await ImageTranscodeGate.shared.run {
            transcodeImageSynchronously(at: sourceURL, sourceType: sourceType, format: format)
        }
    }

    nonisolated private static func matchesTargetFormat(type: UTType, target: ImagePasteFormat) -> Bool {
        switch target {
        case .original:
            return true
        case .png:
            return type.conforms(to: .png)
        case .heif:
            // 不检查 public.heif-standard：AVIF 和动图 HEICS 也遵从它，不能当成静态 HEIF 跳过。
            return type.conforms(to: .heic) || type.conforms(to: .heif)
        }
    }

    nonisolated private static func transcodeImageSynchronously(
        at sourceURL: URL,
        sourceType: UTType,
        format: ImagePasteFormat
    ) -> (url: URL, type: UTType) {
        guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            return (sourceURL, sourceType)
        }
        let detectedType = (CGImageSourceGetType(imageSource) as String?).flatMap(UTType.init) ?? sourceType
        let frameCount = CGImageSourceGetCount(imageSource)
        guard frameCount >= 1 else {
            // 0 帧（无法解码或矢量图）保留原件
            return (sourceURL, sourceType)
        }
        // 所有多帧容器（GIF / HEICS / APNG / 动图 WebP / 动图 AVIF / 多页 TIFF / 多图 HEIC / ICO）均原样保留，绝不丢弃其余帧/页
        let isAnimatedOrMultiFrame = frameCount > 1
            || detectedType.conforms(to: .gif)
            || detectedType.conforms(to: .heics)
        let isVector = detectedType.conforms(to: .svg) || detectedType.conforms(to: .pdf)
        let alreadyMatches = matchesTargetFormat(type: detectedType, target: format)
        guard let target = format.transcodeTarget(
            isAnimated: isAnimatedOrMultiFrame,
            isVector: isVector,
            alreadyMatchesTarget: alreadyMatches
        ) else {
            if UTType(filenameExtension: sourceURL.pathExtension)?.conforms(to: detectedType) != true {
                let renamed = sourceURL.deletingLastPathComponent()
                    .appending(path: stagedName(sourceURL.lastPathComponent, type: detectedType))
                if (try? FileManager.default.moveItem(at: sourceURL, to: renamed)) != nil {
                    return (renamed, detectedType)
                }
            }
            return (sourceURL, detectedType)
        }

        let targetType: UTType = target == .png ? .png : .heic
        let ext = targetType.preferredFilenameExtension ?? (target == .png ? "png" : "heic")
        let destinationURL = sourceURL.deletingLastPathComponent()
            .appending(path: "converted-\(UUID().uuidString).\(ext)")
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            targetType.identifier as CFString,
            1,
            nil
        ) else {
            return (sourceURL, sourceType)
        }

        let primaryIndex = CGImageSourceGetPrimaryImageIndex(imageSource)
        if target == .png {
            let props = CGImageSourceCopyPropertiesAtIndex(imageSource, primaryIndex, nil) as? [CFString: Any]
            let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value
                ?? ((props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFOrientation] as? NSNumber)?.uint32Value
                ?? 1
            if (2...8).contains(orientation),
               let rawImage = CGImageSourceCreateImageAtIndex(
                   imageSource,
                   primaryIndex,
                   [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
               ),
               let orientedImage = makeOrientedImage(from: rawImage, orientation: orientation)
            {
                // PNG 规范本身与许多查看器会忽略 eXIf 方向：将像素无损转正为方向 1，保留原位深、色域、透明通道及全部元数据
                if let sourceMeta = CGImageSourceCopyMetadataAtIndex(imageSource, primaryIndex, nil),
                   let mutableMeta = CGImageMetadataCreateMutableCopy(sourceMeta)
                {
                    CGImageMetadataSetValueWithPath(mutableMeta, nil, "tiff:Orientation" as CFString, "1" as CFString)
                    if orientation >= 5 {
                        CGImageMetadataSetValueWithPath(
                            mutableMeta, nil, "exif:PixelXDimension" as CFString, String(orientedImage.width) as CFString
                        )
                        CGImageMetadataSetValueWithPath(
                            mutableMeta, nil, "exif:PixelYDimension" as CFString, String(orientedImage.height) as CFString
                        )
                    }
                    CGImageDestinationAddImageAndMetadata(destination, orientedImage, mutableMeta, nil)
                } else {
                    var updatedProps = props ?? [:]
                    updatedProps[kCGImagePropertyOrientation] = 1
                    if var tiff = updatedProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                        tiff[kCGImagePropertyTIFFOrientation] = 1
                        updatedProps[kCGImagePropertyTIFFDictionary] = tiff
                    }
                    if orientation >= 5, var exif = updatedProps[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                        exif[kCGImagePropertyExifPixelXDimension] = orientedImage.width
                        exif[kCGImagePropertyExifPixelYDimension] = orientedImage.height
                        updatedProps[kCGImagePropertyExifDictionary] = exif
                    }
                    CGImageDestinationAddImage(destination, orientedImage, updatedProps as CFDictionary)
                }
            } else {
                CGImageDestinationAddImageFromSource(destination, imageSource, primaryIndex, nil)
            }
        } else {
            let hasGainMap =
                CGImageSourceCopyAuxiliaryDataInfoAtIndex(imageSource, primaryIndex, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
                    || CGImageSourceCopyAuxiliaryDataInfoAtIndex(imageSource, primaryIndex, kCGImageAuxiliaryDataTypeISOGainMap) != nil
            let options: CFDictionary? = hasGainMap
                ? ([kCGImageDestinationPreserveGainMap: true] as CFDictionary)
                : nil
            CGImageDestinationAddImageFromSource(destination, imageSource, primaryIndex, options)
        }
        guard CGImageDestinationFinalize(destination),
              let size = (try? destinationURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              size > 0
        else {
            try? FileManager.default.removeItem(at: destinationURL)
            return (sourceURL, sourceType)
        }
        return (destinationURL, targetType)
    }

    /// 按 EXIF 方向（2–8）无损旋转/镜像像素，保持原始位深（含 16-bit）、色域（Display P3 / ICC）与透明通道。
    nonisolated private static func makeOrientedImage(from cgImage: CGImage, orientation: UInt32) -> CGImage? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }
        let swapsDimensions = orientation >= 5
        let dstW = swapsDimensions ? srcH : srcW
        let dstH = swapsDimensions ? srcW : srcH

        let w = CGFloat(srcW)
        let h = CGFloat(srcH)
        let transform: CGAffineTransform
        switch orientation {
        case 2: // 水平镜像
            transform = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 3: // 180°
            transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 4: // 垂直镜像
            transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case 5: // 左镜像（转置）
            transform = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case 6: // 顺时针 90°（iPhone 竖拍常见）
            transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case 7: // 右镜像（反对角转置）
            transform = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: // 逆时针 90°
            transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        default:
            return cgImage
        }

        let hasAlpha: Bool = {
            switch cgImage.alphaInfo {
            case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
                return true
            default:
                return false
            }
        }()
        let sourceSpace = cgImage.colorSpace
        let targetSpace: CGColorSpace = {
            if let sourceSpace, sourceSpace.model == .rgb || (sourceSpace.model == .monochrome && !hasAlpha) {
                return sourceSpace
            }
            return CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        }()
        let isFloat = cgImage.bitmapInfo.contains(.floatComponents)
        let rawBpc = cgImage.bitsPerComponent

        func buildContext(space: CGColorSpace, bpc: Int, bitmapInfo: UInt32) -> CGContext? {
            CGContext(
                data: nil,
                width: dstW,
                height: dstH,
                bitsPerComponent: bpc,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: bitmapInfo
            )
        }

        let context: CGContext? = {
            if targetSpace.model == .monochrome && !hasAlpha {
                let bpc = rawBpc >= 16 ? 16 : 8
                let byteOrder: UInt32 = bpc == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0
                if let ctx = buildContext(space: targetSpace, bpc: bpc, bitmapInfo: CGImageAlphaInfo.none.rawValue | byteOrder) {
                    return ctx
                }
            }
            let alphaRaw = hasAlpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
            if isFloat && rawBpc == 32,
               let ctx = buildContext(
                   space: targetSpace,
                   bpc: 32,
                   bitmapInfo: alphaRaw | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
               )
            {
                return ctx
            }
            if rawBpc >= 16 {
                let floatFlag: UInt32 = isFloat ? CGBitmapInfo.floatComponents.rawValue : 0
                if let ctx = buildContext(
                    space: targetSpace,
                    bpc: 16,
                    bitmapInfo: alphaRaw | floatFlag | CGBitmapInfo.byteOrder16Little.rawValue
                ) {
                    return ctx
                }
                if let ctx = buildContext(
                    space: targetSpace,
                    bpc: 16,
                    bitmapInfo: alphaRaw | CGBitmapInfo.byteOrder16Little.rawValue
                ) {
                    return ctx
                }
            }
            if let ctx = buildContext(space: targetSpace, bpc: 8, bitmapInfo: alphaRaw) {
                return ctx
            }
            let fallbackSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            return buildContext(space: fallbackSpace, bpc: 8, bitmapInfo: alphaRaw)
        }()

        guard let context else { return nil }
        context.interpolationQuality = .none
        context.concatenate(transform)
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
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
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    nonisolated private static func stage(data: Data, type: UTType) -> URL? {
        guard let folder = stagingFolder() else { return nil }
        let destination = folder.appending(path: stagedName("pasted", type: type))
        do {
            try data.write(to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    // MARK: - 内部实现

    private func handleCopy(isCut: Bool) -> Bool {
        guard let textView else { return false }
        if isCut && !textView.isEditable { return false }
        // 多段选区（iOS 26 起 selectedRanges 可能有多段）全部拷贝，段与段之间换行
        let ns = textView.textStorage.string as NSString
        let ranges = textView.selectedRanges
            .filter { $0.location >= 0 && $0.length > 0 && NSMaxRange($0) <= ns.length }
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
            let groupUndo = ranges.count > 1
            if groupUndo {
                textView.undoManager?.beginUndoGrouping()
            }
            defer {
                if groupUndo {
                    textView.undoManager?.endUndoGrouping()
                }
            }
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
        guard let textView else { return nil }
        let ns = textView.textStorage.string as NSString
        let pieces: [String] = ranges.compactMap { value in
            let r = value.rangeValue
            guard r.length > 0, r.location >= 0, NSMaxRange(r) <= ns.length else { return nil }
            return ns.substring(with: r)
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: "\n")
    }
}
