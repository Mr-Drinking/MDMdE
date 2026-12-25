// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 行号栏模块（ADR-008 / ADR-012）：
//   · 基于 iOS 27 UITextView 原生视口排版代理回调（WWDC26 第 370 讲做法）；
//   · 在 viewportWillLayout / configureRenderingSurfaceFor / viewportDidLayout 期间收集当前视口内的段落首行基线位置；
//   · 画在文本视图里面，垫在文字下面，数字和正文一起滚。盖在文本视图上面的话，顶栏的边缘虚化在它底下，虚化不到它；
//   · 固定行高下 TextKit 2 字形靠行盒底部排布，行号按首行真实基线 + 大写字母中线与编辑区精准对齐；
//   · 按逻辑段落编号（自动折行不重复编号），关闭时宽度归零不占空间；
//   · 栏宽载入时定，打字时不跟着行数变。

import MarkdownCore
import UIKit

final class LineNumberModule: EditorModule, EditorViewportObserver {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule

    /// 数字
    private let numbers = GutterCanvasView()
    /// 底色和右边的细线
    private let strip = UIView()
    private let hairline = UIView()
    private var isEnabled: Bool
    private var usesOLEDBlack: Bool
    private var collectedEntries: [GutterEntry] = []
    /// 栏宽照几位数留。载入、改设置时照行数定，打字时不变：栏宽变一点，每行可能就少放一个字，整篇在手底下重新折行。
    private var digits = 2

    struct GutterEntry: Equatable {
        let lineNumber: Int
        /// 段落首行基线在 textContainer 坐标系下的绝对 Y 坐标。
        let firstLineBaselineY: CGFloat
        /// 首行排版高度，用于视口裁切判定。
        let firstLineHeight: CGFloat
    }

    init(textView: EditorTextView, structure: DocumentStructureModule, preferences: EditorPreferences) {
        self.textView = textView
        self.structure = structure
        self.isEnabled = preferences.showsLineNumbers
        self.usesOLEDBlack = preferences.usesOLEDBlack
    }

    func install() {
        textView.viewportObserver = self
        hairline.backgroundColor = .separator
        strip.addSubview(hairline)
        for view in [numbers, strip] {
            view.isUserInteractionEnabled = false
            view.isHidden = !isEnabled
            textView.insertSubview(view, at: 0)
        }
        updateGutterAppearance()
    }

    func teardown() {
        if textView.viewportObserver === self {
            textView.viewportObserver = nil
        }
        numbers.removeFromSuperview()
        strip.removeFromSuperview()
    }

    func preferencesDidChange(_ preferences: EditorPreferences) {
        isEnabled = preferences.showsLineNumbers
        usesOLEDBlack = preferences.usesOLEDBlack
        digits = neededDigits
        numbers.isHidden = !isEnabled
        updateGutterAppearance()
        if isEnabled {
            refreshFromCurrentViewport()
        }
    }

    func documentDidReload() {
        digits = neededDigits
        if isEnabled {
            refreshFromCurrentViewport()
        }
    }

    func updateGutterAppearance() {
        strip.backgroundColor = EditorPreferences.gutterBackgroundColor(usesOLEDBlack: usesOLEDBlack)
        syncTypographyMetrics()
        numbers.setNeedsDisplay()
    }

    /// 行号栏横着摆在哪（文本视图里的坐标）。`isAtEdge`：贴着屏幕边，有底色和细线；挂在正文旁边的空白里时只有数字，
    /// 页面中间不竖一条。
    func place(x: CGFloat, width: CGFloat, isAtEdge: Bool) {
        strip.isHidden = !isEnabled || !isAtEdge
        (strip.frame.origin.x, strip.frame.size.width) = (x, width)
        (numbers.frame.origin.x, numbers.frame.size.width) = (x, width)
        scrollViewDidScroll()
    }

    /// 底色上下各比屏幕多出一截，滚动、回弹、键盘带着滚时都不露边。数字跟着正文走，不用管。
    func scrollViewDidScroll() {
        guard !strip.isHidden else { return }
        let height = textView.bounds.height, pixel = 1 / max(1, textView.traitCollection.displayScale)
        strip.frame = CGRect(x: strip.frame.minX, y: textView.contentOffset.y - height, width: strip.frame.width, height: 3 * height)
        hairline.frame = CGRect(x: strip.bounds.width - pixel, y: 0, width: pixel, height: strip.bounds.height)
    }

    /// 文本变化（如回车增删行）但视口排版回调尚未覆盖全部段落时，补一次当前视口快照。还没排过版的（刚载入）不收，排好以后 `viewportDidLayout` 会来。
    ///
    /// 收到视口末尾就停，不能照坐标判断：再往下的段落没排过版，坐标不往下长，会一直收到文末（docs/pitfalls/editor-layout.md）。
    func refreshFromCurrentViewport() {
        guard isEnabled,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange
        else { return }
        var entries: [GutterEntry] = []
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: [.ensuresExtraLineFragment]) { fragment in
            self.appendEntries(for: fragment, layoutManager: layoutManager, contentManager: contentManager, into: &entries)
            return fragment.rangeInElement.endLocation.compare(viewport.endLocation) == .orderedAscending
        }
        applyEntries(entries)
    }

    /// 行号栏要多宽：刚好放得下，不多占手机上的正文。
    var preferredWidth: CGFloat {
        guard isEnabled else { return 0 }
        let digitWidth = numbers.gutterFont.pointSize * 0.65
        return (CGFloat(digits) * digitWidth + 11).rounded()
    }

    private var neededDigits: Int { max(2, String(structure.lineIndex.lineCount).count) }

    /// 改了字。多出一位借数字两边空着的地方（`GutterCanvasView.draw`），一下多出两位以上（粘贴一大段）才加宽。
    func textDidChange() {
        if neededDigits > digits + 1 { digits = neededDigits }
    }

    // MARK: - iOS 27 EditorViewportObserver

    func viewportWillLayout(_ controller: NSTextViewportLayoutController) {
        guard isEnabled else { return }
        collectedEntries.removeAll(keepingCapacity: true)
    }

    func viewport(_ controller: NSTextViewportLayoutController, didConfigure fragment: NSTextLayoutFragment) {
        guard isEnabled,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager
        else { return }
        appendEntries(for: fragment, layoutManager: layoutManager, contentManager: contentManager, into: &collectedEntries)
    }

    private func appendEntries(
        for fragment: NSTextLayoutFragment,
        layoutManager: NSTextLayoutManager,
        contentManager: NSTextContentManager,
        into list: inout [GutterEntry]
    ) {
        let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        let lineNum = structure.lineIndex.oneBasedLine(atUTF16Offset: offset)
        if list.last?.lineNumber != lineNum {
            list.append(makeEntry(lineNumber: lineNum, fragment: fragment))
        }
        // 文末带尾换行时，末尾的空行合在末段里，一并补上行号
        if fragment.textLineFragments.count > 1, let top = EditorTextView.trailingEmptyLineTop(in: fragment) {
            let nextLine = lineNum + 1
            if nextLine <= structure.lineIndex.lineCount, list.last?.lineNumber != nextLine {
                list.append(emptyLineEntry(lineNumber: nextLine, top: top))
            }
        }
    }

    /// 文末的空行：和打了字以后一样高，数字不跳。固定行高下字靠着行的底边，基线离底边就是字体的下沿那么多。
    private func emptyLineEntry(lineNumber: Int, top: CGFloat) -> GutterEntry {
        GutterEntry(
            lineNumber: lineNumber, firstLineBaselineY: top + textView.bodyLineHeight + (textView.font?.descender ?? 0),
            firstLineHeight: textView.bodyLineHeight
        )
    }

    func viewportDidLayout(_ controller: NSTextViewportLayoutController) {
        guard isEnabled else { return }
        if !collectedEntries.isEmpty {
            applyEntries(collectedEntries)
        } else {
            refreshFromCurrentViewport()
        }
    }

    private func makeEntry(lineNumber: Int, fragment: NSTextLayoutFragment) -> GutterEntry {
        let frame = fragment.layoutFragmentFrame
        // 整篇是空的，只有这一行
        if fragment.textLineFragments.count == 1, let top = EditorTextView.trailingEmptyLineTop(in: fragment) {
            return emptyLineEntry(lineNumber: lineNumber, top: top)
        }
        if let firstLine = fragment.textLineFragments.first {
            // TextKit 2 固定行高下，字形基线位于 typographicBounds.minY + glyphOrigin.y（靠近行盒底部而非垂直正中）
            let baselineY = frame.minY + firstLine.typographicBounds.minY + firstLine.glyphOrigin.y
            return GutterEntry(
                lineNumber: lineNumber,
                firstLineBaselineY: baselineY,
                firstLineHeight: max(12, firstLine.typographicBounds.height)
            )
        }
        let bodyFont = textView.font ?? .monospacedSystemFont(ofSize: 17, weight: .regular)
        let fallbackBaseline = frame.minY + max(frame.height, bodyFont.lineHeight) + bodyFont.descender
        return GutterEntry(
            lineNumber: lineNumber,
            firstLineBaselineY: fallbackBaseline,
            firstLineHeight: max(12, frame.height)
        )
    }

    private func syncTypographyMetrics() {
        let editorFont = textView.font ?? .monospacedSystemFont(ofSize: 17, weight: .regular)
        let scaledGutterSize = min(13, max(10, (editorFont.pointSize * 0.64).rounded()))
        numbers.gutterFont = .monospacedDigitSystemFont(ofSize: scaledGutterSize, weight: .regular)
        numbers.editorCapHeight = editorFont.capHeight
    }

    private func applyEntries(_ entries: [GutterEntry]) {
        syncTypographyMetrics()
        numbers.digits = neededDigits
        numbers.entries = entries
        guard let first = entries.first, let last = entries.last else { return }
        // 只画收到的这几行。上下多留一点，头尾两个号不被裁掉
        let top = (first.firstLineBaselineY - first.firstLineHeight).rounded(.down) - 8
        numbers.originY = top
        numbers.frame = CGRect(
            x: numbers.frame.minX, y: textView.textContainerInset.top + top, width: numbers.frame.width,
            height: (last.firstLineBaselineY - top).rounded(.up) + 16
        )
    }
}

/// 纯绘制行号画布，按首行真实基线与大写字母中线与编辑器文字精准对齐。
final class GutterCanvasView: UIView {
    var entries: [LineNumberModule.GutterEntry] = [] {
        didSet { if entries != oldValue { setNeedsDisplay() } }
    }
    /// 画布顶边在 textContainer 坐标系下的位置。
    var originY: CGFloat = 0
    var gutterFont: UIFont = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    var editorCapHeight: CGFloat = 12
    /// 最大的行号有几位
    var digits = 2 {
        didSet { if digits != oldValue { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("不从 nib 加载")
    }

    override func draw(_ rect: CGRect) {
        let labelColor = UIColor.tertiaryLabel.resolvedColor(with: traitCollection)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: gutterFont,
            .foregroundColor: labelColor,
        ]
        let scale = max(1, traitCollection.displayScale)
        // 将行号数字的视觉中心（大写字母高度中点）对准正文字符的视觉中心（兼顾中英文与不同行高倍数）
        let verticalOffsetFromBaseline = -(editorCapHeight * 0.5) - (gutterFont.ascender - gutterFont.capHeight * 0.5)

        // 数字右边空 5.5 点。位数比栏宽留的多时往右让一点，左边才不被裁掉
        let widest = (String(repeating: "0", count: digits) as NSString).size(withAttributes: attributes).width
        let trailing = min(5.5, bounds.width - widest)

        for entry in entries {
            let label = String(entry.lineNumber) as NSString
            let size = label.size(withAttributes: attributes)
            let rawY = entry.firstLineBaselineY - originY + verticalOffsetFromBaseline
            let alignedY = (rawY * scale).rounded() / scale
            label.draw(at: CGPoint(x: bounds.width - size.width - trailing, y: alignedY), withAttributes: attributes)
        }
    }
}
