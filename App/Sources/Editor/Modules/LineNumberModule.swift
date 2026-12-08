// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 行号栏模块（ADR-008 / ADR-012）：
//   · 基于 iOS 27 UITextView 原生视口排版代理回调（WWDC26 第 370 讲做法）；
//   · 在 viewportWillLayout / configureRenderingSurfaceFor / viewportDidLayout 期间收集当前视口内的段落位置；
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
        /// 段落首行在 textContainer 坐标系下的 minY 与高度。
        let fragmentMinY: CGFloat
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
        gutterView.setNeedsDisplay()
    }

    /// 滚动时只更新纵向偏移，立即重绘（无需等待下一次视口排版）。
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
        layoutManager.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > maxY { return false }
            let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
            let lineNum = self.structure.lineIndex.oneBasedLine(atUTF16Offset: offset)
            let firstHeight = fragment.textLineFragments.first?.typographicBounds.height ?? 20
            entries.append(GutterEntry(lineNumber: lineNum, fragmentMinY: frame.minY, firstLineHeight: firstHeight))
            return true
        }
        applyEntries(entries)
    }

    /// 紧凑计算当前文档总行数所需的行号栏宽度（兼顾十万字/万行不截断，同时避免挤占手机正文宽度）。
    var preferredWidth: CGFloat {
        guard isEnabled else { return 0 }
        let digits = max(2, String(max(1, structure.lineIndex.lineCount)).count)
        return (CGFloat(digits) * 6.8 + 10).rounded()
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
        let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        let lineNum = structure.lineIndex.oneBasedLine(atUTF16Offset: offset)
        let firstHeight = fragment.textLineFragments.first?.typographicBounds.height ?? 20
        collectedEntries.append(GutterEntry(
            lineNumber: lineNum,
            fragmentMinY: fragment.layoutFragmentFrame.minY,
            firstLineHeight: firstHeight
        ))
    }

    func viewportDidLayout(_ controller: NSTextViewportLayoutController) {
        guard isEnabled else { return }
        if !collectedEntries.isEmpty {
            applyEntries(collectedEntries)
        } else {
            refreshFromCurrentViewport()
        }
    }

    private func applyEntries(_ entries: [GutterEntry]) {
        gutterView.entries = entries
        gutterView.contentOffsetY = textView.contentOffset.y
        gutterView.textContainerInsetTop = textView.textContainerInset.top
        gutterView.setNeedsDisplay()
    }
}

/// 纯绘制行号画布，只负责把收集到的视口段落位置画出来。
final class GutterCanvasView: UIView {
    var entries: [LineNumberModule.GutterEntry] = []
    var contentOffsetY: CGFloat = 0
    var textContainerInsetTop: CGFloat = 0
    var separatorColor: UIColor = .separator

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
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: UIColor.tertiaryLabel,
        ]
        for entry in entries {
            let y = entry.fragmentMinY + textContainerInsetTop - contentOffsetY
            if y + entry.firstLineHeight < -20 || y > bounds.height + 20 { continue }
            let label = String(entry.lineNumber) as NSString
            let size = label.size(withAttributes: attributes)
            let drawY = y + (entry.firstLineHeight - size.height) / 2
            label.draw(at: CGPoint(x: bounds.width - size.width - 5, y: drawY), withAttributes: attributes)
        }

        // 右缘 0.5pt 发丝分隔线
        if let ctx = UIGraphicsGetCurrentContext() {
            ctx.setFillColor(separatorColor.resolvedColor(with: traitCollection).cgColor)
            let pixel = 1 / max(1, traitCollection.displayScale)
            ctx.fill(CGRect(x: bounds.width - pixel, y: 0, width: pixel, height: bounds.height))
        }
    }
}
