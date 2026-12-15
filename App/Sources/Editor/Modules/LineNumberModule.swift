// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 行号栏模块（ADR-008 / ADR-012）：
//   · 基于 iOS 27 UITextView 原生视口排版代理回调（WWDC26 第 370 讲做法）；
//   · 在 viewportWillLayout / configureRenderingSurfaceFor / viewportDidLayout 期间收集当前视口内的段落首行基线位置；
//   · 固定行高下 TextKit 2 字形靠行盒底部排布，行号按首行真实基线 + 大写字母中线与编辑区精准对齐；
//   · 按逻辑段落编号（自动折行不重复编号），打开行号时显示在文本视图左侧，关闭时宽度归零不占空间。

import MarkdownCore
import UIKit

final class LineNumberModule: EditorModule, EditorViewportObserver {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule

    let gutterView = GutterCanvasView()
    private var isEnabled: Bool
    private var usesOLEDBlack: Bool
    private var collectedEntries: [GutterEntry] = []

    struct GutterEntry {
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
        gutterView.isHidden = !isEnabled
        updateGutterAppearance()
    }

    func teardown() {
        if textView.viewportObserver === self {
            textView.viewportObserver = nil
        }
    }

    func preferencesDidChange(_ preferences: EditorPreferences) {
        isEnabled = preferences.showsLineNumbers
        usesOLEDBlack = preferences.usesOLEDBlack
        gutterView.isHidden = !isEnabled
        updateGutterAppearance()
        if isEnabled {
            refreshFromCurrentViewport()
        }
    }

    func documentDidReload() {
        if isEnabled {
            refreshFromCurrentViewport()
        }
    }

    func updateGutterAppearance() {
        gutterView.backgroundColor = EditorPreferences.gutterBackgroundColor(usesOLEDBlack: usesOLEDBlack)
        gutterView.separatorColor = .separator
        syncTypographyMetrics()
        gutterView.setNeedsDisplay()
    }

    /// 滚动或留白变化时只更新纵向偏移，立即重绘（无需等待下一次视口排版）。
    func scrollViewDidScroll() {
        guard isEnabled else { return }
        gutterView.contentOffsetY = textView.contentOffset.y
        gutterView.textContainerInsetTop = textView.textContainerInset.top
        gutterView.setNeedsDisplay()
    }

    /// 文本变化（如回车增删行）但视口排版回调尚未覆盖全部段落时，补一次当前视口快照。
    func refreshFromCurrentViewport() {
        guard isEnabled,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager
        else { return }
        var entries: [GutterEntry] = []
        let start = layoutManager.textViewportLayoutController.viewportRange?.location ?? layoutManager.documentRange.location
        let maxY = textView.contentOffset.y + textView.bounds.height + 160
        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresExtraLineFragment]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > maxY { return false }
            self.appendEntries(for: fragment, layoutManager: layoutManager, contentManager: contentManager, into: &entries)
            return true
        }
        applyEntries(entries)
    }

    /// 紧凑计算当前文档总行数所需的行号栏宽度（兼顾十万字/万行不截断，同时避免挤占手机正文宽度）。
    var preferredWidth: CGFloat {
        guard isEnabled else { return 0 }
        let digits = max(2, String(max(1, structure.lineIndex.lineCount)).count)
        let digitWidth = gutterView.gutterFont.pointSize * 0.65
        return (CGFloat(digits) * digitWidth + 11).rounded()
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
        // 文末带尾换行时，若 TextKit 2 将末尾空行合成在末段内作为额外行片段，一并补齐行号
        if fragment.textLineFragments.count > 1,
           let extraLine = fragment.textLineFragments.last,
           extraLine.characterRange.length == 0
        {
            let nextLine = lineNum + 1
            if nextLine <= structure.lineIndex.lineCount, list.last?.lineNumber != nextLine {
                let frame = fragment.layoutFragmentFrame
                let baselineY = frame.minY + extraLine.typographicBounds.minY + extraLine.glyphOrigin.y
                list.append(GutterEntry(
                    lineNumber: nextLine,
                    firstLineBaselineY: baselineY,
                    firstLineHeight: max(12, extraLine.typographicBounds.height)
                ))
            }
        }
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
        gutterView.gutterFont = .monospacedDigitSystemFont(ofSize: scaledGutterSize, weight: .regular)
        gutterView.editorCapHeight = editorFont.capHeight
    }

    private func applyEntries(_ entries: [GutterEntry]) {
        syncTypographyMetrics()
        gutterView.entries = entries
        gutterView.contentOffsetY = textView.contentOffset.y
        gutterView.textContainerInsetTop = textView.textContainerInset.top
        gutterView.setNeedsDisplay()
    }
}

/// 纯绘制行号画布，按首行真实基线与大写字母中线与编辑器文字精准对齐。
final class GutterCanvasView: UIView {
    var entries: [LineNumberModule.GutterEntry] = []
    var contentOffsetY: CGFloat = 0
    var textContainerInsetTop: CGFloat = 0
    var separatorColor: UIColor = .separator
    var gutterFont: UIFont = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    var editorCapHeight: CGFloat = 12

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        isUserInteractionEnabled = false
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

        for entry in entries {
            let baselineY = entry.firstLineBaselineY + textContainerInsetTop - contentOffsetY
            if baselineY < -entry.firstLineHeight - 20 || baselineY - entry.firstLineHeight > bounds.height + 20 {
                continue
            }
            let label = String(entry.lineNumber) as NSString
            let size = label.size(withAttributes: attributes)
            let rawY = baselineY + verticalOffsetFromBaseline
            let alignedY = (rawY * scale).rounded() / scale
            label.draw(at: CGPoint(x: bounds.width - size.width - 5.5, y: alignedY), withAttributes: attributes)
        }

        // 右缘 1px 发丝分隔线
        if let ctx = UIGraphicsGetCurrentContext() {
            ctx.setFillColor(separatorColor.resolvedColor(with: traitCollection).cgColor)
            let pixel = 1 / scale
            ctx.fill(CGRect(x: bounds.width - pixel, y: 0, width: pixel, height: bounds.height))
        }
    }
}
