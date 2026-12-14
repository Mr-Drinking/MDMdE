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
    private unowned let textView: EditorTextView
    private var showsLineNumbers: Bool
    private let onDidProgrammaticEdit: () -> Void
    private let onShowToast: ((String) -> Void)?
    /// 把临时目录里的原件挪进附件文件夹（参数：原件、原文件名、种类）。
    private let onSaveAttachment: (URL, String?, AttachmentMarkup.Kind) async -> SavedAttachment?
    /// 这篇文稿不能加图片和其他文件时的提示（外部文稿），能加时为 nil。在读内容之前先问，免得读不出来时给出不相干的提示。
    private let attachmentBlockedMessage: () -> String?
    /// 粘贴或拖入图片的保存格式（全局设置）。
    private let imagePasteFormat: () -> ImagePasteFormat
    /// 仅在 UITextPasteDelegate 内部流转的标记，挂在第一张图片 `![](…)` 的 `]` 字符（单字符范围，不在首尾）上。
    /// 不挂在首字符可避免系统智能插空格时把标记复制到前置空格上；绝不写入文本存储。
    private static let imageAltCaretMarkerKey = NSAttributedString.Key("mdmde.imageAltCaretMarker")

    init(
        textView: EditorTextView,
        preferences: EditorPreferences,
        onDidProgrammaticEdit: @escaping () -> Void,
        onShowToast: ((String) -> Void)?,
        onSaveAttachment: @escaping (URL, String?, AttachmentMarkup.Kind) async -> SavedAttachment?,
        attachmentBlockedMessage: @escaping () -> String?,
        imagePasteFormat: @escaping () -> ImagePasteFormat = { .original }
    ) {
        self.textView = textView
        self.showsLineNumbers = preferences.showsLineNumbers
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
        self.onShowToast = onShowToast
        self.onSaveAttachment = onSaveAttachment
        self.attachmentBlockedMessage = attachmentBlockedMessage
        self.imagePasteFormat = imagePasteFormat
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
            let imageFormat = self.imagePasteFormat()
            guard let original = await Self.loadOriginal(
                from: provider,
                wantsImage: handling == .image,
                imageFormat: imageFormat
            ) else {
                self.onShowToast?(fromShortcutsBar
                    ? "键盘上的粘贴按钮粘不进图片和文件。请长按正文，在菜单里选“粘贴”，或者按⌘V。"
                    : (handling == .image ? "无法读取图片。" : "无法读取这个文件。"))
                item.setNoResult()
                return
            }
            defer { try? FileManager.default.removeItem(at: original.url.deletingLastPathComponent()) }
            let kind = Self.kind(of: original.type)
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
            if let saved = await self.onSaveAttachment(prepared.url, provider.suggestedName ?? fileURLName, kind) {
                let markup = AttachmentMarkup.markup(kind: kind, linkPath: saved.linkPath, fileName: saved.fileName)
                if kind == .image, let caretOffset = AttachmentMarkup.imageAltCaretOffset(in: markup) {
                    let attributed = NSMutableAttributedString(string: markup, attributes: item.defaultAttributes)
                    if caretOffset < attributed.length {
                        attributed.addAttribute(
                            Self.imageAltCaretMarkerKey,
                            value: true,
                            range: NSRange(location: caretOffset, length: 1)
                        )
                    }
                    item.setResult(attributedString: attributed)
                } else {
                    // UIKit 按实际的粘贴或拖放位置插入纯文本，并处理选区与撤销。
                    item.setResult(string: markup)
                }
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
        let items = itemStrings.map { ($0.string, Self.firstImageAltCaretOffset(in: $0)) }
        let combined = PasteContentRule.combinedPaste(items)
        let result = NSMutableAttributedString(string: combined.text, attributes: textView.typingAttributes)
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
        guard textView.isEditable else { return textRange }
        let plainText = attributedString.string
        guard !plainText.isEmpty else { return textRange }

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

    private static func kind(of type: UTType) -> AttachmentMarkup.Kind {
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return .file
    }

    /// 选原件的类型。提供方按保真度从高到低登记类型，第一个就是原件；图片里有 GIF 或 SVG 时优先选它们，
    /// 若用户目标格式恰好在提供方声明的列表里（例如照片库同时提供 HEIC 与 JPEG），优先取对应格式减少无谓重编码。
    private static func originalType(
        in provider: NSItemProvider,
        wantsImage: Bool,
        imageFormat: ImagePasteFormat
    ) -> UTType? {
        let types = provider.registeredContentTypes.filter { !$0.isDynamic }
        if wantsImage {
            if types.contains(.gif) { return .gif }
            if types.contains(.svg) { return .svg }
            switch imageFormat {
            case .heif:
                if let heic = types.first(where: { $0.conforms(to: .heic) || $0.conforms(to: .heif) }) {
                    return heic
                }
            case .png:
                if let png = types.first(where: { $0.conforms(to: .png) }) {
                    return png
                }
            case .original:
                break
            }
            return types.first { $0.conforms(to: .image) }
        }
        return types.first {
            ($0.conforms(to: .data) || $0.conforms(to: .package)) && !$0.conforms(to: .url) && !$0.conforms(to: .text)
        }
    }

    /// 把原件原样拷进自己的临时目录（每次一个新文件夹，用完由调用方删掉），不转码。
    private static func loadOriginal(
        from provider: NSItemProvider,
        wantsImage: Bool,
        imageFormat: ImagePasteFormat
    ) async -> (url: URL, type: UTType)? {
        if let type = originalType(in: provider, wantsImage: wantsImage, imageFormat: imageFormat) {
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

    /// 按设置把静态位图转成 PNG（严格无损）或 HEIF（`.heic`，系统默认高质量）；始终保留全部原始元数据
    /// （EXIF、GPS、XMP、DPI、ICC、方向、HDR GainMap 等），不移除任何信息。动图、矢量图、已是目标格式或无法转码时保留原件。
    nonisolated static func transcodeImageIfNeeded(
        at sourceURL: URL,
        sourceType: UTType,
        format: ImagePasteFormat
    ) async -> (url: URL, type: UTType) {
        guard format != .original else { return (sourceURL, sourceType) }
        let quickAnimated = sourceType.conforms(to: .gif) || sourceType.conforms(to: .heics)
        let quickVector = sourceType.conforms(to: .svg) || sourceType.conforms(to: .pdf)
        let quickMatches = matchesTargetFormat(type: sourceType, target: format)
        guard format.transcodeTarget(
            isAnimated: quickAnimated,
            isVector: quickVector,
            alreadyMatchesTarget: quickMatches
        ) != nil else {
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

    /// 判断多帧容器是否为动画（GIF / HEICS / APNG / 动画 WebP）或多尺寸图标（ICO）。
    nonisolated private static func isAnimatedOrIconMultiFrame(
        imageSource: CGImageSource,
        detectedType: UTType,
        frameCount: Int
    ) -> Bool {
        guard frameCount > 1 else { return false }
        if detectedType.conforms(to: .gif)
            || detectedType.conforms(to: .heics)
            || detectedType.conforms(to: .ico)
            || detectedType.conforms(to: .icns)
        {
            return true
        }
        let primaryIndex = CGImageSourceGetPrimaryImageIndex(imageSource)
        guard let props = CGImageSourceCopyPropertiesAtIndex(imageSource, primaryIndex, nil) as? [CFString: Any] else {
            return true
        }
        if let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any],
           gif[kCGImagePropertyGIFDelayTime] != nil || gif[kCGImagePropertyGIFUnclampedDelayTime] != nil
        {
            return true
        }
        if let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any],
           png[kCGImagePropertyAPNGDelayTime] != nil || png[kCGImagePropertyAPNGUnclampedDelayTime] != nil
        {
            return true
        }
        if let webp = props[kCGImagePropertyWebPDictionary] as? [CFString: Any],
           webp[kCGImagePropertyWebPDelayTime] != nil || webp[kCGImagePropertyWebPUnclampedDelayTime] != nil
        {
            return true
        }
        if props[kCGImagePropertyHEICSDictionary] != nil {
            return true
        }
        return false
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
        let isAnimated = detectedType.conforms(to: .gif)
            || detectedType.conforms(to: .heics)
            || isAnimatedOrIconMultiFrame(imageSource: imageSource, detectedType: detectedType, frameCount: frameCount)
        let isVector = detectedType.conforms(to: .svg) || detectedType.conforms(to: .pdf)
        let alreadyMatches = matchesTargetFormat(type: detectedType, target: format)
        guard let target = format.transcodeTarget(
            isAnimated: isAnimated,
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
        // 永远保留原图全部元数据（含 EXIF、GPS、XMP、DPI、ICC、方向；HEIF 另保留 HDR GainMap），不去除任何信息
        if target == .png {
            CGImageDestinationAddImageFromSource(destination, imageSource, primaryIndex, nil)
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
